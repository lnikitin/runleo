import AsterleoCore
import SwiftUI

/// The user has opened a link to a shared list. Without [link] it was damaged.
struct Invitation: Identifiable {
    let id = UUID()
    let link: ListLink?
}

extension AppModel {
    /// How the user was called in the last shared list, or something to begin with
    var ownName: String {
        if let name = db.settings["own_name"]?.string { return name }
        let parts = db.username.split(separator: "@", maxSplits: 1), known = db.ownName
        if !known.isEmpty || parts.last == "privaterelay.appleid.com" { return known }
        let words = (parts.first ?? "").split { $0 == "." || $0 == "_" }
        return words.map { String($0).capitalizedFirst }.joined(separator: " ")
    }
}

private func clean(_ name: String) -> String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }

/// What a member calls themselves
private struct NameField: View {
    @Binding var name: String
    let go: () -> Void

    var body: some View {
        Section {
            TextField(tr("Your name"), text: $name).onSubmit(go).accessibilityIdentifier("own-name")
                #if os(iOS)
                .textContentType(.name).submitLabel(.go)
                #endif
        } header: {
            #if os(iOS)
            Text(tr("Your name"))  // on a Mac it stands beside the field
            #endif
        } footer: { Text(tr("Only the members see it. For the server it is encrypted, like the whole list.")) }
    }
}

/// The main button of a sheet
private struct MainButton: View {
    let title: String, id: String, busy: Bool, ready: Bool
    let act: () -> Void

    var body: some View {
        Button(action: act) { Text(busy ? tr("Connecting…") : title).frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(busy || !ready)
            .accessibilityIdentifier(id)
            .padding(.horizontal, 20)
            #if os(macOS)
            .padding(.vertical, 16)
            #endif
    }
}

private struct Problem: View {
    let text: String?
    var body: some View { if let text { Section { Text(text).foregroundStyle(.red).accessibilityIdentifier("error") } } }
}

/// Shares a list, or shows who has it and how to invite others.
struct ShareSheet: View {
    private struct Question {
        let title: String, text: String, yes: String
        let act: @Sendable (Sharing) async throws -> Void
    }

    private struct Moment: Equatable { let people: [String], busy: Bool }

    let list: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: Members?
    @State private var link = ""
    /// Who was known when the server was asked about the members
    @State private var seen: [String]?
    @State private var busy = false
    @State private var copied = false
    @State private var error: String?
    @State private var question: Question?
    @State private var naming = false

    private var isShared: Bool { model.db.sharedList(list) != nil }
    private var isOwner: Bool { model.db.owns(list) }

    var body: some View {
        let db = model.db, people = db.people(list)
        NavigationStack {
            Form {
                if isShared {
                    Problem(text: error)
                    if !link.isEmpty { invitation }
                    if isOwner, let members { access(members) }
                    everybody(people)
                    ending
                } else {
                    Section { Text(tr("Everybody who has the link can see this list, even without an account. Whoever signs in and joins can also change it.")) } footer: {
                        Text(tr("Tasks, steps, notes and due dates are shared. My Day, stars, reminders and the theme stay your own."))
                    }
                    NameField(name: $name, go: share)
                    Problem(text: error)
                }
            }
            .sheetTitle(isShared ? db.list(list)?.title ?? "" : tr("Share list"), height: isShared ? 540 : 400)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() }.accessibilityIdentifier("share-close") } }
            .safeAreaInset(edge: .bottom) {
                if !isShared { MainButton(title: tr("Create link"), id: "create-link", busy: busy, ready: !clean(name).isEmpty, act: share) }
            }
            .alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { q in
                Button(tr("Cancel"), role: .cancel) {}
                Button(q.yes, role: .destructive) { run(q.act) }
            } message: { Text($0.text) }
            .alert(tr("Your name"), isPresented: $naming) {
                TextField(tr("Your name"), text: $name)
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Save"), action: rename)
            } message: { Text(tr("Only the members see it. For the server it is encrypted, like the whole list.")) }
        }
        .onAppear { name = model.ownName }
        // Also when somebody joins at this moment
        .onChange(of: Moment(people: people.map(\.id), busy: busy), initial: true) { _, now in
            if isShared, !now.busy, seen != now.people { run() }
        }
        .onChange(of: db.list(list) == nil) { _, gone in if gone { dismiss() } }
    }

    private var invitation: some View {
        Section {
            VStack(spacing: 16) {
                QRCode(text: link)
                Text(link).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("link")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            if let url = URL(string: link) {
                ShareLink(item: url, subject: Text(model.db.list(list)?.title ?? "")) { Label(tr("Send link"), systemImage: "square.and.arrow.up") }
            }
            Button(copied ? tr("Copied") : tr("Copy link"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                copy(link)
                copied = true
            }
        }
    }

    private func access(_ members: Members) -> some View {
        Section {
            Toggle(tr("The link works"), isOn: Binding(get: { members.isOpen }, set: { on in run { [list] in try await $0.setOpen(list, on) } }))
                .disabled(busy).accessibilityIdentifier("link-works")
        } footer: { Text(tr("Switch it off when everybody has joined. The members stay.")) }
    }

    private func everybody(_ people: [Person]) -> some View {
        let faces = Dictionary(people.map { ($0.id, $0) }) { a, _ in a }, me = model.db.member(list)
        let known = members?.people ?? people.map { Members.Member(id: $0.id, name: $0.name, isOwner: false, isMe: $0.id == me) }
        return Section(tr("Members")) {
            ForEach(known) { p in member(p, faces[p.id] ?? Person(id: p.id, name: p.name)) }
            if members == nil, error == nil { ProgressView().frame(maxWidth: .infinity) }
        }
    }

    private func member(_ p: Members.Member, _ face: Person) -> some View {
        let shown = face.title
        return HStack(spacing: 12) {
            Face(person: face, size: 36)
            VStack(alignment: .leading) {
                Text(shown)
                if let role = role(p) { Text(role).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer()
            if p.isMe {
                Button(tr("Your name"), systemImage: "pencil") {
                    name = p.name.isEmpty ? name : shown
                    naming = true
                }
            } else if isOwner, members != nil {
                Button("\(tr("Remove from list")): \(shown)", systemImage: "xmark") {
                    let text = tr("The list disappears from the devices of this member and gets a new link. What they have already seen cannot be taken back.")
                    question = Question(title: tr("Remove {0}?", shown), text: text, yes: tr("Remove from list")) { [list] in try await $0.remove([p.id], from: list) }
                }
                .foregroundStyle(.secondary)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func role(_ p: Members.Member) -> String? {
        if p.isMe { return p.isOwner ? "\(tr("You")), \(tr("Owner").inPhrase)" : tr("You") }
        return p.isOwner ? tr("Owner") : nil
    }

    private var ending: some View {
        Section {
            if isOwner {
                Button(tr("New link")) {
                    question = Question(title: tr("Make a new link?"), text: tr("The old link stops working for good. The members stay."), yes: tr("Create")) { [list] in try await $0.remove([], from: list) }
                }
                Button(tr("Stop sharing"), role: .destructive) {
                    question = Question(title: tr("Stop sharing?"), text: tr("The list stays with you and disappears from the devices of the other members."), yes: tr("Stop sharing")) { [list] in
                        try await $0.leave(list, keep: true)
                    }
                }
                .accessibilityIdentifier("stop-sharing")
            } else {
                Button(tr("Leave list"), role: .destructive) {
                    question = Question(title: tr("Leave list?"), text: tr("The list disappears from your devices. With a link from the owner you can join again."), yes: tr("Leave")) { [list] in
                        try await $0.leave(list, keep: false)
                    }
                }
            }
        }
        .disabled(busy)
    }

    private func share() {
        let own = clean(name)
        guard !own.isEmpty else { return }
        model.edit { $0.set("own_name", .string(own)) }
        // Now there are others from whom the user may want to hear.
        run({ [list] in try await $0.share(list, as: own) }) { model.tellActivity(model.tellsActivity) }
    }

    private func rename() {
        let own = clean(name)
        guard !own.isEmpty else { return }
        model.edit {
            $0.set("own_name", .string(own))
            $0.setOwnName(list, own)
        }
    }

    /// Does something with the list and shows how it is then.
    private func run(_ act: (@Sendable (Sharing) async throws -> Void)? = nil, then: (() -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if let act { try await model.sharing(act) }
                then?()
                guard isShared else { return dismiss() }
                seen = model.db.people(list).map(\.id)
                let now = try await model.sharing { [list] in try await $0.members(of: list) }
                let new = isOwner && now.isOpen ? try await model.sharing { [list] in try await $0.link(to: list) } : ""
                if new != link { copied = false }
                (members, link) = (now, new)
            } catch { self.error = (error as? APIError ?? .offline).sharingText }
        }
    }
}

/// Somebody has sent the user a link.
struct JoinSheet: View {
    let invitation: Invitation
    /// Gets the list after the user has joined.
    let open: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var look: Look?
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let look {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(look.name).font(.headline)
                                Text("\(taskCount(look.tasks.count)) · \(look.people.map { $0.isEmpty ? tr("Without a name") : $0 }.joined(separator: ", "))").font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "person.2") }
                    } footer: { Text(tr("The list appears on all your devices, and you can change it together with the others.")) }
                    NameField(name: $name, go: join)
                } else if busy {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
                Problem(text: error)
                if look == nil, !busy, invitation.link != nil { Section { Button(tr("Try again"), action: read) } }
            }
            .sheetTitle(look == nil ? tr("Shared list") : tr("Join the list?"), height: 380)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() }.accessibilityIdentifier("join-close") } }
            .safeAreaInset(edge: .bottom) {
                if look != nil { MainButton(title: tr("Join"), id: "join", busy: busy, ready: !clean(name).isEmpty, act: join) }
            }
        }
        .onAppear {
            name = model.ownName
            guard let link = invitation.link else { return error = tr("The link is damaged. Copy it once more as a whole.") }
            if model.db.shared[link.list]?.locked == false, model.db.list(link.list) != nil { finish(link.list) } else { read() }
        }
    }

    private func read() {
        guard let link = invitation.link else { return }
        run { look = try await model.sharing { try await $0.look(link) } }
    }

    private func join() {
        let own = clean(name)
        guard let link = invitation.link, !own.isEmpty else { return }
        model.edit { $0.set("own_name", .string(own)) }
        run {
            try await model.sharing { try await $0.join(link, as: own) }
            finish(link.list)
            model.tellActivity(model.tellsActivity)
        }
    }

    private func finish(_ list: String) {
        dismiss()
        open(list)
    }

    private func run(_ act: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await act() } catch { self.error = (error as? APIError ?? .offline).sharingText }
        }
    }
}

/// The owner has changed the key, and this member has missed it.
struct LockedNotice: View {
    var body: some View {
        Label(tr("This list has a new link. Ask the owner for it. What you change until then stays on this device."), systemImage: "key").font(.subheadline)
    }
}

struct ShareListButton: View {
    let list: String
    let act: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let shared = model.db.sharedList(list) != nil
        Button(shared ? tr("Members") : tr("Share list"), systemImage: shared ? "person.2" : "person.crop.circle.badge.plus", action: act)
    }
}

/// A member can only leave a list that belongs to somebody else.
struct DeleteListButton: View {
    let list: String
    let act: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let leaves = model.db.sharedList(list) != nil && !model.db.owns(list)
        Button(leaves ? tr("Leave list") : tr("Delete list"), systemImage: leaves ? "rectangle.portrait.and.arrow.right" : "trash", role: .destructive, action: act)
    }
}

/// Asks before a list is deleted, for its owner also from the devices of the others, or left. That needs a connection if it is shared.
struct ListDeleting: ViewModifier {
    @Binding var list: TaskList?
    /// Before the list disappears
    var begin: () -> Void = {}
    @Environment(AppModel.self) private var model
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(list.map(leaves) == true ? tr("Leave list?") : tr("Delete list?"), isPresented: Binding(get: { list != nil }, set: { if !$0 { list = nil } }),
                                titleVisibility: .visible, presenting: list) { list in
                Button(leaves(list) ? tr("Leave") : tr("Delete"), role: .destructive) { delete(list.id) }
            } message: { Text(message($0)) }
            .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} }
    }

    private func leaves(_ list: TaskList) -> Bool { model.db.sharedList(list.id) != nil && !model.db.owns(list.id) }

    private func message(_ list: TaskList) -> String {
        if leaves(list) { return tr("The list disappears from your devices. With a link from the owner you can join again.") }
        return model.db.sharedList(list.id) == nil ? tr("“{0}” and all its tasks will be deleted permanently.", list.title) : tr("“{0}” and all its tasks will be deleted for all members.", list.title)
    }

    private func delete(_ list: String) {
        guard model.db.sharedList(list) != nil else {
            begin()
            return withAnimation { model.edit { $0.deleteList(list) } }
        }
        Task {
            do { try await model.sharing { try await $0.leave(list, keep: false) } } catch { self.error = (error as? APIError ?? .offline).sharingText }
        }
    }
}

/// How many tasks a list has and who shares it
@MainActor func summary(_ db: Database, _ list: String, open: Int, done: Int) -> String {
    let members = db.sharedList(list) == nil ? nil : tr("Members: {0}", db.people(list).count)
    return [taskCount(open), done == 0 ? nil : doneCount(done), members].compactMap { $0 }.joined(separator: " · ")
}

/// Beside the name of a shared list
struct SharedMark: View {
    var body: some View { Image(systemName: "person.2").font(.footnote).foregroundStyle(.secondary).accessibilityLabel(tr("Shared list")) }
}

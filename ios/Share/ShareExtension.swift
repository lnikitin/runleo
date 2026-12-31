import AsterleoCore
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

/// Asterleo in the share sheet of other apps: what they give becomes a task.
@objc(ShareController)
final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        let host = UIHostingController(rootView: ShareScreen(items: items) { [weak self] added in
            if added {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

struct ShareScreen: View {
    let items: [NSExtensionItem]
    /// True if there is a new task
    let close: (Bool) -> Void

    @State private var db = Shared.storage.read()
    @State private var incoming: Incoming?
    @State private var title = ""
    @State private var note = ""
    @State private var list = ""
    @State private var myDay = false
    @State private var adding = false
    @State private var problem: String?

    var body: some View {
        let signedIn = db.hasAccount && Shared.syncer.keys != nil
        NavigationStack {
            Group {
                if !signedIn {
                    ContentUnavailableView(tr("Sign in"), systemImage: "person.crop.circle", description: Text(tr("Open Asterleo and sign in, then share again.")))
                } else if let incoming {
                    form(incoming)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(tr("Add a task"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Cancel"), systemImage: "xmark") { close(false) }.accessibilityIdentifier("shared-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Add"), systemImage: "checkmark") { add() }
                        .disabled(!signedIn || incoming == nil || adding || clean.isEmpty)
                        .accessibilityIdentifier("shared-add")
                }
            }
        }
        .tint(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.3, green: 0.76, blue: 0.71, alpha: 1) : UIColor(red: 0.06, green: 0.46, blue: 0.43, alpha: 1) }))
        .task {
            guard signedIn, incoming == nil else { return }
            let given = await Incoming(items)
            (title, note, list) = (given.title, given.note, db.defaultList?.id ?? "")
            incoming = given
        }
        .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") { close(true) } }
    }

    private func form(_ incoming: Incoming) -> some View {
        Form {
            Section {
                TextField(tr("Add a task"), text: $title, axis: .vertical).font(.headline).lineLimit(1...4).accessibilityIdentifier("shared-title")
                TextField(tr("Add note"), text: $note, axis: .vertical).lineLimit(1...8).accessibilityIdentifier("shared-note")
            }
            if !incoming.files.isEmpty {
                Section(tr("Files")) {
                    ForEach(incoming.files, id: \.self) { f in
                        LabeledContent { Text(sizeLabel(Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))) } label: {
                            Label(f.lastPathComponent, systemImage: "paperclip").lineLimit(1)
                        }
                    }
                }
            }
            Section {
                Picker(selection: $list) {
                    ForEach(db.lists.filter { db.shared[$0.id]?.locked != true }) { Text($0.title).tag($0.id) }
                } label: { Label(tr("List"), systemImage: "list.bullet") }
                Toggle(isOn: $myDay) { Label(tr("Add to My Day"), systemImage: "sun.max") }
            }
        }
        .disabled(adding)
    }

    private var clean: String { String(title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000)) }

    private func add() {
        adding = true
        let name = clean, note = note, list = list, myDay = myDay, files = incoming?.files ?? []
        let made = Shared.storage.edit { db -> String? in
            guard let id = db.addTask(name, list: list.isEmpty ? nil : list, myDay: myDay) else { return nil }
            db.setNote(id, note, from: "")
            return id
        }
        guard let made else { return close(false) }
        Task {
            var said: [String] = []
            for f in files {
                do throws(NoRoom) { try await Shared.syncer.files.add(f, to: made) } catch { said.append(error.text(f.lastPathComponent, Shared.storage.read().room ?? Room())) }
                try? FileManager.default.removeItem(at: f.deletingLastPathComponent())
            }
            WidgetCenter.shared.reloadAllTimelines()
            send()
            if said.isEmpty { close(true) } else { problem = said.joined(separator: "\n") }
        }
    }

    /// iOS gives the extension some more seconds after it has closed. What is not on the server by then is sent by the app.
    private func send() {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "A new task") { expired in
            guard !expired else { return }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                try? await Shared.syncer.sync()
                try? await Shared.syncer.files.send()
                done.signal()
            }
            _ = done.wait(timeout: .now() + 25)
        }
    }
}

/// What another app has given: texts, addresses, files
struct Incoming {
    let title: String, note: String, files: [URL]

    @MainActor init(_ items: [NSExtensionItem]) async {
        var name = "", texts: [String] = [], addresses: [String] = [], files: [URL] = []
        for item in items {
            if name.isEmpty { name = item.attributedTitle?.string ?? "" }
            var own: [String] = []
            for p in item.attachments ?? [] {
                if !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if p.canLoadObject(ofClass: URL.self), let url = await p.address(), !url.isFileURL {
                        addresses.append(url.absoluteString)
                        continue
                    }
                    if p.canLoadObject(ofClass: NSString.self), let text = await p.text() {
                        own.append(text)
                        continue
                    }
                }
                if let file = await p.file() { files.append(file) }
            }
            // A browser gives the title of the page here, and others the same text once more.
            texts += own.isEmpty ? [item.attributedContentText?.string ?? ""] : own
        }
        let body = (texts + addresses.dropFirst()).filter { !$0.isEmpty }.joined(separator: "\n")
        let task = received(title: name, text: String(body.prefix(100_000)), address: addresses.first ?? "")
        title = task.title.isEmpty ? files.first?.deletingPathExtension().lastPathComponent ?? "" : task.title
        (note, self.files) = (task.note, files)
    }
}

@MainActor
private extension NSItemProvider {
    func text() async -> String? {
        await withCheckedContinuation { c in _ = loadObject(ofClass: NSString.self) { text, _ in c.resume(returning: (text as? NSString).map { $0 as String }) } }
    }

    func address() async -> URL? {
        await withCheckedContinuation { c in _ = loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) } }
    }

    /// A copy: iOS takes the file away as soon as it has been given.
    func file() async -> URL? {
        if let type = registeredContentTypes.first(where: { $0.conforms(to: .data) }) {
            return await withCheckedContinuation { c in
                _ = loadFileRepresentation(for: type) { url, _, _ in c.resume(returning: url.flatMap(copied)) }
            }
        }
        return await address().flatMap(copied)
    }
}

private func copied(_ file: URL) -> URL? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true), copy = folder.appendingPathComponent(file.lastPathComponent)
    let allowed = file.startAccessingSecurityScopedResource()
    defer { if allowed { file.stopAccessingSecurityScopedResource() } }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    } catch { return nil }
}

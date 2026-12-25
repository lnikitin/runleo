import RunLeoCore
import SwiftUI

struct ListsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var naming: Naming?
    @State private var name = ""
    @State private var showsSettings = false
    @State private var theming: ViewRef?
    @State private var deleting: TaskList?

    /// What the name in the dialog is for.
    enum Naming: Equatable {
        case newList(group: String?), newGroup, list(String), group(String)
    }

    var body: some View {
        let db = model.db, groups = db.groups
        let known = Set(groups.map(\.id))
        let own = db.lists.filter { !$0.isDefault }
        let counts = Dictionary(grouping: db.open(in: .all), by: \.listID).mapValues(\.count)
        List {
            Section { SyncNotice() }
            Section {
                tiles(db)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            section(own.filter { !known.contains($0.groupID ?? "") }, counts, groups)
            ForEach(groups) { g in
                let isOpen = db.settings["group_\(g.id)"]?.bool != false
                Section {
                    if isOpen { rows(own.filter { $0.groupID == g.id }, counts, groups) }
                } header: { groupHeader(g, isOpen: isOpen) }
            }
        }
        .listSectionSpacing(14)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .refreshable { await model.sync() }
        .navigationTitle(tr("Lists"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(tr("Settings"), systemImage: "gearshape") { showsSettings = true }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(tr("Create group"), systemImage: "folder.badge.plus") { ask(.newGroup) }
                Button(tr("Create list"), systemImage: "plus") { ask(.newList(group: nil)) }
            }
        }
        .sheet(isPresented: $showsSettings) { SettingsScreen() }
        .sheet(item: Binding(get: { theming.map(ThemeTarget.init) }, set: { theming = $0?.view })) { ThemeSheet(view: $0.view) }
        .alert(question, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { what in
            TextField(question, text: $name)
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Save")) { save(what) }
        }
        .confirmationDialog(tr("Delete list?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { list in
            Button(tr("Delete"), role: .destructive) { withAnimation { model.edit { $0.deleteList(list.id) } } }
        } message: { Text(tr("“{0}” and all its tasks will be deleted permanently.", $0.title)) }
    }

    private struct ThemeTarget: Identifiable {
        let view: ViewRef
        var id: ViewRef { view }
    }

    // MARK: Built-in views

    private func tiles(_ db: Database) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            tile(.important, "star", db.open(in: .important).count)
            if let home = db.defaultList { tile(.list(home.id), "house", db.open(in: .list(home.id)).count) }
            tile(.all, "infinity", db.open(in: .all).count)
            tile(.completed, "checkmark.circle", db.done(in: .completed).count)
        }
    }

    private func tile(_ view: ViewRef, _ icon: String, _ count: Int) -> some View {
        Button { router.lists.append(view) } label: {
            VStack(alignment: .leading) {
                HStack {
                    Image(systemName: icon).font(.system(size: 21, weight: .medium)).foregroundStyle(TintStyle(theme: model.db.listTheme(view)))
                    Spacer()
                    Text("\(count)").font(.title2.weight(.semibold)).contentTransition(.numericText())
                }
                Spacer()
                Text(view.title(model.db)).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(14)
            .frame(minHeight: 84)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tile-\(view.kind)")
    }

    // MARK: Lists

    @ViewBuilder private func section(_ lists: [TaskList], _ counts: [String: Int], _ groups: [ListGroup]) -> some View {
        if !lists.isEmpty { Section { rows(lists, counts, groups) } }
    }

    private func rows(_ lists: [TaskList], _ counts: [String: Int], _ groups: [ListGroup]) -> some View {
        ForEach(lists) { l in
            NavigationLink(value: ViewRef.list(l.id)) {
                HStack(spacing: 12) {
                    ThemeSample(theme: model.db.listTheme(.list(l.id)), icon: "list.bullet")
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: 12))
                    Text(l.title).lineLimit(2)
                    Spacer()
                    if let n = counts[l.id] { Text("\(n)").foregroundStyle(.secondary) }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 16))
            .contextMenu { menu(l, groups) }
            .swipeActions { Button(role: .destructive) { deleting = l } label: { Label(tr("Delete list"), systemImage: "trash") }.tint(.red) }
        }
        .onMove { from, to in
            guard let i = from.first, to != i, to != i + 1 else { return }
            model.edit { $0.reorder(.lists, lists, from: i, to: to > i ? to - 1 : to) }
        }
    }

    @ViewBuilder private func menu(_ l: TaskList, _ groups: [ListGroup]) -> some View {
        Button(tr("Theme"), systemImage: "paintpalette") { theming = .list(l.id) }
        Button(tr("Rename"), systemImage: "pencil") { ask(.list(l.id), l.name) }
        if !groups.isEmpty {
            Divider()
            ForEach(groups.filter { $0.id != l.groupID }) { g in
                Button(tr("Move to group “{0}”", g.name), systemImage: "folder") { move(l, g.id) }
            }
            if l.groupID != nil { Button(tr("Remove from group"), systemImage: "folder.badge.minus") { move(l, nil) } }
        }
        Divider()
        Button(tr("Delete list"), systemImage: "trash", role: .destructive) { deleting = l }
    }

    private func move(_ l: TaskList, _ group: String?) {
        withAnimation { model.edit { $0.edit(.lists, l.id, ["group_id": .init(group)]) } }
    }

    private func groupHeader(_ g: ListGroup, isOpen: Bool) -> some View {
        HStack {
            Button { withAnimation { model.edit { $0.set("group_\(g.id)", .bool(!isOpen)) } } } label: {
                HStack {
                    Text(g.name).font(.title3.weight(.semibold)).foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(tr("New list in group"), systemImage: "plus") { ask(.newList(group: g.id)) }
                Button(tr("Rename"), systemImage: "pencil") { ask(.group(g.id), g.name) }
                Button(tr("Ungroup"), systemImage: "folder.badge.minus") { withAnimation { model.edit { $0.deleteGroup(g.id) } } }
            }
        }
        .textCase(nil)
    }

    // MARK: Names

    private var question: String {
        switch naming {
        case .newList: tr("New list")
        case .newGroup: tr("New group")
        case .group: tr("Group name")
        case .list, nil: tr("List name")
        }
    }

    private func ask(_ what: Naming, _ initial: String = "") {
        name = initial
        naming = what
    }

    private func save(_ what: Naming) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        withAnimation { apply(what, text) }
    }

    private func apply(_ what: Naming, _ text: String) {
        switch what {
        case .newList(let group):
            let id = model.edit { $0.addList(text, group: group) }
            router.lists.append(.list(id))
        case .newGroup: model.edit { _ = $0.addGroup(text) }
        case .list(let id): model.rename(.lists, id, text)
        case .group(let id): model.rename(.groups, id, text)
        }
    }
}

struct TintStyle: ShapeStyle {
    let theme: ListTheme
    func resolve(in environment: EnvironmentValues) -> Color { theme.accent(environment.colorScheme) }
}

import AsterleoCore
import SwiftUI

/// Lists on the left, tasks in the middle, the chosen task on the right.
struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            Group {
                if router.query.trimmingCharacters(in: .whitespaces).isEmpty { TaskPane(view: router.view).id(router.view) } else { SearchPane() }
            }
            .overlay(alignment: .bottom) { UndoBar() }
            // It also closes when several tasks are chosen, and then they stay chosen.
            .inspector(isPresented: Binding(get: { router.task != nil }, set: { if !$0, router.task != nil { router.task = nil } })) {
                Group { if let id = router.task { TaskDetails(id: id).id(id) } }
                    .inspectorColumnWidth(min: 270, ideal: 330, max: 480)
            }
        }
        .searchable(text: $router.query, isPresented: $router.searching, placement: .sidebar, prompt: tr("Search"))
        .sheet(item: $router.sheet) { sheet in
            switch sheet {
            case .importing: ImportScreen()
            case .share(let list): ShareSheet(list: list)
            case .join(let invitation): JoinSheet(invitation: invitation) { router.view = .list($0) }
            }
        }
        .modifier(ListNaming(what: $router.naming) { router.view = .list($0) })
        // The list may be deleted on another device.
        .onChange(of: router.view.listID.map { model.db.list($0) == nil } ?? false, initial: true) { _, gone in if gone { router.view = .myDay } }
        .onChange(of: router.chosen.contains { model.db.task($0) == nil }) { _, gone in if gone { router.chosen = router.chosen.filter { model.db.task($0) != nil } } }
        .modifier(TaskQuestions())
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var theming: ViewRef?
    @State private var deleting: TaskList?

    /// The built-in views in the order of their shortcuts.
    static func views(_ db: Database) -> [(view: ViewRef, icon: String)] {
        let views: [(view: ViewRef, icon: String)] = [(.myDay, "sun.max"), (.important, "star"), (.planned, "calendar")] + (db.shared.isEmpty ? [] : [(.assigned, "person")])
            + [(.all, "infinity"), (.completed, "checkmark.circle")]
        return views.filter { db.shows($0.view) } + (db.defaultList.map { [(.list($0.id), "house")] } ?? [])
    }

    var body: some View {
        let db = model.db, groups = db.groups
        let known = Set(groups.map(\.id)), own = db.lists.filter { !$0.isDefault }
        List(selection: Binding(get: { router.view }, set: { if let view = $0 { router.view = view } })) {
            Section {
                ForEach(Self.views(db), id: \.view) { item in
                    row(item.view, count: item.view == .completed ? 0 : db.open(in: item.view).count) {
                        Image(systemName: item.icon).foregroundStyle(TintStyle(theme: db.listTheme(item.view)))
                    }
                    .accessibilityIdentifier("view-\(item.view.kind)")
                }
            }
            Section(tr("Lists")) { lists(own.filter { !known.contains($0.groupID ?? "") }, groups) }
            ForEach(groups) { group in
                Section(isExpanded: isOpen(group)) { lists(own.filter { $0.groupID == group.id }, groups) } header: {
                    Text(group.name).contextMenu {
                        Button(tr("New list in group"), systemImage: "plus") { router.naming = .newList(group: group.id) }
                        Button(tr("Rename"), systemImage: "pencil") { router.naming = .group(group) }
                        Button(tr("Ungroup"), systemImage: "folder.badge.minus") { withAnimation { model.edit { $0.deleteGroup(group.id) } } }
                    }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                SyncNotice().font(.callout)
                HStack {
                    Button(tr("New list"), systemImage: "plus") { router.naming = .newList(group: nil) }.accessibilityIdentifier("new-list")
                    Spacer()
                    Button(tr("Create group"), systemImage: "folder.badge.plus") { router.naming = .newGroup }.labelStyle(.iconOnly).help(tr("Create group"))
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .modifier(ListDeleting(list: $deleting))
    }

    private func isOpen(_ group: ListGroup) -> Binding<Bool> {
        Binding(get: { model.db.settings["group_\(group.id)"]?.bool != false }, set: { open in model.edit { $0.set("group_\(group.id)", .bool(open)) } })
    }

    private func row(_ view: ViewRef, count: Int, @ViewBuilder icon: () -> some View) -> some View {
        Label {
            HStack {
                Text(view.title(model.db)).lineLimit(1)
                if let list = view.listID, model.db.sharedList(list) != nil {
                    Spacer(minLength: 4)
                    SharedMark()
                }
            }
        } icon: { icon() }
            .badge(count)
            .tag(view)
    }

    private func lists(_ lists: [TaskList], _ groups: [ListGroup]) -> some View {
        ForEach(lists) { list in
            row(.list(list.id), count: model.db.open(in: .list(list.id)).count) {
                ThemeSample(theme: model.db.listTheme(.list(list.id))).frame(width: 18, height: 18).clipShape(.rect(cornerRadius: 5))
            }
            .contextMenu { menu(list, groups) }
            .popover(isPresented: Binding(get: { theming == .list(list.id) }, set: { if !$0 { theming = nil } }), arrowEdge: .trailing) { ThemeSheet(view: .list(list.id)) }
            .dropDestination(for: String.self) { ids, _ in
                let tasks = ids.filter { model.db.task($0) != nil }
                withAnimation { model.edit { db in tasks.forEach { db.edit(.tasks, $0, ["list_id": .string(list.id)]) } } }
                return !tasks.isEmpty
            }
        }
        .onMove { from, to in
            guard let i = from.first, to != i, to != i + 1 else { return }
            model.edit { $0.reorder(.lists, lists, from: i, to: to > i ? to - 1 : to) }
        }
    }

    @ViewBuilder private func menu(_ list: TaskList, _ groups: [ListGroup]) -> some View {
        ShareListButton(list: list.id) { router.sheet = .share(list.id) }
        Button(tr("Rename"), systemImage: "pencil") { router.naming = .list(list) }
        Button(tr("Theme"), systemImage: "paintpalette") { theming = .list(list.id) }
        if !groups.isEmpty {
            Divider()
            ForEach(groups.filter { $0.id != list.groupID }) { group in
                Button(tr("Move to group “{0}”", group.name), systemImage: "folder") { move(list, group.id) }
            }
            if list.groupID != nil { Button(tr("Remove from group"), systemImage: "folder.badge.minus") { move(list, nil) } }
        }
        Divider()
        DeleteListButton(list: list.id) { deleting = list }
    }

    private func move(_ list: TaskList, _ group: String?) {
        withAnimation { model.edit { $0.edit(.lists, list.id, ["group_id": .init(group)]) } }
    }
}

struct SearchPane: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        let text = router.query.trimmingCharacters(in: .whitespaces), found = model.db.search(text)
        List(selection: $router.chosen) {
            if !found.tasks.isEmpty {
                Section(tr("Tasks")) { ForEach(found.tasks) { TaskCard(task: $0, view: .completed, theme: .teal, query: text) } }
            }
            if !found.inside.isEmpty {
                Section(tr("In steps and notes")) {
                    ForEach(found.inside, id: \.task.id) { TaskCard(task: $0.task, view: .completed, theme: .teal, found: $0.text, query: text) }
                }
            }
        }
        .overlay { if found.tasks.isEmpty, found.inside.isEmpty { ContentUnavailableView(tr("Nothing found"), systemImage: "magnifyingglass") } }
        .navigationTitle(tr("Search"))
    }
}

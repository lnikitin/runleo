import AsterleoCore
import SwiftUI

struct ListsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var naming: ListNaming.What?
    @State private var showsSettings = false
    @State private var theming: ViewRef?
    @State private var deleting: TaskList?
    @State private var sharing: TaskList?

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
                Button(tr("Create group"), systemImage: "folder.badge.plus") { naming = .newGroup }
                Button(tr("Create list"), systemImage: "plus") { naming = .newList(group: nil) }
            }
        }
        .sheet(isPresented: $showsSettings) { SettingsScreen() }
        .sheet(item: Binding(get: { theming.map(ThemeTarget.init) }, set: { theming = $0?.view })) { ThemeSheet(view: $0.view) }
        .modifier(ListNaming(what: $naming) { router.lists.append(.list($0)) })
        .sheet(item: $sharing) { ShareSheet(list: $0.id) }
        .modifier(ListDeleting(list: $deleting))
    }

    private struct ThemeTarget: Identifiable {
        let view: ViewRef
        var id: ViewRef { view }
    }

    // MARK: Built-in views

    private func tiles(_ db: Database) -> some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                if db.shows(.important) { tile(.important, "star", db.open(in: .important).count) }
                if let home = db.defaultList { tile(.list(home.id), "house", db.open(in: .list(home.id)).count) }
                if db.shows(.all) { tile(.all, "infinity", db.open(in: .all).count) }
                if db.shows(.completed) { tile(.completed, "checkmark.circle", db.done(in: .completed).count) }
            }
            if !db.shared.isEmpty, db.shows(.assigned) { tile(.assigned, "person", db.open(in: .assigned).count) }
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
            .background(Color.plate, in: .rect(cornerRadius: 22))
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
                    if model.db.sharedList(l.id) != nil { SharedMark() }
                    if let n = counts[l.id] { Text("\(n)").foregroundStyle(.secondary) }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 16))
            .contextMenu { menu(l, groups) }
            .swipeActions { DeleteListButton(list: l.id) { deleting = l }.tint(.red) }
        }
        .onMove { from, to in
            guard let i = from.first, to != i, to != i + 1 else { return }
            model.edit { $0.reorder(.lists, lists, from: i, to: to > i ? to - 1 : to) }
        }
    }

    @ViewBuilder private func menu(_ l: TaskList, _ groups: [ListGroup]) -> some View {
        ShareListButton(list: l.id) { sharing = l }
        Button(tr("Theme"), systemImage: "paintpalette") { theming = .list(l.id) }
        Button(tr("Rename"), systemImage: "pencil") { naming = .list(l) }
        if !groups.isEmpty {
            Divider()
            ForEach(groups.filter { $0.id != l.groupID }) { g in
                Button(tr("Move to group “{0}”", g.name), systemImage: "folder") { move(l, g.id) }
            }
            if l.groupID != nil { Button(tr("Remove from group"), systemImage: "folder.badge.minus") { move(l, nil) } }
        }
        Divider()
        DeleteListButton(list: l.id) { deleting = l }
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
                Button(tr("New list in group"), systemImage: "plus") { naming = .newList(group: g.id) }
                Button(tr("Rename"), systemImage: "pencil") { naming = .group(g) }
                Button(tr("Ungroup"), systemImage: "folder.badge.minus") { withAnimation { model.edit { $0.deleteGroup(g.id) } } }
            }
        }
        .textCase(nil)
    }
}

import RunLeoCore
import SwiftUI

/// My Day, Important, All, Completed or one list.
struct TaskListScreen: View {
    let view: ViewRef

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var titleHidden = false
    @State private var showsThemes = false
    @State private var showsSuggestions = false
    @State private var importing = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""

    private var theme: ListTheme { model.db.listTheme(view) }
    private var list: TaskList? { view.listID.flatMap(model.db.list) }

    var body: some View {
        tasks
            .listSectionSpacing(10)
            .contentMargins(.top, 0, for: .scrollContent)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background { Backdrop(theme: theme) }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { _, hidden in
                withAnimation(.easeOut(duration: 0.15)) { titleHidden = hidden }
            }
            .refreshable { await model.sync() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(theme.bars(scheme), for: .navigationBar)
            .toolbar { toolbar(theme, list) }
            .sheet(isPresented: $showsThemes) { ThemeSheet(view: view) }
            .sheet(isPresented: $showsSuggestions) { SuggestionsSheet() }
            .sheet(isPresented: $importing) { ImportScreen() }
            .modifier(ListDialogs(list: list, renaming: $renaming, deleting: $deleting, name: $name))
            .onChange(of: view.listID != nil && list == nil) { _, gone in if gone { dismiss() } }  // deleted on another device
    }

    private var tasks: some View {
        let db = model.db, theme = theme, list = list
        let open = db.open(in: view, today: model.today), done = db.done(in: view, today: model.today)
        return List {
            header(theme, open: open.count, done: done.count, list: list)
            if open.isEmpty, done.isEmpty { empty(theme) }
            switch view {
            case .all: sections(open, theme) { db.list($0.listID)?.title ?? "" }
            case .completed: sections(done, theme) { Day($0.completed).text(today: model.today) }
            default:
                Section {
                    ForEach(open) { TaskRow(task: $0, view: view, theme: theme) }
                        .onMove(perform: list?.sort == nil ? { move(open, $0, $1) } : nil)
                }
            }
            if view != .completed, !done.isEmpty, list?.showCompleted != false { finished(done, theme) }
        }
    }

    private func header(_ theme: ListTheme, open: Int, done: Int, list: TaskList?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                Text(view.title(model.db)).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Group {
                    if view == .myDay {
                        Text(model.today.fullText)
                    } else if view.listID != nil {
                        Text(done == 0 ? taskCount(open) : "\(taskCount(open)) · \(doneCount(done))")
                    }
                }
                .font(.subheadline.weight(.medium))
                if let list, let sort = list.sort {
                    Button { model.edit { $0.edit(.lists, list.id, ["sort_by": nil]) } } label: {
                        Label(tr("Sorted: {0}", sort.label.inPhrase), systemImage: "xmark.circle.fill")
                            .font(.subheadline).labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                    .accessibilityHint(tr("Clear sorting"))
                }
                SyncNotice().font(.subheadline).buttonStyle(.plain).padding(.top, 8)
            }
            .foregroundStyle(theme.foreground(scheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// Consecutive tasks with the same title form a section.
    @ViewBuilder
    private func sections(_ tasks: [TaskItem], _ theme: ListTheme, by title: (TaskItem) -> String) -> some View {
        let groups = tasks.reduce(into: [(title: String, tasks: [TaskItem])]()) { out, t in
            let name = title(t)
            if out.last?.title == name { out[out.count - 1].tasks.append(t) } else { out.append((name, [t])) }
        }
        ForEach(groups, id: \.tasks[0].id) { group in
            Section {
                ForEach(group.tasks) { TaskRow(task: $0, view: view, theme: theme) }
            } header: { SectionTitle(text: group.title, theme: theme) }
        }
    }

    private func finished(_ done: [TaskItem], _ theme: ListTheme) -> some View {
        let isOpen = model.db.settings["done_open"]?.bool != false
        return Section {
            Button { withAnimation { model.edit { $0.set("done_open", .bool(!isOpen)) } } } label: {
                HStack {
                    Text(tr("Completed")).fontWeight(.semibold)
                    Spacer()
                    Text("\(done.count)").foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .font(.subheadline)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(theme.card(scheme))
            if isOpen { ForEach(done) { TaskRow(task: $0, view: view, theme: theme) } }
        }
    }

    private func empty(_ theme: ListTheme) -> some View {
        let (title, text, icon) = switch view {
        case .myDay: (tr("Plan your day"), tr("Add the tasks you want to work on today. Tomorrow the list starts fresh."), "sun.max")
        case .important: (tr("No important tasks"), tr("Star a task and it will appear here."), "star")
        case .completed: (tr("Nothing completed yet"), tr("Completed tasks appear here."), "checkmark.circle")
        default: (tr("The list is empty"), tr("Add your first task with the button below."), "checklist")
        }
        return Section {
            ContentUnavailableView { Label(title, systemImage: icon) } description: { Text(text) } actions: {
                if view == .myDay, !model.db.suggestions(today: model.today).isEmpty {
                    Button(tr("Suggestions")) { showsSuggestions = true }.buttonStyle(.bordered)
                }
                if view == .myDay, model.db.tasks.isEmpty {
                    Button(tr("Import from Microsoft To Do")) { importing = true }.buttonStyle(.bordered).accessibilityIdentifier("import")
                }
            }
            .padding(.vertical, 8)
            .listRowBackground(theme.card(scheme))
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ theme: ListTheme, _ list: TaskList?) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(view.title(model.db)).font(.headline).foregroundStyle(theme.foreground(scheme)).lineLimit(1)
                .opacity(titleHidden ? 1 : 0).accessibilityHidden(!titleHidden)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if view == .myDay {
                Button { showsSuggestions = true } label: { BarIcon(tr("Suggestions"), "lightbulb", theme) }
            }
            if let list {
                Menu {
                    Picker(tr("Sort"), selection: Binding(get: { list.sort }, set: { v in
                        withAnimation { model.edit { $0.edit(.lists, list.id, ["sort_by": .init(v?.rawValue)]) } }
                    })) {
                        Text(tr("Custom order")).tag(Optional<TaskSort>.none)
                        ForEach(TaskSort.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                } label: { BarIcon(tr("Sort"), "arrow.up.arrow.down", theme) }
                Menu {
                    Button(tr("Theme"), systemImage: "paintpalette") { showsThemes = true }
                    Button(list.showCompleted ? tr("Hide completed") : tr("Show completed"), systemImage: list.showCompleted ? "eye.slash" : "eye") {
                        withAnimation { model.edit { $0.edit(.lists, list.id, ["show_completed": .bool(!list.showCompleted)]) } }
                    }
                    if !list.isDefault {
                        Button(tr("Rename"), systemImage: "pencil") {
                            name = list.name
                            renaming = true
                        }
                        Divider()
                        Button(tr("Delete list"), systemImage: "trash", role: .destructive) { deleting = true }
                    }
                } label: { BarIcon(tr("List options"), "ellipsis", theme) }
            } else {
                Menu {
                    Button(tr("Theme"), systemImage: "paintpalette") { showsThemes = true }
                } label: { BarIcon(tr("List options"), "ellipsis", theme) }
            }
        }
    }

    private func move(_ shown: [TaskItem], _ from: IndexSet, _ to: Int) {
        guard let i = from.first, to != i, to != i + 1 else { return }
        model.edit { $0.reorder(.tasks, shown, from: i, to: to > i ? to - 1 : to) }
    }
}

/// Renaming and deleting a list.
private struct ListDialogs: ViewModifier {
    let list: TaskList?
    @Binding var renaming: Bool
    @Binding var deleting: Bool
    @Binding var name: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .alert(tr("List name"), isPresented: $renaming) {
                TextField(tr("List name"), text: $name)
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Save")) { model.rename(.lists, list?.id, name) }
            }
            .confirmationDialog(tr("Delete list?"), isPresented: $deleting, titleVisibility: .visible) {
                Button(tr("Delete"), role: .destructive) {
                    dismiss()
                    if let list { model.edit { $0.deleteList(list.id) } }
                }
            } message: { Text(tr("“{0}” and all its tasks will be deleted permanently.", list?.title ?? "")) }
    }
}

/// A white icon above a picture. The tint of a whole menu would also color the items in it.
struct BarIcon: View {
    let title: String
    let icon: String
    let theme: ListTheme
    @Environment(\.colorScheme) private var scheme

    init(_ title: String, _ icon: String, _ theme: ListTheme) { (self.title, self.icon, self.theme) = (title, icon, theme) }

    var body: some View { Label(title, systemImage: icon).foregroundStyle(theme.foreground(scheme)) }
}

struct SectionTitle: View {
    let text: String
    let theme: ListTheme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let plate = theme.kind == .picture
        Text(text)
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
            .foregroundStyle(theme.foreground(scheme))
            .padding(.horizontal, plate ? 10 : 0)
            .padding(.vertical, plate ? 4 : 0)
            .background(plate ? Color.black.opacity(0.5) : .clear, in: .capsule)
    }
}

extension TaskSort {
    var label: String {
        switch self {
        case .important: tr("By importance")
        case .due: tr("By due date")
        case .my_day: tr("Added to My Day")
        case .title: tr("Alphabetically")
        case .created: tr("By creation date")
        }
    }
}

extension AppModel {
    func rename(_ table: DataTable, _ id: String?, _ name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        if let id, !name.isEmpty { edit { $0.edit(table, id, ["name": .string(name)]) } }
    }
}

/// Tasks that may be worth adding to My Day.
struct SuggestionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = model.db.suggestions(today: model.today)
        NavigationStack {
            List {
                section(tr("Due today or earlier"), s.due)
                section(tr("Not finished on previous days"), s.earlier)
                section(tr("Recently added"), s.recent)
            }
            .overlay { if s.isEmpty { ContentUnavailableView(tr("No suggestions"), systemImage: "lightbulb") } }
            .navigationTitle(tr("Suggestions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func section(_ title: String, _ tasks: [TaskItem]) -> some View {
        if !tasks.isEmpty {
            Section(title) {
                ForEach(tasks) { t in
                    Button { withAnimation { model.edit { $0.setMyDay(t.id, true) } } } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(t.title).foregroundStyle(.primary)
                                Text([model.db.list(t.listID)?.title, t.due?.text(today: model.today)].compactMap(\.self).joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tr("Add to My Day"))
                }
            }
        }
    }
}

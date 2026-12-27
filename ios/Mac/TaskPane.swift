import AsterleoCore
import SwiftUI

/// The tasks of a view on its background.
struct TaskPane: View {
    let view: ViewRef

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    @State private var showsThemes = false
    @State private var showsSuggestions = false
    @State private var deleting: TaskList?

    var body: some View {
        @Bindable var router = router
        let db = model.db, theme = db.listTheme(view), list = view.listID.flatMap(db.list)
        let open = db.open(in: view, today: model.today), done = db.done(in: view, today: model.today)
        List(selection: $router.chosen) {
            header(theme, open: open.count, done: done.count, list: list)
            if db.shared[list?.id ?? ""]?.locked == true {
                LockedNotice().padding(10).frame(maxWidth: .infinity, alignment: .leading).background(theme.card(scheme), in: .rect(cornerRadius: 9)).listRowSeparator(.hidden).selectionDisabled()
            }
            switch view {
            case .planned: sections(open, theme) { $0.due! < model.today ? tr("Overdue") : $0.due!.text(today: model.today) }
            case .all: sections(open, theme) { db.list($0.listID)?.title ?? "" }
            case .completed: sections(done, theme) { Day($0.completed).text(today: model.today) }
            default:
                ForEach(open) { TaskCard(task: $0, view: view, theme: theme) }
                    .onMove(perform: list?.sort == nil ? { move(open, $0, $1) } : nil)
            }
            if view != .completed, !done.isEmpty, list?.showCompleted != false { finished(done, theme) }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .overlay { if open.isEmpty, done.isEmpty { empty(theme) } }
        .safeAreaBar(edge: .bottom) { if view != .completed, view != .assigned { AddBar(view: view) } }
        .background { Backdrop(theme: theme) }
        .navigationTitle(view.title(db))
        .toolbar(removing: .title)
        .toolbar { toolbar(theme, list) }
        .modifier(ListDeleting(list: $deleting))
    }

    private func header(_ theme: ListTheme, open: Int, done: Int, list: TaskList?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(view.title(model.db)).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Group {
                if view == .myDay {
                    Text(model.today.fullText)
                } else if let id = view.listID {
                    Text(summary(model.db, id, open: open, done: done))
                }
            }
            .font(.title3)
            if let list, let sort = list.sort {
                Button { withAnimation { model.edit { $0.edit(.lists, list.id, ["sort_by": nil]) } } } label: {
                    Label(tr("Sorted: {0}", sort.label.inPhrase), systemImage: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .help(tr("Clear sorting"))
            }
        }
        .foregroundStyle(theme.foreground(scheme))
        .padding(.bottom, 10)
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }

    @ViewBuilder
    private func sections(_ tasks: [TaskItem], _ theme: ListTheme, by title: (TaskItem) -> String) -> some View {
        ForEach(grouped(tasks, by: title), id: \.tasks[0].id) { group in
            Section {
                ForEach(group.tasks) { TaskCard(task: $0, view: view, theme: theme) }
            } header: { SectionTitle(text: group.title, theme: theme) }
        }
    }

    @ViewBuilder private func finished(_ done: [TaskItem], _ theme: ListTheme) -> some View {
        let isOpen = model.db.settings["done_open"]?.bool != false
        Button { withAnimation { model.edit { $0.set("done_open", .bool(!isOpen)) } } } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                Text(tr("Completed")).fontWeight(.semibold)
                Text("\(done.count)")
            }
            .foregroundStyle(theme.foreground(scheme))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.kind == .picture ? Color.black.opacity(0.4) : theme.foreground(scheme).opacity(0.12), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .listRowSeparator(.hidden)
        .selectionDisabled()
        if isOpen { ForEach(done) { TaskCard(task: $0, view: view, theme: theme) } }
    }

    private func empty(_ theme: ListTheme) -> some View {
        let (title, text, icon) = switch view {
        case .myDay: (tr("Plan your day"), tr("Add the tasks you want to work on today. Tomorrow the list starts fresh."), "sun.max")
        case .important: (tr("No important tasks"), tr("Star a task and it will appear here."), "star")
        case .planned: (tr("Nothing planned"), tr("Tasks with a due date appear here."), "calendar")
        case .assigned: (tr("Nothing assigned to you"), tr("Tasks from shared lists that are assigned to you appear here."), "person")
        case .completed: (tr("Nothing completed yet"), tr("Completed tasks appear here."), "checkmark.circle")
        default: (tr("The list is empty"), tr("Add your first task below."), "checklist")
        }
        return ContentUnavailableView { Label(title, systemImage: icon) } description: { Text(text) } actions: {
            if view == .myDay, !model.db.suggestions(today: model.today).isEmpty { Button(tr("Suggestions")) { showsSuggestions = true } }
            if model.db.tasks.isEmpty { Button(tr("Import from Microsoft To Do")) { router.sheet = .importing }.accessibilityIdentifier("import") }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: 380)
        .background(theme.card(scheme), in: .rect(cornerRadius: 20))
    }

    @ToolbarContentBuilder
    private func toolbar(_ theme: ListTheme, _ list: TaskList?) -> some ToolbarContent {
        ToolbarItemGroup {
            if view == .myDay {
                Button(tr("Suggestions"), systemImage: "lightbulb") { showsSuggestions = true }
                    .help(tr("Suggestions"))
                    .popover(isPresented: $showsSuggestions, arrowEdge: .bottom) { SuggestionsSheet() }
            }
            if let list {
                if !list.isDefault { ShareListButton(list: list.id) { router.sheet = .share(list.id) }.help(tr("Share list")).accessibilityIdentifier("share") }
                Menu(tr("Sort"), systemImage: "arrow.up.arrow.down") {
                    Picker(tr("Sort"), selection: Binding(get: { list.sort }, set: { v in
                        withAnimation { model.edit { $0.edit(.lists, list.id, ["sort_by": .init(v?.rawValue)]) } }
                    })) {
                        Text(tr("Custom order")).tag(Optional<TaskSort>.none)
                        ForEach(TaskSort.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                .help(tr("Sort"))
            }
            Button(tr("Theme"), systemImage: "paintpalette") { showsThemes = true }
                .help(tr("Theme"))
                .popover(isPresented: $showsThemes, arrowEdge: .bottom) { ThemeSheet(view: view) }
            if let list {
                Menu(tr("List options"), systemImage: "ellipsis") {
                    Button(list.showCompleted ? tr("Hide completed") : tr("Show completed"), systemImage: list.showCompleted ? "eye.slash" : "eye") {
                        withAnimation { model.edit { $0.edit(.lists, list.id, ["show_completed": .bool(!list.showCompleted)]) } }
                    }
                    if !list.isDefault {
                        Button(tr("Rename"), systemImage: "pencil") { router.naming = .list(list) }
                        Divider()
                        DeleteListButton(list: list.id) { deleting = list }
                    }
                }
                .help(tr("List options"))
            }
        }
    }

    private func move(_ shown: [TaskItem], _ from: IndexSet, _ to: Int) {
        guard let i = from.first, to != i, to != i + 1 else { return }
        model.edit { $0.reorder(.tasks, shown, from: i, to: to > i ? to - 1 : to) }
    }
}

/// A task in any list. The list itself draws the chosen one.
struct TaskCard: View {
    let task: TaskItem
    let view: ViewRef
    let theme: ListTheme
    var found: String?
    var query = ""

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let chosen = router.chosen.contains(task.id), accent = chosen && prominence == .increased ? .white : theme.accent(scheme)
        HStack(spacing: 6) {
            DoneButton(title: task.title, done: task.isDone, color: accent) { withAnimation { model.edit { $0.setDone(task.id, !task.isDone) } } }
            TaskText(task: task, view: view, found: found, query: query).frame(maxWidth: .infinity, alignment: .leading)
            WhoMark(task: task, view: view)
            StarButton(task: task, color: accent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 42)
        .background { if !chosen { RoundedRectangle(cornerRadius: 9).fill(theme.card(scheme)) } }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 1.5, leading: 0, bottom: 1.5, trailing: 0))
        // A click on one of the chosen tasks is about all of them.
        .contextMenu { TaskMenu(tasks: chosen ? model.db.tasks.filter { router.chosen.contains($0.id) } : [task]) }
        .itemProvider { NSItemProvider(object: task.id as NSString) }  // onto a list on the left
        .tag(task.id)
        .accessibilityElement(children: .contain)
    }
}

/// A new task in the list that is open. Its details appear when there is a text.
struct AddBar: View {
    let view: ViewRef
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var title = ""
    @State private var due: Day?
    @State private var reminder: Date?
    @State private var rule: Recurrence?
    @State private var picking: Picking?
    @State private var picked: String?
    /// The member that Return takes, and the text for which the user wants no members
    @State private var marked = 0
    @State private var ignored: String?
    @FocusState private var focused: Bool

    private var shared: String? { view.listID.flatMap(model.db.sharedList) }
    /// The members of another list have other ids.
    private var who: Person? { shared.flatMap { model.db.people($0).first { $0.id == picked } } }
    /// “@” and the beginning of a name
    private var meant: (rest: String, found: [Person])? { title == ignored ? nil : shared.flatMap { mention(title, model.db.people($0)) } }

    private var clean: String { String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let meant { members(meant.found) }
            bar
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private func members(_ found: [Person]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(found.prefix(8).enumerated()), id: \.element.id) { i, p in
                Button { choose(p) } label: {
                    HStack(spacing: 10) {
                        Face(person: p)
                        Text(p.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                    .background(i == mark(found) ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mention")
            }
        }
        .padding(6)
        .frame(width: 240)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func mark(_ found: [Person]) -> Int { min(marked, min(found.count, 8) - 1) }

    private func choose(_ p: Person) {
        guard let meant else { return }
        (picked, marked, title) = (p.id, 0, meant.rest.isEmpty ? "" : meant.rest + " ")
        focused = true
    }

    private func step(_ by: Int) -> KeyPress.Result {
        guard let meant else { return .ignored }
        let n = min(meant.found.count, 8)
        marked = (mark(meant.found) + by + n) % n
        return .handled
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").foregroundStyle(.tint).fontWeight(.semibold)
            TextField(tr("Add a task"), text: $title)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(add)
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.downArrow) { step(1) }
                .onKeyPress(.tab) {
                    guard let meant else { return .ignored }
                    choose(meant.found[mark(meant.found)])
                    return .handled
                }
                .onExitCommand {
                    if meant != nil {
                        ignored = title
                        return
                    }
                    clear()
                    focused = false
                }
                .accessibilityIdentifier("new-task")
            if !clean.isEmpty {
                choice("calendar", tr("Due date"), due?.text(today: model.today)) { DueChoices(current: due) { due = $0 } pick: { picking = .due } }
                choice("bell", tr("Reminder"), reminder?.reminderText(today: model.today)) { ReminderChoices(current: reminder) { reminder = $0 } pick: { picking = .reminder } }
                choice("repeat", tr("Repeat"), rule?.label) { RepeatChoices(current: rule) { rule = $0 } pick: { picking = .recurrence } }
                if let shared { choice("person.badge.plus", tr("Assign to"), who?.title) { AssignChoices(list: shared, current: who?.id) { picked = $0 } } }
                Button(tr("Add"), action: add).buttonStyle(.glassProminent)
            }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .onChange(of: router.adding) { focused = true }
        .sheet(item: $picking) { what in
            PickerSheet(what, due: due, reminder: reminder, rule: rule) { date, value in
                switch what {
                case .due: due = Day(date)
                case .reminder: reminder = date
                case .recurrence: rule = value
                }
            }
        }
    }

    private func choice(_ icon: String, _ name: String, _ value: String?, @ViewBuilder items: () -> some View) -> some View {
        Menu(content: items) {
            if let value { Label(value, systemImage: icon).labelStyle(.titleAndIcon) } else { Label(name, systemImage: icon).labelStyle(.iconOnly) }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(.body)
        .help(name)
    }

    private func clear() { (title, due, reminder, rule, picked, marked) = ("", nil, nil, nil, nil, 0) }

    private func add() {
        if let meant { return choose(meant.found[mark(meant.found)]) }
        guard !clean.isEmpty else { return }
        withAnimation {
            _ = model.edit {
                $0.addTask(clean, list: view.listID, important: view == .important, myDay: view == .myDay,
                           due: due ?? (view == .planned ? model.today : nil), reminder: reminder, recurrence: rule, assignee: who?.id)
            }
        }
        clear()
        focused = true
    }
}

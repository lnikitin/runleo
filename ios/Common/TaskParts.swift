import AsterleoCore
import SwiftUI

struct DoneButton: View {
    let title: String
    let done: Bool
    let color: Color
    /// A finger needs more room than a pointer.
    #if os(iOS)
    static let size = 24.0, room = 44.0
    #else
    static let size = 18.0, room = 28.0
    #endif
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: Self.size, weight: .light))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.room, height: Self.room)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? tr("Mark as not completed") : tr("Mark as completed"))
        .accessibilityValue(title)
    }
}

struct StarButton: View {
    let task: TaskItem
    let color: Color
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { withAnimation { model.edit { $0.setImportant(task.id, !task.isImportant) } } } label: {
            Image(systemName: task.isImportant ? "star.fill" : "star")
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: DoneButton.room, height: DoneButton.room)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(task.isImportant ? tr("Remove importance") : tr("Mark as important"))
    }
}

/// A member of a shared list. `about` says what they have to do with the task.
struct Face: View {
    let person: Person
    var size = 24.0
    var about: String?
    /// White text is readable on them.
    static let colors: [UInt32] = [0x0F766E, 0x4A6FB5, 0x7A5DA8, 0xB34D78, 0xB4483C, 0xAF5F21, 0x3F7D46, 0x5B6673]

    var body: some View {
        Text(person.title.prefix(1).uppercased())
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: Self.colors[person.tone]), in: .circle)
            .help(about ?? "")
            .accessibilityLabel(about ?? "")
            .accessibilityHidden(about == nil)
    }
}

/// Who should do the task or has done it
struct WhoMark: View {
    let task: TaskItem
    let view: ViewRef
    @Environment(AppModel.self) private var model

    var body: some View {
        if let who = model.db.completer(task) {
            Face(person: who, about: tr("Completed: {0}", who.title))
        } else if view != .assigned, let who = model.db.assignee(task) {
            Face(person: who, about: tr("Assigned to {0}", who.title))
        }
    }
}

extension AppModel {
    /// When the task was created, or when it was completed and by whom
    func history(of t: TaskItem) -> String {
        guard t.isDone else { return tr("Created: {0}", t.created.formatted(Date.FormatStyle(locale: appLocale).day().month(.wide).year())) }
        return tr("Completed: {0}", [Day(t.completed).text(today: today).inPhrase, db.completer(t)?.title].compactMap(\.self).joined(separator: ", "))
    }
}

/// The title of a task and everything worth knowing about it.
struct TaskText: View {
    let task: TaskItem
    let view: ViewRef
    /// Text found by the search in a step or a note.
    var found: String?
    var query = ""
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(highlighted(task.title))
                .strikethrough(task.isDone)
                .foregroundStyle(task.isDone ? .secondary : .primary)
            if let found {
                Text(highlighted(found)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            } else if let details {
                details.font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    /// All of it in one line
    private var details: Text? {
        var parts: [Text] = []
        if view != .myDay, view != .planned, model.db.isInMyDay(task, today: model.today) { parts.append(Text("\(Image(systemName: "sun.max")) \(tr("My Day"))")) }
        let reminder = task.isDone ? nil : task.reminder
        if let due = task.due {
            let late = !task.isDone && due < model.today
            // Plans already show the day in the section title.
            if view != .planned || late {
                let text = Text(due.text(today: model.today))
                parts.append(late ? text.foregroundStyle(.red) : text)
            }
        }
        if let reminder { parts.append(Text("\(Image(systemName: "bell")) \(reminder.reminderText(today: view == .planned ? task.due ?? model.today : model.today))")) }
        if let rule = task.recurrence { parts.append(Text("\(Image(systemName: "repeat")) \(rule.label)")) }
        let steps = model.steps[task.id] ?? []
        if !steps.isEmpty { parts.append(Text(tr("{0} of {1}", steps.filter(\.isDone).count, steps.count))) }
        if view.listID == nil, view != .all, let list = model.db.list(task.listID) { parts.append(Text(list.title)) }
        for c in task.categories {
            parts.append(Text("\(Text(Image(systemName: "circle.fill")).font(.system(size: 8)).foregroundStyle(Color(hex: Face.colors[categoryTone(c)]))) \(c)"))
        }
        var signs: [Text] = []
        if task.hasFiles { signs.append(Text("\(Image(systemName: "paperclip"))").accessibilityLabel(tr("Files"))) }
        if !task.note.isEmpty { signs.append(Text("\(Image(systemName: "text.alignleft"))").accessibilityLabel(tr("Note"))) }
        guard let first = parts.first ?? signs.first else { return nil }
        // Hard spaces: a new line starts neither with a dot nor with a lonely sign.
        let line = parts.dropFirst().reduce(first) { Text("\($0)\u{A0}· \($1)") }
        return signs.dropFirst(parts.isEmpty ? 1 : 0).reduce(line) { Text("\($0)\u{A0}·\u{A0}\($1)") }
    }

    private func highlighted(_ text: String) -> AttributedString {
        var s = AttributedString(text)
        if !query.isEmpty, let range = s.range(of: query, options: .caseInsensitive) {
            s[range].backgroundColor = Color.brand.opacity(0.2)
        }
        return s
    }
}

/// What can be done with one or several tasks from a list
struct TaskMenu: View {
    let tasks: [TaskItem]
    /// Begins to choose several tasks
    var select: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        let inMyDay = tasks.allSatisfy { model.db.isInMyDay($0, today: model.today) }
        Button(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), systemImage: "sun.max") { edit { $0.setMyDay($1.id, !inMyDay, today: model.today) } }
        DoneItems(tasks: tasks)
        Divider()
        Button(tr("Due today"), systemImage: "calendar") { edit { $0.setDue($1.id, model.today) } }
        Button(tr("Due tomorrow"), systemImage: "calendar.badge.clock") { edit { $0.setDue($1.id, model.today + 1) } }
        if tasks.contains(where: { $0.due != nil }) { Button(tr("Remove due date"), systemImage: "calendar.badge.minus") { edit { $0.setDue($1.id, nil) } } }
        Divider()
        MoreItems(tasks: tasks)
        Menu(tr("Move to…"), systemImage: "folder") { MoveItems(tasks: tasks) }
        if let select { Button(tr("Select tasks"), systemImage: "checkmark.circle.badge.plus", action: select) }
        Button(tasks.count > 1 ? tr("Delete") : tr("Delete task"), systemImage: "trash", role: .destructive) { model.delete(tasks) }
    }

    private func edit(_ body: (inout Database, TaskItem) -> Void) { withAnimation { model.edit { db in tasks.forEach { body(&db, $0) } } } }
}

/// Completed or not, important or not
struct DoneItems: View {
    let tasks: [TaskItem]
    var after: () -> Void = {}
    @Environment(AppModel.self) private var model

    var body: some View {
        let done = tasks.allSatisfy(\.isDone), important = tasks.allSatisfy(\.isImportant)
        Button(done ? tr("Mark as not completed") : tr("Mark as completed"), systemImage: "checkmark.circle") {
            withAnimation { model.edit { db in tasks.forEach { db.setDone($0.id, !done) } } }
            after()
        }
        Button(important ? tr("Remove importance") : tr("Mark as important"), systemImage: important ? "star.slash" : "star") {
            // The first one comes last, and so it stays above the others.
            withAnimation { model.edit { db in tasks.reversed().forEach { db.setImportant($0.id, !important) } } }
            after()
        }
    }
}

/// Categories, and the members of a list if all tasks are in the same shared one
struct MoreItems: View {
    let tasks: [TaskItem]
    var after: () -> Void = {}
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu(tr("Categories"), systemImage: "tag") { CategoryChoices(tasks: tasks) }
        if let list = tasks.first?.listID, tasks.allSatisfy({ $0.listID == list }), let shared = model.db.sharedList(list) {
            let who = Set(tasks.map { model.db.assignee($0)?.id })
            Menu(tr("Assign to"), systemImage: "person.badge.plus") {
                AssignChoices(list: shared, current: who.count == 1 ? who.first! : nil) { who in
                    withAnimation { model.edit { db in tasks.forEach { db.assign($0.id, to: who) } } }
                    after()
                }
            }
        }
    }
}

struct MoveItems: View {
    let tasks: [TaskItem]
    var after: () -> Void = {}
    @Environment(AppModel.self) private var model

    var body: some View {
        let lists = Set(tasks.map(\.listID))
        ListChoice(selected: lists.count == 1 ? lists.first : nil) { id in
            withAnimation { model.edit { db in tasks.filter { $0.listID != id }.forEach { db.edit(.tasks, $0.id, ["list_id": .string(id)]) } } }
            after()
        }
    }
}

/// Menu items with all categories. A new one gets its name in a question, see TaskQuestions.
struct CategoryChoices: View {
    let tasks: [TaskItem]
    @Environment(AppModel.self) private var model

    var body: some View {
        let all = model.db.categories
        ForEach(all, id: \.self) { c in
            Toggle(c, isOn: Binding { tasks.allSatisfy { $0.categories.contains(c) } } set: { on in withAnimation { model.set(category: c, on, for: tasks.map(\.id)) } })
        }
        if !all.isEmpty { Divider() }
        Button(tr("New category"), systemImage: "plus") { model.sorting = tasks.map(\.id) }
    }
}

/// Questions about tasks that any menu can ask: whether to delete them, and how a new category is called
struct TaskQuestions: ViewModifier {
    /// False while another screen lies above this one: only the upper one can ask.
    var active = true
    @Environment(AppModel.self) private var model
    @State private var name = ""

    func body(content: Content) -> some View {
        let tasks = model.leaving
        content
            .alert(tasks.count > 1 ? tr("Delete selected tasks?") : tr("Delete task?"), isPresented: Binding { active && !model.leaving.isEmpty } set: { if !$0 { model.leaving = [] } }, presenting: tasks) { tasks in
                Button(tr("Delete"), role: .destructive) { model.remove(tasks) }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { tasks in
                Text(tasks.count == 1 ? tr("The task “{0}” will be deleted permanently.", tasks[0].title) : tr("Tasks to be deleted permanently: {0}", tasks.count))
            }
            .alert(tr("New category"), isPresented: Binding { active && !model.sorting.isEmpty } set: { if !$0 { model.sorting = [] } }, presenting: model.sorting) { ids in
                TextField(tr("New category"), text: $name)
                Button(tr("Add")) {
                    let new = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                    // The same name in other letters is no other category.
                    let known = model.db.categories.first { $0.lowercased() == new.lowercased() }
                    if !new.isEmpty { withAnimation { model.set(category: known ?? new, true, for: ids) } }
                    name = ""
                }
                Button(tr("Cancel"), role: .cancel) { name = "" }
            }
    }
}

/// A switch for something that is the same on all devices
struct ChoiceToggle: View {
    let what: Choice, name: String, icon: String
    /// The switch says the opposite.
    var not = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding { model.db.chosen(what) != not } set: { on in model.edit { $0.choose(what, on != not) } }) {
            // iOS 26 ends a name after the second line on its own.
            Label { Text(name).lineLimit(nil).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
        }
        .accessibilityIdentifier("choice-\(what.rawValue)")
    }
}

struct ChoiceToggles: View {
    var body: some View {
        ChoiceToggle(what: .newBelow, name: tr("Add new tasks on top"), icon: "arrow.up.to.line", not: true)
        ChoiceToggle(what: .importantFirst, name: tr("Move important tasks to the top"), icon: "star")
        ChoiceToggle(what: .askBeforeDeleting, name: tr("Confirm before deleting"), icon: "trash")
        ChoiceToggle(what: .dueInMyDay, name: tr("Show tasks due today in My Day"), icon: "sun.max")
    }
}

/// Which smart lists the user sees
struct ViewToggles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let views: [(ViewRef, String)] = [(.important, "star"), (.planned, "calendar"), (.all, "infinity"), (.completed, "checkmark.circle")] + (model.db.shared.isEmpty ? [] : [(.assigned, "person")])
        ForEach(views, id: \.0) { view, icon in
            Toggle(isOn: Binding { !model.db.hides(view) } set: { on in model.edit { $0.hide(view, !on) } }) { Label(view.title(model.db), systemImage: icon) }
                .accessibilityIdentifier("shows-\(view.kind)")
        }
        ChoiceToggle(what: .hideEmpty, name: tr("Hide empty smart lists"), icon: "eye.slash")
    }
}

/// Menu items with the members of a shared list.
struct AssignChoices: View {
    let list: String
    let current: String?
    let set: (String?) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let me = model.db.member(list)
        ForEach(model.db.people(list)) { p in
            let name = p.id == me ? "\(p.title) (\(tr("You").inPhrase))" : p.title
            Button { set(p.id) } label: { if p.id == current { Label(name, systemImage: "checkmark") } else { Text(name) } }
        }
        if current != nil {
            Divider()
            Button(tr("Remove assignment"), systemImage: "person.badge.minus", role: .destructive) { set(nil) }
        }
    }
}

/// Menu items with all lists.
struct ListChoice: View {
    let selected: String?
    let choose: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.db.lists) { list in
            Button { choose(list.id) } label: {
                if list.id == selected { Label(list.title, systemImage: "checkmark") } else { Text(list.title) }
            }
        }
    }
}

/// A text field that picks up edits from other devices without interrupting typing.
struct SyncedField: View {
    let prompt: String
    let value: String
    let limit: Int
    var required = false
    /// Gets the new text and the one that the user started from.
    let save: (String, String) -> Void
    @State private var text: String
    @State private var start: String
    @State private var pause: Task<Void, Never>?
    @FocusState private var focused: Bool

    init(_ prompt: String, value: String, limit: Int, required: Bool = false, save: @escaping (String, String) -> Void) {
        (self.prompt, self.value, self.limit, self.required, self.save) = (prompt, value, limit, required, save)
        _text = State(initialValue: value)
        _start = State(initialValue: value)
    }

    var body: some View {
        TextField(prompt, text: $text, prompt: Text(prompt), axis: .vertical)
            #if os(macOS)
            .labelsHidden()  // a form would put it on the left
            .textFieldStyle(.plain)
            #endif
            .focused($focused)
            .onChange(of: text) {
                if required, text.contains("\n") {  // Return finishes a title
                    text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                    focused = false
                }
                if text.count > limit { text = String(text.prefix(limit)) }
                pause?.cancel()
                pause = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !Task.isCancelled { commit() }
                }
            }
            // What comes from another device does not get in the way of someone who is typing.
            .onChange(of: value) { if !focused || text == start { show() } }
            .onChange(of: focused) { if !focused, !commit() { show() } }
            .onDisappear { commit() }
    }

    private func show() { (text, start) = (value, value) }

    @discardableResult
    private func commit() -> Bool {
        pause?.cancel()
        let new = required ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
        guard new != start, !(required && new.isEmpty) else { return false }
        save(new, start)
        start = new
        return true
    }
}

/// Consecutive tasks with the same title form a section.
func grouped(_ tasks: [TaskItem], by title: (TaskItem) -> String) -> [(title: String, tasks: [TaskItem])] {
    tasks.reduce(into: []) { out, t in
        let name = title(t)
        if out.last?.title == name { out[out.count - 1].tasks.append(t) } else { out.append((name, [t])) }
    }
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

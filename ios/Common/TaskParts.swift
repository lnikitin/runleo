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
        Button { model.edit { $0.edit(.tasks, task.id, ["is_important": .bool(!task.isImportant)]) } } label: {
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
        if view != .myDay, view != .planned, task.myDay == model.today { parts.append(Text("\(Image(systemName: "sun.max")) \(tr("My Day"))")) }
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

/// What can be done with a task from a list.
struct TaskMenu: View {
    let task: TaskItem
    @Environment(AppModel.self) private var model

    var body: some View {
        let inMyDay = task.myDay == model.today
        Button(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), systemImage: "sun.max") { edit { $0.setMyDay(task.id, !inMyDay) } }
        Button(task.isDone ? tr("Mark as not completed") : tr("Mark as completed"), systemImage: "checkmark.circle") { edit { $0.setDone(task.id, !task.isDone) } }
        Divider()
        Button(tr("Due today"), systemImage: "calendar") { edit { $0.setDue(task.id, model.today) } }
        Button(tr("Due tomorrow"), systemImage: "calendar.badge.clock") { edit { $0.setDue(task.id, model.today + 1) } }
        if task.due != nil { Button(tr("Remove due date"), systemImage: "calendar.badge.minus") { edit { $0.setDue(task.id, nil) } } }
        Divider()
        if let shared = model.db.sharedList(task.listID) {
            Menu(tr("Assign to"), systemImage: "person.badge.plus") {
                AssignChoices(list: shared, current: model.db.assignee(task)?.id) { who in edit { $0.assign(task.id, to: who) } }
            }
        }
        Menu(tr("Move to…"), systemImage: "folder") {
            ListChoice(selected: task.listID) { id in edit { $0.edit(.tasks, task.id, ["list_id": .string(id)]) } }
        }
        Button(tr("Delete task"), systemImage: "trash", role: .destructive) { model.delete(task) }
    }

    private func edit(_ body: (inout Database) -> Void) { withAnimation { model.edit(body) } }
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

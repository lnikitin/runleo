import RunLeoCore
import SwiftUI

/// Everything about one task. Edits are saved as they are made.
struct TaskScreen: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Picking?
    @State private var newStep = ""
    @FocusState private var addingStep: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let task = model.db.task(id) { content(task) } else { Color.clear }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: model.db.task(id) == nil, initial: true) { _, gone in if gone { dismiss() } }
    }

    private func content(_ t: TaskItem) -> some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 2) {
                    DoneButton(title: t.title, done: t.isDone, color: .brand) { withAnimation { model.edit { $0.setDone(id, !t.isDone) } } }
                    SyncedField(tr("Add a task"), value: t.title, limit: 1000, required: true) { v, _ in model.edit { $0.edit(.tasks, id, ["title": .string(v)]) } }
                        .font(.title2.bold())
                        .strikethrough(t.isDone)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("task-title")
                    Button { model.edit { $0.edit(.tasks, id, ["is_important": .bool(!t.isImportant)]) } } label: {
                        Image(systemName: t.isImportant ? "star.fill" : "star").font(.title3).foregroundStyle(.tint)
                            .contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.isImportant ? tr("Remove importance") : tr("Mark as important"))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            steps(t)
            Section {
                Toggle(isOn: Binding(get: { t.myDay == model.today }, set: { on in model.edit { $0.setMyDay(id, on) } })) {
                    Label(tr("My Day"), systemImage: "sun.max")
                }
                option(tr("Reminder"), "bell", t.reminder.map { $0.reminderText().contains(",") ? $0.reminderText() : "\(tr("Today")), \($0.reminderText())" }) {
                    ReminderChoices(current: t.reminder) { d in model.edit { $0.setReminder(id, d) } } pick: { picking = .reminder }
                }
                option(tr("Due date"), "calendar", t.due?.text(today: model.today), late: !t.isDone && t.due.map { $0 < model.today } == true) {
                    DueChoices(current: t.due) { d in model.edit { $0.setDue(id, d) } } pick: { picking = .due }
                }
                option(tr("Repeat"), "repeat", t.recurrence?.label) {
                    RepeatChoices(current: t.recurrence) { r in model.edit { $0.setRecurrence(id, r) } } pick: { picking = .recurrence }
                }
            }
            Section {
                SyncedField(tr("Add note"), value: t.note, limit: 100_000) { text, from in model.edit { $0.setNote(id, text, from: from) } }
                    .lineLimit(3...)
                    .accessibilityIdentifier("task-note")
            }
            Section {
                Button(role: .destructive) { model.delete(t) } label: { Label(tr("Delete task"), systemImage: "trash").foregroundStyle(.red) }
            } footer: {
                Text(t.isDone ? tr("Completed: {0}", Day(t.completed).text(today: model.today).inPhrase)
                    : tr("Created: {0}", t.created.formatted(Date.FormatStyle(locale: appLocale).day().month(.wide).year())))
                    .frame(maxWidth: .infinity)
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .listSectionSpacing(16)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ListChoice(selected: t.listID) { list in model.edit { $0.edit(.tasks, id, ["list_id": .string(list)]) } }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.db.list(t.listID)?.title ?? "").font(.headline).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(Color.primary)
                }
                .accessibilityHint(tr("Move to another list"))
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .confirm) { dismiss() }.accessibilityIdentifier("task-close")
            }
        }
        .sheet(item: $picking) { what in
            PickerSheet(what, due: t.due, reminder: t.reminder, rule: t.recurrence) { date, rule in
                model.edit { db in
                    switch what {
                    case .due: db.setDue(id, Day(date))
                    case .reminder: db.setReminder(id, date)
                    case .recurrence: db.setRecurrence(id, rule)
                    }
                }
            }
        }
    }

    private func steps(_ t: TaskItem) -> some View {
        Section {
            ForEach(model.steps[id] ?? []) { s in
                HStack(spacing: 2) {
                    DoneButton(title: s.title, done: s.isDone, color: .brand) {
                        withAnimation { model.edit { $0.edit(.steps, s.id, ["is_completed": .bool(!s.isDone)]) } }
                    }
                    SyncedField("", value: s.title, limit: 1000, required: true) { v, _ in model.edit { $0.edit(.steps, s.id, ["title": .string(v)]) } }
                        .strikethrough(s.isDone)
                        .foregroundStyle(s.isDone ? .secondary : .primary)
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 16))
                .swipeActions {
                    Button(role: .destructive) { withAnimation { model.edit { $0.delete(.steps, s.id) } } } label: { Label(tr("Delete step"), systemImage: "trash") }.tint(.red)
                    Button {
                        withAnimation {
                            model.edit {
                                _ = $0.addTask(s.title, list: t.listID)
                                $0.delete(.steps, s.id)
                            }
                        }
                    } label: { Label(tr("Turn into a task"), systemImage: "arrow.up.right.square") }
                    .tint(.brand)
                }
            }
            .onMove { from, to in
                guard let i = from.first, to != i, to != i + 1 else { return }
                model.edit { $0.reorder(.steps, model.steps[id] ?? [], from: i, to: to > i ? to - 1 : to) }
            }
            HStack(spacing: 2) {
                Image(systemName: "plus").foregroundStyle(.tint).frame(width: 44, height: 44)
                TextField((model.steps[id] ?? []).isEmpty ? tr("Add step") : tr("Next step"), text: $newStep)
                    .focused($addingStep)
                    .submitLabel(.next)
                    .onSubmit {
                        let text = newStep.trimmingCharacters(in: .whitespaces).prefix(1000)
                        newStep = ""
                        guard !text.isEmpty else { return }
                        withAnimation { model.edit { _ = $0.addStep(String(text), to: id) } }
                        addingStep = true
                    }
                    .accessibilityIdentifier("new-step")
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 16))
        }
    }

    private func option(_ name: String, _ icon: String, _ value: String?, late: Bool = false, @ViewBuilder items: () -> some View) -> some View {
        Menu(content: items) {
            HStack {
                Label { Text(name).foregroundStyle(Color.primary) } icon: { Image(systemName: icon).foregroundStyle(.tint) }
                Spacer()
                Text(value ?? tr("None")).foregroundStyle(late ? AnyShapeStyle(.red) : value == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .multilineTextAlignment(.trailing)
            }
            .contentShape(.rect)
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
        TextField(prompt, text: $text, axis: .vertical)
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

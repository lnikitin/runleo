import AsterleoCore
import SwiftUI

/// Everything about one task. Edits are saved as they are made.
struct TaskDetails: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var picking: Picking?
    @State private var newStep = ""
    @State private var note: NoteEditing?
    @FocusState private var addingStep: Bool

    var body: some View {
        if let task = model.db.task(id) { content(task) }
    }

    private func content(_ t: TaskItem) -> some View {
        Form {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    DoneButton(title: t.title, done: t.isDone, color: .brand) { withAnimation { model.edit { $0.setDone(id, !t.isDone) } } }
                    SyncedField(tr("Add a task"), value: t.title, limit: 1000, required: true) { v, _ in model.edit { $0.edit(.tasks, id, ["title": .string(v)]) } }
                        .font(.title3.bold())
                        .strikethrough(t.isDone)
                        .accessibilityIdentifier("task-title")
                    StarButton(task: t, color: .brand)
                }
                steps(t)
            }
            Section {
                Toggle(isOn: Binding(get: { model.db.isInMyDay(t, today: model.today) }, set: { on in withAnimation { model.edit { $0.setMyDay(id, on, today: model.today) } } })) {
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
                option(tr("Categories"), "tag", t.categories.isEmpty ? nil : t.categories.joined(separator: ", ")) { CategoryChoices(tasks: [t]) }
                    .accessibilityIdentifier("categories")
                if let shared = model.db.sharedList(t.listID) {
                    let who = model.db.assignee(t)
                    option(tr("Assign to"), "person.badge.plus", who?.title) {
                        AssignChoices(list: shared, current: who?.id) { m in model.edit { $0.assign(id, to: m) } }
                    }
                    .accessibilityIdentifier("assign")
                }
                option(tr("List"), "list.bullet", model.db.list(t.listID)?.title) {
                    ListChoice(selected: t.listID) { list in model.edit { $0.edit(.tasks, id, ["list_id": .string(list)]) } }
                }
            }
            FilesSection(task: t)
            Section {
                if let note {
                    NoteField(editing: note, draft: note.draft)
                        .overlay(alignment: .topLeading) { if note.draft.isEmpty { Text(tr("Add note")).foregroundStyle(.secondary).allowsHitTesting(false).accessibilityHidden(true) } }
                }
            } header: {
                HStack {
                    Text(tr("Note"))
                    Spacer()
                    // They keep their place, so that nothing moves when they come.
                    if let note { NoteTools(editing: note).opacity(note.isActive || note.linking ? 1 : 0).disabled(!note.isActive && !note.linking) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if note == nil { note = NoteEditing(t.note) { [id, model] text, from in model.edit { $0.setNote(id, text, from: from) } } } }
        .onChange(of: t.note) { note?.follow(t.note) }
        .onDisappear { note?.commit() }
        .safeAreaBar(edge: .bottom) {
            HStack {
                Text(model.history(of: t))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(tr("Delete task"), systemImage: "trash") { model.delete([t]) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(tr("Delete task"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .toolbar {
            ToolbarItem { Button(tr("Close"), systemImage: "sidebar.trailing") { router.task = nil }.help(tr("Close")) }
        }
        .dropDestination(for: URL.self) { files, _ in
            guard model.db.allowsFiles, files.contains(where: \.isFileURL) else { return false }
            model.addFiles(files.filter(\.isFileURL), to: id)
            return true
        }
        .modifier(SaidAlert())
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

    @ViewBuilder private func steps(_ t: TaskItem) -> some View {
        let steps = model.steps[id] ?? []
        ForEach(steps) { s in
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                DoneButton(title: s.title, done: s.isDone, color: .brand) {
                    withAnimation { model.edit { $0.edit(.steps, s.id, ["is_completed": .bool(!s.isDone)]) } }
                }
                SyncedField(tr("Add step"), value: s.title, limit: 1000, required: true) { v, _ in model.edit { $0.edit(.steps, s.id, ["title": .string(v)]) } }
                    .strikethrough(s.isDone)
                    .foregroundStyle(s.isDone ? .secondary : .primary)
                Menu(tr("Step"), systemImage: "ellipsis") { actions(s, steps, t) }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize()
            }
            .contextMenu { actions(s, steps, t) }
        }
        HStack(spacing: 4) {
            Image(systemName: "plus").foregroundStyle(.tint).frame(width: DoneButton.room)
            TextField(tr("Add step"), text: $newStep, prompt: Text(steps.isEmpty ? tr("Add step") : tr("Next step")))
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($addingStep)
                .onSubmit {
                    let text = newStep.trimmingCharacters(in: .whitespaces).prefix(1000)
                    newStep = ""
                    guard !text.isEmpty else { return }
                    withAnimation { model.edit { _ = $0.addStep(String(text), to: id) } }
                    addingStep = true
                }
                .accessibilityIdentifier("new-step")
        }
    }

    @ViewBuilder private func actions(_ s: Step, _ steps: [Step], _ t: TaskItem) -> some View {
        let i = steps.firstIndex { $0.id == s.id } ?? 0
        Button(tr("Move up"), systemImage: "arrow.up") { withAnimation { model.edit { $0.reorder(.steps, steps, from: i, to: i - 1) } } }.disabled(i == 0)
        Button(tr("Move down"), systemImage: "arrow.down") { withAnimation { model.edit { $0.reorder(.steps, steps, from: i, to: i + 1) } } }.disabled(i == steps.count - 1)
        Divider()
        Button(tr("Turn into a task"), systemImage: "arrow.up.right.square") {
            withAnimation {
                model.edit {
                    _ = $0.addTask(s.title, list: t.listID)
                    $0.delete(.steps, s.id)
                }
            }
        }
        Button(tr("Delete step"), systemImage: "trash", role: .destructive) { withAnimation { model.edit { $0.delete(.steps, s.id) } } }
    }

    private func option(_ name: String, _ icon: String, _ value: String?, late: Bool = false, @ViewBuilder items: () -> some View) -> some View {
        LabeledContent {
            Menu(value ?? tr("None"), content: items)
                .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                .foregroundStyle(late ? AnyShapeStyle(.red) : value == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .accessibilityLabel(name)
        } label: { Label(name, systemImage: icon) }
    }
}

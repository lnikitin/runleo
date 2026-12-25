import RunLeoCore
import SwiftUI

struct DoneButton: View {
    let title: String
    let done: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? tr("Mark as not completed") : tr("Mark as completed"))
        .accessibilityValue(title)
    }
}

/// A task in any list.
struct TaskRow: View {
    let task: TaskItem
    let view: ViewRef
    let theme: ListTheme
    /// Text found by the search in a step or a note.
    var found: String?
    var query = ""

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = theme.accent(scheme)
        HStack(spacing: 2) {
            DoneButton(title: task.title, done: task.isDone, color: accent) { toggle() }
            Button { router.show(task: task.id) } label: {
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
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                model.edit { $0.edit(.tasks, task.id, ["is_important": .bool(!task.isImportant)]) }
            } label: {
                Image(systemName: task.isImportant ? "star.fill" : "star")
                    .foregroundStyle(accent)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.isImportant ? tr("Remove importance") : tr("Mark as important"))
        }
        .padding(.vertical, 6)
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width + 6 }
        .listRowBackground(theme.card(scheme))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { setMyDay() } label: {
                Label(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), systemImage: inMyDay ? "sun.min" : "sun.max.fill")
            }
            .tint(Color(hex: 0x2A6A8C))
            Button { setDue(model.today + 1) } label: { Label(tr("Due tomorrow"), systemImage: "calendar") }
                .tint(Color(hex: 0xAF5F21))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { model.delete(task) } label: { Label(tr("Delete task"), systemImage: "trash") }.tint(.red)
        }
        .contextMenu { menu }
    }

    private var inMyDay: Bool { task.myDay == model.today }
    private func toggle() { withAnimation { model.edit { $0.setDone(task.id, !task.isDone) } } }
    private func setMyDay() { withAnimation { model.edit { $0.setMyDay(task.id, !inMyDay) } } }
    private func setDue(_ day: Day?) { withAnimation { model.edit { $0.setDue(task.id, day) } } }

    @ViewBuilder private var menu: some View {
        Button(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), systemImage: "sun.max") { setMyDay() }
        Button(task.isDone ? tr("Mark as not completed") : tr("Mark as completed"), systemImage: "checkmark.circle") { toggle() }
        Divider()
        Button(tr("Due today"), systemImage: "calendar") { setDue(model.today) }
        Button(tr("Due tomorrow"), systemImage: "calendar.badge.clock") { setDue(model.today + 1) }
        if task.due != nil { Button(tr("Remove due date"), systemImage: "calendar.badge.minus") { setDue(nil) } }
        Divider()
        Menu(tr("Move to…"), systemImage: "folder") {
            ListChoice(selected: task.listID) { id in withAnimation { model.edit { $0.edit(.tasks, task.id, ["list_id": .string(id)]) } } }
        }
        Button(tr("Delete task"), systemImage: "trash", role: .destructive) { model.delete(task) }
    }

    /// Everything worth knowing about the task in one line.
    private var details: Text? {
        var parts: [Text] = []
        if view != .myDay, view != .planned, inMyDay { parts.append(Text("\(Image(systemName: "sun.max")) \(tr("My Day"))")) }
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
        let note = task.note.isEmpty ? nil : Text("\(Image(systemName: "text.alignleft"))").accessibilityLabel(tr("Note"))
        guard let first = parts.first ?? note else { return nil }
        // Hard spaces: a new line starts neither with a dot nor with the lonely sign of a note.
        let line = parts.dropFirst().reduce(first) { Text("\($0)\u{A0}· \($1)") }
        return note.map { parts.isEmpty ? $0 : Text("\(line)\u{A0}·\u{A0}\($0)") } ?? line
    }

    private func highlighted(_ text: String) -> AttributedString {
        var s = AttributedString(text)
        if !query.isEmpty, let range = s.range(of: query, options: .caseInsensitive) {
            s[range].backgroundColor = Color.brand.opacity(0.2)
        }
        return s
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

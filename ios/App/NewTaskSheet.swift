import AsterleoCore
import SwiftUI

/// Quick entry above the keyboard. It stays open, so that several tasks can be added in a row.
struct NewTaskSheet: View {
    @State var draft: Router.Draft
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var reminder: Date?
    @State private var rule: Recurrence?
    @State private var picking: Picking?
    @State private var added = 0
    @FocusState private var focused: Bool
    @ScaledMetric private var height = 124.0

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "circle").font(.system(size: 24, weight: .light)).foregroundStyle(.tint).frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                TextField(tr("Add a task"), text: $title)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { title.isEmpty ? dismiss() : add() }
                    .accessibilityIdentifier("new-task")
                Button(tr("Add"), systemImage: "arrow.up") { add() }
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .disabled(clean.isEmpty)
                    .accessibilityIdentifier("new-task-add")
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Button { draft.myDay.toggle() } label: { chip("sun.max.fill", tr("My Day"), draft.myDay) }
                        .accessibilityAddTraits(draft.myDay ? .isSelected : [])
                    Menu { DueChoices(current: draft.due) { draft.due = $0 } pick: { picking = .due } } label: {
                        chip("calendar", draft.due?.text() ?? tr("Due date"), draft.due != nil)
                    }
                    Menu { ReminderChoices(current: reminder) { reminder = $0 } pick: { picking = .reminder } } label: {
                        chip("bell.fill", reminder?.reminderText() ?? tr("Reminder"), reminder != nil)
                    }
                    Menu { RepeatChoices(current: rule) { rule = $0 } pick: { picking = .recurrence } } label: {
                        chip("repeat", rule?.label ?? tr("Repeat"), rule != nil)
                    }
                    Menu { ListChoice(selected: list?.id) { draft.list = $0 } } label: {
                        chip("list.bullet", list?.title ?? "", draft.list != nil)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(max(124, height))])
        .presentationDragIndicator(.hidden)
        .onAppear { focused = true }
        .sensoryFeedback(.success, trigger: added)
        .sheet(item: $picking, onDismiss: { focused = true }) { what in
            PickerSheet(what, due: draft.due, reminder: reminder, rule: rule) { date, value in
                switch what {
                case .due: draft.due = Day(date)
                case .reminder: reminder = date
                case .recurrence: rule = value
                }
            }
        }
    }

    private var list: TaskList? { draft.list.flatMap(model.db.list) ?? model.db.defaultList }
    private var clean: String { String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000)) }

    private func chip(_ icon: String, _ text: String, _ on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(on ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
        .contentShape(.capsule)
    }

    private func add() {
        guard !clean.isEmpty else { return }
        withAnimation {
            _ = model.edit {
                $0.addTask(clean, list: draft.list, important: draft.important, myDay: draft.myDay, due: draft.due, reminder: reminder, recurrence: rule)
            }
        }
        title = ""
        reminder = nil
        rule = nil
        added += 1
        focused = true
    }
}

import AsterleoCore
import SwiftUI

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
                TaskText(task: task, view: view, found: found, query: query)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            WhoMark(task: task, view: view)
            StarButton(task: task, color: accent)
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
        .contextMenu { TaskMenu(task: task) }
    }

    private var inMyDay: Bool { task.myDay == model.today }
    private func toggle() { withAnimation { model.edit { $0.setDone(task.id, !task.isDone) } } }
    private func setMyDay() { withAnimation { model.edit { $0.setMyDay(task.id, !inMyDay) } } }
    private func setDue(_ day: Day?) { withAnimation { model.edit { $0.setDue(task.id, day) } } }
}

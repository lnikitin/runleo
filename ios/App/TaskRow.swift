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
        let accent = theme.accent(scheme), choosing = router.selection != nil
        let text = TaskText(task: task, view: view, found: found, query: query).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        HStack(spacing: 2) {
            // While tasks are chosen, a tap on any part of the row chooses it.
            if choosing { text.padding(.leading, 8) } else {
                DoneButton(title: task.title, done: task.isDone, color: accent) { toggle() }
                Button { router.show(task: task.id) } label: { text }.buttonStyle(.plain)
            }
            WhoMark(task: task, view: view)
            if choosing { if task.isImportant { Image(systemName: "star.fill").foregroundStyle(accent).frame(width: 44) } } else { StarButton(task: task, color: accent) }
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
            // With a question the row stays for the time being.
            Button(role: model.db.chosen(.askBeforeDeleting) ? nil : .destructive) { model.delete([task]) } label: { Label(tr("Delete task"), systemImage: "trash") }.tint(.red)
        }
        .contextMenu { if !choosing { TaskMenu(tasks: [task]) { withAnimation { router.selection = [task.id] } } } }
    }

    private var inMyDay: Bool { model.db.isInMyDay(task, today: model.today) }
    private func toggle() { withAnimation { model.edit { $0.setDone(task.id, !task.isDone) } } }
    private func setMyDay() { withAnimation { model.edit { $0.setMyDay(task.id, !inMyDay, today: model.today) } } }
    private func setDue(_ day: Day?) { withAnimation { model.edit { $0.setDue(task.id, day) } } }
}

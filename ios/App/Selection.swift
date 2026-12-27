import AsterleoCore
import SwiftUI

/// What can be done with the chosen tasks. It takes the place of “Add a task”.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var picking: Picking?

    var body: some View {
        let chosen = router.selection ?? []
        // They stay in the order in which they are on the screen.
        let tasks = router.tasks(model.db, today: model.today).filter { chosen.contains($0.id) }
        let inMyDay = !tasks.isEmpty && tasks.allSatisfy { model.db.isInMyDay($0, today: model.today) }
        HStack(spacing: 0) {
            Button { act(tasks) { $0.setMyDay($1.id, !inMyDay, today: model.today) } } label: { sign(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), inMyDay ? "sun.max.fill" : "sun.max") }
            Menu { DueChoices(current: tasks.compactMap(\.due).min()) { day in act(tasks) { $0.setDue($1.id, day) } } pick: { picking = .due } } label: { sign(tr("Due date"), "calendar") }
            Menu { MoveItems(tasks: tasks, after: done) } label: { sign(tr("Move to…"), "folder") }
            Button { model.delete(tasks) } label: { sign(tr("Delete"), "trash") }.accessibilityIdentifier("selection-delete")
            Menu {
                DoneItems(tasks: tasks, after: done)
                MoreItems(tasks: tasks, after: done)
            } label: { sign(tr("Other actions"), "ellipsis") }
                .accessibilityIdentifier("selection-more")
        }
        .buttonStyle(.plain)
        .disabled(tasks.isEmpty)
        // The chosen tasks have gone.
        .onChange(of: tasks.isEmpty) { _, none in if none, !chosen.isEmpty { done() } }
        .sheet(item: $picking) { what in PickerSheet(what, due: tasks.compactMap(\.due).min(), reminder: nil, rule: nil) { date, _ in act(tasks) { $0.setDue($1.id, Day(date)) } } }
    }

    private func sign(_ name: String, _ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect).accessibilityLabel(name)
    }

    private func act(_ tasks: [TaskItem], _ body: (inout Database, TaskItem) -> Void) {
        withAnimation { model.edit { db in tasks.forEach { body(&db, $0) } } }
        done()
    }

    private func done() { withAnimation { router.selection = nil } }
}

/// The bar above a list while tasks are chosen
struct SelectionToolbar: ToolbarContent {
    let color: Color
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(tr("Select all")) { router.selection = Set(router.tasks(model.db, today: model.today).map(\.id)) }
        }
        ToolbarItem(placement: .principal) {
            Text(tr("Selected: {0}", router.selection?.count ?? 0)).font(.headline).foregroundStyle(color).monospacedDigit().accessibilityIdentifier("selected")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .confirm) { withAnimation { router.selection = nil } }.accessibilityIdentifier("selection-done")
        }
    }
}

extension View {
    /// A list in which tasks can be chosen
    func choosing(_ on: Bool) -> some View { environment(\.editMode, .constant(on ? .active : .inactive)).navigationBarBackButtonHidden(on) }
}

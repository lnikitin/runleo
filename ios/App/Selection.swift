import AsterleoCore
import SwiftUI

/// What can be done with the chosen tasks. It takes the place of “Add a task”, where iOS 26 does not open menus: a sheet has the choices.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        let tasks = router.chosenTasks(model)
        let inMyDay = !tasks.isEmpty && tasks.allSatisfy { model.db.isInMyDay($0, today: model.today) }
        HStack(spacing: 0) {
            Button {
                withAnimation {
                    model.edit { db in tasks.forEach { db.setMyDay($0.id, !inMyDay, today: model.today) } }
                    router.selection = nil
                }
            } label: { sign(inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), inMyDay ? "sun.max.fill" : "sun.max") }
            Button { router.choice = .due } label: { sign(tr("Due date"), "calendar") }.accessibilityIdentifier("selection-due")
            Button { router.choice = .list } label: { sign(tr("Move to…"), "folder") }.accessibilityIdentifier("selection-move")
            Button { model.delete(tasks) } label: { sign(tr("Delete"), "trash") }.accessibilityIdentifier("selection-delete")
            Button { router.choice = .more } label: { sign(tr("Other actions"), "ellipsis") }.accessibilityIdentifier("selection-more")
        }
        .buttonStyle(.plain)
        .disabled(tasks.isEmpty)
        // The chosen tasks have gone.
        .onChange(of: tasks.isEmpty) { _, none in if none, router.selection?.isEmpty == false { withAnimation { router.selection = nil } } }
    }

    private func sign(_ name: String, _ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect).accessibilityLabel(name)
    }
}

/// The choices behind a button of the bar
struct SelectionSheet: View {
    enum What: String, Identifiable {
        case due, list, more
        var id: String { rawValue }
    }

    let choice: What
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Picking?

    var body: some View {
        let tasks = router.chosenTasks(model), due = tasks.compactMap(\.due).min()
        NavigationStack {
            List {
                switch choice {
                case .due: DueChoices(current: due) { day in set(tasks, day) } pick: { picking = .due }
                case .list: MoveItems(tasks: tasks, after: done)
                case .more:
                    DoneItems(tasks: tasks, after: done)
                    MoreItems(tasks: tasks, after: done)
                }
            }
            .environment(\.isInMenu, false)
            .sheetTitle(tr("Selected: {0}", tasks.count))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .modifier(TaskQuestions())
        .sheet(item: $picking) { what in PickerSheet(what, due: due, reminder: nil, rule: nil) { date, _ in set(tasks, Day(date)) } }
    }

    private func set(_ tasks: [TaskItem], _ day: Day?) {
        withAnimation { model.edit { db in tasks.forEach { db.setDue($0.id, day) } } }
        done()
    }

    private func done() {
        dismiss()
        withAnimation { router.selection = nil }
    }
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

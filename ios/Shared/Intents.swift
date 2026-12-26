import AppIntents
import AsterleoCore
import WidgetKit

/// The check mark in a widget.
struct ToggleTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark as completed"
    static let isDiscoverable = false

    @Parameter(title: "Tasks") var task: String

    init() {}
    init(task: String) { self.task = task }

    func perform() async throws -> some IntentResult {
        Shared.storage.edit { db in
            if let t = db.task(task) { db.setDone(t.id, !t.isDone) }
        }
        // Without a connection the change waits for the app.
        try? await Shared.syncer.sync()
        return .result()
    }
}

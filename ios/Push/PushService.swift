import AsterleoCore
import UserNotifications
import WidgetKit

/// Apple wakes this up with an empty message when another member has done something in a shared list. It fetches the change, opens it
/// with the key that is on this iPhone, and writes what the user sees.
final class PushService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var answer: ((UNNotificationContent) -> Void)?
    private var heard: [Activity] = []

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock { answer = handler }
        note("woken up")
        Shared.syncer.listen { [self] all in lock.withLock { heard += all } }
        Task {
            do { try await Shared.syncer.sync() } catch { note("\(error)") }
            let db = Shared.storage.read()
            var news = News.contents(lock.withLock { heard }, db)
            // The app or a widget may have been faster.
            if news.isEmpty, let last = db.latestActivity(after: Date(timeIntervalSinceNow: -600)) { news = News.contents([last], db) }
            note("\(news.map(\.body))")
            let last = news.popLast()
            await News.show(news)
            WidgetCenter.shared.reloadAllTimelines()
            finish(last ?? News.unknown)
        }
    }

    /// After half a minute iOS does not wait any longer.
    override func serviceExtensionTimeWillExpire() { finish(News.unknown) }

    private func note(_ text: String) {
        #if DEBUG
        NSLog("Asterleo: push service \(text)")
        #endif
    }

    private func finish(_ content: UNNotificationContent) {
        let answer = lock.withLock { () -> ((UNNotificationContent) -> Void)? in
            defer { self.answer = nil }
            return self.answer
        }
        answer?(content)
    }
}

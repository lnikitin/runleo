import AsterleoCore
import UserNotifications

/// iOS itself shows the reminders at the right time, even when the app is closed.
enum Reminders {
    private static let prefix = "task-"
    private static var center: UNUserNotificationCenter { .current() }

    static func registerActions() {
        center.setNotificationCategories([UNNotificationCategory(identifier: "task", actions: [
            UNNotificationAction(identifier: "done", title: tr("Mark as completed"), icon: .init(systemImageName: "checkmark.circle")),
            UNNotificationAction(identifier: "hour", title: tr("Remind in an hour"), icon: .init(systemImageName: "bell")),
            UNNotificationAction(identifier: "tomorrow", title: tr("Move to tomorrow"), icon: .init(systemImageName: "calendar")),
        ], intentIdentifiers: [])])
    }

    static func perform(_ action: String, on id: String, in db: inout Database, now: Date = Date()) {
        guard let t = db.task(id) else { return }
        switch action {
        case "done": db.setDone(id, true, now: now)
        case "hour": db.setReminder(id, now.addingTimeInterval(3600))
        case "tomorrow":
            let days = max(1, Day(now) + 1 - Day(t.reminder ?? now))
            db.setReminder(id, (t.reminder ?? now).adding(days: days))
            if let due = t.due, due <= Day(now) { db.setDue(id, Day(now) + 1) }
        default: break
        }
    }

    /// Asks once, when the user sets the first reminder.
    static func askPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func areOff() async -> Bool { await center.notificationSettings().authorizationStatus == .denied }
    static func areAllowed() async -> Bool { await center.notificationSettings().authorizationStatus == .authorized }

    static func refresh(_ db: Database) async {
        var wanted: [String: UNNotificationRequest] = [:]
        for r in db.reminders() {
            let c = UNMutableNotificationContent()
            c.title = r.title
            c.body = db.list(r.listID)?.title ?? ""
            c.sound = .default
            c.categoryIdentifier = "task"
            c.userInfo = ["task": r.taskID, "at": r.date.milliseconds]
            var parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: r.date)
            parts.timeZone = .current
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            wanted[prefix + r.taskID] = UNNotificationRequest(identifier: prefix + r.taskID, content: c, trigger: trigger)
        }
        var outdated: [String] = []
        for p in await center.pendingNotificationRequests() where p.identifier.hasPrefix(prefix) {
            guard let new = wanted[p.identifier] else {
                outdated.append(p.identifier)
                continue
            }
            let (a, b) = (p.content, new.content)
            if a.title == b.title, a.body == b.body, a.userInfo["at"] as? Int64 == b.userInfo["at"] as? Int64 { wanted[p.identifier] = nil }
        }
        center.removePendingNotificationRequests(withIdentifiers: outdated)
        for r in wanted.values { try? await center.add(r) }
        // Finished on another device: the reminder is no longer needed on the lock screen.
        let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
        center.removeDeliveredNotifications(withIdentifiers: shown.filter { db.task(String($0.dropFirst(prefix.count)))?.isDone != false })
    }
}

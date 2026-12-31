import AsterleoCore
import UserNotifications

/// What others have done in the shared lists, as notifications. The texts are written on this device: the server and Apple do not know them.
enum News {
    /// A setting of this device
    static let off = "activity_off"

    /// One for each task, or one for the list if much has happened. The newest is the last.
    static func contents(_ all: [Activity], _ db: Database) -> [UNMutableNotificationContent] {
        var lists: [String] = []
        for a in all where !lists.contains(a.list) { lists.append(a.list) }
        return lists.flatMap { list in
            let own = all.filter { $0.list == list }, name = db.list(list)?.title ?? ""
            if own.count > 3 { return [content(name, tr("Changes: {0}", own.count), list)] }
            return own.map { content($0.who.isEmpty ? name : "\($0.who) · \(name)", text($0), list, $0.task) }
        }
    }

    /// If the phone has been woken up and cannot find out why
    static var unknown: UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.body = tr("Something has changed in your shared lists")
        c.sound = .default
        return c
    }

    static func show(_ contents: [UNMutableNotificationContent]) async {
        for c in contents {
            // A newer notification about the same task takes the place of the old one.
            let task = c.userInfo["open"] as? String ?? "", list = c.userInfo["list"] as? String ?? ""
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "news-\(task.isEmpty ? list : task)", content: c, trigger: nil))
        }
    }

    private static func text(_ a: Activity) -> String {
        switch a.deed {
        case .added: tr("New task: {0}", a.title)
        case .completed: tr("Completed: {0}", a.title)
        case .assigned: tr("Assigned to you: {0}", a.title)
        }
    }

    private static func content(_ title: String, _ body: String, _ list: String, _ task: String = "") -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = list
        c.userInfo = ["list": list, "open": task]
        return c
    }

    /// The link to what the notification is about, if it is one of these
    static func link(_ content: UNNotificationContent) -> URL? {
        guard let list = content.userInfo["list"] as? String else { return nil }
        return URL(string: "asterleo://list/\(list)/\(content.userInfo["open"] as? String ?? "")")
    }
}

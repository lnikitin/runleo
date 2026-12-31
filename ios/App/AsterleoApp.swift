import BackgroundTasks
import AsterleoCore
import SwiftUI
import UserNotifications

@main
struct AsterleoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.brand)
                .environment(delegate.model)
                .environment(delegate.router)
                .onOpenURL { delegate.router.open($0) }
                #if DEBUG
                .task { await delegate.model.signInForTests() }
                #endif
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: delegate.model.becameActive()
            case .background: delegate.model.wentToBackground()
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppModel.refreshTask)) { await delegate.model.backgroundRefresh() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    let router = Router()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Reminders.registerActions()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken address: Data) {
        Task { await model.found(address.map { String(format: "%02x", $0) }.joined()) }
    }

    /// What others have done in a shared list is on the screen already.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { notification.request.content.userInfo["task"] == nil ? [] : [.banner, .list, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let link = News.link(response.notification.request.content) { await MainActor.run { router.open(link) } }
        guard let id = response.notification.request.content.userInfo["task"] as? String else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            if action == UNNotificationDefaultActionIdentifier {
                router.show(task: id)
            } else {
                model.edit { Reminders.perform(action, on: id, in: &$0) }
            }
        }
        await model.sync()
    }
}

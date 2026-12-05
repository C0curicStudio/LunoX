import SwiftUI
import UserNotifications

extension Notification.Name {
    static let lunoRunPrompt = Notification.Name("lunoRunPrompt")
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let p = response.notification.request.content.userInfo["prompt"] as? String {
            await MainActor.run { NotificationCenter.default.post(name: .lunoRunPrompt, object: p) }
        }
    }
}

@main
struct LunoChatApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()
    @State private var browser = BrowserStore()
    @State private var hub = HubModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(browser)
                .environment(hub)
                .onAppear { store.browserStore = browser; store.hubModel = hub; hub.attach(store: store, browser: browser) }
                .onChange(of: phase) { _, p in if p == .active { hub.bridge.kick() } }
                .tint(Theme.accent)
                .preferredColorScheme(store.prefs.colorScheme == 1 ? .light : (store.prefs.colorScheme == 2 ? .dark : nil))
        }
    }
}

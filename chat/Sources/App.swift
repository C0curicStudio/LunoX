import SwiftUI
import UserNotifications
import BackgroundTasks

extension Notification.Name {
    static let lunoRunPrompt = Notification.Name("lunoRunPrompt")
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        AgentBG.register()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        if let d = UserDefaults.standard.data(forKey: "agent.cfg"), let cfg = try? JSONDecoder().decode(AgentConfig.self, from: d), cfg.configured, cfg.notify {
            AgentBG.schedule()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.userInfo["agent"] as? Bool == true {
            await MainActor.run { NotificationCenter.default.post(name: .lunoOpenAgent, object: nil) }
        }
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

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(browser)
                .onAppear { store.browserStore = browser }
                .tint(Theme.accent)
                .preferredColorScheme(store.prefs.colorScheme == 1 ? .light : (store.prefs.colorScheme == 2 ? .dark : nil))
        }
    }
}

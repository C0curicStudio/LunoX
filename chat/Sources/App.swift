import SwiftUI

@main
struct LunoChatApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(Theme.accent)
                .preferredColorScheme(store.prefs.colorScheme == 1 ? .light : (store.prefs.colorScheme == 2 ? .dark : nil))
        }
    }
}

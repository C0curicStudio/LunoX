import AppIntents

struct LunoShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .navy }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewChatIntent(), phrases: ["打开 \(.applicationName) 新对话"], shortTitle: "新对话", systemImageName: "square.and.pencil")
        AppShortcut(intent: OpenBrowserIntent(), phrases: ["用 \(.applicationName) 浏览网页"], shortTitle: "浏览器", systemImageName: "safari")
    }
}

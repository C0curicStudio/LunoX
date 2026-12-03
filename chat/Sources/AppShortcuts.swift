import AppIntents

struct LunoShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .navy }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartVoiceCallIntent(), phrases: ["用 \(.applicationName) 语音通话", "和 \(.applicationName) 聊天"],
                    shortTitle: "语音通话", systemImageName: "waveform")
        AppShortcut(intent: NewChatIntent(), phrases: ["打开 \(.applicationName) 新对话"], shortTitle: "新对话", systemImageName: "square.and.pencil")
        AppShortcut(intent: OpenBrowserIntent(), phrases: ["用 \(.applicationName) 浏览网页"], shortTitle: "浏览器", systemImageName: "safari")
    }
}

import AppIntents
import Foundation

/// 控制中心 / 操作按钮 / 快捷指令共用的意图：设置待办动作并打开 App。
enum PendingAction {
    static let key = "lunox.pendingAction"
    static func set(_ v: String) {
        UserDefaults.standard.set(v, forKey: key)
        SharedConfig.defaults?.set(v, forKey: key)
    }
    static func take() -> String? {
        let a = UserDefaults.standard.string(forKey: key) ?? SharedConfig.defaults?.string(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        SharedConfig.defaults?.removeObject(forKey: key)
        return a
    }
}

struct StartVoiceCallIntent: AppIntent {
    static var title: LocalizedStringResource = "开始语音通话"
    static var description = IntentDescription("和 LunoX 实时语音聊天")
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { PendingAction.set("voice"); return .result() }
}

struct NewChatIntent: AppIntent {
    static var title: LocalizedStringResource = "新对话"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { PendingAction.set("new"); return .result() }
}

struct OpenBrowserIntent: AppIntent {
    static var title: LocalizedStringResource = "打开浏览器"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { PendingAction.set("browser"); return .result() }
}

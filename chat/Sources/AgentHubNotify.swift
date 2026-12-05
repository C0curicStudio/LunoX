import SwiftUI
import UserNotifications
import BackgroundTasks

// 通知：没有推送服务（国内没有 FCM，应用也没有 APNs 后端），所以靠“拉取 + 本地通知”：
//   · App 不在前台但还活着时，每 30 秒拉一次 GET /api/hermes/inbox?unread=1 和 drafts?status=pending
//   · 另外向系统登记一个后台刷新任务（iOS 自己决定何时唤醒，通常十几分钟到几小时，不保证及时）
// 通知里只放一句话标题，不放正文；点开进入 Lunos 再拉全文。App 在前台时不弹（界面里已经有角标）。

extension Notification.Name {
    static let lunoOpenLunos = Notification.Name("lunoOpenLunos")
}

@MainActor
final class HubNotifier {
    static let shared = HubNotifier()
    static let taskID = "app.lunox.hub.refresh"
    private let seenKey = "agenthub.notified"
    private weak var hub: HubModel?
    private var loop: Task<Void, Never>?

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "agenthub.notify") }
        set { UserDefaults.standard.set(newValue, forKey: "agenthub.notify") }
    }

    /// 必须在 App 启动结束前调用（AppDelegate）
    nonisolated static func registerBackground() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            let work = Task { @MainActor in
                let ok = await HubNotifier.shared.poll()
                HubNotifier.shared.scheduleRefresh()
                task.setTaskCompleted(success: ok)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    func scheduleRefresh() {
        guard Self.enabled else { return }
        let r = BGAppRefreshTaskRequest(identifier: Self.taskID)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    func start(_ hub: HubModel) {
        self.hub = hub
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if Self.enabled, UIApplication.shared.applicationState != .active { _ = await self?.poll() }
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    static func requestAuth() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// 返回是否成功联系到后端
    func poll() async -> Bool {
        guard Self.enabled, let hub, !hub.baseText.isEmpty else { return false }
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        var fresh: [(id: String, title: String)] = []
        do {
            let v = try await hub.request("GET", HubPath.inbox, query: ["unread": "1"], timeout: 10).value
            for it in hubItems(v, ["items", "messages", "data"]) {
                guard let id = it.s("id"), !seen.contains(id), it.s("draftId") == nil else { continue }   // 带 draftId 的由草稿那边通知
                fresh.append((id, it.s("title", "subject") ?? "有新消息"))
            }
            let d = try await hub.request("GET", HubPath.drafts, query: ["status": "pending"], timeout: 10).value
            for it in hubItems(d, ["items", "drafts", "data"]) {
                guard let id = it.s("id"), !seen.contains("d-" + id) else { continue }
                fresh.append(("d-" + id, "待确认：" + (it.s("title", "subject") ?? "有一项需要你确认")))
            }
        } catch { return false }
        for f in fresh.prefix(5) {
            let c = UNMutableNotificationContent()
            c.title = "Lunos"
            c.body = f.title
            c.sound = .default
            c.userInfo = ["hub": "lunos", "id": f.id]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hub-" + f.id, content: c, trigger: nil))
        }
        for f in fresh { seen.insert(f.id) }
        UserDefaults.standard.set(Array(seen.suffix(400)), forKey: seenKey)
        return true
    }
}

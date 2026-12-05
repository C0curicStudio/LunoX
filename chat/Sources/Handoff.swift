import SwiftUI

// Lunos → 本地助手：有些事只有手机能做（日历、提醒、定位、文件、本地连接器 / MCP…）。
// Lunos 在回复里放一个 ```local 代码块，App 显示“交给本地助手”卡片；用户点开始后，
// 新开一个本地对话执行，跑完把结果发回 Lunos。

struct HandoffTask: Hashable {
    var title: String
    var task: String
    var key: String { String((title + "|" + task).hashValue) }
}

enum LocalHandoff {
    private static let closed = "```local[ \\t]*\\n([\\s\\S]*?)```"

    static func find(_ text: String) -> [HandoffTask] {
        guard text.contains("```local"), let re = try? NSRegularExpression(pattern: closed) else { return [] }
        let ns = text as NSString
        var out: [HandoffTask] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
            let body = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = body.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let t = J.pick(j, ["task", "prompt", "instruction", "text"]) {
                out.append(HandoffTask(title: J.pick(j, ["title", "name"]) ?? String(t.prefix(16)), task: t))
            } else if !body.isEmpty {
                out.append(HandoffTask(title: String(body.prefix(16)), task: body))
            }
        }
        return out
    }

    /// 气泡里不显示代码块（流式时没闭合的也一起去掉）
    static func strip(_ text: String) -> String {
        guard text.contains("```local") else { return text }
        let s = text.replacingOccurrences(of: closed, with: "", options: .regularExpression)
        return s.replacingOccurrences(of: "```local[\\s\\S]*$", with: "", options: .regularExpression)
    }
}

extension AppStore {
    private static let doneKey = "handoff.done"

    func handoffDone(_ t: HandoffTask) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.doneKey) ?? []).contains(t.key)
    }

    /// 新开一个本地对话，让本地助手（带本地工具和连接器）去做；跑完回写到 Lunos
    func handoffToLocal(_ t: HandoffTask) {
        let lid = ensureLunos()
        setCloudMode(false)
        guard localModel != nil || (provider != nil && effectiveModel != nil) else {
            notice = "先添加本地用的服务商和模型，本地助手才能干活"
            showSettings = true
            return
        }
        var done = UserDefaults.standard.stringArray(forKey: Self.doneKey) ?? []
        done.append(t.key)
        UserDefaults.standard.set(Array(done.suffix(200)), forKey: Self.doneKey)
        if !toolsEnabled { toolsEnabled = true }
        var c = Conversation()
        c.cloud = false
        c.title = "Lunos 交办：" + t.title
        conversations.insert(c, at: 0)
        currentID = c.id
        handoffs[c.id] = lid
        send(t.task)
        mutate(c.id) { $0.title = "Lunos 交办：" + t.title }
    }

    /// 本地对话结束 → 把最后的回答发回 Lunos
    func reportHandoff(_ id: UUID) {
        guard let _ = handoffs[id] else { return }
        handoffs[id] = nil
        guard let c = conversations.first(where: { $0.id == id }) else { return }
        let ans = c.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text ?? "（本地助手没有返回内容）"
        let failed = interrupted.contains(id) || errorText != nil
        receiveAgentMessage(agent: "hermes", text: "【本地助手" + (failed ? "没做完" : "已完成") + "】\n\n" + String(ans.prefix(1500)), label: "本地助手")
        notice = "本地助手" + (failed ? "没做完" : "已完成") + "，结果已发回 Lunos"
    }
}

/// 助手气泡下面的卡片：点“开始”才会真的在手机上动手
struct HandoffCard: View {
    @Environment(AppStore.self) private var store
    let task: HandoffTask
    @State private var started = false

    private var done: Bool { started || store.handoffDone(task) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "iphone.gen3").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.indigo)
                Text("交给本地助手：" + task.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
            }
            Text(task.task).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(5)
            if done {
                Label("已交给本地助手，结果会发回这里", systemImage: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            } else {
                Button { Haptic.tap(); started = true; store.handoffToLocal(task) } label: {
                    Label("在本地助手里开始", systemImage: "play.fill").font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .foregroundStyle(Color.white).background(Color.indigo, in: Capsule())
                }.buttonStyle(PressStyle(scale: 0.97))
            }
        }
        .padding(14)
        .frame(maxWidth: UIScreen.main.bounds.width * 0.86, alignment: .leading)
        .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

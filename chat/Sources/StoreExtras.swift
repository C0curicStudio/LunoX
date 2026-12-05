import Foundation
import UIKit

/// 工具授权请求：敏感工具执行前询问用户。
struct ApprovalRequest: Identifiable {
    let id = UUID()
    let tool: String
    let title: String
    let detail: String
    /// 0 拒绝 1 允许一次 2 本次对话始终允许
    let reply: (Int) -> Void
}

private final class Once: @unchecked Sendable { var used = false }

extension AppStore {
    static let sensitiveTools: Set<String> = ["run_shell", "calendar_add_event", "reminders_add", "clipboard_write",
                                              "schedule_notification", "schedule_task", "scheduled_tasks", "run_workflow", "home_set_power", "open_url"]

    func authorize(_ tc: ToolCall) async -> Bool {
        guard prefs.askBeforeRun, Self.sensitiveTools.contains(tc.name), !alwaysAllow.contains(tc.name), !voiceMode else { return true }
        Haptic.warning()
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = Once()
            approval = ApprovalRequest(tool: tc.name, title: ToolMeta.info(tc.name).title, detail: ToolMeta.preview(tc)) { [weak self] r in
                guard !once.used else { return }
                once.used = true
                if r == 2 { self?.alwaysAllow.insert(tc.name) }
                self?.approval = nil
                cont.resume(returning: r != 0)
            }
        }
    }

    /// 在当前位置插入“上下文已清除”分割线，之后的提问不再带上之前的对话。
    func clearContext() {
        guard !isStreaming, let id = currentID, let c = current, let last = c.messages.last, last.role != .system else { return }
        mutate(id) { $0.messages.append(ChatMessage(role: .system, text: "ctx")) }
        Haptic.confirm(); save()
    }

    /// 压缩上下文：让模型把此前的对话写成摘要，之后只带摘要继续（比清除更不丢信息）。
    func compressContext(focus: String = "") {
        guard !isStreaming, !compressing, let id = currentID, let c = current, let p = provider, let m = effectiveModel else { return }
        var msgs = c.messages
        if let k = msgs.lastIndex(where: { $0.role == .system }) { msgs = Array(msgs[(k + 1)...]) }
        msgs.removeAll { $0.role == .system || $0.speaker.hasPrefix("§") || ($0.hidden && $0.text.hasPrefix("[页面截图]")) }
        guard msgs.count >= 2 else { errorText = "对话太短，不需要压缩"; return }
        var transcript = ""
        for x in msgs {
            let who = x.role == .user ? (x.hidden ? "摘要" : "用户") : (x.speaker.isEmpty ? "助手" : x.speaker)
            var t = ThinkSplit.split(x.text).body
            if t.count > 1500 { t = String(t.prefix(1500)) + "…" }
            let tools = x.toolCalls.map(\.name).joined(separator: "、")
            transcript += "\(who)：\(t)" + (tools.isEmpty ? "" : "（调用了 \(tools)）") + "\n\n"
            if transcript.count > 30000 { break }
        }
        compressing = true; Haptic.confirm()
        Task {
            defer { compressing = false }
            do {
                let sum = try await ChatAPI.complete(provider: p, model: m,
                    system: "你是对话压缩器。把下面的对话压缩成给同一个助手继续对话用的摘要：保留用户的目标、已确定的事实和结论、做过的决定、用户偏好、关键数据 / 代码 / 链接、尚未完成的事项。去掉寒暄和过程。用条目写，尽量短。只输出摘要。" + (focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n用户特别要求保留 / 侧重：" + focus),
                    prompt: transcript, kind: "压缩")
                guard !sum.isEmpty else { errorText = "压缩失败：没有得到摘要"; return }
                mutate(id) { c in
                    c.messages.append(ChatMessage(role: .system, text: "zip"))
                    var h = ChatMessage(role: .user, text: "[此前对话的摘要，请据此继续]\n" + sum); h.hidden = true
                    c.messages.append(h)
                }
                save()
            } catch { errorText = "压缩失败：" + error.localizedDescription }
        }
    }

    /// 从某条消息开始分叉出一个新对话。
    func fork(from mid: UUID) {
        guard let c = current, let i = c.messages.firstIndex(where: { $0.id == mid }) else { return }
        var n = Conversation()
        n.cloud = c.cloud
        n.title = c.title + "（分支）"
        n.messages = c.messages[...i].map { m in
            var m = m
            m.id = UUID()
            m.attachments = m.attachments.map(Attachments.duplicate)
            m.toolCalls = m.toolCalls.map { var t = $0; t.thumb = nil; return t }
            return m
        }
        conversations.insert(n, at: 0)
        currentID = n.id
        Haptic.confirm(); save()
    }

    func setText(_ mid: UUID, _ text: String) {
        guard let id = currentID else { return }
        mutate(id) { c in
            if let i = c.messages.firstIndex(where: { $0.id == mid }) { c.messages[i].text = text }
        }
        save()
    }

    func deleteOne(_ mid: UUID) {
        guard !isStreaming, let id = currentID else { return }
        mutate(id) { c in
            if let i = c.messages.firstIndex(where: { $0.id == mid }) {
                c.messages[i].attachments.forEach(Attachments.remove)
                c.messages[i].toolCalls.forEach { Attachments.removeThumb($0.thumb) }
                c.messages.remove(at: i)
            }
        }
        Haptic.confirm(); save()
    }

    func rename(_ id: UUID, _ title: String) {
        mutate(id) { $0.title = String(title.prefix(60)) }
        save()
    }

    /// 当前对话能不能“继续”（上次被中断，且是普通对话）。
    var canContinue: Bool {
        guard !isStreaming, let id = currentID, interrupted.contains(id), let c = current, c.seats.isEmpty else { return false }
        return !c.messages.isEmpty
    }

    /// 接着上次中断的地方继续：已经跑完的工具结果都保留，模型从那里往下做。
    func continueTask() {
        guard !isStreaming, let id = currentID, let last = current?.messages.last else { return }
        errorText = nil; interrupted.remove(id)
        if last.role == .assistant {
            mutate(id) { c in
                let i = c.messages.count - 1
                for k in c.messages[i].toolCalls.indices where c.messages[i].toolCalls[k].result == nil {
                    c.messages[i].toolCalls[k].result = "（已中断）"; c.messages[i].toolCalls[k].isError = true
                }
                if c.messages[i].toolCalls.isEmpty {
                    var h = ChatMessage(role: .user, text: "继续"); h.hidden = true
                    c.messages.append(h)
                }
            }
        }
        Haptic.confirm()
        run(id)
    }

    /// 在聊天里跳到某条消息。
    func jump(to mid: UUID) { scrollTarget = mid }
}


/// 流式文本的合并器：把一串很碎的 token 攒成约 20 帧/秒再写进对话，界面不抖、也更省电。
@MainActor
final class StreamBuf {
    private var text = ""
    private var reason = ""
    private var last = Date.distantPast
    private var scheduled = false

    func add(text t: String = "", reason r: String = "", store: AppStore, _ id: UUID) {
        text += t; reason += r
        if Date().timeIntervalSince(last) >= 0.05 {
            flush(store, id)
        } else if !scheduled {
            scheduled = true
            Task { @MainActor [weak store] in
                try? await Task.sleep(nanoseconds: 55_000_000)
                self.scheduled = false
                if let store { self.flush(store, id) }
            }
        }
    }

    func flush(_ store: AppStore, _ id: UUID) {
        guard !text.isEmpty || !reason.isEmpty else { return }
        let t = text, r = reason
        text = ""; reason = ""; last = Date()
        store.mutate(id) { c in
            guard let i = c.messages.indices.last else { return }
            c.messages[i].text += t
            c.messages[i].reasoning += r
        }
    }
}

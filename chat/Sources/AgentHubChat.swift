import SwiftUI

// Lunos：和云端 Hermes 对话的页面（和“云端”放在一起，侧边栏单独一个入口）。
// 界面参考 Duet / Muse：顶部左边菜单圆钮、中间智能体图标、灰色卡片回复、底部胶囊输入栏。
//
// 后端对话接口（agent-hub 客户端开发文档第 4 节，后端还没上线，先按契约写）：
//   POST /api/hermes/chat   {"message":"…","sessionId":"<上次返回的 id，空则新建>"}
//   返回 text/event-stream：每行 data: {"delta":"…","sessionId":"…"}（delta 也可能叫 text / content），以 data: [DONE] 结束；
//   也可以直接返回 JSON {"reply":"…","sessionId":"…"}。会话 id 也可放在响应头 X-Session-Id。

// MARK: 智能体图标（由 LunoX 弹簧 logo 改成：线圈 + 青色节点）

struct CoilShape: Shape {
    static let turns = 3.5
    struct Geo { var cx: CGFloat; var rx: CGFloat; var ry: CGFloat; var pitch: CGFloat; var y0: CGFloat }
    static func geo(_ r: CGRect) -> Geo {
        Geo(cx: r.midX, rx: r.width * 0.26, ry: r.height * 0.06, pitch: r.height * 0.15, y0: r.minY + r.height * 0.77)
    }
    /// 线圈末端（青色节点所在位置）
    static func end(_ r: CGRect) -> CGPoint {
        let g = geo(r)
        return CGPoint(x: g.cx + g.rx, y: g.y0 - g.pitch * CGFloat(turns))
    }
    func path(in r: CGRect) -> Path {
        let g = Self.geo(r)
        var p = Path()
        let steps = Int(Self.turns * 40)
        for i in 0...steps {
            let phi = Double(i) / Double(steps) * Self.turns * 2 * .pi
            let x = g.cx - g.rx * CGFloat(cos(phi))
            let y = g.y0 - g.pitch * CGFloat(phi / (2 * .pi)) + g.ry * CGFloat(sin(phi))
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        return p
    }
}

struct AgentMark: View {
    var size: CGFloat = 64
    /// 在思考 / 输出时，青色节点会呼吸
    var active = false
    @State private var pulse = false
    private static let teal = Color(red: 0.125, green: 0.757, blue: 0.659)

    var body: some View {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let dot = CoilShape.end(rect)
        ZStack {
            CoilShape()
                .stroke(Theme.text, style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round, lineJoin: .round))
            Circle().fill(Self.teal.opacity(0.28)).frame(width: size * 0.2, height: size * 0.2)
                .scaleEffect(pulse ? 1.5 : 1).opacity(pulse ? 0.5 : 1)
                .position(dot)
            Circle().fill(Self.teal).frame(width: size * 0.11, height: size * 0.11).position(dot)
        }
        .frame(width: size, height: size)
        .onAppear { setPulse(active) }
        .onChange(of: active) { _, v in setPulse(v) }
    }

    private func setPulse(_ on: Bool) {
        if on { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true } }
        else { withAnimation(.easeOut(duration: 0.2)) { pulse = false } }
    }
}

/// 圆形底的智能体图标（顶部居中、侧边栏入口用）
struct AgentBadge: View {
    var size: CGFloat = 64
    var active = false
    var body: some View {
        ZStack {
            Circle().fill(Theme.surface)
            AgentMark(size: size * 0.78, active: active)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }
}

// MARK: 对话数据

struct HubChatMsg: Codable, Identifiable, Equatable {
    var id = UUID()
    var role: String          // user / assistant
    var text: String
    var time = Date()
    var error = false
    /// 助手主动发来的消息的标题（早报、提醒…）
    var title: String?
    /// 话题标签（同一个 topic 的消息聚成一串）
    var topic: String?
    /// 内容来自外部（邮件、网页…），界面标“来自外部”，不当成助手自己的话
    var external: Bool?
}

/// 一段 Lunos 对话（在云端侧边栏里和云端 Agent 的对话放在一起，只是图标不同）
struct LunosChat: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var updated = Date()
    var session: String?
    var messages: [HubChatMsg] = []
}

@MainActor @Observable
final class HubChat {
    weak var model: HubModel?
    /// 当前这段对话的内容（切换对话时和 chats 互相同步）
    var messages: [HubChatMsg] = []
    var busy = false
    /// 后端返回的会话 id；nil = 下一条消息新建
    var session: String?
    /// 所有 Lunos 对话（侧边栏用）
    var chats: [LunosChat] = []
    var currentID = UUID()
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let key = "agenthub.chat"

    private struct Saved: Codable {
        var chats: [LunosChat]?; var currentID: UUID?
        var session: String?; var messages: [HubChatMsg]?   // 旧版：只有一段对话
        var seen: [String]?; var since: String?
    }
    private var seen: [String] = []
    private var since = ""

    init() {
        guard let d = UserDefaults.standard.data(forKey: Self.key), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        seen = s.seen ?? []; since = s.since ?? ""
        if let cs = s.chats {
            chats = cs
            if let id = s.currentID, let c = cs.first(where: { $0.id == id }) { currentID = id; messages = c.messages; session = c.session }
        } else if let ms = s.messages, !ms.isEmpty {   // 旧版迁移成一段对话
            var c = LunosChat(); c.messages = ms; c.session = s.session; c.title = Self.title(ms)
            chats = [c]; currentID = c.id; messages = ms; session = s.session
        }
    }

    private static func title(_ ms: [HubChatMsg]) -> String {
        let t = ms.first(where: { $0.role == "user" })?.text ?? ms.first?.title ?? ms.first?.text ?? "新对话"
        let one = t.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.isEmpty ? "新对话" : String(one.prefix(24))
    }

    /// 把当前对话写回 chats
    private func flush() {
        let msgs = Array(messages.suffix(200))
        if let i = chats.firstIndex(where: { $0.id == currentID }) {
            if msgs.isEmpty { chats.remove(at: i); return }
            let changed = chats[i].messages.count != msgs.count || chats[i].messages.last?.text != msgs.last?.text
            chats[i].messages = msgs; chats[i].session = session
            if changed { chats[i].updated = Date() }
        } else if !msgs.isEmpty {
            var c = LunosChat(id: currentID); c.messages = msgs; c.session = session; c.title = Self.title(msgs)
            chats.insert(c, at: 0)
        }
    }

    private func save() {
        flush()
        let s = Saved(chats: Array(chats.sorted { $0.updated > $1.updated }.prefix(50)), currentID: currentID, session: nil, messages: nil,
                      seen: Array(seen.suffix(300)), since: since)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    func newChat() {
        stop(); save()
        currentID = UUID(); messages = []; session = nil
        busy = false
        save()
    }

    func select(_ id: UUID) {
        guard id != currentID, let c = chats.first(where: { $0.id == id }) else { return }
        stop(); save()
        currentID = id; messages = c.messages; session = c.session
        busy = false
        save()
    }

    func delete(_ id: UUID) {
        if id == currentID { stop(); currentID = UUID(); messages = []; session = nil; busy = false }
        chats.removeAll { $0.id == id }
        save()
    }

    func rename(_ id: UUID, _ t: String) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].title = t
        save()
    }

    func stop() { task?.cancel(); task = nil }

    /// 拉助手主动发来的消息（早报、提醒、待确认提示），按 id 去重后追加成对话气泡。
    func pullInbox() async {
        guard let model else { return }
        do {
            var q = ["unread": "1"]
            if !since.isEmpty { q["since"] = since }
            let v = try await model.request("GET", HubPath.inbox, query: q, timeout: 10).value
            var added = false
            var newIDs: [String] = []
            for it in hubItems(v, ["messages", "items", "data", "inbox"]) {
                guard let id = it.s("id"), !seen.contains(id) else { continue }
                let text = it.s("body", "text", "content", "message") ?? ""
                guard !text.isEmpty else { continue }
                seen.append(id); newIDs.append(id)
                var m = HubChatMsg(role: "assistant", text: text)
                m.title = it.s("title", "subject")
                m.topic = it.s("topic")
                m.external = it.b("external")
                messages.append(m)
                since = it.s("ts", "createdAt", "created_at", "time") ?? id
                added = true
            }
            if added { save() }
            if !newIDs.isEmpty { _ = await model.send("POST", HubPath.inbox + "/read", body: ["ids": newIDs] as JObj) }
        } catch {}
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy, let model else { return }
        messages.append(HubChatMsg(role: "user", text: text))
        let reply = HubChatMsg(role: "assistant", text: "")
        messages.append(reply)
        busy = true
        save()
        let sid = session
        task = Task { [weak self] in
            var failed: String?
            do {
                if let p = self?.apiProvider() { try await self?.streamAPI(p, reply.id) }
                else {
                    try await model.chatStream(message: text, session: sid,
                                               onDelta: { piece in self?.append(reply.id, piece) },
                                               onSession: { id in self?.session = id })
                }
            }
            catch {
                if !Task.isCancelled { failed = error.localizedDescription }
            }
            self?.finish(reply.id, error: failed)
        }
    }

    /// 走 API 服务商（和本地对话同一套：局域网里的 Hermes Responses API、自己的模型都行）。
    /// auto：后端连不上才用；api：一直用；hub：不用。
    func apiProvider() -> Provider? {
        guard let model, let store = model.store else { return nil }
        let via = model.cfg.chatVia
        if via == "hub" { return nil }
        if via == "auto" && model.healthOK != false { return nil }
        let ps = store.providers.filter { $0.enabled && !$0.models.isEmpty }
        if let id = UUID(uuidString: model.cfg.apiProviderID), let p = ps.first(where: { $0.id == id }) { return p }
        return ps.first(where: { $0.cloud }) ?? ps.first
    }

    private func streamAPI(_ p: Provider, _ replyID: UUID) async throws {
        let hist = messages.filter { !$0.error && !$0.text.isEmpty && $0.id != replyID }.suffix(30)
        let msgs = hist.map { ChatMessage(role: $0.role == "user" ? .user : .assistant, text: $0.text) }
        let m = p.models.first(where: { !p.hidden.contains($0) }) ?? p.models[0]
        let sys = "你是 Lunos，用户的个人助手。用简洁的中文回答，先说结论。"
        for try await ev in ChatAPI.stream(provider: p, model: m, system: sys, messages: msgs, usage: UsageTag(kind: "Lunos")) {
            if case .text(let t) = ev { append(replyID, t) }
        }
    }

    private func append(_ id: UUID, _ piece: String) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].text += piece
    }

    private func finish(_ id: UUID, error: String?) {
        if let i = messages.firstIndex(where: { $0.id == id }) {
            if let error { messages[i].error = true; messages[i].text = (messages[i].text.isEmpty ? "" : messages[i].text + "\n\n") + error }
            else if messages[i].text.isEmpty { messages[i].error = true; messages[i].text = "（没有收到内容）" }
        }
        busy = false; task = nil
        save()
    }
}

extension HubModel {
    /// 发一条消息，流式（SSE）或一次性返回都能处理；每来一段文字调用 onDelta。
    func chatStream(message: String, session: String?, onDelta: @MainActor (String) -> Void, onSession: @MainActor (String) -> Void) async throws {
        let base = baseText
        guard !base.isEmpty else { throw HubError("还没填后端地址（设置里填）") }
        guard let url = URL(string: base + HubPath.chat) else { throw HubError("地址无效：\(base + HubPath.chat)") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": message, "message": message, "sessionId": session ?? "", "stream": true] as JObj)

        let bytes: URLSession.AsyncBytes
        let resp: URLResponse
        do { let r = try await HubNet.session(for: base).bytes(for: req); bytes = r.0; resp = r.1 }
        catch { throw HubNet.friendly(error) }
        guard let http = resp as? HTTPURLResponse else { throw HubError("响应无效") }
        guard (200..<300).contains(http.statusCode) else {
            var text = ""
            for try await line in bytes.lines { text += line + "\n"; if text.count > 1500 { break } }
            throw HubError.api(http.statusCode, text)
        }
        if let sid = http.value(forHTTPHeaderField: "X-Session-Id"), !sid.isEmpty { onSession(sid) }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.contains("event-stream") {
            // 每个 data: 是 Hermes 输出的一行 JSON（有 type）；结束时 event: end，数据 {sessionId,text,error,tokens}。不认识的 type 一律忽略。
            var ev = ""
            var got = false
            for try await line in bytes.lines {
                if line.hasPrefix("event:") { ev = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
                guard line.hasPrefix("data:") else { continue }
                let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if d == "[DONE]" { break }
                let j = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? JObj
                if let sid = j?.s("sessionId", "session_id") { onSession(sid) }
                if ev == "end" {
                    if let e = j?["error"] as? String, !e.isEmpty { throw HubError(e) }
                    if !got, let t = j?.s("text") { onDelta(t) }
                    break
                }
                ev = ""
                if let piece = Self.eventPiece(j), !piece.isEmpty { onDelta((got ? "\n\n" : "") + piece); got = true }
            }
        } else {
            var data = Data()
            for try await b in bytes { data.append(b) }
            let raw = String(data: data, encoding: .utf8) ?? ""
            if let j = (try? JSONSerialization.jsonObject(with: data)) as? JObj {
                if let sid = j.s("sessionId", "session_id") { onSession(sid) }
                if let e = j["error"] as? String, !e.isEmpty { throw HubError(e) }
            }
            onDelta(Self.chatPiece(raw, whole: true) ?? raw)
        }
    }

    /// 流里的一行事件 → 要显示的文字。只认助手文字；system / result / 工具类事件和不认识的 type 返回 nil。
    private static func eventPiece(_ j: JObj?) -> String? {
        guard let j else { return nil }
        guard let type = j.s("type") else { return chatPiece(hubPretty(j)) }   // 没有 type：按 delta / text 这类字段取
        switch type {
        case "assistant":
            let blocks = (j.o("message")?["content"] as? [Any]) ?? (j["content"] as? [Any]) ?? []
            let t = blocks.compactMap { ($0 as? JObj).flatMap { $0.s("type") == "text" ? $0.s("text") : nil } }.joined()
            return t.isEmpty ? (j.o("message")?.s("content")) : t
        case "text", "delta", "content_block_delta", "message_delta":
            return j.s("text", "delta") ?? j.o("delta")?.s("text")
        default: return nil
        }
    }

    private static func chatPiece(_ s: String, whole: Bool = false) -> String? {
        guard let j = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) else { return s }
        if let str = j as? String { return str }
        guard let d = j as? JObj else { return s }
        if let c = (d["choices"] as? [Any])?.first as? JObj {
            if let delta = c["delta"] as? JObj, let t = delta.s("content") { return t }
            if let m = c["message"] as? JObj, let t = m.s("content") { return t }
        }
        let keys = whole ? ["reply", "text", "content", "message", "output", "response", "answer", "delta"] : ["delta", "text", "content", "reply", "message"]
        for k in keys { if let t = d[k] as? String { return t } }
        return whole ? hubPretty(d) : nil
    }
}

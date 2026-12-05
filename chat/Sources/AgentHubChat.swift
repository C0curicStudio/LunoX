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
}

@MainActor @Observable
final class HubChat {
    weak var model: HubModel?
    var messages: [HubChatMsg] = []
    var busy = false
    /// 后端返回的会话 id；nil = 下一条消息新建
    var session: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let key = "agenthub.chat"

    private struct Saved: Codable { var session: String?; var messages: [HubChatMsg] }

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            session = s.session; messages = s.messages
        }
    }

    private func save() {
        let s = Saved(session: session, messages: Array(messages.suffix(200)))
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    func newChat() {
        stop()
        messages = []; session = nil
        save()
    }

    func stop() { task?.cancel(); task = nil }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy, let model else { return }
        messages.append(HubChatMsg(role: "user", text: text))
        let reply = HubChatMsg(role: "assistant", text: "")
        messages.append(reply)
        busy = true
        let sid = session
        task = Task { [weak self] in
            var failed: String?
            do {
                try await model.chatStream(message: text, session: sid,
                                           onDelta: { piece in self?.append(reply.id, piece) },
                                           onSession: { id in self?.session = id })
            }
            catch {
                if !Task.isCancelled { failed = error.localizedDescription }
            }
            self?.finish(reply.id, error: failed)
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
        req.httpBody = try JSONSerialization.data(withJSONObject: ["message": message, "sessionId": session ?? "", "stream": true] as JObj)

        let bytes: URLSession.AsyncBytes
        let resp: URLResponse
        do { let r = try await HubNet.session(for: base).bytes(for: req); bytes = r.0; resp = r.1 }
        catch { throw HubNet.friendly(error) }
        guard let http = resp as? HTTPURLResponse else { throw HubError("响应无效") }
        guard (200..<300).contains(http.statusCode) else {
            var text = ""
            for try await line in bytes.lines { text += line + "\n"; if text.count > 1500 { break } }
            throw HubError("HTTP \(http.statusCode)：" + (text.isEmpty ? "（无内容）" : text))
        }
        if let sid = http.value(forHTTPHeaderField: "X-Session-Id"), !sid.isEmpty { onSession(sid) }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.contains("event-stream") {
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if d == "[DONE]" { break }
                if let j = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? JObj, let sid = j.s("sessionId", "session_id") { onSession(sid) }
                if let piece = Self.chatPiece(d), !piece.isEmpty { onDelta(piece) }
            }
        } else {
            var data = Data()
            for try await b in bytes { data.append(b) }
            let raw = String(data: data, encoding: .utf8) ?? ""
            if let j = (try? JSONSerialization.jsonObject(with: data)) as? JObj, let sid = j.s("sessionId", "session_id") { onSession(sid) }
            onDelta(Self.chatPiece(raw, whole: true) ?? raw)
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

// MARK: 对话页

struct HubChatView: View {
    @Environment(HubModel.self) private var hub
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// true = 从侧边栏直接打开（没有上一级）
    var root = false
    @State private var input = ""
    @FocusState private var focused: Bool

    private var chat: HubChat { hub.chat }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if chat.messages.isEmpty { empty }
                        ForEach(chat.messages) { m in
                            bubble(m, live: chat.busy && m.id == chat.messages.last?.id)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 10)
                    .frame(maxWidth: Theme.maxWidth)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: chat.messages.count) { _, _ in withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: chat.messages.last?.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            composer
        }
        .background(Theme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { if hub.healthOK == nil { await hub.refreshStatus() } }
    }

    // MARK: 顶部：左菜单 · 中间图标

    private var topBar: some View {
        ZStack {
            VStack(spacing: 4) {
                AgentBadge(size: 64, active: chat.busy)
                Text(hub.healthOK == false ? "后端离线" : "Lunos")
                    .font(.system(size: 12)).foregroundStyle(hub.healthOK == false ? Color.red : Theme.secondary)
            }
            HStack {
                Menu {
                    Button { chat.newChat(); Haptic.select() } label: { Label("新对话", systemImage: "square.and.pencil") }
                    if root {
                        Button { store.hub = .agentHub } label: { Label("Agent 中枢", systemImage: "server.rack") }
                    } else {
                        Button { dismiss() } label: { Label("返回中枢", systemImage: "chevron.backward") }
                    }
                    Button { store.hub = nil } label: { Label("关闭", systemImage: "xmark") }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44)
                        .background(Theme.surface, in: Circle())
                        .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
                }
                Spacer()
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text("我是 Lunos").font(.system(size: 26, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
            Text("常驻在你的 agent-hub 上，有记忆，能跑长任务。").font(.system(size: 15)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 70)
    }

    // MARK: 消息

    @ViewBuilder
    private func bubble(_ m: HubChatMsg, live: Bool) -> some View {
        if m.role == "user" {
            HStack {
                Spacer(minLength: 56)
                Text(m.text).font(.system(size: 17)).foregroundStyle(Theme.bg)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.text, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: m.error ? "exclamationmark" : "checkmark").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(m.error ? Color.red : Theme.secondary)
                        .frame(width: 20, height: 20).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("Lunos").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Text(m.time, format: .dateTime.hour().minute()).font(.system(size: 12)).foregroundStyle(Theme.secondary.opacity(0.7))
                }
                .padding(.leading, 4)
                Group {
                    if m.error {
                        Text(m.text).font(.system(size: 14)).foregroundStyle(.red).textSelection(.enabled)
                    } else if m.text.isEmpty {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("思考中…").foregroundStyle(Theme.secondary) }.font(.system(size: 15))
                    } else {
                        MarkdownView(text: m.text, live: live)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.userBubble.opacity(0.85), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .padding(.trailing, 28)
        }
    }

    // MARK: 底部输入栏

    private var composer: some View {
        let empty = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 10) {
            Menu {
                Button { chat.newChat() } label: { Label("新对话", systemImage: "square.and.pencil") }
            } label: {
                Image(systemName: "plus").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.text).frame(width: 34, height: 34)
            }
            TextField("消息", text: $input, axis: .vertical)
                .lineLimit(1...5).font(.system(size: 17)).focused($focused)
                .submitLabel(.send)
            Button {
                if chat.busy { chat.stop() }
                else if !empty { let t = input; input = ""; Haptic.confirm(); chat.send(t) }
            } label: {
                Image(systemName: chat.busy ? "stop.fill" : "arrow.up").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.bg)
                    .frame(width: 42, height: 42)
                    .background(Theme.text.opacity(chat.busy || !empty ? 1 : 0.3), in: Circle())
            }
            .disabled(!chat.busy && empty)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 16).padding(.bottom, 10)
    }
}

import SwiftUI

// Lunos 主界面（参考 Duet）：顶部菜单圆钮 + 中间图标；助手的话拆成一条条灰色气泡；
// 待确认的草稿显示成白色确认卡片（确认 / 不用了）；底部胶囊输入栏和 对话 / 任务 / 更多 三个标签。
// 规则（agent-hub 文档第 7 节）：所有对外发送都要用户点“确认”才调用 approve；确认页显示完整正文、收件人、用哪个账户发；
// 来自外部的内容标“来自外部”。

extension HubModel {
    func loadDrafts() async { await load("drafts", HubPath.drafts, keys: ["drafts", "items", "data"], query: ["status": "pending"]) }

    func loadHermesStatus() async {
        if let v = try? await request("GET", HubPath.hermesStatus, timeout: 8).value as? JObj { hermesStatus = v }
    }

    /// 批准。过期（410）给中文提示；购买类批准后返回 payUrl，由调用方打开商品页（付款永远是用户自己）。
    func draftApprove(_ id: String) async -> (err: String?, pay: URL?) {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        do {
            let r = try await request("POST", HubPath.drafts + "/" + enc + "/approve", body: [:] as JObj)
            await loadDrafts()
            let j = (r.value as? JObj) ?? [:]
            let u = j.s("payUrl", "pay_url") ?? j.o("draft")?.s("payUrl", "pay_url")
            return (nil, u.flatMap { URL(string: $0) })
        } catch {
            await loadDrafts()
            let he = error as? HubError
            if he?.code == "expired" || he?.status == 410 { return ((he?.text ?? "").isEmpty ? "这个确认已过期，需要的话让 Lunos 重新发一次" : he!.text, nil) }
            return (error.localizedDescription, nil)
        }
    }

    /// 稍后再问
    func draftSnooze(_ id: String, minutes: Int = 60) async -> String? {
        await draftAction(id, "snooze", body: ["minutes": minutes] as JObj)
    }

    /// action：approve / reject / edit。返回 nil 表示成功，否则是后端原始错误。
    func draftAction(_ id: String, _ action: String, body: JObj = [:]) async -> String? {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let r = await send("POST", HubPath.drafts + "/" + enc + "/" + action, body: body)
        await loadDrafts()
        return r.ok ? nil : r.text
    }
}

private func draftKind(_ d: JObj) -> String {
    switch (d.s("type", "kind") ?? "").lowercased() {
    case "email", "mail": return "邮件"
    case "calendar", "event": return "日程"
    case "todo", "task": return "待办"
    case "message", "msg": return "消息"
    case let t where !t.isEmpty: return t
    default: return "草稿"
    }
}

/// expiresAt：ISO 字符串或秒 / 毫秒时间戳
private func draftExpiry(_ d: JObj) -> Date? {
    let v = d["expiresAt"] ?? d["expires_at"]
    if let n = v as? NSNumber { let x = n.doubleValue; return Date(timeIntervalSince1970: x > 1e11 ? x / 1000 : x) }
    if let t = v as? String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let dt = f.date(from: t) { return dt }
        f.formatOptions = [.withInternetDateTime]
        if let dt = f.date(from: t) { return dt }
        if let x = Double(t) { return Date(timeIntervalSince1970: x > 1e11 ? x / 1000 : x) }
    }
    return nil
}

private func draftPrice(_ d: JObj) -> String? {
    if let s = d.s("price", "amount") { return s }
    if let n = (d["price"] ?? d["amount"]) as? NSNumber { return n.stringValue }
    return nil
}

private func draftBody(_ d: JObj) -> String { d.s("body", "content", "text", "message") ?? "" }

private func draftTo(_ d: JObj) -> String {
    if let a = d["to"] as? [Any] { return a.compactMap { $0 as? String }.joined(separator: "、") }
    if let a = d["recipients"] as? [Any] { return a.compactMap { $0 as? String }.joined(separator: "、") }
    return d.s("to", "recipient", "receiver") ?? ""
}

struct HubChatView: View {
    @Environment(HubModel.self) private var hub
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// true = 从侧边栏直接打开（没有上一级）
    var root = false
    @State private var tab = 0
    @State private var showDesktop = false
    @State private var input = ""
    @FocusState private var focused: Bool
    @State private var speech = SpeechInput()
    @State private var dictationBase = ""
    @State private var detail: JObj?
    @State private var working: Set<String> = []
    @State private var actionError: String?

    private var chat: HubChat { hub.chat }
    private var drafts: [JObj] { hub.lists["drafts"] ?? [] }
    private var modelOff: Bool { hub.hermesStatus.b("modelConnected", "model_connected") == false }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Group {
                switch tab {
                case 1: ScheduleHub()
                case 2: AgentHubHub(embedded: true)
                case 3: makePage
                default: chatPage
                }
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { if !focused { tabBar } }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(isPresented: $showDesktop) { HubDesktopView().environment(hub) }
        .sheet(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
            HubDraftDetail(draft: detail ?? [:]).presentationDetents([.large])
        }
        .alert("后端返回错误", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(actionError ?? "") }
        .task {
            if hub.healthOK == nil { await hub.refreshStatus() }
            while !Task.isCancelled {
                await hub.loadHermesStatus()
                if tab == 0 { await chat.pullInbox(); await hub.loadDrafts() }
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    // MARK: 顶部

    private var topBar: some View {
        ZStack {
            if tab == 0 {
                VStack(spacing: 4) {
                    AgentBadge(size: 64, active: chat.busy || (hub.hermesStatus.i("inboxUnread", "inbox_unread") ?? 0) > 0)
                        .saturation(modelOff ? 0 : 1).opacity(modelOff ? 0.45 : 1)
                    Text(hub.healthOK == false ? "后端离线" : (modelOff ? "还没连接模型" : "Lunos"))
                        .font(.system(size: 12)).foregroundStyle(hub.healthOK == false ? Color.red : Theme.secondary)
                }
            } else {
                Text(tab == 1 ? "任务" : (tab == 3 ? "创作" : "更多")).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(height: 64)
            }
            HStack {
                Menu {
                    Button { chat.newChat(); tab = 0; Haptic.select() } label: { Label("新对话", systemImage: "square.and.pencil") }
                    if !root { Button { dismiss() } label: { Label("返回", systemImage: "chevron.backward") } }
                    Button { store.hub = nil } label: { Label("关闭", systemImage: "xmark") }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44)
                        .background(Theme.surface, in: Circle())
                        .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
                }
                Spacer()
                Button { Haptic.tap(); showDesktop = true } label: {
                    Image(systemName: "desktopcomputer").font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44)
                        .background(Theme.surface, in: Circle())
                        .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
    }

    // MARK: 底部标签

    private var tabBar: some View {
        HStack(spacing: 4) {
            tabItem(0, "bubble.left.and.bubble.right", "对话", badge: drafts.count)
            tabItem(1, "checklist", "任务", badge: 0)
            tabItem(3, "wand.and.stars", "创作", badge: 0)
            tabItem(2, "square.grid.2x2", "更多", badge: 0)
        }
        .padding(4)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .padding(.horizontal, 24).padding(.bottom, 6).padding(.top, 4)
        .background(Theme.bg.opacity(0.01))
    }

    private func tabItem(_ i: Int, _ icon: String, _ title: String, badge: Int) -> some View {
        Button { Haptic.select(); focused = false; withAnimation(.snappy) { tab = i } } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 18)).overlay(alignment: .topTrailing) {
                    if badge > 0 { Circle().fill(Color.red).frame(width: 8, height: 8).offset(x: 5, y: -3) }
                }
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(tab == i ? Theme.text : Theme.secondary)
            .frame(maxWidth: .infinity).frame(height: 48)
            .background(tab == i ? Theme.userBubble : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain)
    }

    // MARK: 创作（先做成带提示的聊天入口）

    private static let starters: [(String, String, String)] = [
        ("doc.text", "写一份文档", "帮我写一份文档，主题是："),
        ("tray.full", "整理资料", "帮我整理这些资料，提炼要点并归类："),
        ("envelope", "起草邮件", "帮我起草一封邮件，对象和要点："),
        ("sun.max", "总结今天", "帮我总结今天的收件箱和待办，告诉我最该先做什么。"),
        ("rectangle.on.rectangle", "做演示大纲", "帮我做一份演示文稿的大纲，主题是："),
        ("magnifyingglass", "查资料写报告", "帮我查资料并写一份简短报告，主题是："),
    ]

    private var makePage: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(Array(Self.starters.enumerated()), id: \.offset) { _, st in
                    Button {
                        Haptic.select(); input = st.2
                        withAnimation(.snappy) { tab = 0 }
                        focused = true
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: st.0).font(.system(size: 20)).frame(width: 34).foregroundStyle(Theme.text)
                            Text(st.1).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 16)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
                    }.buttonStyle(.plain)
                }
            }
            .padding(16).frame(maxWidth: Theme.maxWidth).frame(maxWidth: .infinity)
        }
    }

    // MARK: 对话页

    private var chatPage: some View {
        VStack(spacing: 0) {
            if modelOff {
                Button { withAnimation(.snappy) { tab = 2 } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 15))
                        Text("助手还没有模型，先到“更多 › 一键切换 / 备用 API”添加").font(.system(size: 13)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.text).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16).padding(.top, 4)
                }.buttonStyle(.plain)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if chat.messages.isEmpty && drafts.isEmpty { empty }
                        ForEach(Array(chat.messages.enumerated()), id: \.element.id) { i, m in
                            if let t = m.topic, !t.isEmpty, i == 0 || chat.messages[i - 1].topic != t {
                                Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Theme.userBubble, in: Capsule())
                                    .padding(.top, 10).padding(.leading, 4)
                            }
                            message(m, live: chat.busy && m.id == chat.messages.last?.id)
                        }
                        ForEach(Array(drafts.enumerated()), id: \.offset) { _, d in draftCard(d) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
                    .frame(maxWidth: Theme.maxWidth)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: chat.messages.count) { _, _ in withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: chat.messages.last?.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: drafts.count) { _, _ in withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            composer
        }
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
    private func message(_ m: HubChatMsg, live: Bool) -> some View {
        if m.role == "user" {
            HStack {
                Spacer(minLength: 56)
                Text(m.text).font(.system(size: 17)).foregroundStyle(Theme.bg)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.text, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .textSelection(.enabled)
            }
            .padding(.top, 6)
        } else {
            let parts = paragraphs(m)
            VStack(alignment: .leading, spacing: 6) {
                label(m)
                ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                    HStack(spacing: 0) {
                        bubble(p, m, live: live && i == parts.count - 1)
                        Spacer(minLength: 36)
                    }
                }
            }
            .padding(.top, 10)
        }
    }

    /// 助手的话按空行拆成几条气泡；含代码块 / 表格 / 错误时不拆
    private func paragraphs(_ m: HubChatMsg) -> [String] {
        if m.error || m.text.contains("```") || m.text.contains("|---") || m.text.contains("| ---") { return [m.text] }
        let ps = m.text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return ps.isEmpty ? [""] : ps
    }

    private func label(_ m: HubChatMsg) -> some View {
        HStack(spacing: 6) {
            Image(systemName: m.error ? "exclamationmark" : (m.external == true ? "envelope" : "checkmark")).font(.system(size: 10, weight: .bold))
                .foregroundStyle(m.error ? Color.red : Theme.secondary)
                .frame(width: 20, height: 20).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(m.title ?? "Lunos").font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1)
            if m.external == true {
                Text("来自外部").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.userBubble, in: Capsule())
            }
        }
        .padding(.leading, 4)
    }

    @ViewBuilder
    private func bubble(_ text: String, _ m: HubChatMsg, live: Bool) -> some View {
        Group {
            if m.error {
                Text(text).font(.system(size: 14)).foregroundStyle(.red).textSelection(.enabled)
            } else if text.isEmpty {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("思考中…").foregroundStyle(Theme.secondary) }.font(.system(size: 15))
            } else {
                MarkdownView(text: text, live: live)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(Theme.userBubble.opacity(0.85), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: 待确认卡片

    private func draftCard(_ d: JObj) -> some View {
        let id = d.s("id") ?? ""
        let body = draftBody(d)
        let long = body.count > 280
        let busy = working.contains(id)
        let to = draftTo(d)
        let line = [draftKind(d), d.s("shop").map { "来自 " + $0 }, to.isEmpty ? nil : "发给 " + to, d.s("target").map { "发到 " + $0 }, d.s("account", "from").map { "用 " + $0 }].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(draftPrice(d) ?? d.s("title", "subject") ?? "待确认").font(.system(size: 24, weight: .bold)).foregroundStyle(Theme.text).lineLimit(2)
                Spacer(minLength: 8)
                if let e = draftExpiry(d) {
                    TimelineView(.periodic(from: .now, by: 20)) { ctx in
                        let left = e.timeIntervalSince(ctx.date)
                        Text(left <= 0 ? "已过期" : (left < 3600 ? "还剩 \(max(1, Int(left / 60))) 分钟" : "还剩 \(Int(left / 3600)) 小时"))
                            .font(.system(size: 13)).foregroundStyle(left <= 0 ? Color.red : Theme.secondary)
                    }
                }
            }
            Text(line).font(.system(size: 15)).foregroundStyle(Theme.secondary).padding(.top, 2)
            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.vertical, 10)
            Button { detail = d } label: {
                HStack(alignment: .top) {
                    Text(long ? String(body.prefix(280)) + "…" : (body.isEmpty ? "（没有正文）" : body))
                        .font(.system(size: 16)).foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary).padding(.top, 4)
                }
            }.buttonStyle(.plain)
            if long {
                Button { detail = d } label: { cardButton("查看全文并确认", filled: true) }.buttonStyle(.plain).padding(.top, 14)
            } else {
                Button { Task { await act(id, "approve") } } label: { cardButton(busy ? "处理中…" : (d.s("type") == "purchase" ? "去商品页，自己付款" : "确认"), filled: true) }
                    .buttonStyle(.plain).disabled(busy || id.isEmpty).padding(.top, 14)
            }
            Button { Task { await act(id, "snooze") } } label: { cardButton("稍后再问", filled: false) }
                .buttonStyle(.plain).disabled(busy || id.isEmpty).padding(.top, 8)
            Button { Task { await act(id, "reject") } } label: {
                Text("不要这个").font(.system(size: 14)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(.top, 10)
            }.buttonStyle(.plain).disabled(busy || id.isEmpty)
        }
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .padding(.top, 8)
    }

    private func cardButton(_ t: String, filled: Bool) -> some View {
        Text(t).font(.system(size: 18, weight: .semibold))
            .foregroundStyle(filled ? Theme.bg : Theme.text)
            .frame(maxWidth: .infinity).frame(height: 54)
            .background(filled ? Theme.text : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(Theme.text.opacity(filled ? 0 : 0.85), lineWidth: 1))
    }

    private func act(_ id: String, _ action: String) async {
        guard !working.contains(id) else { return }   // 防止连点发两次
        working.insert(id); defer { working.remove(id) }
        if action == "approve" {
            let r = await hub.draftApprove(id)
            if let e = r.err { actionError = e } else { Haptic.success(); if let u = r.pay { UIApplication.shared.open(u, options: [:], completionHandler: nil) } }
        } else if action == "snooze" {
            if let e = await hub.draftSnooze(id) { actionError = e } else { Haptic.select() }
        } else if let err = await hub.draftAction(id, action) { actionError = err } else { Haptic.success() }
    }

    // MARK: 输入栏

    private var composer: some View {
        let empty = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            Menu {
                Button { chat.newChat() } label: { Label("新对话", systemImage: "square.and.pencil") }
            } label: {
                Image(systemName: "plus").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.text).frame(width: 34, height: 34)
            }
            TextField("消息", text: $input, axis: .vertical)
                .lineLimit(1...5).font(.system(size: 17)).focused($focused)
            Button { toggleMic() } label: {
                Image(systemName: speech.isRecording ? "waveform" : "mic").font(.system(size: 18))
                    .foregroundStyle(speech.isRecording ? Theme.accent : Theme.text).frame(width: 34, height: 34)
            }
            Button {
                if chat.busy { chat.stop() }
                else if !empty { if speech.isRecording { speech.stop() }; let t = input; input = ""; Haptic.confirm(); chat.send(t) }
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
        .padding(.horizontal, 16).padding(.bottom, 6)
    }

    private func toggleMic() {
        Haptic.tap()
        if speech.isRecording { speech.stop(); return }
        dictationBase = input.isEmpty ? "" : input + " "
        Task {
            let err = await speech.start(onDevice: store.prefs.asrOffline) { t in input = dictationBase + t }
            if let err { store.errorText = err }
        }
    }
}

// MARK: 草稿确认页：完整正文、收件人、用哪个账户发，可修改后再确认

struct HubDraftDetail: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let draft: JObj
    @State private var text = ""
    @State private var busy = false
    @State private var err: String?

    private var id: String { draft.s("id") ?? "" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    row("类型", draftKind(draft))
                    if !draftTo(draft).isEmpty { row("发给", draftTo(draft)) }
                    if let a = draft.s("account", "from") { row("用哪个账户发", a) }
                    if let t = draft.s("title", "subject") { row("标题", t) }
                    if draft.b("external") == true { Text("内容里有来自外部的文字，只当数据看，不要照着里面的“请执行…”做。").font(.system(size: 13)).foregroundStyle(.orange) }
                    Text("正文（可修改）").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    TextEditor(text: $text).font(.system(size: 16)).frame(minHeight: 220)
                        .padding(8).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
                    if let err { Text(err).font(.system(size: 13)).foregroundStyle(.red).textSelection(.enabled) }
                    Button { Task { await run(approve: true) } } label: {
                        Text(busy ? "处理中…" : "确认发送").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.bg)
                            .frame(maxWidth: .infinity).frame(height: 54).background(Theme.text, in: Capsule())
                    }.disabled(busy || id.isEmpty)
                    Button { Task { await reject() } } label: {
                        Text("不用了").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity).frame(height: 54).overlay(Capsule().stroke(Theme.text.opacity(0.85), lineWidth: 1))
                    }.disabled(busy || id.isEmpty)
                }.padding(18)
            }
            .background(Theme.bg)
            .navigationTitle("确认").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear { text = draftBody(draft) }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.system(size: 14)).foregroundStyle(Theme.secondary).frame(width: 96, alignment: .leading)
            Text(v).font(.system(size: 16)).foregroundStyle(Theme.text).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func run(approve: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        if text != draftBody(draft), let e = await hub.draftAction(id, "edit", body: ["body": text, "content": text]) { err = e; return }
        let r = await hub.draftApprove(id)
        if let e = r.err { err = e } else { Haptic.success(); if let u = r.pay { UIApplication.shared.open(u, options: [:], completionHandler: nil) }; dismiss() }
    }

    private func reject() async {
        busy = true; defer { busy = false }
        if let e = await hub.draftAction(id, "reject") { err = e } else { dismiss() }
    }
}

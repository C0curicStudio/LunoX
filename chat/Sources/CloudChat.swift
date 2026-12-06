import SwiftUI
import PhotosUI

/// 云端聊天：iMessage 风格。Claude Code 经 SSH 无头运行（claude -p，流式 JSON），Hermes 走 API。
extension AppStore {
    func sendCloud(_ raw: String, attachments: [Attachment] = []) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        // Lunos 只连 Hermes；Claude Code 只在普通聊天窗口
        let agent = current?.lunos == true ? "hermes" : (current.map { $0.agent.isEmpty ? cloudAgent : $0.agent } ?? (DevServer.shared.configured ? "cc" : "hermes"))
        if agent == "hermes" {
            guard provider != nil else { showCloudConnect = true; return }
            send(text, attachments: attachments); return
        }
        if !attachments.isEmpty { notice = "Claude Code 暂不支持图片，请切到 Hermes（Lunos）发作业照片"; return }
        guard DevServer.shared.configured else { showCloudConnect = true; return }
        if isStreaming { return }
        if current == nil {
            var c = Conversation()
            c.cloud = true; c.agent = "cc"
            conversations.insert(c, at: 0)
            currentID = c.id
        }
        guard let id = currentID else { return }
        mutate(id) { c in
            c.agent = "cc"
            c.messages.append(ChatMessage(role: .user, text: text))
            if c.messages.count == 1, c.parent == nil { c.title = String(text.prefix(24)) }
            c.updated = Date()
        }
        runCC(id, prompt: text)
    }

    func runCC(_ id: UUID, prompt: String) {
        let dev = DevServer.shared
        guard let conv = conversations.first(where: { $0.id == id }) else { return }
        let session = conv.ccSession, fork = conv.fork
        let perm = UserDefaults.standard.string(forKey: "dev.perm") ?? "acceptEdits"
        let rid = String(UUID().uuidString.prefix(8)).lowercased()
        let system = cloudSystem(conv.messages)
        errorText = nil
        let am = ChatMessage(role: .assistant, text: "")
        if conv.lunos { paceIDs.insert(am.id) }
        mutate(id) { $0.messages.append(am) }
        streamingIDs.insert(id); beginBG()
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            var failures = 0
            var sawOutput = false
            do {
                await Tailscale.shared.ensureRunning()
                let ws = Workspace.shared
                let cwd = try await ws.prepare() ?? ""
                _ = try await dev.run(["op": "cc_run", "rid": rid, "prompt": prompt, "session": session, "perm": perm, "fork": fork, "system": system,
                                       "cwd": cwd, "env": ws.envVars])
                var off = 0
                while !Task.isCancelled {
                    do {
                        let r = try await dev.run(["op": "cc_poll", "rid": rid, "offset": off])
                        failures = 0
                        off = r["offset"] as? Int ?? off
                        for line in (r["text"] as? String ?? "").split(separator: "\n") { sawOutput = true; self.applyCC(id, String(line)) }
                        if r["done"] as? Bool == true {
                            if (r["code"] as? Int ?? 0) != 0, !sawOutput {
                                let e = (r["err"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                self.errorText = e.isEmpty ? "Claude Code 没有返回内容" : e
                            }
                            break
                        }
                    } catch {
                        failures += 1
                        if failures > 8 { throw error }
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        continue
                    }
                    try await Task.sleep(nanoseconds: 800_000_000)
                }
                if Task.isCancelled { _ = try? await dev.run(["op": "cc_stop", "rid": rid]) }
            } catch {
                if !Task.isCancelled { self.errorText = error.localizedDescription }
            }
            self.finish(id)
        }
    }

    private func applyCC(_ id: UUID, _ line: String) {
        guard let d = line.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        switch o["type"] as? String {
        case "system":
            if let sid = o["session_id"] as? String, !sid.isEmpty { mutate(id) { $0.ccSession = sid; $0.fork = false } }
        case "assistant":
            let blocks = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            for b in blocks {
                switch b["type"] as? String {
                case "text":
                    guard let t = b["text"] as? String, !t.isEmpty else { continue }
                    mutate(id) { c in
                        guard let i = c.messages.indices.last else { return }
                        if !c.messages[i].text.isEmpty { c.messages[i].text += "\n\n" }
                        c.messages[i].text += t
                    }
                case "tool_use":
                    let name = b["name"] as? String ?? "tool"
                    let inp = b["input"] as? [String: Any] ?? [:]
                    let hint = ["command", "file_path", "pattern", "path", "url", "description", "query"].compactMap { inp[$0] as? String }.first ?? ""
                    let one = "• " + name + (hint.isEmpty ? "" : " " + String(hint.replacingOccurrences(of: "\n", with: " ").prefix(60))) + "\n"
                    mutate(id) { c in if let i = c.messages.indices.last { c.messages[i].reasoning += one } }
                default: break
                }
            }
        case "result":
            if let sid = o["session_id"] as? String, !sid.isEmpty { mutate(id) { $0.ccSession = sid } }
            let res = o["result"] as? String ?? ""
            if o["is_error"] as? Bool == true { errorText = res.isEmpty ? "Claude Code 出错" : res }
            else if !res.isEmpty {
                mutate(id) { c in if let i = c.messages.indices.last, c.messages[i].text.isEmpty { c.messages[i].text = res } }
            }
        default: break
        }
    }

    /// 点彩色标签：进入它的分支聊天（仍归属上级对话），agent 会详细展开
    func openBranch(parent: UUID, msgID: UUID, title: String, line: String) {
        guard let p = conversations.first(where: { $0.id == parent }) else { return }
        let key = msgID.uuidString + "#" + title
        if let bid = p.branches[key], conversations.contains(where: { $0.id == bid }) { currentID = bid; errorText = nil; return }
        var c = Conversation()
        c.cloud = true; c.agent = p.agent.isEmpty ? cloudAgent : p.agent
        c.parent = parent; c.title = title; c.lunos = p.lunos
        c.ccSession = p.ccSession; c.fork = !p.ccSession.isEmpty
        conversations.insert(c, at: 0)
        mutate(parent) { $0.branches[key] = c.id }
        currentID = c.id; errorText = nil
        sendCloud("请详细展开这一条：「\(title)」" + (line.isEmpty ? "" : "：" + line))
    }

    func closeBranch() {
        guard let c = current, let p = c.parent else { return }
        currentID = p; errorText = nil; save()
    }

    /// agent 主动找你：把通知事件作为对方的消息放进它的对话里
    func receiveAgentMessage(agent: String, text: String, label: String = "", draftID: String? = nil) {
        let id = ensureLunos()
        mutate(id) { c in
            var m = ChatMessage(role: .assistant, text: text)
            m.speaker = draftID.map { "draft:" + $0 } ?? label
            if draftID == nil { self.paceIDs.insert(m.id) }
            c.messages.append(m)
            c.updated = Date()
            if currentID != id { c.unread = true }
        }
        save()
    }
}

struct CloudChatView: View {
    @Environment(AppStore.self) private var store
    let openSidebar: () -> Void
    @State private var text = ""
    @State private var expanded: Set<UUID> = []
    @State private var revealed: [UUID: Int] = [:]
    @State private var showModels = false
    @State private var showDrafts = false
    @State private var showRuns = false
    @State private var study: StudyKind?
    @State private var tick = 0
    @State private var showPlus = false
    @State private var sum = StudySummary()
    @State private var pending: [Attachment] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var photoItems: [PhotosPickerItem] = []
    @FocusState private var focused: Bool

    private var conv: Conversation? { store.current }
    private var ready: Bool { store.provider != nil }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if !ready { notConnected } else { messages }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if ready { composer }
                if !focused { tabBar }
            }
        }
        .sheet(isPresented: $showModels) { CloudModelPicker(lunos: true).popup() }
        .sheet(isPresented: $showDrafts) { DraftsSheet() }
        .sheet(isPresented: $showRuns) { RunsSheet() }
        .sheet(isPresented: $showPlus) {
            PlusSheet(
                addImages: { list in
                    for d in list { if let a = Attachments.makeImage(d, name: "作业") { withAnimation(.snappy) { pending.append(a) } } }
                },
                camera: { showCamera = true }, files: { }, allPhotos: { showPhotos = true },
                export: { }, insertText: { text += (text.isEmpty ? "" : " ") + $0 },
                lunosActions: lunosActions)
        }
        .sheet(item: $study) { k in
            StudyHub(initial: k) { q in text = q; focused = true }.presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .task { await LunosPoller.requestAuthorization(); await HubModel.shared.refresh(store.hubProvider) }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for it in items {
                    if let d = try? await it.loadTransferable(type: Data.self), let a = Attachments.makeImage(d, name: "作业") { withAnimation(.snappy) { pending.append(a) } }
                }
                photoItems = []
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in
                if let d = img.jpegData(compressionQuality: 0.9), let a = Attachments.makeImage(d, name: "作业") { withAnimation(.snappy) { pending.append(a) } }
            }.ignoresSafeArea()
        }
    }

    // MARK: 顶栏：菜单 · 当前 agent · 更多

    private var topBar: some View {
        HStack {
            if conv?.parent != nil { circle("chevron.left") { withAnimation(.snappy) { store.closeBranch() } } }
            else { circle("line.3.horizontal") { openSidebar() } }
            Spacer()
            if let cv = conv, cv.parent != nil {
                Text(cv.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .padding(.horizontal, 16).frame(height: 44).glass(Capsule(), interactive: false)
            } else {
                LunosMark(size: 36).frame(width: 64, height: 64).glass(Circle(), interactive: false)
            }
            Spacer()
            HStack(spacing: 8) {
                circle("desktopcomputer") { store.openCloudDesktop() }
                circle("square.and.pencil") { withAnimation(.snappy) { store.newLunosChat() } }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4).background(Theme.bg)
    }

    // MARK: 底部导航：待办 · 错题 · 周小结 · 文件 · 定时（浮动玻璃条）

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(StudyKind.allCases) { k in
                tab(k.icon, k.title, tint: k.color, badge: k == .todo && sum.urgent) { study = k }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .glass(Capsule(), interactive: false)
        .padding(.horizontal, 16).padding(.bottom, 2)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task { await sum.refresh(store) }
    }

    private func tab(_ icon: String, _ label: String, tint: Color, badge: Bool, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(tint).frame(height: 26)
                    .overlay(alignment: .topTrailing) { if badge { Circle().fill(Color.red).frame(width: 9, height: 9).offset(x: 6, y: -1) } }
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text)
            }
            .frame(maxWidth: .infinity).frame(height: 52)
            .contentShape(Capsule())
        }.buttonStyle(PressStyle(scale: 0.92))
    }

    private func circle(_ icon: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
        }.buttonStyle(PressStyle())
    }

    // MARK: 消息

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(conv?.messages.filter { !$0.hidden } ?? []) { m in
                        bubble(m).id(m.id)
                    }
                    if let e = store.errorText {
                        Text(e).font(.system(size: 13)).foregroundStyle(.red).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12).padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: conv?.messages.last?.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: conv?.messages.count) { _, _ in withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: tick) { _, _ in DispatchQueue.main.async { withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } } }
            .defaultScrollAnchor(.bottom)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                for d in [0.05, 0.25, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            .onChange(of: focused) { _, f in
                guard f else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
    }

    /// iMessage / Duet 风格：长回复按段落拆成多个气泡，最后一个带“尾巴”；思考时是三个跳动的点。
    /// 不显示思考和工作过程，只在“打字中”下面露出当前正在做的那一步（一行小字）。
    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        let mine = m.role == .user
        let live = store.isStreaming && m.id == conv?.messages.last?.id
        let links: [URL] = mine ? [] : MapLinks.find(m.text)
        let handoffs: [HandoffTask] = mine ? [] : LocalHandoff.find(m.text)
        let all: [String] = mine ? (m.text.isEmpty ? [] : [m.text]) : Self.paragraphs(LocalHandoff.strip(MapLinks.strip(m.text)))
        // 流式时：出现空行（\n\n）才算前一段写完，写完的段落按 0.4–0.9 秒的间隔一个个冒出来
        let completed = (live && !m.text.hasSuffix("\n\n") && !all.isEmpty) ? all.count - 1 : all.count
        let paced = !mine && store.paceIDs.contains(m.id)
        let visible = paced ? min(completed, revealed[m.id] ?? 0) : completed
        let waiting = !mine && (visible < completed || live)
        if !mine, m.speaker.hasPrefix("draft:") {
            DraftCard(id: String(m.speaker.dropFirst(6)), fallback: m.text).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if !mine, !m.speaker.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.square").font(.system(size: 12))
                        Text(m.speaker).font(.system(size: 13))
                    }.foregroundStyle(Theme.secondary).padding(.leading, 8)
                }
                if mine, !m.attachments.isEmpty {
                    HStack(spacing: 6) { ForEach(m.attachments) { AttachmentChip(att: $0, size: 120) } }
                }
                ForEach(Array(all.prefix(visible).enumerated()), id: \.offset) { i, t in
                    bubbleBody(t, mine: mine, last: i == visible - 1 && !waiting, live: false, m: m)
                }
                if waiting { typing(m) }
                else if !links.isEmpty { ForEach(links.prefix(2), id: \.absoluteString) { link in MapCard(url: link) { fact in store.noteMapFact(fact); if m.id == conv?.messages.last?.id { tick += 1 } } } }
                if !waiting, !handoffs.isEmpty { ForEach(handoffs, id: \.key) { h in HandoffCard(task: h) } }
                if !waiting, !mine, let k = StudyKind.match(m.text + " " + m.speaker) { StudyLinkCard(kind: k) { study = $0 }.padding(.top, 2) }
            }
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: visible)
            .task(id: "\(completed)|\(visible)") {
                guard paced, visible < completed else { return }
                try? await Task.sleep(nanoseconds: UInt64.random(in: 400_000_000...900_000_000))
                guard !Task.isCancelled else { return }
                revealed[m.id] = visible + 1
            }
        }
    }

    private static func shape(mine: Bool, tail: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: !mine && tail ? 5 : 20,
                               bottomTrailingRadius: mine && tail ? 5 : 20, topTrailingRadius: 20, style: .continuous)
    }

    private func bubbleBody(_ t: String, mine: Bool, last: Bool, live: Bool, m: ChatMessage) -> some View {
        Group {
            if mine { Text(t).foregroundStyle(Theme.onAccent) }
            else {
                BriefCard(text: t, live: live, branches: conv?.branches ?? [:], msgID: m.id) { title, line in
                    if let pid = conv?.id { store.openBranch(parent: pid, msgID: m.id, title: title, line: line) }
                }
            }
        }
        .font(.system(size: 17))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(mine ? Theme.selection : Theme.userBubble, in: Self.shape(mine: mine, tail: last))
        .frame(maxWidth: UIScreen.main.bounds.width * 0.82, alignment: mine ? .trailing : .leading)
        .transition(.scale(scale: 0.85, anchor: mine ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
    }

    private func typing(_ m: ChatMessage) -> some View {
        let step = m.reasoning.split(separator: "\n").last(where: { $0.hasPrefix("• ") }).map { String($0.dropFirst(2)) } ?? ""   // 只露出“正在做的那一步”，不显示模型的思考内容
        return VStack(alignment: .leading, spacing: 4) {
            ChatDots().padding(.horizontal, 16).padding(.vertical, 14)
                .background(Theme.userBubble, in: Self.shape(mine: false, tail: true))
            if !step.isEmpty {
                Text(step).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1).padding(.leading, 8)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: step)
        .transition(.scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity))
    }

    /// 按空行拆段（代码块里的空行不拆）
    private static func paragraphs(_ text: String) -> [String] {
        var out: [String] = [], cur: [String] = []
        var fence = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { fence.toggle() }
            if !fence, t.isEmpty {
                if !cur.isEmpty { out.append(cur.joined(separator: "\n")); cur = [] }
            } else { cur.append(line) }
        }
        if !cur.isEmpty { out.append(cur.joined(separator: "\n")) }
        return out
    }

    // MARK: 输入

    private var isOpen: Bool { focused || !text.trimmingCharacters(in: .whitespaces).isEmpty || !pending.isEmpty }
    private var canSend: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty || !pending.isEmpty }

    private var plusMenu: some View {
        Button { Haptic.tap(); focused = false; showPlus = true } label: {
            Image(systemName: "plus").font(.system(size: 20)).foregroundStyle(Theme.text)
                .frame(width: 40, height: 40).background(Theme.userBubble, in: Circle()).contentShape(Circle())
        }.buttonStyle(PressStyle())
    }

    /// 底部抽屉里 Lunos 专用的几项
    private var lunosActions: [PlusAction] {
        var a: [PlusAction] = [
            PlusAction(icon: "cpu", title: "模型与供应商") { showModels = true },
            PlusAction(icon: "checkmark.circle", title: "待确认") { showDrafts = true },
            PlusAction(icon: "questionmark.bubble", title: "任务与提问") { showRuns = true },
            PlusAction(icon: "checklist", title: "学习笔记") { study = .todo },
            PlusAction(icon: "desktopcomputer", title: "云端桌面") { store.openCloudDesktop() },
            PlusAction(icon: "cloud", title: "连接设置") { store.showCloudConnect = true },
        ]
        if let id = conv?.id, !(conv?.messages.isEmpty ?? true) {
            a.append(PlusAction(icon: "trash", title: "清空这段对话") { store.mutate(id) { $0.messages = [] }; store.save() })
        }
        return a
    }

    private var sendButton: some View {
        Button {
            Haptic.confirm()
            if store.isStreaming { store.stop() }
            else { let t = text, a = pending; text = ""; pending = []; store.sendCloud(t, attachments: a) }
        } label: {
            Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.onAccent)
                .frame(width: 40, height: 40).background(Circle().fill(Theme.text.opacity(!canSend && !store.isStreaming ? 0.25 : 1)))
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .disabled(!canSend && !store.isStreaming)
    }

    private var modelPill: some View {
        Button { Haptic.tap(); showModels = true } label: {
            HStack(spacing: 6) {
                LunosMark(size: 18, color: Theme.text)
                Text(store.pillTitle).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 32).background(Theme.userBubble, in: Capsule())
        }.buttonStyle(PressStyle(scale: 0.95))
    }

    /// 和普通聊天的输入栏一致：“＋”在最左边；点开输入框就展开，可以选模型
    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !pending.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pending) { a in
                            AttachmentChip(att: a, size: 64)
                                .overlay(alignment: .topTrailing) {
                                    Button { Attachments.remove(a); withAnimation(.snappy) { pending.removeAll { $0.id == a.id } } } label: {
                                        Image(systemName: "xmark.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.55))
                                    }.offset(x: 6, y: -6)
                                }
                                .padding(.top, 6).padding(.trailing, 6)
                        }
                    }.padding(.horizontal, 8)
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                if !isOpen { plusMenu }
                TextField("Message", text: $text, axis: .vertical).lineLimit(1...6).focused($focused)
                    .font(.system(size: 17)).padding(.horizontal, 8).padding(.vertical, 10)
                if !isOpen { sendButton }
            }
            if isOpen {
                HStack(spacing: 6) {
                    plusMenu
                    modelPill
                    Spacer(minLength: 0)
                    sendButton
                }
                .padding(.top, 2).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(6)
        .background(Theme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: isOpen)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private var notConnected: some View {
        VStack(spacing: 14) {
            CloudGlyph().scaleEffect(1.8).padding(.bottom, 6)
            Button { Haptic.tap(); store.showCloudConnect = true } label: {
                Label("连接云端", systemImage: "cloud").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 22).padding(.vertical, 12).glass(Capsule(), interactive: true)
            }.buttonStyle(PressStyle())
        }
    }
}


/// 助手消息：普通段落走 Markdown；“标题：内容”形式的列表项把标题渲染成可点的彩色标签，点进去是分支聊天
struct BriefCard: View {
    let text: String
    let live: Bool
    let branches: [String: UUID]
    let msgID: UUID
    let onChip: (String, String) -> Void

    private enum Block: Identifiable {
        case text(Int, String)
        case item(Int, String?, String)
        var id: Int { switch self { case .text(let i, _), .item(let i, _, _): return i } }
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        var fence = false
        func flush() { if !para.isEmpty { out.append(.text(out.count, para.joined(separator: "\n"))); para = [] } }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { fence.toggle(); para.append(raw); continue }
            if !fence, let body = Self.bullet(line) {
                flush()
                let (t, r) = Self.split(body)
                out.append(.item(out.count, t, r))
            } else { para.append(raw) }
        }
        flush()
        return out
    }

    private static func bullet(_ l: String) -> String? {
        for p in ["- ", "* ", "• "] where l.hasPrefix(p) { return String(l.dropFirst(p.count)) }
        return nil
    }

    private static func split(_ s: String) -> (String?, String) {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let i = t.firstIndex(where: { $0 == ":" || $0 == "：" }), t.distance(from: t.startIndex, to: i) <= 28 else { return (nil, t) }
        let title = t[t.startIndex..<i].replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        let rest = t[t.index(after: i)...].trimmingCharacters(in: .whitespaces)
        return title.isEmpty || rest.isEmpty ? (nil, t) : (title, rest)
    }

    private func needsYou(_ s: String) -> Bool {
        ["需要你", "等你", "确认", "批准", "审批", "needs your", "approve", "OK"].contains { s.localizedCaseInsensitiveContains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { b in
                switch b {
                case .text(_, let t): MarkdownView(text: t, live: live)
                case .item(_, let title, let rest):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(Theme.secondary)
                        if let title { chip(title, rest) }
                        Text(title == nil ? rest : "：" + rest).font(.system(size: 17)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func chip(_ title: String, _ rest: String) -> some View {
        let warn = needsYou(rest)
        let tint: Color = warn ? .orange : Theme.selection
        let opened = branches[msgID.uuidString + "#" + title] != nil
        return Button { Haptic.select(); onChip(title, rest) } label: {
            HStack(spacing: 5) {
                Image(systemName: warn ? "hand.raised.fill" : "arrow.triangle.2.circlepath").font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                if opened { Circle().fill(tint).frame(width: 5, height: 5) }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }.buttonStyle(.plain)
    }
}

/// “对方正在输入”：三个依次跳动的点
struct ChatDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    let p = (sin(t * 5 - Double(i) * 0.9) + 1) / 2
                    Circle().fill(Theme.secondary).frame(width: 8, height: 8)
                        .scaleEffect(0.7 + 0.3 * p).opacity(0.35 + 0.65 * p)
                }
            }
        }
    }
}

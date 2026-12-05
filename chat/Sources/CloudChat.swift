import SwiftUI

/// 云端聊天：iMessage 风格。Claude Code 经 SSH 无头运行（claude -p，流式 JSON），Hermes 走 API。
extension AppStore {
    func sendCloud(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let agent = current.map { $0.agent.isEmpty ? cloudAgent : $0.agent } ?? cloudAgent
        if agent == "hermes" {
            guard provider != nil else { showCloudConnect = true; return }
            send(text); return
        }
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
            if c.messages.count == 1 { c.title = String(text.prefix(24)) }
            c.updated = Date()
        }
        runCC(id, prompt: text)
    }

    func runCC(_ id: UUID, prompt: String) {
        let dev = DevServer.shared
        guard let conv = conversations.first(where: { $0.id == id }) else { return }
        let session = conv.ccSession
        let perm = UserDefaults.standard.string(forKey: "dev.perm") ?? "acceptEdits"
        let rid = String(UUID().uuidString.prefix(8)).lowercased()
        errorText = nil
        mutate(id) { $0.messages.append(ChatMessage(role: .assistant, text: "")) }
        streamingIDs.insert(id); beginBG()
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            var failures = 0
            var sawOutput = false
            do {
                await Tailscale.shared.ensureRunning()
                _ = try await dev.run(["op": "cc_run", "rid": rid, "prompt": prompt, "session": session, "perm": perm])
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
            if let sid = o["session_id"] as? String, !sid.isEmpty { mutate(id) { $0.ccSession = sid } }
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

    /// agent 主动找你：把通知事件作为对方的消息放进它的对话里
    func receiveAgentMessage(agent: String, text: String) {
        let id: UUID
        if let c = conversations.first(where: { $0.cloud && $0.agent == agent && !streamingIDs.contains($0.id) }) {
            id = c.id
        } else {
            var c = Conversation()
            c.cloud = true; c.agent = agent; c.title = agent == "hermes" ? "Hermes" : "Claude Code"
            conversations.insert(c, at: 0)
            id = c.id
        }
        mutate(id) { c in
            c.messages.append(ChatMessage(role: .assistant, text: text))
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
    @FocusState private var focused: Bool

    private var conv: Conversation? { store.current }
    private var agent: String { conv.map { $0.agent.isEmpty ? store.cloudAgent : $0.agent } ?? store.cloudAgent }
    private var ready: Bool { agent == "hermes" ? store.provider != nil : DevServer.shared.configured }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if !ready { notConnected } else { messages }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { if ready { composer } }
    }

    // MARK: 顶栏：菜单 · 当前 agent · 更多

    private var topBar: some View {
        HStack {
            circle("line.3.horizontal") { openSidebar() }
            Spacer()
            Menu {
                Button { switchAgent("cc") } label: { Label("Claude Code", systemImage: agent == "cc" ? "checkmark" : "asterisk") }
                Button { switchAgent("hermes") } label: { Label("Hermes", systemImage: agent == "hermes" ? "checkmark" : "wind") }
            } label: {
                Image(systemName: agent == "cc" ? "asterisk" : "wind").font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 58, height: 58).glass(Circle(), interactive: true).contentShape(Circle())
            }
            Spacer()
            Menu {
                Button { withAnimation(.snappy) { store.newChat() } } label: { Label("新对话", systemImage: "square.and.pencil") }
                if agent == "cc" { Button { store.showDev = true } label: { Label("终端与管理", systemImage: "terminal") } }
                if store.provider?.desktopURL.isEmpty == false { Button { store.showDesktop = true } label: { Label("云端桌面", systemImage: "display") } }
                Button { store.showCloudConnect = true } label: { Label("连接设置", systemImage: "cloud") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4).background(Theme.bg)
    }

    private func circle(_ icon: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
        }.buttonStyle(PressStyle())
    }

    private func switchAgent(_ a: String) {
        Haptic.select()
        store.cloudAgent = a
        if let c = conv, !c.messages.isEmpty, c.agent != a { withAnimation(.snappy) { store.newChat() } }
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
        }
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        let mine = m.role == .user
        let live = store.isStreaming && m.id == conv?.messages.last?.id
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            if !mine, !m.reasoning.isEmpty {
                let lines = m.reasoning.split(separator: "\n").map(String.init)
                let shown = expanded.contains(m.id) ? lines : (live ? Array(lines.suffix(2)) : [])
                if !live {
                    Button { withAnimation(.snappy) { if expanded.contains(m.id) { expanded.remove(m.id) } else { expanded.insert(m.id) } } } label: {
                        Text("\(lines.count) 步操作").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }.buttonStyle(.plain).padding(.leading, 6)
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { _, l in
                    Text(l).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(1).padding(.leading, 6)
                }
            }
            if m.text.isEmpty {
                if live { ProgressView().controlSize(.small).padding(.horizontal, 16).padding(.vertical, 12).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
            } else {
                Group {
                    if mine { Text(m.text).foregroundStyle(Theme.onAccent) } else { MarkdownView(text: m.text, live: live) }
                }
                .font(.system(size: 17))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(mine ? Theme.selection : Theme.userBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .frame(maxWidth: UIScreen.main.bounds.width * 0.82, alignment: mine ? .trailing : .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    // MARK: 输入

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $text, axis: .vertical).lineLimit(1...5).focused($focused)
                .font(.system(size: 17)).padding(.leading, 16).padding(.vertical, 11)
            Button {
                if store.isStreaming { store.stop() }
                else { let t = text; text = ""; store.sendCloud(t) }
            } label: {
                Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.onAccent)
                    .frame(width: 36, height: 36).background(Circle().fill(Theme.text.opacity(text.trimmingCharacters(in: .whitespaces).isEmpty && !store.isStreaming ? 0.25 : 1)))
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty && !store.isStreaming)
            .padding(.trailing, 6)
        }
        .background(Theme.bg.opacity(0.9), in: Capsule())
        .glass(Capsule(), interactive: false)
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

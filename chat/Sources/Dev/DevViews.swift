import SwiftUI

/// claude-dev：连接、切换 agent、会话延续、终端、上下文记忆
struct DevServerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var dev = DevServer.shared
    @State private var ts = Tailscale.shared
    @State private var target = DevServer.Agent.ccSub
    @State private var providerID: UUID?
    @State private var model = ""
    @State private var allTiers = true
    @State private var cleanupText = ""
    @State private var cleanupMsg: String?

    private var providers: [Provider] { store.providers.filter { !$0.cloud && $0.oauth == nil } }
    private var provider: Provider? { providers.first { $0.id == providerID } }
    private var needsProvider: Bool { target != .ccSub }

    var standalone = false

    var body: some View {
        if standalone { NavigationStack { content } } else { content }
    }

    private var content: some View {
        Group {
            Form {
                connection
                if dev.configured { agentSection; sessionsSection; memorySection; notifySection; retention }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("claude-dev").navigationBarTitleDisplayMode(.inline)
            .toolbar { if standalone { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "chevron.left") } } } }
            .task { if dev.configured { await dev.refresh() } }
        }
    }

    private var connection: some View {
        Section {
            HStack { Text("地址"); TextField("100.x.x.x 或 claude-dev", text: $dev.host).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled() }
            HStack { Text("用户"); TextField("root", text: $dev.user).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled() }
            NavigationLink { KeyField(text: $dev.key) } label: { HStack { Text("SSH 私钥"); Spacer(); Text(dev.key.isEmpty ? "不用（Tailscale SSH）" : "已设置").foregroundStyle(Theme.secondary) } }
            Button { Task { await dev.refresh() } } label: {
                HStack {
                    Label("连接并检查", systemImage: "waveform.path.ecg")
                    Spacer()
                    if dev.busy { ProgressView() }
                    else if let e = dev.error { Text(e).font(.footnote).foregroundStyle(.red).lineLimit(3).multilineTextAlignment(.trailing) }
                    else if dev.status != nil { Text("已连接").font(.footnote).foregroundStyle(.green) }
                }
            }.disabled(!dev.configured || dev.busy)
        } header: { Text("连接") } footer: { Text("只走 Tailscale：先在 设置 › Tailscale 连接。服务器开了 Tailscale SSH 就不用密钥，也不存密码。") }
    }

    @ViewBuilder private var agentSection: some View {
        Section {
            if let s = dev.status {
                LabeledContent("当前", value: DevServer.Agent(rawValue: s.mode)?.title ?? "未记录")
                LabeledContent("Claude Code", value: s.claudeVersion.isEmpty ? "未安装" : s.claudeVersion)
                LabeledContent("Hermes", value: s.hermesVersion.isEmpty ? "未安装" : s.hermesVersion)
                LabeledContent("tmux", value: s.tmux.isEmpty ? "无会话" : s.tmux.joined(separator: "、"))
                LabeledContent("AGENTS.md / PROGRESS.md", value: "\(s.hasAgents ? "有" : "无") / \(s.hasProgress ? "有" : "无")")
            }
            Picker("切换到", selection: $target) { ForEach(DevServer.Agent.allCases) { Text($0.title).tag($0) } }
            if needsProvider {
                Picker("模型提供商", selection: $providerID) {
                    Text("选择…").tag(UUID?.none)
                    ForEach(providers) { p in Text(p.name.isEmpty ? "未命名" : p.name).tag(UUID?.some(p.id)) }
                }
                if let p = provider {
                    Picker("模型", selection: $model) {
                        ForEach(p.models, id: \.self) { Text($0).tag($0) }
                    }
                }
                if target == .ccAPI { Toggle("Opus/Sonnet/Haiku 都用它", isOn: $allTiers) }
            }
            Button {
                Task { await dev.switchAgent(to: target, provider: provider, model: model, allTiers: allTiers) }
            } label: {
                HStack { Label("切换并交接", systemImage: "arrow.left.arrow.right"); Spacer(); if dev.busy { ProgressView() } }
            }.disabled(dev.busy || (needsProvider && (provider == nil || model.isEmpty)))
            ForEach(Array(dev.log.enumerated()), id: \.offset) { _, l in Text(l).font(.footnote).foregroundStyle(Theme.secondary) }
            NavigationLink { TerminalView(session: "cc", title: "Claude Code") } label: { Label("Claude Code 终端", systemImage: "terminal") }
            NavigationLink { TerminalView(session: "hermes", title: "Hermes") } label: { Label("Hermes 终端", systemImage: "terminal") }
        } header: { Text("Agent") } footer: { Text("切换前会让当前 agent 把进度写进 ~/work/PROGRESS.md 并存一条记忆；切换后让新 agent 先读 AGENTS.md、PROGRESS.md 并召回记忆。配置写入前自动备份，Key 只写在服务器上（权限 600）。") }
    }

    private var sessionsSection: some View {
        Section {
            NavigationLink { SessionsView() } label: { Label("Claude Code 会话（resume）", systemImage: "clock.arrow.circlepath") }
        } header: { Text("会话延续") }
    }

    private var memorySection: some View {
        Section {
            NavigationLink { MemoryView() } label: { Label("上下文记忆", systemImage: "brain.head.profile") }
        } header: { Text("记忆") }
    }

    private var notifySection: some View {
        Section {
            Toggle("任务完成 / 等待确认 / 额度用尽时通知", isOn: Binding(get: { dev.notifyOn }, set: { v in Task { await dev.setNotify(v) } }))
            if dev.notifyOn {
                Picker("手机推送渠道", selection: $dev.pushKind) {
                    Text("仅 App 内通知").tag("")
                    Text("ntfy").tag("ntfy")
                    Text("Bark").tag("bark")
                    Text("Webhook").tag("webhook")
                }
                if !dev.pushKind.isEmpty {
                    TextField(dev.pushKind == "ntfy" ? "https://ntfy.sh/你的主题" : (dev.pushKind == "bark" ? "https://api.day.app/你的Key" : "https://…"), text: $dev.pushURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("保存并重启观察者") { Task { await dev.savePush() } }
                }
                ForEach(dev.events.prefix(6)) { e in
                    HStack {
                        Image(systemName: e.kind == "quota" ? "exclamationmark.triangle" : (e.kind == "permission" ? "hand.raised" : "checkmark.circle"))
                            .foregroundStyle(e.kind == "quota" ? .orange : Theme.secondary)
                        Text(e.msg).font(.footnote)
                        Spacer()
                        Text(Date(timeIntervalSince1970: TimeInterval(e.t)).formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(Theme.secondary)
                    }
                }
            }
        } header: { Text("通知") } footer: { Text("服务器上会常驻一个观察者（tmux 会话 lunowatch），盯着 cc 和 hermes 的画面，靠关键词判断状态。App 在前台时弹本地通知；App 在后台或被杀掉时，iOS 不会让它继续检查，需要选 ntfy / Bark / Webhook 由服务器直接推送。判断规则是经验匹配，工具改了提示语可能漏报。") }
    }

    @ViewBuilder private var retention: some View {
        if let s = dev.status {
            Section {
                HStack {
                    Text("会话记录保留（天）")
                    Spacer()
                    TextField("\(s.cleanup ?? 30)", text: $cleanupText).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 70)
                    Button("保存") {
                        Task { cleanupMsg = await dev.setCleanup(Int(cleanupText) ?? 0) ?? "已保存"; cleanupText = "" }
                    }.disabled(Int(cleanupText) == nil)
                }
                if let m = cleanupMsg { Text(m).font(.footnote).foregroundStyle(Theme.secondary) }
            } header: { Text("Claude Code 自己的会话记录") } footer: { Text("cleanupPeriodDays：超期的会话不能再 resume，默认 30 天，这里只允许改大。和“记忆过期”是两回事。") }
        }
    }
}

private struct KeyField: View {
    @Binding var text: String
    var body: some View {
        Form {
            Section { TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).frame(minHeight: 220).textInputAutocapitalization(.never).autocorrectionDisabled() }
                footer: { Text("粘贴 OpenSSH 私钥（无口令）。用 Tailscale SSH 的话留空即可。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg).navigationTitle("SSH 私钥").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 会话延续

struct SessionsView: View {
    @State private var dev = DevServer.shared
    @State private var items: [Item] = []
    @State private var loading = true
    @State private var err: String?
    @State private var msg: String?

    struct Item: Identifiable { let id: String; let cwd: String; let mtime: Int; let title: String }

    var body: some View {
        List {
            if loading { ProgressView() }
            if let e = err { Text(e).foregroundStyle(.red).font(.footnote) }
            if let m = msg { Text(m).foregroundStyle(Theme.secondary).font(.footnote) }
            ForEach(items) { s in
                Button {
                    Task {
                        msg = "正在用 claude --resume 接着这个会话…"
                        await dev.switchAgent(to: dev.status.flatMap { DevServer.Agent(rawValue: $0.mode) } ?? .ccSub, provider: nil, model: "", allTiers: false, resumeID: s.id, resumeCwd: s.cwd)
                        msg = dev.error ?? "已在 tmux 的 cc 会话里恢复"
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title.isEmpty ? "（无标题）" : s.title).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(2)
                        Text("\(s.cwd.isEmpty ? "—" : s.cwd) · \(Date(timeIntervalSince1970: TimeInterval(s.mtime)).formatted(.relative(presentation: .named)))")
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("会话").navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let r = try await dev.run(["op": "sessions", "limit": 40])
                items = (r["sessions"] as? [[String: Any]] ?? []).map {
                    Item(id: $0["id"] as? String ?? "", cwd: $0["cwd"] as? String ?? "", mtime: $0["mtime"] as? Int ?? 0, title: $0["title"] as? String ?? "")
                }
            } catch { err = error.localizedDescription }
            loading = false
        }
    }
}

// MARK: tmux 终端（断线不丢，重新连上看到最新画面）

struct TerminalView: View {
    let session: String
    let title: String
    @State private var dev = DevServer.shared
    @State private var text = ""
    @State private var alive = true
    @State private var input = ""
    @State private var err: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? (alive ? "…" : "tmux 会话 \(session) 还没启动。去上一页点“切换并交接”启动。") : text)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12).textSelection(.enabled)
                    Color.clear.frame(height: 1).id("end")
                }
                .background(Theme.userBubble.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12)
                .onChange(of: text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let e = err { Text(e).font(.footnote).foregroundStyle(.red).padding(.horizontal, 14) }
            HStack(spacing: 0) {
                ForEach([("Esc", "Escape"), ("^C", "C-c"), ("↑", "Up"), ("↓", "Down"), ("Tab", "Tab"), ("y", "y"), ("n", "n")], id: \.0) { label, key in
                    Button { Task { await send("", [key]) } } label: {
                        Text(label).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 34)
                    }.buttonStyle(PressStyle())
                }
            }.padding(.horizontal, 12)
            HStack(spacing: 8) {
                TextField("发给 \(title)…", text: $input, axis: .vertical).lineLimit(1...4)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.userBubble.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Button { let t = input; input = ""; Task { await send(t, ["Enter"]) } } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).foregroundStyle(Theme.accent)
                }.disabled(input.isEmpty)
            }.padding(12)
        }
        .background(Theme.bg).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                if let r = try? await dev.run(["op": "capture", "session": session, "lines": 120]) {
                    alive = r["alive"] as? Bool ?? false
                    let t = r["text"] as? String ?? ""
                    if t != text { text = t }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func send(_ t: String, _ keys: [String]) async {
        do { _ = try await dev.run(["op": "send", "session": session, "text": t, "keys": keys]); err = nil } catch { err = error.localizedDescription }
    }
}

import SwiftUI
import UserNotifications

// Lunos 智能体页：消息按主题分组，点开一个主题就展开成普通聊天；
// 需要你确认的事（发邮件、发消息、购买…）做成确认卡片；底部是 对话 / 待办 / 更多。

struct AgentRoute: Identifiable, Hashable {
    var id = UUID()
    var topic: String
    var first: String?
}

private func relative(_ d: Date?) -> String? {
    guard let d, d > Date(timeIntervalSince1970: 86400) else { return nil }
    let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "zh_CN"); f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

private func inlineMarkdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: true, interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
}

// MARK: 主页

struct AgentHome: View {
    @Environment(AppStore.self) private var store
    @State private var model = AgentModel()
    @State private var tab = 0
    @State private var route: AgentRoute?
    @State private var input = ""
    @FocusState private var focused: Bool

    private var cfg: AgentConfig { store.prefs.agent }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            Group {
                switch tab {
                case 0: feed
                case 1: AgentTasksView(model: model)
                default: AgentMoreView(model: model)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route) { r in AgentChatView(model: model, route: r) }
        .task { await model.refresh(cfg) }
        .onChange(of: store.prefs.agent) { _, _ in store.save() }
    }

    // MARK: 对话（消息流）

    private var feed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                orb
                if !cfg.configured {
                    setupCard
                } else {
                    if let e = model.error {
                        Text(e).font(.footnote).foregroundStyle(.red)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    if model.groups.isEmpty && model.openDrafts.isEmpty && !model.loading && model.error == nil {
                        Text("还没有消息。智能体有事会出现在这里，也可以直接在下面发消息给它。")
                            .font(.system(size: 15)).foregroundStyle(Theme.secondary).padding(.horizontal, 6)
                    }
                    ForEach(model.groups) { g in
                        AgentTopicBlock(group: g) { Haptic.tap(); route = AgentRoute(topic: g.topic, first: nil) }
                    }
                    ForEach(model.openDrafts) { d in AgentDraftCard(model: model, draft: d) }
                }
            }
            .frame(maxWidth: Theme.maxWidth, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refresh(cfg) }
    }

    private var orb: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.9)).frame(width: 30, height: 30)
                    .scaleEffect(model.loading ? 1.25 : 1).animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: model.loading)
            }
            .frame(width: 72, height: 72).glass(Circle())
            Text("Lunos").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接云端智能体").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
            Text("填入服务器地址和密钥后，它的消息、待确认的事和聊天都会出现在这里。手机需要先连上 Tailscale。")
                .font(.system(size: 15)).foregroundStyle(Theme.secondary)
            NavigationLink { AgentSettingsView() } label: {
                Text("去填写").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.bg)
                    .frame(maxWidth: .infinity).frame(height: 48).background(Theme.text, in: Capsule())
            }
        }
        .padding(18).background(Theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    // MARK: 底栏

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if tab == 0 { composer }
            tabBar
        }
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 16).padding(.bottom, 6).padding(.top, 6)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4))
                .padding(.top, -20).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("发消息给 Lunos", text: $input, axis: .vertical)
                .lineLimit(1...4).focused($focused).font(.system(size: 17))
                .submitLabel(.send).onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.bg).frame(width: 36, height: 36)
                    .background(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.secondary.opacity(0.4) : Theme.text, in: Circle())
            }.buttonStyle(PressStyle())
        }
        .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
        .glass(Capsule())
    }

    private func send() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Haptic.confirm(); input = ""; focused = false
        route = AgentRoute(topic: "对话", first: t)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabItem(0, "bubble.left.and.bubble.right", "对话", nil)
            tabItem(1, "checklist", "待办", model.openDrafts.isEmpty ? nil : "\(model.openDrafts.count)")
            tabItem(2, "ellipsis.circle", "更多", nil)
        }
        .padding(4).glass(Capsule())
    }

    private func tabItem(_ i: Int, _ icon: String, _ title: String, _ badge: String?) -> some View {
        Button { Haptic.select(); withAnimation(.snappy(duration: 0.25)) { tab = i } } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(tab == i ? Theme.text : Theme.secondary)
            .frame(maxWidth: .infinity).frame(height: 50)
            .background { if tab == i { Capsule().fill(Theme.userBubble) } }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16).background(Color.red, in: Capsule())
                        .offset(x: -22, y: 2)
                }
            }
            .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

// MARK: 一个主题（点开展开成聊天）

struct AgentStateBadge: View {
    let state: AgentInboxItem.State
    var body: some View {
        switch state {
        case .needsYou:
            Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(.orange)
                .frame(width: 22, height: 22).background(Color.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .done:
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22).background(Theme.hairline.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .working:
            ProgressView().controlSize(.mini)
                .frame(width: 22, height: 22).background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .info:
            Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22).background(Theme.hairline.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

struct AgentTopicBlock: View {
    let group: AgentModel.Group
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: open) {
                HStack(spacing: 8) {
                    AgentStateBadge(state: group.state)
                    Text(group.topic).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
                    if let r = relative(group.latest == .distantPast ? nil : group.latest) {
                        Text(r).font(.system(size: 12)).foregroundStyle(Theme.secondary.opacity(0.7))
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondary.opacity(0.6))
                }
            }.buttonStyle(PressStyle(scale: 0.97))
            let shown = Array(group.items.suffix(3))
            if group.items.count > shown.count {
                Text("还有 \(group.items.count - shown.count) 条更早的…").font(.system(size: 12)).foregroundStyle(Theme.secondary.opacity(0.7)).padding(.leading, 4)
            }
            ForEach(shown) { it in
                Text(inlineMarkdown(it.text))
                    .font(.system(size: 17)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .frame(maxWidth: 340, alignment: .leading)
                    .onTapGesture(perform: open)
            }
        }
    }
}

// MARK: 确认卡片

struct AgentDraftCard: View {
    @Environment(AppStore.self) private var store
    let model: AgentModel
    let draft: AgentDraft
    @State private var busy = false
    @State private var expanded = false
    @State private var editing = false
    @State private var editText = ""

    private var cfg: AgentConfig { store.prefs.agent }

    private func expiry(_ d: Date) -> String {
        let m = Int(d.timeIntervalSinceNow / 60)
        if m <= 0 { return "已过期" }
        return m >= 120 ? "\(m / 60) 小时后过期" : "\(m) 分钟后过期"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                if let a = draft.amount {
                    Text(a).font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.text)
                } else {
                    Label(draft.kindName, systemImage: draft.kindIcon).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if let e = draft.expires { Text(expiry(e)).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
            }
            Text(draft.title).font(.system(size: 19)).foregroundStyle(Theme.secondary)
            if !draft.body.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    HStack(alignment: .top) {
                        Text(draft.body).font(.system(size: 16)).foregroundStyle(Theme.text)
                            .lineLimit(expanded ? nil : 3).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: expanded ? "chevron.up" : "chevron.right").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                }.buttonStyle(.plain)
            }
            if draft.isPurchase {
                Text("只交接商品链接，付款需要你自己完成。").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            Button { primary() } label: {
                Group {
                    if busy { ProgressView().tint(Theme.bg) }
                    else { Text(draft.isPurchase && draft.url != nil ? "打开商品链接" : "批准") }
                }
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.bg)
                .frame(maxWidth: .infinity).frame(height: 52).background(Theme.text, in: Capsule())
            }.buttonStyle(PressStyle(scale: 0.98)).disabled(busy)
            Button { run("snooze", extra: ["minutes": 60]) } label: {
                Text("稍后").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1.2))
            }.buttonStyle(PressStyle(scale: 0.98)).disabled(busy)
        }
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .contextMenu {
            if draft.isPurchase { Button { run("approve") } label: { Label("标记已处理", systemImage: "checkmark") } }
            Button { editText = draft.body.isEmpty ? draft.title : draft.body; editing = true } label: { Label("编辑内容", systemImage: "pencil") }
            Button(role: .destructive) { run("reject") } label: { Label("拒绝", systemImage: "xmark") }
        }
        .alert("编辑草稿", isPresented: $editing) {
            TextField("内容", text: $editText, axis: .vertical)
            Button("保存") { run("edit", extra: ["text": editText, "body": editText]) }
            Button("取消", role: .cancel) {}
        }
    }

    private func primary() {
        Haptic.confirm()
        if draft.isPurchase, let u = draft.url {
            store.hub = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                store.showBrowser = true
                store.browserStore?.open(u, newTab: true)
            }
            return
        }
        run("approve")
    }

    private func run(_ action: String, extra: [String: Any] = [:]) {
        busy = true
        Task {
            await model.act(cfg, draft, action, extra: extra)
            busy = false
        }
    }
}

// MARK: 待办

struct AgentTasksView: View {
    @Environment(AppStore.self) private var store
    let model: AgentModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !store.prefs.agent.configured {
                    Text("先在「更多 › 连接设置」填写服务器地址。").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                }
                if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
                sectionTitle("待你确认")
                if model.openDrafts.isEmpty {
                    Text("没有需要你处理的事").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                }
                ForEach(model.openDrafts) { d in AgentDraftCard(model: model, draft: d) }
                let done = model.drafts.filter { !$0.isOpen }
                if !done.isEmpty {
                    sectionTitle("已处理")
                    VStack(spacing: 0) {
                        ForEach(done) { d in
                            HStack(spacing: 12) {
                                Image(systemName: d.kindIcon).frame(width: 24).foregroundStyle(Theme.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.title).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(1)
                                    Text(d.status).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                            }.padding(.horizontal, 16).padding(.vertical, 12)
                            if d.id != done.last?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 52) }
                        }
                    }
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                sectionTitle("定时任务")
                AgentJSONRows(path: "/api/hermes/cron", keys: ["cron", "jobs", "tasks", "items", "data"])
            }
            .frame(maxWidth: Theme.maxWidth, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await model.refresh(store.prefs.agent) }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.text)
    }
}

// MARK: 通用：把某个接口的列表显示成行（字段名不确定，所以宽松）

struct AgentJSONRows: View {
    @Environment(AppStore.self) private var store
    let path: String
    let keys: [String]
    @State private var rows: [[String: Any]] = []
    @State private var rawText = ""
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loading { ProgressView().padding(16) }
            else if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(16) }
            else if rows.isEmpty {
                Text(rawText.isEmpty ? "（空）" : rawText).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .textSelection(.enabled).padding(16)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(J.pick(r, ["name", "title", "label", "id", "email", "type"]) ?? "项目 \(i + 1)")
                            .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                        if let s = J.pick(r, ["status", "state", "schedule", "cron", "description", "desc", "kind", "address", "enabled"]) {
                            Text(s).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    if i < rows.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 16) }
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task { await load() }
    }

    private func load() async {
        loading = true; defer { loading = false }
        guard let c = HermesClient(store.prefs.agent) else { error = "还没有填写服务器地址"; return }
        do {
            let d = try await c.ok("GET", path, timeout: 40)
            rows = J.list(J.parse(d), keys: keys)
            rawText = J.pretty(d)
            error = nil
        } catch { self.error = HermesClient.explain(error) }
    }
}

struct AgentJSONPage: View {
    let title: String
    let path: String
    let keys: [String]
    var body: some View {
        ScrollView {
            AgentJSONRows(path: path, keys: keys).padding(16).frame(maxWidth: Theme.maxWidth)
        }
        .background(Theme.bg).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 更多

struct AgentMoreView: View {
    @Environment(AppStore.self) private var store
    let model: AgentModel

    var body: some View {
        List {
            Section {
                NavigationLink { AgentSettingsView() } label: { Label("连接设置", systemImage: "link") }
                NavigationLink { AgentProvidersView() } label: { Label("模型供应商", systemImage: "key") }
                NavigationLink { AgentMCPView() } label: { Label("MCP 连接", systemImage: "puzzlepiece.extension") }
            } footer: { Text(store.prefs.agent.configured ? "已填写服务器地址。" : "还没有填写服务器地址。") }
            Section("智能体") {
                NavigationLink { AgentJSONPage(title: "账号", path: "/api/hermes/accounts", keys: ["accounts", "items", "data"]) } label: { Label("账号（邮箱、微信、飞书、QQ）", systemImage: "person.crop.circle") }
                NavigationLink { AgentJSONPage(title: "服务连接器", path: "/api/hermes/connectors", keys: ["connectors", "items", "data"]) } label: { Label("服务连接器", systemImage: "square.grid.2x2") }
                NavigationLink { AgentJSONPage(title: "定时任务", path: "/api/hermes/cron", keys: ["cron", "jobs", "tasks", "items", "data"]) } label: { Label("定时任务", systemImage: "clock") }
                NavigationLink { AgentJSONPage(title: "会话", path: "/api/sessions", keys: ["sessions", "items", "data"]) } label: { Label("会话记录", systemImage: "text.bubble") }
            }
            Section {
                NavigationLink { AgentDiagView() } label: { Label("诊断", systemImage: "stethoscope") }
            } footer: { Text("显示每个接口的原始返回。有显示不对的地方，把这里的内容复制给我就能对上。") }
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: 连接设置

struct AgentSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var testing = false
    @State private var result = ""

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                TextField("地址，如 https://xxx.ts.net", text: $store.prefs.agent.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("API 密钥（hk- 开头）", text: $store.prefs.agent.apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("模型名", text: $store.prefs.agent.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("服务器") } footer: {
                Text("服务器只在 tailnet 内可访问，手机需要先连上 Tailscale。管理接口不需要密钥，只有聊天用密钥。")
            }
            Section {
                Button { Task { await test() } } label: {
                    HStack { Text("测试连接"); Spacer(); if testing { ProgressView() } }
                }.disabled(testing)
                if !result.isEmpty { Text(result).font(.system(size: 13)).foregroundStyle(Theme.secondary).textSelection(.enabled) }
            }
            Section {
                Toggle("新消息时本地通知", isOn: $store.prefs.agent.notify)
                    .onChange(of: store.prefs.agent.notify) { _, on in
                        if on { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) } }
                    }
            } footer: { Text("服务器没有推送：App 打开或回到前台时才会去拉取，有新的才通知。") }
            Section {
                Button("加到普通聊天的服务商里") {
                    Haptic.confirm()
                    result = store.registerAgentProvider() ? "已添加并选中「Lunos 智能体」，主聊天里也能直接用。" : "请先填写服务器地址。"
                }
            } footer: { Text("在“＋”面板的「连接方式」里也能一键切到 Hermes。") }
        }
        .navigationTitle("连接设置").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs.agent) { _, _ in store.save() }
    }

    private func test() async {
        testing = true; defer { testing = false }
        guard let c = HermesClient(store.prefs.agent) else { result = "请先填写服务器地址。"; return }
        var out: [String] = []
        do { let r = try await c.send("GET", "/api/health"); out.append("健康检查：HTTP \(r.status)") } catch { out.append("健康检查：" + HermesClient.explain(error)) }
        do { let r = try await c.send("GET", "/v1/models", auth: true); out.append("模型列表（带密钥）：HTTP \(r.status)") } catch { out.append("模型列表：" + HermesClient.explain(error)) }
        result = out.joined(separator: "\n")
    }
}

// MARK: 模型供应商（备用 API）

struct AgentProvidersView: View {
    @Environment(AppStore.self) private var store
    @State private var rows: [AgentProviderRow] = []
    @State private var active = Set<String>()
    @State private var loading = false
    @State private var error: String?
    @State private var note: String?

    @State private var preset = "deepseek"
    @State private var apiKey = ""
    @State private var model = ""
    @State private var openaiURL = ""
    @State private var anthropicURL = ""
    @State private var useNow = true
    @State private var adding = false

    private let presets = ["deepseek", "kimi", "glm", "custom"]

    var body: some View {
        List {
            Section {
                if loading && rows.isEmpty { ProgressView() }
                ForEach(rows) { r in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.system(size: 16, weight: .medium))
                            Text([r.model, r.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if active.contains(r.id) {
                            Text("使用中").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                        } else {
                            Button("使用") { Task { await use(r.id) } }.font(.system(size: 14)).buttonStyle(.bordered)
                        }
                    }
                    .swipeActions { Button("删除", role: .destructive) { Task { await remove(r.id) } } }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("已有供应商") } footer: { Text("Hermes 还没接模型时，先在下面添加一个，再点“使用”。") }

            Section("添加") {
                Picker("类型", selection: $preset) {
                    Text("DeepSeek").tag("deepseek"); Text("Kimi").tag("kimi"); Text("智谱 GLM").tag("glm"); Text("自定义").tag("custom")
                }
                if preset == "custom" {
                    TextField("OpenAI 兼容地址 openaiBaseUrl", text: $openaiURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Anthropic 兼容地址 anthropicBaseUrl（可空）", text: $anthropicURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                SecureField("API Key", text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("模型（可空，用预设默认）", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("添加后让 Hermes 使用它", isOn: $useNow)
                Button { Task { await add() } } label: {
                    HStack { Text("添加"); Spacer(); if adding { ProgressView() } }
                }.disabled(adding || apiKey.trimmingCharacters(in: .whitespaces).isEmpty || (preset == "custom" && openaiURL.isEmpty && anthropicURL.isEmpty))
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("模型供应商").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func strings(_ v: Any?) -> [String] {
        if let s = v as? String { return [s] }
        if let a = v as? [Any] { return a.flatMap { strings($0) } }
        if let d = v as? [String: Any] { return d.values.flatMap { strings($0) } }
        return []
    }

    private func load() async {
        guard let c = HermesClient(store.prefs.agent) else { error = "请先在连接设置里填写服务器地址"; return }
        loading = true; defer { loading = false }
        var raw: [[String: Any]] = []
        do {
            let d = try await c.ok("GET", "/api/providers")
            raw = J.list(J.parse(d), keys: ["providers", "items", "data"])
            rows = raw.enumerated().map { AgentProviderRow($1, index: $0) }
            error = nil
        } catch { self.error = HermesClient.explain(error) }
        var ids = Set<String>()
        if let d = try? await c.ok("GET", "/api/active") { ids = Set(strings(J.parse(d))) }
        // 兼容“供应商对象自带 active 标记”的情况
        for r in raw where (r["active"] as? Bool) == true {
            if let id = J.pick(r, ["id", "name", "preset"]) { ids.insert(id) }
        }
        active = ids
    }

    private func use(_ id: String) async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        do {
            _ = try await c.ok("POST", "/api/switch", body: ["target": "hermes", "provider": id])
            Haptic.success(); note = "Hermes 已切换到「\(id)」"
        } catch { self.error = "切换失败：" + HermesClient.explain(error) }
        await load()
    }

    private func remove(_ id: String) async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        do { _ = try await c.ok("DELETE", "/api/providers?id=\(enc)"); Haptic.success() }
        catch { self.error = "删除失败：" + HermesClient.explain(error) }
        await load()
    }

    private func add() async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        adding = true; defer { adding = false }
        let before = Set(rows.map { $0.id })
        var body: [String: Any] = ["apiKey": apiKey.trimmingCharacters(in: .whitespacesAndNewlines)]
        if preset == "custom" {
            if !openaiURL.isEmpty { body["openaiBaseUrl"] = openaiURL.trimmingCharacters(in: .whitespaces) }
            if !anthropicURL.isEmpty { body["anthropicBaseUrl"] = anthropicURL.trimmingCharacters(in: .whitespaces) }
        } else { body["preset"] = preset }
        if !model.trimmingCharacters(in: .whitespaces).isEmpty { body["model"] = model.trimmingCharacters(in: .whitespaces) }
        do {
            _ = try await c.ok("POST", "/api/providers", body: body)
            Haptic.success(); apiKey = ""; error = nil; note = "已添加"
            await load()
            if useNow, let new = rows.first(where: { !before.contains($0.id) }) { await use(new.id) }
        } catch { self.error = "添加失败：" + HermesClient.explain(error) }
    }
}

// MARK: MCP 列表（读 /api/mcp 的文字，不按 MCP 协议连）

struct AgentMCPView: View {
    @Environment(AppStore.self) private var store
    @State private var rows: [AgentMCPRow] = []
    @State private var text = ""
    @State private var loading = false
    @State private var error: String?
    @State private var name = ""
    @State private var url = ""
    @State private var adding = false

    var body: some View {
        List {
            Section {
                if loading { HStack(spacing: 10) { ProgressView(); Text("服务器检测中，约 8 秒…").font(.footnote).foregroundStyle(.secondary) } }
                ForEach(rows) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(r.name).font(.system(size: 16, weight: .medium))
                            Spacer()
                            Text(r.status.isEmpty ? "—" : r.status).font(.system(size: 12)).foregroundStyle(r.ok ? Color.green : Color.red)
                        }
                        Text(r.address).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { Task { await remove(r.name) } }
                        if r.address.hasPrefix("http"), !store.mcpServers.contains(where: { $0.url == r.address }) {
                            Button("加到手机") {
                                store.mcpServers.append(MCPServer(name: r.name, url: r.address, headers: "", enabled: true)); store.save(); Haptic.success()
                            }.tint(.blue)
                        }
                    }
                }
                if rows.isEmpty && !loading && !text.isEmpty {
                    Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: { Text("已连接的 MCP") } footer: { Text("这里读的是服务器的文字列表，不是用 MCP 协议直连。向左滑可删除。") }
            if !pushable.isEmpty {
                Section {
                    ForEach(pushable) { sv in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sv.name).font(.system(size: 16, weight: .medium))
                                Text(sv.url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("加到云端") { Task { await push(sv) } }.font(.system(size: 14)).buttonStyle(.bordered)
                        }
                    }
                } header: { Text("手机上的 MCP") } footer: { Text("只列出不带令牌、不用账号登录的公开地址；带密钥或登录态的不会上传，云端要用得在云端单独配置。") }
            }
            Section("添加") {
                TextField("名字", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("地址", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { Task { await add() } } label: {
                    HStack { Text("添加"); Spacer(); if adding { ProgressView() } }
                }.disabled(adding || name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("MCP 连接").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let c = HermesClient(store.prefs.agent) else { error = "请先在连接设置里填写服务器地址"; return }
        loading = true; defer { loading = false }
        do {
            let d = try await c.ok("GET", "/api/mcp", timeout: 45)
            if let o = J.parse(d) as? [String: Any], let t = o["text"] as? String { text = t } else { text = String(decoding: d, as: UTF8.self) }
            rows = AgentMCPRow.parse(text)
            error = nil
        } catch { self.error = HermesClient.explain(error) }
    }

    private var pushable: [MCPServer] {
        store.mcpServers.filter { s in
            s.headers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.oauthToken == nil
                && !s.url.lowercased().contains("key=") && !s.url.contains("{")
                && !rows.contains { $0.name == s.name || $0.address == s.url }
        }
    }

    private func push(_ s: MCPServer) async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        do {
            _ = try await c.ok("POST", "/api/mcp", body: ["name": s.name, "url": s.url], timeout: 45)
            Haptic.success()
            await load()
        } catch { self.error = "添加失败：" + HermesClient.explain(error) }
    }

    private func add() async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        adding = true; defer { adding = false }
        do {
            _ = try await c.ok("POST", "/api/mcp", body: ["name": name.trimmingCharacters(in: .whitespaces), "url": url.trimmingCharacters(in: .whitespaces)], timeout: 45)
            Haptic.success(); name = ""; url = ""
            await load()
        } catch { self.error = "添加失败：" + HermesClient.explain(error) }
    }

    private func remove(_ n: String) async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        let enc = n.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? n
        do { _ = try await c.ok("DELETE", "/api/mcp?name=\(enc)", timeout: 45); Haptic.success() }
        catch { self.error = "删除失败：" + HermesClient.explain(error) }
        await load()
    }
}

// MARK: 诊断

struct AgentDiagView: View {
    @Environment(AppStore.self) private var store
    private struct Probe: Identifiable { let id: String; var out = "" ; var done = false }
    @State private var probes: [Probe] = [
        "/api/health", "/api/providers", "/api/active", "/api/hermes/status", "/api/hermes/inbox", "/api/hermes/drafts",
        "/api/hermes/accounts", "/api/hermes/connectors", "/api/hermes/cron", "/api/mcp", "/v1/models",
    ].map { Probe(id: $0) }
    @State private var running = false

    var body: some View {
        List {
            Section {
                Button { Task { await runAll() } } label: { HStack { Text("检测全部接口"); Spacer(); if running { ProgressView() } } }.disabled(running)
                Button("复制全部结果") {
                    UIPasteboard.general.string = probes.map { "## \($0.id)\n\($0.out)" }.joined(separator: "\n\n"); Haptic.success()
                }
            }
            ForEach(probes) { p in
                Section(p.id) {
                    if p.out.isEmpty { Text(p.done ? "（无）" : "未检测").foregroundStyle(.secondary) }
                    else { Text(p.out).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("诊断").navigationBarTitleDisplayMode(.inline)
    }

    private func runAll() async {
        guard let c = HermesClient(store.prefs.agent) else { return }
        running = true; defer { running = false }
        let paths = probes.map { $0.id }
        let results: [(String, String)] = await withTaskGroup(of: (String, String).self) { g in
            for p in paths {
                g.addTask {
                    do {
                        let r = try await c.send("GET", p, auth: p.hasPrefix("/v1"), timeout: 45)
                        return (p, "HTTP \(r.status)\n" + String(J.pretty(r.data).prefix(2500)))
                    } catch { return (p, HermesClient.explain(error)) }
                }
            }
            var out: [(String, String)] = []
            for await r in g { out.append(r) }
            return out
        }
        for (id, out) in results {
            if let i = probes.firstIndex(where: { $0.id == id }) { probes[i].out = out; probes[i].done = true }
        }
    }
}

// MARK: 聊天（点开主题后的展开页）

struct AgentChatView: View {
    @Environment(AppStore.self) private var store
    let model: AgentModel
    let route: AgentRoute

    @State private var msgs: [AgentMsg] = []
    @State private var input = ""
    @State private var streaming = false
    @State private var task: Task<Void, Never>?
    @State private var err: String?
    @State private var started = false
    @FocusState private var focused: Bool

    private var topicItems: [AgentInboxItem] {
        route.topic == "对话" ? [] : (model.groups.first { $0.topic == route.topic }?.items ?? [])
    }
    private var topicDrafts: [AgentDraft] {
        route.topic == "对话" ? [] : model.openDrafts.filter { $0.title == route.topic }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(topicItems) { it in
                        Text(inlineMarkdown(it.text)).font(.system(size: 17)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .frame(maxWidth: 340, alignment: .leading)
                    }
                    ForEach(topicDrafts) { d in AgentDraftCard(model: model, draft: d) }
                    ForEach(msgs) { m in bubble(m) }
                    if let err { Text(err).font(.footnote).foregroundStyle(.red).padding(.horizontal, 4) }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: Theme.maxWidth, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: msgs.last?.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: msgs.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .background(Theme.bg)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle(route.topic).navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !started else { return }
            started = true
            msgs = model.threads[route.topic] ?? []
            if let f = route.first { send(f) }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private func bubble(_ m: AgentMsg) -> some View {
        if m.role == "user" {
            Text(m.text).font(.system(size: 17)).foregroundStyle(Theme.text)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        } else if m.text.isEmpty {
            ProgressView().padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(inlineMarkdown(m.text)).font(.system(size: 17)).foregroundStyle(Theme.text)
                .textSelection(.enabled).padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("发消息", text: $input, axis: .vertical)
                .lineLimit(1...5).focused($focused).font(.system(size: 17))
            Button {
                if streaming { task?.cancel(); streaming = false }
                else { let t = input; input = ""; send(t) }
            } label: {
                Image(systemName: streaming ? "stop.fill" : "arrow.up").font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.bg).frame(width: 36, height: 36)
                    .background(!streaming && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.secondary.opacity(0.4) : Theme.text, in: Circle())
            }.buttonStyle(PressStyle())
        }
        .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
        .glass(Capsule())
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 16).padding(.bottom, 6).padding(.top, 6)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4))
                .padding(.top, -20).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
        }
    }

    private func send(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !streaming else { return }
        guard let c = HermesClient(store.prefs.agent) else { err = "还没有填写服务器地址（更多 › 连接设置）"; return }
        Haptic.confirm()
        msgs.append(AgentMsg(role: "user", text: t))
        msgs.append(AgentMsg(role: "assistant", text: ""))
        var payload: [[String: String]] = []
        if !topicItems.isEmpty {
            let ctx = topicItems.map { "- " + $0.text }.joined(separator: "\n")
            payload.append(["role": "system", "content": "用户正在查看你发给他的主题「\(route.topic)」，相关消息如下：\n\(ctx)"])
        }
        for m in msgs.dropLast() { payload.append(["role": m.role, "content": m.text]) }
        let modelName = store.prefs.agent.model.trimmingCharacters(in: .whitespaces).isEmpty ? "hermes-agent" : store.prefs.agent.model
        streaming = true; err = nil
        task = Task { @MainActor in
            do {
                for try await piece in c.chatStream(model: modelName, messages: payload) {
                    if let i = msgs.indices.last { msgs[i].text += piece }
                }
            } catch {
                if !Task.isCancelled { err = HermesClient.explain(error) }
            }
            if msgs.last?.role == "assistant", msgs.last?.text.isEmpty == true { msgs.removeLast() }
            streaming = false
            model.threads[route.topic] = msgs
        }
    }
}

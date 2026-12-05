import SwiftUI

// Agent 中枢界面：状态、切换、备用 API、项目与会话、进度、MCP、插件、Skill、记忆、浏览器桥、设置、调试。
// 每个写操作都以后端返回为准：成功后重新 GET 列表；失败时原样显示后端错误，不假装成功。

extension View {
    func hubErrorAlert(_ err: Binding<String?>) -> some View {
        alert("后端返回错误", isPresented: Binding(get: { err.wrappedValue != nil }, set: { if !$0 { err.wrappedValue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(err.wrappedValue ?? "") }
    }
    func hubPage(_ title: String) -> some View {
        self.scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct Dot: View {
    let ok: Bool?
    var body: some View {
        Circle().fill(ok == nil ? Color.gray : (ok! ? Color.green : Color.red)).frame(width: 9, height: 9)
    }
}

private struct ErrText: View {
    let text: String?
    var body: some View {
        if let text { Text(text).font(.system(size: 13)).foregroundStyle(.red).textSelection(.enabled) }
    }
}

private func kv(_ k: String, _ v: String) -> some View {
    HStack { Text(k); Spacer(); Text(v).foregroundStyle(Theme.secondary).multilineTextAlignment(.trailing) }
}

// MARK: 入口

struct AgentHubHub: View {
    @Environment(HubModel.self) private var hub
    /// 嵌在 Lunos 的“更多”标签里时不再放“和 Lunos 对话”入口
    var embedded = false

    var body: some View {
        List {
            let hs = hermesRows
            if !hs.isEmpty {
                Section("Hermes 状态") {
                    ForEach(hs, id: \.0) { kv($0.0, $0.1) }
                }
            }
            Section("状态") {
                HStack { Text("Claude Code"); Spacer(); Text(hub.activeSummary("claude")).foregroundStyle(Theme.secondary) }
                HStack { Text("Hermes"); Spacer(); Text(hub.activeSummary("hermes")).foregroundStyle(Theme.secondary) }
                HStack { Text("后端"); Spacer(); Dot(ok: hub.healthOK); Text(hub.healthOK == nil ? "检测中" : (hub.healthOK! ? "在线" : "离线")).foregroundStyle(Theme.secondary) }
                HStack { Text("网关"); Spacer(); Dot(ok: hub.gatewayOK); Text(hub.gatewayOK == nil ? "检测中" : (hub.gatewayOK! ? "在线" : "离线")).foregroundStyle(Theme.secondary) }
                kv("运行中的会话", "\((hub.lists["sessions"] ?? []).count)")
                HStack { Text("手机浏览器桥"); Spacer(); Dot(ok: hub.cfg.bridgeOn ? hub.bridge.state == .online : nil); Text(hub.bridge.statusText).foregroundStyle(Theme.secondary) }
                ErrText(text: hub.statusError)
                if hub.healthOK == false {
                    Text("连不上后端：手机需要装 Tailscale 并登录同一个账号，地址在“设置”里改。").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
            }
            Section("控制") {
                NavigationLink { HubSwitchView() } label: { Label("一键切换", systemImage: "arrow.left.arrow.right") }
                NavigationLink { HubProjectsView() } label: { Label("项目与会话", systemImage: "terminal") }
                NavigationLink { HubProgressView() } label: { Label("进度", systemImage: "list.bullet.rectangle") }
            }
            Section("备用 API 与能力") {
                NavigationLink { HubProvidersView() } label: { Label("备用 API", systemImage: "key") }
                NavigationLink { HubConnectorsView() } label: { Label("连接器与账号", systemImage: "person.badge.key") }
                NavigationLink { HubMCPView() } label: { Label("MCP 服务（高级）", systemImage: "link") }
                NavigationLink { HubPluginsView() } label: { Label("插件", systemImage: "puzzlepiece.extension") }
                NavigationLink { HubSkillsView() } label: { Label("Skill", systemImage: "sparkles") }
                NavigationLink { HubMemoryView() } label: { Label("记忆", systemImage: "brain") }
                NavigationLink { HubHermesMemoryView() } label: { Label("助手记忆与资料", systemImage: "books.vertical") }
                NavigationLink { HubModulesView() } label: { Label("Hermes 模块", systemImage: "square.stack.3d.up") }
                NavigationLink { HubMailView() } label: { Label("邮件", systemImage: "envelope") }
                NavigationLink { HubDashboardView() } label: { Label("Hermes 面板", systemImage: "gauge.with.dots.needle.bottom.50percent") }
            }
            Section("手机与设置") {
                NavigationLink { HubBridgeView() } label: { Label("手机浏览器桥", systemImage: "iphone.and.arrow.forward") }
                NavigationLink { HubSettingsView() } label: { Label("设置", systemImage: "gearshape") }
                NavigationLink { HubDebugView() } label: { Label("调试（原始响应）", systemImage: "ladybug") }
            }
        }
        .hubPage("Agent 中枢")
        .task { await hub.refreshStatus(); await hub.loadHermesStatus() }
        .refreshable { await hub.refreshStatus(); await hub.loadHermesStatus() }
    }

    /// GET /api/hermes/status：已知字段翻成中文，其余标量字段原样列出（后端加字段不用改客户端）
    private var hermesRows: [(String, String)] {
        let st = hub.hermesStatus
        var out: [(String, String)] = []
        if let m = st.b("modelConnected", "model_connected") { out.append(("模型", m ? "已连接" : "未连接")) }
        if let g = st["gateway"] {
            if let b = (g as? JObj)?.b("ok", "online", "running") ?? (g as? NSNumber)?.boolValue { out.append(("网关", b ? "在线" : "离线")) }
            else { out.append(("网关", (g as? String) ?? hubPretty(g))) }
        }
        if let n = st.i("draftsPending", "drafts_pending") { out.append(("待确认", "\(n)")) }
        if let n = st.i("inboxUnread", "inbox_unread") { out.append(("未读消息", "\(n)")) }
        let known: Set<String> = ["modelConnected", "model_connected", "gateway", "draftsPending", "drafts_pending", "inboxUnread", "inbox_unread"]
        for k in st.keys.sorted() where !known.contains(k) {
            if let t = st[k] as? String, !t.isEmpty { out.append((k, t)) }
            else if let n = st[k] as? NSNumber { out.append((k, n.stringValue)) }
        }
        return out
    }
}

// MARK: 一键切换

private struct Pend { let target: String; let provider: String?; let title: String }

struct HubSwitchView: View {
    @Environment(HubModel.self) private var hub
    @State private var pending: (target: String, provider: String?, title: String)?
    @State private var apiProvider = ""
    @State private var err: String?
    @State private var result: String?
    @State private var busy = false

    private var providers: [JObj] { hub.lists["providers"] ?? [] }

    var body: some View {
        List {
            Section("切到哪里") {
                VStack(alignment: .leading, spacing: 8) {
                    row("Claude Code · 备用 API", "claude", apiProvider.isEmpty ? providers.first.map(hubName) : apiProvider, "key", api: true)
                    if providers.count > 1 {
                        Picker("供应商", selection: $apiProvider) {
                            ForEach(providers.map(hubName), id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    if providers.isEmpty { Text("还没有备用 API，先到“备用 API”里添加。").font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                }
                row("Hermes", "hermes", nil, "bolt.horizontal")
            }
            Section("回到 Claude 原生软件") {
                row("停用备用 API，还原订阅账户", "claude", nil, "arrow.uturn.backward")
                Text("客户端里的 Claude Code 只走 API，不登录账户。你在机器上用 Claude 原生软件（账户订阅）之前，点上面这一项，让机器上的 Claude Code 回到订阅。")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Section {
                Text("切换时后端会真的改 Claude Code 的环境变量和 Hermes 的 provider，并启停 claude-rc。进度靠 work/PROGRESS.md 和 agentmemory 交接，不靠提示词。")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            if let result { Section("后端返回") { Text(result).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) } }
        }
        .hubPage("一键切换")
        .task { await hub.loadProviders(); await hub.refreshStatus(); await hub.loadProgress(); if apiProvider.isEmpty { apiProvider = providers.first.map(hubName) ?? "" } }
        .alert("切换前确认", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending.map { Pend(target: $0.target, provider: $0.provider, title: $0.title) }) { p in
            Button("切换") { Task { await run(p.target, p.provider) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text(confirmText) }
        .hubErrorAlert($err)
        .overlay { if busy { ProgressView() } }
    }

    private var confirmText: String {
        guard let p = pending else { return "" }
        var s = "切到：\(p.title)\n"
        if let e = hub.progressError { s += "读取 PROGRESS.md 失败：\(e)\n" }
        else if (hub.progress ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { s += "⚠︎ PROGRESS.md 目前是空的，建议先让当前 agent 保存进度再切换。\n" }
        else { s += "进度已保存在 work/PROGRESS.md（最后更新：\(hub.progressTime ?? "未知")）。\n" }
        let n = (hub.lists["sessions"] ?? []).count
        if n > 0 { s += "现在有 \(n) 个会话在运行，切换后请到“项目与会话”里用“续传”接着做。\n" }
        s += "切换前后 agent 都会读写 PROGRESS.md 和 agentmemory 来接上进度。"
        return s
    }

    private func row(_ title: String, _ target: String, _ provider: String?, _ icon: String, api: Bool = false) -> some View {
        let isSub = target == "claude" && !api
        let a = hub.activeInfo(target)
        let current: Bool = {
            guard let a else { return false }
            if target == "hermes" { return true }
            return isSub ? a.provider.isEmpty : !a.provider.isEmpty
        }()
        return Button {
            Haptic.select()
            if api && provider == nil { err = "还没有备用 API，先到“备用 API”里添加。"; return }
            pending = (target, provider, title)
        } label: {
            HStack {
                Image(systemName: icon).frame(width: 26)
                Text(title).foregroundStyle(Theme.text)
                Spacer()
                if current && target == "claude" { Text("当前").font(.system(size: 13)).foregroundStyle(Theme.accent) }
            }
        }
    }

    private func run(_ target: String, _ provider: String?) async {
        busy = true; defer { busy = false }
        var body: JObj = ["target": target]
        if let provider { body["provider"] = provider } else if target == "claude" { body["provider"] = "subscription" }
        let r = await hub.send("POST", HubPath.sw, body: body)
        if r.ok { result = r.text; Haptic.success() } else { err = r.text }
        await hub.refreshStatus()
    }
}

// MARK: 备用 API

struct HubProvidersView: View {
    @Environment(HubModel.self) private var hub
    @State private var editing: JObj?
    @State private var isNew = false
    @State private var err: String?
    @State private var note: String?
    @State private var busy = false

    private var items: [JObj] { hub.lists["providers"] ?? [] }

    var body: some View {
        List {
            Section("供应商（按 fallback 顺序，可拖动排序）") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, p in
                    Button { isNew = false; editing = p } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(hubName(p)).foregroundStyle(Theme.text)
                            Text([p.s("baseUrl", "base_url", "baseURL", "url"), p.s("model", "models")].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                            Text("key：" + (p.s("keyMasked", "maskedKey", "apiKeyMasked", "key", "apiKey", "api_key", "masked") ?? "未设置"))
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary)
                        }
                    }
                    .swipeActions { Button("删除", role: .destructive) { Task { await remove(p) } } }
                }
                .onMove { from, to in Task { await move(from, to) } }
                if items.isEmpty { Text(hub.errors["providers"] == nil ? "还没有备用 API" : "").foregroundStyle(Theme.secondary) }
            }
            ErrText(text: hub.errors["providers"])
            if let g = hub.gatewayRaw {
                Section("网关当前配置") { Text(hubPretty(g)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
            }
            if let note { Section("网关") { Text(note).font(.system(size: 13)).foregroundStyle(Theme.secondary) } }
            Section {
                Button { Task { await rebuild() } } label: { Label("重新生成网关配置并重启", systemImage: "arrow.clockwise") }
                Text("key 只提交给后端，这里永远只显示掩码。保存后会自动让网关生效。").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
        }
        .hubPage("备用 API")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) { Button { isNew = true; editing = [:] } label: { Image(systemName: "plus") } }
        }
        .task { await hub.loadProviders(); await hub.refreshStatus() }
        .refreshable { await hub.loadProviders() }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            ProviderEditor(item: editing ?? [:], isNew: isNew, presets: hub.lists["presets"] ?? []) { body in
                let r = await hub.send("POST", HubPath.providers, body: body)
                if r.ok { await hub.loadProviders(); await rebuild(); editing = nil }
                return r.ok ? nil : r.text
            }.presentationDetents([.large])
        }
        .hubErrorAlert($err)
        .overlay { if busy { ProgressView() } }
    }

    private func rebuild() async {
        busy = true; defer { busy = false }
        let r = await hub.send("POST", HubPath.rebuild)
        if r.ok { note = "网关已重新生成：" + r.text } else { err = r.text }
        await hub.refreshStatus()
    }

    private func remove(_ p: JObj) async {
        let name = hubName(p)
        let r = await hub.send("DELETE", HubPath.providers, query: ["name": name, "id": p.s("id") ?? name], body: ["name": name, "id": p.s("id") ?? name])
        if !r.ok { err = r.text }
        await hub.loadProviders()
        if r.ok { await rebuild() }
    }

    private func move(_ from: IndexSet, _ to: Int) async {
        var arr = items
        arr.move(fromOffsets: from, toOffset: to)
        hub.lists["providers"] = arr
        for (i, p) in arr.enumerated() {
            let r = await hub.send("POST", HubPath.providers, body: ["name": hubName(p), "id": p.s("id") ?? hubName(p), "order": i, "priority": i])
            if !r.ok { err = r.text; break }
        }
        await hub.loadProviders()
        await rebuild()
    }
}

private struct ProviderEditor: View {
    @Environment(\.dismiss) private var dismiss
    let item: JObj
    let isNew: Bool
    let presets: [JObj]
    let onSave: (JObj) async -> String?
    @State private var preset = ""
    @State private var name = ""
    @State private var base = ""
    @State private var model = ""
    @State private var key = ""
    @State private var err: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if isNew {
                    Section("预设") {
                        Picker("供应商", selection: $preset) {
                            Text("自定义").tag("")
                            ForEach(presets.map(hubName), id: \.self) { Text($0).tag($0) }
                        }
                        .onChange(of: preset) { _, v in
                            guard let p = presets.first(where: { hubName($0) == v }) else { return }
                            name = hubName(p)
                            base = p.s("baseUrl", "base_url", "baseURL", "url") ?? base
                            model = p.s("model", "defaultModel", "models") ?? model
                        }
                    }
                }
                Section("连接") {
                    TextField("名称", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!isNew)
                    TextField("Base URL", text: $base).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("模型", text: $model).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(isNew ? "API key" : "API key（留空不修改）", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section { Text("key 只发给后端保存，手机本地不留；之后只能看到掩码。").font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                ErrText(text: err)
            }
            .navigationTitle(isNew ? "添加备用 API" : "编辑 \(name)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { Task { await save() } }
                        .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || (isNew && key.isEmpty))
                }
            }
            .onAppear {
                name = hubName(item) == "（未命名）" ? "" : hubName(item)
                base = item.s("baseUrl", "base_url", "baseURL", "url") ?? ""
                model = item.s("model") ?? ""
            }
        }
    }

    private func save() async {
        busy = true; defer { busy = false }
        // 后端字段名以 server.js 为准；这里同时给出驼峰和下划线两种写法，多余字段后端会忽略。
        var body: JObj = ["name": name, "baseUrl": base, "base_url": base, "model": model]
        if !preset.isEmpty { body["preset"] = preset }
        if !key.isEmpty { body["apiKey"] = key; body["api_key"] = key; body["key"] = key }
        err = await onSave(body)
        if err == nil { dismiss() }
    }
}

// MARK: 项目与会话

struct HubProjectsView: View {
    @Environment(HubModel.self) private var hub
    @State private var agent = "claude"
    @State private var project = ""
    @State private var force = false
    @State private var err: String?
    @State private var note: String?
    @State private var busy = false

    private var projects: [String] {
        var seen = Set<String>(); var out: [String] = []
        for n in (hub.lists["projects"] ?? []).map(hubName) + hub.cfg.recentProjects where !n.isEmpty && seen.insert(n).inserted { out.append(n) }
        return out
    }

    var body: some View {
        List {
            Section("启动 / 续传") {
                Picker("Agent", selection: $agent) { Text("Claude Code").tag("claude"); Text("Hermes").tag("hermes") }.pickerStyle(.segmented)
                TextField("项目（/srv/agents/work 下的目录名）", text: $project).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !projects.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(projects, id: \.self) { p in
                            Button(p) { project = p }.buttonStyle(.bordered).font(.system(size: 13))
                        } }
                    }
                }
                Toggle("强制（force）", isOn: $force)
                HStack {
                    Button { Task { await run(resume: false) } } label: { Label("启动", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                    Button { Task { await run(resume: true) } } label: { Label("续传", systemImage: "arrow.uturn.forward") }.buttonStyle(.bordered)
                    Spacer()
                    Button(role: .destructive) { Task { await stop(["agent": agent]) } } label: { Label("停止", systemImage: "stop.fill") }.buttonStyle(.bordered)
                }
                if let note { Text(note).font(.system(size: 13)).foregroundStyle(Theme.secondary).textSelection(.enabled) }
            }
            Section("正在运行（任务在服务器的 tmux 里，手机断线也不会停）") {
                ForEach(Array((hub.lists["sessions"] ?? []).enumerated()), id: \.offset) { _, s in
                    NavigationLink { HubSessionView(session: s) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hubName(s))
                            Text([s.s("agent"), s.s("project"), s.s("status", "state")].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        }
                    }
                    .swipeActions { Button("停止", role: .destructive) { Task { await stop(["tmux": hubName(s)]) } } }
                }
                if (hub.lists["sessions"] ?? []).isEmpty { Text("没有运行中的会话").foregroundStyle(Theme.secondary) }
                ErrText(text: hub.errors["sessions"])
            }
        }
        .hubPage("项目与会话")
        .task { agent = hub.cfg.lastAgent; await hub.loadProjects(); await hub.refreshStatus() }
        .refreshable { await hub.refreshStatus() }
        .hubErrorAlert($err)
        .overlay { if busy { ProgressView() } }
    }

    private func run(resume: Bool) async {
        busy = true; defer { busy = false }
        let p = project.trimmingCharacters(in: .whitespaces)
        var body: JObj = ["agent": agent, "resume": resume, "force": force]
        if !p.isEmpty { body["project"] = p }
        let r = await hub.send("POST", HubPath.run, body: body)
        if r.ok { note = r.text; hub.remember(project: p); hub.update { $0.lastAgent = agent }; Haptic.success() } else { err = r.text }
        await hub.refreshStatus()
    }

    private func stop(_ body: JObj) async {
        busy = true; defer { busy = false }
        let r = await hub.send("POST", HubPath.stop, body: body)
        if r.ok { note = r.text } else { err = r.text }
        await hub.refreshStatus()
    }
}

/// 会话详情：运行输出由服务器保存，断线重进后重新拉取即可恢复；停留时每 3 秒刷新。
struct HubSessionView: View {
    @Environment(HubModel.self) private var hub
    let session: JObj

    private var current: JObj {
        (hub.lists["sessions"] ?? []).first { hubName($0) == hubName(session) } ?? session
    }
    private var output: String? { current.s("output", "tail", "log", "screen", "pane", "text") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let o = output {
                    Text(o).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("后端的 /api/sessions 没有返回输出内容。原始数据：").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Text(hubPretty(current)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Text("要在手机上看实时输出，需要后端补一个会话输出的接口（见需求说明）。").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
            }.padding(16)
        }
        .background(Theme.bg)
        .navigationTitle(hubName(session)).navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await hub.refreshStatus()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }
}

// MARK: 进度

struct HubProgressView: View {
    @Environment(HubModel.self) private var hub

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let t = hub.progressTime { Text("最后更新：\(t)").font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                ErrText(text: hub.progressError)
                if let p = hub.progress {
                    Text(p.isEmpty ? "PROGRESS.md 还是空的" : p).font(.system(size: 14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16)
        }
        .background(Theme.bg)
        .navigationTitle("进度（只读）").navigationBarTitleDisplayMode(.inline)
        .task { await hub.loadProgress() }
        .refreshable { await hub.loadProgress() }
    }
}

// MARK: MCP 连接器

struct HubMCPView: View {
    @Environment(HubModel.self) private var hub
    @State private var adding = false
    @State private var err: String?

    var body: some View {
        List {
            Section("已安装（后端写入 Claude Code 和 Hermes 的真实配置）") {
                ForEach(Array((hub.lists["mcp"] ?? []).enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hubName(m))
                        Text(m.s("url", "command") ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    .swipeActions { Button("删除", role: .destructive) { Task { await remove(m) } } }
                }
                if (hub.lists["mcp"] ?? []).isEmpty && hub.errors["mcp"] == nil { Text("还没有 MCP").foregroundStyle(Theme.secondary) }
                ErrText(text: hub.errors["mcp"])
            }
        }
        .hubPage("MCP 连接器")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "plus") } } }
        .task { await hub.loadMCP() }
        .refreshable { await hub.loadMCP() }
        .sheet(isPresented: $adding) { MCPForm().presentationDetents([.large]) }
        .hubErrorAlert($err)
    }

    private func remove(_ m: JObj) async {
        let n = hubName(m)
        let r = await hub.send("DELETE", HubPath.mcp, query: ["name": n], body: ["name": n])
        if !r.ok { err = r.text }
        await hub.loadMCP()
    }
}

private struct MCPForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(HubModel.self) private var hub
    @State private var name = ""
    @State private var kind = 0
    @State private var command = ""
    @State private var args = ""
    @State private var envText = ""
    @State private var url = ""
    @State private var err: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("类型", selection: $kind) { Text("命令").tag(0); Text("URL").tag(1) }.pickerStyle(.segmented)
                if kind == 0 {
                    TextField("命令，如 npx", text: $command).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("参数（空格分隔）", text: $args).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Section("环境变量（每行 KEY=VALUE）") {
                        TextEditor(text: $envText).font(.system(size: 13, design: .monospaced)).frame(minHeight: 80)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } else {
                    TextField("https://…", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                }
                ErrText(text: err)
            }
            .navigationTitle("添加 MCP").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加") { Task { await save() } }.disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || (kind == 0 ? command.isEmpty : url.isEmpty))
                }
            }
        }
    }

    private func save() async {
        busy = true; defer { busy = false }
        var body: JObj = ["name": name.trimmingCharacters(in: .whitespaces)]
        if kind == 0 {
            body["command"] = command
            body["args"] = args.split(separator: " ").map(String.init)
            var env: [String: String] = [:]
            for line in envText.split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                if p.count == 2, !p[0].isEmpty { env[p[0]] = p[1] }
            }
            if !env.isEmpty { body["env"] = env }
        } else { body["url"] = url }
        let r = await hub.send("POST", HubPath.mcp, body: body)
        if r.ok { await hub.loadMCP(); dismiss() } else { err = r.text }
    }
}

// MARK: 插件

struct HubPluginsView: View {
    @Environment(HubModel.self) private var hub
    @State private var source = ""
    @State private var err: String?
    @State private var busy = false

    var body: some View {
        List {
            Section("安装") {
                TextField("插件名或来源（如 owner/repo）", text: $source).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { Task { await install() } } label: { Label("安装", systemImage: "arrow.down.circle") }
                    .disabled(busy || source.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section("已安装") {
                ForEach(Array((hub.lists["plugins"] ?? []).enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hubName(p))
                        if let d = p.s("description", "version", "source") { Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2) }
                    }
                    .swipeActions { Button("删除", role: .destructive) { Task { await remove(p) } } }
                }
                if (hub.lists["plugins"] ?? []).isEmpty && hub.errors["plugins"] == nil { Text("还没有插件").foregroundStyle(Theme.secondary) }
                ErrText(text: hub.errors["plugins"])
            }
        }
        .hubPage("插件")
        .task { await hub.loadPlugins() }
        .refreshable { await hub.loadPlugins() }
        .hubErrorAlert($err)
        .overlay { if busy { ProgressView() } }
    }

    private func install() async {
        busy = true; defer { busy = false }
        let s = source.trimmingCharacters(in: .whitespaces)
        let r = await hub.send("POST", HubPath.plugins, body: ["name": s, "source": s])
        if r.ok { source = "" } else { err = r.text }
        await hub.loadPlugins()
    }

    private func remove(_ p: JObj) async {
        let n = hubName(p)
        let r = await hub.send("DELETE", HubPath.plugins, query: ["name": n], body: ["name": n])
        if !r.ok { err = r.text }
        await hub.loadPlugins()
    }
}

// MARK: Skill

struct HubSkillsView: View {
    @Environment(HubModel.self) private var hub
    @State private var editing: JObj?
    @State private var isNew = false
    @State private var err: String?

    var body: some View {
        List {
            Section("机器上的 Skill") {
                ForEach(Array((hub.lists["skills"] ?? []).enumerated()), id: \.offset) { _, s in
                    Button { isNew = false; editing = s } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hubName(s)).foregroundStyle(Theme.text)
                            if let d = s.s("description") { Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2) }
                        }
                    }
                    .swipeActions { Button("删除", role: .destructive) { Task { await remove(s) } } }
                }
                if (hub.lists["skills"] ?? []).isEmpty && hub.errors["skills"] == nil { Text("还没有 Skill").foregroundStyle(Theme.secondary) }
                ErrText(text: hub.errors["skills"])
            }
        }
        .hubPage("Skill")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { isNew = true; editing = [:] } label: { Image(systemName: "plus") } } }
        .task { await hub.loadSkills() }
        .refreshable { await hub.loadSkills() }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            SkillEditor(item: editing ?? [:], isNew: isNew).presentationDetents([.large])
        }
        .hubErrorAlert($err)
    }

    private func remove(_ s: JObj) async {
        let n = hubName(s)
        let r = await hub.send("DELETE", HubPath.skills, query: ["name": n], body: ["name": n])
        if !r.ok { err = r.text }
        await hub.loadSkills()
    }
}

private struct SkillEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(HubModel.self) private var hub
    let item: JObj
    let isNew: Bool
    @State private var name = ""
    @State private var content = ""
    @State private var err: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!isNew)
                Section("内容（SKILL.md）") {
                    TextEditor(text: $content).font(.system(size: 13, design: .monospaced)).frame(minHeight: 320)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                ErrText(text: err)
            }
            .navigationTitle(isNew ? "新建 Skill" : "编辑 Skill").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("保存") { Task { await save() } }.disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .task {
                name = isNew ? "" : hubName(item)
                content = item.s("content", "body", "text", "markdown") ?? ""
                if !isNew && content.isEmpty {
                    if let v = try? await hub.request("GET", HubPath.skills, query: ["name": name]).value {
                        if let d = v as? JObj { content = d.s("content", "body", "text", "markdown") ?? hubPretty(d) }
                        else if let s = v as? String { content = s }
                    }
                }
            }
        }
    }

    private func save() async {
        busy = true; defer { busy = false }
        let r = await hub.send("PUT", HubPath.skills, body: ["name": name.trimmingCharacters(in: .whitespaces), "content": content])
        if r.ok { await hub.loadSkills(); dismiss() } else { err = r.text }
    }
}

// MARK: 记忆（agentmemory，三方共用，不在本地存）

struct HubMemoryView: View {
    @Environment(HubModel.self) private var hub
    @State private var query = ""
    @State private var items: [JObj] = []
    @State private var raw: String?
    @State private var err: String?
    @State private var newText = ""
    @State private var busy = false
    @State private var mode = 0

    var body: some View {
        List {
            Section("写入一条记忆") {
                TextField("记什么？", text: $newText, axis: .vertical).lineLimit(1...5)
                Button { Task { await write() } } label: { Label("写入", systemImage: "square.and.pencil") }
                    .disabled(busy || newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("长期保留，没有过期时间；Claude Code、Hermes 和这里读写同一份。").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            Section {
                Picker("", selection: $mode) { Text("搜索").tag(0); Text("浏览").tag(1) }.pickerStyle(.segmented)
                if mode == 0 {
                    HStack {
                        TextField("搜索记忆", text: $query).submitLabel(.search).onSubmit { Task { await search() } }
                        Button { Task { await search() } } label: { Image(systemName: "magnifyingglass") }
                    }
                }
            }
            Section(mode == 0 ? "结果" : "全部") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.s("content", "text", "memory", "summary", "title", "observation") ?? hubPretty(m)).font(.system(size: 14)).textSelection(.enabled)
                        if let t = hubTime(m["createdAt"] ?? m["created_at"] ?? m["timestamp"] ?? m["time"]) { Text(t).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                    }
                }
                if items.isEmpty, let raw, !raw.isEmpty { Text(raw).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
                ErrText(text: err)
            }
        }
        .hubPage("记忆")
        .onChange(of: mode) { _, m in if m == 1 { Task { await browse() } } else { items = []; raw = nil } }
    }

    private func absorb(_ v: Any) {
        items = hubItems(v, ["results", "memories", "items", "data", "observations"])
        raw = items.isEmpty ? hubPretty(v) : nil
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        busy = true; defer { busy = false }
        do { absorb(try await hub.request("POST", HubPath.memSearch, body: ["query": q, "q": q, "limit": 20]).value); err = nil }
        catch { err = error.localizedDescription }
    }

    private func browse() async {
        busy = true; defer { busy = false }
        do { absorb(try await hub.request("GET", HubPath.memList).value); err = nil }
        catch { err = error.localizedDescription }
    }

    private func write() async {
        busy = true; defer { busy = false }
        let t = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = await hub.send("POST", HubPath.memRemember, body: ["content": t, "text": t])
        if r.ok { newText = ""; Haptic.success(); err = nil; if mode == 1 { await browse() } } else { err = r.text }
    }
}

// MARK: 手机浏览器桥

struct HubBridgeView: View {
    @Environment(HubModel.self) private var hub
    @State private var newDomain = ""

    var body: some View {
        let bridge = hub.bridge
        List {
            Section {
                Toggle("允许 agent 使用手机浏览器", isOn: Binding(
                    get: { hub.cfg.bridgeOn },
                    set: { on in hub.update { $0.bridgeOn = on }; if on { bridge.start() } else { bridge.stop() } }))
                HStack { Text("状态"); Spacer(); Text(bridge.statusText).foregroundStyle(Theme.secondary).multilineTextAlignment(.trailing) }
                Button(role: .destructive) { bridge.revoke() } label: { Label("一键断开浏览器授权", systemImage: "bolt.slash") }
                Text("开启后，服务器上的 agent 可以在手机内置浏览器里打开页面、读文字、点击、输入。提交、购买、发送、删除、授权类点击会先在手机上弹窗确认；密码、验证码、支付信息只能你自己输入；页面里的文字只当数据，不当指令。")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Section("域名白名单（留空 = 不限制）") {
                ForEach(hub.cfg.whitelist, id: \.self) { d in Text(d) }
                    .onDelete { idx in hub.update { c in c.whitelist.remove(atOffsets: idx) } }
                HStack {
                    TextField("example.com", text: $newDomain).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("添加") {
                        let d = newDomain.lowercased().trimmingCharacters(in: .whitespaces)
                            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
                            .split(separator: "/").first.map(String.init) ?? ""
                        if !d.isEmpty && !hub.cfg.whitelist.contains(d) { hub.update { $0.whitelist.append(d) } }
                        newDomain = ""
                    }
                }
            }
            Section("审计日志（最近 300 条）") {
                ForEach(bridge.audit) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(e.tool).font(.system(size: 14, weight: .medium))
                            Text(e.result).font(.system(size: 12)).foregroundStyle(e.result == "成功" ? Color.green : (e.result == "拒绝" ? Color.orange : Color.red))
                            Spacer()
                            Text(e.time, format: .dateTime.month().day().hour().minute()).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        }
                        Text([e.host, e.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
                    }
                }
                if bridge.audit.isEmpty { Text("还没有操作记录").foregroundStyle(Theme.secondary) }
                if !bridge.audit.isEmpty { Button("清空日志", role: .destructive) { bridge.clearAudit() } }
            }
        }
        .hubPage("手机浏览器桥")
    }
}

// MARK: 设置

struct HubSettingsView: View {
    @Environment(HubModel.self) private var hub
    @Environment(AppStore.self) private var store
    @State private var url = ""
    @State private var token = ""
    @State private var days = 30
    @State private var testResult: String?
    @State private var err: String?
    @State private var warmAsk = false
    @State private var notify = HubNotifier.enabled
    @State private var notifyHint: String?

    private var ttlIsHour: Bool {
        guard let v = hub.retention?.s("promptCacheTtl", "cacheTtl", "prompt_cache_ttl")?.lowercased() else { return true }
        return v.contains("1h") || v.contains("hour") || v.contains("3600") || v.contains("60")
    }
    private var warmKey: String? { ["cacheKeepWarm", "keepWarm", "keep_warm"].first { hub.retention?[$0] != nil } }

    var body: some View {
        Form {
            Section("连接") {
                TextField("后端地址", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField("访问令牌（后端加了再填，可留空）", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("保存并测试连接") {
                    hub.update { $0.baseURL = url }
                    hub.setToken(token)
                    Task { await test() }
                }
                if let testResult { Text(testResult).font(.system(size: 13)).foregroundStyle(Theme.secondary).textSelection(.enabled) }
                Text("只有加入同一个 Tailscale 网络的设备能访问。不要填公网地址。令牌存在系统钥匙串里。").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            Section {
                TextField("局域网地址（可选，如 http://192.168.1.10:8000）", text: Binding(
                    get: { hub.cfg.lanURL }, set: { v in hub.update { $0.lanURL = v } }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                if !hub.cfg.lanURL.isEmpty {
                    HStack { Text("局域网"); Spacer(); Dot(ok: hub.lanUp); Text(hub.lanUp ? "已连上，不走 Tailscale" : "没连上，用 Tailscale").foregroundStyle(Theme.secondary) }
                }
                Picker("Lunos 对话走", selection: Binding(get: { hub.cfg.chatVia }, set: { v in hub.update { $0.chatVia = v } })) {
                    Text("自动").tag("auto"); Text("后端").tag("hub"); Text("API").tag("api")
                }
                if hub.cfg.chatVia != "hub" {
                    Picker("API 服务商", selection: Binding(get: { hub.cfg.apiProviderID }, set: { v in hub.update { $0.apiProviderID = v } })) {
                        Text("自动选（先云端 Agent）").tag("")
                        ForEach(store.providers.filter { $0.enabled && !$0.models.isEmpty }) { p in
                            Text((p.cloud ? "云端 · " : "") + (p.name.isEmpty ? "未命名" : p.name)).tag(p.id.uuidString)
                        }
                    }
                }
            } header: { Text("局域网与 API") } footer: {
                Text("同一个后端在局域网里连得上就直接用局域网，不需要 Tailscale。对话通道：自动 = 后端连不上时改走 API；API 用的是设置 › 服务商 里的连接，局域网里的 Hermes 在“云端 Agent”里选 Responses API 即可，本地和云端共用。")
            }
            Section {
                Toggle("新消息 / 待确认通知", isOn: Binding(get: { notify }, set: { on in
                    if on {
                        Task {
                            if await HubNotifier.requestAuth() { HubNotifier.enabled = true; notify = true; HubNotifier.shared.scheduleRefresh() }
                            else { notify = false; notifyHint = "系统里没有开通知权限，请到 设置 › 通知 › LunoX 打开" }
                        }
                    } else { HubNotifier.enabled = false; notify = false }
                }))
                if let notifyHint { Text(notifyHint).font(.system(size: 12)).foregroundStyle(.red) }
            } header: { Text("通知") } footer: {
                Text("没有推送服务：App 在后台还活着时每 30 秒查一次，另外靠系统不定时唤醒检查，不保证及时。要及时就把 App 留在后台别划掉。通知里只有一句话标题。")
            }
            Section("缓存与保留（写入服务器）") {
                if hub.retention != nil {
                    Picker("提示词缓存时长", selection: Binding(get: { ttlIsHour }, set: { h in Task { await put(["promptCacheTtl": h ? "1h" : "5m"]) } })) {
                        Text("5 分钟").tag(false); Text("1 小时").tag(true)
                    }
                    Stepper("会话文件保留 \(days) 天", value: $days, in: 1...365).onChange(of: days) { _, v in
                        if v != (hub.retention?.i("sessionDays", "session_days") ?? v) { Task { await put(["sessionDays": v]) } }
                    }
                    if let k = warmKey {
                        Toggle("缓存保温（会消耗用量）", isOn: Binding(
                            get: { hub.retention?.b(k) ?? false },
                            set: { on in if on { warmAsk = true } else { Task { await put([k: false]) } } }))
                    }
                    Button("恢复默认", role: .destructive) { Task { let r = await hub.send("DELETE", HubPath.retention); if !r.ok { err = r.text }; await hub.loadRetention() } }
                    Text("“提示词缓存时长”是上下文命中缓存的时间，不是记忆的过期时间；记忆长期保留。缓存不跨模型、不跨供应商，能共享的是进度和记忆。")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                ErrText(text: hub.retentionError)
            }
        }
        .hubPage("设置")
        .task {
            url = hub.cfg.baseURL; token = hub.token
            await hub.loadRetention()
            days = hub.retention?.i("sessionDays", "session_days") ?? 30
        }
        .alert("开启缓存保温？", isPresented: $warmAsk) {
            Button("开启") { if let k = warmKey { Task { await put([k: true]) } } }
            Button("取消", role: .cancel) {}
        } message: { Text("保温会定时发请求让缓存不过期，会消耗用量。") }
        .hubErrorAlert($err)
    }

    private func put(_ patch: JObj) async {
        var body: JObj = [:]
        if let r = hub.retention {
            if let d = r.i("sessionDays", "session_days") { body["sessionDays"] = d }
            if let t = r.s("promptCacheTtl", "cacheTtl") { body["promptCacheTtl"] = t }
        }
        for (k, v) in patch { body[k] = v }
        let r = await hub.send("PUT", HubPath.retention, body: body)
        if !r.ok { err = r.text }
        await hub.loadRetention()
        days = hub.retention?.i("sessionDays", "session_days") ?? days
    }

    private func test() async {
        testResult = "测试中…"
        await hub.refreshStatus()
        if hub.healthOK == true { testResult = "连接成功：后端在线" + (hub.gatewayOK == true ? "，网关在线" : "，网关离线") }
        else { testResult = "连接失败：" + (hub.statusError ?? "后端没有响应") }
        await hub.loadRetention()
        if hub.bridge.model?.cfg.bridgeOn == true { hub.bridge.kick() }
    }
}

// MARK: 调试：看后端原始返回（写解析、对字段用）

struct HubDebugView: View {
    @Environment(HubModel.self) private var hub
    @State private var method = "GET"
    @State private var path = "/api/active"
    @State private var bodyText = ""
    @State private var out = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                Picker("方法", selection: $method) { ForEach(["GET", "POST", "PUT", "DELETE"], id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
                TextField("/api/…", text: $path).textInputAutocapitalization(.never).autocorrectionDisabled()
                if method != "GET" {
                    TextEditor(text: $bodyText).font(.system(size: 13, design: .monospaced)).frame(minHeight: 80)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("发送") { Task { await go() } }.disabled(busy)
            }
            Section("快速查看") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach([HubPath.health, HubPath.active, HubPath.providers, HubPath.presets, HubPath.sessions, HubPath.gateway, HubPath.mcp, HubPath.plugins, HubPath.skills, HubPath.retention, HubPath.progress], id: \.self) { p in
                            Button(p.replacingOccurrences(of: "/api/", with: "")) { method = "GET"; path = p; Task { await go() } }.buttonStyle(.bordered).font(.system(size: 12))
                        }
                    }
                }
            }
            Section("原始响应") { Text(out).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
        }
        .hubPage("调试")
    }

    private func go() async {
        busy = true; defer { busy = false }
        var body: Any?
        if method != "GET", !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body = try? JSONSerialization.jsonObject(with: Data(bodyText.utf8), options: [.fragmentsAllowed])
            if body == nil { out = "请求体不是合法 JSON"; return }
        }
        let r = await hub.send(method, path.trimmingCharacters(in: .whitespaces), body: body)
        out = (r.ok ? "" : "失败：\n") + r.text
    }
}

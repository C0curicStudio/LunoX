import SwiftUI

/// 连接云端：一个服务器地址同时用于 Hermes（API）和 Claude Code（SSH），样式参照 Hermex 的“新建连接”。
struct CloudConnectView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Provider
    @State private var server: String
    var standalone = true
    @State private var dev = DevServer.shared
    @State private var testing = false
    @State private var lines: [(String, Bool)] = []

    init(editing: Provider? = nil, standalone: Bool = true) {
        var p = editing ?? Provider()
        p.cloud = true
        _draft = State(initialValue: p)
        _server = State(initialValue: editing == nil ? "" : (editing?.baseURL ?? ""))
        self.standalone = standalone
    }

    private var parsed: (host: String, base: String)? { Self.parse(server) }

    /// 100.x.x.x、host:8642、http://host:8642/v1 都可以；没写端口用 Hermes 默认的 8642，没写路径补 /v1
    static func parse(_ raw: String) -> (host: String, base: String)? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "http://" + t }
        guard var c = URLComponents(string: t), let h = c.host, !h.isEmpty else { return nil }
        if c.port == nil, c.scheme == "http" { c.port = 8642 }
        if c.path.isEmpty || c.path == "/" { c.path = "/v1" }
        while c.path.count > 1, c.path.hasSuffix("/") { c.path.removeLast() }
        guard let u = c.string else { return nil }
        return (h, u)
    }

    var body: some View {
        if standalone { NavigationStack { form } } else { form }
    }

    private var form: some View {
        Form {
            Section {
                Picker(selection: $draft.useResponses) {
                    Text("Chat Completions").tag(false)
                    Text("Responses API").tag(true)
                } label: { Label("连接模式", systemImage: "cloud") }
                LabeledField("名称", "Hermes Agent", $draft.name)
                LabeledField("服务器", "100.x.x.x 或 http://主机:8642", $server, url: true)
                LabeledField("API 密钥", "输入 API 密钥", $draft.apiKey, secure: true)
            }
            Section {
                NavigationLink { advanced } label: { Label("高级设置", systemImage: "gearshape") }
                NavigationLink { DevServerView() } label: { Label("Agent 管理（Claude Code / Hermes）", systemImage: "terminal") }
            }
            Section {
                Button { Task { await test() } } label: {
                    HStack { Label("测试连接", systemImage: "waveform.path.ecg"); Spacer(); if testing { ProgressView() } }
                }.disabled(parsed == nil || testing)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    Label(l.0, systemImage: l.1 ? "checkmark.circle.fill" : "xmark.circle.fill").font(.footnote).foregroundStyle(l.1 ? .green : .red)
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("云端连接").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if standalone { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "chevron.left") } } }
            ToolbarItem(placement: .topBarTrailing) { Button { save() } label: { Image(systemName: "checkmark") }.disabled(parsed == nil) }
        }
    }

    private var advanced: some View {
        Form {
            Section {
                LabeledField("SSH 用户", "root", $dev.user)
                NavigationLink { KeyField(text: $dev.key) } label: { HStack { Text("SSH 私钥"); Spacer(); Text(dev.key.isEmpty ? "不用（Tailscale SSH）" : "已设置").foregroundStyle(Theme.secondary) } }
            } header: { Text("Claude Code（SSH）") }
            Section {
                NavigationLink { TailscaleView() } label: { HStack { Label("Tailscale", systemImage: "network"); Spacer(); Text(Tailscale.shared.stateText).font(.footnote).foregroundStyle(Theme.secondary) } }
            } footer: { Text("服务器在 tailnet 里（100.x、*.ts.net）时需要。App 内置，不占用系统 VPN。") }
            Section {
                LabeledField("桌面地址", "vnc://主机:5900", $draft.desktopURL, url: true)
                LabeledField("桌面密码", "没有可留空", $draft.desktopPass, secure: true)
            } header: { Text("云端桌面（VNC）") }
            Section {
                LabeledField("管理地址", "留空 = 同上方服务器", $draft.hubURL, url: true)
                LabeledField("局域网地址", "http://192.168.x.x:8788（可选）", $draft.lanURL, url: true)
                LabeledField("局域网令牌", "机器上 config/lan-token 的内容", $draft.lanToken, secure: true)
            } header: { Text("管理接口（/api）") } footer: { Text("供应商、连接器同步和 Lunos 收件箱用。管理接口和对话接口不在同一个端口时才需要填，如 http://100.x.x.x:8080") }
            Section {
                TextField("每行一个  名称: 值", text: $draft.customHeaders, axis: .vertical).lineLimit(2...5)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("自定义请求头") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("高级设置").navigationBarTitleDisplayMode(.inline)
    }

    private func apply() -> Provider? {
        guard let p = parsed else { return nil }
        var d = draft
        d.cloud = true; d.baseURL = p.base
        if d.name.trimmingCharacters(in: .whitespaces).isEmpty { d.name = "Hermes Agent" }
        dev.host = p.host
        if Tailscale.routes(host: p.host), !Tailscale.shared.enabled { Tailscale.shared.start() }
        return d
    }

    private func save() {
        guard var p = apply() else { return }
        if p.models.isEmpty { p.models = ["hermes-agent"] }
        store.upsert(p)
        store.providerID = p.id
        if let m = p.models.first { store.model = m }
        store.save()
        Haptic.confirm(); dismiss()
    }

    private func test() async {
        guard let p = apply() else { return }
        testing = true; lines = []
        defer { testing = false }
        if Tailscale.routes(host: parsed?.host ?? "") {
            await Tailscale.shared.ensureRunning(timeout: 15)
            let ts = Tailscale.shared
            if ts.running { lines.append(("Tailscale 已连接", true)) }
            else { lines.append((ts.status.state == "needsLogin" ? "Tailscale 需要登录：高级设置 › Tailscale" : "Tailscale 没连上，服务器可能访问不到", false)) }
        }
        do {
            let ms = try await ChatAPI.fetchModels(p)
            draft.models = ms; lines.append(("Hermes API 正常 · \(ms.count) 个模型", true))
        } catch { lines.append(("Hermes API：" + error.localizedDescription, false)) }
        await dev.refresh()
        if let e = dev.error { lines.append(("SSH（Claude Code）：" + e, false)) }
        else if let s = dev.status { lines.append(("SSH 正常 · " + (s.claudeVersion.isEmpty ? "未装 Claude Code" : s.claudeVersion), true)) }
    }
}

struct LabeledField: View {
    let title: String, hint: String
    @Binding var text: String
    var url = false, secure = false
    init(_ t: String, _ h: String, _ b: Binding<String>, url: Bool = false, secure: Bool = false) { title = t; hint = h; _text = b; self.url = url; self.secure = secure }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
            Group {
                if secure { SecureField(hint, text: $text) } else { TextField(hint, text: $text) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(url ? .URL : .default)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.userBubble.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.padding(.vertical, 2)
    }
}

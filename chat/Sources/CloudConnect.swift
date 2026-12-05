import SwiftUI

/// 连接云端 Agent：模式、名称、服务器、密钥、高级（桌面 / 请求头）、测试连接
struct CloudConnectView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Provider
    @State private var testing = false
    @State private var result: String?
    @State private var ok = false

    init(editing: Provider? = nil) {
        var p = editing ?? Provider()
        p.cloud = true
        _draft = State(initialValue: p)
    }

    private var valid: Bool { !draft.baseURL.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $draft.useResponses) {
                        Text("Chat Completions").tag(false)
                        Text("Responses API").tag(true)
                    } label: { Label("连接模式", systemImage: "cloud") }
                    LabeledField("名称", "Hermes Agent", $draft.name)
                    LabeledField("服务器 URL", "http://192.168.1.10:8642", $draft.baseURL, url: true)
                    LabeledField("API 密钥", "输入 API 密钥", $draft.apiKey, secure: true)
                } footer: { Text("显示在模型选择器和侧边栏中。服务器在 tailnet 里时，先到 设置 › Tailscale 连接，地址写 100.x 或 xxx.ts.net。") }

                Section {
                    NavigationLink { advanced } label: { Label("高级设置", systemImage: "gearshape") }
                }

                Section {
                    Button { Task { await test() } } label: {
                        HStack {
                            Label("测试连接", systemImage: "waveform.path.ecg")
                            Spacer()
                            if testing { ProgressView() }
                            else if let r = result { Text(r).font(.footnote).foregroundStyle(ok ? .green : .red).lineLimit(2).multilineTextAlignment(.trailing) }
                        }
                    }.disabled(!valid || testing)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("新建连接").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "chevron.left") } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { save() } label: { Image(systemName: "checkmark") }.disabled(!valid)
                }
            }
        }
    }

    private var advanced: some View {
        Form {
            Section {
                LabeledField("中枢地址", "https://agent-hub.xxx.ts.net 或 http://192.168.1.10:8000", $draft.hubURL, url: true)
            } header: { Text("Agent 中枢") } footer: { Text("Lunos 的待确认、收件箱、定时任务、桌面画面等走这个地址；可留空（用默认的 Tailscale 地址）。局域网里填局域网地址就不需要 Tailscale。和这个连接一起保存，不用在别处再填。") }
            Section {
                LabeledField("桌面地址", "100.x.x.x:5900", $draft.desktopURL, url: true)
                LabeledField("桌面密码", "VNC 密码（没有可留空）", $draft.desktopPass, secure: true)
            } header: { Text("云端桌面") } footer: { Text("填 Agent 所在 Linux 桌面的 VNC 地址（vnc://主机:5900），或 noVNC 的 ws:// 地址。连接后聊天顶栏会出现桌面按钮，可实时看 Agent 操作。") }
            Section {
                TextField("每行一个  名称: 值", text: $draft.customHeaders, axis: .vertical).lineLimit(3...6)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("自定义请求头") } footer: { Text("例如 Cloudflare Access 的服务令牌。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("高级设置").navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        var p = draft
        p.cloud = true
        p.baseURL = p.baseURL.trimmingCharacters(in: .whitespaces)
        if p.name.trimmingCharacters(in: .whitespaces).isEmpty { p.name = "Hermes Agent" }
        if p.models.isEmpty { p.models = ["hermes-agent"] }
        store.upsert(p)
        store.providerID = p.id
        if let m = p.models.first { store.model = m }
        store.save()
        Haptic.confirm(); dismiss()
    }

    private func test() async {
        testing = true; result = nil
        defer { testing = false }
        var p = draft; p.cloud = true
        if !p.baseURL.contains("/v1") && p.apiPath.isEmpty { p.baseURL = p.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/v1" }
        if Tailscale.shared.enabled { Tailscale.shared.resume() }
        do {
            let ms = try await ChatAPI.fetchModels(p)
            ok = true; result = "已连接 · \(ms.count) 个模型"
            if !ms.isEmpty { draft.models = ms; draft.baseURL = p.baseURL }
        } catch {
            ok = false; result = error.localizedDescription
        }
    }
}

private struct LabeledField: View {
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

/// 云端模式下还没有连接时，聊天区显示的引导
struct CloudConnectPrompt: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        VStack(spacing: 16) {
            CloudGlyph().scaleEffect(1.8).padding(.bottom, 6)
            Text("先连接云端 Agent").font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.text)
            Text("填服务器地址和密钥，就能在手机上聊天、看 Agent 的工具进度和云端桌面。")
                .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 36)
            Button { Haptic.tap(); store.showCloudConnect = true } label: {
                Label("连接云端", systemImage: "cloud").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 22).padding(.vertical, 12).glass(Capsule(), interactive: true)
            }.buttonStyle(PressStyle())
        }
    }
}

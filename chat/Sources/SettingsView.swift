import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        LocalModelsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("本地模型", systemImage: "cpu")
                            Text(store.localModels.isEmpty ? "在手机上离线运行，下载 GGUF 即可" : "\(store.localModels.count) 个模型")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    NavigationLink { ToolsView() } label: { Label("工具与 MCP", systemImage: "wrench.and.screwdriver") }
                    NavigationLink { PhoneToolsView() } label: { Label("手机能力", systemImage: "iphone.gen3") }
                    NavigationLink { ExtrasGuideView() } label: { Label("键盘、Safari 扩展与组件", systemImage: "puzzlepiece.extension") }
                    NavigationLink { DisplayView() } label: { Label("显示", systemImage: "textformat.size") }
                    NavigationLink { UsageView() } label: { Label("用量", systemImage: "chart.bar.xaxis") }
                    NavigationLink { StorageView() } label: { Label("存储空间", systemImage: "internaldrive") }
                    NavigationLink { SandboxView() } label: { Label("Linux 沙盒（Agent）", systemImage: "terminal") }
                    NavigationLink { WorldBookView() } label: { Label("世界书", systemImage: "book.closed") }
                    NavigationLink { StringListView(title: "快捷短语", footer: "在输入栏的“＋”菜单里一键插入。", placeholder: "例如：请用简洁的语言回答", keyPath: \.quickPhrases) } label: { Label("快捷短语", systemImage: "text.badge.plus") }
                    NavigationLink { StringListView(title: "记忆", footer: "模型会在每次对话里参考这些内容。开启工具调用后，模型也会自己添加。", placeholder: "例如：我是初三学生，在学法语", keyPath: \.memories) } label: { Label("记忆", systemImage: "brain") }
                    NavigationLink { InjectionsView() } label: { Label("指令注入", systemImage: "text.append") }
                    NavigationLink { RegexView() } label: { Label("正则替换", systemImage: "textformat.abc") }
                    NavigationLink { SkillsView() } label: { Label("技能", systemImage: "sparkles") }
                    NavigationLink { SpeechSettingsView() } label: { Label("朗读", systemImage: "speaker.wave.2") }
                    NavigationLink { CloudBackupView() } label: { Label("云备份", systemImage: "icloud.and.arrow.up") }
                    NavigationLink { BackupView() } label: { Label("备份与导入", systemImage: "externaldrive") }
                }
                Section("服务商") {
                    ForEach(store.providers) { p in
                        NavigationLink {
                            ProviderEditView(draft: p, isNew: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name.isEmpty ? "未命名" : p.name)
                                Text("\(p.models.count) 个模型").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    NavigationLink {
                        ProviderTemplatesView()
                    } label: {
                        Label("添加服务商", systemImage: "plus.circle.fill")
                    }
                }
                Section("助手 / 提示词预设") {
                    ForEach(store.presets) { pr in
                        NavigationLink(pr.name.isEmpty ? "未命名" : pr.name) {
                            PresetEditView(draft: pr, isNew: false)
                        }
                    }
                    NavigationLink {
                        PresetEditView(draft: Preset(), isNew: true)
                    } label: {
                        Label("添加预设", systemImage: "plus.circle.fill")
                    }
                }
                Section {
                    Picker("搜索服务", selection: $store.searchConfig.kind) {
                        ForEach(SearchConfig.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if store.searchConfig.kind == .tavily {
                        SecureField("Tavily API Key", text: $store.searchConfig.apiKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if store.searchConfig.kind == .searxng {
                        TextField("实例地址，如 https://searx.example.com", text: $store.searchConfig.baseURL)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } header: { Text("联网搜索") } footer: {
                    Text("在输入框点“联网”开启。DuckDuckGo 无需 Key，但部分网络可能无法访问。")
                }
                Section {
                    Button("清空所有对话", role: .destructive) { confirmClear = true }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onChange(of: store.searchConfig) { _, _ in store.save() }
            .confirmationDialog("确定清空所有对话？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.clearAll() }
            }
        }
    }
}

struct ProviderEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Provider
    let isNew: Bool
    @State private var newModel = ""
    @State private var modelQuery = ""
    @State private var fetching = false
    @State private var message: String?

    var body: some View {
        Form {
            if draft.isOAuth {
                Section("账号") {
                    TextField("名称", text: $draft.name)
                    LabeledContent("登录方式", value: draft.oauth?.title ?? "")
                    if let e = draft.creds?.email { LabeledContent("账号", value: e) }
                    if let pl = draft.creds?.plan { LabeledContent("套餐", value: pl) }
                    if draft.creds?.requiresLogin == true { Text("登录已失效，请重新登录").foregroundStyle(.red) }
                    if let k = draft.oauth {
                        NavigationLink("重新登录") { OAuthLoginView(kind: k, replacing: draft) }
                    }
                }
            } else {
            Section("基本信息") {
                TextField("名称", text: $draft.name)
                Picker("类型", selection: $draft.kind) {
                    ForEach(ProviderKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField("接口地址，如 \(draft.kind.urlHint)", text: $draft.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("API Key（多个用逗号或换行分隔，轮流使用）", text: $draft.apiKey, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if draft.kind != .anthropic {
                    TextField("绘图模型（可选，如 dall-e-3、gemini-2.5-flash-image）", text: $draft.imageModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("视频模型（可选，如 sora-2、veo-3.0-generate-001）", text: $draft.videoModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if draft.kind == .openai {
                    Toggle("显示 token 用量", isOn: $draft.showUsage)
                    TextField("账户余额：系统访问令牌（中转站，可选）", text: $draft.accountToken)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !draft.accountToken.isEmpty {
                        TextField("用户 ID（站点个人设置里可见）", text: $draft.accountUserID)
                            .keyboardType(.numberPad)
                    }
                }
            }
            }
            Section {
                if draft.models.count > 8 {
                    TextField("搜索模型", text: $modelQuery).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                ForEach(listedModels, id: \.self) { m in
                    Button {
                        Haptic.select()
                        if let i = draft.hidden.firstIndex(of: m) { draft.hidden.remove(at: i) } else { draft.hidden.append(m) }
                    } label: {
                        HStack {
                            Text(m).foregroundStyle(Theme.text).lineLimit(1)
                            Spacer()
                            Image(systemName: draft.hidden.contains(m) ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(draft.hidden.contains(m) ? Theme.secondary : Theme.accent)
                        }
                    }
                }
                .onDelete { offs in
                    let names = offs.map { listedModels[$0] }
                    draft.models.removeAll { names.contains($0) }
                    draft.hidden.removeAll { names.contains($0) }
                }
                if draft.models.count > 1 {
                    HStack {
                        Button("全部显示") { Haptic.tap(); draft.hidden.removeAll { listedModels.contains($0) } }
                        Spacer()
                        Button("全部隐藏") {
                            Haptic.tap()
                            for m in listedModels where !draft.hidden.contains(m) { draft.hidden.append(m) }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                HStack {
                    TextField("手动添加模型名", text: $newModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("添加") {
                        let m = newModel.trimmingCharacters(in: .whitespaces)
                        if !m.isEmpty, !draft.models.contains(m) { draft.models.append(m) }
                        newModel = ""
                    }
                    .disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Button {
                    Task { await fetch() }
                } label: {
                    HStack {
                        Text("从服务商获取模型列表")
                        if fetching { Spacer(); ProgressView() }
                    }
                }
                .disabled(fetching || (draft.baseURL.isEmpty && draft.kind == .openai && !draft.isOAuth))
            } header: { Text("模型（显示 \(draft.shownModels.count) / \(draft.models.count)）") } footer: {
                if let message { Text(message) } else { Text("勾选的模型会出现在“选择模型”里，左滑可删除。") }
            }
            if !isNew {
                Section {
                    Button("删除此服务商", role: .destructive) {
                        store.deleteProvider(draft.id); dismiss()
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(isNew ? "添加服务商" : "编辑服务商")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { store.upsert(draft); dismiss() }
                    .disabled(draft.baseURL.trimmingCharacters(in: .whitespaces).isEmpty && draft.kind == .openai && !draft.isOAuth)
            }
        }
    }

    private var listedModels: [String] {
        let q = modelQuery.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? draft.models : draft.models.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private func fetch() async {
        fetching = true; message = nil
        defer { fetching = false }
        do {
            let list = try await ChatAPI.fetchModels(draft)
            for m in list where !draft.models.contains(m) { draft.models.append(m) }
            message = "获取到 \(list.count) 个模型"
        } catch {
            message = error.localizedDescription
        }
    }
}

struct PresetEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Preset
    let isNew: Bool

    var body: some View {
        Form {
            Section("名称") {
                HStack {
                    TextField("😀", text: $draft.emoji).frame(width: 44).multilineTextAlignment(.center)
                    TextField("例如：写作助手", text: $draft.name)
                }
            }
            Section("系统提示词") { TextEditor(text: $draft.prompt).frame(minHeight: 200) }
            Section {
                Picker("默认服务商", selection: $draft.providerID) {
                    Text("不指定").tag(UUID?.none)
                    ForEach(store.providers) { Text($0.name.isEmpty ? $0.baseURL : $0.name).tag(Optional($0.id)) }
                }
                if let pid = draft.providerID, let pv = store.providers.first(where: { $0.id == pid }) {
                    Picker("默认模型", selection: $draft.model) {
                        Text("不指定").tag(String?.none)
                        ForEach(pv.models, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
            } header: { Text("默认模型") }
            Section {
                OptionalSlider(title: "温度", value: $draft.temperature, range: 0...2)
                OptionalSlider(title: "Top P", value: $draft.topP, range: 0.05...1)
                OptionalStepper(title: "最大回复 token", value: $draft.maxTokens, range: 64...32768, step: 256)
                OptionalStepper(title: "携带的历史消息条数", value: $draft.contextCount, range: 1...200, step: 1)
            } header: { Text("生成参数（不勾选则用默认）") }
            if !isNew {
                Section { Button("删除此助手", role: .destructive) { store.deletePreset(draft.id); dismiss() } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(isNew ? "添加助手" : "编辑助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { store.upsert(draft); dismiss() }
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

struct OptionalSlider: View {
    let title: String
    @Binding var value: Double?
    let range: ClosedRange<Double>
    var body: some View {
        VStack(alignment: .leading) {
            Toggle(isOn: Binding(get: { value != nil }, set: { value = $0 ? (value ?? (range.lowerBound + range.upperBound) / 2) : nil })) {
                Text(value.map { "\(title) \(String(format: "%.2f", $0))" } ?? title)
            }
            if let v = value { Slider(value: Binding(get: { v }, set: { value = $0 }), in: range) }
        }
    }
}

struct OptionalStepper: View {
    let title: String
    @Binding var value: Int?
    let range: ClosedRange<Int>
    let step: Int
    var body: some View {
        VStack(alignment: .leading) {
            Toggle(isOn: Binding(get: { value != nil }, set: { value = $0 ? (value ?? range.lowerBound) : nil })) {
                Text(value.map { "\(title) \($0)" } ?? title)
            }
            if let v = value { Stepper("", value: Binding(get: { v }, set: { value = $0 }), in: range, step: step).labelsHidden() }
        }
    }
}


/// 主流服务商模板 + 自定义 API。
struct ProviderTemplatesView: View {
    private struct T: Identifiable {
        let id = UUID()
        let name: String
        let kind: ProviderKind
        let url: String
    }
    private let templates: [T] = [
        T(name: "OpenAI", kind: .openai, url: "https://api.openai.com/v1"),
        T(name: "Claude（Anthropic）", kind: .anthropic, url: "https://api.anthropic.com"),
        T(name: "Gemini（Google）", kind: .gemini, url: "https://generativelanguage.googleapis.com"),
        T(name: "DeepSeek", kind: .openai, url: "https://api.deepseek.com/v1"),
        T(name: "xAI Grok", kind: .openai, url: "https://api.x.ai/v1"),
        T(name: "通义千问", kind: .openai, url: "https://dashscope.aliyuncs.com/compatible-mode/v1"),
        T(name: "Kimi（月之暗面）", kind: .openai, url: "https://api.moonshot.cn/v1"),
        T(name: "智谱 GLM", kind: .openai, url: "https://open.bigmodel.cn/api/paas/v4"),
    ]

    var body: some View {
        List {
            Section("主流服务商") {
                ForEach(templates) { t in
                    NavigationLink {
                        ProviderEditView(draft: make(t), isNew: true)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name)
                            Text(t.url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            Section {
                ForEach(OAuthKind.allCases) { k in
                    NavigationLink { OAuthLoginView(kind: k) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.title)
                            Text("用账号登录，不需要 API Key").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("账号登录") } footer: { Text("这是用官方账号的额度（需有对应订阅），属于非官方客户端用法，可能不符合服务条款，风险自担。Claude 账号登录不提供：Anthropic 只允许它自己的 Claude Code 使用订阅令牌，请用 API Key。") }
            Section {
                NavigationLink {
                    ProviderEditView(draft: Provider(), isNew: true)
                } label: { Label("自定义 API", systemImage: "slider.horizontal.3") }
            } footer: { Text("任何兼容 OpenAI、Claude 或 Gemini 接口的地址都可以用“自定义 API”添加。") }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("添加服务商")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func make(_ t: T) -> Provider {
        var p = Provider()
        p.name = t.name; p.kind = t.kind; p.baseURL = t.url
        return p
    }
}


struct ExtrasGuideView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section("AI 键盘") {
                Text("设置 › 通用 › 键盘 › 键盘 › 添加新键盘 › LunoX AI 键盘，然后点它并打开“允许完全访问”（需要联网调用模型）。使用时：先用系统键盘输入文字，点地球键切到 AI 键盘，选择润色、翻译、续写、回复等。")
            }
            Section {
                LabeledContent("使用的模型", value: store.activeModelName ?? "未选择")
                Button("打开系统设置启用扩展") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                Text("扩展与 LunoX 绑定，直接使用上面选中的服务商和模型，不需要单独设置。启用：设置 › Safari › 扩展 › LunoX 网页助手，打开并允许所有网站。之后在 Safari 点地址栏左侧的“大小”按钮 › LunoX 网页助手 › 打开助手面板，让 AI 读取、点击、输入、滚动当前网页（页面上有操作光标和高亮）。需要使用 API Key 的服务商；账号登录的服务商暂不支持。")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Safari 扩展（实时操控网页）") }
            Section("控制中心与操作按钮") {
                Text("需要 iOS 18。下滑打开控制中心，长按空白处 › 添加控制 › LunoX（语音通话 / 浏览器 / 新对话）。也可以在 设置 › 操作按钮 › 快捷指令 里选“语音通话”。")
            }
            Section("桌面组件") {
                Text("长按主屏幕 › 添加小组件 › LunoX：一键新对话、打开浏览器或语音通话。")
            }
            Section("链接入口") {
                Text("lunox://new（新对话）· lunox://voice（语音通话）· lunox://browser（浏览器）· lunox://search?q=关键词 · lunox://ask?text=内容")
                    .font(.footnote)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("键盘、扩展与组件").navigationBarTitleDisplayMode(.inline)
    }
}


/// 账号登录（设备码）：打开网页、输入验证码，LunoX 自动完成。
struct OAuthLoginView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let kind: OAuthKind
    var replacing: Provider?
    private let svc = OAuthService.shared

    var body: some View {
        List {
            Section {
                if let p = svc.prompt {
                    VStack(spacing: 14) {
                        Text("在网页里输入这个验证码").font(.footnote).foregroundStyle(.secondary)
                        Text(p.code).font(.system(size: 34, weight: .bold, design: .monospaced)).textSelection(.enabled)
                        HStack(spacing: 12) {
                            Button("复制验证码") { UIPasteboard.general.string = p.code }
                            Button("打开登录网页") { UIApplication.shared.open(p.url) }.buttonStyle(.borderedProminent)
                        }
                        HStack(spacing: 8) { ProgressView(); Text(svc.status).font(.footnote).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity).padding(.vertical, 8)
                } else if svc.running {
                    HStack { ProgressView(); Text(svc.status).foregroundStyle(.secondary) }
                } else {
                    Button("开始登录") { start() }.font(.system(size: 17, weight: .semibold))
                }
                if let e = svc.error { Text(e).font(.footnote).foregroundStyle(.red) }
            } footer: { Text("登录后可直接使用该账号可用的模型。令牌只保存在这台手机上，快过期时自动刷新。") }
            if svc.running { Section { Button("取消", role: .destructive) { svc.cancel() } } }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
        .onDisappear { svc.cancel() }
    }

    private func start() {
        svc.login(kind) { creds in
            var p = replacing ?? Provider()
            p.oauth = kind; p.creds = creds; p.kind = .openai; p.baseURL = kind.baseURL
            if p.name.isEmpty { p.name = kind.title.replacingOccurrences(of: " 账号", with: "") }
            store.upsert(p)
            Task {
                if let list = try? await ChatAPI.fetchModels(p), !list.isEmpty {
                    var q = p
                    for m in list where !q.models.contains(m) { q.models.append(m) }
                    store.upsert(q)
                }
                dismiss()
            }
        }
    }
}

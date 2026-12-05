import SwiftUI

// 服务商设置：配置 / 模型 两个标签页，管理项、多 Key、余额、网络代理、自定义请求、计价等。

struct ProviderEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Provider
    let isNew: Bool
    @State private var tab = 0
    @State private var confirmDelete = false
    @State private var checking = false
    @State private var checkMsg: String?
    @State private var showKey = false

    var body: some View {
        Group {
            if tab == 0 { configTab } else { ModelsTab(draft: $draft) }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    BrandIcon(name: draft.name, fallback: draft.baseURL, size: 26)
                    Text(draft.name.isEmpty ? "新服务商" : draft.name).font(.system(size: 17, weight: .semibold))
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isNew {
                    Button("保存") { store.upsert(draft); dismiss() }
                        .disabled(draft.baseURL.trimmingCharacters(in: .whitespaces).isEmpty && draft.kind == .openai && !draft.isOAuth)
                } else {
                    Button { Task { await check() } } label: {
                        if checking { ProgressView() } else { Image(systemName: "waveform.path.ecg") }
                    }
                    ShareLink(item: shareText) { Image(systemName: "square.and.arrow.up") }
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash").foregroundStyle(.red) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { tabBar }
        .onChange(of: draft) { _, v in if !isNew { store.upsert(v) } }
        .alert("检测结果", isPresented: Binding(get: { checkMsg != nil }, set: { if !$0 { checkMsg = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(checkMsg ?? "") }
        .confirmationDialog("删除这个服务商？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { store.deleteProvider(draft.id); dismiss() }
        }
    }

    // MARK: 标签栏

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabItem(0, "slider.horizontal.3", "配置")
            tabItem(1, "cube.transparent", "模型")
        }
        .padding(6)
        .glass(Capsule(), interactive: true)
        .padding(.horizontal, 24).padding(.bottom, 4)
    }

    private func tabItem(_ i: Int, _ icon: String, _ title: String) -> some View {
        Button { Haptic.select(); withAnimation(.snappy) { tab = i } } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(tab == i ? Theme.accent : Theme.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: 配置

    private var configTab: some View {
        Form {
            if draft.isOAuth {
                Section("账号") {
                    TextField("名称", text: $draft.name)
                    LabeledContent("登录方式", value: draft.oauth?.title ?? "")
                    if let e = draft.creds?.email { LabeledContent("账号", value: e) }
                    if let pl = draft.creds?.plan { LabeledContent("套餐", value: pl) }
                    if draft.creds?.requiresLogin == true { Text("登录已失效，请重新登录").foregroundStyle(.red) }
                    if let k = draft.oauth { NavigationLink("重新登录") { OAuthLoginView(kind: k, replacing: draft) } }
                    Toggle("是否启用", isOn: $draft.enabled)
                }
            } else {
                manageSection
                Section("名称") { TextField("名称", text: $draft.name) }
                if !draft.multiKey {
                    Section("API Key") {
                        HStack {
                            Group {
                                if showKey { TextField("API Key", text: $draft.apiKey) } else { SecureField("API Key", text: $draft.apiKey) }
                            }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye").foregroundStyle(Theme.secondary) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                Section {
                    TextField("API Base URL，如 \(draft.kind.urlHint)", text: $draft.baseURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("API Base URL") } footer: {
                    Text("请求地址 " + requestPreview).textSelection(.enabled)
                }
                if draft.kind != .gemini {
                    Section("API 路径") {
                        TextField(draft.kind == .anthropic ? "默认 /v1/messages" : "默认 /chat/completions", text: $draft.apiPath)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                if draft.kind != .anthropic {
                    Section {
                        TextField("绘图模型（如 dall-e-3、gemini-2.5-flash-image）", text: $draft.imageModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("视频模型（如 sora-2、veo-3.0-generate-001）", text: $draft.videoModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text("生成模型（可选）") } footer: { Text("也可以在“模型”页把某个模型标记为生图 / 视频。") }
                }
            }
        }
    }

    private var manageSection: some View {
        Section("管理") {
            Picker("供应商类型", selection: $draft.kind) {
                ForEach(ProviderKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Text("分组")
                TextField("其他", text: $draft.group).multilineTextAlignment(.trailing).foregroundStyle(Theme.secondary)
            }
            Toggle("是否启用", isOn: $draft.enabled)
            Toggle("云端 Agent", isOn: $draft.cloud)
            if draft.cloud { Text("连接自己服务器上的 Agent（如 Hermes Agent 的 API Server，地址形如 http://主机:8642/v1）。对话和工具都在云端执行，这里显示进度；设置共用，聊天记录与本地分开。").font(.footnote).foregroundStyle(Theme.secondary) }
            Toggle("多Key模式", isOn: $draft.multiKey)
            if draft.multiKey {
                NavigationLink { KeyManageView(draft: $draft) } label: {
                    HStack { Text("多Key管理"); Spacer(); Text("\(draft.keys.count)").foregroundStyle(Theme.secondary) }
                }
            }
            if draft.kind == .openai {
                Toggle("Response API (/responses)", isOn: $draft.useResponses)
                Toggle("发送会话缓存键", isOn: $draft.cacheKey)
            }
            NavigationLink { BalanceSettingsView(draft: $draft) } label: { Text("获取账户余额") }
            if draft.kind == .anthropic {
                Toggle("Claude Prompt Caching", isOn: $draft.claudeCache)
                if draft.claudeCache {
                    HStack {
                        Text("缓存 TTL")
                        Spacer()
                        Picker("", selection: $draft.cacheLong) {
                            Text("5 分钟").tag(false); Text("1 小时").tag(true)
                        }.pickerStyle(.segmented).frame(maxWidth: 190)
                    }
                }
            }
            if draft.kind == .openai { Toggle("显示 token 用量", isOn: $draft.showUsage) }
            NavigationLink { MoreSettingsView(draft: $draft) } label: { Text("更多") }
        }
    }

    // MARK: 工具

    private var requestPreview: String {
        var base = ChatAPI.trimBase(draft.baseURL)
        let custom = draft.apiPath.trimmingCharacters(in: .whitespaces)
        switch draft.kind {
        case .openai:
            if draft.useResponses { return base + "/responses" }
            return custom.hasPrefix("http") ? custom : base + (custom.isEmpty ? "/chat/completions" : (custom.hasPrefix("/") ? custom : "/" + custom))
        case .anthropic:
            if base.isEmpty { base = "https://api.anthropic.com" }
            let def = base.hasSuffix("/v1") ? "/messages" : "/v1/messages"
            return custom.hasPrefix("http") ? custom : base + (custom.isEmpty ? def : (custom.hasPrefix("/") ? custom : "/" + custom))
        case .gemini:
            if base.isEmpty { base = "https://generativelanguage.googleapis.com" }
            return base + (base.contains("/v1") ? "" : "/v1beta") + "/models/{model}:streamGenerateContent"
        }
    }

    /// 分享的配置（不含 Key）
    private var shareText: String {
        var o: [String: Any] = ["name": draft.name, "type": draft.kind.rawValue, "baseURL": draft.baseURL, "models": draft.models]
        if !draft.apiPath.isEmpty { o["apiPath"] = draft.apiPath }
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            let list = try await ChatAPI.fetchModels(draft)
            checkMsg = "连接正常，服务商返回 \(list.count) 个模型"
        } catch {
            checkMsg = "连接失败：" + error.localizedDescription
        }
    }
}

// MARK: 多 Key 管理

struct KeyManageView: View {
    @Binding var draft: Provider
    @State private var status: [String: Int] = [:]   // 1 正常 2 错误
    @State private var adding = false
    @State private var newKeys = ""
    @State private var confirmClear = false
    @State private var testing = false

    var body: some View {
        let keys = draft.keys
        List {
            Section {
                row("总数", "\(keys.count)")
                row("正常", "\(keys.filter { status[$0] == 1 }.count)")
                row("错误", "\(keys.filter { status[$0] == 2 }.count)")
                Picker("负载均衡策略", selection: $draft.keyStrategy) {
                    Text("顺序（用完再换下一个）").tag(0); Text("随机").tag(1); Text("轮询").tag(2)
                }
            }
            .listRowBackground(Theme.surface)
            Section {
                if keys.isEmpty {
                    Text("暂无Key").frame(maxWidth: .infinity).foregroundStyle(Theme.secondary).listRowBackground(Theme.surface)
                }
                ForEach(keys, id: \.self) { k in
                    HStack(spacing: 10) {
                        Circle().fill(color(status[k])).frame(width: 9, height: 9)
                        Text(masked(k)).font(.system(size: 15, design: .monospaced)).foregroundStyle(draft.disabledKeys.contains(k) ? Theme.secondary : Theme.text)
                        if ChatAPI.exhaustedUntil(k) != nil { Text("已用完").font(.system(size: 11)).foregroundStyle(.orange) }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { !draft.disabledKeys.contains(k) },
                            set: { on in
                                if on { draft.disabledKeys.removeAll { $0 == k } } else if !draft.disabledKeys.contains(k) { draft.disabledKeys.append(k) }
                            })).labelsHidden()
                    }
                    .listRowBackground(Theme.surface)
                    .swipeActions {
                        Button(role: .destructive) { remove(k) } label: { Label("删除", systemImage: "trash") }
                        Button { Task { await test(k) } } label: { Label("检测", systemImage: "waveform.path.ecg") }.tint(.green)
                        Button { ChatAPI.clearExhausted(k); status[k] = nil } label: { Label("恢复", systemImage: "arrow.counterclockwise") }.tint(.orange)
                    }
                }
            } footer: { Text("按顺序使用：第一个用完（额度耗尽或失效）才会换下一个，换的时候会自动重试。左滑可检测、恢复或删除；关掉开关的 Key 不会被使用。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("多Key管理").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(role: .destructive) { confirmClear = true } label: { Image(systemName: "trash") }
                Button { Task { await testAll() } } label: { if testing { ProgressView() } else { Image(systemName: "waveform.path.ecg") } }
                Button { newKeys = ""; adding = true } label: { Image(systemName: "plus") }
            }
        }
        .alert("添加 Key", isPresented: $adding) {
            TextField("可一次粘贴多个（逗号或换行分隔）", text: $newKeys)
            Button("添加") {
                let add = newKeys.split(whereSeparator: { ",\n;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                var ks = draft.keys
                for k in add where !ks.contains(k) { ks.append(k) }
                draft.apiKey = ks.joined(separator: "\n")
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("清空所有 Key？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { draft.apiKey = ""; draft.disabledKeys = []; status = [:] }
        }
    }

    private func row(_ t: String, _ v: String) -> some View {
        HStack { Text(t); Spacer(); Text(v).foregroundStyle(Theme.secondary) }
    }

    private func color(_ s: Int?) -> Color { s == 1 ? .green : (s == 2 ? .red : .gray.opacity(0.5)) }

    private func masked(_ k: String) -> String {
        k.count <= 12 ? String(repeating: "•", count: k.count) : String(k.prefix(6)) + "••••••" + String(k.suffix(4))
    }

    private func remove(_ k: String) {
        draft.apiKey = draft.keys.filter { $0 != k }.joined(separator: "\n")
        draft.disabledKeys.removeAll { $0 == k }
        status[k] = nil
    }

    private func test(_ k: String) async {
        var t = draft
        t.apiKey = k; t.multiKey = false; t.disabledKeys = []
        do { _ = try await ChatAPI.fetchModels(t); status[k] = 1 } catch { status[k] = 2 }
    }

    private func testAll() async {
        testing = true
        for k in draft.keys { await test(k) }
        testing = false
    }
}

// MARK: 模型标签页

struct ModelsTab: View {
    @Binding var draft: Provider
    @State private var query = ""
    @State private var fetching = false
    @State private var message: String?
    @State private var adding = false
    @State private var newModel = ""
    @State private var editing: String?

    private var listed: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? draft.models : draft.models.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private static let types = ["对话", "生图", "视频", "嵌入"]

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                    TextField("搜索模型", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                HStack {
                    Button { Task { await fetch() } } label: {
                        if fetching { ProgressView() } else { Label("获取模型列表", systemImage: "arrow.down.circle") }
                    }.disabled(fetching || (draft.baseURL.isEmpty && draft.kind == .openai && !draft.isOAuth))
                    Spacer()
                    Button { newModel = ""; adding = true } label: { Label("添加", systemImage: "plus") }
                }
                .buttonStyle(.borderless)
            } footer: { if let message { Text(message) } else { Text("勾选的对话模型会出现在“选择模型”里；左滑可删除，点一下可设置类型。") } }
            .listRowBackground(Theme.surface)

            Section("模型（显示 \(draft.shownModels.count) / \(draft.models.count)）") {
                ForEach(listed, id: \.self) { m in
                    HStack(spacing: 10) {
                        Button {
                            Haptic.select()
                            if let i = draft.hidden.firstIndex(of: m) { draft.hidden.remove(at: i) } else { draft.hidden.append(m) }
                        } label: {
                            Image(systemName: draft.hidden.contains(m) ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(draft.hidden.contains(m) ? Theme.secondary : Theme.accent).font(.system(size: 20))
                        }.buttonStyle(.plain)
                        Button { editing = m } label: {
                            HStack {
                                Text(m).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer(minLength: 0)
                                let t = draft.modelType[m] ?? 0
                                if t != 0 {
                                    Text(Self.types[min(t, 3)]).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accent)
                                        .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent.opacity(0.12), in: Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    .listRowBackground(Theme.surface)
                }
                .onDelete { offs in
                    let names = offs.map { listed[$0] }
                    draft.models.removeAll { names.contains($0) }
                    draft.hidden.removeAll { names.contains($0) }
                    for n in names { draft.modelType[n] = nil }
                }
                if draft.models.count > 1 {
                    HStack {
                        Button("全部显示") { Haptic.tap(); draft.hidden.removeAll { listed.contains($0) } }
                        Spacer()
                        Button("全部隐藏") { Haptic.tap(); for m in listed where !draft.hidden.contains(m) { draft.hidden.append(m) } }
                    }
                    .buttonStyle(.borderless).listRowBackground(Theme.surface)
                }
            }
        }
        .alert("添加模型", isPresented: $adding) {
            TextField("模型名", text: $newModel).textInputAutocapitalization(.never)
            Button("添加") {
                let m = newModel.trimmingCharacters(in: .whitespaces)
                if !m.isEmpty, !draft.models.contains(m) { draft.models.append(m) }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: Binding(get: { editing.map { ModelRef(name: $0) } }, set: { editing = $0?.name })) { r in
            ModelTypeSheet(name: r.name, draft: $draft).presentationDetents([.medium, .large])
        }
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

struct ModelRef: Identifiable { let name: String; var id: String { name } }

struct ModelTypeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    @Binding var draft: Provider

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: Binding(get: { draft.modelType[name] ?? 0 }, set: { draft.modelType[name] = $0 == 0 ? nil : $0 })) {
                        Text("对话").tag(0); Text("生图").tag(1); Text("视频").tag(2); Text("嵌入").tag(3)
                    }.pickerStyle(.segmented)
                } footer: { Text("生图 / 视频模型不会出现在聊天的“选择模型”里，而是用于“图像生成”和“视频生成”。") }
                Section {
                    Toggle("在选择模型里显示", isOn: Binding(get: { !draft.hidden.contains(name) }, set: { on in
                        if on { draft.hidden.removeAll { $0 == name } } else if !draft.hidden.contains(name) { draft.hidden.append(name) }
                    }))
                    Button("设为默认绘图模型") { draft.imageModel = name; draft.modelType[name] = 1; dismiss() }
                    Button("设为默认视频模型") { draft.videoModel = name; draft.modelType[name] = 2; dismiss() }
                    Button("删除模型", role: .destructive) {
                        draft.models.removeAll { $0 == name }; draft.hidden.removeAll { $0 == name }; draft.modelType[name] = nil; dismiss()
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

// MARK: 余额

struct BalanceSettingsView: View {
    @Binding var draft: Provider
    @State private var result: QuotaInfo?
    @State private var loading = false

    var body: some View {
        Form {
            Section {
                TextField("系统访问令牌", text: $draft.accountToken).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户 ID", text: $draft.accountUserID).keyboardType(.numberPad)
            } header: { Text("账户余额（New API 系列中转站）") } footer: {
                Text("中转站的 Key 只能看到这个 Key 自己的额度。要显示账户余额，在站点“个人设置”里生成系统访问令牌，并填写用户 ID。")
            }
            Section {
                TextField("接口路径，如 /api/balance", text: $draft.balancePath).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("结果字段，如 data.balance", text: $draft.balanceField).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("自定义余额接口（可选）") } footer: {
                Text("用 Key 作为 Bearer 请求这个路径，并按“字段路径”取值显示。留空则自动识别常见接口。")
            }
            Section {
                Button {
                    Task { loading = true; result = await ProviderQuota.fetch(draft); loading = false }
                } label: { HStack { Text("立即测试"); if loading { Spacer(); ProgressView() } } }
                if let r = result {
                    if r.rows.isEmpty { Text(r.message.isEmpty ? "没有拿到额度" : r.message).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(r.rows) { row in LabeledContent(row.label, value: row.value) }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("获取账户余额").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 更多

struct MoreSettingsView: View {
    @Binding var draft: Provider

    private var budgetText: String { draft.imageMaxSide == 0 ? "继承默认" : "\(draft.imageMaxSide) px" }

    var body: some View {
        List {
            Section {
                NavigationLink { ImageBudgetView(draft: $draft) } label: {
                    HStack { Text("图片与请求预算"); Spacer(); Text(budgetText).foregroundStyle(Theme.secondary) }
                }
                NavigationLink { ProxyView(draft: $draft) } label: {
                    HStack { Text("网络代理"); Spacer(); Text(draft.proxyOn ? "已开启" : "").foregroundStyle(Theme.secondary) }
                }
                NavigationLink { CustomRequestView(draft: $draft) } label: { Text("自定义请求") }
                NavigationLink { PricingView(draft: $draft) } label: { Text("计价") }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("更多").navigationBarTitleDisplayMode(.inline)
    }
}

struct ImageBudgetView: View {
    @Binding var draft: Provider
    private let options: [(Int, String)] = [(0, "继承默认（1600 px）"), (512, "512 px"), (768, "768 px"), (1024, "1024 px"), (1600, "1600 px"), (2048, "2048 px")]

    var body: some View {
        List {
            Section {
                ForEach(options, id: \.0) { v, t in
                    Button { draft.imageMaxSide = v } label: {
                        HStack {
                            Text(t).foregroundStyle(Theme.text)
                            Spacer()
                            if draft.imageMaxSide == v { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                }
            } header: { Text("发送图片的最长边") } footer: { Text("发给这个服务商的图片会先缩小到这个尺寸以内，越小越省 token、越快。") }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("图片与请求预算").navigationBarTitleDisplayMode(.inline)
    }
}

struct ProxyView: View {
    @Binding var draft: Provider

    var body: some View {
        Form {
            Section {
                Toggle("启用代理", isOn: $draft.proxyOn)
                if draft.proxyOn {
                    Picker("类型", selection: $draft.proxyType) { Text("HTTP").tag(0); Text("SOCKS5").tag(1) }
                    TextField("主机", text: $draft.proxyHost).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("端口", text: $draft.proxyPort).keyboardType(.numberPad)
                    TextField("用户名（可选）", text: $draft.proxyUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码（可选）", text: $draft.proxyPass)
                }
            } footer: { Text("只对这个服务商的聊天请求生效。HTTP 代理暂不支持账号密码，需要认证请用 SOCKS5。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("网络代理").navigationBarTitleDisplayMode(.inline)
    }
}

struct CustomRequestView: View {
    @Binding var draft: Provider

    private var bodyValid: Bool {
        let t = draft.customBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || (try? JSONSerialization.jsonObject(with: Data(t.utf8))) is [String: Any]
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $draft.customHeaders).frame(minHeight: 100)
                    .font(.system(size: 14, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("自定义请求头（每行一个）") } footer: { Text("例如：X-Source: LunoX") }
            Section {
                TextEditor(text: $draft.customBody).frame(minHeight: 140)
                    .font(.system(size: 14, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("自定义请求体字段（JSON 对象）") } footer: {
                if bodyValid { Text("这些字段会合并进每次请求体，同名字段以这里为准。例如：{\"top_k\": 40}") }
                else { Text("不是合法的 JSON 对象，暂不会生效").foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("自定义请求").navigationBarTitleDisplayMode(.inline)
    }
}

struct PricingView: View {
    @Binding var draft: Provider

    private var spent: Double {
        UsageLog.shared.records.filter { $0.providerID == draft.id }
            .reduce(0.0) { $0 + Double($1.input) / 1_000_000 * draft.priceIn + Double($1.output) / 1_000_000 * draft.priceOut }
    }

    var body: some View {
        Form {
            Section {
                HStack { Text("输入"); Spacer(); TextField("0", value: $draft.priceIn, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 100); Text("$ / 百万")
                    .foregroundStyle(Theme.secondary) }
                HStack { Text("输出"); Spacer(); TextField("0", value: $draft.priceOut, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 100); Text("$ / 百万")
                    .foregroundStyle(Theme.secondary) }
            } footer: { Text("按这里的单价和用量记录估算花费，仅供参考。") }
            Section("累计预估花费") {
                Text(String(format: "$%.4f", spent)).font(.system(size: 22, weight: .semibold))
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("计价").navigationBarTitleDisplayMode(.inline)
    }
}

import SwiftUI

// MARK: 显示设置

struct DisplayView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("外观") {
                Picker("主题", selection: $store.prefs.colorScheme) {
                    Text("跟随系统").tag(0); Text("浅色").tag(1); Text("深色").tag(2)
                }
                VStack(alignment: .leading) {
                    Text("消息字号 \(Int(store.prefs.fontSize))")
                    Slider(value: $store.prefs.fontSize, in: 13...24, step: 1)
                }
            }
            Section("聊天") {
                Toggle("渲染 Markdown", isOn: $store.prefs.renderMarkdown)
                Toggle("自动联网搜索（每条消息）", isOn: $store.prefs.autoSearch)
                Toggle("词条划线（点开看 AI 分析）", isOn: $store.prefs.entityLinks)
                Toggle("允许模型输出画板（图表、3D）", isOn: $store.prefs.canvasOutput)
                Toggle("显示用量与速度", isOn: $store.prefs.showInfo)
                Toggle("自动生成对话标题", isOn: $store.prefs.autoTitle)
                Toggle("触感反馈", isOn: $store.prefs.haptics)
                Toggle("预热网页进程（打开网页更快）", isOn: $store.prefs.launchBrowserWarm)
                Toggle("敏感工具执行前先询问", isOn: $store.prefs.askBeforeRun)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("显示").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

// MARK: 快捷短语 / 记忆（字符串列表）

struct StringListView: View {
    @Environment(AppStore.self) private var store
    let title: String
    let footer: String
    let placeholder: String
    let keyPath: ReferenceWritableKeyPath<AppStore, [String]>
    @State private var draft = ""

    var body: some View {
        List {
            Section {
                ForEach(store[keyPath: keyPath], id: \.self) { Text($0) }
                    .onDelete { store[keyPath: keyPath].remove(atOffsets: $0); store.save() }
                HStack {
                    TextField(placeholder, text: $draft)
                    Button("添加") {
                        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { store[keyPath: keyPath].append(t); store.save() }
                        draft = ""
                    }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: { Text(footer) }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

extension AppStore {
    var quickPhrases: [String] { get { prefs.quickPhrases } set { prefs.quickPhrases = newValue } }
    var memories: [String] { get { prefs.memories } set { prefs.memories = newValue } }
}

// MARK: 指令注入

struct InjectionsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach($store.prefs.injections) { $i in
                    NavigationLink {
                        Form {
                            TextField("名称", text: $i.name)
                            Toggle("启用", isOn: $i.enabled)
                            Section("追加到系统提示词的内容") { TextEditor(text: $i.text).frame(minHeight: 160) }
                        }
                        .scrollContentBackground(.hidden).background(Theme.bg)
                        .navigationTitle(i.name.isEmpty ? "指令" : i.name).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack { Text(i.name.isEmpty ? "未命名" : i.name); Spacer(); if !i.enabled { Text("已停用").font(.footnote).foregroundStyle(.secondary) } }
                    }
                }
                .onDelete { store.prefs.injections.remove(atOffsets: $0) }
                Button { store.prefs.injections.append(Injection()) } label: { Label("添加指令", systemImage: "plus.circle.fill") }
            } footer: { Text("启用的指令会追加到每次对话的系统提示词末尾，例如“回答要简洁”“用中文回答”。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("指令注入").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

// MARK: 正则替换

struct RegexView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach($store.prefs.regexes) { $r in
                    NavigationLink {
                        Form {
                            TextField("名称", text: $r.name)
                            TextField("正则表达式", text: $r.pattern).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("替换为（可用 $1）", text: $r.replacement).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Picker("作用于", selection: $r.onUser) { Text("我发送的内容").tag(true); Text("显示的回复").tag(false) }
                            Toggle("启用", isOn: $r.enabled)
                        }
                        .scrollContentBackground(.hidden).background(Theme.bg)
                        .navigationTitle(r.name.isEmpty ? "规则" : r.name).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack { Text(r.name.isEmpty ? r.pattern : r.name); Spacer(); Text(r.onUser ? "发送" : "回复").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                .onDelete { store.prefs.regexes.remove(atOffsets: $0) }
                Button { store.prefs.regexes.append(RegexRule()) } label: { Label("添加规则", systemImage: "plus.circle.fill") }
            } footer: { Text("发送前或显示回复时，按规则做文字替换。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("正则替换").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

// MARK: 技能

struct SkillsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach($store.prefs.skills) { $k in
                    NavigationLink {
                        Form {
                            TextField("名称", text: $k.name)
                            TextField("一句话简介", text: $k.summary)
                            Toggle("启用", isOn: $k.enabled)
                            Section("完整说明") { TextEditor(text: $k.content).frame(minHeight: 220) }
                        }
                        .scrollContentBackground(.hidden).background(Theme.bg)
                        .navigationTitle(k.name.isEmpty ? "技能" : k.name).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack { Text(k.name.isEmpty ? "未命名" : k.name); Spacer(); if !k.enabled { Text("已停用").font(.footnote).foregroundStyle(.secondary) } }
                    }
                }
                .onDelete { store.prefs.skills.remove(atOffsets: $0) }
                Button { store.prefs.skills.append(Skill()) } label: { Label("添加技能", systemImage: "plus.circle.fill") }
            } footer: { Text("技能是一份可复用的操作说明。开启工具调用后，模型只看到名称和简介，需要时再读取完整内容，省 token。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("技能").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

// MARK: 语音（朗读）

struct SpeechSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("使用云端语音合成", isOn: $store.prefs.ttsCloud)
                if store.prefs.ttsCloud {
                    Picker("服务商", selection: $store.prefs.ttsProviderID) {
                        Text("未选择").tag(UUID?.none)
                        ForEach(store.providers) { Text($0.name.isEmpty ? $0.baseURL : $0.name).tag(Optional($0.id)) }
                    }
                    TextField("模型", text: $store.prefs.ttsModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("音色", text: $store.prefs.ttsVoice).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } footer: { Text("关闭时使用系统自带的中文语音。云端需要 OpenAI 兼容的 /audio/speech 接口。") }
            Section {
                let l = LocalASR.shared
                Toggle("本地语音识别（Whisper）", isOn: Binding(get: { l.enabled }, set: { l.enabled = $0 }))
                if l.enabled {
                    Picker("模型", selection: Binding(get: { l.variant }, set: { l.variant = $0 })) {
                        ForEach(LocalASR.variants, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    HStack {
                        Text(asrStatus(l)).font(.footnote).foregroundStyle(Theme.secondary)
                        Spacer()
                        if l.busy { ProgressView() }
                        else if l.ready { Button("删除", role: .destructive) { l.remove() } }
                        else { Button(l.installed ? "载入" : "下载") { if l.installed { l.restore() } else { Task { await l.install() } } } }
                    }
                    TextField("下载镜像", text: Binding(get: { l.endpoint }, set: { l.endpoint = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                }
            } header: { Text("本地识别") } footer: { Text("不依赖系统听写和网络，语音输入与语音通话都优先用它。首次需要下载模型（默认走 hf-mirror 镜像），之后离线可用。") }
            Section {
                Toggle("使用云端语音识别", isOn: $store.prefs.asrCloud)
                if store.prefs.asrCloud {
                    Picker("服务商", selection: $store.prefs.asrProviderID) {
                        Text("未选择").tag(UUID?.none)
                        ForEach(store.providers) { Text($0.name.isEmpty ? $0.baseURL : $0.name).tag(Optional($0.id)) }
                    }
                    TextField("模型", text: $store.prefs.asrModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    Toggle("离线识别（不联网，仅部分设备支持）", isOn: $store.prefs.asrOffline)
                }
            } header: { Text("语音输入") } footer: { Text("云端识别需要 OpenAI 兼容的 /audio/transcriptions 接口（如 whisper-1）：点麦克风开始录音，再点一次结束并转成文字。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("朗读").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

// MARK: 云备份（WebDAV / S3）

struct CloudBackupView: View {
    @Environment(AppStore.self) private var store
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                TextField("地址，如 https://dav.example.com/dav/", text: $store.prefs.cloud.webdavURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名", text: $store.prefs.cloud.webdavUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码", text: $store.prefs.cloud.webdavPass)
                HStack {
                    Button("上传备份") { run { try await Cloud.webdavUpload(store.exportBackup(includeKeys: false), store.prefs.cloud) } }
                    Spacer()
                    Button("恢复") { run { let d = try await Cloud.webdavDownload(store.prefs.cloud); return store.importBackup(d) } }
                }.buttonStyle(.borderless)
            } header: { Text("WebDAV") }
            Section {
                TextField("Endpoint，如 https://s3.us-east-1.amazonaws.com", text: $store.prefs.cloud.s3Endpoint)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Region", text: $store.prefs.cloud.s3Region).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Bucket", text: $store.prefs.cloud.s3Bucket).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Access Key", text: $store.prefs.cloud.s3Key).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Secret Key", text: $store.prefs.cloud.s3Secret)
                Toggle("路径风格（R2/MinIO 开启）", isOn: $store.prefs.cloud.s3PathStyle)
                HStack {
                    Button("上传备份") { run { try await Cloud.s3Put(store.exportBackup(includeKeys: false), store.prefs.cloud) } }
                    Spacer()
                    Button("恢复") { run { let d = try await Cloud.s3Get(store.prefs.cloud); return store.importBackup(d) } }
                }.buttonStyle(.borderless)
            } header: { Text("S3 / R2") }
            if busy { ProgressView() }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("云备份").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }

    private func run(_ work: @escaping () async throws -> String?) {
        Task {
            busy = true; message = nil
            do { message = (try await work()) ?? "完成" } catch { message = "失败：\(error.localizedDescription)" }
            busy = false
        }
    }
}

// MARK: 手机能力开关

struct PhoneToolsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("日历（查看、添加日程）", isOn: $store.prefs.toolCalendar)
                Toggle("提醒事项", isOn: $store.prefs.toolReminders)
                Toggle("定位、地址、天气", isOn: $store.prefs.toolLocation)
                Toggle("剪贴板", isOn: $store.prefs.toolClipboard)
                Toggle("设备信息", isOn: $store.prefs.toolDevice)
                Toggle("本地通知（定时提醒）", isOn: $store.prefs.toolNotify)
                Toggle("内置浏览器、打开链接", isOn: $store.prefs.toolBrowser)
                Toggle("图片识别（OCR、分类）", isOn: $store.prefs.toolPhotos)
                Toggle("文本分析", isOn: $store.prefs.toolNLP)
                Toggle("健康数据", isOn: $store.prefs.toolHealth)
                Toggle("蓝牙扫描", isOn: $store.prefs.toolBluetooth)
                Toggle("NFC 读取", isOn: $store.prefs.toolNFC)
                Toggle("HomeKit 智能家居", isOn: $store.prefs.toolHome)
                Toggle("定时任务", isOn: $store.prefs.toolSchedule)
            } footer: { Text("这些能力在“工具与 MCP”里开启工具调用后，供在线模型调用。首次使用时系统会请求对应权限。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("手机能力").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }
}

@MainActor private func asrStatus(_ l: LocalASR) -> String {
    switch l.status {
    case .none: return l.installed ? "已下载，未载入" : "未下载"
    case .downloading(let p): return "下载中 \(Int(p * 100))%"
    case .loading: return "正在载入…"
    case .ready: return "已就绪"
    case .failed(let m): return m
    }
}

import Foundation
import Observation
import UIKit

@MainActor @Observable
final class AppStore {
    var providers: [Provider] = []
    var presets: [Preset] = []
    var conversations: [Conversation] = []
    var currentID: UUID?
    var providerID: UUID?
    var model: String = ""
    var presetID: UUID?
    /// 正在生成回复的对话（可以同时有多个，切换聊天不会中断）
    var streamingIDs: Set<UUID> = []
    /// 当前打开的对话是否正在生成
    var isStreaming: Bool { currentID.map { streamingIDs.contains($0) } ?? false }
    var anyStreaming: Bool { !streamingIDs.isEmpty }
    var errorText: String?
    var showSettings = false
    /// 云端模式下默认用哪个 agent：cc（Claude Code，SSH）或 hermes（API）
    var cloudAgent: String = UserDefaults.standard.string(forKey: "cloudAgent") ?? (DevServer.shared.configured ? "cc" : "hermes") {
        didSet { UserDefaults.standard.set(cloudAgent, forKey: "cloudAgent") }
    }
    var showCloudConnect = false
    var showDesktop = false
    var showDev = false
    var searching = false
    var webSearch = false
    var searchConfig = SearchConfig()
    var localModels: [LocalModel] = []
    var localSelectedID: UUID?
    var localParams = LocalParams()
    var hfEndpoint = "https://huggingface.co"
    var hfToken = ""
    var mcpServers: [MCPServer] = []
    var toolsEnabled = false
    var worldBook: [WorldEntry] = []
    var draftText: String?
    var draftAttachments: [Attachment] = []
    var prefs = Prefs()
    var imageMode = false
    var videoMode = false
    var browserLive: Bool { browserStore?.current?.webView != nil && browserStore?.current?.url != nil }
    var showBrowser = false
    /// 语音 / 通话没法用时的原因（弹窗提示，可一键打开系统设置）
    var voiceIssue: String?
    var voiceMode = false
    var browserPrompt: String?
    /// 工具授权请求（等待用户点允许/拒绝）
    var approval: ApprovalRequest?
    /// 从“消息导航”跳转到某条消息
    var scrollTarget: UUID?
    var showModelPicker = false
    var notice: String?
    /// Lunos 的回复气泡要按节奏一条条出现的消息
    var paceIDs = Set<UUID>()
    /// Lunos 里地图卡片刚算出的路线，下一轮告诉助手（只在内存里）
    var mapFacts: [UUID: [String]] = [:]
    /// 本地对话 id → 交办它的 Lunos 对话 id
    var handoffs: [UUID: UUID] = [:]
    func noteMapFact(_ t: String) {
        guard let id = currentID, current?.lunos == true, !t.isEmpty else { return }
        var a = mapFacts[id] ?? []
        if !a.contains(t) { a.append(t) }
        mapFacts[id] = Array(a.suffix(3))
    }
    /// 被中断（出错 / 手动停止）的对话：可以点“继续”接着做
    var interrupted: Set<UUID> = []
    var sidebarTick = 0
    var pickerEffort = false
    /// 生成过程中继续发送的消息：排队，工具回合之间或回复结束后自动接上，不中断原任务
    struct Queued: Identifiable { let id = UUID(); let text: String; let attachments: [Attachment] }
    var queued: [UUID: [Queued]] = [:]
    func dropQueued(_ qid: UUID) {
        guard let id = currentID else { return }
        queued[id]?.removeAll { $0.id == qid }
        if queued[id]?.isEmpty == true { queued[id] = nil }
    }
    /// 取出并清空某个对话的排队消息
    func takeQueued(_ id: UUID) -> [Queued] {
        let q = queued[id] ?? []
        queued[id] = nil
        return q
    }
    /// 引用的文字（会作为引用块带进下一条消息）
    var quote: String?
    /// 正在查看的词条
    var entity: EntityRef?
    var showTools = false
    /// 侧边栏里的独立功能页
    enum Hub: String, Identifiable { case schedule, workflows, connectors, projects, plugins, collab; var id: String { rawValue } }
    var hub: Hub?
    /// 待用户确认安装的技能链接（由模型 / 外部触发）
    var pendingImport: String?
    /// 下一个新对话要归入的项目
    var newProjectID: UUID?
    var showMiniMap = false
    var compressing = false
    /// 协作对话：还要发言的席位队列（有限，发完就收尾）
    var collabQueue: [UUID: [CollabStep]] = [:]
    var collabStopped: Set<UUID> = []
    var collabQuiet: Set<UUID> = []
    @ObservationIgnored var alwaysAllow = Set<String>()
    @ObservationIgnored private var saveWork: Task<Void, Never>?
    private static let saveQueue = DispatchQueue(label: "luno.save", qos: .utility)
    var openAIPanel = false
    @ObservationIgnored weak var browserStore: BrowserStore?
    @ObservationIgnored private var agent: BrowserAgent?
    var translatingID: UUID?

    @ObservationIgnored var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var bgID: UIBackgroundTaskIdentifier = .invalid

    func beginBG() {
        guard bgID == .invalid else { return }
        bgID = UIApplication.shared.beginBackgroundTask(withName: "chat") { [weak self] in self?.endBG() }
    }
    func endBG() {
        if bgID != .invalid { UIApplication.shared.endBackgroundTask(bgID); bgID = .invalid }
    }
    @ObservationIgnored private var pendingVersions: [String]?
    @ObservationIgnored private let fileURL: URL

    private struct Snapshot: Codable {
        var providers: [Provider] = []
        var presets: [Preset] = []
        var conversations: [Conversation] = []
        var currentID: UUID?
        var providerID: UUID?
        var model: String = ""
        var presetID: UUID?
        var searchConfig: SearchConfig?
        var webSearch: Bool?
        var localModels: [LocalModel]?
        var localSelectedID: UUID?
        var localParams: LocalParams?
        var hfEndpoint: String?
        var hfToken: String?
        var mcpServers: [MCPServer]?
        var toolsEnabled: Bool?
        var worldBook: [WorldEntry]?
        var prefs: Prefs?
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("lunochat.json")
        let raw = try? Data(contentsOf: fileURL)
        let decoded = raw.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        if let raw, decoded == nil {
            // 读不出来时留一份原文件，避免之后被空数据覆盖
            try? raw.write(to: dir.appendingPathComponent("lunochat.unreadable.json"), options: .atomic)
        }
        if let s = decoded {
            providers = s.providers; presets = s.presets; conversations = s.conversations
            currentID = s.currentID; providerID = s.providerID; model = s.model; presetID = s.presetID
            searchConfig = s.searchConfig ?? SearchConfig(); webSearch = s.webSearch ?? false
            localModels = s.localModels ?? []; localSelectedID = s.localSelectedID
            localParams = s.localParams ?? LocalParams()
            hfEndpoint = s.hfEndpoint ?? "https://huggingface.co"; hfToken = s.hfToken ?? ""
            mcpServers = s.mcpServers ?? []; toolsEnabled = s.toolsEnabled ?? false; worldBook = s.worldBook ?? []
            prefs = s.prefs ?? Prefs(); HapticGate.enabled = prefs.haptics
        }
        OAuthService.shared.onUpdate = { [weak self] np in self?.upsert(np) }
        Downloads.shared.onFinished = { [weak self] m in self?.addLocal(m) }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await LocalLLM.shared.unload() }
        }
        Task { @MainActor [weak self] in try? await Task.sleep(nanoseconds: 800_000_000); self?.scanLocalDocuments() }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.flushNow()
                UsageLog.shared.writeNow()
                if self?.anyStreaming != true { await LocalLLM.shared.unload() }
            }
        }
        NotificationCenter.default.addObserver(forName: .lunoRunPrompt, object: nil, queue: .main) { [weak self] n in
            guard let p = n.object as? String else { return }
            Task { @MainActor in self?.newChat(); self?.send(p) }
        }
    }

    func handleAction(_ a: String) {
        switch a {
        case "new": newChat()
        case "browser": showBrowser = true
        default: break
        }
    }

    func handleURL(_ url: URL) {
        guard url.scheme == "lunox" || url.scheme == "lunochat" else { return }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ k: String) -> String? { q.first(where: { $0.name == k })?.value }
        switch url.host {
        case "ask":
            newChat()
            if let t = v("text"), !t.isEmpty { if v("send") == "1" { send(t) } else { draftText = t } }
        case "new": newChat()
        case "browser": showBrowser = true
        case "search":
            showBrowser = true
            if let t = v("q"), !t.isEmpty { browserStore?.open(t, newTab: true) }
        default: break
        }
    }

    /// 合并短时间内的多次保存，并把编码和写盘放到后台，避免卡主线程。
    func save() {
        HapticGate.enabled = prefs.haptics
        saveWork?.cancel()
        saveWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }

    private final class SnapBox: @unchecked Sendable { let v: Snapshot; init(_ v: Snapshot) { self.v = v } }

    /// 把可用的服务商和当前选择同步给键盘、Safari 扩展（经 App Group）。
    func syncShared() {
        if let p = provider, !p.isOAuth, let m = effectiveModel { SharedConfig.write(.init(kind: p.kind.rawValue, baseURL: p.baseURL, key: p.apiKey, model: m)) } else { SharedConfig.write(nil) }
        let list = providers.filter { !$0.isOAuth && !$0.keys.isEmpty || (!$0.isOAuth && !$0.baseURL.isEmpty) }.map {
            SharedConfig.Hub.P(id: $0.id.uuidString, name: $0.name.isEmpty ? "未命名" : $0.name, kind: $0.kind.rawValue, baseURL: $0.baseURL, key: $0.apiKey, models: $0.shownModels)
        }
        if list.isEmpty { SharedConfig.writeHub(nil); return }
        let cur = (provider.flatMap { p in list.first { $0.id == p.id.uuidString } }) ?? list[0]
        let m = effectiveModel.flatMap { cur.models.contains($0) ? $0 : nil } ?? cur.models.first ?? ""
        SharedConfig.writeHub(.init(providers: list, pid: cur.id, model: m, effort: prefs.reasoning))
    }

    func flushNow() {
        saveWork?.cancel(); saveWork = nil
        syncShared()
        let s = Snapshot(providers: providers, presets: presets, conversations: conversations,
                         currentID: currentID, providerID: providerID, model: model, presetID: presetID,
                         searchConfig: searchConfig, webSearch: webSearch,
                         localModels: localModels, localSelectedID: localSelectedID, localParams: localParams,
                         hfEndpoint: hfEndpoint, hfToken: hfToken,
                         mcpServers: mcpServers, toolsEnabled: toolsEnabled, worldBook: worldBook, prefs: prefs)
        let box = SnapBox(s), url = fileURL
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(box.v) {
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
    }

    // MARK: 选择

    /// 本地 / 云端：两边的对话记录分开，设置（服务商、助手、工具等）共用
    var cloudMode = UserDefaults.standard.bool(forKey: "cloudMode")

    func setCloudMode(_ on: Bool) {
        guard on != cloudMode else { return }
        let ud = UserDefaults.standard
        ud.set("\(providerID?.uuidString ?? "")|\(model)", forKey: cloudMode ? "sel.cloud" : "sel.local")
        cloudMode = on; ud.set(on, forKey: "cloudMode")
        if let s = ud.string(forKey: on ? "sel.cloud" : "sel.local") {
            let parts = s.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, let id = UUID(uuidString: parts[0]) { providerID = id; model = parts[1] }
        }
        currentID = nil; errorText = nil; save()
        if on, provider == nil { showCloudConnect = true }
    }

    var provider: Provider? {
        let pool = providers.filter { $0.cloud == cloudMode }
        return pool.first { $0.id == providerID } ?? pool.first
    }
    var effectiveModel: String? {
        guard let p = provider else { return nil }
        return p.models.contains(model) ? model : (p.shownModels.first ?? p.models.first)
    }
    var current: Conversation? { conversations.first { $0.id == currentID } }
    var preset: Preset? { presets.first { $0.id == presetID } }

    func select(_ p: Provider, _ m: String) {
        providerID = p.id; model = m; localSelectedID = nil; save()
    }

    var localModel: LocalModel? { cloudMode ? nil : localSelectedID.flatMap { id in localModels.first { $0.id == id } } }
    var activeModelName: String? { localModel?.name ?? effectiveModel }

    /// 当前模型的能力（本地模型不提供思考档位）
    var currentCaps: ModelCaps? {
        if localModel != nil { return nil }
        guard let m = effectiveModel else { return nil }
        return ModelCatalog.shared.caps(provider, m)
    }
    var pillTitle: String {
        if cloudMode { return HubModel.shared.activeName ?? (cloudAgent == "cc" ? "Claude Code" : "Hermes") }
        if let lm = localModel { return lm.name }
        guard let m = effectiveModel else { return "选择模型" }
        return ModelCatalog.shared.shortName(provider, m)
    }
    /// 选中的思考档位（模型不支持思考时为 nil）
    var effortLabel: String? {
        guard let c = currentCaps, c.reasoning else { return nil }
        let e = ModelCatalog.shared.effective(prefs.reasoning, provider, effectiveModel)
        return e == 0 ? nil : EffortInfo.name(e)
    }
    func isFav(_ p: Provider, _ m: String) -> Bool { prefs.favModels.contains(p.id.uuidString + "|" + m) }
    func toggleFav(_ p: Provider, _ m: String) {
        let k = p.id.uuidString + "|" + m
        if let i = prefs.favModels.firstIndex(of: k) { prefs.favModels.remove(at: i) } else { prefs.favModels.append(k) }
        save()
    }

    func selectLocal(_ id: UUID) { localSelectedID = id; save() }

    func addLocal(_ m: LocalModel) {
        var m = m
        if let i = localModels.firstIndex(where: { $0.fileName == m.fileName }) {
            m.id = localModels[i].id; localModels[i] = m
        } else {
            localModels.append(m)
        }
        if localSelectedID == nil { localSelectedID = m.id }
        save()
    }

    func deleteLocal(_ id: UUID) {
        guard let m = localModels.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: m.url)
        localModels.removeAll { $0.id == id }
        if localSelectedID == id { localSelectedID = nil }
        Task { await LocalLLM.shared.unload() }
        save()
    }

    func scanLocalDocuments() {
        for m in LocalFiles.scanDocuments() { addLocal(m) }
    }

    /// 确保有一个 Lunos 对话（置顶，图标不同，和其它云端对话放一起）
    @discardableResult func ensureLunos() -> UUID {
        // 收件箱、草稿都进置顶的那一个主 Lunos 对话；“新对话”另开的 Lunos 页不置顶
        if let c = conversations.first(where: { $0.lunos && $0.parent == nil && $0.pinned }) ?? conversations.first(where: { $0.lunos && $0.parent == nil }) { return c.id }
        var c = Conversation()
        c.cloud = true; c.agent = "hermes"; c.lunos = true; c.pinned = true; c.title = "Lunos"
        conversations.insert(c, at: 0)
        save()
        return c.id
    }

    /// 在 Lunos 里新开一个对话：还是 Lunos 的聊天页（Hermes），不是普通聊天页
    func newLunosChat() {
        let main = ensureLunos()
        if let cur = current, cur.lunos, cur.parent == nil, cur.messages.isEmpty { return }
        if let e = conversations.first(where: { $0.lunos && $0.parent == nil && $0.messages.isEmpty && $0.id != main }) {
            currentID = e.id; errorText = nil; return
        }
        var c = Conversation()
        c.cloud = true; c.agent = "hermes"; c.lunos = true; c.title = "新对话"
        conversations.insert(c, at: 0)
        currentID = c.id; errorText = nil
        save()
    }

    func openLunos() {
        let id = ensureLunos()
        open(id)
    }

    func newChat() {
        newProjectID = nil
        currentID = nil; errorText = nil; save()
    }

    func open(_ id: UUID) {
        if let c = conversations.first(where: { $0.id == id }), c.cloud != cloudMode { setCloudMode(c.cloud) }
        mutate(id) { $0.unread = false }
        currentID = id; errorText = nil; save()
    }

    private func removeFiles(_ c: Conversation) {
        for m in c.messages { m.attachments.forEach(Attachments.remove); m.toolCalls.forEach { Attachments.removeThumb($0.thumb) } }
    }

    func delete(_ id: UUID) {
        tasks[id]?.cancel()
        if id == currentID { currentID = nil }
        conversations.filter { $0.id == id }.forEach(removeFiles)
        conversations.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        stop(); conversations.forEach(removeFiles); conversations = []; currentID = nil; save()
    }

    // MARK: 服务商 / 预设

    func upsert(_ p: Provider) {
        if let i = providers.firstIndex(where: { $0.id == p.id }) { providers[i] = p } else { providers.append(p) }
        if providerID == nil { providerID = p.id }
        save()
    }

    func deleteProvider(_ id: UUID) {
        providers.removeAll { $0.id == id }
        if providerID == id { providerID = nil }
        save()
    }

    func upsert(_ p: Preset) {
        if let i = presets.firstIndex(where: { $0.id == p.id }) { presets[i] = p } else { presets.append(p) }
        save()
    }

    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        if presetID == id { presetID = nil }
        save()
    }

    // MARK: 对话

    func mutate(_ id: UUID, _ body: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        body(&conversations[i])
    }

    func send(_ raw: String, attachments: [Attachment] = []) {
        let text = applyRegex(raw.trimmingCharacters(in: .whitespacesAndNewlines), user: true)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        // 云端普通对话 = Claude Code（经 SSH 无头运行）；Lunos / Hermes 走 API
        if cloudMode, DevServer.shared.configured, current?.lunos != true, (current.map { $0.agent != "hermes" } ?? true) {
            sendCloud(text); return
        }
        if isStreaming, let cid = currentID {
            queued[cid, default: []].append(Queued(text: text, attachments: attachments))
            Haptic.select()
            return
        }
        guard localModel != nil || (provider != nil && effectiveModel != nil) else {
            errorText = "请先添加服务商和模型，或下载一个本地模型"
            showSettings = true
            return
        }
        if current == nil {
            var c = Conversation()
            c.cloud = cloudMode
            if cloudMode { c.agent = cloudAgent }
            c.projectID = newProjectID; newProjectID = nil
            conversations.insert(c, at: 0)
            currentID = c.id
        }
        guard let id = currentID else { return }
        mutate(id) { c in
            c.messages.append(ChatMessage(role: .user, text: text, attachments: attachments))
            if c.messages.count == 1 { c.title = text.isEmpty ? (attachments.first?.name ?? "新对话") : String(text.prefix(24)) }
            c.updated = Date()
        }
        if current?.seats.isEmpty == false { collabStart(id, userText: text) }
        else if videoMode { runVideo(id, prompt: text) } else if imageMode { runImage(id, prompt: text) } else { run(id) }
    }

    func regenerate() {
        guard !isStreaming, let id = currentID else { return }
        var kept: [String] = []
        mutate(id) { c in
            if let l = c.messages.last, l.role == .assistant {
                kept = l.versions + (l.text.isEmpty ? [] : [l.text])
                c.messages.removeLast()
            }
        }
        pendingVersions = kept
        run(id)
    }

    /// 在多个版本之间切换（循环）。
    func rotateVersion(_ mid: UUID, forward: Bool) {
        guard !isStreaming, let id = currentID else { return }
        mutate(id) { c in
            guard let i = c.messages.firstIndex(where: { $0.id == mid }), !c.messages[i].versions.isEmpty else { return }
            if forward {
                let next = c.messages[i].versions.removeFirst()
                c.messages[i].versions.append(c.messages[i].text)
                c.messages[i].text = next
            } else {
                let prev = c.messages[i].versions.removeLast()
                c.messages[i].versions.insert(c.messages[i].text, at: 0)
                c.messages[i].text = prev
            }
        }
        save()
    }

    func applyRegex(_ s: String, user: Bool) -> String {
        var t = s
        for r in prefs.regexes where r.enabled && r.onUser == user && !r.pattern.isEmpty {
            if let re = try? NSRegularExpression(pattern: r.pattern) {
                t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: r.replacement)
            }
        }
        return t
    }

    var cloudTTS: (provider: Provider, model: String, voice: String)? {
        guard prefs.ttsCloud, let pid = prefs.ttsProviderID, let p = providers.first(where: { $0.id == pid }) else { return nil }
        return (p, prefs.ttsModel, prefs.ttsVoice)
    }

    func togglePin(_ id: UUID) { mutate(id) { $0.pinned.toggle() }; save() }
    func setTag(_ id: UUID, _ tag: String) { mutate(id) { $0.tag = tag }; save() }
    func addMemory(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, !prefs.memories.contains(t) { prefs.memories.append(t); save() }
    }

    func selectPreset(_ id: UUID?) {
        presetID = id
        if let pr = preset, let pid = pr.providerID, let pv = providers.first(where: { $0.id == pid }) {
            providerID = pid; localSelectedID = nil
            if let m = pr.model, pv.models.contains(m) { model = m }
        }
        save()
    }

    func translate(_ mid: UUID) {
        guard let id = currentID, let c = current, let m = c.messages.first(where: { $0.id == mid }),
              let p = provider, let md = effectiveModel else { errorText = "翻译需要先选一个在线模型"; return }
        translatingID = mid
        Task {
            let out = try? await ChatAPI.complete(provider: p, model: md, system: nil,
                prompt: "把下面的内容翻译成中文（如果已经是中文，就翻译成英文）。只输出译文，不要解释。\n\n\(m.text)", kind: "翻译")
            self.mutate(id) { cc in
                if let i = cc.messages.firstIndex(where: { $0.id == mid }) { cc.messages[i].translation = out ?? "翻译失败" }
            }
            self.translatingID = nil
            self.save()
        }
    }

    private func runVideo(_ id: UUID, prompt: String) {
        guard let p = provider, !p.videoModel.isEmpty else {
            errorText = "当前服务商没有设置“视频模型”（设置 › 服务商）"
            return
        }
        errorText = nil
        mutate(id) { var m = ChatMessage(role: .assistant, text: ""); m.info = "§gen:video|\(Date().timeIntervalSince1970)"; $0.messages.append(m) }
        streamingIDs.insert(id); beginBG()
        searching = false
        tasks[id] = Task { [weak self] in
            do {
                let data = try await UsageProbe.timed(p, model: p.videoModel, kind: "视频") {
                    try await MediaGen.video(p, prompt: prompt) { s in
                        Task { @MainActor in self?.mutate(id) { c in if !c.messages.isEmpty { c.messages[c.messages.count - 1].text = s + "（视频通常需要 1-5 分钟，可以先去做别的）" } } }
                    }
                }
                if let a = Attachments.makeVideo(data, name: "生成的视频") {
                    self?.mutate(id) { c in
                        if !c.messages.isEmpty { c.messages[c.messages.count - 1].attachments = [a]; c.messages[c.messages.count - 1].text = "" }
                    }
                } else { self?.errorText = "视频文件无法保存" }
            } catch {
                if !Task.isCancelled { self?.errorText = error.localizedDescription }
                self?.mutate(id) { c in if let l = c.messages.last, l.role == .assistant, l.attachments.isEmpty { c.messages[c.messages.count - 1].text = "" } }
            }
            self?.finish(id)
        }
    }

    private func runImage(_ id: UUID, prompt: String) {
        guard let p = provider, !p.imageModel.isEmpty else {
            errorText = "当前服务商没有设置“绘图模型”（设置 › 服务商）"
            return
        }
        errorText = nil
        mutate(id) { var m = ChatMessage(role: .assistant, text: ""); m.info = "§gen:image|\(Date().timeIntervalSince1970)"; $0.messages.append(m) }
        streamingIDs.insert(id); beginBG()
        searching = false
        tasks[id] = Task { [weak self] in
            do {
                let data = try await ChatAPI.generateImage(provider: p, prompt: prompt)
                if let a = Attachments.makeImage(data, name: "生成的图片") {
                    self?.mutate(id) { c in
                        if !c.messages.isEmpty { c.messages[c.messages.count - 1].attachments = [a] }
                    }
                } else { self?.errorText = "图片数据无法解析" }
            } catch {
                if !Task.isCancelled { self?.errorText = error.localizedDescription }
            }
            self?.finish(id)
        }
    }

    private func payloadSnapshot(_ id: UUID, seat: Seat? = nil, tail: String? = nil) -> [ChatMessage] {
        guard let c = conversations.first(where: { $0.id == id }) else { return [] }
        var msgs = Array(c.messages.dropLast())   // 最后一条是正在生成的占位消息
        if let k = msgs.lastIndex(where: { $0.role == .system }) { msgs = Array(msgs[(k + 1)...]) }   // “清除上下文”分割线之前的不再发送
        msgs.removeAll { $0.role == .system }
        // 旧的屏幕/页面截图不再重复发送（省 token）
        for i in msgs.indices where i < msgs.count - 2 {
            msgs[i].attachments.removeAll { $0.name == "屏幕" || $0.name == "页面截图" }
        }
        // 之前几轮的工具结果只留开头一小段（当前这一轮保持完整），长对话省很多 token
        if let lu = msgs.lastIndex(where: { $0.role == .user && !$0.hidden }) {
            for i in 0..<lu where !msgs[i].toolCalls.isEmpty {
                for j in msgs[i].toolCalls.indices {
                    if let r = msgs[i].toolCalls[j].result, r.count > 320 { msgs[i].toolCalls[j].result = String(r.prefix(320)) + "…（已省略）" }
                }
            }
        }
        let limit = preset?.contextCount ?? (prefs.contextCount > 0 ? prefs.contextCount : nil)
        if let n = limit, n > 0, msgs.count > n { msgs = Array(msgs.suffix(n)) }
        if let seat { msgs = collabPayload(msgs, seat: seat, tail: tail) }
        return msgs
    }

    private func worldBookPrompt(_ msgs: [ChatMessage]) -> String {
        let recent = msgs.suffix(4).map { $0.text }.joined(separator: "\n").lowercased()
        let hits = worldBook.filter { e in
            guard e.enabled, !e.content.isEmpty else { return false }
            let kws = e.keywords.split(whereSeparator: { ",，、\n".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            return kws.isEmpty || kws.contains { recent.contains($0) }
        }
        guard !hits.isEmpty else { return "" }
        return "\n\n[背景资料]\n" + hits.map { $0.content }.joined(separator: "\n\n")
    }

    func run(_ id: UUID, seat: Seat? = nil, tail: String? = nil) {
        let local = seat == nil ? localModel : nil
        let remote = seat != nil ? providers.first { $0.id == seat!.providerID } : provider
        let remoteModel = seat?.model ?? effectiveModel
        guard local != nil || (remote != nil && remoteModel != nil),
              let conv = conversations.first(where: { $0.id == id }) else { return }
        let convTitle = conv.title
        var lparams = local?.params ?? localParams
        let ltemplate = local?.chatTemplate
        if let t = preset?.temperature { lparams.temperature = t }
        if let t = preset?.topP { lparams.topP = t }
        if let t = preset?.maxTokens { lparams.maxTokens = t }
        let lparamsFinal = lparams
        let gp = GenParams(temperature: preset?.temperature, topP: preset?.topP, maxTokens: preset?.maxTokens, reasoning: ModelCatalog.shared.effective(prefs.reasoning, remote, remoteModel))
        errorText = nil
        interrupted.remove(id)
        let isCloud = conv.cloud
        let agentOn = (toolsEnabled || showBrowser) && local == nil && browserStore != nil && !isCloud
        if agentOn, agent == nil, let b = browserStore { agent = BrowserAgent(store: self, browser: b) }
        let activeAgent: BrowserAgent? = agentOn ? agent : nil
        activeAgent?.convID = id
        let browserOpen = showBrowser
        let useToolsEarly = (toolsEnabled || showBrowser) && local == nil && !isCloud
        var basePrompt = (preset?.prompt ?? "")
        if let seat { basePrompt += collabIntro(conv, seat) } else { basePrompt += worldBookPrompt(conv.messages) }
        basePrompt += extraSystem(tools: useToolsEarly)
        if isCloud { basePrompt = cloudSystem(conv.messages) }   // 云端对话也带上本地的助手提示词、指令注入、记忆、世界书和技能目录
        if let pid = conv.projectID, let proj = prefs.projects.first(where: { $0.id == pid }), !proj.instructions.isEmpty {
            basePrompt += "\n\n[项目指令：\(proj.name)]\n" + proj.instructions
        }
        let lastImg = conv.messages.last(where: { $0.role == .user })?.attachments.first(where: { $0.kind == .image }).flatMap { Attachments.imageData($0) }
        let cfg = searchConfig
        var delegateFn: (@Sendable ([String]) async -> String)?
        if let rp = remote, let rm = remoteModel {
            delegateFn = { list in await SubAgent.runAll(provider: rp, model: rm, search: cfg, gp: gp, tasks: list) }
        }
        var ctx = ToolContext(prefs: prefs, skills: activeSkills(model: remoteModel ?? ""), remember: { [weak self] t in await MainActor.run { self?.addMemory(t) } }, lastImage: lastImg, agent: activeAgent)
        ctx.setPlan = { [weak self] items in await MainActor.run { self?.mutate(id) { $0.plan = items }; self?.save() } }
        ctx.delegate = delegateFn
        ctx.ops = AgentOps(store: self, chatID: id)
        let lastUser = conv.messages.last(where: { $0.role == .user })?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = prefs.autoSearch && !useToolsEarly && (lastUser?.count ?? 0) >= 6 ? lastUser : nil
        let useTools = (toolsEnabled || showBrowser) && local == nil && !isCloud
        let servers = mcpServers
        let useSandbox = useTools && SandboxManager.shared.installed
        let smart = prefs.smartTools
        let carried = pendingVersions
        pendingVersions = nil
        mutate(id) { c in
            var m = ChatMessage(role: .assistant, text: "")
            if let carried { m.versions = carried }
            m.speaker = seat?.name ?? ""
            if c.lunos { self.paceIDs.insert(m.id) }
            c.messages.append(m)
        }
        streamingIDs.insert(id); beginBG()
        tasks[id] = Task { [weak self] in
            var system = basePrompt
            if let q = query, !q.isEmpty {
                self?.searching = true
                do {
                    let found = try await SearchService.search(String(q.prefix(200)), config: cfg)
                    if found.isEmpty {
                        self?.errorText = "没有搜到相关结果"
                    } else {
                        system += (system.isEmpty ? "" : "\n\n") + SearchService.prompt(found)
                        self?.mutate(id) { c in
                            if !c.messages.isEmpty { c.messages[c.messages.count - 1].sources = found }
                        }
                    }
                } catch {
                    if !Task.isCancelled { self?.errorText = "搜索失败：\(error.localizedDescription)" }
                }
                self?.searching = false
            }
            if Task.isCancelled { self?.finish(id); return }

            var toolDefs: [ToolDef] = []
            var router: ToolRouter?
            if let a = activeAgent {
                if browserOpen { system += await a.contextBlock() }
            }
            if useTools {
                let ready = useSandbox
                let built = await ToolRegistry.build(mcp: servers, search: cfg, sandbox: ready, ctx: ctx)
                let userText = conv.messages.filter { $0.role == .user && !$0.hidden }.suffix(2).map(\.text).joined(separator: " ")
                let used = Set(conv.messages.flatMap { $0.toolCalls.map(\.name) })
                let hasImg = conv.messages.last(where: { $0.role == .user })?.attachments.contains { $0.kind == .image } ?? false
                let r = ToolRouter.make(tools: built, text: userText, used: used, hasImage: hasImg, browserOpen: browserOpen, skillNames: ctx.skills.map(\.name), forceAll: !smart)
                router = r
                toolDefs = r.allTools
            }

            var round = 0
            var gpLive = gp
            var retriedNoThink = false
            loop: while true {
                guard let self else { return }
                let schemas = router?.schemas() ?? []
                let payload = self.payloadSnapshot(id, seat: seat, tail: tail)
                var builders: [Int: ToolCall] = [:]
                var thinkStart: Date?
                var thinkDone = false
                var gotFirst = false
                let buf = StreamBuf()
                @MainActor func endThink(_ me: AppStore) {
                    guard let ts = thinkStart, !thinkDone else { return }
                    thinkDone = true
                    let secs = Date().timeIntervalSince(ts)
                    me.mutate(id) { c in if !c.messages.isEmpty { c.messages[c.messages.count - 1].thinkSecs = secs } }
                }
                do {
                    let stream: AsyncThrowingStream<ChatAPI.Event, Error>
                    if let lm = local {
                        let localIn = Int(payload.reduce(UsageProbe.weight(system)) { $0 + UsageProbe.weight($1.text) + 4 }.rounded())
                        let localName = lm.name, localTitle = convTitle
                        let ls = LocalLLM.shared.stream(path: lm.url.path, params: lparamsFinal, template: ltemplate, system: system, messages: payload) { stats in
                            Task { @MainActor in
                                self.mutate(id) { c in
                                    if !c.messages.isEmpty { c.messages[c.messages.count - 1].info = stats.summary }
                                }
                                var r = UsageRecord()
                                r.date = Date().addingTimeInterval(-stats.seconds)
                                r.provider = "本地模型"; r.model = localName; r.local = true
                                r.input = localIn; r.output = stats.tokens; r.estimated = true
                                r.ms = Int(stats.seconds * 1000); r.convID = id; r.convTitle = localTitle
                                UsageLog.shared.add(r)
                            }
                        }
                        stream = AsyncThrowingStream { cont in
                            let t = Task {
                                do {
                                    for try await piece in ls { cont.yield(.text(piece)) }
                                    cont.finish()
                                } catch { cont.finish(throwing: error) }
                            }
                            cont.onTermination = { _ in t.cancel() }
                        }
                    } else {
                        stream = ChatAPI.stream(provider: remote!, model: remoteModel!, system: system, messages: payload, tools: schemas, params: gpLive,
                                                usage: UsageTag(kind: "对话", convID: id, convTitle: convTitle))
                    }
                    for try await ev in stream {
                        switch ev {
                        case .text(let d):
                            endThink(self)
                            if !gotFirst { gotFirst = true; Haptic.tick() }
                            buf.add(text: d, store: self, id)
                        case .reasoning(let r):
                            if local == nil { ModelCatalog.shared.learnReasoning(remote, remoteModel ?? "") }
                            if self.prefs.reasoning == 1 { continue }   // 关闭思考：服务端仍返回时也不显示
                            if thinkStart == nil { thinkStart = Date(); if !gotFirst { gotFirst = true; Haptic.tick() } }
                            buf.add(reason: r, store: self, id)
                        case .usage(let i, let o):
                            self.mutate(id) { c in
                                if !c.messages.isEmpty { c.messages[c.messages.count - 1].info = "↑\(i) ↓\(o) tokens" }
                            }
                        case .toolDelta(let i, let tid, let name, let args):
                            buf.flush(self, id)
                            endThink(self)
                            var tc = builders[i] ?? ToolCall(id: UUID().uuidString, name: "", arguments: "")
                            if let tid, !tid.isEmpty { tc.id = tid }
                            if let name, !name.isEmpty, name != tc.name { tc.name += name }
                            tc.arguments += args
                            builders[i] = tc
                        }
                    }
                } catch {
                    buf.flush(self, id)
                    // 带思考参数被服务商拒绝：记下该模型不支持思考，去掉参数自动重试一次
                    let msg = error.localizedDescription.lowercased()
                    if !retriedNoThink, !gotFirst, local == nil, gpLive.reasoning != 0, !Task.isCancelled,
                       msg.contains("http 400") || msg.contains("http 422"),
                       msg.contains("reasoning") || msg.contains("thinking") || msg.contains("effort") {
                        retriedNoThink = true
                        ModelCatalog.shared.learnNoReasoning(remote, remoteModel ?? "")
                        gpLive.reasoning = 0
                        continue loop
                    }
                    if !Task.isCancelled { self.errorText = error.localizedDescription }
                    break loop
                }
                buf.flush(self, id)
                endThink(self)
                if Task.isCancelled { break loop }
                let calls = builders.sorted { $0.key < $1.key }.map { $0.value }.filter { !$0.name.isEmpty }
                if calls.isEmpty || round >= self.prefs.maxRounds { break loop }

                self.mutate(id) { c in
                    if !c.messages.isEmpty { c.messages[c.messages.count - 1].toolCalls = calls }
                }
                for (i, tc) in calls.enumerated() {
                    var out: (text: String, isError: Bool) = ("未知工具：\(tc.name)", true)
                    let t0 = Date()
                    if let def = toolDefs.first(where: { $0.name == tc.name }) {
                        if await self.authorize(tc) { out = await def.run(tc.arguments) } else { out = ("用户拒绝了这次操作。请不要重试，改为询问用户想怎么做。", true) }
                    }
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    var metaTmp: AgentPageMeta?
                    if tc.name == "browser" { metaTmp = await activeAgent?.takeMeta() }
                    let meta = metaTmp
                    self.mutate(id) { c in
                        guard let last = c.messages.indices.last, c.messages[last].toolCalls.indices.contains(i) else { return }
                        c.messages[last].toolCalls[i].result = out.text
                        c.messages[last].toolCalls[i].isError = out.isError
                        c.messages[last].toolCalls[i].ms = ms
                        if let m = meta { c.messages[last].toolCalls[i].pageTitle = m.title; c.messages[last].toolCalls[i].pageURL = m.url; c.messages[last].toolCalls[i].thumb = m.thumb }
                    }
                    out.isError ? Haptic.warning() : Haptic.select()
                    if Task.isCancelled { break loop }
                }
                if let d = activeAgent?.takePendingImage(), let att = Attachments.makeImage(d, name: "页面截图") {
                    var m = ChatMessage(role: .user, text: "[当前网页截图]", attachments: [att]); m.hidden = true
                    self.mutate(id) { $0.messages.append(m) }
                }
                for q in self.takeQueued(id) {
                    self.mutate(id) { $0.messages.append(ChatMessage(role: .user, text: q.text, attachments: q.attachments)) }
                }
                self.mutate(id) { var m = ChatMessage(role: .assistant, text: ""); m.speaker = seat?.name ?? ""; $0.messages.append(m) }
                round += 1
            }
            if let me = self, Task.isCancelled || me.errorText != nil { me.interrupted.insert(id) }
            self?.finish(id)
        }
    }

    func finish(_ id: UUID) {
        mutate(id) { c in
            if let i = c.messages.indices.last, c.messages[i].info.hasPrefix("§gen:") { c.messages[i].info = "" }
            if let l = c.messages.last, l.role == .assistant, l.text.isEmpty, l.toolCalls.isEmpty, l.attachments.isEmpty { c.messages.removeLast() }
            c.updated = Date()
        }
        streamingIDs.remove(id); tasks[id] = nil
        if streamingIDs.isEmpty { endBG() }
        if !voiceMode { Haptic.success() }
        save()
        if streamingIDs.isEmpty, let a = agent { Task { await a.finishActive() } }
        autoTitle(id)
        if collabFinish(id) { return }
        if let next = queued[id], !next.isEmpty, errorText == nil {
            for q in takeQueued(id) {
                mutate(id) { $0.messages.append(ChatMessage(role: .user, text: q.text, attachments: q.attachments)) }
            }
            run(id)
            return
        }
        queued[id] = nil
        reportHandoff(id)
        if streamingIDs.isEmpty, !showBrowser { browserStore?.suspendAll() }  // 只释放后台标签，当前页保留
    }

    private func autoTitle(_ id: UUID) {
        guard prefs.autoTitle, localModel == nil, let p = provider, let m = effectiveModel,
              let c = conversations.first(where: { $0.id == id }),
              c.messages.filter({ $0.role == .assistant && !$0.text.isEmpty }).count == 1,
              let u = c.messages.first(where: { $0.role == .user }),
              let a = c.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return }
        Task {
            let t = try? await ChatAPI.complete(provider: p, model: m, system: "用不超过 12 个字概括对话主题。只输出标题本身，不要标点和引号。",
                                                prompt: "用户：\(u.text.prefix(300))\n助手：\(a.text.prefix(300))", kind: "标题")
            if let t, !t.isEmpty { self.mutate(id) { $0.title = String(t.prefix(30)) }; self.save() }
        }
    }

    /// 云端 agent（Claude Code / Hermes）共用的本地指令：助手提示词、指令注入、记忆、世界书、已安装技能
    func cloudSystem(_ msgs: [ChatMessage]) -> String {
        var s = (preset?.prompt ?? "") + worldBookPrompt(msgs) + extraSystem(tools: false)
        let sk = prefs.skills.filter { $0.enabled && !$0.name.isEmpty }
        if !sk.isEmpty {
            s += "\n\n[已安装的技能]（已同步到你的 skills 目录，遇到匹配的任务先读取再动手）\n" + sk.map { "- \($0.name)：\($0.summary)" }.joined(separator: "\n")
        }
        if current?.lunos == true {
            s += "\n\n[地图]（仅 Lunos）需要导航、路线或找地点时，直接在回复里放苹果地图链接：https://maps.apple.com/?saddr=起点&daddr=终点&dirflg=w（w 步行、d 驾车、r 公交；不写 saddr 就是用户当前位置；地点可以写名字，也可以写 纬度,经度）。App 会用系统地图自动算出时间和距离、画出路线卡片，不要自己估算路程。"
            s += "\n\n[本地助手]（仅 Lunos）有些事只有用户的手机能做：日历、提醒、定位、剪贴板、文件、健康数据，以及用户在手机里配置的自定义连接器（MCP）。遇到这类事，在回复末尾放一个代码块：\n```local\n{\"title\":\"简短标题\",\"task\":\"给本地助手的完整指令\"}\n```\nApp 会显示按钮，用户点“开始”后由手机上的本地助手执行，并把结果发回这里。代码块只用于这个，task 要写清楚、自包含。" + (mcpServers.contains { $0.enabled } ? "手机上已启用的连接器：" + mcpServers.filter { $0.enabled }.map { $0.name }.joined(separator: "、") + "。" : "")
            if let id = currentID, let f = mapFacts[id], !f.isEmpty {
                s += "\n[App 刚用系统地图算出的路线，可以直接引用]\n" + f.map { "- " + $0 }.joined(separator: "\n")
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 打开云端桌面；没设置桌面地址就先去设置
    func openCloudDesktop() {
        if hubProvider != nil || hubProvider?.desktopURL.isEmpty == false { showDesktop = true }
        else { notice = "先连接云端（设置 › 云端连接）"; showCloudConnect = true }
    }

    private func extraSystem(tools: Bool) -> String {
        var s = ""
        let inj = prefs.injections.filter { $0.enabled && !$0.text.isEmpty }.map { $0.text }
        if !inj.isEmpty { s += "\n\n" + inj.joined(separator: "\n\n") }
        // 记忆：开了工具就走 recall_memory 工具按需读取；没开工具才直接带上
        if !tools, !prefs.memories.isEmpty { s += "\n\n[关于用户的记忆]\n" + prefs.memories.map { "- " + $0 }.joined(separator: "\n") }
        if voiceMode { s += "\n\n这是实时语音通话：请用简短、口语化的中文回答，一两句话为宜；不要使用 Markdown、列表、表格或代码块。" }
        return s
    }

    // MARK: 编辑 / 删除消息

    func edit(_ mid: UUID) {
        guard !isStreaming, let id = currentID, let c = current,
              let i = c.messages.firstIndex(where: { $0.id == mid }) else { return }
        let m = c.messages[i]
        mutate(id) { $0.messages.removeSubrange(i...) }
        draftAttachments = m.attachments
        draftText = m.text
        save()
    }

    func deleteFrom(_ mid: UUID) {
        guard !isStreaming, let id = currentID, let c = current,
              let i = c.messages.firstIndex(where: { $0.id == mid }) else { return }
        c.messages[i...].forEach { $0.attachments.forEach(Attachments.remove); $0.toolCalls.forEach { Attachments.removeThumb($0.thumb) } }
        mutate(id) { $0.messages.removeSubrange(i...) }
        save()
    }

    // MARK: 备份 / 导出

    struct BackupData: Codable {
        var conversations: [Conversation]
        var presets: [Preset]
        var worldBook: [WorldEntry]
        var mcpServers: [MCPServer]?
        var providers: [Provider]?
    }

    func exportBackup(includeKeys: Bool) -> Data {
        let b = BackupData(conversations: conversations, presets: presets, worldBook: worldBook,
                           mcpServers: mcpServers, providers: includeKeys ? providers : nil)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(b)) ?? Data()
    }

    func importBackup(_ data: Data) -> String {
        guard let b = try? JSONDecoder().decode(BackupData.self, from: data) else { return "文件格式不对，无法导入" }
        var added = 0
        for c in b.conversations where !conversations.contains(where: { $0.id == c.id }) { conversations.append(c); added += 1 }
        for p in b.presets where !presets.contains(where: { $0.id == p.id }) { presets.append(p) }
        for w in b.worldBook where !worldBook.contains(where: { $0.id == w.id }) { worldBook.append(w) }
        for m in b.mcpServers ?? [] where !mcpServers.contains(where: { $0.id == m.id }) { mcpServers.append(m) }
        for p in b.providers ?? [] where !providers.contains(where: { $0.id == p.id }) { providers.append(p) }
        save()
        return "已导入 \(added) 个对话"
    }

    func markdown(_ c: Conversation) -> String {
        var s = "# \(c.title)\n\n"
        for m in c.messages {
            if m.role == .user { s += "**我：**\n\n\(m.text)\n\n" }
            else if m.role == .assistant, !m.text.isEmpty { s += "**助手：**\n\n\(m.text)\n\n" }
        }
        return s
    }

    func stop() {
        if let id = currentID {
            queued[id] = nil
            if collabQueue[id] != nil { collabQueue[id] = nil; collabStopped.insert(id) }
            tasks[id]?.cancel()
        }
        approval?.reply(0)
    }
}

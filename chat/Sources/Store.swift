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
    var isStreaming = false
    var errorText: String?
    var showSettings = false
    var searching = false
    var webSearch = false
    var searchConfig = SearchConfig()
    var localModels: [LocalModel] = []
    var localSelectedID: UUID?
    var localParams = LocalParams()
    var hfEndpoint = "https://huggingface.co"
    var hfToken = ""

    @ObservationIgnored private var task: Task<Void, Never>?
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
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("lunochat.json")
        if let data = try? Data(contentsOf: fileURL),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            providers = s.providers; presets = s.presets; conversations = s.conversations
            currentID = s.currentID; providerID = s.providerID; model = s.model; presetID = s.presetID
            searchConfig = s.searchConfig ?? SearchConfig(); webSearch = s.webSearch ?? false
            localModels = s.localModels ?? []; localSelectedID = s.localSelectedID
            localParams = s.localParams ?? LocalParams()
            hfEndpoint = s.hfEndpoint ?? "https://huggingface.co"; hfToken = s.hfToken ?? ""
        }
        Downloads.shared.onFinished = { [weak self] m in self?.addLocal(m) }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await LocalLLM.shared.unload() }
        }
        scanLocalDocuments()
    }

    func save() {
        let s = Snapshot(providers: providers, presets: presets, conversations: conversations,
                         currentID: currentID, providerID: providerID, model: model, presetID: presetID,
                         searchConfig: searchConfig, webSearch: webSearch,
                         localModels: localModels, localSelectedID: localSelectedID, localParams: localParams,
                         hfEndpoint: hfEndpoint, hfToken: hfToken)
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
    }

    // MARK: 选择

    var provider: Provider? { providers.first { $0.id == providerID } ?? providers.first }
    var effectiveModel: String? {
        guard let p = provider else { return nil }
        return p.models.contains(model) ? model : p.models.first
    }
    var current: Conversation? { conversations.first { $0.id == currentID } }
    var preset: Preset? { presets.first { $0.id == presetID } }

    func select(_ p: Provider, _ m: String) {
        providerID = p.id; model = m; localSelectedID = nil; save()
    }

    var localModel: LocalModel? { localSelectedID.flatMap { id in localModels.first { $0.id == id } } }
    var activeModelName: String? { localModel?.name ?? effectiveModel }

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

    func newChat() {
        stop(); currentID = nil; errorText = nil; save()
    }

    func open(_ id: UUID) {
        stop(); currentID = id; errorText = nil; save()
    }

    private func removeFiles(_ c: Conversation) {
        for m in c.messages { m.attachments.forEach(Attachments.remove) }
    }

    func delete(_ id: UUID) {
        if id == currentID { stop(); currentID = nil }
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

    private func mutate(_ id: UUID, _ body: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        body(&conversations[i])
    }

    func send(_ raw: String, attachments: [Attachment] = []) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !isStreaming else { return }
        guard localModel != nil || (provider != nil && effectiveModel != nil) else {
            errorText = "请先添加服务商和模型，或下载一个本地模型"
            showSettings = true
            return
        }
        if current == nil {
            let c = Conversation()
            conversations.insert(c, at: 0)
            currentID = c.id
        }
        guard let id = currentID else { return }
        mutate(id) { c in
            c.messages.append(ChatMessage(role: .user, text: text, attachments: attachments))
            if c.messages.count == 1 { c.title = text.isEmpty ? (attachments.first?.name ?? "新对话") : String(text.prefix(24)) }
            c.updated = Date()
        }
        run(id)
    }

    func regenerate() {
        guard !isStreaming, let id = currentID else { return }
        mutate(id) { c in
            if c.messages.last?.role == .assistant { c.messages.removeLast() }
        }
        run(id)
    }

    private func run(_ id: UUID) {
        let local = localModel
        let remote = provider
        let remoteModel = effectiveModel
        guard local != nil || (remote != nil && remoteModel != nil),
              let conv = conversations.first(where: { $0.id == id }) else { return }
        let lparams = localParams
        errorText = nil
        let payload = conv.messages
        let basePrompt = preset?.prompt ?? ""
        let query = webSearch ? payload.last(where: { $0.role == .user })?.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let cfg = searchConfig
        mutate(id) { $0.messages.append(ChatMessage(role: .assistant, text: "")) }
        isStreaming = true
        task = Task { [weak self] in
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
            do {
                let stream: AsyncThrowingStream<String, Error>
                if let lm = local {
                    stream = LocalLLM.shared.stream(path: lm.url.path, params: lparams, system: system, messages: payload) { stats in
                        Task { @MainActor in
                            self?.mutate(id) { c in
                                if !c.messages.isEmpty { c.messages[c.messages.count - 1].info = stats.summary }
                            }
                        }
                    }
                } else {
                    stream = ChatAPI.stream(provider: remote!, model: remoteModel!, system: system, messages: payload)
                }
                for try await delta in stream {
                    self?.mutate(id) { c in
                        if !c.messages.isEmpty { c.messages[c.messages.count - 1].text += delta }
                    }
                }
            } catch {
                if !Task.isCancelled { self?.errorText = error.localizedDescription }
            }
            self?.finish(id)
        }
    }

    private func finish(_ id: UUID) {
        mutate(id) { c in
            if c.messages.last?.role == .assistant, c.messages.last?.text.isEmpty == true { c.messages.removeLast() }
            c.updated = Date()
        }
        isStreaming = false
        save()
    }

    func stop() {
        task?.cancel()
    }
}

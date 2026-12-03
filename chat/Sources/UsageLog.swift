import Foundation
import Observation

// 请求明细：每次向模型服务商发起请求都记一条（含中转站、本地模型），用量页的热力图就是用它画的。

struct UsageTag: Sendable {
    var kind = "对话"
    var convID: UUID?
    var convTitle = ""
}

struct UsageRecord: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var date = Date()
    var providerID: UUID?
    var provider = ""
    var model = ""
    var kind = "对话"
    var input = 0
    var output = 0
    /// token 数是估算的（服务商没返回用量）
    var estimated = false
    /// 总耗时（毫秒）
    var ms = 0
    /// 首字延迟（毫秒），0 表示没有
    var firstMs = 0
    var ok = true
    var stopped = false
    var error = ""
    var tools = 0
    var convID: UUID?
    var convTitle = ""
    var local = false

    init() {}
    enum CodingKeys: String, CodingKey {
        case id, date, providerID, provider, model, kind, input, output, estimated, ms, firstMs, ok, stopped, error, tools, convID, convTitle, local
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); date = c.get(.date, Date())
        providerID = try? c.decodeIfPresent(UUID.self, forKey: .providerID)
        provider = c.get(.provider, ""); model = c.get(.model, ""); kind = c.get(.kind, "对话")
        input = c.get(.input, 0); output = c.get(.output, 0); estimated = c.get(.estimated, false)
        ms = c.get(.ms, 0); firstMs = c.get(.firstMs, 0); ok = c.get(.ok, true); stopped = c.get(.stopped, false)
        error = c.get(.error, ""); tools = c.get(.tools, 0)
        convID = try? c.decodeIfPresent(UUID.self, forKey: .convID)
        convTitle = c.get(.convTitle, ""); local = c.get(.local, false)
    }

    var total: Int { input + output }
    /// 生成速度（输出 token / 秒）
    var tps: Double {
        guard output > 0, ms > 0 else { return 0 }
        let gen = firstMs > 0 && ms > firstMs ? ms - firstMs : ms
        return Double(output) / (Double(max(gen, 1)) / 1000)
    }
}

/// token 估算与一次性请求的计时记录。
enum UsageProbe {
    /// 粗略估算：中日韩文字约 1 字 1 token，英文约 3.7 字符 1 token。
    static func weight(_ s: String) -> Double {
        var w = 0.0
        for u in s.unicodeScalars { w += u.value >= 0x2E80 ? 1.0 : 0.27 }
        return w
    }

    static func isCancel(_ e: Error) -> Bool {
        e is CancellationError || (e as? URLError)?.code == .cancelled
    }

    /// 给没有流式用量的请求（绘图、朗读、识别）计时并记录。
    static func timed<T>(_ p: Provider, model: String, kind: String, _ body: () async throws -> T) async throws -> T {
        let t0 = Date()
        do {
            let v = try await body()
            note(p, model: model, kind: kind, start: t0, error: nil)
            return v
        } catch {
            note(p, model: model, kind: kind, start: t0, error: error)
            throw error
        }
    }

    static func note(_ p: Provider, model: String, kind: String, start: Date, error: Error?) {
        var r = UsageRecord()
        r.date = start; r.providerID = p.id; r.provider = p.name.isEmpty ? "未命名" : p.name
        r.model = model; r.kind = kind
        r.ms = Int(Date().timeIntervalSince(start) * 1000)
        if let error {
            if isCancel(error) { r.stopped = true } else { r.ok = false; r.error = String(error.localizedDescription.prefix(300)) }
        }
        let rec = r
        Task { @MainActor in UsageLog.shared.add(rec) }
    }
}

/// 一次流式请求的计量器：边收边数，结束时写一条记录。
final class UsageMeter {
    private var rec = UsageRecord()
    private let t0 = Date()
    private var outW = 0.0
    private var inW = 0.0
    private var gotUsage = false
    private var toolIdx = Set<Int>()

    init(provider: Provider, model: String, tag: UsageTag, system: String?, messages: [ChatMessage]) {
        rec.providerID = provider.id
        rec.provider = provider.name.isEmpty ? "未命名" : provider.name
        rec.model = model; rec.kind = tag.kind; rec.convID = tag.convID; rec.convTitle = tag.convTitle
        var w = UsageProbe.weight(system ?? "")
        for m in messages {
            w += UsageProbe.weight(m.text) + 4
            for a in m.attachments {
                if a.kind == .file { w += UsageProbe.weight(a.text) } else { w += 700 }
            }
            for t in m.toolCalls { w += UsageProbe.weight(t.arguments) + UsageProbe.weight(t.result ?? "") }
        }
        inW = w
    }

    private func markFirst() {
        if rec.firstMs == 0 { rec.firstMs = max(1, Int(Date().timeIntervalSince(t0) * 1000)) }
    }

    func see(_ ev: ChatAPI.Event) {
        switch ev {
        case .text(let s):
            markFirst(); outW += UsageProbe.weight(s)
        case .reasoning(let s):
            markFirst(); outW += UsageProbe.weight(s)
        case .toolDelta(let i, _, let name, let args):
            markFirst(); toolIdx.insert(i)
            outW += UsageProbe.weight(args) + UsageProbe.weight(name ?? "")
        case .usage(let i, let o):
            if i + o > 0 { gotUsage = true; rec.input = i; rec.output = o }
        }
    }

    func finish(error: Error?, cancelled: Bool) {
        rec.date = t0
        rec.ms = Int(Date().timeIntervalSince(t0) * 1000)
        rec.tools = toolIdx.count
        if let error, !cancelled { rec.ok = false; rec.error = String(error.localizedDescription.prefix(300)) }
        if cancelled { rec.stopped = true }
        if !gotUsage {
            if rec.ok && (outW > 0 || !cancelled) {
                rec.input = Int(inW.rounded()); rec.output = Int(outW.rounded()); rec.estimated = true
            } else if rec.firstMs > 0 {
                rec.input = Int(inW.rounded()); rec.output = Int(outW.rounded()); rec.estimated = true
            }
        }
        let r = rec
        Task { @MainActor in UsageLog.shared.add(r) }
    }
}

@MainActor @Observable
final class UsageLog {
    static let shared = UsageLog()
    private(set) var records: [UsageRecord] = []
    private(set) var loaded = false
    @ObservationIgnored private var pending: [UsageRecord] = []
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var saveWork: Task<Void, Never>?
    private static let queue = DispatchQueue(label: "luno.usage", qos: .utility)
    static let cap = 30000

    nonisolated static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("usage.json")
    }

    /// 读盘放到后台，不拖慢启动；读完之前产生的记录先攒着。
    func load() async {
        guard !loaded, !loading else { return }
        loading = true
        let url = Self.fileURL
        let disk: [UsageRecord] = await Task.detached(priority: .utility) {
            guard let d = try? Data(contentsOf: url) else { return [UsageRecord]() }
            return (try? JSONDecoder().decode([UsageRecord].self, from: d)) ?? [UsageRecord]()
        }.value
        let hadPending = !pending.isEmpty
        records = (disk + pending).sorted { $0.date < $1.date }
        pending = []
        loaded = true; loading = false
        if hadPending { scheduleSave() }
    }

    func add(_ r: UsageRecord) {
        guard loaded else {
            pending.append(r)
            Task { await load() }
            return
        }
        records.append(r)
        if records.count > Self.cap { records.removeFirst(records.count - Self.cap) }
        scheduleSave()
    }

    func clear() {
        records = []
        scheduleSave()
    }

    private func scheduleSave() {
        guard loaded else { return }
        saveWork?.cancel()
        saveWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.writeNow()
        }
    }

    func writeNow() {
        guard loaded else { return }
        saveWork?.cancel(); saveWork = nil
        let snap = records, url = Self.fileURL
        Self.queue.async {
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: [.atomic]) }
        }
    }

    // MARK: 历史对话补录（只做一次）

    /// 把升级前的对话消息当作“历史”请求补进来，让热力图一打开就有内容。
    func backfill(_ conversations: [Conversation]) {
        guard loaded, !UserDefaults.standard.bool(forKey: "usage.backfilled") else { return }
        UserDefaults.standard.set(true, forKey: "usage.backfilled")
        let cutoff = records.filter { $0.kind != "历史" }.map { $0.date }.min() ?? Date.distantFuture
        var out: [UsageRecord] = []
        for c in conversations {
            for m in c.messages where m.role == .assistant && !m.hidden && m.date < cutoff {
                guard !m.text.isEmpty || !m.toolCalls.isEmpty else { continue }
                var r = UsageRecord()
                r.date = m.date; r.kind = "历史"; r.provider = "历史对话"; r.model = "未记录"
                r.convID = c.id; r.convTitle = c.title; r.tools = m.toolCalls.count
                if let (i, o) = Self.parseInfo(m.info) {
                    r.input = i; r.output = o
                } else {
                    r.output = Int(UsageProbe.weight(m.text + m.reasoning).rounded()); r.estimated = true
                }
                out.append(r)
            }
        }
        guard !out.isEmpty else { return }
        records = (records + out).sorted { $0.date < $1.date }
        scheduleSave()
    }

    /// 解析消息上的“↑123 ↓456 tokens”。
    nonisolated static func parseInfo(_ s: String) -> (Int, Int)? {
        guard let a = s.range(of: "↑"), let b = s.range(of: "↓"), a.upperBound <= b.lowerBound else { return nil }
        let i = Int(s[a.upperBound..<b.lowerBound].filter { $0.isNumber }) ?? 0
        let o = Int(s[b.upperBound...].prefix(while: { $0.isNumber })) ?? 0
        return (i, o)
    }
}

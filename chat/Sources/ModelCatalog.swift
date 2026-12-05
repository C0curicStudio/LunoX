import SwiftUI
import Observation

// 模型能力：优先用服务商 /models 返回的真实信息（上下文、图片/文件输入、工具、思考档位），
// 没有的字段再按模型名推断。品牌图标按模型系列取自公开图标库。

/// 服务商返回的、已识别的信息（缺省表示服务商没说）。
struct ModelMeta: Codable, Hashable {
    var title: String?
    var context: Int?
    var vision: Bool?
    var docs: Bool?
    var tools: Bool?
    var reasoning: Bool?
    var efforts: [Int]?
    var canOff: Bool?
}

struct ModelCaps {
    var title = ""
    var context = 0
    var vision = false
    var docs = false
    var tools = true
    var reasoning = false
    var canOff = true
    /// 支持的具体档位：2 低 3 中 4 高 5 超高
    var efforts: [Int] = []
    /// 可选的思考档位：0 自动、1 关闭、2…5
    var levels: [Int] { reasoning ? ([0] + (canOff ? [1] : []) + efforts) as [Int] : [] }
}

enum EffortInfo {
    static func name(_ n: Int) -> String { ["自动", "关闭", "低", "中", "高", "超高"][min(max(n, 0), 5)] }
    static func sub(_ n: Int) -> String {
        ["由模型自行决定是否思考", "不做额外推理，回答最快", "使用少量推理来回答问题", "在速度和推理深度之间平衡", "深入推理，适合复杂问题", "投入最多推理，最慢也最耗额度"][min(max(n, 0), 5)]
    }
}

@MainActor @Observable
final class ModelCatalog {
    static let shared = ModelCatalog()
    private(set) var meta: [String: ModelMeta] = [:]
    @ObservationIgnored private static let queue = DispatchQueue(label: "luno.modelmeta", qos: .utility)

    nonisolated static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("modelmeta.json")
    }

    init() {
        if let d = try? Data(contentsOf: Self.fileURL), let m = try? JSONDecoder().decode([String: ModelMeta].self, from: d) { meta = m }
    }

    private func key(_ p: Provider, _ m: String) -> String { p.id.uuidString + "|" + m }

    /// 用户手动标记“这是思考模型”的模型（名字或服务商信息没识别出来时用）
    private(set) var forced: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "forcedReasoning") ?? [])
    func isForced(_ p: Provider?, _ m: String) -> Bool { p.map { forced.contains(key($0, m)) } ?? false }
    func setForced(_ p: Provider, _ m: String, _ on: Bool) {
        if on { forced.insert(key(p, m)) } else { forced.remove(key(p, m)) }
        UserDefaults.standard.set(Array(forced), forKey: "forcedReasoning")
    }

    // MARK: 自动同步与自学习

    /// 打开应用 / 切换服务商时，后台从服务商重新拉取模型能力（6 小时内不重复）。
    func autoSync(_ p: Provider?, force: Bool = false) async {
        guard let p else { return }
        var log = (UserDefaults.standard.dictionary(forKey: "modelSync") as? [String: Double]) ?? [:]
        let k = p.id.uuidString
        if !force, let t = log[k], Date().timeIntervalSince1970 - t < 6 * 3600 { return }
        log[k] = Date().timeIntervalSince1970
        UserDefaults.standard.set(log, forKey: "modelSync")
        _ = try? await ChatAPI.fetchModels(p)
    }

    /// 实际收到了推理内容：说明这个模型会思考，标记出来（名字和服务商都没说时靠这个）。
    func learnReasoning(_ p: Provider?, _ model: String) {
        guard let p, !caps(p, model).reasoning else { return }
        var m = meta[key(p, model)] ?? ModelMeta()
        m.reasoning = true; m.canOff = m.canOff ?? true
        if (m.efforts ?? []).isEmpty { m.efforts = [2, 3, 4] }
        ingest(p, [model: m])
    }

    /// 带思考参数的请求被服务商拒绝：记下这个模型不支持，之后不再发送。
    func learnNoReasoning(_ p: Provider?, _ model: String) {
        guard let p else { return }
        var m = meta[key(p, model)] ?? ModelMeta()
        m.reasoning = false; m.efforts = []
        forced.remove(key(p, model)); UserDefaults.standard.set(Array(forced), forKey: "forcedReasoning")
        ingest(p, [model: m])
    }

    func ingest(_ p: Provider, _ found: [String: ModelMeta]) {
        guard !found.isEmpty else { return }
        for (m, v) in found { meta[key(p, m)] = v }
        let snap = meta, url = Self.fileURL
        Self.queue.async { if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: .atomic) } }
    }

    func caps(_ p: Provider?, _ model: String) -> ModelCaps {
        var c = Self.guess(model)
        if let p, let v = meta[key(p, model)] {
            if let t = v.title, !t.isEmpty { c.title = t }
            if let x = v.context, x > 0 { c.context = x }
            if let x = v.vision { c.vision = x }
            if let x = v.docs { c.docs = x }
            if let x = v.tools { c.tools = x }
            if let x = v.reasoning { c.reasoning = x; if x && c.efforts.isEmpty { c.efforts = [] } }
            if let x = v.efforts { c.efforts = x.sorted() }
            if let x = v.canOff { c.canOff = x }
        }
        if !c.reasoning, let p, forced.contains(key(p, model)) { c.reasoning = true; c.canOff = true; c.efforts = [2, 3, 4] }
        if !c.reasoning { c.efforts = [] }
        return c
    }

    /// 把想要的档位对应到模型真正支持的档位。
    func effective(_ level: Int, _ p: Provider?, _ model: String?) -> Int {
        guard let model else { return level }
        let c = caps(p, model)
        guard c.reasoning else { return 0 }
        if level <= 0 { return 0 }
        if level == 1 { return c.canOff ? 1 : 0 }
        if c.efforts.contains(level) { return level }
        return c.efforts.filter { $0 < level }.max() ?? c.efforts.min() ?? 0
    }

    // MARK: 按名称推断

    static func guess(_ model: String) -> ModelCaps {
        let s = model.lowercased()
        var c = ModelCaps()
        c.vision = ModelTags.vision(model)
        c.reasoning = ModelTags.reasoning(model)
        c.docs = ["claude", "gemini", "gpt-4", "gpt-5", "kimi"].contains { s.contains($0) }
        if ["embed", "rerank", "whisper", "tts", "dall-e", "moderation"].contains(where: { s.contains($0) }) { c.tools = false }
        if c.reasoning {
            let alwaysOn = ["o1", "o3", "r1", "reasoner", "qwq", "thinking"].contains { s.contains($0) }
            c.canOff = !alwaysOn
            let levelled = s.contains("claude") || s.contains("gemini") || s.contains("gpt-5") || s.range(of: "^o[0-9]", options: .regularExpression) != nil
            if levelled { c.efforts = [2, 3, 4] }
            if s.contains("gemini") && s.contains("pro") { c.canOff = false }
        }
        return c
    }

    // MARK: 解析服务商返回

    nonisolated static func parse(_ kind: ProviderKind, _ rows: [[String: Any]]) -> [String: ModelMeta] {
        var out: [String: ModelMeta] = [:]
        func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map { Int($0) } ?? (v as? String).flatMap { Int($0) } }
        for r in rows {
            var id = (r["id"] as? String) ?? (r["slug"] as? String) ?? (r["name"] as? String) ?? ""
            if id.hasPrefix("models/") { id = String(id.dropFirst(7)) }
            guard !id.isEmpty else { continue }
            var m = ModelMeta()
            let t = (r["display_name"] as? String) ?? (r["displayName"] as? String) ?? (r["name"] as? String)
            if let t, t != id, !t.hasPrefix("models/") { m.title = t }
            for k in ["context_length", "context_window", "max_input_tokens", "inputTokenLimit", "max_context_length", "max_model_len", "context_size"] {
                if let v = int(r[k]), v > 0 { m.context = v; break }
            }
            // OpenRouter 风格
            if let a = r["architecture"] as? [String: Any], let ins = a["input_modalities"] as? [String] {
                m.vision = ins.contains("image"); m.docs = ins.contains("file")
            }
            if let sp = r["supported_parameters"] as? [String] {
                m.tools = sp.contains("tools")
                let reason = sp.contains("reasoning") || sp.contains("include_reasoning")
                m.reasoning = reason
                if reason { m.efforts = [2, 3, 4] }
            }
            // Anthropic
            if let cap = r["capabilities"] as? [String: Any] {
                if let x = (cap["image_input"] as? [String: Any])?["supported"] as? Bool { m.vision = x }
                if let x = (cap["pdf_input"] as? [String: Any])?["supported"] as? Bool { m.docs = x }
                if let th = cap["thinking"] as? [String: Any], let x = th["supported"] as? Bool { m.reasoning = x }
                if let ef = cap["effort"] as? [String: Any] {
                    if (ef["supported"] as? Bool) == false { m.efforts = [] } else {
                        var lv: [Int] = []
                        for (k, n) in [("low", 2), ("medium", 3), ("high", 4), ("xhigh", 5), ("max", 5)] {
                            if let d = ef[k] as? [String: Any], (d["supported"] as? Bool) == true { lv.append(n) }
                        }
                        m.efforts = lv.isEmpty ? [2, 3, 4] : Array(Set(lv)).sorted()
                    }
                }
            }
            // 通用：各家自定义的布尔 / 标签字段
            if m.reasoning == nil {
                for k in ["reasoning", "supports_reasoning", "is_reasoning", "reasoning_model", "can_reason", "thinking", "supports_thinking", "support_thinking", "enable_thinking"] {
                    if let b = r[k] as? Bool { m.reasoning = b; if b { m.efforts = [2, 3, 4] }; break }
                }
            }
            if m.reasoning == nil {
                var tags: [String] = []
                for k in ["features", "capabilities", "tags", "abilities", "supported_features"] {
                    if let a = r[k] as? [String] { tags += a } else if let d = r[k] as? [String: Any] { tags += d.filter { ($0.value as? Bool) == true }.map { $0.key} }
                }
                if tags.contains(where: { let t = $0.lowercased(); return t.contains("reason") || t.contains("think") }) { m.reasoning = true; m.efforts = [2, 3, 4] }
            }
            if m.vision == nil, let a = r["input_modalities"] as? [String] { m.vision = a.contains("image") }
            // ChatGPT 账号（Codex）：直接给出可选的思考档位
            if let lv = r["supported_reasoning_levels"] as? [Any] {
                var out: [Int] = []; var off = false
                for x in lv {
                    let e = ((x as? String) ?? ((x as? [String: Any])?["effort"] as? String) ?? "").lowercased()
                    switch e {
                    case "minimal", "low": out.append(2)
                    case "medium": out.append(3)
                    case "high": out.append(4)
                    case "xhigh", "max": out.append(5)
                    case "none", "off": off = true
                    default: break
                    }
                    if e == "minimal" { off = true }
                }
                m.reasoning = !lv.isEmpty
                m.efforts = Array(Set(out)).sorted(); m.canOff = off
            }
            // Gemini
            if kind == .gemini {
                if let x = r["thinking"] as? Bool { m.reasoning = x; if x { m.efforts = [2, 3, 4] } }
                m.vision = true; m.docs = true
            }
            out[id] = m
        }
        return out
    }

    // MARK: 显示名

    /// claude-sonnet-5-5-20260101 → Sonnet 5.5
    func shortName(_ p: Provider?, _ model: String) -> String {
        let c = caps(p, model)
        if !c.title.isEmpty {
            var t = c.title
            for pre in ["Claude ", "Anthropic: ", "Google: "] where t.hasPrefix(pre) { t = String(t.dropFirst(pre.count)) }
            return t
        }
        var n = model
        if let i = n.lastIndex(of: "/") { n = String(n[n.index(after: i)...]) }
        n = n.replacingOccurrences(of: "-[0-9]{8}$", with: "", options: .regularExpression)
        if n.lowercased().hasPrefix("claude-") { n = String(n.dropFirst(7)) }
        n = n.replacingOccurrences(of: "([0-9])-([0-9])", with: "$1.$2", options: .regularExpression)
        let parts = n.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { w -> String in
            let s = String(w)
            return s.first?.isLetter == true && s.count > 3 && s == s.lowercased() ? s.prefix(1).uppercased() + s.dropFirst() : s
        }
        return parts.joined(separator: " ")
    }
}

// MARK: 品牌图标

enum Brand {
    private static let table: [(keys: [String], slug: String)] = [
        (["claude", "anthropic"], "claude-color"),
        (["gpt", "openai", "chatgpt", "o1", "o3", "o4", "codex"], "openai"),
        (["gemini", "google"], "gemini-color"),
        (["gemma"], "gemma-color"),
        (["deepseek"], "deepseek-color"),
        (["qwen", "qwq", "tongyi", "dashscope"], "qwen-color"),
        (["glm", "zhipu", "bigmodel", "chatglm"], "zhipu-color"),
        (["kimi", "moonshot"], "kimi-color"),
        (["grok", "xai", "x.ai"], "grok"),
        (["llama", "meta"], "meta-color"),
        (["mistral", "mixtral", "codestral"], "mistral-color"),
        (["minimax", "abab"], "minimax-color"),
        (["doubao", "volces", "bytedance", "seed"], "doubao-color"),
        (["ernie", "wenxin", "baidu"], "wenxin-color"),
        (["hunyuan", "tencent"], "hunyuan-color"),
        (["spark", "xunfei"], "spark-color"),
        (["baichuan"], "baichuan-color"),
        (["command", "cohere"], "cohere-color"),
        (["step", "stepfun"], "stepfun-color"),
        (["nemotron", "nvidia"], "nvidia-color"),
        (["phi-", "microsoft", "azure"], "microsoft-color"),
        (["perplexity", "sonar"], "perplexity-color"),
        (["siliconflow", "siliconcloud"], "siliconcloud-color"),
        (["openrouter"], "openrouter"),
        (["ollama"], "ollama"),
        (["yi-", "01.ai", "lingyi"], "yi"),
    ]

    static func slug(_ text: String) -> String? {
        let s = text.lowercased()
        return table.first { e in e.keys.contains { s.contains($0) } }?.slug
    }

    static func url(_ slug: String, dark: Bool) -> URL? {
        URL(string: "https://unpkg.com/@lobehub/icons-static-png@latest/\(dark ? "dark" : "light")/\(slug).png")
    }
}

struct BrandIcon: View {
    @Environment(\.colorScheme) private var scheme
    /// 用来识别品牌的文字（模型名优先，其次服务商名 / 域名）
    let name: String
    var fallback = ""
    var size: CGFloat = 28

    var body: some View {
        let slug = Brand.slug(name) ?? Brand.slug(fallback)
        let letter = (name.first(where: { $0.isLetter }).map { String($0).uppercased() }) ?? "?"
        ZStack {
            Circle().fill(Theme.userBubble)
            if let slug, let u = Brand.url(slug, dark: scheme == .dark) {
                AsyncImage(url: u) { ph in
                    if let i = ph.image { i.resizable().scaledToFit().padding(size * 0.2) } else { glyph(letter) }
                }
            } else { glyph(letter) }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private func glyph(_ t: String) -> some View {
        Text(t).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(Theme.secondary)
    }
}

/// 能力小标签：聊天 / 输入类型 / 工具 / 思考 / 上下文。
struct CapChips: View {
    let caps: ModelCaps

    var body: some View {
        HStack(spacing: 5) {
            chip { Text("聊天") }
            chip {
                HStack(spacing: 2) {
                    Image(systemName: "textformat")
                    if caps.vision { Image(systemName: "photo") }
                    if caps.docs { Image(systemName: "doc.text") }
                    Image(systemName: "chevron.right").font(.system(size: 8))
                    Image(systemName: "textformat")
                }
            }
            if caps.tools { chip { Image(systemName: "hammer") } }
            if caps.reasoning { chip { Image(systemName: "brain") } }
            if caps.context > 0 { chip { Text(Self.size(caps.context)) } }
        }
    }

    private func chip<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 7).frame(height: 20)
            .background(Theme.userBubble, in: Capsule())
    }

    static func size(_ n: Int) -> String {
        n >= 1_000_000 ? "\(n / 1_000_000)M" : (n >= 1000 ? "\(n / 1000)k" : "\(n)")
    }
}

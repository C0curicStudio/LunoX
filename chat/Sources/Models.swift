import Foundation

/// 解码辅助：缺字段时用默认值，保证旧数据能读取。
extension KeyedDecodingContainer {
    func get<T: Decodable>(_ key: Key, _ def: T) -> T { (try? decodeIfPresent(T.self, forKey: key)) ?? def }
}

enum ProviderKind: String, Codable, CaseIterable {
    case openai, anthropic, gemini
    var title: String {
        switch self {
        case .openai: return "OpenAI 兼容"
        case .anthropic: return "Claude（Anthropic）"
        case .gemini: return "Gemini（Google）"
        }
    }
    var urlHint: String {
        switch self {
        case .openai: return "https://example.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .gemini: return "https://generativelanguage.googleapis.com"
        }
    }
}

struct Provider: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var kind: ProviderKind = .openai
    var baseURL: String = ""
    /// 多个 Key 用换行或逗号分隔，请求时轮流使用
    var apiKey: String = ""
    var models: [String] = []
    var imageModel: String = ""
    var showUsage: Bool = true
    /// 账号登录（ChatGPT / Grok / Kimi）
    var oauth: OAuthKind?
    var creds: OAuthCreds?
    /// 在“选择模型”里隐藏的模型
    var hidden: [String] = []
    /// 中转站账户余额：系统访问令牌 + 用户 ID（可选）
    var accountToken: String = ""
    var accountUserID: String = ""
    /// 视频生成模型（如 sora-2、veo-3.0-generate-001）
    var videoModel: String = ""
    // —— 管理 ——
    var enabled = true
    var group = ""
    /// 多 Key：开启后在多个 Key 之间轮换；关闭只用第一个
    var multiKey = true
    /// 云端 Agent：对话和工具都在服务器上跑（如自建的 Hermes Agent），这里只负责对话和进度显示
    var cloud = false
    /// 云端 Linux 桌面（VNC / noVNC 地址）和密码
    var desktopURL = ""
    var desktopPass = ""
    /// 云端管理接口地址（空 = 和对话同一台服务器）
    var hubURL = ""
    /// 局域网直连（不经 Tailscale）：agent-hub 的局域网地址（如 http://192.168.x.x:8788）和令牌。在同一局域网时自动优先用它。
    var lanURL = ""
    var lanToken = ""
    /// 0 轮询  1 随机
    var keyStrategy = 0
    var disabledKeys: [String] = []
    /// OpenAI 类型：改用 /responses 接口
    var useResponses = false
    /// 发送会话缓存键（prompt_cache_key）
    var cacheKey = false
    /// Claude Prompt Caching 与缓存时长（false = 5 分钟，true = 1 小时）
    var claudeCache = false
    var cacheLong = false
    /// 自定义接口路径（空 = 默认的 /chat/completions 或 /messages）
    var apiPath = ""
    // —— 余额 ——
    var balancePath = ""
    var balanceField = ""
    // —— 更多 ——
    /// 图片最长边（0 = 继承默认 1600）
    var imageMaxSide = 0
    var proxyOn = false
    /// 0 HTTP  1 SOCKS5
    var proxyType = 0
    var proxyHost = ""
    var proxyPort = ""
    var proxyUser = ""
    var proxyPass = ""
    var customHeaders = ""
    var customBody = ""
    /// 计价：美元 / 百万 token
    var priceIn = 0.0
    var priceOut = 0.0
    /// 模型类型：0 对话 1 生图 2 视频 3 嵌入
    var modelType: [String: Int] = [:]

    init() {}
    enum CodingKeys: String, CodingKey {
        case id, name, kind, baseURL, apiKey, models, imageModel, showUsage, oauth, creds, hidden, accountToken, accountUserID, videoModel
        case enabled, group, multiKey, keyStrategy, disabledKeys, useResponses, cacheKey, claudeCache, cacheLong, apiPath
        case balancePath, balanceField, imageMaxSide, proxyOn, proxyType, proxyHost, proxyPort, proxyUser, proxyPass
        case customHeaders, customBody, priceIn, priceOut, modelType, cloud, desktopURL, desktopPass, hubURL, lanURL, lanToken
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); name = c.get(.name, ""); kind = c.get(.kind, .openai)
        baseURL = c.get(.baseURL, ""); apiKey = c.get(.apiKey, ""); models = c.get(.models, [])
        imageModel = c.get(.imageModel, ""); showUsage = c.get(.showUsage, true)
        oauth = try? c.decodeIfPresent(OAuthKind.self, forKey: .oauth)
        creds = try? c.decodeIfPresent(OAuthCreds.self, forKey: .creds)
        hidden = c.get(.hidden, [])
        accountToken = c.get(.accountToken, ""); accountUserID = c.get(.accountUserID, ""); videoModel = c.get(.videoModel, "")
        cloud = c.get(.cloud, false); desktopURL = c.get(.desktopURL, ""); desktopPass = c.get(.desktopPass, ""); hubURL = c.get(.hubURL, "")
        lanURL = c.get(.lanURL, ""); lanToken = c.get(.lanToken, "")
        enabled = c.get(.enabled, true); group = c.get(.group, ""); multiKey = c.get(.multiKey, true); keyStrategy = c.get(.keyStrategy, 0)
        disabledKeys = c.get(.disabledKeys, []); useResponses = c.get(.useResponses, false); cacheKey = c.get(.cacheKey, false)
        claudeCache = c.get(.claudeCache, false); cacheLong = c.get(.cacheLong, false); apiPath = c.get(.apiPath, "")
        balancePath = c.get(.balancePath, ""); balanceField = c.get(.balanceField, ""); imageMaxSide = c.get(.imageMaxSide, 0)
        proxyOn = c.get(.proxyOn, false); proxyType = c.get(.proxyType, 0); proxyHost = c.get(.proxyHost, ""); proxyPort = c.get(.proxyPort, "")
        proxyUser = c.get(.proxyUser, ""); proxyPass = c.get(.proxyPass, "")
        customHeaders = c.get(.customHeaders, ""); customBody = c.get(.customBody, "")
        priceIn = c.get(.priceIn, 0.0); priceOut = c.get(.priceOut, 0.0); modelType = c.get(.modelType, [:])
    }

    /// 选择模型里显示的（去掉被隐藏的）
    var shownModels: [String] { models.filter { !hidden.contains($0) && (modelType[$0] ?? 0) == 0 } }
    /// 绘图 / 视频模型：优先用填写的，其次用被标记为该类型的第一个
    var effectiveImageModel: String { imageModel.isEmpty ? (models.first { modelType[$0] == 1 } ?? "") : imageModel }
    var effectiveVideoModel: String { videoModel.isEmpty ? (models.first { modelType[$0] == 2 } ?? "") : videoModel }

    var keys: [String] {
        apiKey.split(whereSeparator: { ",\n;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// 助手（原“提示词预设”）：提示词 + 生成参数 + 默认模型
struct Preset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var emoji: String = "💬"
    var prompt: String = ""
    var temperature: Double?
    var topP: Double?
    var maxTokens: Int?
    var contextCount: Int?
    var providerID: UUID?
    var model: String?

    init() {}
    enum CodingKeys: String, CodingKey { case id, name, emoji, prompt, temperature, topP, maxTokens, contextCount, providerID, model }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); name = c.get(.name, ""); emoji = c.get(.emoji, "💬"); prompt = c.get(.prompt, "")
        temperature = try? c.decodeIfPresent(Double.self, forKey: .temperature)
        topP = try? c.decodeIfPresent(Double.self, forKey: .topP)
        maxTokens = try? c.decodeIfPresent(Int.self, forKey: .maxTokens)
        contextCount = try? c.decodeIfPresent(Int.self, forKey: .contextCount)
        providerID = try? c.decodeIfPresent(UUID.self, forKey: .providerID)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
    }
}

struct Attachment: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case image, file, video }
    var id = UUID()
    var kind: Kind
    var name: String
    /// 文件附件的文本内容（图片存放在磁盘上，文件名为 id.jpg）
    var text: String = ""
}

struct Source: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var snippet: String = ""

    /// 解析 web_search 工具返回的文本：“[n] 标题 / 链接 / 摘要”，空行分隔
    static func parse(_ text: String) -> [Source] {
        text.components(separatedBy: "\n\n").compactMap { blk in
            let lines = blk.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard lines.count >= 2, lines[0].hasPrefix("["), lines[1].hasPrefix("http") else { return nil }
            var title = lines[0]
            if let r = title.range(of: "] ") { title = String(title[r.upperBound...]) }
            return Source(title: title, url: lines[1].trimmingCharacters(in: .whitespaces), snippet: lines.count > 2 ? lines[2...].joined(separator: " ") : "")
        }
    }
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case user, assistant, system }
    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
    var attachments: [Attachment] = []
    var sources: [Source] = []
    var info: String = ""
    var toolCalls: [ToolCall] = []
    var reasoning: String = ""
    /// 重新生成前的旧回答（当前回答是最新一个）
    var versions: [String] = []
    var translation: String = ""
    var hidden = false
    /// 本条回复的思考用时（秒）
    var thinkSecs: Double = 0
    /// 多方协作对话里这条回复是谁说的，如 "Kimi(1)"（普通对话为空）
    var speaker: String = ""

    init(role: Role, text: String, attachments: [Attachment] = []) {
        self.role = role; self.text = text; self.attachments = attachments
    }

    enum CodingKeys: String, CodingKey { case id, role, text, date, attachments, sources, info, toolCalls, reasoning, versions, translation, hidden, thinkSecs, speaker }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        date = c.get(.date, Date()); attachments = c.get(.attachments, []); sources = c.get(.sources, [])
        info = c.get(.info, ""); toolCalls = c.get(.toolCalls, []); reasoning = c.get(.reasoning, "")
        versions = c.get(.versions, []); translation = c.get(.translation, ""); hidden = c.get(.hidden, false)
        thinkSecs = c.get(.thinkSecs, 0); speaker = c.get(.speaker, "")
    }
}

/// 多方协作对话里的一位参与者（同一个模型可以有多个席位，如 Kimi(1)、Kimi(2)）
struct Seat: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var providerID: UUID
    var model: String
    /// 用户自己写的角色设定（可空）
    var persona = ""
}

struct Conversation: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = "新对话"
    var messages: [ChatMessage] = []
    var updated = Date()
    var pinned = false
    var tag = ""
    /// 模型用 update_plan 维护的任务清单
    var plan: [PlanItem] = []
    /// 所属项目
    var projectID: UUID?
    var unread = false
    /// 非空 = 多方协作对话
    var seats: [Seat] = []
    /// 每位参与者发言几轮（有限，讨论到点就结束）
    var collabRounds = 2
    /// 结束时由最后一位参与者收尾总结
    var collabSummary = true
    /// 云端 Agent 的对话（和本地对话分开列出）
    var cloud = false
    /// 云端对话用哪个 agent：cc（Claude Code，经 SSH）或 hermes（API）
    var agent = ""
    /// Claude Code 的会话 id，下一轮用 --resume 接着聊
    var ccSession = ""
    /// 分支聊天：从某条消息里的彩色标签点进去的子对话，仍归属上级对话
    var parent: UUID?
    var branches: [String: UUID] = [:]
    /// 下一轮用 --fork-session，从上级的 Claude Code 会话分叉出新会话
    var fork = false
    /// Lunos：agent 主动找你的 iMessage 风格对话（只有它用这个页面，其余云端对话是普通聊天页）
    var lunos = false

    init() {}
    enum CodingKeys: String, CodingKey { case id, title, messages, updated, pinned, tag, plan, projectID, unread, seats, collabRounds, collabSummary, cloud, agent, ccSession, parent, branches, fork, lunos }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); title = c.get(.title, "新对话"); messages = c.get(.messages, [])
        updated = c.get(.updated, Date()); pinned = c.get(.pinned, false); tag = c.get(.tag, ""); plan = c.get(.plan, []); projectID = try? c.decodeIfPresent(UUID.self, forKey: .projectID); unread = c.get(.unread, false)
        seats = c.get(.seats, []); collabRounds = c.get(.collabRounds, 2); collabSummary = c.get(.collabSummary, true); cloud = c.get(.cloud, false); agent = c.get(.agent, ""); ccSession = c.get(.ccSession, ""); lunos = c.get(.lunos, false)
        parent = try? c.decodeIfPresent(UUID.self, forKey: .parent); branches = c.get(.branches, [:]); fork = c.get(.fork, false)
    }
}

struct SearchConfig: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case duckduckgo, tavily, searxng
        var title: String {
            switch self {
            case .duckduckgo: return "DuckDuckGo（免 Key）"
            case .tavily: return "Tavily"
            case .searxng: return "SearXNG（自建）"
            }
        }
    }
    var kind: Kind = .duckduckgo
    var apiKey: String = ""
    var baseURL: String = ""
}

// MARK: 偏好设置

struct Injection: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var text: String = ""
    var enabled = true
}

struct RegexRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var pattern: String = ""
    var replacement: String = ""
    /// true：替换用户发送的内容；false：替换显示的助手回复
    var onUser = true
    var enabled = true
}

struct Skill: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var summary: String = ""
    var content: String = ""
    var enabled = true
    /// 图标：gh:用户名（GitHub 头像）/ domain:域名（网站图标）/ sf:系统符号
    var icon: String = ""
    /// 来源地址（GitHub 等）
    var source: String = ""
    /// 适用的模型关键词，逗号分隔；为空表示所有模型
    var models: String = ""
    /// 技能附带的参考文件（文件名 → 文本）
    var files: [String: String] = [:]
    var builtin = false

    init() {}
    enum CodingKeys: String, CodingKey { case id, name, summary, content, enabled, icon, source, models, files }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); name = c.get(.name, ""); summary = c.get(.summary, ""); content = c.get(.content, "")
        enabled = c.get(.enabled, true); icon = c.get(.icon, ""); source = c.get(.source, ""); models = c.get(.models, "")
        files = c.get(.files, [:])
    }

    /// 当前模型是否适用
    func fits(model: String) -> Bool {
        let ks = models.split(whereSeparator: { ",，、 \n".contains($0) }).map { $0.lowercased() }
        return ks.isEmpty || ks.contains { model.lowercased().contains($0) }
    }
}

struct CloudConfig: Codable, Hashable {
    var webdavURL = ""
    var webdavUser = ""
    var webdavPass = ""
    var s3Endpoint = ""      // 如 https://s3.us-east-1.amazonaws.com 或 https://xxx.r2.cloudflarestorage.com
    var s3Region = "us-east-1"
    var s3Bucket = ""
    var s3Key = ""
    var s3Secret = ""
    var s3PathStyle = true
}

struct Prefs: Codable, Equatable {
    var colorScheme = 0          // 0 跟随系统 1 浅色 2 深色
    var fontSize = 17.0
    var haptics = true
    var showInfo = true
    var autoTitle = true
    var renderMarkdown = true
    var quickPhrases: [String] = []
    var injections: [Injection] = []
    var regexes: [RegexRule] = []
    var memories: [String] = []
    var skills: [Skill] = []
    var ttsCloud = false
    var ttsProviderID: UUID?
    var ttsModel = "tts-1"
    var ttsVoice = "alloy"
    var cloud = CloudConfig()
    var apiServerPort = 8080
    // 手机能力工具开关
    var toolCalendar = true
    var toolReminders = true
    var toolLocation = true
    var toolClipboard = true
    var toolDevice = true
    var toolNotify = true
    var toolBrowser = true
    var toolPhotos = true
    var toolNLP = true
    var toolHealth = true
    var toolBluetooth = true
    var toolNFC = true
    var toolHome = true
    var toolSchedule = true
    var asrCloud = false
    var asrProviderID: UUID?
    var asrModel = "whisper-1"
    var asrOffline = false
    /// 思考强度：0 自动 1 关闭 2 低 3 中 4 高
    var reasoning = 0
    var disabledTools: [String] = []
    var launchBrowserWarm = true
    /// 敏感工具（命令、写日历等）执行前先询问
    var askBeforeRun = true
    /// 每次只带最近 N 条消息给模型（0 = 全部）
    var contextCount = 0
    /// 收藏的模型（服务商 id|模型名）
    var favModels: [String] = []
    /// 回答里的词条划线（点开看 AI 分析）
    var entityLinks = true
    /// 每条消息自动联网搜索（太短的消息会跳过）
    var autoSearch = true
    /// 允许模型输出画板（HTML / 3D）
    var canvasOutput = true
    /// 单次回答里最多连续调用几轮工具
    var maxRounds = 50
    var workflows: [Workflow] = Workflow.seeds
    var scheduled: [ScheduledTask] = []
    var projects: [Project] = []
    /// 被关掉的内置技能（按名称）
    var disabledBuiltin: [String] = []
    /// 按问题只带相关工具（省 token、少乱调用）
    var smartTools = true

    init() {}
    enum CodingKeys: String, CodingKey {
        case smartTools, disabledBuiltin, projects, maxRounds, workflows, scheduled, favModels, autoSearch, entityLinks, canvasOutput, colorScheme, fontSize, haptics, showInfo, autoTitle, renderMarkdown, quickPhrases, injections, regexes, memories, skills
        case ttsCloud, ttsProviderID, ttsModel, ttsVoice, cloud, apiServerPort
        case toolCalendar, toolReminders, toolLocation, toolClipboard, toolDevice, toolNotify, toolBrowser, toolPhotos, toolNLP
        case toolHealth, toolBluetooth, toolNFC, toolHome, toolSchedule, asrCloud, asrProviderID, asrModel, asrOffline
        case reasoning, disabledTools, launchBrowserWarm, askBeforeRun, contextCount
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        colorScheme = c.get(.colorScheme, 0); fontSize = c.get(.fontSize, 17.0); haptics = c.get(.haptics, true)
        showInfo = c.get(.showInfo, true); autoTitle = c.get(.autoTitle, true); renderMarkdown = c.get(.renderMarkdown, true)
        quickPhrases = c.get(.quickPhrases, []); injections = c.get(.injections, []); regexes = c.get(.regexes, [])
        memories = c.get(.memories, []); skills = c.get(.skills, [])
        ttsCloud = c.get(.ttsCloud, false); ttsProviderID = try? c.decodeIfPresent(UUID.self, forKey: .ttsProviderID)
        ttsModel = c.get(.ttsModel, "tts-1"); ttsVoice = c.get(.ttsVoice, "alloy"); cloud = c.get(.cloud, CloudConfig())
        apiServerPort = c.get(.apiServerPort, 8080)
        toolCalendar = c.get(.toolCalendar, true); toolReminders = c.get(.toolReminders, true); toolLocation = c.get(.toolLocation, true)
        toolClipboard = c.get(.toolClipboard, true); toolDevice = c.get(.toolDevice, true); toolNotify = c.get(.toolNotify, true)
        toolBrowser = c.get(.toolBrowser, true); toolPhotos = c.get(.toolPhotos, true); toolNLP = c.get(.toolNLP, true)
        toolHealth = c.get(.toolHealth, true); toolBluetooth = c.get(.toolBluetooth, true); toolNFC = c.get(.toolNFC, true)
        toolHome = c.get(.toolHome, true); toolSchedule = c.get(.toolSchedule, true)
        asrCloud = c.get(.asrCloud, false); asrProviderID = try? c.decodeIfPresent(UUID.self, forKey: .asrProviderID)
        asrModel = c.get(.asrModel, "whisper-1"); asrOffline = c.get(.asrOffline, false)
        reasoning = c.get(.reasoning, 0); disabledTools = c.get(.disabledTools, []); launchBrowserWarm = c.get(.launchBrowserWarm, true); askBeforeRun = c.get(.askBeforeRun, true); contextCount = c.get(.contextCount, 0)
        favModels = c.get(.favModels, []); entityLinks = c.get(.entityLinks, true); autoSearch = c.get(.autoSearch, true); canvasOutput = c.get(.canvasOutput, true)
        maxRounds = { let v = c.get(.maxRounds, 50); return v == 12 ? 50 : min(max(v, 2), 50) }(); workflows = c.get(.workflows, Workflow.seeds); scheduled = c.get(.scheduled, []); projects = c.get(.projects, []); disabledBuiltin = c.get(.disabledBuiltin, []); smartTools = c.get(.smartTools, true)
    }
}

import Foundation

struct Provider: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var baseURL: String = ""
    var apiKey: String = ""
    var models: [String] = []
}

struct Preset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var prompt: String = ""
}

struct Attachment: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case image, file }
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

    enum CodingKeys: String, CodingKey { case id, role, text, date, attachments, sources, info, toolCalls }
}

extension ChatMessage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
        info = try c.decodeIfPresent(String.self, forKey: .info) ?? ""
        toolCalls = try c.decodeIfPresent([ToolCall].self, forKey: .toolCalls) ?? []
    }
}

struct Conversation: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = "新对话"
    var messages: [ChatMessage] = []
    var updated = Date()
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

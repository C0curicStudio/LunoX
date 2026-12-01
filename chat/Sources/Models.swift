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

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case user, assistant, system }
    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
}

struct Conversation: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = "新对话"
    var messages: [ChatMessage] = []
    var updated = Date()
}

import Foundation

struct Bookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var added = Date()
}

struct HistoryItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var visited = Date()
}

struct SavedTab: Codable {
    var id: UUID
    var url: String
    var title: String
    var desktop = false
}

struct BrowserPrefs: Codable, Equatable {
    var engineID = "google"
    var homepage = ""
    var desktopDefault = false
    var blockTrackers = false
    var blockPopups = true
    var restoreTabs = true
    var saveHistory = true
    var showAIButton = true
    var floatBall = true
    /// 环境伪装：默认地区（空 = 关闭）和按网站单独设置的地区
    var region = ""
    var siteRegions: [String: String] = [:]

    init() {}
    enum CodingKeys: String, CodingKey { case engineID, homepage, desktopDefault, blockTrackers, blockPopups, restoreTabs, saveHistory, showAIButton, floatBall, region, siteRegions }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        engineID = c.get(.engineID, "google"); homepage = c.get(.homepage, ""); desktopDefault = c.get(.desktopDefault, false)
        blockTrackers = c.get(.blockTrackers, false); blockPopups = c.get(.blockPopups, true); restoreTabs = c.get(.restoreTabs, true)
        saveHistory = c.get(.saveHistory, true); showAIButton = c.get(.showAIButton, true); floatBall = c.get(.floatBall, true)
        region = c.get(.region, ""); siteRegions = c.get(.siteRegions, [:])
    }
}

struct SearchEngine: Identifiable, Hashable {
    let id: String
    let name: String
    let template: String   // %s 为关键词

    static let all: [SearchEngine] = [
        .init(id: "google", name: "Google", template: "https://www.google.com/search?q=%s"),
        .init(id: "bing", name: "Bing", template: "https://www.bing.com/search?q=%s"),
        .init(id: "baidu", name: "百度", template: "https://www.baidu.com/s?wd=%s"),
        .init(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s"),
        .init(id: "yandex", name: "Yandex", template: "https://yandex.com/search/?text=%s"),
        .init(id: "sogou", name: "搜狗", template: "https://www.sogou.com/web?query=%s"),
    ]
}

enum URLResolver {
    /// 输入框内容 → 要加载的地址（纯本地判断，不联网）。
    static func resolve(_ raw: String, engine: SearchEngine) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "file", "about", "data"].contains(scheme) { return u }
        if !s.contains(" "), looksLikeHost(s), let u = URL(string: "https://" + s) { return u }
        let q = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#"))) ?? s
        return URL(string: engine.template.replacingOccurrences(of: "%s", with: q))
    }

    static func looksLikeHost(_ s: String) -> Bool {
        let host = s.split(separator: "/").first.map(String.init) ?? s
        let hostOnly = host.split(separator: ":").first.map(String.init) ?? host
        if hostOnly == "localhost" { return true }
        if hostOnly.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil { return true }
        return hostOnly.range(of: #"^([a-zA-Z0-9\-]+\.)+[a-zA-Z]{2,}$"#, options: .regularExpression) != nil
    }

    static func displayHost(_ url: URL?) -> String {
        guard let url else { return "" }
        if url.scheme == "about" { return "" }
        let h = url.host ?? url.absoluteString
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}

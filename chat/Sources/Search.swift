import Foundation

enum SearchService {
    struct SearchError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func search(_ query: String, config: SearchConfig, limit: Int = 6) async throws -> [Source] {
        let results: [Source]
        switch config.kind {
        case .duckduckgo: results = try await duckduckgo(query)
        case .tavily: results = try await tavily(query, key: config.apiKey, limit: limit)
        case .searxng: results = try await searxng(query, base: config.baseURL)
        }
        return Array(results.prefix(limit))
    }

    static func prompt(_ sources: [Source]) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var s = "以下是联网搜索结果（今天是 \(f.string(from: Date()))）。回答时优先参考这些内容，在引用处用 [编号] 标注来源；如果结果与问题无关就忽略它们。\n"
        for (i, r) in sources.enumerated() {
            s += "\n[\(i + 1)] \(r.title)\n\(r.url)\n\(r.snippet)\n"
        }
        return s
    }

    // MARK: DuckDuckGo（解析 HTML 版页面）

    private static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static func duckduckgo(_ q: String) async throws -> [Source] {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")!
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let html = String(decoding: data, as: UTF8.self)

        let titleRe = try NSRegularExpression(pattern: #"<a[^>]*class="result__a"[^>]*href="([^"]*)"[^>]*>(.*?)</a>"#, options: [.dotMatchesLineSeparators])
        let snipRe = try NSRegularExpression(pattern: #"<a[^>]*class="result__snippet"[^>]*>(.*?)</a>"#, options: [.dotMatchesLineSeparators])
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        let titles = titleRe.matches(in: html, range: full)
        let snips = snipRe.matches(in: html, range: full)
        var out: [Source] = []
        for (i, m) in titles.enumerated() {
            let href = ns.substring(with: m.range(at: 1))
            let title = clean(ns.substring(with: m.range(at: 2)))
            let snippet = i < snips.count ? clean(ns.substring(with: snips[i].range(at: 1))) : ""
            guard let url = resolve(href), !title.isEmpty else { continue }
            out.append(Source(title: title, url: url, snippet: snippet))
        }
        if out.isEmpty { throw SearchError(message: "DuckDuckGo 没有返回结果（可能当前网络无法访问）") }
        return out
    }

    private static func resolve(_ href: String) -> String? {
        let h = href.replacingOccurrences(of: "&amp;", with: "&")
        let full = h.hasPrefix("//") ? "https:" + h : h
        if let c = URLComponents(string: full), let u = c.queryItems?.first(where: { $0.name == "uddg" })?.value { return u }
        return full.hasPrefix("http") ? full : nil
    }

    private static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let map = ["&amp;": "&", "&quot;": "\"", "&#x27;": "'", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tavily

    private static func tavily(_ q: String, key: String, limit: Int) async throws -> [Source] {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { throw SearchError(message: "请先在设置里填写 Tavily API Key") }
        var req = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": q, "max_results": limit])
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SearchError(message: "Tavily HTTP \(http.statusCode)")
        }
        return try parseResults(data)
    }

    // MARK: SearXNG

    private static func searxng(_ q: String, base: String) async throws -> [Source] {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard var comps = URLComponents(string: b + "/search"), !b.isEmpty else { throw SearchError(message: "请先在设置里填写 SearXNG 地址") }
        comps.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "format", value: "json")]
        guard let url = comps.url else { throw SearchError(message: "SearXNG 地址无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SearchError(message: "SearXNG HTTP \(http.statusCode)（需在实例里开启 json 格式）")
        }
        return try parseResults(data)
    }

    private static func parseResults(_ data: Data) throws -> [Source] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["results"] as? [[String: Any]] else { throw SearchError(message: "搜索返回格式无法识别") }
        return arr.compactMap { r in
            guard let url = r["url"] as? String else { return nil }
            let title = (r["title"] as? String) ?? url
            let snippet = (r["content"] as? String) ?? ""
            return Source(title: title, url: url, snippet: String(snippet.prefix(400)))
        }
    }
}

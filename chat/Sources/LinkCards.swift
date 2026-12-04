import SwiftUI

// 回复里的网址 → 链接卡片（标题、摘要、封面图），点开用内置浏览器。

struct LinkMeta {
    var url: String
    var title: String
    var desc: String
    var image: String?
    var host: String
}

enum LinkFetcher {
    private final class Box { let m: LinkMeta?; init(_ m: LinkMeta?) { self.m = m } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 80; return c }()

    private static let imageExt = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "glb", "gltf", "usdz"]

    /// 从文本里取最多 n 个网址（去重，跳过图片直链）。
    static func urls(in text: String, max n: Int = 3) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s)\\]>\"'<，。；]+") else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var u = ns.substring(with: m.range)
            while let l = u.last, ".,;:!?*_`".contains(l) { u.removeLast() }
            let ext = (URL(string: u)?.pathExtension ?? "").lowercased()
            if imageExt.contains(ext) { continue }
            if !out.contains(u) { out.append(u) }
            if out.count >= n { break }
        }
        return out
    }

    /// 3D 模型直链（.glb / .gltf）
    static func modelURLs(in text: String, max n: Int = 2) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s)\\]>\"'<]+\\.(?:glb|gltf)(?:\\?[^\\s)\\]>\"'<]*)?", options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let u = ns.substring(with: m.range)
            if !out.contains(u) { out.append(u) }
            if out.count >= n { break }
        }
        return out
    }

    static func meta(_ url: String) async -> LinkMeta? {
        if let c = cache.object(forKey: url as NSString) { return c.m }
        let m = await fetch(url)
        cache.setObject(Box(m), forKey: url as NSString)
        return m
    }

    private static func fetch(_ s: String) async -> LinkMeta? {
        guard let u = URL(string: s), let host = u.host else { return nil }
        var req = URLRequest(url: u)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let html = String(decoding: data.prefix(300_000), as: UTF8.self)
        let title = meta(html, "og:title") ?? meta(html, "twitter:title") ?? tag(html, "title") ?? host
        let desc = meta(html, "og:description") ?? meta(html, "description") ?? meta(html, "twitter:description") ?? ""
        var image = meta(html, "og:image") ?? meta(html, "twitter:image")
        if let i = image, let abs = URL(string: i, relativeTo: u)?.absoluteString { image = abs }
        return LinkMeta(url: s, title: decode(title), desc: decode(desc), image: image, host: host)
    }

    private static func first(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1,
              m.range(at: 1).location != NSNotFound else { return nil }
        let v = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func meta(_ html: String, _ key: String) -> String? {
        let k = NSRegularExpression.escapedPattern(for: key)
        return first("<meta[^>]+(?:property|name)=[\"']\(k)[\"'][^>]*content=[\"']([^\"']*)[\"']", in: html)
            ?? first("<meta[^>]+content=[\"']([^\"']*)[\"'][^>]*(?:property|name)=[\"']\(k)[\"']", in: html)
    }

    private static func tag(_ html: String, _ name: String) -> String? {
        first("<\(name)[^>]*>([^<]*)</\(name)>", in: html)
    }

    private static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
    }
}

struct LinkCards: View {
    @Environment(AppStore.self) private var store
    let urls: [String]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(urls, id: \.self) { u in LinkCard(url: u) }
        }
    }
}

struct LinkCard: View {
    @Environment(AppStore.self) private var store
    let url: String
    @State private var meta: LinkMeta?
    @State private var done = false

    var body: some View {
        Group {
            if let m = meta {
                Button {
                    Haptic.tap()
                    store.browserStore?.open(m.url, newTab: true)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true }
                } label: {
                    HStack(spacing: 12) {
                        if let img = m.image, let u = URL(string: img) {
                            AsyncImage(url: u) { ph in
                                if let i = ph.image { i.resizable().scaledToFill() } else { Theme.hairline.opacity(0.5) }
                            }
                            .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            Image(systemName: "globe").font(.system(size: 22)).foregroundStyle(Theme.secondary)
                                .frame(width: 64, height: 64)
                                .background(Theme.hairline.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                            if !m.desc.isEmpty { Text(m.desc).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2) }
                            Text(m.host).font(.system(size: 11)).foregroundStyle(Theme.accent).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 0.8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .transition(.opacity)
            }
        }
        .task {
            guard !done else { return }
            done = true
            let m = await LinkFetcher.meta(url)
            withAnimation(.snappy) { meta = m }
        }
    }
}

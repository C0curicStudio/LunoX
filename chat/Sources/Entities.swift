import SwiftUI
import NaturalLanguage

// 词条划线：回答里的 [[名称]] 画成点状下划线，点开是 AI 单独做的分析（配维基百科图片和摘要）。

struct EntityRef: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let context: String
}

enum Entity {
    static let scheme = "lunoentity"

    /// 把 [[名称]] 换成可点击的链接。
    static func link(_ s: String) -> String {
        guard s.contains("[["), let re = try? NSRegularExpression(pattern: "\\[\\[([^\\[\\]\\n]{1,40})\\]\\]") else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            var c = URLComponents(string: "\(scheme)://e")!
            c.queryItems = [URLQueryItem(name: "n", value: name)]
            out += "[\(name)](\(c.string ?? ""))"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static let cache = NSCache<NSString, NSString>()

    /// 在设备上识别人名 / 地名 / 机构名，给每个名称的首次出现加上 [[ ]]（不消耗任何 token）。
    static func annotate(_ text: String, max: Int = 8) -> String {
        if let c = cache.object(forKey: text as NSString) { return c as String }
        let parts = text.components(separatedBy: "```")
        var seen = Set<String>(), total = 0
        var out: [String] = []
        for (i, seg) in parts.enumerated() {
            if i % 2 == 1 || total >= max { out.append(seg); continue }
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = seg
            var hits: [Range<String.Index>] = []
            tagger.enumerateTags(in: seg.startIndex..<seg.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]) { tag, r in
                guard let tag, [.personalName, .placeName, .organizationName].contains(tag) else { return true }
                let name = String(seg[r])
                guard name.count >= 2, name.count <= 20, !seen.contains(name), total + hits.count < max else { return true }
                if r.lowerBound > seg.startIndex {
                    let prev = seg[seg.index(before: r.lowerBound)]
                    if "[`(/".contains(prev) { return true }
                }
                let lineStart = seg[..<r.lowerBound].lastIndex(of: "\n").map { seg.index(after: $0) } ?? seg.startIndex
                if seg[lineStart...].hasPrefix("#") { return true }
                if seg[r.upperBound...].hasPrefix("](") || seg[r.upperBound...].hasPrefix("`") { return true }
                seen.insert(name); hits.append(r)
                return true
            }
            var t = seg
            for r in hits.reversed() { t.replaceSubrange(r, with: "[[" + seg[r] + "]]") }
            total += hits.count
            out.append(t)
        }
        let res = out.joined(separator: "```")
        cache.setObject(res as NSString, forKey: text as NSString)
        return res
    }

    static func name(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "n" }?.value
    }

    /// 取名称出现处前后的一小段话，作为分析的语境。
    static func context(in text: String, name: String) -> String {
        let plain = text.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
        guard let r = plain.range(of: name) else { return String(plain.prefix(160)) }
        let lo = plain.index(r.lowerBound, offsetBy: -90, limitedBy: plain.startIndex) ?? plain.startIndex
        let hi = plain.index(r.upperBound, offsetBy: 90, limitedBy: plain.endIndex) ?? plain.endIndex
        return String(plain[lo..<hi])
    }
}

// MARK: 维基百科

struct WikiInfo {
    var title: String
    var extract: String
    var images: [URL]
    var page: URL?
}

enum Wiki {
    private static func get(_ s: String) async -> [String: Any]? {
        guard let u = URL(string: s) else { return nil }
        var r = URLRequest(url: u); r.timeoutInterval = 8
        r.setValue("LunoX/1.0 (iOS app)", forHTTPHeaderField: "User-Agent")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func lookup(_ name: String) async -> WikiInfo? {
        for lang in ["zh", "en"] {
            if let w = await summary(lang, name) { return w }
            if let t = await search(lang, name), let w = await summary(lang, t) { return w }
        }
        return nil
    }

    private static func search(_ lang: String, _ name: String) async -> String? {
        guard let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let o = await get("https://\(lang).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(q)&format=json&srlimit=1"),
              let arr = (o["query"] as? [String: Any])?["search"] as? [[String: Any]] else { return nil }
        return arr.first?["title"] as? String
    }

    private static func summary(_ lang: String, _ title: String) async -> WikiInfo? {
        guard let enc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let o = await get("https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(enc)?redirect=true"),
              (o["type"] as? String) != "disambiguation", let extract = o["extract"] as? String, !extract.isEmpty else { return nil }
        var imgs: [URL] = []
        func add(_ s: String?) {
            guard var s, !s.lowercased().hasSuffix(".svg") else { return }
            if s.hasPrefix("//") { s = "https:" + s }
            if let u = URL(string: s), !imgs.contains(u) { imgs.append(u) }
        }
        add((o["originalimage"] as? [String: Any])?["source"] as? String)
        add((o["thumbnail"] as? [String: Any])?["source"] as? String)
        if let m = await get("https://\(lang).wikipedia.org/api/rest_v1/page/media-list/\(enc)"), let items = m["items"] as? [[String: Any]] {
            for it in items where (it["type"] as? String) == "image" && imgs.count < 6 {
                if let set = it["srcset"] as? [[String: Any]], let src = (set.last ?? set.first)?["src"] as? String { add(src) }
            }
        }
        let page = ((o["content_urls"] as? [String: Any])?["mobile"] as? [String: Any])?["page"] as? String
        return WikiInfo(title: (o["title"] as? String) ?? title, extract: extract, images: imgs, page: page.flatMap(URL.init))
    }
}

// MARK: 词条页

struct EntitySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let ref: EntityRef
    @State private var wiki: WikiInfo?
    @State private var text = ""
    @State private var loading = true
    @State private var sources: [Source] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let w = wiki, !w.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(w.images, id: \.self) { u in
                                AsyncImage(url: u) { ph in
                                    if let i = ph.image { i.resizable().scaledToFill() } else { Theme.userBubble }
                                }
                                .frame(width: w.images.count == 1 ? 340 : 250, height: 250).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 16)
                } else { Spacer().frame(height: 44) }
                VStack(alignment: .leading, spacing: 12) {
                    Text(wiki?.title ?? ref.name).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.text)
                    if text.isEmpty, loading { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
                    if !text.isEmpty { MarkdownView(text: text, live: loading) }
                    else if !loading, let w = wiki { Text(w.extract).font(.system(size: 16)).foregroundStyle(Theme.text) }
                    if !sources.isEmpty || wiki?.page != nil {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                if let p = wiki?.page { chip("维基百科", p) }
                                ForEach(sources) { s in if let u = URL(string: s.url) { chip(u.host ?? s.title, u) } }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 30)
            }
        }
        .background(Theme.bg)
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 40, height: 40).glass(Circle(), interactive: true)
            }.buttonStyle(.plain).padding(14)
        }
        .task { await load() }
    }

    private func chip(_ t: String, _ u: URL) -> some View {
        Button {
            dismiss()
            store.browserStore?.open(u.absoluteString, newTab: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { store.showBrowser = true } }
        } label: {
            Text(t).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 28).background(Theme.userBubble, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func load() async {
        wiki = await Wiki.lookup(ref.name)
        guard let p = store.provider, let m = store.effectiveModel, store.localModel == nil else {
            loading = false
            if wiki == nil { text = "没有可用的模型，也没找到公开资料。" }
            return
        }
        let found = (try? await SearchService.search(ref.name, config: store.searchConfig, limit: 4)) ?? []
        sources = found
        var user = "词条：\(ref.name)\n出现的语境：\(ref.context)"
        if let w = wiki { user += "\n\n维基百科摘要：\(w.extract)" }
        if !found.isEmpty { user += "\n\n" + SearchService.prompt(found) }
        let sys = "你是 LunoX 的词条分析助手。用户点开了回答里的一个词条，请结合它出现的语境，用简洁的中文 Markdown 做独立分析：先用一两句话说清它是什么，再用 2～3 个加粗小标题展开（例如背景、与当前话题的关系、值得注意的点），全文 300 字以内。资料没有支持的内容要说明不确定，不要编造，也不要写引用编号。"
        do {
            let stream = ChatAPI.stream(provider: p, model: m, system: sys, messages: [ChatMessage(role: .user, text: user)],
                                        params: GenParams(reasoning: ModelCatalog.shared.effective(1, p, m)), usage: UsageTag(kind: "词条分析"))
            for try await ev in stream { if case .text(let t) = ev { text += t } }
        } catch {
            if text.isEmpty { text = "分析失败：\(error.localizedDescription)" }
        }
        loading = false
    }
}

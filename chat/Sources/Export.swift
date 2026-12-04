import SwiftUI
import UIKit
import CoreText

// 导出对话：Markdown / 纯文本 / 网页 / JSON / PDF / ZIP 压缩包（含图片和附件）。

enum ExportFormat: String, CaseIterable, Identifiable {
    case md, txt, html, json, pdf, zip
    var id: String { rawValue }
    var title: String {
        switch self {
        case .md: return "Markdown"
        case .txt: return "纯文本"
        case .html: return "网页"
        case .json: return "JSON"
        case .pdf: return "PDF"
        case .zip: return "压缩包"
        }
    }
    var sub: String {
        switch self {
        case .md: return ".md · 保留标题、代码块和表格"
        case .txt: return ".txt · 只有文字"
        case .html: return ".html · 排好版的网页，浏览器直接打开"
        case .json: return ".json · 完整数据，方便程序处理"
        case .pdf: return ".pdf · 方便打印和分享"
        case .zip: return ".zip · Markdown + JSON + 图片和文件附件"
        }
    }
    var icon: String {
        switch self {
        case .md: return "doc.text"
        case .txt: return "text.alignleft"
        case .html: return "safari"
        case .json: return "curlybraces"
        case .pdf: return "doc.richtext"
        case .zip: return "doc.zipper"
        }
    }
}

enum Exporter {
    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n")
        let t = s.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String((t.isEmpty ? "对话" : t).prefix(40))
    }

    private static func visible(_ c: Conversation) -> [ChatMessage] {
        c.messages.filter { !$0.hidden && $0.role != .system && (!$0.text.isEmpty || !$0.attachments.isEmpty || !$0.toolCalls.isEmpty) }
    }

    private static func body(_ m: ChatMessage) -> String { ThinkSplit.split(m.text).body }

    // MARK: 文本类

    static func markdown(_ c: Conversation, imagePath: ((Attachment, Int) -> String?)? = nil) -> String {
        var out = "# \(c.title)\n\n"
        var n = 0
        for m in visible(c) {
            out += m.role == .user ? "## 我\n\n" : "## 助手\n\n"
            for a in m.attachments {
                if a.kind == .image {
                    n += 1
                    if let p = imagePath?(a, n) { out += "![\(a.name)](\(p))\n\n" } else { out += "[图片：\(a.name)]\n\n" }
                } else {
                    out += "[文件：\(a.name)]\n\n"
                }
            }
            for t in m.toolCalls { out += "> 🔧 \(t.name)\n\n" }
            let b = body(m)
            if !b.isEmpty { out += b + "\n\n" }
            for s in m.sources { out += "- [\(s.title)](\(s.url))\n" }
            if !m.sources.isEmpty { out += "\n" }
        }
        return out
    }

    static func plain(_ c: Conversation) -> String {
        var out = "\(c.title)\n\n"
        for m in visible(c) {
            let b = body(m)
            if b.isEmpty { continue }
            out += (m.role == .user ? "我：" : "助手：") + b + "\n\n"
        }
        return out
    }

    static func json(_ c: Conversation) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(c)) ?? Data()
    }

    // MARK: HTML

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inline(_ s: String) -> String {
        var t = esc(s)
        let rules: [(String, String)] = [
            ("`([^`]+)`", "<code>$1</code>"),
            ("\\*\\*([^*]+)\\*\\*", "<strong>$1</strong>"),
            ("(?<![*\\w])\\*([^*\\n]+)\\*(?![*\\w])", "<em>$1</em>"),
            ("\\[([^\\]]+)\\]\\((https?://[^)\\s]+)\\)", "<a href=\"$2\">$1</a>"),
        ]
        for (p, r) in rules { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return t
    }

    private static func htmlBody(_ text: String) -> String {
        var out = ""
        for b in MD.parseUncached(text) {
            switch b.kind {
            case .text: out += "<p>" + inline(b.text).replacingOccurrences(of: "\n", with: "<br>") + "</p>\n"
            case .heading(let l): out += "<h\(min(l + 1, 6))>\(inline(b.text))</h\(min(l + 1, 6))>\n"
            case .code: out += "<pre><code>\(esc(b.text))</code></pre>\n"
            case .quote: out += "<blockquote>\(inline(b.text).replacingOccurrences(of: "\n", with: "<br>"))</blockquote>\n"
            case .rule: out += "<hr>\n"
            case .image: out += "<p><img src=\"\(esc(b.text))\" style=\"max-width:100%\"></p>\n"
            case .table:
                out += "<table>\n"
                for (i, r) in b.rows.enumerated() {
                    let tag = i == 0 ? "th" : "td"
                    out += "<tr>" + r.map { "<\(tag)>\(inline($0))</\(tag)>" }.joined() + "</tr>\n"
                }
                out += "</table>\n"
            case .list:
                out += "<ul style=\"list-style:none;padding-left:0\">\n"
                for r in b.rows {
                    let pad = (Int(r[2]) ?? 0) * 20
                    out += "<li style=\"margin-left:\(pad)px\">\(r[0]) \(inline(r[1]))</li>\n"
                }
                out += "</ul>\n"
            }
        }
        return out
    }

    static func html(_ c: Conversation) -> String {
        var rows = ""
        for m in visible(c) {
            let who = m.role == .user ? "我" : "助手"
            rows += "<section class=\"\(m.role == .user ? "u" : "a")\"><div class=\"who\">\(who)</div>\(htmlBody(body(m)))</section>\n"
        }
        return """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(esc(c.title))</title>
        <style>
        body{font:16px/1.7 -apple-system,"PingFang SC",sans-serif;max-width:760px;margin:0 auto;padding:24px 18px;color:#1a1a1c;background:#fff}
        h1{font-size:24px}section{margin:22px 0}.who{font-size:13px;color:#888;margin-bottom:4px}
        section.u{background:#f2f2f6;border-radius:14px;padding:10px 16px}
        pre{background:#f5f5f7;border-radius:10px;padding:12px;overflow:auto;font-size:13px}
        code{font-family:ui-monospace,Menlo,monospace;background:#f0f0f3;border-radius:4px;padding:1px 4px}pre code{background:none;padding:0}
        table{border-collapse:collapse;width:100%;margin:10px 0}th,td{border-bottom:1px solid #e4e4ea;padding:8px 10px;text-align:left}th{background:#f6f6f9}
        blockquote{border-left:3px solid #bbb;margin:8px 0;padding:2px 12px;color:#666}
        @media(prefers-color-scheme:dark){body{background:#121212;color:#eee}section.u{background:#2a2a2e}pre,code,th{background:#26262a}th,td{border-color:#333}}
        </style></head><body><h1>\(esc(c.title))</h1>
        \(rows)</body></html>
        """
    }

    // MARK: PDF

    static func pdf(_ c: Conversation) -> Data {
        let text = plain(c)
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let box = page.insetBy(dx: 44, dy: 52)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        let attr = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 11), .paragraphStyle: para, .foregroundColor: UIColor.black])
        let fs = CTFramesetterCreateWithAttributedString(attr)
        var idx = 0
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            while idx < attr.length {
                ctx.beginPage()
                let cg = ctx.cgContext
                cg.saveGState()
                cg.translateBy(x: 0, y: page.height)
                cg.scaleBy(x: 1, y: -1)
                let path = CGPath(rect: CGRect(x: box.minX, y: page.height - box.maxY, width: box.width, height: box.height), transform: nil)
                let frame = CTFramesetterCreateFrame(fs, CFRange(location: idx, length: 0), path, nil)
                CTFrameDraw(frame, cg)
                let r = CTFrameGetVisibleStringRange(frame)
                idx += max(r.length, 1)
                cg.restoreGState()
            }
            if attr.length == 0 { ctx.beginPage() }
        }
    }

    // MARK: ZIP

    static func zip(_ c: Conversation) -> Data {
        var z = ZipWriter()
        var files: [(String, Data)] = []
        let md = markdown(c) { a, n in
            guard let d = Attachments.imageData(a) else { return nil }
            let name = "images/\(n)-\(safeName((a.name as NSString).deletingPathExtension)).jpg"
            files.append((name, d))
            return name
        }
        z.add("\(safeName(c.title)).md", Data(md.utf8))
        z.add("conversation.json", json(c))
        z.add("conversation.html", Data(html(c).utf8))
        for (n, d) in files { z.add(n, d) }
        var k = 0
        for m in visible(c) {
            for a in m.attachments where a.kind == .file {
                k += 1
                z.add("files/\(k)-\(safeName(a.name))", Data(a.text.utf8))
            }
        }
        return z.finish()
    }

    // MARK: 生成文件

    static func make(_ c: Conversation, _ f: ExportFormat, dir: URL) -> URL? {
        let base = safeName(c.title)
        let url = dir.appendingPathComponent("\(base).\(f.rawValue)")
        let data: Data
        switch f {
        case .md: data = Data(markdown(c).utf8)
        case .txt: data = Data(plain(c).utf8)
        case .html: data = Data(html(c).utf8)
        case .json: data = json(c)
        case .pdf: data = pdf(c)
        case .zip: data = zip(c)
        }
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }
}

/// 最小 ZIP 写入（仅存储，不压缩；UTF-8 文件名）。
struct ZipWriter {
    private var data = Data()
    private var central = Data()
    private var count: UInt16 = 0

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crc(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }

    mutating func add(_ name: String, _ content: Data) {
        let nameData = Data(name.utf8)
        let crc = Self.crc(content)
        let size = UInt32(content.count)
        let offset = UInt32(data.count)
        var local: [UInt8] = []
        local += Self.le32(0x04034b50) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(0) + Self.le16(0x21)
        local += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(nameData.count)) + Self.le16(0)
        data.append(contentsOf: local); data.append(nameData); data.append(content)
        var cen: [UInt8] = []
        cen += Self.le32(0x02014b50) + Self.le16(20) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(0) + Self.le16(0x21)
        cen += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(nameData.count))
        cen += Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le32(0) + Self.le32(offset)
        central.append(contentsOf: cen); central.append(nameData)
        count += 1
    }

    func finish() -> Data {
        var out = data
        let start = UInt32(out.count)
        out.append(central)
        var end: [UInt8] = []
        end += Self.le32(0x06054b50) + Self.le16(0) + Self.le16(0) + Self.le16(count) + Self.le16(count)
        end += Self.le32(UInt32(central.count)) + Self.le32(start) + Self.le16(0)
        out.append(contentsOf: end)
        return out
    }
}

// MARK: 导出面板

struct ExportSheet: View {
    let conv: Conversation
    @Environment(\.dismiss) private var dismiss
    @State private var files: [ExportFormat: URL] = [:]
    @State private var working = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ExportFormat.allCases) { f in
                        if let u = files[f] {
                            ShareLink(item: u) { row(f, ready: true) }
                        } else {
                            row(f, ready: false)
                        }
                    }
                } footer: { Text("选好格式后会弹出系统分享面板，可以存到“文件”、发给别人或用其他 App 打开。") }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("导出对话").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            let c = conv
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let made: [ExportFormat: URL] = await Task.detached(priority: .userInitiated) {
                var m: [ExportFormat: URL] = [:]
                for f in ExportFormat.allCases { if let u = Exporter.make(c, f, dir: dir) { m[f] = u } }
                return m
            }.value
            files = made; working = false
        }
    }

    private func row(_ f: ExportFormat, ready: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: f.icon).font(.system(size: 18)).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.system(size: 16)).foregroundStyle(Theme.text)
                Text(f.sub).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            Spacer()
            if ready { Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.secondary) } else { ProgressView().controlSize(.small) }
        }
        .padding(.vertical, 2)
    }
}

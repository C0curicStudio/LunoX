import Foundation
import UIKit
import PDFKit
import UniformTypeIdentifiers

enum Attachments {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func fileURL(_ a: Attachment) -> URL { dir.appendingPathComponent("\(a.id.uuidString).jpg") }
    static func imageData(_ a: Attachment) -> Data? { try? Data(contentsOf: fileURL(a)) }
    private static let imgCache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 40; return c }()
    static func uiImage(_ a: Attachment) -> UIImage? {
        let k = a.id.uuidString as NSString
        if let i = imgCache.object(forKey: k) { return i }
        guard let i = imageData(a).flatMap({ UIImage(data: $0) }) else { return nil }
        imgCache.setObject(i, forKey: k)
        return i
    }
    static func thumbURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).jpg") }
    static func removeThumb(_ id: String?) { if let id { try? FileManager.default.removeItem(at: thumbURL(id)) } }

    /// 复制一份图片附件（分叉对话时用，避免删除一边影响另一边）。
    static func duplicate(_ a: Attachment) -> Attachment {
        guard a.kind == .image else { return a }
        var n = a; n.id = UUID()
        try? FileManager.default.copyItem(at: fileURL(a), to: fileURL(n))
        return n
    }

    /// 发送前按服务商的图片预算缩小（只缩不放）
    static func resized(_ d: Data, maxSide: Int) -> Data {
        guard let img = UIImage(data: d), max(img.size.width, img.size.height) > CGFloat(maxSide) else { return d }
        return downscale(img, maxSide: CGFloat(maxSide)).jpegData(compressionQuality: 0.8) ?? d
    }

    static func videoURL(_ a: Attachment) -> URL { dir.appendingPathComponent("\(a.id.uuidString).mp4") }
    static func makeVideo(_ data: Data, name: String) -> Attachment? {
        let a = Attachment(kind: .video, name: name)
        do { try data.write(to: videoURL(a)) } catch { return nil }
        return a
    }

    static func remove(_ a: Attachment) { if a.kind == .video { try? FileManager.default.removeItem(at: videoURL(a)); return }; if a.kind == .image { imgCache.removeObject(forKey: a.id.uuidString as NSString); try? FileManager.default.removeItem(at: fileURL(a)) } }

    private static func downscale(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let m = max(img.size.width, img.size.height)
        guard m > maxSide else { return img }
        let r = maxSide / m
        let size = CGSize(width: img.size.width * r, height: img.size.height * r)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    static func makeImage(_ data: Data, name: String) -> Attachment? {
        guard let img = UIImage(data: data),
              let jpg = downscale(img, maxSide: 1600).jpegData(compressionQuality: 0.8) else { return nil }
        let a = Attachment(kind: .image, name: name)
        do { try jpg.write(to: fileURL(a)) } catch { return nil }
        return a
    }

    private static let maxChars = 80_000

    static func makeFile(url: URL) -> Attachment? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)

        if type?.conforms(to: .image) == true { return makeImage(data, name: name) }

        var text: String?
        if type?.conforms(to: .pdf) == true || url.pathExtension.lowercased() == "pdf" {
            text = PDFDocument(data: data)?.string
        } else if let s = String(data: data, encoding: .utf8) {
            text = s
        } else {
            let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            text = String(data: data, encoding: String.Encoding(rawValue: gb))
        }
        guard var t = text, !t.isEmpty else { return nil }
        if t.count > maxChars { t = String(t.prefix(maxChars)) + "\n…（内容过长，已截断）" }
        return Attachment(kind: .file, name: name, text: t)
    }
}

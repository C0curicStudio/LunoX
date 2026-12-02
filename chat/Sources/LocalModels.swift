import Foundation
import UIKit

struct LocalModel: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var fileName: String
    var size: Int64
    var repo: String?
    /// 为空表示使用全局推理参数
    var params: LocalParams?
    /// 为空表示使用模型自带的模板；可填内置模板名（chatml、llama3、gemma…）
    var chatTemplate: String?

    init(name: String, fileName: String, size: Int64, repo: String?) {
        self.name = name; self.fileName = fileName; self.size = size; self.repo = repo
    }
    enum CodingKeys: String, CodingKey { case id, name, fileName, size, repo, params, chatTemplate }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.get(.id, UUID()); name = try c.decode(String.self, forKey: .name); fileName = try c.decode(String.self, forKey: .fileName)
        size = c.get(.size, 0); repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        params = try? c.decodeIfPresent(LocalParams.self, forKey: .params)
        chatTemplate = try? c.decodeIfPresent(String.self, forKey: .chatTemplate)
    }
    var url: URL { LocalFiles.modelsDir.appendingPathComponent(fileName) }
    var quant: String { LocalFiles.quant(fileName) }
}

enum LocalFiles {
    static var modelsDir: URL {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? d.setResourceValues(rv)
        return d
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func sizeString(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    static func quant(_ name: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(IQ\d(?:_[A-Z0-9]+)*|Q\d(?:_[A-Z0-9]+)*|BF16|F16|F32)"#, options: [.caseInsensitive]),
              let m = re.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) else { return "" }
        return (name as NSString).substring(with: m.range).uppercased()
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    static func model(fileName: String, repo: String?) -> LocalModel {
        let url = modelsDir.appendingPathComponent(fileName)
        let base = (fileName as NSString).deletingPathExtension
        return LocalModel(name: base, fileName: fileName, size: fileSize(url), repo: repo)
    }

    /// 从“文件”App 导入（复制到 App 内）。
    static func importFile(_ src: URL) throws -> LocalModel {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let name = src.lastPathComponent
        let dest = modelsDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: src, to: dest)
        return model(fileName: name, repo: nil)
    }

    /// 通过“文件”App 直接拖进 LunoChat 文件夹的 .gguf，自动搬进模型库。
    static func scanDocuments() -> [LocalModel] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil) else { return [] }
        var out: [LocalModel] = []
        for u in items where u.pathExtension.lowercased() == "gguf" {
            let dest = modelsDir.appendingPathComponent(u.lastPathComponent)
            try? fm.removeItem(at: dest)
            if (try? fm.moveItem(at: u, to: dest)) != nil { out.append(model(fileName: u.lastPathComponent, repo: nil)) }
        }
        return out
    }
}

// MARK: Hugging Face

struct HFRepo: Identifiable, Hashable {
    let id: String
    let downloads: Int
    let likes: Int
}

struct HFFile: Identifiable, Hashable {
    let name: String
    let size: Int64
    var id: String { name }
}

enum HF {
    private static func request(_ url: URL, token: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.timeoutInterval = 30
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private static func base(_ endpoint: String) -> String {
        var s = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? "https://huggingface.co" : s
    }

    static func search(_ q: String, endpoint: String, token: String) async throws -> [HFRepo] {
        var c = URLComponents(string: base(endpoint) + "/api/models")!
        var items = [URLQueryItem(name: "filter", value: "gguf"), URLQueryItem(name: "sort", value: "downloads"),
                     URLQueryItem(name: "direction", value: "-1"), URLQueryItem(name: "limit", value: "30")]
        let query = q.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { items.append(URLQueryItem(name: "search", value: query)) }
        c.queryItems = items
        let (data, resp) = try await URLSession.shared.data(for: request(c.url!, token: token))
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw LLMError(message: "Hugging Face 返回 HTTP \(h.statusCode)")
        }
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw LLMError(message: "返回格式无法识别")
        }
        return arr.compactMap { d in
            guard let id = (d["id"] as? String) ?? (d["modelId"] as? String) else { return nil }
            return HFRepo(id: id, downloads: (d["downloads"] as? Int) ?? 0, likes: (d["likes"] as? Int) ?? 0)
        }
    }

    static func files(_ repo: String, endpoint: String, token: String) async throws -> [HFFile] {
        let url = URL(string: base(endpoint) + "/api/models/\(repo)/tree/main")!
        let (data, resp) = try await URLSession.shared.data(for: request(url, token: token))
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw LLMError(message: "获取文件列表失败：HTTP \(h.statusCode)")
        }
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw LLMError(message: "返回格式无法识别")
        }
        var out: [HFFile] = []
        for d in arr {
            guard (d["type"] as? String) == "file", let path = d["path"] as? String,
                  path.lowercased().hasSuffix(".gguf"), !path.contains("/") else { continue }
            let lower = path.lowercased()
            if lower.contains("mmproj") { continue }
            if lower.range(of: #"-\d{5}-of-\d{5}"#, options: .regularExpression) != nil { continue }
            let size = ((d["lfs"] as? [String: Any])?["size"] as? Int64) ?? (d["size"] as? Int64) ?? 0
            out.append(HFFile(name: path, size: size))
        }
        return out.sorted { $0.size < $1.size }
    }

    static func downloadURL(repo: String, file: String, endpoint: String) -> URL? {
        let f = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file
        return URL(string: base(endpoint) + "/\(repo)/resolve/main/\(f)?download=true")
    }
}

// MARK: 下载管理

@MainActor @Observable
final class Downloads: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloads()

    enum State { case running, failed }
    struct Item: Identifiable {
        var id: String
        var repo: String
        var file: String
        var received: Int64 = 0
        var total: Int64 = 0
        var state: State = .running
        var error: String?
        var progress: Double { total > 0 ? Double(received) / Double(total) : 0 }
    }

    var items: [String: Item] = [:]
    @ObservationIgnored var onFinished: ((LocalModel) -> Void)?
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    static func key(_ repo: String, _ file: String) -> String { "\(repo)|\(file)" }

    func start(repo: String, file: String, total: Int64, endpoint: String, token: String) {
        let k = Self.key(repo, file)
        if items[k]?.state == .running { return }
        let task: URLSessionDownloadTask
        if let rd = resumeData[k] {
            task = session.downloadTask(withResumeData: rd)
            resumeData[k] = nil
        } else {
            guard let url = HF.downloadURL(repo: repo, file: file, endpoint: endpoint) else { return }
            var req = URLRequest(url: url)
            let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
            task = session.downloadTask(with: req)
        }
        task.taskDescription = k
        tasks[k] = task
        items[k] = Item(id: k, repo: repo, file: file, total: total)
        task.resume()
        refreshIdleTimer()
    }

    func cancel(_ k: String) {
        tasks[k]?.cancel()
        tasks[k] = nil
        resumeData[k] = nil
        items[k] = nil
        refreshIdleTimer()
    }

    private func refreshIdleTimer() {
        // 下载期间保持亮屏，避免系统挂起下载
        UIApplication.shared.isIdleTimerDisabled = items.values.contains { $0.state == .running }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64,
                                totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        guard let k = t.taskDescription else { return }
        Task { @MainActor in
            self.items[k]?.received = w
            if e > 0 { self.items[k]?.total = e }
        }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let k = t.taskDescription else { return }
        let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let repo = parts[0], file = parts[1]
        if let h = t.response as? HTTPURLResponse, h.statusCode != 200 {
            let msg = (h.statusCode == 401 || h.statusCode == 403) ? "需要登录或同意协议：请在设置里填写 Hugging Face Token" : "下载失败：HTTP \(h.statusCode)"
            Task { @MainActor in self.items[k]?.state = .failed; self.items[k]?.error = msg; self.refreshIdleTimer() }
            return
        }
        let dest = LocalFiles.modelsDir.appendingPathComponent(file)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            let model = LocalFiles.model(fileName: file, repo: repo)
            Task { @MainActor in
                self.items[k] = nil
                self.tasks[k] = nil
                self.onFinished?(model)
                self.refreshIdleTimer()
            }
        } catch {
            Task { @MainActor in self.items[k]?.state = .failed; self.items[k]?.error = error.localizedDescription; self.refreshIdleTimer() }
        }
    }

    nonisolated func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let k = t.taskDescription else { return }
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled, ns.userInfo[NSURLSessionDownloadTaskResumeData] == nil { return }
        let rd = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            if self.items[k] == nil { return }
            if let rd { self.resumeData[k] = rd }
            self.items[k]?.state = .failed
            self.items[k]?.error = error.localizedDescription
            self.refreshIdleTimer()
        }
    }
}

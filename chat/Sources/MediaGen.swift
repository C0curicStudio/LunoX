import Foundation
import AVKit
import SwiftUI

/// 请求上下文（任务局部变量）：当前会话 id、图片预算
enum ReqCtx {
    @TaskLocal static var conv: UUID?
    @TaskLocal static var maxSide: Int = 0
}

/// 图像 / 视频生成：兼容 OpenAI 风格（/images/generations、/videos）、
/// 走对话接口出图的模型（OpenRouter 等，modalities: image）、Gemini 原生出图与 Veo 视频。
enum MediaGen {
    private static func base(_ p: Provider) -> String {
        var b = ChatAPI.trimBase(p.baseURL)
        if b.isEmpty, p.kind == .gemini { b = "https://generativelanguage.googleapis.com" }
        return b
    }

    private static func geminiRoot(_ p: Provider) -> String {
        let b = base(p)
        return b + (b.contains("/v1") ? "" : "/v1beta")
    }

    private static func request(_ url: URL, _ p: Provider, key: String, method: String = "GET", json: [String: Any]? = nil, timeout: TimeInterval = 120) throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method; r.timeoutInterval = timeout
        if p.kind == .gemini { if !key.isEmpty { r.setValue(key, forHTTPHeaderField: "x-goog-api-key") } }
        else if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    private static func send(_ r: URLRequest) async throws -> Data {
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var msg = String(decoding: d.prefix(300), as: UTF8.self)
            if let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                if let e = o["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
                else if let m = o["error"] as? String { msg = m }
                else if let m = o["message"] as? String { msg = m }
            }
            throw LLMError(message: "HTTP \(http.statusCode)：\(msg)")
        }
        return d
    }

    private static func obj(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    private static func decodeImage(_ s: String) async -> Data? {
        if s.hasPrefix("data:"), let c = s.firstIndex(of: ",") { return Data(base64Encoded: String(s[s.index(after: c)...])) }
        if let u = URL(string: s), u.scheme?.hasPrefix("http") == true { return try? await URLSession.shared.data(from: u).0 }
        return nil
    }

    // MARK: 图像

    /// Gemini 原生出图（gemini-*-image 等）
    static func geminiImage(_ p: Provider, prompt: String) async throws -> Data {
        guard !p.imageModel.isEmpty, let url = URL(string: "\(geminiRoot(p))/models/\(p.imageModel):generateContent") else { throw LLMError(message: "请先填写绘图模型") }
        let r = try request(url, p, key: ChatAPI.nextKey(p), method: "POST", json: [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]],
        ], timeout: 180)
        let o = obj(try await send(r))
        let parts = ((o["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        for part in parts {
            let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any]
            if let b = inline?["data"] as? String, let d = Data(base64Encoded: b) { return d }
        }
        throw LLMError(message: "模型没有返回图片" + ((parts.first?["text"] as? String).map { "：" + $0.prefix(80) } ?? ""))
    }

    /// 走对话接口出图（OpenRouter 的 image 模型、部分中转站）
    static func chatImage(_ p: Provider, prompt: String) async throws -> Data {
        guard let url = ChatAPI.endpoint(p.baseURL, "/chat/completions") else { throw LLMError(message: "服务商地址无效") }
        let r = try request(url, p, key: ChatAPI.nextKey(p), method: "POST", json: [
            "model": p.imageModel, "modalities": ["image", "text"],
            "messages": [["role": "user", "content": prompt]],
        ], timeout: 180)
        let o = obj(try await send(r))
        let msg = ((o["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
        if let imgs = msg["images"] as? [[String: Any]] {
            for i in imgs {
                let u = (i["image_url"] as? [String: Any])?["url"] as? String ?? (i["url"] as? String)
                if let u, let d = await decodeImage(u) { return d }
            }
        }
        var text = ""
        if let c = msg["content"] as? String { text = c }
        else if let arr = msg["content"] as? [[String: Any]] {
            for part in arr {
                if let u = (part["image_url"] as? [String: Any])?["url"] as? String, let d = await decodeImage(u) { return d }
                if let t = part["text"] as? String { text += t }
            }
        }
        if let m = text.range(of: "data:image/[a-zA-Z]+;base64,[A-Za-z0-9+/=]+", options: .regularExpression), let d = await decodeImage(String(text[m])) { return d }
        if let m = text.range(of: "https?://[^\\s)\"']+\\.(png|jpg|jpeg|webp)[^\\s)\"']*", options: [.regularExpression, .caseInsensitive]),
           let d = await decodeImage(String(text[m])) { return d }
        throw LLMError(message: "模型没有返回图片")
    }

    // MARK: 视频

    static func video(_ p: Provider, prompt: String, status: @escaping @Sendable (String) -> Void) async throws -> Data {
        guard !p.videoModel.isEmpty else { throw LLMError(message: "请先在服务商设置里填写“视频模型”") }
        return p.kind == .gemini ? try await veo(p, prompt: prompt, status: status) : try await openAIVideo(p, prompt: prompt, status: status)
    }

    private static func isDone(_ s: String) -> Bool { ["completed", "succeeded", "success", "done", "finished"].contains(s.lowercased()) }
    private static func isFailed(_ s: String) -> Bool { ["failed", "error", "cancelled", "canceled", "expired"].contains(s.lowercased()) }

    private static func openAIVideo(_ p: Provider, prompt: String, status: @escaping @Sendable (String) -> Void) async throws -> Data {
        guard let url = ChatAPI.endpoint(p.baseURL, "/videos") else { throw LLMError(message: "服务商地址无效") }
        let key = ChatAPI.nextKey(p)
        let first = obj(try await send(try request(url, p, key: key, method: "POST", json: ["model": p.videoModel, "prompt": prompt], timeout: 60)))
        let inner = first["data"] as? [String: Any] ?? first
        guard let id = (inner["id"] ?? inner["task_id"] ?? first["task_id"]) as? String else { throw LLMError(message: "没有拿到任务编号") }
        status("已提交，排队中…")
        let deadline = Date().addingTimeInterval(20 * 60)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            try Task.checkCancellation()
            guard let su = ChatAPI.endpoint(p.baseURL, "/videos/\(id)") else { break }
            let o0 = obj(try await send(try request(su, p, key: key, timeout: 30)))
            let o = o0["data"] as? [String: Any] ?? o0
            let st = (o["status"] as? String) ?? ""
            if isFailed(st) {
                let m = ((o["error"] as? [String: Any])?["message"] as? String) ?? (o["error"] as? String) ?? (o["fail_reason"] as? String) ?? st
                throw LLMError(message: "视频生成失败：\(m)")
            }
            if isDone(st) {
                if let u = (o["video_url"] ?? o["url"] ?? (o["output"] as? [String: Any])?["url"]) as? String, let uu = URL(string: u) {
                    return try await URLSession.shared.data(from: uu).0
                }
                guard let cu = ChatAPI.endpoint(p.baseURL, "/videos/\(id)/content") else { break }
                let d = try await send(try request(cu, p, key: key, timeout: 300))
                if d.count > 2000 { return d }
                if let u = obj(d)["url"] as? String, let uu = URL(string: u) { return try await URLSession.shared.data(from: uu).0 }
                throw LLMError(message: "没有拿到视频文件")
            }
            if let pr = o["progress"] as? Double { status("生成中 \(Int(pr))%") } else if let pr = o["progress"] as? Int { status("生成中 \(pr)%") } else { status("生成中…") }
        }
        throw LLMError(message: "视频生成超时")
    }

    private static func veo(_ p: Provider, prompt: String, status: @escaping @Sendable (String) -> Void) async throws -> Data {
        let root = geminiRoot(p)
        let key = ChatAPI.nextKey(p)
        guard let url = URL(string: "\(root)/models/\(p.videoModel):predictLongRunning") else { throw LLMError(message: "服务商地址无效") }
        let first = obj(try await send(try request(url, p, key: key, method: "POST", json: ["instances": [["prompt": prompt]]], timeout: 60)))
        guard let name = first["name"] as? String else { throw LLMError(message: "没有拿到任务编号") }
        status("已提交，生成中…")
        let deadline = Date().addingTimeInterval(20 * 60)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 8_000_000_000)
            try Task.checkCancellation()
            guard let ou = URL(string: "\(root)/\(name)") else { break }
            let o = obj(try await send(try request(ou, p, key: key, timeout: 30)))
            if (o["done"] as? Bool) == true {
                if let e = o["error"] as? [String: Any] { throw LLMError(message: "视频生成失败：\((e["message"] as? String) ?? "")") }
                let resp = o["response"] as? [String: Any] ?? [:]
                let gv = (resp["generateVideoResponse"] as? [String: Any]) ?? resp
                let sample = ((gv["generatedSamples"] as? [[String: Any]]) ?? (gv["videos"] as? [[String: Any]]))?.first
                guard let uri = ((sample?["video"] as? [String: Any])?["uri"] as? String) ?? (sample?["uri"] as? String), let vu = URL(string: uri) else {
                    throw LLMError(message: "没有拿到视频文件（可能被安全策略拦截）")
                }
                return try await send(try request(vu, p, key: key, timeout: 300))
            }
            status("生成中…")
        }
        throw LLMError(message: "视频生成超时")
    }
}

// MARK: 视频播放卡片

struct VideoCard: View {
    let att: Attachment
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                Rectangle().fill(Theme.userBubble).overlay(ProgressView())
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: 420)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) {
            ShareLink(item: Attachments.videoURL(att)) {
                Image(systemName: "square.and.arrow.up").font(.system(size: 13)).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.45), in: Circle())
            }.padding(8)
        }
        .onAppear { if player == nil { player = AVPlayer(url: Attachments.videoURL(att)) } }
        .onDisappear { player?.pause() }
    }
}

import Foundation
import SwiftUI
import AuthenticationServices
import CryptoKit
import UIKit

extension Notification.Name {
    static let mcpTokenUpdated = Notification.Name("lunox.mcp.tokenUpdated")
}

/// 用系统网页登录会话打开授权页（Safari 内核，可复用已登录的账号）
@MainActor
final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebAuth()
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    func start(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { u, e in
                if let u { cont.resume(returning: u) } else { cont.resume(throwing: LLMError(message: "已取消登录")) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            if !s.start() { cont.resume(throwing: LLMError(message: "无法打开登录页")) }
        }
    }
}

/// MCP 标准授权流程：自动发现授权服务器 → 动态注册 → 网页登录（PKCE）→ 换令牌 → 到期自动刷新。
enum MCPOAuth {
    static let redirect = "lunox://oauth"

    private struct Meta { var auth: String; var token: String; var register: String? }

    private static func origin(_ u: URL) -> String {
        var o = (u.scheme ?? "https") + "://" + (u.host ?? "")
        if let p = u.port { o += ":\(p)" }
        return o
    }

    private static func getJSON(_ s: String) async -> [String: Any]? {
        guard let u = URL(string: s) else { return nil }
        var r = URLRequest(url: u); r.timeoutInterval = 12
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private static func postJSON(_ s: String, json: [String: Any]) async throws -> [String: Any] {
        guard let u = URL(string: s) else { throw LLMError(message: "地址无效") }
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = 20
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await send(r)
    }

    private static func postForm(_ s: String, _ form: [String: String]) async throws -> [String: Any] {
        guard let u = URL(string: s) else { throw LLMError(message: "地址无效") }
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = 20
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = form.map { "\(enc($0.key))=\(enc($0.value))" }.joined(separator: "&").data(using: .utf8)
        return try await send(r)
    }

    private static func send(_ r: URLRequest) async throws -> [String: Any] {
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            throw LLMError(message: (o["error_description"] as? String) ?? (o["error"] as? String) ?? "HTTP \(code)")
        }
        return o
    }

    private static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? s
    }

    private static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func random(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return b64url(Data(b))
    }

    private static func discover(_ serverURL: String) async -> Meta {
        let u = URL(string: serverURL.trimmingCharacters(in: .whitespaces))
        let org = u.map(origin) ?? serverURL
        var asBase = org
        if let pr = await getJSON(org + "/.well-known/oauth-protected-resource"),
           let first = (pr["authorization_servers"] as? [String])?.first { asBase = first }
        while asBase.hasSuffix("/") { asBase.removeLast() }
        let asOrigin = URL(string: asBase).map(origin) ?? asBase
        let path = URL(string: asBase)?.path ?? ""
        let cands = [asBase + "/.well-known/oauth-authorization-server", asOrigin + "/.well-known/oauth-authorization-server" + path,
                     asBase + "/.well-known/openid-configuration"]
        for c in cands {
            if let m = await getJSON(c), let a = m["authorization_endpoint"] as? String, let t = m["token_endpoint"] as? String {
                return Meta(auth: a, token: t, register: m["registration_endpoint"] as? String)
            }
        }
        return Meta(auth: asOrigin + "/authorize", token: asOrigin + "/token", register: asOrigin + "/register")
    }

    private static func apply(_ o: [String: Any], to s: MCPServer) -> MCPServer {
        var s = s
        if let t = o["access_token"] as? String { s.oauthToken = t }
        if let r = o["refresh_token"] as? String { s.oauthRefresh = r }
        if let e = (o["expires_in"] as? Double) ?? (o["expires_in"] as? Int).map(Double.init) { s.oauthExpires = Date().addingTimeInterval(e) } else { s.oauthExpires = nil }
        return s
    }

    @MainActor
    static func login(_ s0: MCPServer) async throws -> MCPServer {
        var s = s0
        let meta = await discover(s.url)
        if s.oauthClientID == nil || s.oauthTokenURL != meta.token {
            guard let reg = meta.register else { throw LLMError(message: "这个服务不支持自动注册登录，请改用令牌（请求头）方式") }
            let r = try await postJSON(reg, json: [
                "client_name": "LunoX", "redirect_uris": [redirect],
                "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
                "token_endpoint_auth_method": "none",
            ])
            guard let cid = r["client_id"] as? String else { throw LLMError(message: "注册登录客户端失败") }
            s.oauthClientID = cid
        }
        guard let cid = s.oauthClientID else { throw LLMError(message: "缺少 client_id") }
        s.oauthTokenURL = meta.token
        let verifier = random(48)
        let challenge = b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = random(16)
        var c = URLComponents(string: meta.auth)
        var items = c?.queryItems ?? []
        items += [("response_type", "code"), ("client_id", cid), ("redirect_uri", redirect), ("code_challenge", challenge),
                  ("code_challenge_method", "S256"), ("state", state), ("resource", s.url)].map { URLQueryItem(name: $0.0, value: $0.1) }
        c?.queryItems = items
        guard let url = c?.url else { throw LLMError(message: "授权地址无效") }
        let cb = try await WebAuth.shared.start(url, scheme: "lunox")
        let q = URLComponents(url: cb, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = q.first(where: { $0.name == "error" })?.value { throw LLMError(message: "登录失败：\(err)") }
        guard q.first(where: { $0.name == "state" })?.value == state, let code = q.first(where: { $0.name == "code" })?.value else {
            throw LLMError(message: "登录没有完成")
        }
        let tok = try await postForm(meta.token, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
            "client_id": cid, "code_verifier": verifier, "resource": s.url,
        ])
        guard tok["access_token"] is String else { throw LLMError(message: "没有拿到访问令牌") }
        return apply(tok, to: s)
    }

    static func logout(_ s: MCPServer) -> MCPServer {
        var s = s
        s.oauthToken = nil; s.oauthRefresh = nil; s.oauthExpires = nil
        return s
    }

    /// 令牌快到期就刷新；返回最新的服务配置，并通知界面保存
    static func fresh(_ s: MCPServer) async -> MCPServer {
        guard let exp = s.oauthExpires, exp.timeIntervalSinceNow < 90,
              let rt = s.oauthRefresh, let cid = s.oauthClientID, let tu = s.oauthTokenURL else { return s }
        guard let o = try? await postForm(tu, ["grant_type": "refresh_token", "refresh_token": rt, "client_id": cid]),
              o["access_token"] is String else { return s }
        var n = apply(o, to: s)
        if n.oauthRefresh == nil { n.oauthRefresh = rt }
        let saved = n
        await MainActor.run { NotificationCenter.default.post(name: .mcpTokenUpdated, object: nil, userInfo: ["server": saved]) }
        return n
    }
}

// MARK: 网站 logo

struct SiteLogo: View {
    let domain: String
    var size: CGFloat = 30

    var body: some View {
        AsyncImage(url: URL(string: "https://www.google.com/s2/favicons?domain=\(domain)&sz=128")) { ph in
            if let i = ph.image {
                i.resizable().scaledToFit()
            } else {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(Theme.secondary).padding(size * 0.2)
            }
        }
        .frame(width: size, height: size)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
    }

    /// 从服务地址推出 logo 域名（mcp.notion.com → notion.com）
    static func domain(of url: String) -> String {
        guard let h = URL(string: url)?.host?.lowercased() else { return "" }
        var parts = h.split(separator: ".").map(String.init)
        while parts.count > 2, ["mcp", "api", "docs", "www", "app"].contains(parts[0]) { parts.removeFirst() }
        return parts.joined(separator: ".")
    }
}

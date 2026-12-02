import Foundation
import UIKit

// 账号登录：用 ChatGPT / Grok / Kimi 账号（设备码登录），沿用 Kelivo 的做法。
// 注意：这是非官方客户端使用账号额度，可能不符合对应服务的条款，风险自担。

enum OAuthKind: String, Codable, CaseIterable, Identifiable {
    case chatgpt, grok, kimi
    var id: String { rawValue }
    var title: String {
        switch self { case .chatgpt: return "ChatGPT 账号"; case .grok: return "Grok 账号"; case .kimi: return "Kimi Code 账号" }
    }
    var baseURL: String {
        switch self {
        case .chatgpt: return "https://chatgpt.com/backend-api/codex"
        case .grok: return "https://api.x.ai/v1"
        case .kimi: return "https://api.kimi.com/coding/v1"
        }
    }
    var clientID: String {
        switch self {
        case .chatgpt: return "app_EMoamEEZ73f0CkXaXp7hrann"
        case .grok: return "b1a00492-073a-47ea-816f-4c329264a828"
        case .kimi: return "17e5f671-d194-4dfb-9706-5516cb48c098"
        }
    }
    var tokenURL: String {
        switch self {
        case .chatgpt: return "https://auth.openai.com/oauth/token"
        case .grok: return "https://auth.x.ai/oauth2/token"
        case .kimi: return "https://auth.kimi.com/api/oauth/token"
        }
    }
    var scope: String {
        switch self {
        case .chatgpt: return "openid profile email offline_access api.connectors.read api.connectors.invoke"
        case .grok: return "openid profile email offline_access grok-cli:access api:access"
        case .kimi: return ""
        }
    }
    var usesResponses: Bool { self != .kimi }
}

struct OAuthCreds: Codable, Hashable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var accountID: String?
    var email: String?
    var plan: String?
    var deviceID: String?
    var requiresLogin = false
}

extension Provider {
    var isOAuth: Bool { oauth != nil }

    /// 账号登录服务商额外需要的请求头。
    var oauthHeaders: [String: String] {
        guard let kind = oauth, let c = creds else { return [:] }
        var h: [String: String] = [:]
        switch kind {
        case .chatgpt:
            if let a = c.accountID { h["chatgpt-account-id"] = a }
            h["originator"] = "lunox"; h["version"] = OAuthService.codexVersion; h["User-Agent"] = "LunoX"
        case .grok:
            h["X-XAI-Token-Auth"] = "xai-grok-cli"
        case .kimi:
            h.merge(OAuthService.kimiHeaders(c.deviceID)) { $1 }
        }
        return h
    }
}

enum OAuthError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

@MainActor @Observable
final class OAuthService {
    static let shared = OAuthService()
    static let codexVersion = "0.169.0"

    /// 刷新后的凭证需要写回服务商配置
    @ObservationIgnored var onUpdate: ((Provider) -> Void)?
    @ObservationIgnored private var refreshing: [UUID: Task<Provider, Error>] = [:]

    // MARK: 登录界面状态
    struct Prompt: Equatable { var url: URL; var code: String }
    var prompt: Prompt?
    var status = ""
    var running = false
    var error: String?
    @ObservationIgnored private var loginTask: Task<Void, Never>?

    nonisolated static func kimiHeaders(_ deviceID: String?) -> [String: String] {
        var h = ["User-Agent": "KimiCLI/1.0", "X-Msh-Platform": "kimi_cli", "X-Msh-Version": "1.0",
                 "X-Msh-Device-Name": "LunoX", "X-Msh-Device-Model": "iOS"]
        if let d = deviceID { h["X-Msh-Device-Id"] = d }
        return h
    }

    // MARK: 登录

    func login(_ kind: OAuthKind, done: @escaping (OAuthCreds) -> Void) {
        loginTask?.cancel()
        running = true; error = nil; prompt = nil; status = "正在连接…"
        loginTask = Task {
            do {
                let creds = try await Self.deviceLogin(kind) { p in
                    await MainActor.run { self.prompt = p; self.status = "在浏览器里输入验证码并确认，这里会自动继续" }
                }
                running = false; prompt = nil
                done(creds)
            } catch is CancellationError {
                running = false
            } catch {
                running = false; prompt = nil
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() { loginTask?.cancel(); running = false; prompt = nil }

    // MARK: 网络

    private nonisolated static func post(_ url: String, form: [String: String]? = nil, json: [String: Any]? = nil,
                                          headers: [String: String] = [:]) async throws -> (status: Int, data: [String: Any]) {
        guard let u = URL(string: url) else { throw OAuthError.message("地址无效") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"; req.timeoutInterval = 30
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = form.map { "\($0.key)=\(Self.enc($0.value))" }.joined(separator: "&").data(using: .utf8)
        } else if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
    }

    private nonisolated static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? s
    }

    private nonisolated static func claims(_ jwt: String) -> [String: Any] {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return [:] }
        var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    private nonisolated static func creds(_ kind: OAuthKind, _ d: [String: Any], stored: OAuthCreds? = nil, deviceID: String? = nil) throws -> OAuthCreds {
        guard let access = d["access_token"] as? String, let refresh = (d["refresh_token"] as? String) ?? stored?.refreshToken else {
            throw OAuthError.message("登录返回内容不完整")
        }
        let c = claims(access), idc = claims((d["id_token"] as? String) ?? "")
        let auth = (c["https://api.openai.com/auth"] as? [String: Any]) ?? (idc["https://api.openai.com/auth"] as? [String: Any]) ?? [:]
        let profile = (c["https://api.openai.com/profile"] as? [String: Any]) ?? [:]
        let expiresIn = (d["expires_in"] as? Double) ?? (d["expires_in"] as? Int).map(Double.init)
        let exp = (c["exp"] as? Double) ?? (c["exp"] as? Int).map(Double.init)
        let expiresAt: Date
        if let e = expiresIn { expiresAt = Date().addingTimeInterval(e) } else if let x = exp { expiresAt = Date(timeIntervalSince1970: x) }
        else { throw OAuthError.message("登录返回内容缺少有效期") }
        var account = auth["chatgpt_account_id"] as? String
        if kind != .chatgpt { account = account ?? (c["user_id"] as? String) ?? (c["sub"] as? String) }
        return OAuthCreds(accessToken: access, refreshToken: refresh, expiresAt: expiresAt,
                          accountID: account ?? stored?.accountID,
                          email: (profile["email"] as? String) ?? (idc["email"] as? String) ?? (c["email"] as? String) ?? stored?.email,
                          plan: (auth["chatgpt_plan_type"] as? String) ?? stored?.plan,
                          deviceID: deviceID ?? stored?.deviceID)
    }

    private nonisolated static func sleep(_ s: Double) async throws { try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)); try Task.checkCancellation() }

    nonisolated static func deviceLogin(_ kind: OAuthKind, prompt: @escaping @Sendable (Prompt) async -> Void) async throws -> OAuthCreds {
        if kind == .chatgpt {
            let init0 = try await post("https://auth.openai.com/api/accounts/deviceauth/usercode", json: ["client_id": kind.clientID])
            guard init0.status == 200, let id = init0.data["device_auth_id"] as? String, let code = init0.data["user_code"] as? String else {
                throw OAuthError.message("无法发起登录（HTTP \(init0.status)）")
            }
            await prompt(Prompt(url: URL(string: "https://auth.openai.com/codex/device")!, code: code))
            let interval = Double(min(max((init0.data["interval"] as? Int) ?? 5, 1), 60) + 3)
            for poll in 0..<120 {
                try await sleep(poll == 0 && interval > 5 ? 5 : interval)
                let r = try await post("https://auth.openai.com/api/accounts/deviceauth/token", json: ["device_auth_id": id, "user_code": code])
                if r.status == 403 || r.status == 404 { continue }
                guard r.status == 200, let auth = r.data["authorization_code"] as? String, let verifier = r.data["code_verifier"] as? String else {
                    throw OAuthError.message("登录失败（HTTP \(r.status)）")
                }
                let ex = try await post(kind.tokenURL, form: ["grant_type": "authorization_code", "client_id": kind.clientID, "code": auth,
                                                              "code_verifier": verifier, "redirect_uri": "https://auth.openai.com/deviceauth/callback"])
                guard ex.status == 200 else { throw OAuthError.message("换取令牌失败（HTTP \(ex.status)）") }
                return try creds(kind, ex.data)
            }
            throw OAuthError.message("登录超时")
        }
        // Grok / Kimi：标准设备授权流程
        let deviceURL = kind == .grok ? "https://auth.x.ai/oauth2/device/code" : "https://auth.kimi.com/api/oauth/device_authorization"
        let deviceID: String? = kind == .kimi ? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() : nil
        let hdr = kind == .kimi ? kimiHeaders(deviceID) : [:]
        var form = ["client_id": kind.clientID]
        if !kind.scope.isEmpty { form["scope"] = kind.scope }
        let i = try await post(deviceURL, form: form, headers: hdr)
        guard let dc = i.data["device_code"] as? String, let uc = i.data["user_code"] as? String,
              let urlS = (i.data["verification_uri_complete"] as? String) ?? (i.data["verification_uri"] as? String),
              let url = URL(string: urlS), url.scheme == "https" else { throw OAuthError.message("无法发起登录（HTTP \(i.status)）") }
        await prompt(Prompt(url: url, code: uc))
        var interval = Double(min(max((i.data["interval"] as? Int) ?? 5, 1), 60))
        let deadline = Date().addingTimeInterval(Double(min(max((i.data["expires_in"] as? Int) ?? 600, 1), 1800)))
        while Date() < deadline {
            try await sleep(interval)
            let r = try await post(kind.tokenURL, form: ["grant_type": "urn:ietf:params:oauth:grant-type:device_code", "client_id": kind.clientID, "device_code": dc], headers: hdr)
            if r.status == 200, r.data["access_token"] != nil { return try creds(kind, r.data, deviceID: deviceID) }
            switch r.data["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case "access_denied": throw OAuthError.message("已拒绝授权")
            case "expired_token": throw OAuthError.message("验证码已过期，请重试")
            default: throw OAuthError.message("登录失败（HTTP \(r.status)）")
            }
        }
        throw OAuthError.message("登录超时")
    }

    // MARK: 刷新

    /// 请求前调用：令牌快过期就刷新，返回带最新令牌的服务商。
    func resolve(_ p: Provider) async throws -> Provider {
        guard let kind = p.oauth, let c = p.creds else { return p }
        if c.requiresLogin { throw OAuthError.message("账号登录已失效，请到 设置 › 服务商 重新登录") }
        if c.expiresAt.timeIntervalSinceNow > 90 { return p }
        if let t = refreshing[p.id] { return try await t.value }
        let t = Task<Provider, Error> {
            defer { self.refreshing[p.id] = nil }
            do {
                let r = try await Self.post(kind.tokenURL, form: ["grant_type": "refresh_token", "client_id": kind.clientID, "refresh_token": c.refreshToken],
                                            headers: kind == .kimi ? Self.kimiHeaders(c.deviceID) : [:])
                guard r.status == 200 else {
                    var np = p; np.creds?.requiresLogin = (r.status == 400 || r.status == 401)
                    self.onUpdate?(np)
                    throw OAuthError.message("账号令牌刷新失败（HTTP \(r.status)），请重新登录")
                }
                var np = p
                np.creds = try Self.creds(kind, r.data, stored: c)
                self.onUpdate?(np)
                return np
            }
        }
        refreshing[p.id] = t
        return try await t.value
    }
}

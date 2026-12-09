import CoreGraphics
import Foundation
import Network
import SwiftUI

enum DesktopError: LocalizedError {
    case closed, bad(String)
    var errorDescription: String? {
        switch self {
        case .closed: return "连接已断开"
        case .bad(let s): return s
        }
    }
}

protocol DesktopTransport: AnyObject, Sendable {
    func receive() async throws -> Data
    func send(_ data: Data) async throws
    func close()
}

/// 原始 TCP（VNC 默认 5900）
final class TCPTransport: DesktopTransport, @unchecked Sendable {
    private let conn: NWConnection
    init(host: String, port: UInt16) { conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp) }

    func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var done = false
            conn.stateUpdateHandler = { [conn] st in
                guard !done else { return }
                switch st {
                case .ready: done = true; c.resume()
                case .failed(let e): done = true; c.resume(throwing: e)
                case .cancelled: done = true; c.resume(throwing: DesktopError.closed)
                default: break
                }
                _ = conn
            }
            conn.start(queue: .global(qos: .userInitiated))
        }
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 17) { data, _, complete, err in
                if let err { c.resume(throwing: err) }
                else if let data, !data.isEmpty { c.resume(returning: data) }
                else if complete { c.resume(throwing: DesktopError.closed) }
                else { c.resume(returning: Data()) }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { e in if let e { c.resume(throwing: e) } else { c.resume() } })
        }
    }

    func close() { conn.cancel() }
}

/// noVNC / websockify 的 WebSocket 通道
final class WSTransport: DesktopTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    init(task: URLSessionWebSocketTask) { self.task = task; task.resume() }

    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let d): return d
        default: throw DesktopError.bad("收到非二进制数据，地址可能不是 VNC 的 WebSocket")
        }
    }
    func send(_ data: Data) async throws { try await task.send(.data(data)) }
    func close() { task.cancel(with: .goingAway, reason: nil) }
}

/// 在后台解码，避免 Tight/JPEG 解码卡住界面
actor DesktopLink {
    private let transport: DesktopTransport
    private let decoder = RFBDecoder()
    private var lastRequest = Date.distantPast

    init(transport: DesktopTransport, password: String) { self.transport = transport; decoder.password = password }

    func run(onFrame: @escaping @Sendable (CGImage) async -> Void) async throws {
        while true {
            try Task.checkCancellation()
            let chunk = try await transport.receive()
            for out in try decoder.feed(chunk) {
                switch out {
                case .send(let d): try await transport.send(d)
                case .updateComplete:
                    if let img = decoder.snapshot() { await onFrame(img) }
                    let wait = 0.066 - Date().timeIntervalSince(lastRequest)
                    if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    lastRequest = Date()
                    try await transport.send(decoder.updateRequest())
                }
            }
        }
    }

    func send(_ d: Data) async { try? await transport.send(d) }
    func close() { transport.close() }
    func size() -> (Int, Int) { (decoder.width, decoder.height) }
}

/// 云端 Linux 桌面：看 Agent 在干什么，也可以接管点一下
@MainActor @Observable
final class DesktopSession {
    enum Phase: Equatable { case idle, connecting, live, failed(String) }

    var phase = Phase.idle
    var frame: CGImage?
    var viewOnly = true
    /// 走 agent-hub 管理接口（不用填 VNC 地址）；此时“接管”会向云端申请桌面的操作权
    var hubMode = false
    private var hub: HubClient?
    private var viewerID: String?
    private var holding = false
    private var link: DesktopLink?
    private var task: Task<Void, Never>?
    private var buttons: UInt8 = 0

    var pixelSize: CGSize { CGSize(width: frame?.width ?? 0, height: frame?.height ?? 0) }

    func connect(address: String, password: String) {
        disconnect()
        phase = .connecting
        task = Task { [weak self] in
            do {
                let t = try await Self.open(address)
                let link = DesktopLink(transport: t, password: password)
                self?.link = link
                self?.phase = .live
                try await link.run { img in await MainActor.run { self?.frame = img } }
            } catch is CancellationError {
            } catch {
                self?.phase = .failed(Self.explain(error))
            }
        }
    }

    /// 云端 agent-hub：没开桌面就先开，再申请一次性令牌，经 WebSocket 看 RFB 画面。
    func connectHub(_ c: HubClient) {
        disconnect()
        hubMode = true; hub = c; viewOnly = true
        phase = .connecting
        task = Task { [weak self] in
            do {
                let st = try? await c.ok("GET", "/api/hermes/desktop")
                if let st, let o = J.parse(st) as? [String: Any], (o["running"] as? Bool) == false {
                    _ = try await c.ok("POST", "/api/hermes/desktop/start", body: [String: String](), timeout: 60)
                }
                let d = try await c.ok("POST", "/api/hermes/desktop/observe", body: [String: String](), timeout: 30)
                guard let o = J.parse(d) as? [String: Any], let path = o["wsPath"] as? String else { throw DesktopError.bad("桌面接口返回异常") }
                self?.viewerID = o["viewerId"] as? String
                var base = c.root
                if base.hasPrefix("https://") { base = "wss://" + String(base.dropFirst(8)) }
                else if base.hasPrefix("http://") { base = "ws://" + String(base.dropFirst(7)) }
                let t = try await Self.open(base + path)
                let link = DesktopLink(transport: t, password: "")
                self?.link = link
                self?.phase = .live
                try await link.run { img in await MainActor.run { self?.frame = img } }
            } catch is CancellationError {
            } catch {
                self?.phase = .failed((error as? HubError)?.message ?? Self.explain(error))
            }
        }
    }

    /// 接管（true）或还给 agent（false）。失败（比如 agent 正在操作）时保持原状并返回原因。
    @discardableResult
    func setControl(_ on: Bool) async -> String? {
        guard hubMode, let hub, let id = viewerID else { viewOnly = !on; return nil }
        do {
            if on { _ = try await hub.ok("POST", "/api/hermes/desktop/takeover", body: ["viewerId": id, "reason": "用户在手机上接管"]) }
            else { _ = try await hub.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": id]) }
            holding = on; viewOnly = !on
            return nil
        } catch { return (error as? HubError)?.message ?? error.localizedDescription }
    }

    func disconnect() {
        if holding, let hub, let id = viewerID {
            Task { _ = try? await hub.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": id]) }
        }
        holding = false; viewerID = nil
        task?.cancel(); task = nil
        if let l = link { Task { await l.close() } }
        link = nil; frame = nil; buttons = 0
        if phase != .idle { phase = .idle }
    }

    func pointer(_ p: CGPoint, buttons: UInt8) {
        guard !viewOnly, let link else { return }
        let m = RFBMessage.pointer(buttons: buttons, x: Int(p.x), y: Int(p.y))
        Task { await link.send(m) }
    }

    func click(_ p: CGPoint, button: UInt8 = 1, count: Int = 1) {
        guard !viewOnly, let link else { return }
        Task {
            for _ in 0..<count {
                await link.send(RFBMessage.pointer(buttons: button, x: Int(p.x), y: Int(p.y)))
                await link.send(RFBMessage.pointer(buttons: 0, x: Int(p.x), y: Int(p.y)))
            }
        }
    }

    func wheel(up: Bool, at p: CGPoint) { click(p, button: up ? 8 : 16) }

    func key(_ keysym: UInt32) {
        guard !viewOnly, let link else { return }
        Task { await link.send(RFBMessage.key(keysym, down: true)); await link.send(RFBMessage.key(keysym, down: false)) }
    }

    func type(_ text: String) {
        for s in text.unicodeScalars {
            switch s.value {
            case 10, 13: key(0xFF0D)
            case 9: key(0xFF09)
            case 0x20...0xFF: key(s.value)
            default: key(0x0100_0000 + s.value)
            }
        }
    }

    private nonisolated static func explain(_ e: Error) -> String {
        if let f = e as? RFBFailure {
            switch f {
            case .refused: return "服务器拒绝连接（密码不对，或只支持无密码/VNC 密码以外的认证）"
            case .unsupportedVersion: return "不是 VNC 服务（RFB 版本不支持）"
            case .malformed: return "VNC 数据无法解析（可能用了不支持的编码，试试在服务器里让 VNC 用 Tight/Raw）"
            }
        }
        return e.localizedDescription
    }

    /// 地址：vnc://主机:端口、主机:端口，或 ws(s):// 开头的 noVNC/websockify 地址
    private nonisolated static func open(_ raw: String) async throws -> DesktopTransport {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("ws://") || s.hasPrefix("wss://") {
            guard let url = URL(string: s) else { throw DesktopError.bad("地址无效") }
            let cfg = URLSessionConfiguration.default
            if Tailscale.socksPort > 0, let h = url.host, Tailscale.routes(host: h) {
                cfg.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": Tailscale.socksPort]
            }
            var req = URLRequest(url: url); req.setValue("binary", forHTTPHeaderField: "Sec-WebSocket-Protocol")
            return WSTransport(task: URLSession(configuration: cfg).webSocketTask(with: req))
        }
        let body = s.replacingOccurrences(of: "vnc://", with: "").replacingOccurrences(of: "tcp://", with: "")
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let host = parts.first, !host.isEmpty else { throw DesktopError.bad("地址无效") }
        var port = UInt16(parts.count > 1 ? (UInt16(parts[1]) ?? 5900) : 5900)
        var target = host
        if Tailscale.routes(host: host) {
            guard Tailscale.socksPort > 0 else { throw DesktopError.bad("请先在 设置 › Tailscale 里连接") }
            let r = Tailscale.forward("\(host):\(port)")
            guard let p = UInt16(r) else { throw DesktopError.bad(r.hasPrefix("!") ? String(r.dropFirst()) : r) }
            target = "127.0.0.1"; port = p
        }
        let t = TCPTransport(host: target, port: port)
        try await t.open()
        return t
    }
}

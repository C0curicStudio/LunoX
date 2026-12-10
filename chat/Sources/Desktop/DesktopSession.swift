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
    /// 两次画面请求的最小间隔：前台 66ms（约 15 帧），离开页面时放慢省流量
    private var interval = 0.066
    func setInterval(_ s: Double) { interval = s }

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
                    let wait = interval - Date().timeIntervalSince(lastRequest)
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
    private var idleTimer: Task<Void, Never>?
    /// 上次的连接方式，自动重连用
    private enum Target { case direct(String, String), hub(HubClient) }
    private var target: Target?

    /// 正在连或已连上：再次打开页面时直接复用，不重连
    var isActive: Bool { phase == .live || phase == .connecting }

    var pixelSize: CGSize { CGSize(width: frame?.width ?? 0, height: frame?.height ?? 0) }

    func connect(address: String, password: String) {
        disconnect(keepFrame: true)
        target = .direct(address, password)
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
        disconnect(keepFrame: true)
        target = .hub(c)
        hubMode = true; hub = c; viewOnly = true
        phase = .connecting
        task = Task { [weak self] in
            do {
                // 加速：查状态和申请观看同时发；桌面已在运行时省掉一次往返
                async let status = try? c.ok("GET", "/api/hermes/desktop", timeout: 8)
                let first = try? await c.ok("POST", "/api/hermes/desktop/observe", body: [String: String](), timeout: 15)
                var d = first
                let st = await status
                let stopped = st.flatMap { J.parse($0) as? [String: Any] }.map { ($0["running"] as? Bool) == false } ?? false
                if first == nil || stopped {
                    _ = try await c.ok("POST", "/api/hermes/desktop/start", body: [String: String](), timeout: 60)
                    d = try await c.ok("POST", "/api/hermes/desktop/observe", body: [String: String](), timeout: 30)
                }
                guard let d, let o = J.parse(d) as? [String: Any], let path = o["wsPath"] as? String else { throw DesktopError.bad("桌面接口返回异常") }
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

    /// 页面打开：已连上就直接用，断了才重连
    func ensureConnected(start: () -> Void) {
        idleTimer?.cancel(); idleTimer = nil
        if isActive { if let link { Task { await link.setInterval(0.066) } }; return }
        start()
    }

    /// 断线后按上次的方式重连（回到前台时用）
    func reconnectIfNeeded() {
        guard case .failed = phase, let target else { return }
        switch target {
        case .direct(let a, let p): connect(address: a, password: p)
        case .hub(let c): connectHub(c)
        }
    }

    /// 页面关闭：不断开，只交还操作权、放慢刷新；10 分钟没回来再断开
    func pause() {
        if holding { Task { await setControl(false) } }
        if let link { Task { await link.setInterval(1.0) } }
        idleTimer?.cancel()
        idleTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000_000)
            guard !Task.isCancelled else { return }
            self?.disconnect()
        }
    }

    func disconnect(keepFrame: Bool = false) {
        idleTimer?.cancel(); idleTimer = nil
        if holding, let hub, let id = viewerID {
            Task { _ = try? await hub.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": id]) }
        }
        holding = false; viewerID = nil
        task?.cancel(); task = nil
        if let l = link { Task { await l.close() } }
        link = nil; buttons = 0
        if !keepFrame { frame = nil }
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
            return WSTransport(task: SessionPool.shared.session(socks: cfg.connectionProxyDictionary == nil ? 0 : Tailscale.socksPort, cfg: cfg).webSocketTask(with: req))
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

/// 复用 URLSession（同一代理配置共用一个），省掉每次重建会话的开销
final class SessionPool: @unchecked Sendable {
    static let shared = SessionPool()
    private let lock = NSLock()
    private var map: [Int: URLSession] = [:]
    func session(socks: Int, cfg: URLSessionConfiguration) -> URLSession {
        lock.lock(); defer { lock.unlock() }
        if let s = map[socks] { return s }
        let s = URLSession(configuration: cfg); map[socks] = s; return s
    }
}

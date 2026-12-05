import SwiftUI
import UIKit
import CoreGraphics

// Hermes 的 Linux 桌面（Xfce，1440×900，单独的虚拟桌面）。接口见客户端文档第 10 节：
//   GET  /api/hermes/desktop            状态 {running, geometry, lease{holder,viewer_id,epoch}, blocker, …}
//   POST /api/hermes/desktop/start|stop 启动 / 停止（有人接管时 stop 被拒）
//   POST /api/hermes/desktop/observe    → {token, viewerId, wsPath}，token 30 秒内只能用一次
//   WSS  {wsPath}                       原始 RFB（和 noVNC 一样，无密码）；默认只看，输入由后端丢弃
//   POST /api/hermes/desktop/takeover {viewerId, reason} / handback {viewerId[, force]}
//   SSE  /api/hermes/desktop/events     status / pointer{x,y} / action{summary…} / lease / screen
// 画面：这里自带一个很小的 RFB 客户端（Raw + CopyRect + DesktopSize），不依赖第三方库。
// 光标：RFB 流里的光标图不用，叠一层自己的“动作光标”，位置跟 pointer 事件（后端约 150ms 一次），客户端做插值。

// MARK: RFB 客户端

private final class RFBClient: @unchecked Sendable {
    struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }

    private let ws: URLSessionWebSocketTask
    private var buf = [UInt8]()
    private var pos = 0
    private var fbW = 0, fbH = 0
    private var fb: UnsafeMutablePointer<UInt8>?
    private var ctx: CGContext?
    private let out = AsyncStream<Data>.makeStream()
    var onFrame: (@Sendable (CGImage, Int, Int) -> Void)?

    init(_ ws: URLSessionWebSocketTask) { self.ws = ws }
    deinit { fb?.deallocate() }

    // 输入（只有拿到“接管”的人才会被后端采纳）
    func pointer(x: Int, y: Int, mask: UInt8) {
        out.continuation.yield(Data([5, mask, UInt8((x >> 8) & 0xFF), UInt8(x & 0xFF), UInt8((y >> 8) & 0xFF), UInt8(y & 0xFF)]))
    }
    func key(_ sym: UInt32, down: Bool) {
        out.continuation.yield(Data([4, down ? 1 : 0, 0, 0, UInt8(sym >> 24), UInt8((sym >> 16) & 0xFF), UInt8((sym >> 8) & 0xFF), UInt8(sym & 0xFF)]))
    }
    func close() { out.continuation.finish() }

    private func read(_ n: Int) async throws -> [UInt8] {
        while buf.count - pos < n {
            let m = try await ws.receive()
            if case .data(let d) = m { buf.append(contentsOf: d) }
        }
        let r = Array(buf[pos..<(pos + n)])
        pos += n
        if pos == buf.count { buf.removeAll(keepingCapacity: true); pos = 0 }
        else if pos > (4 << 20) { buf.removeSubrange(0..<pos); pos = 0 }
        return r
    }

    private func u16(_ a: [UInt8], _ i: Int) -> Int { Int(a[i]) << 8 | Int(a[i + 1]) }
    private func u32(_ a: [UInt8], _ i: Int) -> UInt32 { UInt32(a[i]) << 24 | UInt32(a[i + 1]) << 16 | UInt32(a[i + 2]) << 8 | UInt32(a[i + 3]) }

    private func send(_ d: Data) async throws { try await ws.send(.data(d)) }

    private func alloc(_ w: Int, _ h: Int) throws {
        guard w > 0, h > 0, w * h <= 8192 * 4096 else { throw Failure(text: "桌面分辨率异常：\(w)×\(h)") }
        fb?.deallocate()
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
        p.initialize(repeating: 0, count: w * h * 4)
        fb = p; fbW = w; fbH = h
        ctx = CGContext(data: p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private func requestUpdate(incremental: Bool) {
        out.continuation.yield(Data([3, incremental ? 1 : 0, 0, 0, 0, 0, UInt8(fbW >> 8), UInt8(fbW & 0xFF), UInt8(fbH >> 8), UInt8(fbH & 0xFF)]))
    }

    func run() async throws {
        // 握手：ProtocolVersion → Security(None) → ClientInit → ServerInit
        let ver = try await read(12)
        guard String(decoding: ver, as: UTF8.self).hasPrefix("RFB ") else { throw Failure(text: "对方不是 VNC 服务（握手异常）") }
        try await send(Data("RFB 003.008\n".utf8))
        let n = Int(try await read(1)[0])
        if n == 0 {
            let len = Int(u32(try await read(4), 0))
            let why = len > 0 && len < 2000 ? String(decoding: try await read(len), as: UTF8.self) : ""
            throw Failure(text: "桌面拒绝连接：" + why)
        }
        let types = try await read(n)
        guard types.contains(1) else { throw Failure(text: "桌面要求认证（类型 \(types)），客户端不支持") }
        try await send(Data([1]))
        guard u32(try await read(4), 0) == 0 else { throw Failure(text: "桌面安全握手失败") }
        try await send(Data([1]))                        // shared
        let si = try await read(24)
        let nameLen = Int(u32(si, 20))
        if nameLen > 0 && nameLen < 4096 { _ = try await read(nameLen) }
        try alloc(u16(si, 0), u16(si, 2))

        // 像素格式：32 位，小端，B G R X
        try await send(Data([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]))
        // 编码：CopyRect(1)、Raw(0)、DesktopSize(-223)
        var enc = Data([2, 0, 0, 3])
        for e: Int32 in [1, 0, -223] { withUnsafeBytes(of: e.bigEndian) { enc.append(contentsOf: $0) } }
        try await send(enc)

        let sender = Task { [out, ws] in
            for await d in out.stream { try await ws.send(.data(d)) }
        }
        defer { sender.cancel() }
        requestUpdate(incremental: false)

        while !Task.isCancelled {
            let t = try await read(1)[0]
            switch t {
            case 0:
                let h = try await read(3)
                let rects = u16(h, 1)
                for _ in 0..<rects { try await rect() }
                publish()
                try await Task.sleep(nanoseconds: 15_000_000)   // 合并更新，最多约 60 fps
                requestUpdate(incremental: true)
            case 1:   // SetColourMapEntries（真彩色下不会来）
                let h = try await read(5)
                _ = try await read(u16(h, 3) * 6)
            case 2: break   // Bell
            case 3:   // ServerCutText：不用
                let h = try await read(7)
                let len = Int(u32(h, 3))
                if len > 0 { _ = try await read(min(len, 1 << 20)) }
            default: throw Failure(text: "收到不认识的 VNC 消息 \(t)")
            }
        }
    }

    private func rect() async throws {
        let h = try await read(12)
        let x = u16(h, 0), y = u16(h, 2), w = u16(h, 4), hh = u16(h, 6)
        let enc = Int32(bitPattern: u32(h, 8))
        switch enc {
        case 0:
            guard x + w <= fbW, y + hh <= fbH, let fb else { throw Failure(text: "画面区域越界") }
            let bytes = try await read(w * hh * 4)
            bytes.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                for row in 0..<hh { memcpy(fb + ((y + row) * fbW + x) * 4, base + row * w * 4, w * 4) }
            }
        case 1:
            let s = try await read(4)
            let sx = u16(s, 0), sy = u16(s, 2)
            guard x + w <= fbW, y + hh <= fbH, sx + w <= fbW, sy + hh <= fbH, let fb else { throw Failure(text: "画面区域越界") }
            var tmp = [UInt8](repeating: 0, count: w * hh * 4)
            tmp.withUnsafeMutableBufferPointer { t in
                for row in 0..<hh { memcpy(t.baseAddress! + row * w * 4, fb + ((sy + row) * fbW + sx) * 4, w * 4) }
            }
            tmp.withUnsafeBufferPointer { t in
                for row in 0..<hh { memcpy(fb + ((y + row) * fbW + x) * 4, t.baseAddress! + row * w * 4, w * 4) }
            }
        case -223:
            try alloc(w, hh)
            requestUpdate(incremental: false)
        default:
            throw Failure(text: "桌面使用了不支持的编码 \(enc)")
        }
    }

    private func publish() {
        guard let img = ctx?.makeImage() else { return }
        onFrame?(img, fbW, fbH)
    }
}

// MARK: 模型

@MainActor @Observable
final class HubDesktop {
    enum Phase: Equatable { case loading, stopped, connecting, live, failed(String) }

    var phase: Phase = .loading
    var frame: UIImage?
    var fbSize = CGSize(width: 1440, height: 900)
    /// 光标位置，0…1 的比例
    var cursor = CGPoint(x: 0.5, y: 0.5)
    var hasCursor = false
    var note = ""
    var fps = 0
    var running = false
    var blocker = ""
    var holder = "agent"          // agent / human
    var mine = false              // 当前是本机在控制
    var busy = false
    var toast: String?

    @ObservationIgnored private weak var model: HubModel?
    @ObservationIgnored private var viewTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var client: RFBClient?
    @ObservationIgnored private var viewerId = ""
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var lastPointerSent = CGPoint(x: -1, y: -1)

    func start(_ model: HubModel) {
        self.model = model
        guard viewTask == nil else { return }
        viewTask = Task { [weak self] in await self?.viewLoop() }
        eventTask = Task { [weak self] in await self?.eventLoop() }
    }

    func stop() {
        if mine, !viewerId.isEmpty, let model {   // 离开时把控制权还给助手（掉线不会自动交还）
            let v = viewerId
            Task { _ = await model.send("POST", HubPath.desktop + "/handback", body: ["viewerId": v] as JObj) }
        }
        viewTask?.cancel(); viewTask = nil
        eventTask?.cancel(); eventTask = nil
        client?.close(); client = nil
        mine = false
        fps = 0
    }

    // MARK: 状态

    private func apply(status j: JObj) {
        running = j.b("running") ?? running
        blocker = j.s("blocker", "reason") ?? ""
        if let g = j.s("geometry") {
            let p = g.lowercased().split(separator: "x").compactMap { Double($0) }
            if p.count == 2, p[0] > 1, p[1] > 1, frame == nil { fbSize = CGSize(width: p[0], height: p[1]) }
        }
        if let l = j.o("lease") { apply(lease: l) }
        if !running, phase != .loading { phase = .stopped }
    }

    private func apply(lease l: JObj) {
        holder = l.s("holder") ?? "agent"
        let who = l.s("viewer_id", "viewerId") ?? ""
        mine = holder == "human" && !viewerId.isEmpty && who == viewerId
    }

    func refresh() async {
        guard let model else { return }
        do {
            let v = try await model.request("GET", HubPath.desktop, timeout: 10).value
            if let j = v as? JObj { apply(status: j) }
            if !running { phase = .stopped }
        } catch { phase = .failed(error.localizedDescription) }
    }

    func startDesktop() async {
        guard let model, !busy else { return }
        busy = true; defer { busy = false }
        phase = .loading
        do {
            _ = try await model.request("POST", HubPath.desktop + "/start", body: [:] as JObj, timeout: 60)
            await refresh()
        } catch { phase = .failed(error.localizedDescription) }
    }

    // MARK: 画面

    private func viewLoop() async {
        guard let model else { return }
        await refresh()
        var attempt = 0
        var delay: UInt64 = 1
        while !Task.isCancelled {
            if !running {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refresh()
                continue
            }
            do {
                try await connectOnce(model, useProtocol: attempt % 2 == 1)
                delay = 1
            } catch {
                if Task.isCancelled { break }
                attempt += 1
                mine = false
                client = nil
                phase = frame == nil ? .failed(error.localizedDescription) : .connecting
                await refresh()
            }
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 8)
        }
    }

    private func connectOnce(_ model: HubModel, useProtocol: Bool) async throws {
        if frame == nil { phase = .connecting }
        let r = try await model.request("POST", HubPath.desktop + "/observe", body: [:] as JObj, timeout: 15).value
        guard let j = r as? JObj, let path = j.s("wsPath", "path"), path.hasPrefix("/") else { throw HubError("后端没有返回桌面连接地址：" + hubPretty(r)) }
        viewerId = j.s("viewerId", "viewer_id") ?? ""
        var base = model.baseText
        if base.hasPrefix("https://") { base = "wss://" + base.dropFirst(8) }
        else if base.hasPrefix("http://") { base = "ws://" + base.dropFirst(7) }
        guard let url = URL(string: base + path) else { throw HubError("桌面连接地址无效") }
        var req = URLRequest(url: url)
        if !model.token.isEmpty { req.setValue("Bearer " + model.token, forHTTPHeaderField: "Authorization") }
        let ws = useProtocol ? HubNet.session(for: model.baseText).webSocketTask(with: url, protocols: ["binary"])
                             : HubNet.session(for: model.baseText).webSocketTask(with: req)
        ws.maximumMessageSize = 32 << 20
        ws.resume()
        let rfb = RFBClient(ws)
        rfb.onFrame = { [weak self] cg, w, h in
            let img = UIImage(cgImage: cg)
            Task { @MainActor in self?.show(img, w, h) }
        }
        client = rfb
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.fps = self.frames; self.frames = 0
            }
        }
        defer { ticker.cancel(); rfb.close(); ws.cancel(with: .goingAway, reason: nil) }
        do { try await rfb.run() }
        catch {
            if ws.closeCode.rawValue == 4000 { throw HubError("控制权被别处拿走了，正在重新连接") }
            throw error
        }
    }

    private func show(_ img: UIImage, _ w: Int, _ h: Int) {
        frame = img
        fbSize = CGSize(width: w, height: h)
        frames += 1
        if phase != .live { phase = .live }
    }

    // MARK: 事件（光标 / 助手在做什么 / 控制权）

    private func eventLoop() async {
        guard let model else { return }
        while !Task.isCancelled {
            do {
                var req = URLRequest(url: URL(string: model.baseText + HubPath.desktop + "/events") ?? URL(fileURLWithPath: "/"))
                req.timeoutInterval = 3600
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                if !model.token.isEmpty { req.setValue("Bearer " + model.token, forHTTPHeaderField: "Authorization") }
                let (bytes, resp) = try await HubNet.session(for: model.baseText).bytes(for: req)
                guard (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw HubError("事件流不可用") }
                var ev = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { ev = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
                    guard line.hasPrefix("data:") else { continue }
                    let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    let j = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? JObj ?? [:]
                    handle(ev, j)
                    ev = ""
                }
            } catch { if Task.isCancelled { return } }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    private func num(_ j: JObj, _ k: String) -> Double? {
        if let n = j[k] as? NSNumber { return n.doubleValue }
        if let s = j[k] as? String { return Double(s) }
        return nil
    }

    private func handle(_ ev: String, _ j: JObj) {
        switch ev {
        case "status", "screen":
            apply(status: j)
            if ev == "screen", running, phase == .stopped { phase = .connecting }
        case "pointer":
            guard let x = num(j, "x"), let y = num(j, "y") else { return }
            let w = max(fbSize.width, 1), h = max(fbSize.height, 1)
            cursor = CGPoint(x: min(max(x / w, 0), 1), y: min(max(y / h, 0), 1))
            hasCursor = true
        case "action":
            if let s = j.s("summary", "text") { note = s }
            else if let a = j.s("action", "tool") { note = "正在 " + a }
            if j.s("phase") == "done", note.isEmpty { note = "" }
        case "lease":
            if let l = j.o("lease") { apply(lease: l) }
        default: break
        }
    }

    // MARK: 接管 / 交还

    func takeover() async {
        guard let model, !viewerId.isEmpty, !busy else { toast = "画面还没连上，稍等"; return }
        busy = true; defer { busy = false }
        do {
            let v = try await model.request("POST", HubPath.desktop + "/takeover", body: ["viewerId": viewerId, "reason": "手机接管"] as JObj, timeout: 15).value
            if let l = (v as? JObj)?.o("lease") { apply(lease: l) } else { holder = "human"; mine = true }
            Haptic.confirm()
        } catch { toast = error.localizedDescription }
    }

    func handback(force: Bool = false) async {
        guard let model, !busy else { return }
        busy = true; defer { busy = false }
        var body: JObj = ["viewerId": viewerId]
        if force { body["force"] = true }
        do {
            _ = try await model.request("POST", HubPath.desktop + "/handback", body: body, timeout: 15)
            holder = "agent"; mine = false
            Haptic.select()
        } catch { toast = error.localizedDescription }
    }

    // MARK: 输入（只在 mine 时发）

    func move(to p: CGPoint, mask: UInt8) {
        guard mine, let client else { return }
        cursor = p; hasCursor = true
        let x = Int(min(max(p.x, 0), 1) * (fbSize.width - 1)), y = Int(min(max(p.y, 0), 1) * (fbSize.height - 1))
        let key = CGPoint(x: x, y: y)
        if mask == lastMask, key == lastPointerSent { return }
        lastMask = mask; lastPointerSent = key
        client.pointer(x: x, y: y, mask: mask)
    }
    @ObservationIgnored private var lastMask: UInt8 = 0

    func scroll(up: Bool, notches: Int = 3) {
        guard mine, let client else { return }
        let x = Int(cursor.x * (fbSize.width - 1)), y = Int(cursor.y * (fbSize.height - 1))
        let m: UInt8 = up ? 8 : 16
        for _ in 0..<notches { client.pointer(x: x, y: y, mask: m); client.pointer(x: x, y: y, mask: 0) }
    }

    func press(_ sym: UInt32) {
        guard mine, let client else { return }
        client.key(sym, down: true); client.key(sym, down: false)
    }

    func type(_ text: String) {
        guard mine, let client else { return }
        for ch in text {
            for u in ch.unicodeScalars {
                if u == "\n" { press(0xFF0D); continue }
                let sym: UInt32 = u.value < 0x100 ? u.value : 0x0100_0000 + u.value
                client.key(sym, down: true); client.key(sym, down: false)
            }
        }
    }
}

// MARK: 界面

private struct DesktopCursor: View {
    private static let teal = Color(red: 0.125, green: 0.757, blue: 0.659)
    private static func arrow() -> Path {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: 0, y: 17))
            p.addLine(to: CGPoint(x: 4.5, y: 13))
            p.addLine(to: CGPoint(x: 7.5, y: 20))
            p.addLine(to: CGPoint(x: 10, y: 19))
            p.addLine(to: CGPoint(x: 7, y: 12.2))
            p.addLine(to: CGPoint(x: 12.5, y: 12.2))
            p.closeSubpath()
        }
    }
    var body: some View {
        Self.arrow().fill(.white)
            .overlay(Self.arrow().stroke(Color.black, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)))
            .frame(width: 13, height: 21, alignment: .topLeading)
            .shadow(color: Self.teal.opacity(0.9), radius: 5)
            .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
            .scaleEffect(1.25, anchor: .topLeading)
    }
}

struct HubDesktopView: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var d = HubDesktop()
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan = CGSize.zero
    @State private var panBase = CGSize.zero
    @State private var showUI = true
    @State private var typing = false
    @State private var typed = ""
    @State private var rightNext = false
    @State private var dragging = false
    @FocusState private var typeFocus: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in content(geo.size) }
                .ignoresSafeArea(edges: .bottom)
            if d.mine {
                RoundedRectangle(cornerRadius: 0).stroke(Color.red, lineWidth: 4).ignoresSafeArea().allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                if showUI { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer()
                if d.frame != nil, d.phase != .live { chip("连接中断，正在重连…", spinner: true) }
                if let t = d.toast { chip(t).onTapGesture { d.toast = nil }.task { try? await Task.sleep(nanoseconds: 4_000_000_000); d.toast = nil } }
                if showUI, !d.note.isEmpty, !d.mine { chip(d.note) }
                if showUI, d.phase == .live { controlBar }
            }
        }
        .task { d.start(hub) }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { d.stop(); UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: d.mine) { _, v in if v { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero } else { typing = false; typeFocus = false } }
    }

    // MARK: 画面区

    private func rects(_ box: CGSize) -> (origin: CGPoint, size: CGSize) {
        let aspect = max(d.fbSize.width, 1) / max(d.fbSize.height, 1)
        let fitW = min(box.width, box.height * aspect)
        let fitH = fitW / aspect
        let w = fitW * zoom, h = fitH * zoom
        return (CGPoint(x: box.width / 2 + pan.width - w / 2, y: box.height / 2 + pan.height - h / 2), CGSize(width: w, height: h))
    }

    @ViewBuilder
    private func content(_ box: CGSize) -> some View {
        if let img = d.frame {
            let r = rects(box)
            let cp = CGPoint(x: r.origin.x + d.cursor.x * r.size.width, y: r.origin.y + d.cursor.y * r.size.height)
            ZStack(alignment: .topLeading) {
                Image(uiImage: img).resizable().interpolation(.medium)
                    .frame(width: r.size.width, height: r.size.height)
                    .position(x: r.origin.x + r.size.width / 2, y: r.origin.y + r.size.height / 2)
                if d.hasCursor {
                    DesktopCursor().position(x: cp.x + 7, y: cp.y + 11)
                        .animation(dragging ? nil : .easeOut(duration: 0.15), value: d.cursor)
                }
            }
            .frame(width: box.width, height: box.height)
            .contentShape(Rectangle())
            .modifier(DesktopGestures(d: d, box: box, rects: rects, zoom: $zoom, zoomBase: $zoomBase, pan: $pan, panBase: $panBase,
                                      showUI: $showUI, rightNext: $rightNext, dragging: $dragging))
        } else {
            stateCard(box)
        }
    }

    @ViewBuilder
    private func stateCard(_ box: CGSize) -> some View {
        VStack(spacing: 14) {
            switch d.phase {
            case .stopped:
                Image(systemName: "desktopcomputer").font(.system(size: 38)).foregroundStyle(.white.opacity(0.7))
                Text("桌面没有运行").font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                if !d.blocker.isEmpty { Text(d.blocker).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center) }
                Button { Task { await d.startDesktop() } } label: {
                    Text(d.busy ? "启动中…" : "启动桌面").font(.system(size: 16, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 26).frame(height: 46).background(.white, in: Capsule())
                }.disabled(d.busy || !d.blocker.isEmpty)
                Text("空闲 30 分钟会自动停止；启动需要空闲内存 1.5GB 以上。").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).multilineTextAlignment(.center)
            case .failed(let m):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 34)).foregroundStyle(.white.opacity(0.7))
                Text(m).font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center).textSelection(.enabled)
                Text("会自动重试").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
            default:
                ProgressView().tint(.white)
                Text(d.phase == .loading ? "正在查看桌面状态…" : "正在连接桌面…").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 30)
        .frame(width: box.width, height: box.height)
    }

    // MARK: 顶栏 / 底栏

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { Haptic.tap(); dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
            }
            Spacer()
            HStack(spacing: 7) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(d.mine ? "你在控制" : (d.holder == "human" ? "别处在控制" : "Hermes 的桌面")).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                if d.phase == .live, d.fps > 0 { Text("\(d.fps) fps").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.55)) }
            }
            .padding(.horizontal, 14).frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private var dotColor: Color {
        if d.mine { return .red }
        switch d.phase {
        case .live: return Color(red: 0.2, green: 0.8, blue: 0.5)
        case .failed: return .red
        default: return .orange
        }
    }

    private func chip(_ t: String, spinner: Bool = false) -> some View {
        HStack(spacing: 8) {
            if spinner { ProgressView().controlSize(.small).tint(.white) }
            Text(t).font(.system(size: 14)).foregroundStyle(.white).lineLimit(2)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 8).padding(.horizontal, 20)
    }

    private var controlBar: some View {
        VStack(spacing: 8) {
            if d.mine {
                if typing {
                    HStack(spacing: 8) {
                        TextField("要输入的文字（中文也行）", text: $typed, axis: .vertical).lineLimit(1...3)
                            .focused($typeFocus).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(.horizontal, 14).padding(.vertical, 10).foregroundStyle(.white)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        barButton("发送", systemImage: "paperplane.fill") { d.type(typed); typed = ""; Haptic.tap() }
                    }
                    HStack(spacing: 8) {
                        barButton("回车", systemImage: "return") { d.press(0xFF0D) }
                        barButton("退格", systemImage: "delete.left") { d.press(0xFF08) }
                        barButton("Tab", systemImage: "arrow.right.to.line") { d.press(0xFF09) }
                        barButton("Esc", systemImage: "escape") { d.press(0xFF1B) }
                        barButton("←", systemImage: nil) { d.press(0xFF51) }
                        barButton("↑", systemImage: nil) { d.press(0xFF52) }
                        barButton("↓", systemImage: nil) { d.press(0xFF54) }
                        barButton("→", systemImage: nil) { d.press(0xFF53) }
                    }
                }
                HStack(spacing: 8) {
                    barButton(typing ? "收起键盘" : "键盘", systemImage: "keyboard") { typing.toggle(); typeFocus = typing }
                    barButton("上滚", systemImage: "chevron.up") { d.scroll(up: true) }
                    barButton("下滚", systemImage: "chevron.down") { d.scroll(up: false) }
                    barButton(rightNext ? "右键✓" : "右键", systemImage: "cursorarrow.click.2") { rightNext.toggle() }
                    barButton("交还", systemImage: "arrow.uturn.backward", prominent: true) { Task { await d.handback() } }
                }
            } else {
                HStack(spacing: 8) {
                    if d.holder == "human" {
                        Text("桌面正被别处接管").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                        barButton("强制交还", systemImage: "arrow.uturn.backward") { Task { await d.handback(force: true) } }
                    } else {
                        barButton(d.busy ? "接管中…" : "接管（我来操作）", systemImage: "hand.tap", prominent: true) { Task { await d.takeover() } }
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private func barButton(_ t: String, systemImage: String?, prominent: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: { Haptic.tap(); action() }) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 13, weight: .semibold)) }
                Text(t).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 12).frame(minWidth: 40).frame(height: 38)
            .background(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
        }.buttonStyle(.plain).disabled(d.busy)
    }
}

/// 手势：看画面时捏合缩放、双击复位、拖动平移、单击切换界面；接管时一指按住 = 鼠标左键（点一下 = 点击，拖动 = 拖拽）
private struct DesktopGestures: ViewModifier {
    let d: HubDesktop
    let box: CGSize
    let rects: (CGSize) -> (origin: CGPoint, size: CGSize)
    @Binding var zoom: CGFloat
    @Binding var zoomBase: CGFloat
    @Binding var pan: CGSize
    @Binding var panBase: CGSize
    @Binding var showUI: Bool
    @Binding var rightNext: Bool
    @Binding var dragging: Bool
    @State private var down = false
    @State private var mask: UInt8 = 1

    private func norm(_ p: CGPoint) -> CGPoint {
        let r = rects(box)
        return CGPoint(x: min(max((p.x - r.origin.x) / max(r.size.width, 1), 0), 1),
                       y: min(max((p.y - r.origin.y) / max(r.size.height, 1), 0), 1))
    }

    private func clampPan() {
        let r = rects(box)
        let mx = max(0, (r.size.width - box.width) / 2 + 60), my = max(0, (r.size.height - box.height) / 2 + 60)
        pan.width = min(max(pan.width, -mx), mx)
        pan.height = min(max(pan.height, -my), my)
    }

    func body(content: Content) -> some View {
        if d.mine {
            content.gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let p = norm(v.location)
                        if !down { down = true; dragging = true; mask = rightNext ? 4 : 1 }
                        d.move(to: p, mask: mask)
                    }
                    .onEnded { v in
                        d.move(to: norm(v.location), mask: 0)
                        down = false; dragging = false
                        if rightNext { rightNext = false }
                    }
            )
        } else {
            content
                .gesture(
                    MagnifyGesture()
                        .onChanged {
                            zoom = min(max(zoomBase * $0.magnification, 1), 5)
                            if zoom <= 1.001 { pan = .zero; panBase = .zero } else { clampPan() }
                        }
                        .onEnded { _ in zoomBase = zoom }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { v in
                            guard zoom > 1 else { return }
                            pan = CGSize(width: panBase.width + v.translation.width, height: panBase.height + v.translation.height)
                            clampPan()
                        }
                        .onEnded { _ in panBase = pan }
                )
                .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero } }
                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { showUI.toggle() } }
        }
    }
}

import SwiftUI
import UIKit

// 云端桌面画面：只负责“看”——渲染 Hermes 正在操作的 Linux 桌面和他的光标，操控本身是后端的事。
//
// 后端画面接口（按契约写，后端还没上线）：
//   WebSocket  GET /api/hermes/desktop/ws   （带 Authorization: Bearer，走内置 Tailscale）
//   服务端 → 客户端
//     二进制消息：一帧完整桌面截图（JPEG / PNG / WebP 均可，建议 JPEG q≈60，10–30 fps，客户端只显示最新一帧、旧帧直接丢弃）
//     文字消息（JSON）：
//       {"type":"hello","width":1280,"height":720}                  桌面分辨率（可选，没有就用第一帧的尺寸）
//       {"type":"cursor","x":640,"y":360,"click":false,"label":"点击「登录」"}
//            x / y 是桌面像素坐标；两个都 ≤ 1 时按 0…1 的比例处理。click=true 时光标处冒一圈涟漪。光标位置客户端自己做插值，
//            所以后端只在光标变化时发就行，不必每帧都发。
//       {"type":"status","text":"正在登录网页…"}                    底部显示的一句话
//       {"type":"frame","data":"<base64 图片>"}                     不方便发二进制时的替代
//   客户端 → 服务端：只在连上时发一次 {"type":"hello","client":"LunoX","want":"desktop","maxFps":30}。

@MainActor @Observable
final class HubDesktop {
    enum State: Equatable { case idle, connecting, live, failed(String) }

    var state: State = .idle
    var frame: UIImage?
    var screen = CGSize(width: 1280, height: 720)
    /// 光标位置，0…1 的比例（相对桌面画面）
    var cursor = CGPoint(x: 0.5, y: 0.5)
    var hasCursor = false
    var clickTick = 0
    var note = ""
    var fps = 0

    @ObservationIgnored private weak var model: HubModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var decoding = false
    @ObservationIgnored private var queued: Data?

    func start(_ model: HubModel) {
        self.model = model
        guard task == nil else { return }
        task = Task { [weak self] in await self?.loop() }
    }

    func stop() {
        task?.cancel(); task = nil
        queued = nil
        state = .idle
        fps = 0
    }

    private func loop() async {
        var delay: UInt64 = 1
        while !Task.isCancelled {
            do {
                try await connectOnce()
                delay = 1
            } catch {
                if Task.isCancelled { break }
                state = .failed(HubNet.friendly(error).localizedDescription)
            }
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 8)
        }
    }

    private func wsURL() throws -> URL {
        guard let model else { throw HubError("未就绪") }
        var s = model.baseText
        guard !s.isEmpty else { throw HubError("还没填后端地址（设置里填）") }
        if s.hasPrefix("https://") { s = "wss://" + s.dropFirst(8) }
        else if s.hasPrefix("http://") { s = "ws://" + s.dropFirst(7) }
        guard let u = URL(string: s + HubPath.desktopWS) else { throw HubError("后端地址无效") }
        return u
    }

    private func connectOnce() async throws {
        guard let model else { return }
        state = .connecting
        var req = URLRequest(url: try wsURL())
        if !model.token.isEmpty { req.setValue("Bearer " + model.token, forHTTPHeaderField: "Authorization") }
        let t = HubNet.session(for: model.baseText).webSocketTask(with: req)
        t.maximumMessageSize = 16 * 1024 * 1024
        t.resume()
        defer { t.cancel(with: .goingAway, reason: nil) }
        try await t.send(.string("{\"type\":\"hello\",\"client\":\"LunoX\",\"want\":\"desktop\",\"maxFps\":30}"))

        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.fps = self.frames
                self.frames = 0
            }
        }
        defer { ticker.cancel() }

        while !Task.isCancelled {
            let m = try await t.receive()
            switch m {
            case .data(let d): push(d)
            case .string(let s): handle(s)
            @unknown default: break
            }
        }
    }

    // MARK: 画面（只解码最新一帧，来不及的旧帧直接丢）

    private func push(_ d: Data) {
        if decoding { queued = d; return }
        decoding = true
        Task { await decodeLoop(d) }
    }

    private func decodeLoop(_ first: Data) async {
        var next: Data? = first
        while let d = next {
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let i = UIImage(data: d) else { return nil }
                return await i.byPreparingForDisplay() ?? i
            }.value
            if let img {
                frame = img
                if img.size.width > 1, img.size.height > 1 { screen = img.size }
                frames += 1
                if state != .live { state = .live }
            }
            next = queued
            queued = nil
        }
        decoding = false
    }

    private func num(_ j: JObj, _ k: String) -> Double? {
        if let n = j[k] as? NSNumber { return n.doubleValue }
        if let s = j[k] as? String { return Double(s) }
        return nil
    }

    private func handle(_ s: String) {
        guard let j = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? JObj else { return }
        switch j.s("type") ?? "" {
        case "hello", "screen":
            if let w = num(j, "width"), let h = num(j, "height"), w > 1, h > 1 { screen = CGSize(width: w, height: h) }
            if state != .live, frame == nil { state = .connecting }
        case "cursor":
            guard let x = num(j, "x"), let y = num(j, "y") else { return }
            let p: CGPoint = (x <= 1 && y <= 1) ? CGPoint(x: x, y: y)
                : CGPoint(x: x / max(screen.width, 1), y: y / max(screen.height, 1))
            cursor = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
            hasCursor = true
            if j.b("click") == true { clickTick += 1 }
            if let l = j.s("label"), !l.isEmpty { note = l }
        case "status":
            note = j.s("text", "message") ?? ""
        case "frame":
            if let b = j.s("data"), let d = Data(base64Encoded: b) { push(d) }
        default: break
        }
    }
}

// MARK: 界面

private struct DesktopCursor: View {
    private static let teal = Color(red: 0.125, green: 0.757, blue: 0.659)
    var body: some View {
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
        .fill(.white)
        .overlay {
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
            .stroke(Color.black, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
        }
        .frame(width: 13, height: 21, alignment: .topLeading)
        .shadow(color: Self.teal.opacity(0.9), radius: 5)
        .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
        .scaleEffect(1.25, anchor: .topLeading)
    }
}

private struct DesktopRipple: View {
    @State private var on = false
    var body: some View {
        Circle()
            .stroke(Color(red: 0.125, green: 0.757, blue: 0.659), lineWidth: 2.5)
            .frame(width: 44, height: 44)
            .scaleEffect(on ? 1 : 0.2)
            .opacity(on ? 0 : 0.95)
            .onAppear { withAnimation(.easeOut(duration: 0.5)) { on = true } }
            .allowsHitTesting(false)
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                content(geo.size)
            }
            .ignoresSafeArea(edges: .bottom)
            VStack(spacing: 0) {
                if showUI { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer()
                if d.frame != nil, d.state != .live { reconnectChip }
                if showUI, !d.note.isEmpty { noteChip.transition(.opacity) }
            }
        }
        .statusBarHidden(false)
        .task { d.start(hub) }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { d.stop(); UIApplication.shared.isIdleTimerDisabled = false }
    }

    // 画面 + 光标
    @ViewBuilder
    private func content(_ box: CGSize) -> some View {
        if let img = d.frame {
            let aspect = max(d.screen.width, 1) / max(d.screen.height, 1)
            let fitW = min(box.width, box.height * aspect)
            let fitH = fitW / aspect
            let w = fitW * zoom, h = fitH * zoom
            let origin = CGPoint(x: box.width / 2 + pan.width - w / 2, y: box.height / 2 + pan.height - h / 2)
            let cp = CGPoint(x: origin.x + d.cursor.x * w, y: origin.y + d.cursor.y * h)
            ZStack(alignment: .topLeading) {
                Image(uiImage: img)
                    .resizable().interpolation(.medium)
                    .frame(width: w, height: h)
                    .position(x: origin.x + w / 2, y: origin.y + h / 2)
                if d.hasCursor {
                    if d.clickTick > 0 {
                        DesktopRipple().id(d.clickTick).position(cp)
                    }
                    DesktopCursor().position(x: cp.x + 7, y: cp.y + 11)
                }
            }
            .animation(.easeOut(duration: 0.14), value: d.cursor)
            .frame(width: box.width, height: box.height)
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged {
                        zoom = min(max(zoomBase * $0.magnification, 1), 5)
                        if zoom <= 1.001 { pan = .zero; panBase = .zero } else { clampPan(fitW, fitH, box) }
                    }
                    .onEnded { _ in zoomBase = zoom }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { v in
                        guard zoom > 1 else { return }
                        pan = CGSize(width: panBase.width + v.translation.width, height: panBase.height + v.translation.height)
                        clampPan(fitW, fitH, box)
                    }
                    .onEnded { _ in panBase = pan }
            )
            .onTapGesture(count: 2) {
                withAnimation(.snappy) { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero }
            }
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { showUI.toggle() } }
        } else {
            VStack(spacing: 14) {
                if case .failed(let m) = d.state {
                    Image(systemName: "desktopcomputer.trianglebadge.exclamationmark").font(.system(size: 36)).foregroundStyle(.white.opacity(0.7))
                    Text(m).font(.system(size: 14)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                    Text("会自动重连。后端需要提供 \(HubPath.desktopWS)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                } else {
                    ProgressView().tint(.white)
                    Text("正在连接桌面…").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(.horizontal, 30)
            .frame(width: box.width, height: box.height)
        }
    }

    private func clampPan(_ fw: CGFloat, _ fh: CGFloat, _ box: CGSize) {
        let mx = max(0, (fw * zoom - box.width) / 2 + 60)
        let my = max(0, (fh * zoom - box.height) / 2 + 60)
        pan.width = min(max(pan.width, -mx), mx)
        pan.height = min(max(pan.height, -my), my)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { Haptic.tap(); dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
            }
            Spacer()
            HStack(spacing: 7) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text("Hermes 的桌面").font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                if d.state == .live, d.fps > 0 {
                    Text("\(d.fps) fps").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 14).frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private var dotColor: Color {
        switch d.state {
        case .live: return Color(red: 0.2, green: 0.8, blue: 0.5)
        case .failed: return .red
        default: return .orange
        }
    }

    private var reconnectChip: some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small).tint(.white); Text("连接中断，正在重连…").font(.system(size: 13)).foregroundStyle(.white) }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 10)
    }

    private var noteChip: some View {
        Text(d.note).font(.system(size: 14)).foregroundStyle(.white).lineLimit(2)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 26).padding(.horizontal, 20)
            .transition(.opacity)
    }
}

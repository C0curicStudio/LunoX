import SwiftUI
import UIKit

/// 云端 Linux 桌面：实时看 Agent 操作，可切到“接管”自己点
/// 手势：单击=左键（连点=双击）  长按=右键  单指拖=拖拽  双指捏合=放大  放大后双指拖=移动画面  未放大时双指上下拖=滚轮
struct DesktopView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var vSize
    @AppStorage("desktop.landscape") private var preferLandscape = false
    @State private var typing = ""
    @State private var rightClick = false
    @FocusState private var kb: Bool
    @State private var pulse = false
    @State private var warn = ""
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var chrome = true
    @State private var lastTap: (CGPoint, Date)?

    private var session: DesktopSession { store.desktop }
    private var provider: Provider? { store.provider }
    private var landscape: Bool { vSize == .compact }
    private var canControl: Bool {
        if session.viewOnly { return false }
        if case .live = session.phase { return true }
        return false
    }

    var body: some View {
        Group {
            if landscape { landscapeBody } else { portraitBody }
        }
        .defersSystemGestures(on: .all)
        .overlay(alignment: .bottom) {
            TextField("", text: $typing).focused($kb).opacity(0.01).frame(width: 1, height: 1).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        .onChange(of: typing) { old, new in
            if new.count > old.count, new.hasPrefix(old) { session.type(String(new.dropFirst(old.count))) }
            else if new.count < old.count { session.key(0xFF08) }
            if new.count > 40 { typing = "" }
        }
        .onChange(of: scenePhase) { _, p in if p == .active { session.reconnectIfNeeded() } }
        .onAppear {
            session.ensureConnected { connect() }
            if preferLandscape && !landscape { setOrientation(true) }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true }
        }
        .onDisappear {
            session.pause()
            if landscape { setOrientation(false) }
        }
    }

    // MARK: 竖屏 / 横屏布局

    private var portraitBody: some View {
        VStack(spacing: 0) {
            topBar
            screen
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay { glow }
                .overlay(alignment: .top) { hud }
                .padding(.horizontal, 12)
            if canControl { controls(vertical: false) }
            else { Color.clear.frame(height: 12) }
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private var landscapeBody: some View {
        HStack(spacing: 0) {
            screen
                .overlay { glow }
                .overlay(alignment: .top) { hud }
                .overlay(alignment: .topLeading) { landscapeBar }
            if canControl && chrome { controls(vertical: true) }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }

    private var landscapeBar: some View {
        HStack(spacing: 8) {
            if chrome {
                circleButton("chevron.down") { close() }
                Text(statusText).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    .padding(.horizontal, 12).frame(height: 36).glass(Capsule())
                    .frame(maxWidth: 260, alignment: .leading)
                actionButtons
                circleButton("eye.slash") { withAnimation(.snappy) { chrome = false } }
            } else {
                circleButton("chevron.right") { withAnimation(.snappy) { chrome = true } }.opacity(0.6)
            }
        }
        .padding(8)
    }

    private func circleButton(_ icon: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: 36, height: 36).glass(Circle(), interactive: true).contentShape(Circle())
        }.buttonStyle(PressStyle())
    }

    // agent 正在干活时：桌面四周流光 + 顶部显示它刚做的动作
    private var agentActive: Bool { store.isStreaming }

    private var agentLine: String {
        guard let m = store.current?.messages.last(where: { $0.role == .assistant }) else { return "" }
        if let r = m.reasoning.split(separator: "\n").last { return String(r) }
        if let t = m.text.split(separator: "\n").last { return String(t.prefix(60)) }
        return ""
    }

    private var glow: some View {
        RoundedRectangle(cornerRadius: landscape ? 0 : 18, style: .continuous)
            .strokeBorder(LinearGradient(colors: [Theme.accent, .cyan, .purple, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: pulse ? 4 : 2)
            .blur(radius: pulse ? 4 : 1)
            .opacity(agentActive ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: agentActive)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var hud: some View {
        if agentActive {
            HStack(spacing: 8) {
                LunosMark(size: 18)
                Text(agentLine.isEmpty ? "agent 正在操作…" : agentLine).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 32).glass(Capsule())
            .padding(.top, landscape ? 52 : 8).padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    // MARK: 连接

    /// 手动填了 VNC 地址就用它；否则走 agent-hub 管理接口（开桌面、令牌、接管/归还）
    private var hubClient: HubClient? { HubClient(provider) }
    private var canConnect: Bool { provider?.desktopURL.isEmpty == false || hubClient != nil }

    private func connect() {
        warn = ""
        guard let p = provider else { return }
        if !p.desktopURL.isEmpty { session.connect(address: p.desktopURL, password: p.desktopPass) }
        else if let c = hubClient { session.connectHub(c) }
    }

    private func reconnect() {
        session.disconnect(keepFrame: true)   // 保留最后一帧，重连期间不黑屏
        connect()
    }

    private func close() {
        if landscape { setOrientation(false) }
        dismiss()
    }

    private func toggleControl() {
        let want = session.viewOnly
        Task {
            if let err = await session.setControl(want) { warn = err; Haptic.error() }
            else { warn = ""; if !want { kb = false } }
        }
    }

    private func setOrientation(_ wantLandscape: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: wantLandscape ? .landscapeRight : .portrait)) { _ in }
    }

    private func rotate() {
        let want = !landscape
        preferLandscape = want
        setOrientation(want)
    }

    // MARK: 顶栏

    private var actionButtons: some View {
        HStack(spacing: 0) {
            Button {
                Haptic.tap()
                if session.hubMode { toggleControl() }
                else { withAnimation(.snappy) { session.viewOnly.toggle(); if session.viewOnly { kb = false } } }
            } label: {
                Image(systemName: session.viewOnly ? "eye" : "hand.tap").font(.system(size: 18))
                    .foregroundStyle(session.viewOnly ? Theme.text : Theme.accent).frame(width: 38, height: 38)
            }.buttonStyle(PressStyle())
            Button { Haptic.tap(); rotate() } label: {
                Image(systemName: landscape ? "iphone" : "iphone.landscape").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 38, height: 38)
            }.buttonStyle(PressStyle())
            Button { Haptic.tap(); reconnect() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 38, height: 38)
            }.buttonStyle(PressStyle())
        }
        .padding(.horizontal, 4).frame(height: landscape ? 36 : 42).glass(Capsule(), interactive: true)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { Haptic.tap(); close() } label: {
                Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 42, height: 42).glass(Circle(), interactive: true).contentShape(Circle())
            }.buttonStyle(PressStyle())
            VStack(alignment: .leading, spacing: 1) {
                Text("云端桌面").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Text(statusText).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            actionButtons
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var statusText: String {
        switch session.phase {
        case .idle: return canConnect ? "未连接" : "还没连接云端"
        case .connecting: return session.frame == nil ? "连接中…" : "重连中…"
        case .live:
            if !warn.isEmpty { return warn }
            if session.hubMode { return session.viewOnly ? "只看（点手势图标接管，agent 会暂停操作）" : "接管中（再点一次还给 agent）" }
            return session.viewOnly ? "只看（点手势图标可接管）" : "接管中"
        case .failed: return "连接断开"
        }
    }

    // MARK: 桌面画面 + 手势

    private var screen: some View {
        ZStack {
            (landscape ? Color.black : Theme.userBubble.opacity(0.5))
            content
        }
    }

    @ViewBuilder private var content: some View {
        if let img = session.frame {
            GeometryReader { geo in
                let box = geo.size
                let imgSize = CGSize(width: img.width, height: img.height)
                let fit = fitRect(img: imgSize, in: box)
                ZStack {
                    Image(decorative: img, scale: 1).resizable().interpolation(zoom > 1.5 ? .high : .medium)
                        .frame(width: fit.width, height: fit.height)
                        .scaleEffect(zoom)
                        .offset(pan)
                        .position(x: box.width / 2, y: box.height / 2)
                    TouchLayer(
                        canControl: canControl,
                        zoomed: zoom > 1.01,
                        onTap: { tap($0, box: box, fit: fit, img: imgSize) },
                        onLong: { p in
                            guard canControl else { return }
                            Haptic.press(); session.click(map(p, box: box, fit: fit, img: imgSize), button: 4)
                        },
                        onDrag: { p, down in
                            session.pointer(map(p, box: box, fit: fit, img: imgSize), buttons: down ? (rightClick ? 4 : 1) : 0)
                            if !down { rightClick = false }
                        },
                        onPan: { d in pan = clampPan(CGSize(width: pan.width + d.width, height: pan.height + d.height), box: box, fit: fit, zoom: zoom) },
                        onScroll: { up, p in session.wheel(up: up, at: map(p, box: box, fit: fit, img: imgSize)) },
                        onPinch: { f, p in pinch(f, at: p, box: box, fit: fit) }
                    )
                }
                .clipped()
            }
            .overlay(alignment: .bottomTrailing) { zoomBadge }
            .overlay {
                if session.phase == .connecting { ProgressView().controlSize(.large).padding(18).glass(Circle()).allowsHitTesting(false) }
            }
            .overlay(alignment: .bottom) { failedBanner }
        } else {
            VStack(spacing: 14) {
                switch session.phase {
                case .connecting:
                    ProgressView()
                    Text("连接中…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                case .failed(let m):
                    Image(systemName: "display.trianglebadge.exclamationmark").font(.system(size: 30)).foregroundStyle(Theme.secondary)
                    Text(m).font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button("重试") { connect() }.buttonStyle(.borderedProminent)
                default:
                    Image(systemName: "display").font(.system(size: 30)).foregroundStyle(Theme.secondary)
                    Text(canConnect ? "未连接" : "先在 云端连接 里添加 agent-hub 地址")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                }
            }
        }
    }

    @ViewBuilder private var failedBanner: some View {
        if case .failed(let m) = session.phase {
            HStack(spacing: 10) {
                Text(m).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(1)
                Button("重连") { Haptic.tap(); reconnect() }.font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 14).frame(height: 36).glass(Capsule(), interactive: true).padding(10)
        }
    }

    @ViewBuilder private var zoomBadge: some View {
        if zoom > 1.01 {
            Button { Haptic.tap(); withAnimation(.snappy) { zoom = 1; pan = .zero } } label: {
                Text(String(format: "%.1f× 还原", zoom)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).frame(height: 30).glass(Capsule(), interactive: true)
            }.buttonStyle(PressStyle()).padding(10)
        }
    }

    private func tap(_ p: CGPoint, box: CGSize, fit: CGSize, img: CGSize) {
        guard canControl else { return }
        // 连点时把第二下吸到第一下的位置，保证桌面认成双击
        var loc = p
        if case let (q, t)? = lastTap, Date().timeIntervalSince(t) < 0.4, hypot(q.x - p.x, q.y - p.y) < 22 { loc = q }
        lastTap = (loc, Date())
        let pt = map(loc, box: box, fit: fit, img: img)
        if rightClick { session.click(pt, button: 4); rightClick = false }
        else { session.click(pt) }
        Haptic.tick()
    }

    private func pinch(_ f: CGFloat, at p: CGPoint, box: CGSize, fit: CGSize) {
        let new = min(4, max(1, zoom * f))
        let k = new / zoom
        let a = CGSize(width: p.x - box.width / 2, height: p.y - box.height / 2)
        // 以手指位置为中心缩放
        let o = CGSize(width: a.width - (a.width - pan.width) * k, height: a.height - (a.height - pan.height) * k)
        zoom = new
        pan = new <= 1.001 ? .zero : clampPan(o, box: box, fit: fit, zoom: new)
    }

    private func clampPan(_ o: CGSize, box: CGSize, fit: CGSize, zoom: CGFloat) -> CGSize {
        let mx = max(0, (fit.width * zoom - box.width) / 2), my = max(0, (fit.height * zoom - box.height) / 2)
        return CGSize(width: min(mx, max(-mx, o.width)), height: min(my, max(-my, o.height)))
    }

    private func fitRect(img: CGSize, in box: CGSize) -> CGSize {
        guard img.width > 0, img.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width / img.width, box.height / img.height)
        return CGSize(width: img.width * s, height: img.height * s)
    }

    /// 屏幕上的触点 → 桌面像素（先去掉缩放和平移）
    private func map(_ loc: CGPoint, box: CGSize, fit: CGSize, img: CGSize) -> CGPoint {
        guard fit.width > 0, fit.height > 0 else { return .zero }
        let bx = (loc.x - box.width / 2 - pan.width) / zoom + box.width / 2
        let by = (loc.y - box.height / 2 - pan.height) / zoom + box.height / 2
        let x = (bx - (box.width - fit.width) / 2) / fit.width * img.width
        let y = (by - (box.height - fit.height) / 2) / fit.height * img.height
        return CGPoint(x: max(0, min(img.width - 1, x)), y: max(0, min(img.height - 1, y)))
    }

    // MARK: 控制条

    private func controls(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ctl("keyboard", "键盘", vertical) { kb = true }
            ctl("return", "回车", vertical) { session.key(0xFF0D) }
            ctl("escape", "Esc", vertical) { session.key(0xFF1B) }
            ctl("arrow.right.to.line", "Tab", vertical) { session.key(0xFF09) }
            ctl("cursorarrow.click.2", rightClick ? "右键✓" : "右键", vertical) { rightClick.toggle() }
            ctl("arrow.up", "上滚", vertical) { session.wheel(up: true, at: center) }
            ctl("arrow.down", "下滚", vertical) { session.wheel(up: false, at: center) }
        }
        .padding(6)
        .glass(vertical ? AnyShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) : AnyShape(Capsule()), interactive: true)
        .padding(.horizontal, vertical ? 6 : 12).padding(.vertical, 8)
    }

    private var center: CGPoint { CGPoint(x: session.pixelSize.width / 2, y: session.pixelSize.height / 2) }

    private func ctl(_ icon: String, _ title: String, _ vertical: Bool, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: vertical ? 15 : 17))
                Text(title).font(.system(size: 10))
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
            .frame(width: vertical ? 50 : nil, height: vertical ? nil : 40)
        }.buttonStyle(PressStyle())
    }
}

/// UIKit 手势层：系统识别器自带防抖（移动 10pt 以内算点击），捏合/双指后短暂屏蔽点击，避免误触
private struct TouchLayer: UIViewRepresentable {
    var canControl: Bool
    var zoomed: Bool
    var onTap: (CGPoint) -> Void
    var onLong: (CGPoint) -> Void
    var onDrag: (CGPoint, Bool) -> Void          // 位置，是否按下
    var onPan: (CGSize) -> Void                  // 画面平移增量
    var onScroll: (Bool, CGPoint) -> Void        // 向上？，位置
    var onPinch: (CGFloat, CGPoint) -> Void      // 缩放增量，中心

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = true
        let c = context.coordinator
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.long(_:)))
        long.minimumPressDuration = 0.45
        long.allowableMovement = 10
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        tap.require(toFail: long)
        let pan1 = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan1(_:)))
        pan1.maximumNumberOfTouches = 1
        let pan2 = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan2(_:)))
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        for g in [long, tap, pan1, pan2, pinch] as [UIGestureRecognizer] { g.delegate = c; v.addGestureRecognizer(g) }
        c.pan2 = pan2
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TouchLayer
        weak var pan2: UIPanGestureRecognizer?
        private var quietUntil = Date.distantPast
        private var scrollAcc: CGFloat = 0
        private var dragging = false

        init(_ p: TouchLayer) { parent = p }

        private func quiet() { quietUntil = Date().addingTimeInterval(0.3) }
        private var isQuiet: Bool { Date() < quietUntil }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard g.state == .ended, !isQuiet, let v = g.view else { return }
            parent.onTap(g.location(in: v))
        }

        @objc func long(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, !isQuiet, let v = g.view else { return }
            parent.onLong(g.location(in: v))
        }

        @objc func pan1(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            let loc = g.location(in: v)
            switch g.state {
            case .began:
                if parent.canControl {
                    // 从手指按下的位置开始拖，而不是滑出 10pt 后的位置
                    let t = g.translation(in: v)
                    dragging = true
                    parent.onDrag(CGPoint(x: loc.x - t.x, y: loc.y - t.y), true)
                    parent.onDrag(loc, true)
                } else if parent.zoomed {
                    parent.onPan(CGSize(width: g.translation(in: v).x, height: g.translation(in: v).y))
                    g.setTranslation(.zero, in: v)
                }
            case .changed:
                if dragging { parent.onDrag(loc, true) }
                else if parent.zoomed {
                    let t = g.translation(in: v)
                    parent.onPan(CGSize(width: t.x, height: t.y))
                    g.setTranslation(.zero, in: v)
                }
            default:
                if dragging { parent.onDrag(loc, false); dragging = false }
                quiet()
            }
        }

        @objc func pan2(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            let t = g.translation(in: v)
            switch g.state {
            case .began, .changed:
                if parent.zoomed {
                    parent.onPan(CGSize(width: t.x, height: t.y))
                    g.setTranslation(.zero, in: v)
                } else if parent.canControl {
                    scrollAcc += t.y
                    g.setTranslation(.zero, in: v)
                    while abs(scrollAcc) >= 24 {
                        // 手指往下拖 = 内容往下走 = 滚轮向上（和手机滑动习惯一致）
                        parent.onScroll(scrollAcc > 0, g.location(in: v))
                        scrollAcc -= scrollAcc > 0 ? 24 : -24
                    }
                }
            default:
                scrollAcc = 0
                quiet()
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard let v = g.view else { return }
            switch g.state {
            case .began, .changed:
                parent.onPinch(g.scale, g.location(in: v))
                g.scale = 1
            default:
                quiet()
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool {
            let pair = [g, o]
            return pair.contains { $0 is UIPinchGestureRecognizer } && pair.contains { $0 === pan2 }
        }
    }
}

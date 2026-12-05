import SwiftUI

/// 云端 Linux 桌面：实时看 Agent 操作，可切到“接管”自己点
struct DesktopView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var session = DesktopSession()
    @State private var typing = ""
    @State private var rightClick = false
    @FocusState private var kb: Bool
    @State private var dragging = false
    @State private var pulse = false
    @State private var retries = 0
    @State private var showPlatforms = false
    @State private var shot: UIImage?

    private var provider: Provider? { store.hubProvider ?? store.provider }

    /// 桌面地址：设置里手动填了就用；没填就用云端自带桌面的观看接口（WebSocket 里跑 RFB，和 noVNC 同一种）
    private var address: String? {
        if let d = provider?.desktopURL, !d.isEmpty { return d }
        guard let c = HubClient(provider) else { return nil }
        return c.root.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://") + "/api/hermes/desktop/observe"
    }

    /// 云桌面没在运行就先启动（它不用时会停掉省内存）
    private func ensureRunning(_ c: HubClient) async {
        if let d = try? await c.ok("GET", "/api/hermes/desktop/status"), let o = J.parse(d) as? [String: Any] {
            if let r = o["running"] as? Bool, r { return }
            if let st = J.pick(o, ["state", "status"])?.lowercased(), ["running", "up", "ready", "started", "on", "active"].contains(st) { return }
        }
        _ = try? await c.ok("POST", "/api/hermes/desktop/start", body: [String: String](), timeout: 40)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                Theme.userBubble.opacity(0.5)
                content
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { glow }
            .overlay(alignment: .top) { hud }
            .padding(.horizontal, 12)
            if !session.viewOnly, case .live = session.phase { controls }
            else { Color.clear.frame(height: 12) }
        }
        .background(Theme.bg.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            TextField("", text: $typing).focused($kb).opacity(0.01).frame(width: 1, height: 1).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        .onChange(of: typing) { old, new in
            if new.count > old.count, new.hasPrefix(old) { session.type(String(new.dropFirst(old.count))) }
            else if new.count < old.count { session.key(0xFF08) }
            if new.count > 40 { typing = "" }
        }
        .onAppear {
            connect()
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true }
        }
        .onDisappear { session.disconnect() }
        // 画面没连上时：每 2 秒取一张服务器截图（只读），连上后自动停止
        .task(id: String(describing: session.phase)) {
            guard session.frame == nil, let c = HubClient(provider) else { shot = nil; return }
            while !Task.isCancelled {
                if let r = try? await c.send("GET", "/api/desktop/screenshot?scale=0.6", timeout: 10), r.status == 200, let img = UIImage(data: r.data) { shot = img }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        // 断线自动重连（最多 5 次，间隔逐次拉长）
        .onChange(of: session.phase) { _, ph in
            if ph == .live { retries = 0 }
            if case .failed = ph, retries < 5 {
                retries += 1
                let n = retries
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(n) * 2_000_000_000)
                    if case .failed = session.phase { connect() }
                }
            }
        }
        .sheet(isPresented: $showPlatforms) {
            PlatformsSheet { p in
                UIPasteboard.general.string = p.url
                Task {
                    // 优先用服务器接口让云桌面的浏览器直接打开；不行再用键盘输入
                    if let c = HubClient(provider), (try? await c.ok("POST", "/api/desktop/open", body: ["url": p.url])) != nil {
                        store.notice = "已让云桌面打开 \(p.name)"
                    } else if case .live = session.phase {
                        withAnimation(.snappy) { session.viewOnly = false }; session.openURL(p.url)
                    } else { store.notice = "桌面还没连上，网址已复制" }
                }
            }
        }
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
        RoundedRectangle(cornerRadius: 18, style: .continuous)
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
            .padding(.top, 8).padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    private func connect() {
        guard let a = address else { return }
        let manual = provider?.desktopURL.isEmpty == false
        Task {
            if !manual, let c = HubClient(provider) { await ensureRunning(c) }
            session.connect(address: a, password: String((provider?.desktopPass ?? "").prefix(8)))
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { Haptic.tap(); dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 42, height: 42).glass(Circle(), interactive: true).contentShape(Circle())
            }.buttonStyle(PressStyle())
            VStack(alignment: .leading, spacing: 1) {
                Text("云端桌面").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Text(statusText).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button { Haptic.tap(); withAnimation(.snappy) { session.viewOnly.toggle(); if session.viewOnly { kb = false } } } label: {
                    Image(systemName: session.viewOnly ? "eye" : "hand.tap").font(.system(size: 19))
                        .foregroundStyle(session.viewOnly ? Theme.text : Theme.accent).frame(width: 40, height: 40)
                }.buttonStyle(PressStyle())
                Button { Haptic.tap(); session.disconnect(); Task { if let c = HubClient(provider) { _ = try? await c.ok("POST", "/api/hermes/desktop/stop", body: [String: String]()); store.notice = "云桌面已停止（省内存），再点刷新会重新启动" } } } label: {
                    Image(systemName: "power").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 40, height: 40)
                }.buttonStyle(PressStyle())
                Button { Haptic.tap(); showPlatforms = true } label: {
                    Image(systemName: "list.bullet.rectangle").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 40, height: 40)
                }.buttonStyle(PressStyle())
                Button { Haptic.tap(); retries = 0; session.disconnect(); connect() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 40, height: 40)
                }.buttonStyle(PressStyle())
            }
            .padding(.horizontal, 4).frame(height: 42).glass(Capsule(), interactive: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var statusText: String {
        switch session.phase {
        case .idle: return address != nil ? "未连接" : "还没设置桌面地址"
        case .connecting: return "连接中…"
        case .live: return session.viewOnly ? "只看（点右上角手势图标可接管）" : "接管中"
        case .failed: return "连接失败"
        }
    }

    @ViewBuilder private var content: some View {
        if let img = session.frame {
            GeometryReader { geo in
                let fit = fitRect(img: CGSize(width: img.width, height: img.height), in: geo.size)
                Image(decorative: img, scale: 1).resizable().interpolation(.medium)
                    .frame(width: fit.width, height: fit.height).position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .gesture(drag(fit: fit, img: CGSize(width: img.width, height: img.height)))
            }
        } else {
            VStack(spacing: 14) {
                if let shot {
                    Image(uiImage: shot).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text("实时连接未建立，显示的是服务器截图（只读，每 2 秒刷新）").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                switch session.phase {
                case .connecting: ProgressView()
                case .failed(let m):
                    Image(systemName: "display.trianglebadge.exclamationmark").font(.system(size: 30)).foregroundStyle(Theme.secondary)
                    Text(m).font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button("重试") { connect() }.buttonStyle(.borderedProminent)
                default:
                    Image(systemName: "display").font(.system(size: 30)).foregroundStyle(Theme.secondary)
                    Text(address != nil ? "未连接" : "在 云端连接 › 高级设置 里填桌面（VNC）地址")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                }
            }
        }
    }

    private func fitRect(img: CGSize, in box: CGSize) -> CGSize {
        guard img.width > 0, img.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width / img.width, box.height / img.height)
        return CGSize(width: img.width * s, height: img.height * s)
    }

    private func drag(fit: CGSize, img: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard !session.viewOnly else { return }
                let p = map(v.location, fit: fit, img: img)
                if !dragging { dragging = true; session.pointer(p, buttons: rightClick ? 4 : 1) }
                else { session.pointer(p, buttons: rightClick ? 4 : 1) }
            }
            .onEnded { v in
                guard !session.viewOnly else { return }
                session.pointer(map(v.location, fit: fit, img: img), buttons: 0)
                dragging = false; rightClick = false
            }
    }

    private func map(_ loc: CGPoint, fit: CGSize, img: CGSize) -> CGPoint {
        CGPoint(x: max(0, min(img.width - 1, loc.x / fit.width * img.width)), y: max(0, min(img.height - 1, loc.y / fit.height * img.height)))
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ctl("keyboard", "键盘") { kb = true }
            ctl("return", "回车") { session.key(0xFF0D) }
            ctl("escape", "Esc") { session.key(0xFF1B) }
            ctl("arrow.right.to.line", "Tab") { session.key(0xFF09) }
            ctl("cursorarrow.click.2", rightClick ? "右键✓" : "右键") { rightClick.toggle() }
            ctl("arrow.up", "上滚") { session.wheel(up: true, at: center) }
            ctl("arrow.down", "下滚") { session.wheel(up: false, at: center) }
        }
        .padding(.horizontal, 6).padding(.vertical, 6).glass(Capsule(), interactive: true).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var center: CGPoint { CGPoint(x: session.pixelSize.width / 2, y: session.pixelSize.height / 2) }

    private func ctl(_ icon: String, _ title: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 17))
                Text(title).font(.system(size: 10))
            }.foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 40)
        }.buttonStyle(PressStyle())
    }
}

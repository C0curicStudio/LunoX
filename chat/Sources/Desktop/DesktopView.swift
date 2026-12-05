import SwiftUI

/// 云端 Linux 桌面：观看 agent 操作 → 接管（自己登录）→ 交还。
/// 流程：POST observe 拿到 WebSocket 路径（RFB，只看）；takeover 后才能点、能输入，画面边框变红；handback 交还。
struct DesktopView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var session = DesktopSession()
    @State private var viewerID = UUID().uuidString
    @State private var typing = ""
    @State private var rightClick = false
    @FocusState private var kb: Bool
    @State private var dragging = false
    @State private var pulse = false
    @State private var retries = 0
    @State private var showPlatforms = false
    @State private var shot: UIImage?
    @State private var note: String?
    @State private var leaseBusy = false
    @State private var agentPointer: CGPoint?
    @State private var leaseText = ""
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero

    private var provider: Provider? { store.hubProvider ?? store.provider }
    private var manualAddress: String? { provider?.desktopURL.isEmpty == false ? provider?.desktopURL : nil }
    private var live: Bool { if case .live = session.phase { return true }; return false }
    private var controlling: Bool { live && !session.viewOnly }

    // MARK: 主体

    var body: some View {
        VStack(spacing: 10) {
            topBar
            screen
            bottomBar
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
        .onDisappear {
            // 退出时如果还在接管，先交还，免得 agent 一直被占着
            if controlling, let c = HubClient(provider) { let id = viewerID; Task { _ = try? await c.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": id, "force": true]) } }
            session.disconnect()
        }
        // 断线（含被别人接管，关闭码 4000）：回到只看，重新走一遍 observe；最多 5 次
        .onChange(of: session.phase) { _, ph in
            if ph == .live { retries = 0 }
            if case .failed = ph {
                session.viewOnly = true
                guard retries < 5 else { return }
                retries += 1
                let n = retries
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(n) * 2_000_000_000)
                    if case .failed = session.phase { connect() }
                }
            }
        }
        // 画面没连上时：每 2 秒取一张服务器截图（只读），连上后自动停止
        .task(id: String(describing: session.phase)) {
            guard session.frame == nil, let c = HubClient(provider) else { shot = nil; return }
            while !Task.isCancelled {
                if let r = try? await c.send("GET", "/api/desktop/screenshot?scale=0.6", timeout: 10), r.status == 200, let img = UIImage(data: r.data) { shot = img }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        // agent 在干什么：pointer（光标位置）、lease（谁在操作）
        .task(id: provider?.id) { await watchEvents() }
        .sheet(isPresented: $showPlatforms) {
            PlatformsSheet { p in
                UIPasteboard.general.string = p.url
                Task {
                    // 先让云桌面的浏览器打开登录页，再自动进入接管
                    if let c = HubClient(provider), (try? await c.ok("POST", "/api/desktop/open", body: ["url": p.url])) != nil {
                        store.notice = "已让云桌面打开 \(p.name)"
                        await takeover()
                    } else if live {
                        await takeover(); session.openURL(p.url)
                    } else { store.notice = "桌面还没连上，网址已复制" }
                }
            }
        }
    }

    // MARK: 连接

    private func ensureRunning(_ c: HubClient) async {
        if let d = try? await c.ok("GET", "/api/hermes/desktop/status"), let o = J.parse(d) as? [String: Any] {
            if let r = o["running"] as? Bool, r { return }
            if let st = J.pick(o, ["state", "status"])?.lowercased(), ["running", "up", "ready", "started", "on", "active"].contains(st) { return }
        }
        note = "正在启动云桌面…"
        _ = try? await c.ok("POST", "/api/hermes/desktop/start", body: [String: String](), timeout: 40)
        try? await Task.sleep(nanoseconds: 4_000_000_000)
    }

    private func connect() {
        session.viewOnly = true
        if let a = manualAddress {
            session.connect(address: a, password: String((provider?.desktopPass ?? "").prefix(8)))
            return
        }
        guard let c = HubClient(provider) else { note = "还没连接云端"; return }
        Task {
            note = nil
            await ensureRunning(c)
            do {
                let d = try await c.ok("POST", "/api/hermes/desktop/observe", body: ["viewerId": viewerID], timeout: 40)
                guard let o = J.parse(d) as? [String: Any], let path = J.pick(o, ["wsPath", "ws_path", "path"]) else { throw HubError("没有拿到观看地址") }
                if let v = J.pick(o, ["viewerId", "viewer_id"]) { viewerID = v }
                note = nil
                session.connect(address: c.wsRoot + (path.hasPrefix("/") ? path : "/" + path), password: "")
            } catch { note = HubClient.explain(error) }
        }
    }

    // MARK: 接管 / 交还

    private func takeover() async {
        guard let c = HubClient(provider), !leaseBusy else { return }
        leaseBusy = true; defer { leaseBusy = false }
        do {
            _ = try await c.ok("POST", "/api/hermes/desktop/takeover", body: ["viewerId": viewerID, "reason": "登录"])
            withAnimation(.snappy) { session.viewOnly = false }
            Haptic.success()
        } catch { store.notice = "接管失败：" + HubClient.explain(error) }
    }

    private func handback() async {
        guard let c = HubClient(provider), !leaseBusy else { return }
        leaseBusy = true; defer { leaseBusy = false }
        kb = false
        do { _ = try await c.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": viewerID]) }
        catch { _ = try? await c.ok("POST", "/api/hermes/desktop/handback", body: ["viewerId": viewerID, "force": true]) }
        withAnimation(.snappy) { session.viewOnly = true }
        Haptic.confirm()
    }

    // MARK: 事件流

    private func watchEvents() async {
        guard let c = HubClient(provider), let url = URL(string: c.root + "/api/hermes/desktop/events") else { return }
        while !Task.isCancelled {
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 3600
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let (bytes, _) = try await c.session.bytes(for: req)
                var ev = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { ev = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
                    else if line.hasPrefix("data:") {
                        handle(ev, line.dropFirst(5).trimmingCharacters(in: .whitespaces))
                        ev = ""
                    }
                }
            } catch {}
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    private func handle(_ ev: String, _ raw: String) {
        guard let o = J.parse(Data(raw.utf8)) as? [String: Any] else { return }
        let kind = ev.isEmpty ? (J.pick(o, ["type", "event"]) ?? "") : ev
        func num(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        switch kind {
        case "pointer":
            if let x = num("x"), let y = num("y") { withAnimation(.easeOut(duration: 0.18)) { agentPointer = CGPoint(x: x, y: y) } }
        case "lease":
            leaseText = J.pick(o, ["holder", "owner", "by", "state", "status"]) ?? ""
        default: break
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { Haptic.tap(); dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
            }.buttonStyle(PressStyle())
            VStack(alignment: .leading, spacing: 2) {
                Text("云电脑").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                statusChip
            }
            Spacer(minLength: 0)
            Button { Haptic.tap(); showPlatforms = true } label: {
                Image(systemName: "person.badge.key").font(.system(size: 18)).foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
            }.buttonStyle(PressStyle())
            Menu {
                Button { retries = 0; session.disconnect(); connect() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                Button(role: .destructive) {
                    session.disconnect()
                    Task {
                        if let c = HubClient(provider) {
                            _ = try? await c.ok("POST", "/api/hermes/desktop/stop", body: [String: String]())
                            store.notice = "云桌面已停止（省内存），点刷新会重新启动"
                        }
                    }
                } label: { Label("停止云桌面", systemImage: "power") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44).glass(Circle(), interactive: true).contentShape(Circle())
            }
        }
        .padding(.horizontal, 14).padding(.top, 6)
    }

    private var statusChip: some View {
        HStack(spacing: 5) {
            Circle().fill(chipColor).frame(width: 7, height: 7)
            Text(statusText).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
    }

    private var chipColor: Color {
        switch session.phase {
        case .live: return controlling ? .red : (store.isStreaming ? Theme.accent : .green)
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return Theme.secondary
        }
    }

    private var statusText: String {
        if let note { return note }
        switch session.phase {
        case .idle: return HubClient(provider) != nil || manualAddress != nil ? "未连接" : "还没连接云端"
        case .connecting: return "连接中…"
        case .live:
            if controlling { return "你正在操作" }
            if store.isStreaming { return "agent 正在操作" }
            return leaseText.isEmpty ? "只看" : "只看 · " + leaseText
        case .failed: return "连接失败"
        }
    }

    // MARK: 画面

    private var screen: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.userBubble.opacity(0.5))
            content
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { border }
        .overlay(alignment: .top) { hud }
        .overlay(alignment: .topTrailing) { zoomBadge }
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        .padding(.horizontal, 12)
    }

    /// 平时淡边；你接管时红色；agent 干活时流光
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ZStack {
            shape.strokeBorder(Theme.hairline, lineWidth: 0.5)
            shape.strokeBorder(Color.red, lineWidth: 3).opacity(controlling ? 1 : 0)
            shape.strokeBorder(LinearGradient(colors: [Theme.accent, .cyan, .purple, Theme.accent], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: pulse ? 4 : 2)
                .blur(radius: pulse ? 4 : 1).opacity(store.isStreaming && !controlling ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.3), value: controlling)
        .animation(.easeInOut(duration: 0.3), value: store.isStreaming)
        .allowsHitTesting(false)
    }

    private var agentLine: String {
        guard let m = store.current?.messages.last(where: { $0.role == .assistant }) else { return "" }
        if let r = m.reasoning.split(separator: "\n").last { return String(r) }
        if let t = m.text.split(separator: "\n").last { return String(t.prefix(60)) }
        return ""
    }

    @ViewBuilder private var hud: some View {
        if store.isStreaming, !controlling {
            HStack(spacing: 8) {
                LunosMark(size: 18)
                Text(agentLine.isEmpty ? "agent 正在操作…" : agentLine).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 32).glass(Capsule())
            .padding(.top, 10).padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var zoomBadge: some View {
        if zoom > 1.02 {
            Button { Haptic.tap(); withAnimation(.snappy) { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero } } label: {
                Label("\(String(format: "%.1f", zoom))×", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, 10).frame(height: 28).glass(Capsule(), interactive: true)
            }.buttonStyle(PressStyle()).padding(10)
        }
    }

    @ViewBuilder private var content: some View {
        if let img = session.frame {
            GeometryReader { geo in
                let size = CGSize(width: img.width, height: img.height)
                let fit = fitRect(img: size, in: geo.size)
                ZStack {
                    Image(decorative: img, scale: 1).resizable().interpolation(.medium).frame(width: fit.width, height: fit.height)
                    agentCursor(fit: fit, img: size)
                }
                .frame(width: fit.width, height: fit.height)
                // 单指：接管时当鼠标（按下=按住，抬起=点击）；只看时拖动可平移放大的画面
                .gesture(drag(fit: fit, img: size))
                .scaleEffect(zoom).offset(pan)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { zoom = max(1, min(4, zoomBase * $0.magnification)) }
                        .onEnded { _ in zoomBase = zoom; if zoom <= 1.02 { withAnimation(.snappy) { pan = .zero; panBase = .zero } } }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { v in if session.viewOnly, zoom > 1 { pan = CGSize(width: panBase.width + v.translation.width, height: panBase.height + v.translation.height) } }
                        .onEnded { _ in panBase = pan }
                )
                .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = zoom > 1 ? 1 : 2; zoomBase = zoom; pan = .zero; panBase = .zero } }
            }
        } else {
            VStack(spacing: 14) {
                if let shot {
                    Image(uiImage: shot).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(10)
                    Text("实时连接未建立，显示的是服务器截图（只读，每 2 秒刷新）").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                switch session.phase {
                case .connecting: ProgressView()
                case .failed(let m):
                    Image(systemName: "display.trianglebadge.exclamationmark").font(.system(size: 30)).foregroundStyle(Theme.secondary)
                    Text(m).font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button("重试") { retries = 0; connect() }.buttonStyle(.borderedProminent)
                default:
                    if note == nil { Image(systemName: "desktopcomputer").font(.system(size: 34)).foregroundStyle(Theme.secondary) }
                    Text(note ?? (HubClient(provider) != nil || manualAddress != nil ? "准备连接…" : "先在 设置 › 云端连接 里连接云端"))
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    if note != nil { Button("重试") { retries = 0; connect() }.buttonStyle(.bordered) }
                }
            }
        }
    }

    /// agent 的鼠标：按画面缩放比例叠在画面上，带一圈扩散的涟漪
    @ViewBuilder private func agentCursor(fit: CGSize, img: CGSize) -> some View {
        if let p = agentPointer, img.width > 0, img.height > 0 {
            let x = p.x / img.width * fit.width, y = p.y / img.height * fit.height
            ZStack {
                Circle().stroke(Theme.accent.opacity(0.5), lineWidth: 2).frame(width: pulse ? 34 : 14, height: pulse ? 34 : 14).opacity(pulse ? 0 : 0.9)
                Image(systemName: "cursorarrow").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.accent)
                    .shadow(color: Theme.accent.opacity(0.6), radius: 5).offset(x: 6, y: 8)
            }
            .position(x: x, y: y)
            .allowsHitTesting(false)
        }
    }

    // MARK: 底栏

    @ViewBuilder private var bottomBar: some View {
        if live {
            if controlling {
                VStack(spacing: 8) {
                    controls
                    Button { Haptic.tap(); Task { await handback() } } label: {
                        Label("交还给 agent", systemImage: "arrow.uturn.backward.circle.fill").font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).frame(height: 48)
                            .background(Color.red, in: Capsule())
                    }.buttonStyle(PressStyle(scale: 0.97)).disabled(leaseBusy)
                }
                .padding(.horizontal, 14).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button { Haptic.tap(); Task { await takeover() } } label: {
                    HStack(spacing: 8) {
                        if leaseBusy { ProgressView().tint(Theme.onAccent) } else { Image(systemName: "hand.tap.fill") }
                        Text("接管桌面（我来登录 / 操作）").font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).frame(height: 50).background(Theme.accent, in: Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.97)).disabled(leaseBusy)
                .padding(.horizontal, 14).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        } else {
            Color.clear.frame(height: 12)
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
        .padding(.horizontal, 6).padding(.vertical, 4).glass(Capsule(), interactive: true)
    }

    private var center: CGPoint { CGPoint(x: session.pixelSize.width / 2, y: session.pixelSize.height / 2) }

    private func ctl(_ icon: String, _ title: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 17))
                Text(title).font(.system(size: 10))
            }.foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
        }.buttonStyle(PressStyle())
    }
}

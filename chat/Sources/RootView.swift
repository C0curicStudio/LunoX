import SwiftUI

/// 侧边栏 + 聊天页：可拖动、带弹簧动画。
struct RootView: View {
    @Environment(AppStore.self) private var store
    @State private var open = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var drag: CGFloat = 0
    /// 本次手势的方向：0 未定 1 横向 2 竖向（竖向滚动时侧边栏和浏览器手势都不响应）
    @State private var axis = 0
    @State private var showSplash = true
    private let width: CGFloat = 310

    private var progress: CGFloat { min(1, max(0, (open ? 1 : 0) + drag / width)) }

    var body: some View {
        @Bindable var store = store
        ZStack(alignment: .leading) {
            Theme.bg.ignoresSafeArea()
            SidebarView(close: { setOpen(false) })
                .frame(width: width)
                .offset(x: -(1 - progress) * 70)
                .opacity(0.3 + 0.7 * progress)
            Group {
                if store.cloudMode { CloudChatView(openSidebar: { setOpen(true) }) } else { ChatView(openSidebar: { setOpen(true) }) }
            }
                .background(Theme.bg)
                .mask { RoundedRectangle(cornerRadius: 30 * progress, style: .continuous).ignoresSafeArea() }
                .shadow(color: .black.opacity(0.18 * progress), radius: 24)
                .offset(x: progress * width)
                .overlay {
                    if progress > 0.01 {
                        Color.clear.contentShape(Rectangle())
                            .offset(x: progress * width)
                            .onTapGesture { setOpen(false) }
                    }
                }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { v in
                    let w = abs(v.translation.width), h = abs(v.translation.height)
                    // 一开始就锁定方向：明显横向才算侧边栏 / 浏览器手势，其余（滚动、斜着划）一律不管
                    if axis == 0 { axis = (w > h * 2.4 && w > 30) ? 1 : 2 }
                    guard axis == 1, !store.showBrowser else { return }
                    if v.translation.width < -20 { WebPrewarm.warm() }
                    drag = v.translation.width
                }
                .onEnded { v in
                    let horizontal = axis == 1
                    axis = 0
                    guard horizontal, !store.showBrowser else {
                        if drag != 0 { withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { drag = 0 } }
                        return
                    }
                    if !open, v.translation.width < -130 {
                        Haptic.confirm()
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { drag = 0; store.showBrowser = true }
                        return
                    }
                    let end = (open ? 1 : 0) + v.predictedEndTranslation.width / width
                    let willOpen = end > 0.5
                    if willOpen != open { Haptic.snap() }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        open = willOpen
                        drag = 0
                    }
                }
        )
        .onOpenURL { store.handleURL($0) }
        .onAppear {
            if let a = PendingAction.take() { store.handleAction(a) }
            // 首屏出来之后再做的事：预热触感引擎和网页进程
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                Haptic.prepare()
                store.syncShared()
                Scheduler.sync(store.prefs.scheduled)
                store.runDueTasks()
                if store.prefs.launchBrowserWarm { WebPrewarm.warm() }
                // 用量记录和服务商额度：启动稍后静默加载 / 刷新，打开用量页时就是现成的
                await UsageLog.shared.load()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                QuotaCenter.shared.autoRefresh(store.providers)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if let a = PendingAction.take() { store.handleAction(a) }
            QuotaCenter.shared.autoRefresh(store.providers)
            store.runDueTasks()
        }
        .onReceive(NotificationCenter.default.publisher(for: .mcpTokenUpdated)) { n in
            if let sv = n.userInfo?["server"] as? MCPServer, let i = store.mcpServers.firstIndex(where: { $0.id == sv.id }) {
                store.mcpServers[i] = sv; store.save()
            }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            store.runDueTasks()
        }
        .overlay {
            if store.showBrowser {
                BrowserView()
                    .transition(.move(edge: .trailing))
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 30).onEnded { v in
                            if v.translation.width > 120, abs(v.translation.width) > abs(v.translation.height) * 2.2 {
                                Haptic.confirm()
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = false }
                            }
                        })
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.88), value: store.showBrowser)
        // 几个弹层各挂在自己的空视图上，避免同一个视图上挂多个 sheet 时偶发的“点了不弹”
        .background(Color.clear.sheet(isPresented: $store.showSettings) { SettingsView().popup() })
        .background(Color.clear.sheet(isPresented: $store.showCloudConnect) { CloudConnectView(editing: store.providers.first { $0.cloud }).popup() })
        .background(Color.clear.sheet(isPresented: $store.showDev) { DevServerView(standalone: true).popup() })
        .background(Color.clear.fullScreenCover(isPresented: $store.showDesktop) { DesktopView() })
        .background(Color.clear.sheet(item: $store.hub) { h in HubSheet(hub: h).popup() })
        .background(Color.clear.sheet(item: $store.entity) { ref in
            EntitySheet(ref: ref).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        })
        .alert("语音功能不可用", isPresented: Binding(get: { store.voiceIssue != nil }, set: { if !$0 { store.voiceIssue = nil } })) {
            Button("打开系统设置") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            Button("好", role: .cancel) {}
        } message: { Text((store.voiceIssue ?? "") + "\n\n请检查：设置 › LunoX 里的“麦克风”“语音识别”是否开启，以及系统听写 / Siri 是否可用。") }
        .overlay {
            if showSplash { SplashView().transition(.opacity).zIndex(10) }
        }
        .task(id: store.currentID) { store.browserStore?.chatContext = store.currentID }
        .onChange(of: store.showBrowser) { _, on in
            guard on else { return }
            store.browserStore?.chatContext = store.currentID
            store.browserStore?.focus(chat: store.currentID, create: true)
        }
        .task(id: store.provider?.id) { await ModelCatalog.shared.autoSync(store.provider) }
        .task { LocalASR.shared.restore(); Tailscale.shared.resume(); DevServer.shared.store = store }
        .task(id: scenePhase) { if scenePhase == .active { await DevServer.shared.pollEvents() } }
        .alert("Claude Code 额度用尽", isPresented: Binding(get: { DevServer.shared.showQuota }, set: { DevServer.shared.showQuota = $0 })) {
            Button("切换到 API 模型") { Task { let ok = await DevServer.shared.handleQuota(.ccAPI, providers: store.providers); if !ok { store.showDev = true } } }
            Button("切换到 Hermes") { Task { let ok = await DevServer.shared.handleQuota(.hermes, providers: store.providers); if !ok { store.showDev = true } } }
            Button("稍后", role: .cancel) {}
        } message: { Text(DevServer.shared.quotaNote ?? "选一个继续：会自动接着当前会话，Hermes 则按 PROGRESS.md 交接。") }
        .onChange(of: scenePhase) { _, ph in if ph == .active { Tailscale.shared.resume() } }
        .task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            withAnimation(.easeOut(duration: 0.35)) { showSplash = false }
        }
    }

    private func setOpen(_ v: Bool) {
        if v {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { open = v; drag = 0 }
    }
}

/// 开屏：和系统启动画面同色，中间是 LunoX 自己的标志。
struct SplashView: View {
    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            SparkLogo(size: 84, spinning: true, color: Theme.secondary.opacity(0.55))
        }
    }
}

import SwiftUI

/// 侧边栏 + 聊天页：可拖动、带弹簧动画。
struct RootView: View {
    @Environment(AppStore.self) private var store
    @State private var open = false
    @State private var drag: CGFloat = 0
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
            ChatView(openSidebar: { setOpen(true) })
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
                    // 必须明显是横向滑动才响应，竖直滚动或斜着划不会误触
                    guard !store.showBrowser, abs(v.translation.width) > 36, abs(v.translation.width) > abs(v.translation.height) * 1.8 else { return }
                    if v.translation.width < -20 { WebPrewarm.warm() }
                    drag = v.translation.width
                }
                .onEnded { v in
                    guard !store.showBrowser else { return }
                    if !open, v.translation.width < -130, abs(v.translation.width) > abs(v.translation.height) * 2.2 {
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
        .sheet(isPresented: $store.showSettings) {
            SettingsView()
        }
        .sheet(item: $store.hub) { h in
            HubSheet(hub: h)
        }
        .sheet(item: $store.entity) { ref in
            EntitySheet(ref: ref).presentationDetents([.fraction(0.78), .large]).presentationDragIndicator(.visible)
        }
    }

    private func setOpen(_ v: Bool) {
        if v {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { open = v; drag = 0 }
    }
}

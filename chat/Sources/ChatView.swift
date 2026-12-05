import SwiftUI
import PhotosUI
import UIKit

struct ChatView: View {
    @Environment(AppStore.self) private var store
    let openSidebar: () -> Void
    @State private var showExport = false
    @State private var call = VoiceCall()
    @State private var callLive = false

    private var inCall: Bool { store.showVoiceCall }

    // MARK: 主体

    var body: some View {
        @Bindable var store = store
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let c = store.current, !c.messages.isEmpty {
                MessageList(conv: c).id(c.id).transition(.opacity)
            } else {
                // 用 ScrollView 包起来：键盘弹出时内容再高也不会把整个页面撑出屏幕
                GeometryReader { geo in
                    ScrollView {
                        emptyState.frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .animation(.easeInOut(duration: 0.25), value: store.current?.messages.isEmpty)
        .onChange(of: store.showVoiceCall) { _, on in
            if on { startCall() } else { endCall() }
        }
        .onAppear {
            Haptic.prepare()
            if store.showVoiceCall { startCall() }
        }
        .sheet(isPresented: $store.showModelPicker) { ModelPickerSheet().popup() }
        .sheet(isPresented: $store.showCloudConnect) { CloudConnectView(editing: nil).popup() }
        .fullScreenCover(isPresented: $store.showDesktop) { DesktopView() }
        .sheet(isPresented: $store.showDev) { DevServerView(standalone: true).popup() }
        .sheet(isPresented: $store.showTools) { ToolsSheet().popup() }
        .sheet(isPresented: $store.showMiniMap) { MiniMapSheet().popup() }
        .sheet(isPresented: $showExport) { if let c = store.current { ExportSheet(conv: c).popup() } }
    }

    private func startCall() {
        guard !callLive else { return }
        callLive = true
        Haptic.press()
        Task { await call.start(store: store) }
    }

    private func endCall() {
        guard callLive else { return }
        callLive = false
        call.end()
        Haptic.confirm()
    }

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: 22) {
            if store.cloudMode && store.provider == nil {
                CloudConnectPrompt()
            } else if store.providers.isEmpty && store.localModels.isEmpty {
                Text("还没有模型").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                Button("添加服务商或本地模型") { store.showSettings = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                CoilHeader()
            }
        }
        .padding(.bottom, 90)
        .transition(.opacity)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { Haptic.tap(); openSidebar() } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().frame(width: 20, height: 2)
                    Capsule().frame(width: 12, height: 2)
                }
                .foregroundStyle(Theme.text)
                .frame(width: 42, height: 42)
                .glass(Circle(), interactive: true)
                .contentShape(Circle())
            }.buttonStyle(PressStyle())
            Button { Haptic.tap(); store.showModelPicker = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.current?.title ?? "新对话").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                .frame(maxWidth: 210, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle(scale: 0.97))
            Spacer(minLength: 0)
            HStack(spacing: 0) {
            if (store.current?.messages.count ?? 0) > 1 {
                Button { Haptic.tap(); store.showMiniMap = true } label: {
                    Image(systemName: "map").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
                }.buttonStyle(PressStyle()).transition(.scale.combined(with: .opacity))
            }
            if store.cloudMode {
                Button { Haptic.tap(); store.showDev = true } label: {
                    Image(systemName: "terminal").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
                }.buttonStyle(PressStyle())
            }
            if store.cloudMode, store.provider?.desktopURL.isEmpty == false {
                Button { Haptic.tap(); store.showDesktop = true } label: {
                    Image(systemName: "display").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
                }.buttonStyle(PressStyle())
            }
            Button { Haptic.tap(); withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true } } label: {
                Image(systemName: "safari").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
            }.buttonStyle(PressStyle())
            Button { Haptic.confirm(); withAnimation(.snappy) { store.newChat() } } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
            }.buttonStyle(PressStyle())
            }
            .padding(.horizontal, 6).frame(height: 42).glass(Capsule(), interactive: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(Theme.bg)
        .animation(.snappy, value: store.current?.messages.count ?? 0 > 1)
    }

    private var subtitle: String {
        guard let m = store.activeModelName else { return "选择模型" }
        if store.localModel != nil { return "\(m)（本地）" }
        let kind = store.provider?.kind == .openai ? "OpenAI" : (store.provider?.kind == .anthropic ? "Claude" : "Gemini")
        return "\(m)（\(kind)）"
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if store.isStreaming, store.browserLive, !store.showBrowser {
                Button { Haptic.tap(); withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true } } label: {
                    HStack(spacing: 8) {
                        SparkLogo(size: 16, spinning: true)
                        Text("正在操控网页 · 向左滑查看").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 14).frame(height: 34).glass(Capsule())
                }.buttonStyle(PressStyle(scale: 0.96)).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let req = store.approval {
                ToolApprovalCard(req: req).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let err = store.errorText {
                HStack(spacing: 10) {
                    Text(err).font(.footnote).foregroundStyle(.red).lineLimit(3)
                    if store.canContinue {
                        Button("继续") { store.continueTask() }
                            .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { store.errorText = nil }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if store.canContinue, store.errorText == nil, !inCall {
                Button { store.continueTask() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.system(size: 11))
                        Text("任务已中断 · 继续").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Theme.text).padding(.horizontal, 14).frame(height: 34).glass(Capsule())
                }.buttonStyle(PressStyle(scale: 0.96)).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let n = store.notice {
                Text(n).font(.footnote).foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { store.notice = nil }
                    .task(id: n) { try? await Task.sleep(nanoseconds: 3_500_000_000); if store.notice == n { store.notice = nil } }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let plan = store.current?.plan, !plan.isEmpty, !inCall {
                PlanCard(items: plan).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !(store.current?.seats.isEmpty ?? true), !inCall { CollabBar().transition(.move(edge: .bottom).combined(with: .opacity)) }
            if inCall {
                CallBar(call: call).transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ComposerBar(onExport: { showExport = true }).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 14).padding(.bottom, 6)
        .background(alignment: .bottom) {
            // 输入栏后面垫一层渐变底色，滚动内容不会透出来跟输入栏叠在一起
            LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4))
                .padding(.top, -26).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
        }
        .animation(.snappy(duration: 0.3), value: store.errorText)
        .animation(.snappy(duration: 0.3), value: store.notice)
        .animation(.snappy(duration: 0.3), value: store.canContinue)
        .onChange(of: store.sidebarTick) { _, _ in openSidebar() }
        .animation(.snappy(duration: 0.3), value: store.approval?.id)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: inCall)
        .animation(.snappy, value: store.current?.plan)
    }

}

/// 说话时的声波条。
struct WaveBars: View {
    let level: Float
    var color: Color = Theme.accent

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<18, id: \.self) { i in
                    let wave = (sin(t * 7 + Double(i) * 0.7) + 1) / 2
                    let h = 4 + CGFloat(wave) * (6 + CGFloat(min(1, level * 1.4)) * 16)
                    Capsule().fill(color).frame(width: 3, height: h)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 18 * 6)
    }
}

/// 拍照。
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

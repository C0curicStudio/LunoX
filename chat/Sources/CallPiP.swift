import SwiftUI
import AVKit
import ReplayKit

/// 通话小窗（画中画）：切到别的 App 时，LunoX 以悬浮小窗继续显示状态和字幕。
@MainActor
final class CallPiP: NSObject, AVPictureInPictureControllerDelegate {
    private var pip: AVPictureInPictureController?
    private let pipVC = AVPictureInPictureVideoCallViewController()
    private(set) var attached = false

    func attach(to source: UIView, call: VoiceCall) {
        guard !attached, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        attached = true
        let host = UIHostingController(rootView: PiPContent(call: call))
        host.view.backgroundColor = .black
        host.view.translatesAutoresizingMaskIntoConstraints = false
        pipVC.addChild(host)
        pipVC.view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: pipVC.view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: pipVC.view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: pipVC.view.topAnchor), host.view.bottomAnchor.constraint(equalTo: pipVC.view.bottomAnchor),
        ])
        host.didMove(toParent: pipVC)
        pipVC.preferredContentSize = CGSize(width: 170, height: 230)
        let src = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: source, contentViewController: pipVC)
        let c = AVPictureInPictureController(contentSource: src)
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.delegate = self
        pip = c
    }

    var isActive: Bool { pip?.isPictureInPictureActive == true }
    func start() { pip?.startPictureInPicture() }
    func stop() { pip?.stopPictureInPicture() }
}

struct PiPContent: View {
    let call: VoiceCall

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 10) {
                SparkLogo(size: 54, spinning: call.phase != .idle, color: .white)
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Text(call.assistantCaption.isEmpty ? call.userCaption : call.assistantCaption)
                    .font(.system(size: 12)).foregroundStyle(.white).lineLimit(5).multilineTextAlignment(.center).padding(.horizontal, 8)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var label: String {
        switch call.phase {
        case .idle: return "LunoX"
        case .listening: return "我在听"
        case .thinking: return "思考中"
        case .speaking: return "说话中"
        }
    }
}

/// 把 UIView 交给画中画作为“视频通话来源”。
struct PiPAnchor: UIViewRepresentable {
    let call: VoiceCall
    let pip: CallPiP

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        DispatchQueue.main.async { pip.attach(to: v, call: call) }
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 屏幕共享：用系统广播选择器启动 LunoX 的广播扩展。
struct BroadcastLauncher: UIViewRepresentable {
    let trigger: Int

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        v.preferredExtension = "app.lunox.browser.broadcast"
        v.showsMicrophoneButton = false
        v.alpha = 0.011
        return v
    }

    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {
        if context.coordinator.last != trigger {
            context.coordinator.last = trigger
            if trigger > 0 {
                for sub in v.subviews { if let b = sub as? UIButton { b.sendActions(for: .touchUpInside) } }
            }
        }
    }

    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var last = 0 }
}

import SwiftUI

/// 浏览器里的悬浮球：点一下展开可拖动的小聊天窗，和 AI 快速交互；窗口下的网页仍可见。
struct FloatingAssistant: View {
    @Environment(AppStore.self) private var store
    @State private var expanded = false
    @State private var big = false
    @State private var ballY: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "fb.y"); return v == 0 ? 0.62 : CGFloat(v)
    }()
    @State private var ballRight: Bool = UserDefaults.standard.object(forKey: "fb.r") as? Bool ?? true
    @State private var ballDrag: CGSize = .zero
    @State private var winOff: CGSize = .zero
    @State private var winDrag: CGSize = .zero

    private let ballSize: CGFloat = 50

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if expanded { window(geo) } else { ball(geo) }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: expanded)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: big)
    }

    // MARK: 悬浮球

    private func ball(_ geo: GeometryProxy) -> some View {
        let half = ballSize / 2
        let baseX = ballRight ? geo.size.width - half - 6 : half + 6
        let baseY = ballY * geo.size.height
        let x = min(max(baseX + ballDrag.width, half + 4), geo.size.width - half - 4)
        let y = min(max(baseY + ballDrag.height, half + 8), geo.size.height - half - 8)
        return ZStack {
            SparkLogo(size: 26, spinning: store.isStreaming)
        }
        .frame(width: ballSize, height: ballSize)
        .glass(Circle(), interactive: true)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .overlay(alignment: .topTrailing) {
            if store.isStreaming { Circle().fill(Theme.accent).frame(width: 11, height: 11).offset(x: 1, y: -1) }
        }
        .contentShape(Circle())
        .position(x: x, y: y)
        .onTapGesture { Haptic.tap(); expanded = true }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { ballDrag = $0.translation }
                .onEnded { v in
                    let fx = baseX + v.translation.width
                    let fy = baseY + v.translation.height
                    ballRight = fx > geo.size.width / 2
                    ballY = min(max(fy / max(geo.size.height, 1), 0.06), 0.94)
                    ballDrag = .zero
                    UserDefaults.standard.set(Double(ballY), forKey: "fb.y")
                    UserDefaults.standard.set(ballRight, forKey: "fb.r")
                }
        )
        .transition(.scale(scale: 0.4).combined(with: .opacity))
    }

    // MARK: 小窗

    private func window(_ geo: GeometryProxy) -> some View {
        let w = min(geo.size.width - 16, big ? 390 : 336)
        let h = min(geo.size.height - 16, big ? 600 : 440)
        let defX = geo.size.width - w - 8
        let defY = geo.size.height - h - 8
        func origin(_ extra: CGSize) -> CGPoint {
            CGPoint(x: min(max(defX + winOff.width + extra.width, 8), max(geo.size.width - w - 8, 8)),
                    y: min(max(defY + winOff.height + extra.height, 8), max(geo.size.height - h - 8, 8)))
        }
        let o = origin(winDrag)
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Capsule().fill(Theme.hairline).frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                Button { big.toggle() } label: {
                    Image(systemName: big ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                Button { expanded = false } label: { Image(systemName: "chevron.down.circle.fill") }
            }
            .font(.system(size: 16)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 14).frame(height: 34).contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { winDrag = $0.translation }
                    .onEnded { v in
                        let p = origin(v.translation)
                        winOff = CGSize(width: p.x - defX, height: p.y - defY)
                        winDrag = .zero
                    }
            )
            AIPanelSheet(initialPrompt: nil)
        }
        .frame(width: w, height: h)
        .background(Theme.bg)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.hairline, lineWidth: 0.8))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 6)
        .position(x: o.x + w / 2, y: o.y + h / 2)
        .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
    }
}

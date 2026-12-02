import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Theme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    static let bg = dyn(0xFFFFFF, 0x212121)
    static let surface = dyn(0xF7F7F8, 0x2F2F2F)
    static let userBubble = dyn(0xF4F4F4, 0x303030)
    static let text = dyn(0x0D0D0D, 0xECECEC)
    static let secondary = dyn(0x6B6B6B, 0x9B9B9B)
    /// 黑白主色：浅色模式为黑，深色模式为白
    static let accent = dyn(0x0D0D0D, 0xFFFFFF)
    static let onAccent = dyn(0xFFFFFF, 0x0D0D0D)
    static let maxWidth: CGFloat = 760
}

private struct GlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.07), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        }
    }
}

extension View {
    /// iOS 26 液态玻璃；旧系统自动降级为材质玻璃。
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassModifier(shape: shape, interactive: interactive))
    }
}

enum HapticGate { nonisolated(unsafe) static var enabled = true }

func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    guard HapticGate.enabled else { return }
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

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
    static let bg = dyn(0xF7F7FA, 0x121212)
    static let surface = dyn(0xFFFFFF, 0x222222)
    static let userBubble = dyn(0xECECF2, 0x2A2A2E)
    static let text = dyn(0x111114, 0xF2F2F5)
    static let secondary = dyn(0x6E6E78, 0x9A9AA3)
    /// 主色：浅色靛蓝，深色淡紫（与 Kelivo 一致的色调）
    static let accent = dyn(0x4B57C9, 0xA9B2FF)
    static let onAccent = dyn(0xFFFFFF, 0x15173A)
    static let hairline = dyn(0xE2E2EA, 0x333338)
    static let maxWidth: CGFloat = 760
}

private struct GlassModifier<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background(Theme.surface, in: shape)
            .overlay(shape.stroke(Theme.hairline, lineWidth: 0.5))
    }
}

extension View {
    /// 统一的原生卡片底（扁平，不再使用玻璃效果）。
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassModifier(shape: shape))
    }
}

enum HapticGate { nonisolated(unsafe) static var enabled = true }

func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    switch style {
    case .light, .soft: Haptic.tap()
    case .medium: Haptic.confirm()
    default: Haptic.press()
    }
}

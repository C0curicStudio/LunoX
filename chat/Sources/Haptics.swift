import SwiftUI
import UIKit

/// 统一的触感反馈：按场景分级，设置里可整体关闭。
enum Haptic {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let sel = UISelectionFeedbackGenerator()
    private static let note = UINotificationFeedbackGenerator()

    /// 轻点：普通按钮
    static func tap() { guard HapticGate.enabled else { return }; light.impactOccurred() }
    /// 选择变化：滑条、选项、切换
    static func select() { guard HapticGate.enabled else { return }; sel.selectionChanged() }
    /// 确认动作：发送、新建
    static func confirm() { guard HapticGate.enabled else { return }; medium.impactOccurred() }
    /// 强调：长按开始、通话开始
    static func press() { guard HapticGate.enabled else { return }; heavy.impactOccurred(intensity: 0.8) }
    /// 流式输出时的细微节拍
    static func tick() { guard HapticGate.enabled else { return }; soft.impactOccurred(intensity: 0.35) }
    /// 吸附 / 到边界
    static func snap() { guard HapticGate.enabled else { return }; rigid.impactOccurred(intensity: 0.6) }
    static func success() { guard HapticGate.enabled else { return }; note.notificationOccurred(.success) }
    static func warning() { guard HapticGate.enabled else { return }; note.notificationOccurred(.warning) }
    static func error() { guard HapticGate.enabled else { return }; note.notificationOccurred(.error) }

    /// 提前唤醒震动引擎，降低首次延迟。
    static func prepare() {
        guard HapticGate.enabled else { return }
        light.prepare(); medium.prepare(); sel.prepare()
    }
}

/// 按下缩放的按钮样式：给图标按钮一点手感。
/// 小图标按钮：保证至少 40×36 的可点区域，避免点不到
struct IconBtnStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 40, minHeight: 36)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.88
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension View {
    /// 底部弹出的窗口统一规格：可停在中间，也可拉到全屏，顶部有拖动条。
    func popup() -> some View {
        presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

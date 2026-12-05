import UIKit
import WebKit

/// 模型在网页上的光标、点击涟漪、元素高亮和“正在操控”边框：用原生图层画在 WebView 上面。
/// 比在网页里注入 DOM 更稳：页面跳转、CSP、全屏游戏都不会把它弄丢，也走 GPU 合成，120Hz 下依然顺滑。
@MainActor
final class AgentOverlay: UIView {
    private let cursor = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let arrow = CAShapeLayer()
    private let chip = UILabel()
    private let glow = CAShapeLayer()
    private var placed = false
    private var token = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        layer.zPosition = 10_000

        glow.fillColor = nil
        glow.strokeColor = UIColor(red: 0.36, green: 0.52, blue: 1, alpha: 0.9).cgColor
        glow.lineWidth = 3
        glow.opacity = 0
        layer.addSublayer(glow)

        let p = UIBezierPath()
        p.move(to: .zero); p.addLine(to: CGPoint(x: 15, y: 8.5)); p.addLine(to: CGPoint(x: 8.4, y: 10.4)); p.addLine(to: CGPoint(x: 5.6, y: 17)); p.close()
        arrow.path = p.cgPath
        arrow.fillColor = UIColor.black.cgColor
        arrow.strokeColor = UIColor.white.cgColor
        arrow.lineWidth = 1.6; arrow.lineJoin = .round
        arrow.shadowColor = UIColor.black.cgColor; arrow.shadowOpacity = 0.35; arrow.shadowRadius = 4; arrow.shadowOffset = CGSize(width: 0, height: 3)
        arrow.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        arrow.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        cursor.layer.addSublayer(arrow)

        chip.text = "LunoX"
        chip.font = .systemFont(ofSize: 11, weight: .semibold)
        chip.textColor = .white
        chip.backgroundColor = .black
        chip.textAlignment = .center
        chip.layer.cornerRadius = 9; chip.layer.masksToBounds = true
        chip.frame = CGRect(x: 14, y: 20, width: 46, height: 18)
        cursor.addSubview(chip)
        cursor.alpha = 0
        addSubview(cursor)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        glow.frame = bounds
        glow.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 10).cgPath
    }

    /// 页面视口坐标（CSS 像素）→ 视图坐标
    private func map(_ x: CGFloat, _ y: CGFloat, _ iw: CGFloat) -> CGPoint {
        let s = bounds.width / max(iw, 1)
        let top = (superview as? WKWebView)?.scrollView.adjustedContentInset.top ?? 0
        return CGPoint(x: x * s, y: y * s + top)
    }

    private func show() {
        token += 1
        if !placed { placed = true; cursor.center = CGPoint(x: bounds.width * 0.62, y: bounds.height * 0.58) }
        if cursor.alpha < 1 { UIView.animate(withDuration: 0.2) { self.cursor.alpha = 1 } }
    }

    func move(_ x: CGFloat, _ y: CGFloat, iw: CGFloat, dur: Double) {
        show()
        let p = map(x, y, iw)
        UIView.animate(withDuration: max(0.12, dur / 1000), delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) { self.cursor.center = p }
    }

    func press(_ x: CGFloat, _ y: CGFloat, iw: CGFloat) {
        show()
        let p = map(x, y, iw)
        cursor.center = p
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 0.78, 1]; a.keyTimes = [0, 0.4, 1]; a.duration = 0.22
        arrow.add(a, forKey: "press")
        let ring = UIView(frame: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        ring.layer.cornerRadius = 8
        ring.layer.borderWidth = 2; ring.layer.borderColor = UIColor.black.cgColor
        ring.backgroundColor = UIColor(red: 0.36, green: 0.52, blue: 1, alpha: 0.18)
        ring.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        insertSubview(ring, belowSubview: cursor)
        UIView.animate(withDuration: 0.5, delay: 0, options: .curveEaseOut) {
            ring.transform = CGAffineTransform(scaleX: 3, y: 3); ring.alpha = 0
        } completion: { _ in ring.removeFromSuperview() }
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, iw: CGFloat) {
        let s = bounds.width / max(iw, 1)
        let o = map(x, y, iw)
        let v = UIView(frame: CGRect(x: o.x, y: o.y, width: w * s, height: h * s))
        v.layer.cornerRadius = 8
        v.layer.borderWidth = 2; v.layer.borderColor = UIColor(red: 0.36, green: 0.52, blue: 1, alpha: 0.95).cgColor
        v.backgroundColor = UIColor(red: 0.36, green: 0.52, blue: 1, alpha: 0.10)
        v.alpha = 0
        insertSubview(v, belowSubview: cursor)
        UIView.animateKeyframes(withDuration: 0.75, delay: 0) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.2) { v.alpha = 1 }
            UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) { v.alpha = 0 }
        } completion: { _ in v.removeFromSuperview() }
    }

    /// 开始 / 结束操控：边框呼吸；结束后光标再停几秒，切过来还能看到模型刚点的位置。
    func setActive(_ on: Bool) {
        token += 1
        let t = token
        if on {
            glow.removeAllAnimations()
            glow.opacity = 1
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.35; a.toValue = 1; a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(a, forKey: "pulse")
        } else {
            glow.removeAllAnimations(); glow.opacity = 0
            UIView.animate(withDuration: 0.6, delay: 6, options: [.allowUserInteraction]) {
                if self.token == t { self.cursor.alpha = 0 }
            }
        }
    }
}

/// 接收网页里 agent.js 发来的光标指令
final class PtrProbe: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let k = d["k"] as? String else { return }
        func f(_ n: String) -> CGFloat { CGFloat((d[n] as? Double) ?? Double((d[n] as? Int) ?? 0)) }
        Task { @MainActor in
            guard let o = self.tab?.overlay else { return }
            switch k {
            case "move": o.move(f("x"), f("y"), iw: f("iw"), dur: Double(f("dur")))
            case "press": o.press(f("x"), f("y"), iw: f("iw"))
            case "rect": o.rect(f("x"), f("y"), f("w"), f("h"), iw: f("iw"))
            default: break
            }
        }
    }
}

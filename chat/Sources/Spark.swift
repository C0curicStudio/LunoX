import SwiftUI

// Hugluno（Max-agent）的标志与思考动效：竖直弹簧线圈绕轴匀速转动，青色圆点是交付锚点。

enum SparkMath {
    static let tau = Double.pi * 2
    static let R = 8.4, RR = 2.55, CC = 0.62
    static let TH = tau * 4.5, THS = 0.65, H = 22.0
    static let NP = 110
    private static let range: (lo: Double, hi: Double) = {
        var lo = 1e9, hi = -1e9
        for i in 0...400 {
            let t = THS + (TH - THS) * Double(i) / 400
            let y = CC * t + RR * sin(t)
            lo = min(lo, y); hi = max(hi, y)
        }
        return (lo, hi)
    }()
    static let K0 = H / (range.hi - range.lo)
    static let C0 = (range.hi + range.lo) / 2 - CC * (TH + THS) / 2

    static func point(_ t: Double, _ f: Double) -> (x: Double, y: Double) {
        (R * cos(t + f), (CC * t + RR * sin(t + f) - (CC * (TH + THS) / 2 + C0)) * K0)
    }
}

struct SparkLogo: View {
    var size: CGFloat = 24
    var spinning = true
    var color: Color = Theme.text
    private let dot = Color(red: 0.122, green: 0.749, blue: 0.659)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 45, paused: !spinning)) { ctx in
            let f = spinning ? ctx.date.timeIntervalSinceReferenceDate * 1.25 : 0
            Canvas { gc, sz in
                let s = min(sz.width, sz.height) / 28
                let o = CGPoint(x: sz.width / 2, y: sz.height / 2)
                var p = Path()
                for i in 0...SparkMath.NP {
                    let t = SparkMath.THS + (SparkMath.TH - SparkMath.THS) * Double(i) / Double(SparkMath.NP)
                    let q = SparkMath.point(t, f)
                    let pt = CGPoint(x: o.x + q.x * s, y: o.y + q.y * s)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                gc.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2.8 * s, lineCap: .round, lineJoin: .round))
                let d = SparkMath.point(SparkMath.THS, f)
                let r = 1.45 * s * 1.25
                gc.fill(Path(ellipseIn: CGRect(x: o.x + d.x * s - r, y: o.y + d.y * s - r, width: r * 2, height: r * 2)), with: .color(dot))
            }
            .frame(width: size, height: size)
        }
    }
}

/// 思考中：转动的小标志（比静止时略大）。
struct ThinkingMark: View {
    var body: some View { SparkLogo(size: 30, spinning: true).scaleEffect(1.2).frame(height: 34, alignment: .leading) }
}

/// 首页的横向线圈：渐变线条匀速转动，下面一句问候。
struct CoilHeader: View {
    @Environment(\.colorScheme) private var scheme
    @State private var greeting = CoilHeader.pickGreeting()

    private static let pools: [String: [String]] = [
        "morning": ["早安，脑子开机了吗？", "早上好，今天想先折腾点什么？"],
        "afternoon": ["下午好，困意正在逼近，要不要一起抵抗？", "午后的我最适合干一件奇怪的事。"],
        "evening": ["晚上好，今天的灵感都放哪儿了？", "夜幕降临，正是胡思乱想的好时候。"],
        "night": ["夜深了，你的脑子还在转？巧了，我也是。", "凌晨的问题通常最有意思，说吧。"],
        "any": ["你好呀，人类。今天想拯救什么？", "我刚伸了个懒腰，线圈都松开了。", "把难题交给我，你去喝口水。", "这里没有蠢问题，只有还没问出口的。",
                "嗨。然后呢？", "今天也一起搞点事情吧。", "你一来，我的线圈就精神了。", "先说你想要什么，再说你有多急。",
                "有什么奇怪的问题？越奇怪越好。", "别客气，把脑子里最乱的那团丢过来。"],
    ]

    static func pickGreeting() -> String {
        let h = Calendar.current.component(.hour, from: Date())
        let slot = h >= 5 && h < 11 ? "morning" : h >= 11 && h < 17 ? "afternoon" : h >= 17 && h < 23 ? "evening" : "night"
        return ((pools[slot] ?? []) + (pools["any"] ?? [])).randomElement() ?? "你好"
    }

    var body: some View {
        VStack(spacing: 10) {
            TimelineView(.animation(minimumInterval: 1.0 / 40)) { ctx in
                Canvas { gc, sz in
                    let W = 2000.0, H = 88.0, N = 6.0, B = 118.0, C = 30.0
                    let A = (W - 28 - 2 * B) / (SparkMath.tau * N)
                    let f = ctx.date.timeIntervalSinceReferenceDate * 0.9
                    // 边界按 f = 0 算一次，转动时整条线不左右晃
                    var lo = 1e9, hi = -1e9
                    var t = 0.0
                    while t <= SparkMath.tau * N + 0.001 { let x = A * t - B * sin(t); lo = min(lo, x); hi = max(hi, x); t += 0.07 }
                    let dx = (W - (hi - lo)) / 2 - lo
                    let sx = sz.width * 1.3 / W, ox = -sz.width * 0.15
                    var p = Path()
                    t = 0
                    var first = true
                    while t <= SparkMath.tau * N + 0.001 {
                        let x = A * t - B * sin(t + f) + dx, y = C * cos(t + f) + H / 2
                        let pt = CGPoint(x: ox + x * sx, y: y * sz.height / H)
                        if first { p.move(to: pt); first = false } else { p.addLine(to: pt) }
                        t += 0.07
                    }
                    let accent = scheme == .dark ? Color(red: 0.451, green: 0.404, blue: 0.922) : Color(red: 0.357, green: 0.31, blue: 0.878)
                    let g = Gradient(colors: [accent, Color(red: 0.122, green: 0.749, blue: 0.659), Color(red: 0.545, green: 0.486, blue: 0.965)])
                    gc.stroke(p, with: .linearGradient(g, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: sz.width, y: 0)),
                              style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 88)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12), .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            Text(greeting).font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.text)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
        }
    }
}

/// Lunos 的标志：线圈转动 + 呼吸光晕，处处统一使用。
struct LunosMark: View {
    var size: CGFloat = 24
    var active = true
    var color: Color = Theme.text
    @State private var pulse = false

    var body: some View {
        SparkLogo(size: size, spinning: active, color: color)
            .scaleEffect(pulse ? 1.07 : 0.94)
            .shadow(color: Theme.accent.opacity(pulse ? 0.5 : 0.08), radius: pulse ? size * 0.32 : 1)
            .onAppear {
                guard active else { return }
                withAnimation(.easeInOut(duration: 1.7).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

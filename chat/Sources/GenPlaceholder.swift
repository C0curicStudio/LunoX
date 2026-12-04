import SwiftUI

/// 生成图片 / 视频时的等待动效：呼吸的点阵 + 流光文字 + 进度百分比（参考 ChatGPT 的出图动画）。
/// 接口没有真实进度，百分比按已用时间估算，最多走到 96%，完成时整块换成结果。
struct GenPlaceholder: View {
    let video: Bool
    let start: Date
    var note = ""

    private func progress(_ t: Double) -> Double { 0.96 * (1 - exp(-t / (video ? 75 : 13))) }

    private func title(_ p: Double) -> String {
        if video { return p < 0.9 ? "正在生成视频" : "即将完成" }
        switch p {
        case ..<0.25: return "正在勾勒草图"
        case ..<0.6: return "正在上色"
        case ..<0.88: return "正在润色细节"
        default: return "即将完成"
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let t = tl.date.timeIntervalSince(start)
            let p = progress(t)
            VStack(alignment: .leading, spacing: 14) {
                GenShimmer(text: title(p), time: tl.date.timeIntervalSinceReferenceDate)
                ZStack(alignment: .bottomTrailing) {
                    DotField(time: tl.date.timeIntervalSinceReferenceDate)
                    Text("\(Int(p * 100))%")
                        .font(.system(size: 15, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 14).frame(height: 36).glass(Capsule())
                        .padding(.trailing, video ? 14 : 18).padding(.bottom, 14)
                }
                .aspectRatio(video ? 16.0 / 9.0 : 0.74, contentMode: .fit)
                .frame(maxWidth: video ? 360 : 290)
                if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
            }
        }
    }
}

private struct GenShimmer: View {
    let text: String
    let time: Double
    var body: some View {
        let phase = CGFloat((time.truncatingRemainder(dividingBy: 1.8)) / 1.8)
        Text(text).font(.system(size: 17)).foregroundStyle(Theme.secondary.opacity(0.55))
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, Theme.text.opacity(0.95), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 0.55)
                        .offset(x: phase * g.size.width * 1.7 - g.size.width * 0.55)
                }
                .mask(Text(text).font(.system(size: 17)))
            }
    }
}

/// 点阵：几团柔和的光斑缓缓游走，经过的地方点变亮、变大、变蓝
private struct DotField: View {
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            let gap: CGFloat = 13.2
            let cols = max(Int(size.width / gap), 4), rows = max(Int(size.height / gap), 4)
            let sx = size.width / CGFloat(cols), sy = size.height / CGFloat(rows)
            let t = time
            // 三团光斑的位置随时间缓慢游走
            let blobs: [(CGFloat, CGFloat, CGFloat)] = (0..<3).map { k in
                let f = Double(k)
                return (CGFloat(0.5 + 0.34 * sin(t * 0.55 + f * 2.2)), CGFloat(0.5 + 0.36 * cos(t * 0.42 + f * 1.7)), CGFloat(0.20 + 0.05 * sin(t * 0.9 + f)))
            }
            for r in 0..<rows {
                for c in 0..<cols {
                    let nx = (CGFloat(c) + 0.5) / CGFloat(cols), ny = (CGFloat(r) + 0.5) / CGFloat(rows)
                    var v: CGFloat = 0
                    for b in blobs {
                        let d2 = (nx - b.0) * (nx - b.0) + (ny - b.1) * (ny - b.1)
                        v += exp(-d2 / (2 * b.2 * b.2))
                    }
                    v = min(v, 1)
                    let rad = 1.1 + 1.7 * v
                    let col = Color(red: 0.80 - 0.55 * v, green: 0.83 - 0.30 * v, blue: 0.97 - 0.02 * v).opacity(0.45 + 0.55 * v)
                    let x = (CGFloat(c) + 0.5) * sx, y = (CGFloat(r) + 0.5) * sy
                    ctx.fill(Path(ellipseIn: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2)), with: .color(col))
                }
            }
        }
        .drawingGroup()
    }
}

import SwiftUI
import MapKit
import CoreLocation

// 助手回复里的苹果地图链接（maps.apple.com）→ App 内小地图卡片 + “在苹果地图中打开”。
// 全部用系统 MapKit（搜索、路线、地图），只需要定位权限，不走第三方接口。

enum MapLinks {
    private static let bare = "https://maps\\.apple\\.com/[^\\s)\\]>\"'，。]*"

    static func find(_ text: String) -> [URL] {
        guard text.contains("maps.apple.com"), let re = try? NSRegularExpression(pattern: bare) else { return [] }
        let ns = text as NSString
        var out: [URL] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range).replacingOccurrences(of: "&amp;", with: "&")
            let u = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%#"))).flatMap { URL(string: $0) }
            if let u, !out.contains(u) { out.append(u) }
        }
        return out
    }

    /// 链接交给卡片显示，气泡里去掉
    static func strip(_ text: String) -> String {
        guard text.contains("maps.apple.com") else { return text }
        var s = text.replacingOccurrences(of: "\\[[^\\]\\n]*\\]\\(https://maps\\.apple\\.com/[^)\\s]*\\)", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: bare, with: "", options: .regularExpression)
        return s.replacingOccurrences(of: "\\(\\s*\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "（ *）", with: "", options: .regularExpression)
    }
}

struct MapSpec {
    var saddr: String?
    var daddr: String?
    var q: String?
    var ll: String?
    var mode = "d"          // d 驾车  w 步行  r 公交

    init(url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ k: String) -> String? {
            guard let x = items.first(where: { $0.name == k })?.value?.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespaces), !x.isEmpty else { return nil }
            return x
        }
        saddr = v("saddr"); daddr = v("daddr") ?? v("destination")
        q = v("q") ?? v("address") ?? v("name"); ll = v("ll")
        if let f = v("dirflg") { mode = f }
    }

    var isRoute: Bool { daddr != nil }
    var isPlace: Bool { q != nil || ll != nil }
}

private struct MapErr: Error { var text: String }

@MainActor @Observable
final class MapCardModel {
    var from: CLLocationCoordinate2D?
    var to: CLLocationCoordinate2D?
    var toName = ""
    var route: MKRoute?
    var steps: [String] = []
    var note: String?
    var transit = false
    var loading = true
    var camera: MapCameraPosition = .automatic
    private var started = false

    var summary: String {
        guard let r = route else { return "" }
        return "\(Self.modeName(modeKey)) \(max(1, Int((r.expectedTravelTime / 60).rounded()))) 分钟 · \(Self.dist(r.distance))"
    }
    private var modeKey = "d"

    /// 给助手看的结果
    var fact: String {
        let n = toName.isEmpty ? "终点" : toName
        if !summary.isEmpty { return "到 \(n)：\(summary)（估算）" }
        if transit { return "到 \(n)：公交请在苹果地图查看" }
        return ""
    }

    static func modeName(_ k: String) -> String { k == "w" ? "步行" : (k == "r" ? "公交" : "驾车") }
    static func dist(_ m: Double) -> String { m >= 1000 ? String(format: "%.1f 公里", m / 1000) : "\(Int(m)) 米" }

    func load(_ spec: MapSpec) async {
        guard !started else { return }
        started = true
        defer { loading = false }
        modeKey = spec.mode
        do {
            if let d = spec.daddr {
                let dest = try await Self.resolve(d)
                to = dest.coord; toName = dest.name
                let src: CLLocationCoordinate2D
                if let s = spec.saddr, !Self.isHere(s) { src = try await Self.resolve(s).coord }
                else { src = try await OneShotLocation().get().coordinate }
                from = src
                if spec.mode == "r" {
                    transit = true; note = "公交请在苹果地图中查看"
                    fit([src, dest.coord]); return
                }
                let req = MKDirections.Request()
                req.source = MKMapItem(placemark: MKPlacemark(coordinate: src))
                req.destination = MKMapItem(placemark: MKPlacemark(coordinate: dest.coord))
                req.transportType = spec.mode == "w" ? .walking : .automobile
                let res = try await MKDirections(request: req).calculate()
                guard let r = res.routes.first else { throw MapErr(text: "没有找到路线") }
                route = r
                steps = r.steps.map { $0.instructions }.filter { !$0.isEmpty }
                fit(rect: r.polyline.boundingMapRect)
            } else if let target = spec.ll ?? spec.q {
                let p = try await Self.resolve(target, hint: spec.q)
                to = p.coord; toName = p.name.isEmpty ? (spec.q ?? "") : p.name
                camera = .region(MKCoordinateRegion(center: p.coord, latitudinalMeters: 900, longitudinalMeters: 900))
            }
        } catch {
            note = (error as? MapErr)?.text ?? "路线暂时算不出来，可以点下面在苹果地图中打开"
        }
    }

    private func fit(_ cs: [CLLocationCoordinate2D]) {
        var rect = MKMapRect.null
        for c in cs { let p = MKMapPoint(c); rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0)) }
        fit(rect: rect)
    }

    private func fit(rect r: MKMapRect) {
        let dx = max(r.width * 0.25, 4000), dy = max(r.height * 0.25, 4000)
        camera = .rect(r.insetBy(dx: -dx, dy: -dy))
    }

    private static func isHere(_ s: String) -> Bool {
        let t = s.lowercased()
        return t.contains("current location") || t.contains("我的位置") || t.contains("当前位置")
    }

    private static func coord(_ s: String) -> CLLocationCoordinate2D? {
        let p = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 2, let a = p[0], let b = p[1], abs(a) <= 90, abs(b) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: a, longitude: b)
    }

    /// “纬度,经度” / “名字@纬度,经度” / 地名（用苹果地图搜索）
    private static func resolve(_ raw: String, hint: String? = nil) async throws -> (coord: CLLocationCoordinate2D, name: String) {
        let text = raw.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespaces)
        if let at = text.firstIndex(of: "@"), let c = coord(String(text[text.index(after: at)...])) {
            return (c, String(text[..<at]).trimmingCharacters(in: .whitespaces))
        }
        if let c = coord(text) { return (c, hint ?? "") }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        let res = try await MKLocalSearch(request: req).start()
        guard let it = res.mapItems.first else { throw MapErr(text: "苹果地图里没找到“\(text)”") }
        return (it.placemark.coordinate, it.name ?? text)
    }
}

struct MapCard: View {
    let url: URL
    var onResult: (String) -> Void = { _ in }
    @State private var model = MapCardModel()
    @State private var showSteps = false
    private var spec: MapSpec { MapSpec(url: url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if spec.isRoute || spec.isPlace {
                ZStack {
                    Map(position: Binding(get: { model.camera }, set: { model.camera = $0 }), interactionModes: []) {
                        if let r = model.route { MapPolyline(r.polyline).stroke(Theme.accent, lineWidth: 5) }
                        if let f = model.from { Marker("起点", systemImage: "figure.walk", coordinate: f).tint(.green) }
                        if let t = model.to { Marker(model.toName.isEmpty ? "终点" : model.toName, coordinate: t).tint(.red) }
                    }
                    .mapStyle(.standard)
                    if model.loading { ProgressView().padding(10).background(.ultraThinMaterial, in: Capsule()) }
                }
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { openMaps() }
                if !model.summary.isEmpty {
                    Text(model.summary).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("路线为估算，以苹果地图为准").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                } else if !model.toName.isEmpty, spec.isPlace, !spec.isRoute {
                    Text(model.toName).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                }
                if let n = model.note { Text(n).font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                if !model.steps.isEmpty {
                    Button { withAnimation(.snappy) { showSteps.toggle() } } label: {
                        HStack { Text(showSteps ? "收起指引" : "分步指引（\(model.steps.count) 步）"); Image(systemName: showSteps ? "chevron.up" : "chevron.down").font(.system(size: 11)) }
                            .font(.system(size: 14)).foregroundStyle(Theme.accent).frame(minHeight: 32)
                    }.buttonStyle(.plain)
                    if showSteps {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(model.steps.enumerated()), id: \.offset) { i, s in
                                Text("\(i + 1). \(s)").font(.system(size: 14)).foregroundStyle(Theme.text)
                            }
                        }
                    }
                }
            }
            Button { Haptic.tap(); openMaps() } label: {
                Label("在苹果地图中打开", systemImage: "map.fill").font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: Capsule())
            }.buttonStyle(PressStyle(scale: 0.97))
        }
        .padding(12)
        .frame(maxWidth: UIScreen.main.bounds.width * 0.86, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .task { await model.load(spec); let f = model.fact; if !f.isEmpty { onResult(f) } }
    }

    private func openMaps() { UIApplication.shared.open(url) }
}

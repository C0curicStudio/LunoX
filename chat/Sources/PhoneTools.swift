import Foundation
import UIKit
import EventKit
import CoreLocation
import UserNotifications
import WebKit
import Vision
import NaturalLanguage

/// 手机能力工具（对应 Minis 的原生 offload）：日历、提醒事项、定位、天气、通知、剪贴板、设备信息、
/// 网页浏览、OCR、文本分析、打开链接。
enum PhoneTools {
    private static func def(_ name: String, _ desc: String, _ props: [String: Any] = [:], req: [String] = [],
                            run: @escaping @Sendable ([String: Any]) async -> (String, Bool)) -> ToolDef {
        var params: [String: Any] = ["type": "object", "properties": props]
        if !req.isEmpty { params["required"] = req }
        return ToolDef(name: name, schema: ["name": name, "description": desc, "parameters": params],
                       run: { a in
                           let o = (try? JSONSerialization.jsonObject(with: Data(a.utf8))) as? [String: Any] ?? [:]
                           let r = await run(o)
                           return (r.0, r.1)
                       })
    }

    private static func str(_ d: [String: Any], _ k: String) -> String { (d[k] as? String) ?? "" }
    private static func num(_ d: [String: Any], _ k: String) -> Double? { (d[k] as? Double) ?? (d[k] as? Int).map(Double.init) }

    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        for f in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let df = DateFormatter(); df.dateFormat = f; df.locale = Locale(identifier: "en_US_POSIX")
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    private static func fmt(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "zh_CN")
        return f.string(from: d)
    }

    static func build(_ ctx: ToolContext) -> [ToolDef] {
        let p = ctx.prefs
        var t: [ToolDef] = []
        let dateHint = "时间格式：yyyy-MM-dd HH:mm（本地时间）"

        if p.toolCalendar {
            t.append(def("calendar_list_events", "列出未来若干天内的日历日程", ["days": ["type": "integer", "description": "天数，默认 7"]]) { a in
                let es = EKEventStore()
                guard (try? await es.requestFullAccessToEvents()) == true else { return ("没有日历权限，请在系统设置里允许", true) }
                let days = Int(num(a, "days") ?? 7)
                let end = Calendar.current.date(byAdding: .day, value: max(1, min(days, 90)), to: Date())!
                let evs = es.events(matching: es.predicateForEvents(withStart: Date(), end: end, calendars: nil)).sorted { $0.startDate < $1.startDate }
                if evs.isEmpty { return ("这段时间没有日程", false) }
                return (evs.prefix(50).map { "\(fmt($0.startDate)) – \(fmt($0.endDate))  \($0.title ?? "")\($0.location.map { " @\($0)" } ?? "")" }.joined(separator: "\n"), false)
            })
            t.append(def("calendar_add_event", "添加日历日程。" + dateHint,
                         ["title": ["type": "string"], "start": ["type": "string", "description": "开始时间"],
                          "end": ["type": "string", "description": "结束时间，默认开始后 1 小时"],
                          "location": ["type": "string"], "notes": ["type": "string"]], req: ["title", "start"]) { a in
                let es = EKEventStore()
                guard (try? await es.requestFullAccessToEvents()) == true else { return ("没有日历权限，请在系统设置里允许", true) }
                guard let s = parseDate(str(a, "start")) else { return ("开始时间格式无法识别", true) }
                let e = EKEvent(eventStore: es)
                e.title = str(a, "title"); e.startDate = s
                e.endDate = parseDate(str(a, "end")) ?? s.addingTimeInterval(3600)
                if !str(a, "location").isEmpty { e.location = str(a, "location") }
                if !str(a, "notes").isEmpty { e.notes = str(a, "notes") }
                e.calendar = es.defaultCalendarForNewEvents
                do { try es.save(e, span: .thisEvent); return ("已添加：\(e.title ?? "") \(fmt(s))", false) }
                catch { return ("保存失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolReminders {
            t.append(def("reminders_list", "列出未完成的提醒事项") { _ in
                let es = EKEventStore()
                guard (try? await es.requestFullAccessToReminders()) == true else { return ("没有提醒事项权限，请在系统设置里允许", true) }
                let items: [EKReminder] = await withCheckedContinuation { c in
                    es.fetchReminders(matching: es.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { c.resume(returning: $0 ?? []) }
                }
                if items.isEmpty { return ("没有未完成的提醒", false) }
                return (items.prefix(50).map { r in
                    let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " （\(fmt($0))）" } ?? ""
                    return "• \(r.title ?? "")\(due)"
                }.joined(separator: "\n"), false)
            })
            t.append(def("reminders_add", "添加提醒事项。" + dateHint,
                         ["title": ["type": "string"], "due": ["type": "string", "description": "到期时间，可选"]], req: ["title"]) { a in
                let es = EKEventStore()
                guard (try? await es.requestFullAccessToReminders()) == true else { return ("没有提醒事项权限，请在系统设置里允许", true) }
                let r = EKReminder(eventStore: es)
                r.title = str(a, "title"); r.calendar = es.defaultCalendarForNewReminders()
                if let d = parseDate(str(a, "due")) {
                    r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
                    r.addAlarm(EKAlarm(absoluteDate: d))
                }
                do { try es.save(r, commit: true); return ("已添加提醒：\(r.title ?? "")", false) }
                catch { return ("保存失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolLocation {
            t.append(def("get_location", "获取手机当前位置（经纬度和地址）") { _ in
                do {
                    let loc = try await OneShotLocation().get()
                    var out = String(format: "纬度 %.5f，经度 %.5f（精度约 %.0f 米）", loc.coordinate.latitude, loc.coordinate.longitude, loc.horizontalAccuracy)
                    if let pm = try? await CLGeocoder().reverseGeocodeLocation(loc).first {
                        out += "\n地址：" + [pm.country, pm.administrativeArea, pm.locality, pm.subLocality, pm.thoroughfare].compactMap { $0 }.joined()
                    }
                    return (out, false)
                } catch { return ("定位失败：\(error.localizedDescription)", true) }
            })
            t.append(def("geocode", "把地址转换成经纬度", ["address": ["type": "string"]], req: ["address"]) { a in
                guard let pm = try? await CLGeocoder().geocodeAddressString(str(a, "address")).first, let l = pm.location else { return ("没找到这个地址", true) }
                return (String(format: "%@：纬度 %.5f，经度 %.5f", pm.name ?? str(a, "address"), l.coordinate.latitude, l.coordinate.longitude), false)
            })
            t.append(def("get_weather", "查询天气（Open-Meteo）。不给经纬度时使用手机当前位置。",
                         ["latitude": ["type": "number"], "longitude": ["type": "number"]]) { a in
                var lat = num(a, "latitude"), lon = num(a, "longitude")
                if lat == nil || lon == nil {
                    guard let l = try? await OneShotLocation().get() else { return ("无法获取位置，请提供经纬度", true) }
                    lat = l.coordinate.latitude; lon = l.coordinate.longitude
                }
                let u = "https://api.open-meteo.com/v1/forecast?latitude=\(lat!)&longitude=\(lon!)&current=temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,wind_speed_10m&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code&timezone=auto&forecast_days=3"
                guard let url = URL(string: u), let (d, _) = try? await URLSession.shared.data(from: url) else { return ("天气服务不可用", true) }
                return (String(decoding: d, as: UTF8.self) + "\n（weather_code 为 WMO 天气代码：0 晴，1-3 多云，45/48 雾，51-67 雨，71-77 雪，80-82 阵雨，95-99 雷暴）", false)
            })
        }

        if p.toolClipboard {
            t.append(def("clipboard_read", "读取剪贴板文字") { _ in (await MainActor.run { UIPasteboard.general.string } ?? "（剪贴板为空）", false) })
            t.append(def("clipboard_write", "把文字写入剪贴板", ["text": ["type": "string"]], req: ["text"]) { a in
                await MainActor.run { UIPasteboard.general.string = str(a, "text") }
                return ("已复制到剪贴板", false)
            })
        }

        if p.toolDevice {
            t.append(def("device_info", "查询设备信息：型号、系统、电量、存储、内存、低电量模式、温度状态") { _ in
                let s: String = await MainActor.run {
                    let d = UIDevice.current
                    d.isBatteryMonitoringEnabled = true
                    let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
                    let thermal = ["正常", "略热", "较热", "过热"][min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
                    return """
                    设备：\(d.model)（\(d.systemName) \(d.systemVersion)）
                    电量：\(Int(max(d.batteryLevel, 0) * 100))%\(d.batteryState == .charging ? "（充电中）" : "")
                    低电量模式：\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "开" : "关")
                    内存：\(String(format: "%.1f", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)) GB
                    可用存储：\(String(format: "%.1f", Double(free) / 1_073_741_824)) GB
                    温度状态：\(thermal)
                    """
                }
                return (s, false)
            })
        }

        if p.toolNotify {
            t.append(def("schedule_notification", "设置一条本地通知（定时提醒）。给 seconds（多少秒后）或 at（具体时间）。",
                         ["title": ["type": "string"], "body": ["type": "string"], "seconds": ["type": "number"], "at": ["type": "string"]],
                         req: ["title"]) { a in
                let c = UNUserNotificationCenter.current()
                guard (try? await c.requestAuthorization(options: [.alert, .sound])) == true else { return ("没有通知权限，请在系统设置里允许", true) }
                var secs = num(a, "seconds") ?? 0
                if let d = parseDate(str(a, "at")) { secs = d.timeIntervalSinceNow }
                guard secs >= 1 else { return ("请提供 seconds 或将来的 at 时间", true) }
                let m = UNMutableNotificationContent()
                m.title = str(a, "title"); m.body = str(a, "body"); m.sound = .default
                let r = UNNotificationRequest(identifier: UUID().uuidString, content: m, trigger: UNTimeIntervalNotificationTrigger(timeInterval: secs, repeats: false))
                do { try await c.add(r); return ("已设置，\(Int(secs)) 秒后提醒", false) } catch { return ("设置失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolBrowser {
            t.append(def("browse_page", "用内置浏览器打开网页（会执行 JavaScript），返回渲染后的页面文字；可选再执行一段 JS 并返回结果。适合动态网页。",
                         ["url": ["type": "string"], "js": ["type": "string", "description": "可选：加载完成后执行的 JavaScript 表达式，结果会返回"]],
                         req: ["url"]) { a in
                guard let url = URL(string: str(a, "url")), url.scheme?.hasPrefix("http") == true else { return ("地址无效", true) }
                do { return (try await WebFetcher().fetch(url, js: str(a, "js")), false) }
                catch { return ("打开失败：\(error.localizedDescription)", true) }
            })
            t.append(def("open_url", "用系统打开链接或 App（http、tel:、maps:、shortcuts:// 等）", ["url": ["type": "string"]], req: ["url"]) { a in
                guard let url = URL(string: str(a, "url")) else { return ("地址无效", true) }
                let ok = await MainActor.run { UIApplication.shared.open(url) }
                _ = ok
                return ("已请求打开", false)
            })
        }

        if p.toolPhotos, let img = ctx.lastImage {
            t.append(def("ocr_image", "识别用户最近发送的那张图片里的文字（OCR，支持中英文）") { _ in
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                req.usesLanguageCorrection = true
                do {
                    try VNImageRequestHandler(data: img).perform([req])
                    let text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                    return (text.isEmpty ? "没有识别到文字" : text, false)
                } catch { return ("识别失败：\(error.localizedDescription)", true) }
            })
            t.append(def("classify_image", "识别用户最近发送的那张图片里是什么（场景/物体标签）") { _ in
                let req = VNClassifyImageRequest()
                do {
                    try VNImageRequestHandler(data: img).perform([req])
                    let top = (req.results ?? []).filter { $0.confidence > 0.1 }.prefix(8)
                    return (top.map { "\($0.identifier)（\(Int($0.confidence * 100))%）" }.joined(separator: "、"), false)
                } catch { return ("识别失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolNLP {
            t.append(def("text_analyze", "分析文本：语言、情感倾向、人名/地名/机构名", ["text": ["type": "string"]], req: ["text"]) { a in
                let text = str(a, "text")
                let lang = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "未知"
                let sentTagger = NLTagger(tagSchemes: [.sentimentScore]); sentTagger.string = text
                let score = sentTagger.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore).0.flatMap { Double($0.rawValue) } ?? 0
                let nameTagger = NLTagger(tagSchemes: [.nameType]); nameTagger.string = text
                var ents: [String] = []
                nameTagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                                         options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
                    if let tag, [.personalName, .placeName, .organizationName].contains(tag) { ents.append("\(text[r])（\(tag.rawValue)）") }
                    return true
                }
                return ("语言：\(lang)\n情感：\(String(format: "%.2f", score))（-1 负面 … 1 正面）\n实体：\(ents.isEmpty ? "无" : ents.joined(separator: "、"))", false)
            })
        }
        return t
    }
}

// MARK: 辅助

@MainActor
final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let mgr = CLLocationManager()
    private var cont: CheckedContinuation<CLLocation, Error>?

    func get() async throws -> CLLocation {
        mgr.delegate = self
        if mgr.authorizationStatus == .notDetermined {
            mgr.requestWhenInUseAuthorization()
            for _ in 0..<40 where mgr.authorizationStatus == .notDetermined { try await Task.sleep(nanoseconds: 500_000_000) }
        }
        guard mgr.authorizationStatus == .authorizedWhenInUse || mgr.authorizationStatus == .authorizedAlways else {
            throw LLMError(message: "没有定位权限，请在系统设置里允许")
        }
        return try await withCheckedThrowingContinuation { c in
            cont = c
            mgr.desiredAccuracy = kCLLocationAccuracyHundredMeters
            mgr.requestLocation()
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        Task { @MainActor in if let l = locs.last { self.cont?.resume(returning: l); self.cont = nil } }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.cont?.resume(throwing: error); self.cont = nil }
    }
}

@MainActor
final class WebFetcher: NSObject, WKNavigationDelegate {
    private var web: WKWebView?
    private var cont: CheckedContinuation<Void, Error>?

    func fetch(_ url: URL, js: String) async throws -> String {
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        w.navigationDelegate = self
        w.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        web = w
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            cont = c
            w.load(URLRequest(url: url, timeoutInterval: 20))
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
                self?.cont?.resume(throwing: LLMError(message: "加载超时")); self?.cont = nil
            }
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let script = js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "document.body.innerText" : js
        let result = try await w.evaluateJavaScript(script)
        web = nil
        let text = (result as? String) ?? String(describing: result ?? "")
        return String(text.prefix(8000))
    }

    nonisolated func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        Task { @MainActor in self.cont?.resume(); self.cont = nil }
    }
    nonisolated func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
        Task { @MainActor in self.cont?.resume(throwing: e); self.cont = nil }
    }
    nonisolated func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        Task { @MainActor in self.cont?.resume(throwing: e); self.cont = nil }
    }
}

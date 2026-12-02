import Foundation
import HealthKit
import CoreBluetooth
import CoreNFC
import HomeKit
import UserNotifications

/// 健康、蓝牙、NFC、HomeKit、定时任务。需要对应的系统权限/签名权限，没有时会返回错误提示。
enum HardwareTools {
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

    static func build(_ ctx: ToolContext) -> [ToolDef] {
        let p = ctx.prefs
        var t: [ToolDef] = []

        if p.toolHealth {
            t.append(def("health_summary", "读取“健康”App 里最近几天的步数、步行距离、活动能量和最近心率",
                         ["days": ["type": "integer", "description": "天数，默认 3"]]) { a in
                guard HKHealthStore.isHealthDataAvailable() else { return ("此设备不支持健康数据", true) }
                let days = max(1, min(Int((a["days"] as? Int) ?? 3), 30))
                do { return (try await HealthReader.summary(days: days), false) }
                catch { return ("读取失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolBluetooth {
            t.append(def("bluetooth_scan", "扫描附近的蓝牙设备，返回名称和信号强度") { _ in
                (await BluetoothScanner().scan(seconds: 5), false)
            })
        }

        if p.toolNFC {
            t.append(def("nfc_read", "读取一张 NFC 标签里的 NDEF 内容（需要把标签靠近手机顶部）") { _ in
                do { return (try await NFCReader().read(), false) }
                catch { return ("读取失败：\(error.localizedDescription)", true) }
            })
        }

        if p.toolHome {
            t.append(def("home_list", "列出 HomeKit 里的家庭、房间和配件") { _ in
                (await HomeControl().list(), false)
            })
            t.append(def("home_set_power", "打开或关闭某个 HomeKit 配件（灯、插座等）",
                         ["name": ["type": "string", "description": "配件名称"], "on": ["type": "boolean"]], req: ["name", "on"]) { a in
                let r = await HomeControl().setPower(name: (a["name"] as? String) ?? "", on: (a["on"] as? Bool) ?? false)
                return (r.0, r.1)
            })
        }

        if p.toolSchedule {
            t.append(def("schedule_task", "安排一个定时任务：到点后手机弹出通知，点开通知会自动用这段提示词开启一个新对话并让助手执行。",
                         ["prompt": ["type": "string", "description": "到点要让助手执行的指令"],
                          "seconds": ["type": "number", "description": "多少秒后"],
                          "at": ["type": "string", "description": "具体时间 yyyy-MM-dd HH:mm（本地）"],
                          "title": ["type": "string"]], req: ["prompt"]) { a in
                let c = UNUserNotificationCenter.current()
                guard (try? await c.requestAuthorization(options: [.alert, .sound])) == true else { return ("没有通知权限", true) }
                var secs = (a["seconds"] as? Double) ?? Double((a["at"] as? Int) ?? 0)
                if let at = a["at"] as? String, let d = PhoneTools.parseDate(at) { secs = d.timeIntervalSinceNow }
                guard secs >= 1 else { return ("请提供 seconds 或将来的 at 时间", true) }
                let prompt = (a["prompt"] as? String) ?? ""
                let m = UNMutableNotificationContent()
                m.title = (a["title"] as? String) ?? "LunoChat 定时任务"
                m.body = String(prompt.prefix(80)); m.sound = .default
                m.userInfo = ["prompt": prompt]
                let r = UNNotificationRequest(identifier: UUID().uuidString, content: m, trigger: UNTimeIntervalNotificationTrigger(timeInterval: secs, repeats: false))
                do { try await c.add(r); return ("已安排，\(Int(secs)) 秒后提醒；点开通知即可执行", false) }
                catch { return ("安排失败：\(error.localizedDescription)", true) }
            })
        }
        return t
    }
}

// MARK: HealthKit

enum HealthReader {
    static func summary(days: Int) async throws -> String {
        let store = HKHealthStore()
        let types: [(HKQuantityTypeIdentifier, HKUnit, String)] = [
            (.stepCount, .count(), "步数"),
            (.distanceWalkingRunning, .meterUnit(with: .kilo), "步行距离(km)"),
            (.activeEnergyBurned, .kilocalorie(), "活动能量(千卡)"),
        ]
        var read = Set<HKObjectType>()
        for (id, _, _) in types { if let q = HKObjectType.quantityType(forIdentifier: id) { read.insert(q) } }
        if let hr = HKObjectType.quantityType(forIdentifier: .heartRate) { read.insert(hr) }
        try await store.requestAuthorization(toShare: [], read: read)

        let cal = Calendar.current
        let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -(days - 1), to: Date())!)
        var lines: [String] = []
        for (id, unit, label) in types {
            guard let type = HKObjectType.quantityType(forIdentifier: id) else { continue }
            let values: [String] = try await withCheckedThrowingContinuation { cont in
                let q = HKStatisticsCollectionQuery(quantityType: type,
                                                    quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: Date()),
                                                    options: .cumulativeSum, anchorDate: start, intervalComponents: DateComponents(day: 1))
                q.initialResultsHandler = { _, result, error in
                    if let error { cont.resume(throwing: error); return }
                    var out: [String] = []
                    result?.enumerateStatistics(from: start, to: Date()) { s, _ in
                        let v = s.sumQuantity()?.doubleValue(for: unit) ?? 0
                        let f = DateFormatter(); f.dateFormat = "MM-dd"
                        out.append("\(f.string(from: s.startDate)): \(String(format: v >= 100 ? "%.0f" : "%.1f", v))")
                    }
                    cont.resume(returning: out)
                }
                store.execute(q)
            }
            lines.append("\(label)：" + values.joined(separator: "，"))
        }
        if let hr = HKObjectType.quantityType(forIdentifier: .heartRate) {
            let sample: HKQuantitySample? = await withCheckedContinuation { cont in
                let q = HKSampleQuery(sampleType: hr, predicate: nil, limit: 1,
                                      sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, r, _ in
                    cont.resume(returning: r?.first as? HKQuantitySample)
                }
                store.execute(q)
            }
            if let s = sample {
                lines.append("最近心率：\(Int(s.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())))) 次/分")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: 蓝牙

final class BluetoothScanner: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private var central: CBCentralManager?
    private var found: [UUID: (String, Int)] = [:]
    private var stateCont: CheckedContinuation<Void, Never>?

    func scan(seconds: Double) async -> String {
        central = CBCentralManager(delegate: self, queue: .global())
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            stateCont = c
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in self?.stateCont?.resume(); self?.stateCont = nil }
        }
        guard let central, central.state == .poweredOn else { return "蓝牙不可用或没有权限（需要在系统设置里允许蓝牙）" }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        central.stopScan()
        if found.isEmpty { return "没有发现蓝牙设备" }
        return found.values.sorted { $0.1 > $1.1 }.prefix(30).map { "\($0.0)（信号 \($0.1) dBm）" }.joined(separator: "\n")
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state != .unknown { stateCont?.resume(); stateCont = nil }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "未命名设备"
        found[p.identifier] = (name, rssi.intValue)
    }
}

// MARK: NFC

final class NFCReader: NSObject, NFCNDEFReaderSessionDelegate, @unchecked Sendable {
    private var session: NFCNDEFReaderSession?
    private var cont: CheckedContinuation<String, Error>?

    func read() async throws -> String {
        guard NFCNDEFReaderSession.readingAvailable else { throw LLMError(message: "此设备不支持 NFC 读取") }
        return try await withCheckedThrowingContinuation { c in
            cont = c
            session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
            session?.alertMessage = "把 NFC 标签靠近手机顶部"
            session?.begin()
        }
    }

    func readerSession(_ s: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        if let c = cont { c.resume(throwing: error); cont = nil }
    }
    func readerSession(_ s: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        var out: [String] = []
        for m in messages {
            for r in m.records {
                if let u = r.wellKnownTypeURIPayload() { out.append("URL：\(u.absoluteString)") }
                else {
                    let (text, _) = r.wellKnownTypeTextPayload()
                    if let t = text { out.append("文本：\(t)") } else { out.append("记录（\(r.payload.count) 字节）") }
                }
            }
        }
        if let c = cont { c.resume(returning: out.isEmpty ? "标签是空的" : out.joined(separator: "\n")); cont = nil }
    }
}

// MARK: HomeKit

@MainActor
final class HomeControl: NSObject, HMHomeManagerDelegate {
    private let mgr = HMHomeManager()
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        mgr.delegate = self
    }

    private func waitReady() async {
        if ready || !mgr.homes.isEmpty { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiter = c
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.waiter?.resume(); self?.waiter = nil }
        }
    }

    nonisolated func homeManagerDidUpdateHomes(_ m: HMHomeManager) {
        Task { @MainActor in self.ready = true; self.waiter?.resume(); self.waiter = nil }
    }

    func list() async -> String {
        await waitReady()
        if mgr.homes.isEmpty { return "没有 HomeKit 家庭（或没有权限）" }
        var out: [String] = []
        for h in mgr.homes {
            out.append("家庭：\(h.name)")
            for a in h.accessories { out.append("  • \(a.name)\(a.room.map { "（\($0.name)）" } ?? "")\(a.isReachable ? "" : " [不可达]")") }
        }
        return out.joined(separator: "\n")
    }

    func setPower(name: String, on: Bool) async -> (String, Bool) {
        await waitReady()
        for h in mgr.homes {
            for a in h.accessories where a.name.localizedCaseInsensitiveContains(name) {
                for s in a.services {
                    for c in s.characteristics where c.characteristicType == HMCharacteristicTypePowerState {
                        do {
                            try await c.writeValue(on)
                            return ("已\(on ? "打开" : "关闭")：\(a.name)", false)
                        } catch { return ("控制失败：\(error.localizedDescription)", true) }
                    }
                }
            }
        }
        return ("没找到可开关的配件：\(name)", true)
    }
}

import Foundation

/// 屏幕共享帧：广播扩展把最新一帧写进 App Group，主 App 读取。
enum ScreenFrame {
    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.group)?.appendingPathComponent("screen.jpg")
    }

    /// 最近 `maxAge` 秒内的一帧（没有在共享就返回 nil）。
    static func latest(maxAge: TimeInterval = 8) -> Data? {
        guard let u = url, let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
              let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < maxAge else { return nil }
        return try? Data(contentsOf: u)
    }

    static var isLive: Bool { latest() != nil }

    static func clear() { if let u = url { try? FileManager.default.removeItem(at: u) } }
}

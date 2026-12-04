import SwiftUI
import WebKit

@MainActor @Observable
final class WebDownloads: NSObject, WKDownloadDelegate {
    struct Item: Identifiable {
        var id = UUID()
        var name: String
        var progress = 0.0
        var done = false
        var error: String?
        var fileURL: URL?
    }
    var items: [Item] = []
    @ObservationIgnored private var map: [ObjectIdentifier: UUID] = [:]
    @ObservationIgnored private var obs: [ObjectIdentifier: NSKeyValueObservation] = [:]

    func attach(_ d: WKDownload) {
        d.delegate = self
        let item = Item(name: d.originalRequest?.url?.lastPathComponent ?? "下载")
        map[ObjectIdentifier(d)] = item.id
        items.insert(item, at: 0)
        let key = ObjectIdentifier(d), id = item.id
        obs[key] = d.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let v = p.fractionCompleted
            Task { @MainActor in if let i = self?.items.firstIndex(where: { $0.id == id }) { self?.items[i].progress = v } }
        }
    }

    private func update(_ d: WKDownload, _ f: (inout Item) -> Void) {
        guard let id = map[ObjectIdentifier(d)], let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i])
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var dest = dir.appendingPathComponent(suggestedFilename)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = (suggestedFilename as NSString).deletingPathExtension, ext = (suggestedFilename as NSString).pathExtension
            dest = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        update(download) { $0.name = dest.lastPathComponent; $0.fileURL = dest }
        return dest
    }

    func downloadDidFinish(_ download: WKDownload) {
        update(download) { $0.done = true; $0.progress = 1 }
        obs[ObjectIdentifier(download)] = nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        update(download) { $0.error = error.localizedDescription }
        obs[ObjectIdentifier(download)] = nil
    }
}

@MainActor @Observable
final class BrowserStore {
    var tabs: [BrowserTab] = []
    var currentID: UUID?
    var bookmarks: [Bookmark] = []
    var history: [HistoryItem] = []
    var prefs = BrowserPrefs()
    let blocker = ContentBlocker()
    let downloads = WebDownloads()

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveWork: Task<Void, Never>?

    private struct Snapshot: Codable {
        var tabs: [SavedTab] = []
        var currentID: UUID?
        var bookmarks: [Bookmark] = []
        var history: [HistoryItem] = []
        var prefs: BrowserPrefs = BrowserPrefs()
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("browser.json")
        if let d = try? Data(contentsOf: fileURL), let s = try? JSONDecoder().decode(Snapshot.self, from: d) {
            bookmarks = s.bookmarks; history = s.history; prefs = s.prefs
            if s.prefs.restoreTabs {
                tabs = s.tabs.map { t in
                    let tab = BrowserTab(id: t.id, url: URL(string: t.url), title: t.title, desktop: t.desktop)
                    tab.store = self
                    return tab
                }
                currentID = s.currentID
            }
        }
        if tabs.isEmpty { _ = newTab(url: nil) }
        if currentID == nil || !tabs.contains(where: { $0.id == currentID }) { currentID = tabs.first?.id }
        if prefs.blockTrackers { Task { await blocker.prepare() } }
    }

    var engine: SearchEngine { SearchEngine.all.first { $0.id == prefs.engineID } ?? SearchEngine.all[0] }
    var current: BrowserTab? { tabs.first { $0.id == currentID } }

    // MARK: 标签页

    @discardableResult
    func newTab(url: URL?, isPrivate: Bool = false, config: WKWebViewConfiguration? = nil, select: Bool = true, chat: UUID? = nil) -> BrowserTab {
        let t = BrowserTab(url: url, isPrivate: isPrivate, desktop: prefs.desktopDefault, config: config)
        t.store = self
        tabs.append(t)
        if select { currentID = t.id; if let c = chat ?? chatContext, !isPrivate { bind(c, t) } }
        trimMemory()
        save()
        return t
    }

    // MARK: 每个聊天一个网页

    /// 现在正在看的聊天（用户手动开 / 切标签页时，归到这个聊天名下）
    var chatContext: UUID?
    @ObservationIgnored private var chatTabs: [String: String] = (UserDefaults.standard.dictionary(forKey: "chatTabs") as? [String: String]) ?? [:]

    func bind(_ chat: UUID, _ t: BrowserTab) {
        chatTabs[chat.uuidString] = t.id.uuidString
        UserDefaults.standard.set(chatTabs, forKey: "chatTabs")
    }

    func tab(for chat: UUID?) -> BrowserTab? {
        guard let chat, let tid = chatTabs[chat.uuidString] else { return nil }
        return tabs.first { $0.id.uuidString == tid }
    }

    /// 切到这个聊天自己的网页；没有就（create 时）新开一个空白页。
    @discardableResult
    func focus(chat: UUID?, create: Bool) -> BrowserTab? {
        guard let chat else { return current }
        if let t = tab(for: chat) {
            if currentID != t.id { select(t, bind: false) } else { t.ensureWebView() }
            return t
        }
        guard create else { return nil }
        return newTab(url: nil, chat: chat)
    }

    func select(_ t: BrowserTab, bind doBind: Bool = true) {
        if doBind, let c = chatContext, !t.isPrivate { bind(c, t) }
        if let c = current, c.id != t.id { Task { await c.captureThumbnail() } }
        current?.lastTouched = Date()
        currentID = t.id
        t.ensureWebView(); trimMemory(); save()
    }

    func close(_ t: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0.id == t.id }) else { return }
        t.suspend()
        ThumbStore.remove(t.id)
        tabs.remove(at: i)
        if tabs.isEmpty { _ = newTab(url: nil) }
        else if currentID == t.id { currentID = tabs[min(i, tabs.count - 1)].id; current?.ensureWebView() }
        save()
    }

    /// 当前页 + 最近用过的 1 个页保持活跃，其余挂起（省内存，状态保存在系统缓存里）。
    private func trimMemory() {
        let live = tabs.filter { $0.webView != nil && $0.id != currentID }.sorted { $0.lastTouched < $1.lastTouched }
        for t in live.dropLast(1) { t.suspend() }
    }

    /// 浏览器界面没显示、但 agent 还在操作时，让网页在窗口后面实时运行。
    func parkOffscreen(force: Bool = false) {
        guard let w = current?.webView,
              let win = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.windows.first(where: { $0.isKeyWindow }) else { return }
        if force || w.superview == nil || w.superview?.window == nil {
            w.frame = win.bounds; w.alpha = 0.01; w.isUserInteractionEnabled = false
            win.insertSubview(w, at: 0)
        }
    }

    /// 释放后台标签的网页内存；当前标签一直保留，下次打开不用重新加载。
    func suspendAll() {
        for t in tabs where t.id != currentID { t.suspend() }
    }

    func open(_ input: String, newTab: Bool = false) {
        guard let u = URLResolver.resolve(input, engine: engine) else { return }
        if newTab || current == nil { self.newTab(url: u) } else { current?.load(u) }
        save()
    }

    // MARK: 书签 / 历史

    func isBookmarked(_ u: URL?) -> Bool { u.map { x in bookmarks.contains { $0.url == x.absoluteString } } ?? false }

    func toggleBookmark(_ t: BrowserTab) {
        guard let u = t.url else { return }
        if let i = bookmarks.firstIndex(where: { $0.url == u.absoluteString }) { bookmarks.remove(at: i) }
        else { bookmarks.insert(Bookmark(title: t.title.isEmpty ? URLResolver.displayHost(u) : t.title, url: u.absoluteString), at: 0) }
        save()
    }

    func recordHistory(title: String, url: URL) {
        guard prefs.saveHistory, url.scheme?.hasPrefix("http") == true else { return }
        if let first = history.first, first.url == url.absoluteString { history[0].title = title.isEmpty ? first.title : title; return }
        history.insert(HistoryItem(title: title, url: url.absoluteString), at: 0)
        if history.count > 800 { history.removeLast(history.count - 800) }
    }

    func clearData() async {
        history = []
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        save()
    }

    // MARK: 持久化

    func save() {
        saveWork?.cancel()
        saveWork = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            let saved = self.tabs.filter { !$0.isPrivate }.map { SavedTab(id: $0.id, url: $0.url?.absoluteString ?? "", title: $0.title, desktop: $0.desktop) }
            let snap = Snapshot(tabs: saved, currentID: self.currentID, bookmarks: self.bookmarks, history: self.history, prefs: self.prefs)
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: self.fileURL, options: [.atomic, .completeFileProtection]) }
        }
    }
}

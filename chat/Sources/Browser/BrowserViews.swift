import SwiftUI
import WebKit

// MARK: WebView 承载

struct WebHost: UIViewRepresentable {
    let tab: BrowserTab

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ container: UIView, context: Context) {
        let w = tab.ensureWebView()
        if w.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            w.removeFromSuperview()
            w.frame = container.bounds
            w.alpha = 1; w.isUserInteractionEnabled = true
            w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(w)
        }
    }
}

// MARK: 浏览器主界面

struct BrowserView: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    @State private var showSearch = false
    @State private var showTabs = false
    @State private var showMenu = false
    @State private var showLibrary = false
    @State private var showFind = false
    @State private var showAI = false
    @State private var showBrowserSettings = false
    @State private var aiPrompt: String?

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let tab = browser.current {
                if tab.url == nil && !tab.isLoading {
                    StartPageView(openSearch: { showSearch = true }, askAI: { aiPrompt = nil; showAI = true })
                } else {
                    WebHost(tab: tab).id(tab.id).ignoresSafeArea(.container, edges: .bottom)
                        .overlay(alignment: .top) {
                            if tab.isLoading && tab.progress < 1 {
                                ProgressView(value: tab.progress).tint(Theme.text).scaleEffect(x: 1, y: 0.6)
                                    .transition(.opacity)
                            }
                        }
                }
            }
        }
        .overlay(alignment: .top) {
            if store.isStreaming {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("LunoX 正在操作").font(.system(size: 13, weight: .medium))
                    Button("停止") { store.stop() }.font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Theme.text).padding(.horizontal, 14).frame(height: 36).glass(Capsule())
                .padding(.top, 4).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: store.isStreaming)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if showFind, let tab = browser.current { FindBar(tab: tab) { showFind = false } }
                if browser.current?.compactBar == true && !showFind {
                    CompactBar(showAI: $showAI) { browser.current?.compactBar = false }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    BrowserBar(showSearch: $showSearch, showTabs: $showTabs, showMenu: $showMenu, showAI: $showAI)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.28), value: browser.current?.compactBar)
        }
        .sheet(isPresented: $showSearch) {
            SearchSheet(askAI: { q in showSearch = false; aiPrompt = q; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showAI = true } })
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showMenu) {
            BrowserMenu(showLibrary: $showLibrary, showFind: $showFind, showTabs: $showTabs, showSettings: $showBrowserSettings, close: { showMenu = false })
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showLibrary) { LibraryView().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showBrowserSettings) {
            NavigationStack {
                BrowserSettingsView()
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { showBrowserSettings = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAI) {
            AIPanelSheet(initialPrompt: aiPrompt)
                .presentationDetents([.fraction(0.42), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
                .presentationDragIndicator(.visible)
                .onDisappear { aiPrompt = nil }
        }
        .fullScreenCover(isPresented: $showTabs) { TabSwitcher(isPresented: $showTabs) }
        .onAppear { browser.current?.ensureWebView() }
        .onDisappear { browser.parkOffscreen(force: true); browser.suspendAll() }
        .onChange(of: store.openAIPanel) { _, v in if v { showAI = true; store.openAIPanel = false } }
        .onChange(of: store.browserPrompt) { _, v in
            if let v { aiPrompt = v; showAI = true; store.browserPrompt = nil }
        }
    }
}

// MARK: 底部栏

struct BrowserBar: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    @Binding var showSearch: Bool
    @Binding var showTabs: Bool
    @Binding var showMenu: Bool
    @Binding var showAI: Bool

    var body: some View {
        let tab = browser.current
        VStack(spacing: 6) {
            Button { showSearch = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: (tab?.url == nil) ? "magnifyingglass" : (tab?.secure == true ? "lock.fill" : "exclamationmark.triangle"))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                    Text(addressText(tab)).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    if let t = tab, t.url != nil {
                        Button { t.isLoading ? t.stop() : t.reload() } label: {
                            Image(systemName: t.isLoading ? "xmark" : "arrow.clockwise").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.trailing, -12)
                    }
                }
                .padding(.horizontal, 16).frame(height: 44)
                .glass(Capsule(), interactive: true)
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle(scale: 0.98))

            HStack(spacing: 0) {
                barButton("chevron.left", enabled: tab?.canGoBack == true) { tab?.goBack() }
                barButton("chevron.right", enabled: tab?.canGoForward == true) { tab?.goForward() }
                if browser.prefs.showAIButton {
                    Button { haptic(); showAI = true } label: {
                        SparkLogo(size: 22, spinning: store.isStreaming, color: Theme.onAccent)
                            .frame(width: 50, height: 36).background(Theme.accent, in: Capsule())
                            .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(PressStyle(scale: 0.92))
                }
                Button { Haptic.tap(); Task { await browser.current?.captureThumbnail(); showTabs = true } } label: {
                    Image(systemName: "square.on.square").font(.system(size: 18)).foregroundStyle(Theme.text)
                        .overlay(alignment: .topTrailing) {
                            Text("\(browser.tabs.count)").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent)
                                .padding(.horizontal, 4).background(Theme.accent, in: Capsule()).offset(x: 8, y: -7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(PressStyle(scale: 0.92))
                barButton("ellipsis", enabled: true) { showMenu = true }
            }
            .padding(.horizontal, 8).frame(height: 48)
            .glass(Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        // 整条栏（含按钮之间的空隙、四周的边距）都吃掉触摸，不再穿透到网页
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 4)
        .background(Color.white.opacity(0.001))
        .contentShape(Rectangle())
    }

    private func addressText(_ t: BrowserTab?) -> String {
        guard let t, t.url != nil else { return "搜索或输入网址" }
        let h = URLResolver.displayHost(t.url)
        return h.isEmpty ? (t.title.isEmpty ? "新标签页" : t.title) : h
    }

    private func barButton(_ icon: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium))
                .foregroundStyle(enabled ? Theme.text : Theme.secondary.opacity(0.4))
                .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(PressStyle(scale: 0.92)).disabled(!enabled)
    }
}

/// 向下滚动后收成一颗药丸：显示域名，点一下展开；右边保留 AI 入口。
struct CompactBar: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    @Binding var showAI: Bool
    let expand: () -> Void

    var body: some View {
        let tab = browser.current
        HStack(spacing: 0) {
            Button { Haptic.tap(); expand() } label: {
                HStack(spacing: 6) {
                    Image(systemName: tab?.secure == true ? "lock.fill" : "globe").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                    Text(URLResolver.displayHost(tab?.url).isEmpty ? "LunoX" : URLResolver.displayHost(tab?.url))
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                }
                .padding(.leading, 16).padding(.trailing, browser.prefs.showAIButton ? 10 : 16).frame(height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if browser.prefs.showAIButton {
                Button { Haptic.tap(); showAI = true } label: {
                    SparkLogo(size: 18, spinning: store.isStreaming, color: Theme.onAccent)
                        .frame(width: 38, height: 30).background(Theme.accent, in: Capsule())
                        .padding(.horizontal, 4).frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .glass(Capsule(), interactive: true)
        .contentShape(Capsule())
        .frame(maxWidth: 260)
        .padding(.horizontal, 10).padding(.vertical, 6).padding(.bottom, 4)
        .background(Color.white.opacity(0.001)).contentShape(Rectangle())
    }
}

struct FindBar: View {
    let tab: BrowserTab
    let done: () -> Void
    @State private var text = ""
    @State private var found = true
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
            TextField("在页面中查找", text: $text).focused($focused)
                .onSubmit { Task { found = await tab.find(text) } }
                .foregroundStyle(found ? Theme.text : Color.red)
            Button { Task { found = await tab.find(text, backwards: true) } } label: { Image(systemName: "chevron.up") }
            Button { Task { found = await tab.find(text) } } label: { Image(systemName: "chevron.down") }
            Button("完成", action: done)
        }
        .font(.system(size: 15)).padding(.horizontal, 14).frame(height: 42)
        .glass(Capsule()).padding(.horizontal, 14)
        .onAppear { focused = true }
    }
}

// MARK: 地址 / 搜索面板

struct SearchSheet: View {
    @Environment(BrowserStore.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let askAI: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private struct Match: Identifiable { var id: String { url }; let title: String; let url: String }

    private var matches: [Match] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        var out: [Match] = []
        for b in browser.bookmarks where b.title.lowercased().contains(q) || b.url.lowercased().contains(q) { out.append(Match(title: b.title, url: b.url)) }
        for h in browser.history where h.title.lowercased().contains(q) || h.url.lowercased().contains(q) {
            if !out.contains(where: { $0.url == h.url }) { out.append(Match(title: h.title, url: h.url)) }
        }
        return Array(out.prefix(6))
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                TextField("搜索或输入网址", text: $text)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch)
                    .submitLabel(.go).onSubmit(go)
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary) } }
            }
            .padding(.horizontal, 16).frame(height: 48).background(Theme.userBubble, in: Capsule())
            .padding(.horizontal, 16).padding(.top, 16)

            List {
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button(action: go) { Label(URLResolver.looksLikeHost(text.trimmingCharacters(in: .whitespaces)) ? "前往 \(text)" : "搜索 “\(text)”", systemImage: "arrow.up.right") }
                    Button { askAI(text) } label: { Label("问 AI：\(text)", systemImage: "sparkles") }
                    ForEach(matches) { m in
                        Button { browser.open(m.url); dismiss() } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title.isEmpty ? m.url : m.title).lineLimit(1)
                                Text(m.url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
        .onAppear { focused = true; text = browser.current?.url?.absoluteString ?? "" }
    }

    private func go() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        browser.open(t); dismiss()
    }
}

// MARK: 标签页切换

struct TabSwitcher: View {
    @Environment(BrowserStore.self) private var browser
    @Binding var isPresented: Bool
    @State private var privateMode = false
    @State private var confirmCloseAll = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(browser.tabs.filter { $0.isPrivate == privateMode }) { t in
                        VStack(spacing: 0) {
                            HStack {
                                Text(t.title.isEmpty ? (t.url == nil ? "新标签页" : URLResolver.displayHost(t.url)) : t.title)
                                    .font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(Theme.text)
                                Spacer(minLength: 4)
                                Button { Haptic.tap(); withAnimation(.snappy) { browser.close(t) } } label: {
                                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text)
                                        .frame(width: 34, height: 34).background(Theme.surface.opacity(0.9), in: Circle())
                                        .frame(width: 44, height: 40).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            .padding(.leading, 10).padding(.trailing, 2).padding(.vertical, 2)
                            ZStack {
                                Theme.surface
                                if let img = t.thumbnail { Image(uiImage: img).resizable().scaledToFill().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped() }
                                else { Image(systemName: "safari").font(.system(size: 28)).foregroundStyle(Theme.secondary.opacity(0.5)) }
                            }
                            .frame(height: 190)
                        }
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(t.id == browser.currentID ? Theme.accent : .clear, lineWidth: 2))
                        .onTapGesture { browser.select(t); isPresented = false }
                    }
                }
                .padding(14)
            }
            HStack {
                Button(privateMode ? "普通" : "无痕") { withAnimation { privateMode.toggle() } }
                    .frame(minWidth: 44, minHeight: 44)
                Button("关闭全部") { confirmCloseAll = true }
                    .frame(minHeight: 44).foregroundStyle(Color.red)
                Spacer()
                Button { browser.newTab(url: nil, isPrivate: privateMode); isPresented = false } label: {
                    Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.onAccent)
                        .frame(width: 52, height: 40).background(Theme.accent, in: Capsule())
                }
                Spacer()
                Button("完成") { isPresented = false }.frame(minWidth: 44, minHeight: 44)
            }
            .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).padding(.horizontal, 22).padding(.vertical, 12)
            .background(.bar)
        }
        .background(Theme.bg.ignoresSafeArea())
        .confirmationDialog("关闭这些标签页？", isPresented: $confirmCloseAll, titleVisibility: .visible) {
            Button("全部关闭", role: .destructive) {
                withAnimation(.snappy) { for t in browser.tabs.filter({ $0.isPrivate == privateMode }) { browser.close(t) } }
            }
        }
    }
}

// MARK: 起始页

struct StartPageView: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    let openSearch: () -> Void
    let askAI: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                CoilHeader().padding(.top, 40)
                Button(action: openSearch) {
                    HStack { Image(systemName: "magnifyingglass"); Text("搜索或输入网址"); Spacer() }
                        .foregroundStyle(Theme.secondary).padding(.horizontal, 18).frame(height: 50)
                        .background(Theme.userBubble, in: Capsule())
                }.buttonStyle(.plain).padding(.horizontal, 20)

                HStack(spacing: 12) {
                    action("bubble.left", "问 AI", askAI)
                    action("bubble.left.and.bubble.right", "对话") { store.showBrowser = false }
                    action("waveform", "语音通话") { store.showVoiceCall = true }
                }.padding(.horizontal, 20)

                if !browser.bookmarks.isEmpty {
                    section("书签") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 16) {
                            ForEach(browser.bookmarks.prefix(8)) { b in
                                Button { browser.open(b.url) } label: {
                                    VStack(spacing: 6) {
                                        Text(String((b.title.isEmpty ? URLResolver.displayHost(URL(string: b.url)) : b.title).prefix(1)).uppercased())
                                            .font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                                            .frame(width: 54, height: 54).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        Text(b.title.isEmpty ? URLResolver.displayHost(URL(string: b.url)) : b.title)
                                            .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !browser.history.isEmpty {
                    section("最近访问") {
                        VStack(spacing: 0) {
                            ForEach(browser.history.prefix(6)) { h in
                                Button { browser.open(h.url) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(h.title.isEmpty ? h.url : h.title).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(1)
                                            Text(URLResolver.displayHost(URL(string: h.url))).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                        }
                                        Spacer()
                                    }.padding(.vertical, 9)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 30)
        }
    }

    private func action(_ icon: String, _ title: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 64)
            .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(.plain)
    }

    private func section<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
            content()
        }.padding(.horizontal, 20)
    }
}

// MARK: 菜单

struct BrowserMenu: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    @Binding var showLibrary: Bool
    @Binding var showFind: Bool
    @Binding var showTabs: Bool
    @Binding var showSettings: Bool
    let close: () -> Void

    var body: some View {
        let tab = browser.current
        NavigationStack {
            List {
                Section {
                    row("plus", "新标签页") { browser.newTab(url: nil); close() }
                    row("eye.slash", "新无痕标签页") { browser.newTab(url: nil, isPrivate: true); close() }
                }
                if let tab, tab.url != nil {
                    Section {
                        row(browser.isBookmarked(tab.url) ? "bookmark.fill" : "bookmark", browser.isBookmarked(tab.url) ? "移除书签" : "加入书签") { browser.toggleBookmark(tab); close() }
                        if let u = tab.url { ShareLink(item: u) { Label("分享", systemImage: "square.and.arrow.up") } }
                        row("magnifyingglass", "在页面中查找") { close(); showFind = true }
                        row("desktopcomputer", tab.desktop ? "请求移动网站" : "请求桌面网站") { tab.toggleDesktop(); close() }
                        row("text.justify.leading", "阅读模式") { Task { await ReaderMode.enter(tab) }; close() }
                    }
                    Section("AI") {
                        row("doc.text.magnifyingglass", "总结本页") { close(); store.browserPrompt = "请总结当前网页的要点。" }
                        row("character.bubble", "翻译本页") { close(); store.browserPrompt = "请把当前网页的主要内容翻译成中文，保留结构。" }
                    }
                }
                Section {
                    row("books.vertical", "书签、历史与下载") { close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showLibrary = true } }
                    row("bubble.left.and.bubble.right", "对话") { close(); store.showBrowser = false }
                    row("waveform", "语音通话") { close(); store.showVoiceCall = true }
                    row("gearshape", "浏览器设置") { close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showSettings = true } }
                    row("slider.horizontal.3", "应用设置") { close(); store.showSettings = true }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("LunoX").navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ icon: String, _ title: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Label(title, systemImage: icon).foregroundStyle(Theme.text) }
    }
}

// MARK: 书签 / 历史 / 下载

struct LibraryView: View {
    @Environment(BrowserStore.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        @Bindable var browser = browser
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) { Text("书签").tag(0); Text("历史").tag(1); Text("下载").tag(2) }
                    .pickerStyle(.segmented).padding(14)
                List {
                    switch tab {
                    case 0:
                        ForEach(browser.bookmarks) { b in link(b.title, b.url) }
                            .onDelete { browser.bookmarks.remove(atOffsets: $0); browser.save() }
                    case 1:
                        ForEach(browser.history) { h in link(h.title, h.url) }
                            .onDelete { browser.history.remove(atOffsets: $0); browser.save() }
                    default:
                        ForEach(browser.downloads.items) { d in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(d.name).lineLimit(1)
                                if let e = d.error { Text(e).font(.footnote).foregroundStyle(.red) }
                                else if d.done, let f = d.fileURL { ShareLink(item: f) { Text("打开 / 分享").font(.footnote) } }
                                else { ProgressView(value: d.progress) }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .background(Theme.bg)
            .navigationTitle("资料库").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func link(_ title: String, _ url: String) -> some View {
        Button { browser.open(url); dismiss() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.isEmpty ? url : title).lineLimit(1).foregroundStyle(Theme.text)
                Text(url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: 阅读模式

enum ReaderMode {
    static func enter(_ tab: BrowserTab) async {
        let js = """
        (function(){
          var best=document.querySelector('article')||document.querySelector('main');
          if(!best){var max=0;document.querySelectorAll('div,section').forEach(function(e){var l=(e.innerText||'').length;var p=e.querySelectorAll('p').length;if(p>2&&l>max){max=l;best=e}})}
          if(!best)best=document.body;
          var clone=best.cloneNode(true);
          clone.querySelectorAll('script,style,nav,footer,aside,form,iframe,button,[class*=ad],[id*=ad]').forEach(function(e){e.remove()});
          var css='<style>body{font:19px/1.7 -apple-system,Georgia,serif;max-width:680px;margin:0 auto;padding:24px 20px 80px;background:Canvas;color:CanvasText}img{max-width:100%;height:auto;border-radius:10px}h1,h2,h3{line-height:1.3}a{color:inherit}</style>';
          document.open();document.write('<meta name=viewport content="width=device-width,initial-scale=1">'+css+'<h1>'+document.title+'</h1>'+clone.innerHTML);document.close();
        })()
        """
        _ = await tab.js(js)
    }
}

// MARK: 浏览器设置

struct BrowserSettingsView: View {
    @Environment(BrowserStore.self) private var browser
    @State private var confirmClear = false

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section("搜索与主页") {
                Picker("搜索引擎", selection: $browser.prefs.engineID) { ForEach(SearchEngine.all) { Text($0.name).tag($0.id) } }
            }
            Section {
                Toggle("默认请求桌面网站", isOn: $browser.prefs.desktopDefault)
                Toggle("拦截广告和跟踪器", isOn: $browser.prefs.blockTrackers)
                Toggle("拦截弹窗", isOn: $browser.prefs.blockPopups)
                Toggle("启动时恢复标签页", isOn: $browser.prefs.restoreTabs)
                Toggle("记录浏览历史", isOn: $browser.prefs.saveHistory)
                Toggle("底栏显示 AI 按钮", isOn: $browser.prefs.showAIButton)
            } footer: { Text("页面完全由手机直连网站，不经过任何中转；拦截选项需要重新打开标签页后生效。") }
            Section {
                Picker("默认伪装地区", selection: $browser.prefs.region) {
                    Text("关闭").tag("")
                    ForEach(EnvSpoof.profiles) { Text($0.name).tag($0.id) }
                }
                ForEach(browser.prefs.siteRegions.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                    HStack { Text(k); Spacer(); Text(EnvSpoof.profile(v)?.name ?? v).foregroundStyle(Theme.secondary) }
                }
                .onDelete { idx in
                    let keys = browser.prefs.siteRegions.keys.sorted()
                    for i in idx { browser.prefs.siteRegions[keys[i]] = nil }
                }
            } header: { Text("环境伪装") } footer: {
                Text("被网站按地区拦截时，让页面读到的语言、时区、定位变成目标地区；IP 不变。AI 遇到拦截页会自己按网站开启，这里可以查看、左滑删除。验证码、支付、登录页面不受影响。")
            }
            Section {
                Button("清除浏览数据", role: .destructive) { confirmClear = true }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("浏览器").navigationBarTitleDisplayMode(.inline)
        .onChange(of: browser.prefs) { old, new in
            browser.save()
            if old.region != new.region || old.siteRegions != new.siteRegions { browser.tabs.forEach { $0.applyEnv(reload: false) } }
        }
        .confirmationDialog("清除历史、Cookie 和网站数据？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) { Task { await browser.clearData() } }
        }
    }
}

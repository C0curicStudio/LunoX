import UIKit
import SwiftUI

/// AI 键盘：对输入框里已有的文字做润色、改写、翻译、续写、回复。
final class KeyboardViewController: UIInputViewController {
    private var host: UIHostingController<KeyboardView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = KeyboardModel(proxy: { [weak self] in self?.textDocumentProxy }, next: { [weak self] in self?.advanceToNextInputMode() })
        let v = UIHostingController(rootView: KeyboardView(model: model))
        v.view.backgroundColor = .clear
        addChild(v)
        view.addSubview(v.view)
        v.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), v.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            v.view.topAnchor.constraint(equalTo: view.topAnchor), v.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            view.heightAnchor.constraint(equalToConstant: 270),
        ])
        v.didMove(toParent: self)
        host = v
    }
}

@MainActor
final class KeyboardModel: ObservableObject {
    @Published var busy = false
    @Published var result = ""
    @Published var message: String?
    private var original = ""
    let proxy: () -> UITextDocumentProxy?
    let next: () -> Void

    init(proxy: @escaping () -> UITextDocumentProxy?, next: @escaping () -> Void) { self.proxy = proxy; self.next = next }

    var hasAccess: Bool { SharedConfig.read() != nil }

    struct Action: Identifiable { let id = UUID(); let title: String; let icon: String; let system: String; let useClipboard: Bool }
    let actions: [Action] = [
        .init(title: "润色", icon: "wand.and.stars", system: "润色用户给出的文字，让它更通顺自然，保持原意和语言。只输出结果。", useClipboard: false),
        .init(title: "更简洁", icon: "text.alignleft", system: "把用户给出的文字改写得更简洁，保持原意和语言。只输出结果。", useClipboard: false),
        .init(title: "更口语", icon: "bubble.left", system: "把用户给出的文字改写得更口语、更自然。只输出结果。", useClipboard: false),
        .init(title: "更正式", icon: "briefcase", system: "把用户给出的文字改写得更正式、得体。只输出结果。", useClipboard: false),
        .init(title: "翻译成英文", icon: "character.book.closed", system: "把用户给出的文字翻译成英文。只输出译文。", useClipboard: false),
        .init(title: "翻译成中文", icon: "character.bubble", system: "把用户给出的文字翻译成简体中文。只输出译文。", useClipboard: false),
        .init(title: "续写", icon: "text.append", system: "接着用户给出的文字往下写一两句，风格一致。只输出续写的部分。", useClipboard: false),
        .init(title: "纠错", icon: "checkmark.seal", system: "修正用户给出文字里的错别字和语病，其余不变。只输出结果。", useClipboard: false),
        .init(title: "总结", icon: "list.bullet", system: "用一两句话总结用户给出的文字。只输出结果。", useClipboard: false),
        .init(title: "回复剪贴板", icon: "arrowshape.turn.up.left", system: "用户复制了一条收到的消息。请写一条得体、简短的回复，语言与消息一致。只输出回复内容。", useClipboard: true),
    ]

    func run(_ a: Action) {
        guard let ai = SharedConfig.read() else { message = "请先在 LunoX 里配置服务商，并在系统设置里为键盘开启“允许完全访问”"; return }
        guard let p = proxy() else { return }
        let text: String
        if a.useClipboard { text = UIPasteboard.general.string ?? "" }
        else { text = p.selectedText ?? p.documentContextBeforeInput ?? "" }
        guard !text.isEmpty else { message = a.useClipboard ? "剪贴板是空的" : "输入框里没有文字（先用系统键盘输入内容，再切换到这里）"; return }
        original = text
        busy = true; message = nil; result = ""
        Task {
            do { result = try await MiniAI.complete(ai, system: a.system, user: text) }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

    func apply(replace: Bool) {
        guard let p = proxy(), !result.isEmpty else { return }
        if replace {
            if let sel = p.selectedText, !sel.isEmpty { p.insertText(result) }
            else if let before = p.documentContextBeforeInput, before == original { for _ in 0..<before.count { p.deleteBackward() }; p.insertText(result) }
            else { p.insertText(result) }
        } else { p.insertText(result) }
        result = ""
    }
}

struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 8) {
            if !model.result.isEmpty {
                ScrollView { Text(model.result).font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading) }
                    .padding(10).frame(maxHeight: 96).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 10) {
                    pill("替换原文") { model.apply(replace: true) }
                    pill("插入") { model.apply(replace: false) }
                    pill("放弃") { model.result = "" }
                }
            } else {
                if model.busy { ProgressView().frame(height: 30) }
                if let m = model.message { Text(m).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                        ForEach(model.actions) { a in
                            Button { model.run(a) } label: {
                                Label(a.title, systemImage: a.icon).font(.system(size: 14, weight: .medium))
                                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).foregroundStyle(.primary)
                        }
                    }
                }
            }
            HStack {
                Button { model.next() } label: { Image(systemName: "globe").font(.system(size: 20)).frame(width: 52, height: 40) }
                Spacer()
                Text("LunoX AI").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button { model.proxy()?.deleteBackward() } label: { Image(systemName: "delete.left").font(.system(size: 19)).frame(width: 52, height: 40) }
                Button { model.proxy()?.insertText("\n") } label: { Image(systemName: "return").font(.system(size: 19)).frame(width: 52, height: 40) }
            }.foregroundStyle(.primary)
        }
        .padding(10)
    }

    private func pill(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(t).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(Color.primary, in: Capsule()).foregroundStyle(Color(.systemBackground)) }.buttonStyle(.plain)
    }
}

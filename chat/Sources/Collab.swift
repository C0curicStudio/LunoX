import SwiftUI

// 多方协作：几个模型（或同一个模型的几个席位）和用户在同一个对话里轮流发言。
// 思路参考 AutoGen / AG2 的 GroupChat（共享一份对话记录，由调度方决定下一位发言者），这里用最朴素的轮流制：
// 每人发言固定轮数，到点就结束，最后可选由最后一位收尾总结。调度全在代码里，不靠提示词让模型“自己决定何时停”。

struct CollabStep: Hashable {
    var seat: UUID
    var summary = false
}

extension AppStore {
    // MARK: 提示与上下文

    /// 给这位发言者的身份说明：只有名字和同伴，不塞规则、不塞场景。
    func collabIntro(_ c: Conversation, _ seat: Seat) -> String {
        let others = c.seats.filter { $0.id != seat.id }.map(\.name).joined(separator: "、")
        var s = "\n\n你是「\(seat.name)」。这是用户和 \(others) 参与的多人对话，别人的发言开头带着名字，你的不带。"
        if !seat.persona.isEmpty { s += "\n" + seat.persona }
        return s
    }

    /// 把共享的对话记录换成这位发言者的视角：自己说过的是 assistant，其他人说的变成带名字的 user 消息。
    func collabPayload(_ msgs: [ChatMessage], seat: Seat, tail: String?) -> [ChatMessage] {
        var out: [ChatMessage] = []
        for m in msgs where !m.speaker.hasPrefix("§") {
            var x = m
            if x.role == .assistant && x.speaker != seat.name {
                let body = ThinkSplit.split(x.text).body
                if body.isEmpty && x.attachments.isEmpty { continue }
                x.role = .user; x.toolCalls = []; x.reasoning = ""
                x.text = "[\(x.speaker.isEmpty ? "助手" : x.speaker)] " + body
            } else if x.role == .user && !x.hidden {
                x.text = "[用户] " + x.text
            }
            if x.role == .user, x.toolCalls.isEmpty, let l = out.last, l.role == .user, l.toolCalls.isEmpty {
                out[out.count - 1].text += "\n\n" + x.text
                out[out.count - 1].attachments += x.attachments
                continue
            }
            out.append(x)
        }
        if let tail { out.append(ChatMessage(role: .user, text: tail)) }
        else if out.last?.role != .user { out.append(ChatMessage(role: .user, text: "（轮到你发言）")) }
        return out
    }

    // MARK: 调度

    private func marker(_ text: String, _ kind: String) -> ChatMessage {
        var m = ChatMessage(role: .assistant, text: text)
        m.speaker = kind
        return m
    }

    /// 新建一场协作：写开头、放话题、排好发言顺序
    func startCollab(seats: [Seat], topic: String, rounds: Int, summary: Bool) {
        guard !isStreaming, seats.count >= 2 else { return }
        var c = Conversation()
        c.cloud = cloudMode
        c.seats = seats; c.collabRounds = max(1, min(rounds, 6)); c.collabSummary = summary
        c.title = String(topic.prefix(24))
        c.messages.append(marker(seats.map(\.name).joined(separator: "、"), "§start"))
        c.messages.append(ChatMessage(role: .user, text: topic))
        conversations.insert(c, at: 0)
        currentID = c.id; errorText = nil
        save()
        collabStart(c.id, userText: topic)
    }

    /// 用户说了话之后，排出本场的发言顺序（有限）：被 @ 到的先说，每人 rounds 轮，最后可选收尾。
    func collabStart(_ id: UUID, userText: String) {
        guard let c = conversations.first(where: { $0.id == id }), !c.seats.isEmpty else { return }
        let mentioned = c.seats.filter { userText.contains("@" + $0.name) }
        var steps: [CollabStep] = []
        for r in 0..<c.collabRounds {
            let seq = (r == 0 && !mentioned.isEmpty) ? mentioned + c.seats.filter { s in !mentioned.contains(where: { $0.id == s.id }) } : c.seats
            steps += seq.map { CollabStep(seat: $0.id) }
        }
        if c.collabSummary, let last = c.seats.last { steps.append(CollabStep(seat: last.id, summary: true)) }
        collabQuiet.remove(id)
        collabQueue[id] = steps
        collabNext(id)
    }

    /// 点某位参与者头像：让 TA 单独接一句
    func collabSpeak(_ seatID: UUID) {
        guard !isStreaming, let id = currentID, let c = current, c.seats.contains(where: { $0.id == seatID }) else { return }
        collabQuiet.insert(id)
        collabQueue[id] = [CollabStep(seat: seatID)]
        collabNext(id)
    }

    /// 再来一轮（结束后用户想继续）
    func collabMore() {
        guard !isStreaming, let id = currentID, let c = current, !c.seats.isEmpty else { return }
        collabQuiet.remove(id)
        collabQueue[id] = c.seats.map { CollabStep(seat: $0.id) } + (c.collabSummary && c.seats.last != nil ? [CollabStep(seat: c.seats.last!.id, summary: true)] : [])
        collabNext(id)
    }

    private func collabNext(_ id: UUID) {
        guard var q = collabQueue[id], !q.isEmpty, let c = conversations.first(where: { $0.id == id }) else { collabFinishEmpty(id); return }
        let step = q.removeFirst()
        collabQueue[id] = q
        guard let seat = c.seats.first(where: { $0.id == step.seat }), providers.contains(where: { $0.id == seat.providerID }) else { collabNext(id); return }
        run(id, seat: seat, tail: step.summary ? "讨论到这里，请你收个尾，给出结论。" : nil)
    }

    private func collabFinishEmpty(_ id: UUID) {
        collabQueue[id] = nil
    }

    private func collabEnd(_ id: UUID, _ why: String? = nil) {
        guard let c = conversations.first(where: { $0.id == id }) else { return }
        let quiet = collabQuiet.remove(id) != nil
        if quiet && why == nil { return }
        mutate(id) { $0.messages.append(marker(why ?? "讨论结束 · \(c.collabRounds) 轮", "§end")) }
        save()
    }

    /// 一位发言完毕后调用：接着下一位；到点就写结尾。返回 true 表示已接管后续流程。
    func collabFinish(_ id: UUID) -> Bool {
        if collabQueue[id] == nil {
            if collabStopped.remove(id) != nil { collabEnd(id, "已停止"); }
            return false
        }
        if errorText != nil { collabQueue[id] = nil; collabEnd(id, "出错，已中止"); return false }
        // 讨论中用户插话：并入记录，按新的话重新排顺序
        let extra = takeQueued(id)
        if !extra.isEmpty {
            for q in extra { mutate(id) { $0.messages.append(ChatMessage(role: .user, text: q.text, attachments: q.attachments)) } }
            collabQueue[id] = nil
            collabStart(id, userText: extra.map(\.text).joined(separator: " "))
            return true
        }
        if collabQueue[id]?.isEmpty == true {
            collabQueue[id] = nil
            collabEnd(id)
            return false
        }
        collabNext(id)
        return true
    }
}

// MARK: 席位命名

@MainActor enum SeatNaming {
    /// 同一个模型出现多次时编号：Kimi(1)、Kimi(2)；只有一个就不编号
    static func names(_ drafts: [(provider: Provider, model: String)]) -> [String] {
        let base = drafts.map { ModelCatalog.shared.shortName($0.provider, $0.model) }
        var counts: [String: Int] = [:]
        base.forEach { counts[$0, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return base.map { b in
            guard (counts[b] ?? 0) > 1 else { return b }
            seen[b, default: 0] += 1
            return "\(b)(\(seen[b]!))"
        }
    }
}

// MARK: 头像 / 图标

struct SeatAvatar: View {
    @Environment(AppStore.self) private var store
    let seat: Seat
    var size: CGFloat = 26
    var body: some View {
        let p = store.providers.first { $0.id == seat.providerID }
        BrandIcon(name: seat.model, fallback: (p?.name ?? "") + " " + (p?.baseURL ?? ""), size: size)
    }
}

/// 协作对话在聊天记录里的专属图标：两个头像叠在一起
struct CollabGlyph: View {
    let seats: [Seat]
    var body: some View {
        ZStack {
            if seats.count >= 2 {
                SeatAvatar(seat: seats[1], size: 22).offset(x: 7, y: 4)
                SeatAvatar(seat: seats[0], size: 22).offset(x: -6, y: -3)
                    .overlay(Circle().stroke(Theme.bg, lineWidth: 1.5).frame(width: 22, height: 22).offset(x: -6, y: -3))
            } else { Image(systemName: "person.2").font(.system(size: 18)).foregroundStyle(Theme.text) }
        }
        .frame(width: 30, height: 28)
    }
}

/// 每条发言上面的头像和名字（用户自己的不显示）
struct SpeakerHeader: View {
    @Environment(AppStore.self) private var store
    let name: String
    var body: some View {
        if let seat = store.current?.seats.first(where: { $0.name == name }) {
            HStack(spacing: 8) {
                SeatAvatar(seat: seat, size: 26)
                Text(seat.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            }
        }
    }
}

/// 开头 / 结尾标记
struct CollabMarker: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    let isLast: Bool
    var body: some View {
        let start = message.speaker == "§start"
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                Label(start ? "协作开始" : message.text, systemImage: start ? "person.2" : "flag.checkered")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary).fixedSize()
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
            }
            if start {
                HStack(spacing: -6) {
                    ForEach(store.current?.seats ?? []) { SeatAvatar(seat: $0, size: 28).overlay(Circle().stroke(Theme.bg, lineWidth: 2)) }
                }
                Text(message.text).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            } else if isLast, !store.isStreaming {
                Button { Haptic.tap(); store.collabMore() } label: {
                    Text("再来一轮").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 14).frame(height: 30).background(Theme.accent.opacity(0.12), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}

/// 输入栏上方：点头像让这位接一句
struct CollabBar: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if let c = store.current, !c.seats.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(c.seats) { s in
                        Button { Haptic.tap(); store.collabSpeak(s.id) } label: {
                            HStack(spacing: 6) {
                                SeatAvatar(seat: s, size: 22)
                                Text(s.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                            }
                            .padding(.leading, 6).padding(.trailing, 12).frame(height: 34)
                            .background(Theme.surface, in: Capsule()).overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
                            .opacity(store.isStreaming ? 0.5 : 1)
                        }.buttonStyle(PressStyle(scale: 0.95)).disabled(store.isStreaming)
                    }
                }.padding(.horizontal, 4)
            }
        }
    }
}

// MARK: 发起协作

struct CollabSetup: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private struct Draft: Identifiable { let id = UUID(); var provider: Provider; var model: String; var persona = "" }
    @State private var drafts: [Draft] = []
    @State private var topic = ""
    @State private var rounds = 2
    @State private var summary = true
    @State private var picking = false

    private var names: [String] { SeatNaming.names(drafts.map { ($0.provider, $0.model) }) }

    var body: some View {
        Form {
            Section {
                ForEach(Array(drafts.enumerated()), id: \.element.id) { i, d in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            BrandIcon(name: d.model, fallback: d.provider.name + " " + d.provider.baseURL, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(names[i]).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                                Text(d.provider.name).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Button { drafts.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red.opacity(0.8)) }.buttonStyle(.plain)
                        }
                        TextField("角色设定（可选，自己写）", text: Binding(get: { drafts.indices.contains(i) ? drafts[i].persona : "" }, set: { if drafts.indices.contains(i) { drafts[i].persona = $0 } }), axis: .vertical)
                            .font(.system(size: 14)).lineLimit(1...3)
                    }
                    .padding(.vertical, 2)
                }
                Button { picking = true } label: { Label("添加参与者", systemImage: "plus.circle.fill") }
            } header: { Text("参与者（至少 2 位）") } footer: { Text("同一个模型可以添加多次，会自动编号，如 Kimi(1)、Kimi(2)。") }

            Section {
                TextField("要讨论或一起做的事", text: $topic, axis: .vertical).lineLimit(2...6)
            } header: { Text("话题") }

            Section {
                Stepper("每人发言 \(rounds) 轮", value: $rounds, in: 1...6)
                Toggle("最后由 \(names.last ?? "最后一位") 收尾总结", isOn: $summary)
            } header: { Text("到点结束") } footer: { Text("按顺序轮流发言，说完设定的轮数就结束，不会无休止讨论。结束后可以点“再来一轮”，或者继续发言。") }

            Section {
                Button {
                    let ns = names
                    let seats = drafts.enumerated().map { Seat(name: ns[$0.offset], providerID: $0.element.provider.id, model: $0.element.model, persona: $0.element.persona.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    Haptic.confirm()
                    store.startCollab(seats: seats, topic: topic.trimmingCharacters(in: .whitespacesAndNewlines), rounds: rounds, summary: summary)
                    dismiss()
                } label: { Text("开始").frame(maxWidth: .infinity).fontWeight(.semibold) }
                .disabled(drafts.count < 2 || topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isStreaming)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("多模型协作").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $picking) {
            NavigationStack { SeatPicker { p, m in drafts.append(Draft(provider: p, model: m)); picking = false } }.popup()
        }
        .onAppear {
            if drafts.isEmpty, let p = store.provider, let m = store.effectiveModel { drafts = [Draft(provider: p, model: m), Draft(provider: p, model: m)] }
        }
    }
}

struct SeatPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let pick: (Provider, String) -> Void

    var body: some View {
        List {
            ForEach(store.providers.filter { $0.enabled }) { p in
                let ms = p.shownModels.filter { (p.modelType[$0] ?? 0) == 0 }
                if !ms.isEmpty {
                    Section(p.name.isEmpty ? "未命名" : p.name) {
                        ForEach(ms, id: \.self) { m in
                            Button { Haptic.select(); pick(p, m) } label: {
                                HStack(spacing: 10) {
                                    BrandIcon(name: m, fallback: p.name + " " + p.baseURL, size: 28)
                                    Text(ModelCatalog.shared.shortName(p, m)).foregroundStyle(Theme.text)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("取消") { dismiss() } } }
    }
}


/// 云端 Agent 对话在聊天记录里的专属图标：云朵里一颗星
struct CloudGlyph: View {
    var pinned = false
    var body: some View {
        ZStack {
            Image(systemName: "cloud").font(.system(size: 22, weight: .regular)).foregroundStyle(Theme.text)
            Image(systemName: pinned ? "pin.fill" : "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accent).offset(y: 1)
        }
        .frame(width: 30, height: 28)
    }
}

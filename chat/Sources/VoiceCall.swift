import SwiftUI
import AVFoundation
import Speech

private final class ReqBox: @unchecked Sendable {
    private let lock = NSLock()
    private var req: SFSpeechAudioBufferRecognitionRequest?
    var current: SFSpeechAudioBufferRecognitionRequest? { lock.lock(); defer { lock.unlock() }; return req }
    func set(_ r: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); req = r; lock.unlock() }
    func append(_ b: AVAudioPCMBuffer) { lock.lock(); let r = req; lock.unlock(); r?.append(b) }
}

/// 实时语音通话：边说边识别 → 模型流式回复 → 边生成边朗读，可随时插话打断。
@MainActor @Observable
final class VoiceCall: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase { case idle, listening, thinking, speaking }
    var phase: Phase = .idle
    var level: Float = 0
    var userCaption = ""
    var assistantCaption = ""
    var muted = false

    func toggleMute() {
        muted.toggle()
        if muted { stopRecognition() } else if phase == .listening || phase == .speaking { startRecognition() }
    }
    var error: String?

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    @ObservationIgnored private let box = ReqBox()
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var silence: Timer?
    @ObservationIgnored private var pump: Timer?
    @ObservationIgnored private var lastTranscript = ""
    @ObservationIgnored private var spoken = 0
    @ObservationIgnored private var queued = 0
    @ObservationIgnored private var tapCount = 0

    func start(store: AppStore) async {
        self.store = store
        store.voiceMode = true
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard ok, await AVAudioApplication.requestRecordPermission() else { fail("需要麦克风和语音识别权限"); return }
        synth.delegate = self
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .videoChat, options: [.defaultToSpeaker, .allowBluetooth])
            try s.setActive(true)
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            let box = self.box
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buf, _ in
                box.append(buf)
                guard let ch = buf.floatChannelData?[0] else { return }
                var sum: Float = 0
                let n = Int(buf.frameLength)
                for i in 0..<n { sum += ch[i] * ch[i] }
                let rms = sqrt(sum / Float(max(n, 1)))
                Task { @MainActor in self?.feedLevel(rms) }
            }
            engine.prepare()
            try engine.start()
        } catch { fail("无法开始通话：\(error.localizedDescription)"); return }
        beginListening()
    }

    private func fail(_ msg: String) {
        error = msg
        store?.voiceIssue = msg
    }

    func end() {
        silence?.invalidate(); pump?.invalidate()
        stopRecognition()
        synth.stopSpeaking(at: .immediate)
        store?.stop()
        store?.voiceMode = false
        store?.screenSharing = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .idle
    }

    private func feedLevel(_ rms: Float) {
        tapCount += 1
        let v = min(1, rms * 9)
        level = level * 0.7 + v * 0.3
    }

    // MARK: 听

    private func beginListening() {
        phase = .listening
        spoken = 0; queued = 0
        lastTranscript = ""; userCaption = ""
        if !muted { startRecognition() }
    }

    private func startRecognition() {
        stopRecognition()
        guard let recognizer, recognizer.isAvailable else { fail("语音识别暂不可用"); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        box.set(req)
        task = recognizer.recognitionTask(with: req) { [weak self] result, err in
            let text = result?.bestTranscription.formattedString
            let ended = result?.isFinal == true || err != nil
            Task { @MainActor in self?.onTranscript(text, ended: ended, req: req) }
        }
    }

    private func stopRecognition() {
        box.current?.endAudio()
        box.set(nil)
        task?.cancel(); task = nil
    }

    private func onTranscript(_ text: String?, ended: Bool, req: SFSpeechAudioBufferRecognitionRequest) {
        guard box.current === req else { return }
        if let t = text, !t.isEmpty {
            if phase == .speaking {
                guard t.count >= 3 else { return }
                interrupt()
            }
            guard phase == .listening else { return }
            lastTranscript = t; userCaption = t
            silence?.invalidate()
            silence = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.commit() }
            }
        }
        if ended && phase != .thinking {
            if phase == .listening && !lastTranscript.isEmpty { commit() } else { startRecognition() }
        }
    }

    private func interrupt() {
        synth.stopSpeaking(at: .immediate)
        store?.stop()
        pump?.invalidate()
        queued = 0; spoken = 0
        phase = .listening
    }

    // MARK: 想 + 说

    private func commit() {
        guard phase == .listening, let store else { return }
        let text = lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        silence?.invalidate()
        stopRecognition()
        phase = .thinking
        assistantCaption = ""
        let before = store.current?.messages.count ?? 0
        var atts: [Attachment] = []
        if let d = ScreenFrame.latest(), let a = Attachments.makeImage(d, name: "屏幕") { atts = [a]; store.screenSharing = true } else { store.screenSharing = false }
        store.send(text, attachments: atts)
        if (store.current?.messages.count ?? 0) <= before { phase = .listening; startRecognition(); return }
        spoken = 0; queued = 0
        pump?.invalidate()
        pump = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    private func tick() {
        guard let store, phase == .thinking || phase == .speaking else { pump?.invalidate(); return }
        let full = store.current?.messages.last(where: { $0.role == .assistant && !$0.hidden })?.text ?? ""
        let body = Self.plain(ThinkSplit.split(full).body)
        assistantCaption = body
        if body.count < spoken { spoken = 0 }
        let rest = String(body.dropFirst(spoken))
        if let cut = rest.lastIndex(where: { "。！？!?；;\n".contains($0) }) {
            let chunk = String(rest[...cut]); speak(chunk); spoken += chunk.count
        } else if !store.isStreaming, !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            speak(rest); spoken = body.count
        }
        if !store.isStreaming && queued == 0 && spoken >= body.count {
            pump?.invalidate()
            if let e = store.errorText { assistantCaption = e }
            beginListening()
        }
    }

    private func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if phase != .speaking { phase = .speaking; if !muted { startRecognition() } }
        let u = AVSpeechUtterance(string: t)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        queued += 1
        synth.speak(u)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.queued = max(0, self.queued - 1) }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.queued = max(0, self.queued - 1) }
    }

    private static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[\\d+\\]", with: "", options: .regularExpression)
        for ch in ["*", "#", "`", ">", "|"] { t = t.replacingOccurrences(of: ch, with: "") }
        return t
    }
}

/// 聊天页底部的通话条：通话就在原聊天页里进行，不再单独开一页。
struct CallBar: View {
    @Environment(AppStore.self) private var store
    let call: VoiceCall
    @State private var pip = CallPiP()
    @State private var shareTrigger = 0
    @State private var sharing = false

    private var status: String {
        if let e = call.error { return e }
        switch call.phase {
        case .idle: return "正在连接…"
        case .listening: return call.muted ? "已静音" : (sharing ? "我在听 · 共享屏幕中" : "我在听")
        case .thinking: return "思考中…"
        case .speaking: return "说话中"
        }
    }

    private var caption: String {
        switch call.phase {
        case .listening: return call.userCaption.isEmpty ? "直接说话就行" : call.userCaption
        case .thinking: return call.userCaption
        case .speaking: return "直接开口可以打断"
        case .idle: return ""
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            orb.frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(status).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(caption).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(2)
                    .animation(.none, value: caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { Haptic.select(); call.toggleMute() } label: {
                Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill").font(.system(size: 17))
                    .foregroundStyle(call.muted ? Theme.onAccent : Theme.text)
                    .frame(width: 42, height: 42)
                    .background(call.muted ? Color.red : Theme.userBubble, in: Circle())
            }.buttonStyle(PressStyle(scale: 0.9))
            Menu {
                Button { Haptic.tap(); shareTrigger += 1 } label: { Label(sharing ? "共享屏幕（进行中）" : "共享屏幕", systemImage: "rectangle.on.rectangle") }
                Button { Haptic.tap(); pip.start() } label: { Label("小窗继续通话", systemImage: "pip.enter") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(Theme.text)
                    .frame(width: 42, height: 42).background(Theme.userBubble, in: Circle())
            }
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { store.showVoiceCall = false }
            } label: {
                Image(systemName: "phone.down.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 42, height: 42).background(Color.red, in: Circle())
            }.buttonStyle(PressStyle(scale: 0.9))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .background(PiPAnchor(call: call, pip: pip))
        .background(BroadcastLauncher(trigger: shareTrigger))
        .task {
            while !Task.isCancelled {
                sharing = ScreenFrame.isLive
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private var orb: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let base: Double = switch call.phase {
            case .listening: 1 + Double(call.level) * 0.35
            case .thinking: 1 + 0.05 * sin(t * 3)
            case .speaking: 1 + 0.1 * (sin(t * 6) + sin(t * 9.3 + 1)) / 2
            case .idle: 1
            }
            ZStack {
                Circle().fill(Theme.accent.opacity(0.18)).scaleEffect(base * 1.12)
                Circle().fill(Theme.accent).scaleEffect(base * 0.82)
                SparkLogo(size: 22, spinning: call.phase != .idle, color: Theme.onAccent)
            }
        }
    }
}

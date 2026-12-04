import SwiftUI
import AVFoundation

/// 实时语音通话：自己断句（能量检测）→ 本地 Whisper / 云端 / 系统识别 → 模型流式回复 → 边生成边朗读，可随时开口或点圆球打断。
@MainActor @Observable
final class VoiceCall: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase { case idle, listening, thinking, speaking }
    var phase: Phase = .idle
    var level: Float = 0
    var userCaption = ""
    var assistantCaption = ""
    var muted = false
    var error: String?

    func toggleMute() { muted.toggle(); if muted { resetUtterance() } }

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let mic = MicCapture()
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pump: Timer?
    @ObservationIgnored private var spoken = 0
    @ObservationIgnored private var queued = 0
    @ObservationIgnored private var recognizing = false
    @ObservationIgnored private var obs: [NSObjectProtocol] = []

    // 断句状态
    @ObservationIgnored private var preRoll: [[Float]] = []
    @ObservationIgnored private var utter: [Float] = []
    @ObservationIgnored private var inSpeech = false
    @ObservationIgnored private var voicedRun = 0
    @ObservationIgnored private var voicedTotal = 0
    @ObservationIgnored private var silent = 0
    @ObservationIgnored private var floor: Float = 0.006

    func start(store: AppStore) async {
        self.store = store
        store.voiceMode = true
        error = nil
        guard await AVAudioApplication.requestRecordPermission() else { fail("需要麦克风权限（系统设置 › LunoX）"); return }
        ASRRouter.warmUp(store)
        if ASRRouter.engine(store) == .system, !(await SystemASR.authorize()) { fail("需要语音识别权限，或到 设置 › 朗读与语音 下载本地识别模型"); return }
        synth.delegate = self
        do { try beginCapture() } catch { fail("无法开始通话：\(error.localizedDescription)"); return }
        obs = [
            NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue else { return }
                Task { @MainActor in try? self.beginCapture() }
            },
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in guard let self, self.phase != .idle else { return }; try? self.beginCapture() }
            },
        ]
        beginListening()
    }

    private func beginCapture() throws {
        loop?.cancel()
        let stream = try mic.start(echoCancel: true)
        loop = Task { [weak self] in
            for await f in stream { guard let self else { return }; self.feed(f) }
        }
    }

    private func fail(_ msg: String) {
        error = msg
        store?.voiceIssue = msg
    }

    func end() {
        loop?.cancel(); pump?.invalidate()
        obs.forEach { NotificationCenter.default.removeObserver($0) }; obs = []
        mic.stop()
        synth.stopSpeaking(at: .immediate)
        store?.stop()
        store?.voiceMode = false
        phase = .idle
    }

    /// 点圆球：打断正在说的话，直接开始听。
    func interrupt() {
        synth.stopSpeaking(at: .immediate)
        store?.stop()
        pump?.invalidate()
        queued = 0; spoken = 0
        resetUtterance()
        phase = .listening
    }

    // MARK: 听（能量断句）

    private func resetUtterance() { preRoll = []; utter = []; inSpeech = false; voicedRun = 0; voicedTotal = 0; silent = 0 }

    private func beginListening() {
        phase = .listening
        spoken = 0; queued = 0
        userCaption = ""
        resetUtterance()
    }

    private func feed(_ f: MicCapture.Frame) {
        level = level * 0.7 + min(1, f.rms * 9) * 0.3
        guard !muted, phase != .idle, !recognizing else { return }
        let playing = phase == .speaking || phase == .thinking
        if !inSpeech { floor = max(0.003, min(0.05, floor * 0.97 + f.rms * 0.03)) }
        let thr = max(playing ? 0.05 : 0.018, floor * (playing ? 6 : 3.5))
        let voiced = f.rms > thr
        if !inSpeech {
            preRoll.append(f.samples); if preRoll.count > 10 { preRoll.removeFirst() }
            voicedRun = voiced ? voicedRun + 1 : 0
            if voicedRun >= (playing ? 10 : 3) {
                if phase == .speaking { interrupt() }
                inSpeech = true
                utter = preRoll.flatMap { $0 }; preRoll = []
                voicedTotal = voicedRun; silent = 0
            }
        } else {
            utter += f.samples
            if voiced { silent = 0; voicedTotal += 1 } else { silent += 1 }
            if silent >= 26 || utter.count > 16000 * 30 { finishUtterance() }
        }
    }

    private func finishUtterance() {
        let samples = utter, voicedFrames = voicedTotal
        resetUtterance()
        guard let store, voicedFrames >= 6 else { return }
        recognizing = true
        userCaption = "…"
        Task {
            defer { recognizing = false }
            do {
                let t = try await ASRRouter.transcribe(samples, store: store).trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count < 1 || phase == .idle { userCaption = ""; return }
                userCaption = t
                commit(t)
            } catch {
                userCaption = ""
                self.error = "识别失败：\(error.localizedDescription)"
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self.error = nil
            }
        }
    }

    // MARK: 想 + 说

    private func commit(_ text: String) {
        guard let store, phase == .listening else { return }
        phase = .thinking
        assistantCaption = ""
        let before = store.current?.messages.count ?? 0
        store.send(text, attachments: [])
        if (store.current?.messages.count ?? 0) <= before { phase = .listening; return }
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

    private static let voice: AVSpeechSynthesisVoice? = {
        let zh = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "zh-CN" }
        return zh.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }()

    private func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if phase != .speaking { phase = .speaking; resetUtterance() }
        let u = AVSpeechUtterance(string: t)
        u.voice = Self.voice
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

    private var status: String {
        if let e = call.error { return e }
        switch call.phase {
        case .idle: return "正在连接…"
        case .listening: return call.muted ? "已静音" : "我在听"
        case .thinking: return "思考中…"
        case .speaking: return "说话中"
        }
    }

    private var caption: String {
        switch call.phase {
        case .listening: return call.userCaption.isEmpty ? "直接说话就行" : call.userCaption
        case .thinking: return call.userCaption
        case .speaking: return "直接开口或点圆球可以打断"
        case .idle: return ""
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            orb.frame(width: 46, height: 46).contentShape(Circle()).onTapGesture { Haptic.select(); call.interrupt() }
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
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { store.showVoiceCall = false }
            } label: {
                Image(systemName: "phone.down.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 42, height: 42).background(Color.red, in: Circle())
            }.buttonStyle(PressStyle(scale: 0.9))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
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

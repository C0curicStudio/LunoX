import Foundation
import AVFoundation
import Speech

/// 语音输入：边说边转文字（简体中文）。
@MainActor @Observable
final class SpeechInput {
    var isRecording = false
    var level: Float = 0

    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var heard = false

    /// 返回 nil 表示已开始；否则是错误提示。
    /// 优先用设备上的离线识别（不依赖网络，国内最稳）；设备不支持才走苹果服务器。识别中途出错会通过 onError 提示，不再悄悄失败。
    func start(onDevice: Bool = false, onText: @escaping (String) -> Void, onError: ((String) -> Void)? = nil) async -> String? {
        guard !isRecording else { return nil }
        let speechOK = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speechOK else { return "未授权语音识别，请到 系统设置 › LunoX 里开启“语音识别”" }
        guard await AVAudioApplication.requestRecordPermission() else { return "未授权麦克风，请到 系统设置 › LunoX 里开启“麦克风”" }
        guard let recognizer else { return "此设备不支持中文语音识别" }
        let local = recognizer.supportsOnDeviceRecognition
        if onDevice && !local { return "此设备不支持离线中文识别，请到 设置 › 朗读与语音 关闭“离线识别”" }
        if !local && !recognizer.isAvailable { return "语音识别当前不可用（需要联网，或在 设置 › 通用 › 键盘 里开启听写）" }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.taskHint = .dictation
            req.addsPunctuation = true
            if local { req.requiresOnDeviceRecognition = true }
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                request = nil
                return "麦克风暂时不可用（可能被别的 App 占用），请稍后再试"
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                req.append(buffer)
                guard let ch = buffer.floatChannelData?[0] else { return }
                var sum: Float = 0
                let n = Int(buffer.frameLength)
                for i in 0..<n { sum += ch[i] * ch[i] }
                let rms = min(1, sqrt(sum / Float(max(n, 1))) * 9)
                Task { @MainActor in if let me = self { me.level = me.level * 0.6 + rms * 0.4 } }
            }
            engine.prepare()
            try engine.start()
            isRecording = true
            heard = false
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let err = error as NSError?
                Task { @MainActor in
                    guard let self else { return }
                    if let text, !text.isEmpty { self.heard = true; onText(text) }
                    if err != nil || final {
                        // 1110 = 没听到声音，用户手动停止时也会有错误码：只有一个字都没识别到、又不是手动停才提示
                        if let err, !self.heard, self.isRecording, err.code != 1110, err.code != 216, err.code != 301 {
                            onError?("语音识别失败（\(err.domain) \(err.code)）。可到 设置 › 朗读与语音 改用“云端语音识别”")
                        }
                        self.stop()
                    }
                }
            }
            return nil
        } catch {
            stop()
            return "无法开始录音：\(error.localizedDescription)"
        }
    }

    func stop() {
        guard isRecording || engine.isRunning else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 云端语音识别：录音 → /audio/transcriptions。
@MainActor @Observable
final class CloudRecorder: NSObject {
    var isRecording = false
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var url: URL { FileManager.default.temporaryDirectory.appendingPathComponent("asr.m4a") }

    func start() async -> String? {
        guard await AVAudioApplication.requestRecordPermission() else { return "未授权麦克风，请到 系统设置 里开启" }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.record, mode: .default)
            try s.setActive(true)
            let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 16000,
                                           AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue]
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.record()
            recorder = r
            isRecording = true
            return nil
        } catch { return "无法开始录音：\(error.localizedDescription)" }
    }

    func stop() -> Data? {
        recorder?.stop(); recorder = nil; isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return try? Data(contentsOf: url)
    }
}

/// 朗读回复（系统语音或云端 TTS）。
@MainActor @Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Speaker()
    var speakingID: UUID?
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?

    override init() {
        super.init()
        synth.delegate = self
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
        speakingID = nil
    }

    func toggle(id: UUID, text: String, cloud: (provider: Provider, model: String, voice: String)? = nil) {
        if speakingID == id { stop(); return }
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        speakingID = id
        let plain = Self.plain(text)
        if let cloud {
            Task {
                do {
                    let data = try await ChatAPI.speech(provider: cloud.provider, model: cloud.model, voice: cloud.voice, text: plain)
                    guard self.speakingID == id else { return }
                    let p = try AVAudioPlayer(data: data)
                    p.delegate = self
                    self.player = p
                    p.play()
                } catch {
                    if self.speakingID == id { self.speakingID = nil }
                }
            }
            return
        }
        let u = AVSpeechUtterance(string: plain)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        synth.speak(u)
    }

    private static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: "（代码略）", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[\\d+\\]", with: "", options: .regularExpression)
        for ch in ["*", "#", "`", ">"] { t = t.replacingOccurrences(of: ch, with: "") }
        return t
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.speakingID = nil }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.speakingID = nil }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.speakingID = nil }
    }
}

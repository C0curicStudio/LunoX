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

    /// 返回 nil 表示已开始；否则是错误提示。
    func start(onDevice: Bool = false, onText: @escaping (String) -> Void) async -> String? {
        guard !isRecording else { return nil }
        let speechOK = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speechOK else { return "未授权语音识别，请到 系统设置 里开启" }
        guard await AVAudioApplication.requestRecordPermission() else { return "未授权麦克风，请到 系统设置 里开启" }
        guard let recognizer, recognizer.isAvailable else { return "语音识别当前不可用" }
        if onDevice && !recognizer.supportsOnDeviceRecognition { return "此设备不支持离线中文识别，请到 设置 › 朗读与语音 关闭“离线识别”" }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if onDevice { req.requiresOnDeviceRecognition = true }
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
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
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let done = error != nil || result?.isFinal == true
                Task { @MainActor in
                    if let text { onText(text) }
                    if done { self?.stop() }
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

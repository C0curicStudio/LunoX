import Foundation
import AVFoundation
import Speech
import Observation
import WhisperKit

// 语音识别：本地 Whisper（WhisperKit，离线、不依赖系统听写）→ 云端接口 → 系统识别，逐级回退。

// MARK: 本地 Whisper

@MainActor @Observable
final class LocalASR {
    static let shared = LocalASR()
    enum Status: Equatable { case none, downloading(Double), loading, ready, failed(String) }

    static let variants: [(id: String, name: String, repo: String)] = [
        ("openai_whisper-tiny", "极速 · 约 75MB", "openai/whisper-tiny"),
        ("openai_whisper-base", "均衡 · 约 145MB", "openai/whisper-base"),
        ("openai_whisper-small", "更准 · 约 480MB", "openai/whisper-small"),
    ]

    var status: Status = .none
    @ObservationIgnored private var pipe: WhisperKit?
    @ObservationIgnored private let ud = UserDefaults.standard

    var enabled: Bool { get { ud.object(forKey: "asrLocalOn") as? Bool ?? true } set { ud.set(newValue, forKey: "asrLocalOn"); if newValue { restore() } } }
    var variant: String { get { ud.string(forKey: "asrVariant") ?? "openai_whisper-base" } set { ud.set(newValue, forKey: "asrVariant"); pipe = nil; status = .none; restore() } }
    var endpoint: String { get { ud.string(forKey: "asrHF") ?? "https://hf-mirror.com" } set { ud.set(newValue, forKey: "asrHF") } }
    var ready: Bool { enabled && pipe != nil }
    var busy: Bool { if case .downloading = status { return true }; return status == .loading }

    private static var base: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("whisper", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func folder(_ v: String) -> URL { Self.base.appendingPathComponent(v, isDirectory: true) }
    private func tokFolder(_ v: String) -> URL { folder(v).appendingPathComponent("tok", isDirectory: true) }
    var installed: Bool { FileManager.default.fileExists(atPath: tokFolder(variant).appendingPathComponent("tokenizer.json").path) }

    /// 已经下载过就在后台载入，没下载过则什么也不做。
    func restore() {
        guard enabled, pipe == nil, !busy, installed else { return }
        Task { await load() }
    }

    /// 下载并载入（没网络或镜像不可用会给出原因）。
    func install() async {
        guard !busy else { return }
        let v = variant, repo = Self.variants.first { $0.id == v }?.repo ?? "openai/whisper-base"
        status = .downloading(0)
        do {
            let dl = try await WhisperKit.download(variant: v, downloadBase: Self.base, from: "argmaxinc/whisperkit-coreml", endpoint: endpoint) { p in
                Task { @MainActor in if case .downloading = self.status { self.status = .downloading(p.fractionCompleted * 0.95) } }
            }
            // 分词器文件单独从镜像取（不让 WhisperKit 再去连 huggingface.co）
            let tf = tokFolder(v)
            try FileManager.default.createDirectory(at: tf, withIntermediateDirectories: true)
            for f in ["tokenizer.json", "tokenizer_config.json", "config.json"] {
                guard let url = URL(string: "\(endpoint)/\(repo)/resolve/main/\(f)") else { continue }
                let (data, resp) = try await URLSession.shared.data(from: url)
                if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw NSError(domain: "asr", code: h.statusCode, userInfo: [NSLocalizedDescriptionKey: "下载分词器失败（HTTP \(h.statusCode)）"]) }
                try data.write(to: tf.appendingPathComponent(f), options: .atomic)
            }
            ud.set(dl.path.replacingOccurrences(of: Self.base.path, with: ""), forKey: "asrModelDir-\(v)")
            await load()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func remove() {
        pipe = nil; status = .none
        try? FileManager.default.removeItem(at: folder(variant))
        try? FileManager.default.removeItem(at: Self.base.appendingPathComponent("models", isDirectory: true))
    }

    private func modelDir(_ v: String) -> String? {
        if let rel = ud.string(forKey: "asrModelDir-\(v)") {
            let p = Self.base.path + rel
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        // 兜底：在下载目录里找这个变体的文件夹
        if let e = FileManager.default.enumerator(at: Self.base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let u as URL in e where u.lastPathComponent == v { return u.path }
        }
        return nil
    }

    private func load() async {
        let v = variant
        guard let dir = modelDir(v) else { status = .none; return }
        status = .loading
        do {
            let cfg = WhisperKitConfig(downloadBase: Self.base, modelFolder: dir, tokenizerFolder: tokFolder(v), prewarm: true, load: true, download: false)
            pipe = try await WhisperKit(cfg)
            status = .ready
        } catch {
            pipe = nil
            status = .failed("载入失败：\(error.localizedDescription)")
        }
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        guard let pipe else { throw NSError(domain: "asr", code: 1, userInfo: [NSLocalizedDescriptionKey: "本地识别模型未就绪"]) }
        let opts = DecodingOptions(task: .transcribe, language: "zh", temperature: 0, usePrefillPrompt: true, detectLanguage: false, skipSpecialTokens: true, withoutTimestamps: true)
        let res = try await pipe.transcribe(audioArray: samples, decodeOptions: opts)
        var t = res.map(\.text).joined()
        t = t.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)|（[^）]*）|<\\|[^|]*\\|>", with: "", options: .regularExpression)
        t = t.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? t
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: 系统识别（一整段录音）

enum SystemASR {
    static func authorize() async -> Bool {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }

    static func run(_ samples: [Float]) async throws -> String {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), rec.isAvailable else {
            throw NSError(domain: "asr", code: 2, userInfo: [NSLocalizedDescriptionKey: "系统语音识别不可用"])
        }
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { return "" }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = false
        req.append(buf); req.endAudio()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            var done = false
            rec.recognitionTask(with: req) { result, error in
                guard !done else { return }
                if let r = result, r.isFinal { done = true; c.resume(returning: r.bestTranscription.formattedString) }
                else if let error { done = true; c.resume(throwing: error) }
            }
        }
    }
}

// MARK: 统一入口

enum ASRRouter {
    enum Engine { case local, cloud, system }

    @MainActor static func cloudProvider(_ s: AppStore) -> Provider? {
        guard s.prefs.asrCloud, let id = s.prefs.asrProviderID else { return nil }
        return s.providers.first { $0.id == id }
    }

    @MainActor static func engine(_ s: AppStore) -> Engine {
        if LocalASR.shared.ready { return .local }
        if cloudProvider(s) != nil { return .cloud }
        return .system
    }

    /// 本地没下载过时，后台悄悄开始下载，下次就能用上。
    @MainActor static func warmUp(_ s: AppStore) {
        let l = LocalASR.shared
        l.restore()
        if l.enabled, !l.installed, !l.busy, cloudProvider(s) == nil, l.status == .none {
            s.notice = "正在后台下载本地语音识别模型，下载完成前先用系统识别"
            Task { await l.install() }
        }
    }

    @MainActor static func transcribe(_ samples: [Float], store s: AppStore) async throws -> String {
        guard samples.count > 16000 / 5 else { return "" }
        var lastError: Error?
        if LocalASR.shared.ready {
            do { let t = try await LocalASR.shared.transcribe(samples); if !t.isEmpty { return t }; return "" } catch { lastError = error }
        }
        if let p = cloudProvider(s) {
            do { return try await ChatAPI.transcribe(provider: p, model: s.prefs.asrModel, audio: wav(samples), file: "audio.wav", mime: "audio/wav") } catch { lastError = error }
        }
        do { return try await SystemASR.run(samples) } catch { throw lastError ?? error }
    }

    static func wav(_ x: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var v = v.littleEndian; d.append(Data(bytes: &v, count: 4)) }
        func u16(_ v: UInt16) { var v = v.littleEndian; d.append(Data(bytes: &v, count: 2)) }
        let n = UInt32(x.count * 2)
        d.append(Data("RIFF".utf8)); u32(36 + n); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(n)
        for s in x { var v = Int16(max(-1, min(1, s)) * 32767).littleEndian; d.append(Data(bytes: &v, count: 2)) }
        return d
    }
}

// MARK: 麦克风采集（16kHz 单声道，每 32ms 一帧）

final class MicCapture: @unchecked Sendable {
    struct Frame { var samples: [Float]; var rms: Float }
    private let engine = AVAudioEngine()
    private var cont: AsyncStream<Frame>.Continuation?
    private var pending: [Float] = []
    private(set) var running = false

    /// echoCancel：通话时打开系统回声消除，避免把自己的朗读当成用户说话。
    func start(echoCancel: Bool) throws -> AsyncStream<Frame> {
        stop()
        let s = AVAudioSession.sharedInstance()
        if echoCancel {
            try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
        } else {
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        }
        try s.setActive(true)
        let input = engine.inputNode
        if echoCancel { try? input.setVoiceProcessingEnabled(true) }
        input.removeTap(onBus: 0)
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { throw NSError(domain: "mic", code: 1, userInfo: [NSLocalizedDescriptionKey: "麦克风不可用"]) }
        let (stream, c) = AsyncStream<Frame>.makeStream(bufferingPolicy: .unbounded)
        cont = c
        pending = []
        let ratio = fmt.sampleRate / 16000
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in
            guard let self, let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            let m = Int(Double(n) / ratio)
            let step = max(1, Int(ratio.rounded(.up)))
            var out = [Float](repeating: 0, count: m)
            for i in 0..<m {
                let a = Int(Double(i) * ratio)
                var sum: Float = 0, k = 0
                var j = a
                while j < min(a + step, n) { sum += ch[j]; j += 1; k += 1 }
                out[i] = k > 0 ? sum / Float(k) : 0
            }
            self.pending += out
            while self.pending.count >= 512 {
                let f = Array(self.pending.prefix(512)); self.pending.removeFirst(512)
                var e: Float = 0
                for v in f { e += v * v }
                self.cont?.yield(Frame(samples: f, rms: (e / 512).squareRoot()))
            }
        }
        engine.prepare()
        try engine.start()
        running = true
        return stream
    }

    func stop() {
        guard running || engine.isRunning else { cont?.finish(); cont = nil; return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        cont?.finish(); cont = nil
        running = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 点一下开始、再点一下结束的录音（输入框用）：结束后整段交给识别。
@MainActor @Observable
final class SampleRecorder {
    var isRecording = false
    var level: Float = 0
    @ObservationIgnored private let mic = MicCapture()
    @ObservationIgnored private var buffer: [Float] = []
    @ObservationIgnored private var pump: Task<Void, Never>?

    func start() async -> String? {
        guard !isRecording else { return nil }
        guard await AVAudioApplication.requestRecordPermission() else { return "未授权麦克风，请到 系统设置 里开启" }
        do {
            let stream = try mic.start(echoCancel: false)
            buffer = []; isRecording = true
            pump = Task { [weak self] in
                for await f in stream {
                    guard let self else { return }
                    self.buffer += f.samples
                    self.level = self.level * 0.6 + min(1, f.rms * 9) * 0.4
                    if self.buffer.count > 16000 * 180 { break }
                }
            }
            return nil
        } catch { return "无法开始录音：\(error.localizedDescription)" }
    }

    func stop() -> [Float] {
        mic.stop(); pump?.cancel(); pump = nil
        isRecording = false; level = 0
        defer { buffer = [] }
        return buffer
    }
}

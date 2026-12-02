import Foundation
import llama

struct LocalParams: Codable, Hashable {
    var nCtx = 4096
    var maxTokens = 1024
    var temperature = 0.7
    var topP = 0.9
    var topK = 40
    var gpuLayers = 99
}

struct GenStats: Sendable {
    var tokens: Int
    var seconds: Double
    var summary: String {
        let tps = seconds > 0 ? Double(tokens) / seconds : 0
        return String(format: "%.1f tok/s · %d tokens · 本地", tps, tokens)
    }
}

struct LLMMessage: Sendable {
    var role: String
    var content: String
}

struct LLMError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 本地推理（llama.cpp，Metal 加速）。
actor LocalLLM {
    static let shared = LocalLLM()

    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var key = ""
    private var nCtx = 0

    var isLoaded: Bool { ctx != nil }

    func unload() {
        if let c = ctx { llama_free(c) }
        if let m = model { llama_model_free(m) }
        ctx = nil; model = nil; vocab = nil; key = ""
    }

    func load(path: String, params: LocalParams) throws {
        let k = "\(path)|\(params.nCtx)|\(params.gpuLayers)"
        if k == key, ctx != nil { return }
        unload()
        llama_backend_init()
        var mp = llama_model_default_params()
        #if targetEnvironment(simulator)
        mp.n_gpu_layers = 0
        #else
        mp.n_gpu_layers = Int32(params.gpuLayers)
        #endif
        guard let m = llama_model_load_from_file(path, mp) else {
            throw LLMError(message: "无法加载模型：文件可能损坏，或手机内存不足")
        }
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(params.nCtx)
        cp.n_batch = 512
        let threads = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m)
            throw LLMError(message: "无法创建上下文：内存不足，请在“推理参数”里调小上下文长度")
        }
        model = m; ctx = c; vocab = llama_model_get_vocab(m); key = k; nCtx = params.nCtx
    }

    nonisolated func stream(path: String, params: LocalParams, system: String?, messages: [ChatMessage],
                            onStats: @escaping @Sendable (GenStats) -> Void) -> AsyncThrowingStream<String, Error> {
        var msgs: [LLMMessage] = []
        if let s = system, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            msgs.append(LLMMessage(role: "system", content: s))
        }
        for m in messages where !(m.role == .assistant && m.text.isEmpty) {
            msgs.append(LLMMessage(role: m.role.rawValue, content: ChatAPI.textOnly(m)))
        }
        let input = msgs
        return AsyncThrowingStream { cont in
            let work = Task {
                do {
                    try await self.load(path: path, params: params)
                    let stats = try await self.run(input, params: params) { piece in _ = cont.yield(piece) }
                    onStats(stats)
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in work.cancel() }
        }
    }

    // MARK: 生成

    private func run(_ messages: [LLMMessage], params: LocalParams, emit: @Sendable (String) -> Void) throws -> GenStats {
        guard let ctx, let vocab else { throw LLMError(message: "模型未加载") }

        var msgs = messages
        var tokens: [llama_token] = []
        while true {
            tokens = tokenize(format(msgs))
            if tokens.count + params.maxTokens <= nCtx { break }
            let nonSystem = msgs.filter { $0.role != "system" }.count
            guard nonSystem > 1, let i = msgs.firstIndex(where: { $0.role != "system" }) else { break }
            msgs.remove(at: i)   // 上下文放不下时丢掉最早的消息
        }
        if tokens.count >= nCtx - 8 { throw LLMError(message: "内容太长，超出上下文长度，请新开对话或调大上下文") }
        let maxNew = max(1, min(params.maxTokens, nCtx - tokens.count - 1))

        llama_memory_clear(llama_get_memory(ctx), true)
        var batch = llama_batch_init(512, 0, 1)
        defer { llama_batch_free(batch) }

        var i = 0
        while i < tokens.count {
            if Task.isCancelled { return GenStats(tokens: 0, seconds: 0) }
            batchClear(&batch)
            let end = min(i + 512, tokens.count)
            for j in i..<end { batchAdd(&batch, tokens[j], Int32(j), j == tokens.count - 1) }
            if llama_decode(ctx, batch) != 0 { throw LLMError(message: "推理失败（处理提示词时）") }
            i = end
        }

        let smpl = llama_sampler_chain_init(llama_sampler_chain_default_params())
        defer { llama_sampler_free(smpl) }
        if params.temperature > 0.01 {
            llama_sampler_chain_add(smpl, llama_sampler_init_top_k(Int32(params.topK)))
            llama_sampler_chain_add(smpl, llama_sampler_init_top_p(Float(params.topP), 1))
            llama_sampler_chain_add(smpl, llama_sampler_init_temp(Float(params.temperature)))
            llama_sampler_chain_add(smpl, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        } else {
            llama_sampler_chain_add(smpl, llama_sampler_init_greedy())
        }

        var nCur = Int32(tokens.count)
        var generated = 0
        var pending: [CChar] = []
        let t0 = Date()

        while generated < maxNew {
            if Task.isCancelled { break }
            let tok = llama_sampler_sample(smpl, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            pending.append(contentsOf: piece(tok))
            let bytes = pending.map { UInt8(bitPattern: $0) }
            if let s = String(bytes: bytes, encoding: .utf8) {
                emit(s); pending.removeAll()
            } else if pending.count > 8 {
                emit(String(decoding: bytes, as: UTF8.self)); pending.removeAll()
            }
            batchClear(&batch)
            batchAdd(&batch, tok, nCur, true)
            nCur += 1
            generated += 1
            if llama_decode(ctx, batch) != 0 { break }
        }
        if !pending.isEmpty { emit(String(decoding: pending.map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
        return GenStats(tokens: generated, seconds: Date().timeIntervalSince(t0))
    }

    // MARK: 工具

    private func batchClear(_ b: inout llama_batch) { b.n_tokens = 0 }

    private func batchAdd(_ b: inout llama_batch, _ id: llama_token, _ pos: llama_pos, _ logits: Bool) {
        let n = Int(b.n_tokens)
        b.token[n] = id
        b.pos[n] = pos
        b.n_seq_id[n] = 1
        b.seq_id[n]![0] = 0
        b.logits[n] = logits ? 1 : 0
        b.n_tokens += 1
    }

    private func format(_ msgs: [LLMMessage]) -> String {
        guard let model else { return "" }
        var owned: [UnsafeMutablePointer<CChar>] = []
        var cm: [llama_chat_message] = []
        var total = 0
        for m in msgs {
            let r = strdup(m.role)!, c = strdup(m.content)!
            owned.append(r); owned.append(c)
            cm.append(llama_chat_message(role: UnsafePointer(r), content: UnsafePointer(c)))
            total += m.content.utf8.count + m.role.utf8.count
        }
        defer { owned.forEach { free($0) } }
        let tmpl = llama_model_chat_template(model, nil)
        var buf = [CChar](repeating: 0, count: max(4096, total * 2 + 512))
        var n = llama_chat_apply_template(tmpl, cm, cm.count, true, &buf, Int32(buf.count))
        if n > Int32(buf.count) {
            buf = [CChar](repeating: 0, count: Int(n) + 1)
            n = llama_chat_apply_template(tmpl, cm, cm.count, true, &buf, Int32(buf.count))
        }
        if n >= 0 {
            return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        // 模板不认识时退回 ChatML
        var s = ""
        for m in msgs { s += "<|im_start|>\(m.role)\n\(m.content)<|im_end|>\n" }
        return s + "<|im_start|>assistant\n"
    }

    private func tokenize(_ text: String) -> [llama_token] {
        guard let vocab else { return [] }
        let len = Int32(text.utf8.count)
        var toks = [llama_token](repeating: 0, count: Int(len) + 8)
        var cnt = llama_tokenize(vocab, text, len, &toks, Int32(toks.count), false, true)
        if cnt < 0 {
            let need = -cnt
            toks = [llama_token](repeating: 0, count: Int(need))
            cnt = llama_tokenize(vocab, text, len, &toks, need, false, true)
        }
        var out = Array(toks.prefix(Int(max(0, cnt))))
        if llama_vocab_get_add_bos(vocab), out.first != llama_vocab_bos(vocab) {
            out.insert(llama_vocab_bos(vocab), at: 0)
        }
        return out
    }

    private func piece(_ t: llama_token) -> [CChar] {
        guard let vocab else { return [] }
        var buf = [CChar](repeating: 0, count: 32)
        var n = llama_token_to_piece(vocab, t, &buf, 32, 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, t, &buf, Int32(buf.count), 0, false)
        }
        return Array(buf.prefix(Int(max(0, n))))
    }
}

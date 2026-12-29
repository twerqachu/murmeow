#if canImport(llama)
import Foundation
import llama

/// Runs any GGUF model with llama.cpp (Metal on device/Mac). JSON output is enforced
/// with a GBNF grammar so even sub-1B models return parseable results.
final class LlamaEngine: LLMEngine {
    let displayName: String
    /// About 25 minutes of Russian speech: 3.3 characters to a token, with room for the instructions and the answer.
    let maxInputChars = 21_000
    let readsNames = true
    private let runner: LlamaRunner

    init(modelURL: URL, displayName: String) {
        self.displayName = displayName
        self.runner = LlamaRunner(path: modelURL.path)
    }

    func complete(system: String, user: String, json: Bool, maxTokens: Int, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> String {
        try await runner.generate(system: system, user: user, json: json, maxTokens: maxTokens, onProgress: onProgress)
    }

    func complete(system: String, user: String, grammar: String, maxTokens: Int) async throws -> String {
        try await runner.generate(system: system, user: user, json: true, grammar: grammar, maxTokens: maxTokens, onProgress: { _ in })
    }

    func unload() async { await runner.unload() }
}

actor LlamaRunner {
    private let path: String
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private let nCtx: UInt32 = 10_240
    private let nBatch: UInt32 = 512

    private static let backendInit: Void = { llama_backend_init() }()

    init(path: String) { self.path = path }

    private func load() throws {
        if ctx != nil { return }
        _ = Self.backendInit
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 99
        guard let m = llama_model_load_from_file(path, mp) else { throw LLMError.loadFailed }
        var cp = llama_context_default_params()
        cp.n_ctx = nCtx
        cp.n_batch = nBatch
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else { llama_model_free(m); throw LLMError.loadFailed }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
    }

    func unload() {
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        ctx = nil
        model = nil
        vocab = nil
    }

    func generate(system: String, user: String, json: Bool, grammar: String? = nil, maxTokens: Int, onProgress: @escaping @Sendable (LLMProgress) -> Void) throws -> String {
        try load()
        guard let ctx, let vocab, let model else { throw LLMError.loadFailed }
        llama_memory_clear(llama_get_memory(ctx), true)

        let prompt = formatChat(model: model, system: system, user: user)
        var tokens = tokenize(prompt, vocab: vocab)
        let budget = Int(nCtx) - maxTokens - 8
        if tokens.count > budget { tokens = Array(tokens.suffix(budget)) }

        // Prompt prefill in batches.
        var i = 0
        while i < tokens.count {
            let end = min(tokens.count, i + Int(nBatch))
            var slice = Array(tokens[i..<end])
            let rc = slice.withUnsafeMutableBufferPointer { buf in
                llama_decode(ctx, llama_batch_get_one(buf.baseAddress, Int32(buf.count)))
            }
            if rc != 0 { throw LLMError.loadFailed }
            i = end
            try Task.checkCancellation()
        }

        let sampler = grammar == nil ? makeSampler(vocab: vocab) : llama_sampler_init_greedy()!
        let rules = (grammar ?? (json ? Self.jsonGrammar : nil)).flatMap { llama_sampler_init_grammar(vocab, $0, "root") }
        defer { llama_sampler_free(sampler); rules.map(llama_sampler_free) }

        var bytes: [UInt8] = []
        var field: String?
        var piece = [CChar](repeating: 0, count: 256)
        for n in 0..<maxTokens {
            try Task.checkCancellation()
            var token = pick(sampler, rules, ctx, vocab)
            if llama_vocab_is_eog(vocab, token) { break }
            let len = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if len > 0 { bytes.append(contentsOf: piece[0..<Int(len)].map { UInt8(bitPattern: $0) }) }
            if n % 8 == 0 {
                if json { field = Self.field(in: bytes) ?? field }
                onProgress(LLMProgress(tokens: n, field: field))
            }
            let rc = withUnsafeMutablePointer(to: &token) { llama_decode(ctx, llama_batch_get_one($0, 1)) }
            if rc != 0 { break }
            // Stop once the JSON object closes.
            if json, bytes.last == UInt8(ascii: "}"), JSONExtractor.object(from: String(decoding: bytes, as: UTF8.self)) != nil { break }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Trying the grammar on every one of 250 thousand tokens took longer than the model itself. Nearly
    /// always the model's own choice fits, so that one is tried alone, and the rest only when it does not.
    private func pick(_ sampler: UnsafeMutablePointer<llama_sampler>, _ rules: UnsafeMutablePointer<llama_sampler>?, _ ctx: OpaquePointer, _ vocab: OpaquePointer) -> llama_token {
        let token = llama_sampler_sample(sampler, ctx, -1)
        guard let rules else { return token }
        var one = llama_token_data(id: token, logit: 1, p: 0)
        let fits = withUnsafeMutablePointer(to: &one) { p in
            var a = llama_token_data_array(data: p, size: 1, selected: -1, sorted: false)
            llama_sampler_apply(rules, &a)
            return p.pointee.logit.isFinite
        }
        if fits { llama_sampler_accept(rules, token); return token }
        guard let logits = llama_get_logits_ith(ctx, -1) else { return token }
        let n = Int(llama_vocab_n_tokens(vocab))
        var best = token
        withUnsafeTemporaryAllocation(of: llama_token_data.self, capacity: n) { all in
            for i in 0..<n { all[i] = llama_token_data(id: Int32(i), logit: logits[i], p: 0) }
            var a = llama_token_data_array(data: all.baseAddress, size: n, selected: -1, sorted: false)
            llama_sampler_apply(rules, &a)
            var top = -Float.infinity
            for i in 0..<a.size where a.data[i].logit > top { top = a.data[i].logit; best = a.data[i].id }
        }
        llama_sampler_accept(rules, best)
        return best
    }

    private func makeSampler(vocab: OpaquePointer) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, 1.1, 0, 0))
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(0.3))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        return chain
    }

    /// The last top-level key of the analysis that has been started.
    private static func field(in bytes: [UInt8]) -> String? {
        let tail = String(decoding: bytes.suffix(240), as: UTF8.self)
        return AnalysisService.fields.compactMap { f in
            tail.range(of: "\"\(f)\"\\s*:", options: [.regularExpression, .backwards]).map { (f, $0.lowerBound) }
        }.max { $0.1 < $1.1 }?.0
    }

    private static let jsonGrammar: String? = {
        guard let url = Bundle.main.url(forResource: "json", withExtension: "gbnf") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    private func tokenize(_ text: String, vocab: OpaquePointer) -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 16)
        var n = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), true, true)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), true, true)
        }
        return Array(tokens.prefix(Int(max(0, n))))
    }

    /// Uses the chat template embedded in the GGUF; falls back to ChatML.
    private func formatChat(model: OpaquePointer, system: String, user: String) -> String {
        let tmpl = llama_model_chat_template(model, nil)
        let roles = [strdup("system"), strdup("user")]
        let contents = [strdup(system), strdup(user)]
        defer { (roles + contents).forEach { free($0) } }
        var messages = [
            llama_chat_message(role: roles[0], content: contents[0]),
            llama_chat_message(role: roles[1], content: contents[1]),
        ]
        var buf = [CChar](repeating: 0, count: (system.utf8.count + user.utf8.count) * 2 + 1024)
        var n = llama_chat_apply_template(tmpl, &messages, messages.count, true, &buf, Int32(buf.count))
        if n > Int32(buf.count) {
            buf = [CChar](repeating: 0, count: Int(n) + 1)
            n = llama_chat_apply_template(tmpl, &messages, messages.count, true, &buf, Int32(buf.count))
        }
        if n > 0 {
            var prompt = String(decoding: buf[0..<Int(n)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // Reasoning models (Qwen 3 / 3.5) would otherwise spend the whole token budget
            // "thinking". An empty think block is their official non-thinking mode.
            let template = tmpl.map { String(cString: $0) } ?? ""
            if template.contains("<think>"), !prompt.hasSuffix("</think>\n\n") {
                prompt += "<think>\n\n</think>\n\n"
            }
            return prompt
        }
        return "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n"
    }
}
#endif

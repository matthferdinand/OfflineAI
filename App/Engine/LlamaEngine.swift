import Foundation
import llama

/// Thread-safe stop flag shared between the UI and the inference queue.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var why: String?

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Set when something other than the user stopped the generation.
    var reason: String? {
        lock.lock(); defer { lock.unlock() }
        return why
    }

    func cancel(reason: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return }
        cancelled = true
        why = reason
    }
}

/// Keeps llama.cpp's latest error lines, so a failure can show the real cause in the chat.
final class LlamaLog: @unchecked Sendable {
    static let shared = LlamaLog()
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
        if lines.count > 6 { lines.removeFirst(lines.count - 6) }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        lines = []
    }

    var recent: String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

struct EngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    /// `message` plus llama.cpp's own error lines and the memory still available to the app.
    static func detailed(_ message: String) -> EngineError {
        var text = message
        let free = os_proc_available_memory()
        if free > 0 { text += "\nFree app memory: \(free / 1_048_576) MB" }
        let log = LlamaLog.shared.recent
        if !log.isEmpty { text += "\nllama.cpp: \(log)" }
        return EngineError(message: text)
    }

    static let noModel = EngineError(message: "No model is loaded. Import a .gguf model in Settings.")
}

struct SamplingParameters: Sendable {
    var temperature: Float
    var topP: Float
    var repeatPenalty: Float
    var maxContext: Int
    var maxReply: Int
}

/// What the engine reports while it works on one reply.
enum EngineEvent: Sendable {
    case text(String)
    /// The trimming point or the story summary changed and should be saved with the chat.
    case session(ChatSession)
    /// Something went wrong that did not stop the reply.
    case notice(String)
}

/// Wrapper around the llama.cpp C API.
///
/// Every llama call runs on one private serial queue: a llama_context is not thread safe, and
/// inference must never block the main thread.
final class LlamaEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "offlineai.llama", qos: .userInitiated)

    // All state below is only touched on `queue`.
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var batch: OpaquePointer?
    private var loadedPath: String?
    private var requestedContext = 0
    /// The tokens in the KV cache, in order. A new prompt only decodes what differs from them.
    private var cached: [llama_token] = []

    private static let batchSize = 512

    init() {
        queue.async {
            llama_log_set({ level, text, _ in
                guard level == GGML_LOG_LEVEL_ERROR, let text else { return }
                LlamaLog.shared.add(String(cString: text))
            }, nil)
            llama_backend_init()
        }
    }

    // MARK: - Lifecycle

    func unload() {
        queue.async { self.freeModel() }
    }

    private func freeContext() {
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        batch = nil
        context = nil
        requestedContext = 0
        cached = []
    }

    private func freeModel() {
        freeContext()
        if let model { llama_model_free(model) }
        model = nil
        loadedPath = nil
    }

    private func loadModel(path: String) throws {
        if loadedPath == path, model != nil { return }
        freeModel()

        var params = llama_model_default_params()
        #if targetEnvironment(simulator)
        params.n_gpu_layers = 0
        #else
        params.n_gpu_layers = 999
        #endif

        guard let loaded = llama_model_load_from_file(path, params) else {
            throw EngineError.detailed(
                "The model could not be loaded. The file may be damaged, unsupported, or too large for this iPhone.")
        }
        model = loaded
        loadedPath = path
    }

    private func ensureContext(size: Int) throws {
        guard let model else { throw EngineError.noModel }
        if context != nil, requestedContext == size { return }
        freeContext()

        var params = llama_context_default_params()
        params.n_ctx = UInt32(size)
        params.n_batch = UInt32(Self.batchSize)
        params.n_ubatch = UInt32(Self.batchSize)
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.n_threads = threads
        params.n_threads_batch = threads

        // An 8-bit KV cache needs about half the memory of the default 16-bit one.
        // llama.cpp only allows a quantized V cache together with Flash Attention.
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        params.type_k = GGML_TYPE_Q8_0
        params.type_v = GGML_TYPE_Q8_0
        var created = llama_init_from_model(model, params)

        if created == nil {
            // Some model architectures cannot use a quantized cache.
            params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            params.type_k = GGML_TYPE_F16
            params.type_v = GGML_TYPE_F16
            created = llama_init_from_model(model, params)
        }

        guard let ready = created else {
            throw EngineError.detailed(
                "Could not create a \(size)-token context, most likely out of memory. Lower “Max Context Tokens” or use a smaller model.")
        }
        context = ready
        batch = llama_batch_ext_init(ready)
        requestedContext = size
    }

    // MARK: - Generation

    /// Loads the model if needed and streams the reply piece by piece.
    /// Finishes with an error if no text at all could be produced.
    func generate(
        modelPath: String,
        prompt: PromptRequest,
        session: ChatSession,
        summarize: Bool,
        sampling: SamplingParameters,
        cancel: CancelToken
    ) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in cancel.cancel() }
            queue.async {
                LlamaLog.shared.clear()
                do {
                    try self.run(modelPath: modelPath, request: prompt, session: session,
                                 summarize: summarize, sampling: sampling, cancel: cancel) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    // A context that failed once can stay broken, so build a new one next time.
                    self.freeContext()
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func run(
        modelPath: String,
        request: PromptRequest,
        session: ChatSession,
        summarize: Bool,
        sampling: SamplingParameters,
        cancel: CancelToken,
        send: (EngineEvent) -> Void
    ) throws {
        if cancel.isCancelled { return }
        try loadModel(path: modelPath)
        try ensureContext(size: sampling.maxContext)
        guard let context else { throw EngineError.noModel }
        if cancel.isCancelled { return }

        let contextSize = Int(llama_n_ctx(context))
        let replyBudget = max(16, min(sampling.maxReply, contextSize / 2))

        guard let tokens = try fit(
            request, session: session, summarize: summarize, contextSize: contextSize,
            limit: contextSize - replyBudget - 4, sampling: sampling, cancel: cancel, send: send)
        else { return }

        try complete(tokens, maxTokens: replyBudget, sampling: sampling,
                     stops: request.stopSequences, cancel: cancel) { send(.text($0)) }
    }

    /// Feeds the prompt and samples up to `maxTokens` tokens of an answer.
    private func complete(
        _ tokens: [llama_token],
        maxTokens: Int,
        sampling: SamplingParameters,
        stops: [String],
        cancel: CancelToken,
        emit: (String) -> Void
    ) throws {
        try feed(tokens, cancel: cancel)
        if cancel.isCancelled { return }

        guard let model, let context else { throw EngineError.noModel }
        let vocab: OpaquePointer = llama_model_get_vocab(model)
        let contextSize = Int(llama_n_ctx(context))

        // GPU work is asynchronous: a failure only shows up once the result is read.
        guard let logits = llama_get_logits_ith(context, -1), !logits[0].isNaN else {
            throw EngineError.detailed(
                "The model produced no output for the prompt (\(tokens.count) tokens). This usually means the iPhone ran out of GPU memory.")
        }

        let chain = makeSampler(sampling, vocab: vocab)
        defer { llama_sampler_free(chain) }
        // Let the repetition penalty see the end of the prompt, not only the new reply.
        if sampling.repeatPenalty != 1 {
            for token in tokens.suffix(64) { llama_sampler_accept(chain, token) }
        }

        var text = UTF8Accumulator()
        var filter = StopSequenceFilter(stops: stops)
        var sawText = false
        var emitted = false
        var earlyEnds = 0
        var sampled: [llama_token] = []
        var ending = "the reply limit was reached"

        while sampled.count < maxTokens {
            if cancel.isCancelled { return }

            let token = llama_sampler_sample(chain, context, -1)
            if llama_vocab_is_eog(vocab, token) {
                // An end-of-turn before any text would leave an empty reply: draw again.
                if !sawText && earlyEnds < 8 {
                    earlyEnds += 1
                    continue
                }
                ending = "the model ended its turn (token \(token))"
                break
            }
            sampled.append(token)

            var next = text.append(piece(of: token, vocab: vocab))
            if !sawText {
                next = String(next.drop(while: { $0.isWhitespace }))
                sawText = !next.isEmpty
            }
            let out = filter.push(next)
            if !out.isEmpty {
                emit(out)
                emitted = true
            }
            if filter.didStop {
                ending = "a stop sequence appeared"
                break
            }

            if cached.count + 1 >= contextSize {
                ending = "the context is full"
                break
            }
            try decode([token])
        }

        let rest = filter.flush()
        if !rest.isEmpty {
            emit(rest)
            emitted = true
        }

        if !emitted {
            let ids = sampled.prefix(8).map { String($0) }.joined(separator: ", ")
            throw EngineError.detailed(
                "The model returned no text: \(ending). Prompt tokens: \(tokens.count). Generated tokens: \(sampled.count) [\(ids)].")
        }
    }

    // MARK: - KV cache

    /// Decodes the part of `tokens` that is not in the KV cache yet.
    private func feed(_ tokens: [llama_token], cancel: CancelToken) throws {
        guard let context else { throw EngineError.noModel }

        var common = 0
        while common < cached.count, common < tokens.count, cached[common] == tokens[common] {
            common += 1
        }
        // At least one token must be decoded again to get fresh logits.
        common = min(common, max(0, tokens.count - 1))

        let memory = llama_get_memory(context)
        if common > 0,
           llama_memory_seq_rm(memory, 0, llama_pos(common), -1),
           llama_memory_seq_pos_max(memory, 0) == llama_pos(common - 1) {
            cached.removeSubrange(common...)
        } else {
            // Nothing to reuse, or this architecture cannot drop just the end of the cache.
            llama_memory_clear(memory, true)
            cached = []
        }

        let chunk = max(1, Int(llama_n_ubatch(context)))
        while cached.count < tokens.count {
            if cancel.isCancelled { return }
            let start = cached.count
            try decode(Array(tokens[start..<min(start + chunk, tokens.count)]))
        }
    }

    /// Appends `tokens` to the KV cache.
    private func decode(_ tokens: [llama_token]) throws {
        guard let context, let batch else { throw EngineError.noModel }
        let position = cached.count

        llama_batch_ext_clear(batch)
        for (offset, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            if index < 0 {
                throw EngineError.detailed("Could not add a token to the batch (code \(index)).")
            }
            var pos = llama_pos(position + offset)
            llama_batch_ext_set_pos(batch, index, &pos)
            llama_batch_ext_set_output_logits(batch, index, offset == tokens.count - 1)
        }
        // llama_process(DECODE) is b13171's replacement for the deprecated llama_decode.
        let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
        if status != 0 {
            let meaning: String
            switch status {
            case 1: meaning = "no free KV cache slot"
            case 2: meaning = "aborted"
            case -1: meaning = "invalid batch"
            case -2: meaning = "memory allocation failed"
            case -3: meaning = "GPU/CPU compute failed"
            default: meaning = "fatal error"
            }
            // The cache may now hold part of the batch, so it no longer matches `cached`.
            llama_memory_clear(llama_get_memory(context), true)
            cached = []
            throw EngineError.detailed(
                "llama_decode failed with code \(status) (\(meaning)) at token \(position), batch of \(tokens.count).")
        }
        cached.append(contentsOf: tokens)
    }

    // MARK: - Fitting the chat into the context

    /// Builds the prompt, trimming and summarizing old messages when it no longer fits.
    /// Returns nil if cancelled.
    ///
    /// The oldest kept message stays the same from reply to reply, so the KV cache can be
    /// reused. When the chat overflows, about a quarter of the context is freed at once.
    private func fit(
        _ request: PromptRequest,
        session saved: ChatSession,
        summarize: Bool,
        contextSize: Int,
        limit: Int,
        sampling: SamplingParameters,
        cancel: CancelToken,
        send: (EngineEvent) -> Void
    ) throws -> [llama_token]? {
        var session = saved
        if session.contextSize != contextSize {
            // A different size: start over with as much history as fits.
            session.contextSize = contextSize
            session.firstKeptID = nil
            session.includeExamples = true
        }

        let history = request.history
        func position(of id: UUID?) -> Int? {
            guard let id else { return nil }
            return history.firstIndex { $0.id == id }
        }
        let drop = position(of: session.firstKeptID) ?? 0

        func render(_ dropping: Int, _ examples: Bool, _ summary: String) throws -> [llama_token] {
            let turns = request.turns(dropping: dropping, includeExamples: examples, summary: summary)
            return try promptTokens(turns)
        }

        let summary = summarize && drop > 0 ? session.rollingSummary : ""
        let current = try render(drop, session.includeExamples, summary)
        if current.count <= limit {
            send(.session(session))
            return current
        }

        // The newest message is always kept.
        let maxDrop = max(drop, history.count - 1)
        func smallestDrop(examples: Bool, limit: Int) throws -> Int? {
            var low = drop
            var high = maxDrop
            var best: Int?
            while low <= high {
                let mid = (low + high) / 2
                if try render(mid, examples, "").count <= limit {
                    best = mid
                    high = mid - 1
                } else {
                    low = mid + 1
                }
            }
            return best
        }

        let summaryTokens = max(128, min(320, contextSize / 10))
        let reserve = summarize ? summaryTokens + 32 : 0
        let target = limit - limit / 4 - reserve

        let newDrop: Int
        let examples: Bool
        if let found = try smallestDrop(examples: true, limit: target) {
            newDrop = found
            examples = true
        } else if let found = try smallestDrop(examples: false, limit: target) {
            newDrop = found
            examples = false
        } else {
            newDrop = try smallestDrop(examples: false, limit: limit - reserve) ?? maxDrop
            examples = false
        }

        if summarize {
            let start = position(of: session.summarizedThroughID) ?? 0
            if newDrop > start {
                do {
                    let updated = try summarized(
                        history[start..<newDrop], previous: session.rollingSummary, request: request,
                        contextSize: contextSize, maxTokens: summaryTokens, sampling: sampling, cancel: cancel)
                    if cancel.isCancelled { return nil }
                    session.rollingSummary = updated
                    session.summarizedThroughID = history[newDrop].id
                } catch {
                    // The reply matters more. These messages are tried again at the next trim.
                    send(.notice("Older messages could not be summarized: \(error.localizedDescription)"))
                    freeContext()
                    try ensureContext(size: contextSize)
                }
            }
        }

        let kept = summarize && newDrop > 0 ? session.rollingSummary : ""
        var tokens = try render(newDrop, examples, kept)
        if tokens.count > limit, !kept.isEmpty {
            tokens = try render(newDrop, examples, "")
        }
        if tokens.count > limit {
            throw EngineError(message:
                "The character card, core memories and your last message need \(tokens.count) tokens, but only \(limit) are available. Raise “Max Context Tokens” or shorten them.")
        }

        session.firstKeptID = history.indices.contains(newDrop) ? history[newDrop].id : nil
        session.includeExamples = examples
        send(.session(session))
        return tokens
    }

    /// Folds `messages` into the story summary, in several passes if they are long.
    private func summarized(
        _ messages: ArraySlice<PromptTurn>,
        previous: String,
        request: PromptRequest,
        contextSize: Int,
        maxTokens: Int,
        sampling: SamplingParameters,
        cancel: CancelToken
    ) throws -> String {
        // Low temperature: the summary should report, not invent.
        var careful = sampling
        careful.temperature = 0.3
        careful.topP = 0.9
        careful.repeatPenalty = 1.1
        let stops = request.stopSequences.filter { !$0.hasPrefix("\n") }

        var summary = previous
        var lines = messages.map { request.transcriptLine($0) }

        while !lines.isEmpty {
            if cancel.isCancelled { return summary }
            var count = lines.count
            var tokens = try promptTokens(request.summaryTurns(previous: summary, lines: Array(lines.prefix(count))))
            while tokens.count > contextSize - maxTokens - 8 {
                if count > 1 {
                    count /= 2
                } else if lines[0].count > 200 {
                    lines[0] = String(lines[0].prefix(lines[0].count / 2))
                } else {
                    throw EngineError(message: "The context is too small to summarize.")
                }
                tokens = try promptTokens(request.summaryTurns(previous: summary, lines: Array(lines.prefix(count))))
            }

            var result = ""
            try complete(tokens, maxTokens: maxTokens, sampling: careful, stops: stops, cancel: cancel) {
                result += $0
            }
            if cancel.isCancelled { return summary }
            summary = Self.endingAtSentence(result)
            lines.removeFirst(count)
        }
        return summary
    }

    /// A summary cut off by the token limit is shortened to its last complete sentence.
    private static func endingAtSentence(_ text: String) -> String {
        let whole = text.trimmed
        guard let end = whole.lastIndex(where: { ".!?…\"“”".contains($0) }),
              whole.distance(from: whole.startIndex, to: end) > whole.count / 2
        else { return whole }
        return String(whole[...end])
    }

    private func promptTokens(_ turns: [PromptTurn]) throws -> [llama_token] {
        guard let model else { throw EngineError.noModel }
        let prompt = applyTemplate(turns)
        let tokens = tokenize(prompt, vocab: llama_model_get_vocab(model))
        if tokens.isEmpty {
            throw EngineError.detailed("Tokenization returned 0 tokens for a prompt of \(prompt.utf8.count) bytes.")
        }
        return tokens
    }

    private func makeSampler(_ sampling: SamplingParameters, vocab: OpaquePointer) -> UnsafeMutablePointer<llama_sampler> {
        let chain: UnsafeMutablePointer<llama_sampler> = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(
            llama_vocab_n_tokens(vocab), 64, sampling.repeatPenalty, 0, 0))
        if sampling.temperature <= 0.01 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(sampling.topP, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(sampling.temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        }
        return chain
    }

    // MARK: - Text <-> tokens

    private func tokenize(_ text: String, vocab: OpaquePointer) -> [llama_token] {
        let length = Int32(text.utf8.count)
        var capacity = length + 16
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        var count = llama_tokenize(vocab, text, length, &tokens, capacity, true, true)
        if count < 0 {
            capacity = -count
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            count = llama_tokenize(vocab, text, length, &tokens, capacity, true, true)
        }
        return count > 0 ? Array(tokens.prefix(Int(count))) : []
    }

    private func piece(of token: llama_token, vocab: OpaquePointer) -> [UInt8] {
        var capacity: Int32 = 64
        var buffer = [CChar](repeating: 0, count: Int(capacity))
        var count = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        if count < 0 {
            capacity = -count
            buffer = [CChar](repeating: 0, count: Int(capacity))
            count = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        }
        return count > 0 ? buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) } : []
    }

    /// Uses the chat template stored in the GGUF file; falls back to ChatML.
    private func applyTemplate(_ turns: [PromptTurn]) -> String {
        guard let model, let template = llama_model_chat_template(model, nil) else {
            return Self.chatML(turns)
        }

        var pointers: [UnsafeMutablePointer<CChar>] = []
        defer { pointers.forEach { free($0) } }
        var messages: [llama_chat_message] = []
        for turn in turns {
            let role: UnsafeMutablePointer<CChar> = strdup(turn.role.rawValue)
            let content: UnsafeMutablePointer<CChar> = strdup(turn.content)
            pointers.append(role)
            pointers.append(content)
            messages.append(llama_chat_message(role: role, content: content))
        }

        let guess = turns.reduce(1024) { $0 + 2 * $1.content.utf8.count }
        var capacity = Int32(clamping: guess)
        var buffer = [CChar](repeating: 0, count: Int(capacity))
        var length = llama_chat_apply_template(template, messages, messages.count, true, &buffer, capacity)
        if length > capacity {
            capacity = length
            buffer = [CChar](repeating: 0, count: Int(capacity))
            length = llama_chat_apply_template(template, messages, messages.count, true, &buffer, capacity)
        }
        guard length > 0 else { return Self.chatML(turns) }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func chatML(_ turns: [PromptTurn]) -> String {
        turns.map { "<|im_start|>\($0.role.rawValue)\n\($0.content)<|im_end|>\n" }.joined()
            + "<|im_start|>assistant\n"
    }
}

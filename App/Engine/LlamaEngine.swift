import Foundation
import llama

/// Thread-safe stop flag shared between the UI and the inference queue.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }
}

enum EngineError: LocalizedError {
    case modelLoadFailed
    case contextFailed
    case noModel
    case promptTooLong
    case decodeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .modelLoadFailed:
            return "This model could not be loaded. The file may be damaged, unsupported, or too large for this iPhone."
        case .contextFailed:
            return "Not enough memory for this context size. Lower “Max Context Tokens” in Settings."
        case .noModel:
            return "No model is loaded. Import a .gguf model in Settings."
        case .promptTooLong:
            return "The character card and your last message do not fit into the context. Raise “Max Context Tokens” or shorten them."
        case .decodeFailed(let code):
            return "The model failed while processing text (code \(code)). Try a lower context size."
        }
    }
}

struct SamplingParameters: Sendable {
    var temperature: Float
    var topP: Float
    var repeatPenalty: Float
    var maxContext: Int
    var maxReply: Int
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
    /// Tokens currently held in the context's memory, so an unchanged prompt prefix is reused.
    private var cached: [llama_token] = []

    private static let batchSize = 256

    init() {
        queue.async {
            llama_log_set({ _, _, _ in }, nil)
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
        cached = []
        requestedContext = 0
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
            throw EngineError.modelLoadFailed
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
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.n_threads = threads
        params.n_threads_batch = threads

        guard let created = llama_init_from_model(model, params) else {
            throw EngineError.contextFailed
        }
        context = created
        batch = llama_batch_ext_init(created)
        requestedContext = size
    }

    // MARK: - Generation

    /// Loads the model if needed and streams the reply piece by piece.
    func generate(
        modelPath: String,
        prompt: PromptRequest,
        sampling: SamplingParameters,
        cancel: CancelToken
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in cancel.cancel() }
            queue.async {
                do {
                    try self.run(modelPath: modelPath, request: prompt, sampling: sampling, cancel: cancel) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func run(
        modelPath: String,
        request: PromptRequest,
        sampling: SamplingParameters,
        cancel: CancelToken,
        emit: (String) -> Void
    ) throws {
        if cancel.isCancelled { return }
        try loadModel(path: modelPath)
        try ensureContext(size: sampling.maxContext)
        guard let model, let context, let batch else { throw EngineError.noModel }
        if cancel.isCancelled { return }

        let vocab: OpaquePointer = llama_model_get_vocab(model)
        let contextSize = Int(llama_n_ctx(context))
        let replyBudget = max(16, min(sampling.maxReply, contextSize / 2))

        let tokens = try fittedPrompt(request, vocab: vocab, limit: contextSize - replyBudget - 4)

        try feed(tokens, context: context, batch: batch, cancel: cancel)
        if cancel.isCancelled { return }

        let chain = makeSampler(sampling, vocab: vocab)
        defer { llama_sampler_free(chain) }
        // Let the repetition penalty see the end of the prompt, not only the new reply.
        if sampling.repeatPenalty != 1 {
            for token in tokens.suffix(64) { llama_sampler_accept(chain, token) }
        }

        var text = UTF8Accumulator()
        var filter = StopSequenceFilter(stops: request.stopSequences)

        for _ in 0..<replyBudget {
            if cancel.isCancelled { break }

            let token = llama_sampler_sample(chain, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }

            let out = filter.push(text.append(piece(of: token, vocab: vocab)))
            if !out.isEmpty { emit(out) }
            if filter.didStop { break }

            if cached.count + 1 >= contextSize { break }
            try decode([token], at: cached.count, context: context, batch: batch)
        }

        let rest = filter.flush()
        if !rest.isEmpty { emit(rest) }
    }

    /// Renders the prompt, dropping the oldest messages until it fits into `limit` tokens.
    private func fittedPrompt(_ request: PromptRequest, vocab: OpaquePointer, limit: Int) throws -> [llama_token] {
        func render(dropping: Int, examples: Bool) -> [llama_token] {
            let turns = request.turns(dropping: dropping, includeExamples: examples)
            return tokenize(applyTemplate(turns), vocab: vocab)
        }

        let full = render(dropping: 0, examples: true)
        if full.count <= limit { return full }

        // The newest message is always kept.
        let maxDrop = max(0, request.history.count - 1)
        for examples in [true, false] {
            // Binary search for the smallest number of dropped messages that fits.
            var low = 0
            var high = maxDrop
            var best: [llama_token]?
            while low <= high {
                let mid = (low + high) / 2
                let candidate = render(dropping: mid, examples: examples)
                if candidate.count <= limit {
                    best = candidate
                    high = mid - 1
                } else {
                    low = mid + 1
                }
            }
            if let best { return best }
        }
        throw EngineError.promptTooLong
    }

    /// Processes the prompt, reusing whatever prefix is already in memory.
    private func feed(_ tokens: [llama_token], context: OpaquePointer, batch: OpaquePointer, cancel: CancelToken) throws {
        var common = 0
        while common < cached.count, common < tokens.count, cached[common] == tokens[common] {
            common += 1
        }
        // At least one token must be decoded again to produce fresh logits.
        common = min(common, max(0, tokens.count - 1))

        let memory = llama_get_memory(context)
        if common > 0, llama_memory_seq_rm(memory, 0, llama_pos(common), -1) {
            cached.removeSubrange(common...)
        } else {
            // Some architectures cannot remove part of a sequence: start over.
            llama_memory_clear(memory, true)
            cached = []
        }

        var start = cached.count
        while start < tokens.count {
            if cancel.isCancelled { return }
            let end = min(start + Self.batchSize, tokens.count)
            try decode(Array(tokens[start..<end]), at: start, context: context, batch: batch)
            start = end
        }
    }

    private func decode(_ tokens: [llama_token], at position: Int, context: OpaquePointer, batch: OpaquePointer) throws {
        llama_batch_ext_clear(batch)
        for (offset, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            if index < 0 { throw EngineError.decodeFailed(index) }
            var pos = llama_pos(position + offset)
            llama_batch_ext_set_pos(batch, index, &pos)
            llama_batch_ext_set_output_logits(batch, index, offset == tokens.count - 1)
        }
        let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
        if status != 0 {
            llama_memory_clear(llama_get_memory(context), true)
            cached = []
            throw EngineError.decodeFailed(status)
        }
        cached.append(contentsOf: tokens)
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

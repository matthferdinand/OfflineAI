import Foundation
import Observation

/// Drives generation: one reply at a time, streamed into the store.
@MainActor
@Observable
final class ChatController {
    /// Character whose reply is being generated, if any.
    private(set) var activeChat: UUID?
    private(set) var activeMessage: UUID?
    /// Shown inside the chat it belongs to, until dismissed or retried.
    private(set) var errorMessage: String?
    private(set) var errorChat: UUID?

    var isGenerating: Bool { activeChat != nil }

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let library: ModelLibrary
    @ObservationIgnored private let engine = LlamaEngine()
    @ObservationIgnored private var cancelToken: CancelToken?
    @ObservationIgnored private var memoryWarned = false

    init(store: AppStore, library: ModelLibrary) {
        self.store = store
        self.library = library
    }

    /// Returns false if nothing was sent, so the input field keeps the text.
    @discardableResult
    func send(_ text: String, to chatID: UUID) -> Bool {
        let text = text.trimmed
        guard !text.isEmpty, !isGenerating, selectedModel(for: chatID) != nil else { return false }
        store.append(ChatMessage(role: .user, variants: [text]), to: chatID)
        store.saveChat(chatID)

        let reply = ChatMessage(role: .assistant, variants: [""])
        store.append(reply, to: chatID)
        generate(reply.id, in: chatID)
        return true
    }

    /// Adds another alternative to the latest AI reply.
    func regenerate(_ messageID: UUID, in chatID: UUID) {
        guard !isGenerating, selectedModel(for: chatID) != nil else { return }
        store.update(messageID, in: chatID) { message in
            message.variants.append("")
            message.selected = message.variants.count - 1
        }
        generate(messageID, in: chatID)
    }

    /// Replies to a user message that has no answer yet (after a delete or an error).
    func reply(in chatID: UUID) {
        guard !isGenerating, selectedModel(for: chatID) != nil else { return }
        let message = ChatMessage(role: .assistant, variants: [""])
        store.append(message, to: chatID)
        generate(message.id, in: chatID)
    }

    /// `reason` is nil when the user pressed Stop; otherwise it is shown in the chat.
    func stop(reason: String? = nil) {
        cancelToken?.cancel(reason: reason)
    }

    /// Loading a big model often triggers this. Stopping would not free any memory, so the
    /// reply carries on and the warning is only mentioned if it then fails.
    func noteMemoryWarning() {
        if isGenerating { memoryWarned = true }
    }

    func dismissError() {
        errorMessage = nil
        errorChat = nil
    }

    private func fail(_ message: String, in chatID: UUID) {
        errorMessage = message
        errorChat = chatID
    }

    func unloadModel() {
        stop()
        engine.unload()
    }

    private func selectedModel(for chatID: UUID) -> ModelFile? {
        guard let model = library.model(named: store.settings.modelFile) else {
            fail(EngineError.noModel.message, in: chatID)
            return nil
        }
        // A model bigger than most of the RAM gets the app killed by iOS, so refuse it up front.
        let ram = Int64(ProcessInfo.processInfo.physicalMemory)
        if model.size > ram / 10 * 7 {
            fail("\(model.id) (\(model.sizeText)) is too large for this iPhone's memory. Use a smaller quantization or model.", in: chatID)
            return nil
        }
        return model
    }

    private func generate(_ messageID: UUID, in chatID: UUID) {
        guard let model = selectedModel(for: chatID), let card = store.character(chatID) else {
            finish(messageID, in: chatID, token: nil)
            return
        }

        // History is everything before the reply being written.
        let history = Array(store.messages(for: chatID).prefix { $0.id != messageID })
        let request = PromptBuilder.request(character: card, persona: store.activePersona, messages: history)

        let settings = store.settings
        let sampling = SamplingParameters(
            temperature: Float(settings.temperature),
            topP: Float(settings.topP),
            repeatPenalty: Float(settings.repeatPenalty),
            maxContext: settings.contextSize(modelBytes: model.size),
            maxReply: settings.maxReply
        )

        let token = CancelToken()
        cancelToken = token
        activeChat = chatID
        activeMessage = messageID
        memoryWarned = false
        dismissError()

        let revision = store.sessionRevision(chatID)
        let stream = engine.generate(
            modelPath: model.url.path, prompt: request, session: store.session(for: chatID),
            summarize: settings.autoSummarize, sampling: sampling, cancel: token)
        Task {
            do {
                for try await event in stream {
                    switch event {
                    case .text(let piece):
                        store.update(messageID, in: chatID) { $0.text += piece }
                    case .session(let session):
                        // Not if the user changed the history in the meantime.
                        if store.sessionRevision(chatID) == revision {
                            store.saveSession(session, for: chatID)
                        }
                    case .notice(let notice):
                        fail(notice, in: chatID)
                    }
                }
            } catch {
                var message = error.localizedDescription
                if memoryWarned { message += "\niOS sent a memory warning during this reply." }
                fail(message, in: chatID)
            }
            finish(messageID, in: chatID, token: token)
        }
    }

    private func finish(_ messageID: UUID, in chatID: UUID, token: CancelToken?) {
        if let reason = token?.reason {
            fail("Generation was interrupted: \(reason).", in: chatID)
        }
        var removeMessage = false
        store.update(messageID, in: chatID) { message in
            let text = message.text.trimmed
            if !text.isEmpty {
                message.text = text
            } else if message.variants.count > 1 {
                // Nothing was generated: drop the empty alternative.
                message.variants.remove(at: message.selected)
                message.selected = message.variants.count - 1
            } else {
                removeMessage = true
            }
        }
        if removeMessage {
            store.deleteMessage(messageID, in: chatID)
        } else {
            store.saveChat(chatID)
        }
        activeChat = nil
        activeMessage = nil
        cancelToken = nil
    }
}

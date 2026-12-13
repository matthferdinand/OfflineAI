import Foundation
import Observation

/// Local JSON persistence. Everything stays inside the app's sandbox.
@MainActor
@Observable
final class AppStore {
    var characters: [CharacterCard] = []
    var personas: [Persona] = []
    var settings = AppSettings()
    /// Chats keyed by character id, loaded on first use.
    private(set) var chats: [UUID: [ChatMessage]] = [:]

    @ObservationIgnored private let root: URL
    /// Counts edits that made a chat's summary or trimming point outdated.
    @ObservationIgnored private var sessionRevisions: [UUID: Int] = [:]

    init() {
        root = URL.applicationSupportDirectory.appending(path: "OfflineAIChat", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: chatsFolder, withIntermediateDirectories: true)

        settings = load(AppSettings.self, from: "settings.json") ?? AppSettings()

        if let saved = load([CharacterCard].self, from: "characters.json") {
            characters = saved
        } else {
            characters = BuiltInCharacters.all
            saveCharacters()
        }

        personas = load([Persona].self, from: "personas.json") ?? []
        if personas.isEmpty {
            personas = [Persona(name: "Alex", pronouns: "they/them", bio: "")]
            savePersonas()
        }
    }

    var activePersona: Persona {
        personas.first { $0.id == settings.personaID } ?? personas.first ?? Persona()
    }

    func character(_ id: UUID) -> CharacterCard? {
        characters.first { $0.id == id }
    }

    // MARK: - Characters and personas

    func upsert(_ character: CharacterCard) {
        if let index = characters.firstIndex(where: { $0.id == character.id }) {
            characters[index] = character
        } else {
            characters.append(character)
        }
        saveCharacters()
    }

    func deleteCharacter(_ id: UUID) {
        characters.removeAll { $0.id == id }
        chats[id] = nil
        try? FileManager.default.removeItem(at: chatURL(id))
        removeSession(id)
        saveCharacters()
    }

    func addMemory(_ memory: String, to id: UUID) {
        let text = memory.trimmed
        guard !text.isEmpty,
              let index = characters.firstIndex(where: { $0.id == id }),
              !characters[index].coreMemories.contains(text)
        else { return }
        characters[index].coreMemories.append(text)
        saveCharacters()
    }

    /// Adds the starter characters back if they were deleted.
    func restoreStarterCharacters() {
        let names = Set(characters.map(\.name))
        characters.append(contentsOf: BuiltInCharacters.all.filter { !names.contains($0.name) })
        saveCharacters()
    }

    func upsert(_ persona: Persona) {
        if let index = personas.firstIndex(where: { $0.id == persona.id }) {
            personas[index] = persona
        } else {
            personas.append(persona)
        }
        savePersonas()
    }

    func deletePersona(_ id: UUID) {
        guard personas.count > 1 else { return }
        personas.removeAll { $0.id == id }
        savePersonas()
    }

    // MARK: - Chats

    func messages(for id: UUID) -> [ChatMessage] {
        chats[id] ?? []
    }

    /// Loads a chat from disk, or starts a new one with the character's greeting.
    func openChat(_ id: UUID) {
        guard chats[id] == nil else { return }
        if let saved = load([ChatMessage].self, from: "chats/\(id.uuidString).json") {
            chats[id] = saved
        } else {
            chats[id] = greetingMessages(for: id)
        }
    }

    func resetChat(_ id: UUID) {
        removeSession(id)
        chats[id] = greetingMessages(for: id)
        saveChat(id)
    }

    private func greetingMessages(for id: UUID) -> [ChatMessage] {
        guard let card = character(id), !card.greeting.trimmed.isEmpty else { return [] }
        let text = card.greeting
            .replacingOccurrences(of: "{{char}}", with: card.name)
            .replacingOccurrences(of: "{{user}}", with: activePersona.name)
        return [ChatMessage(role: .assistant, variants: [text])]
    }

    func append(_ message: ChatMessage, to id: UUID) {
        chats[id, default: []].append(message)
    }

    func update(_ messageID: UUID, in id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let index = chats[id]?.firstIndex(where: { $0.id == messageID }) else { return }
        change(&chats[id]![index])
    }

    /// An edit by the user (streaming uses `update`).
    func editMessage(_ messageID: UUID, in id: UUID, text: String) {
        historyWillChange(at: messageID, in: id, removing: false)
        update(messageID, in: id) { $0.text = text }
        saveChat(id)
    }

    func deleteMessage(_ messageID: UUID, in id: UUID) {
        historyWillChange(at: messageID, in: id, removing: true)
        chats[id]?.removeAll { $0.id == messageID }
        saveChat(id)
    }

    // MARK: - Chat session

    func session(for id: UUID) -> ChatSession {
        load(ChatSession.self, from: sessionName(id)) ?? ChatSession()
    }

    func saveSession(_ session: ChatSession, for id: UUID) {
        save(session, to: sessionName(id))
    }

    func sessionRevision(_ id: UUID) -> Int {
        sessionRevisions[id, default: 0]
    }

    private func sessionName(_ id: UUID) -> String { "chats/\(id.uuidString).session.json" }

    private func removeSession(_ id: UUID) {
        sessionRevisions[id, default: 0] += 1
        try? FileManager.default.removeItem(at: root.appending(path: sessionName(id)))
    }

    private func historyWillChange(at messageID: UUID, in id: UUID, removing: Bool) {
        let messages = chats[id] ?? []
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var state = self.session(for: id)
        let summarizedEnd = messages.firstIndex { $0.id == state.summarizedThroughID }

        if let summarizedEnd, index < summarizedEnd {
            // The summary describes the old text: rebuild it from the messages next time.
            state.rollingSummary = ""
            state.summarizedThroughID = nil
            state.firstKeptID = nil
        } else if removing {
            let next = messages.indices.contains(index + 1) ? messages[index + 1].id : nil
            if state.firstKeptID == messageID { state.firstKeptID = next }
            if state.summarizedThroughID == messageID { state.summarizedThroughID = next }
        } else {
            return
        }
        sessionRevisions[id, default: 0] += 1
        saveSession(state, for: id)
    }

    // MARK: - Disk

    private var chatsFolder: URL { root.appending(path: "chats", directoryHint: .isDirectory) }
    private func chatURL(_ id: UUID) -> URL { chatsFolder.appending(path: "\(id.uuidString).json") }

    func saveCharacters() { save(characters, to: "characters.json") }
    func savePersonas() { save(personas, to: "personas.json") }
    func saveSettings() { save(settings, to: "settings.json") }

    func saveChat(_ id: UUID) {
        guard let messages = chats[id] else { return }
        save(messages, to: "chats/\(id.uuidString).json")
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        do {
            let data = try JSONEncoder().encode(value)
            try data.write(to: root.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            print("Could not save \(name): \(error)")
        }
    }

    private func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = root.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            // Keep the unreadable file instead of silently overwriting the user's data.
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            print("Could not read \(name): \(error)")
            return nil
        }
    }
}

import Foundation

enum ChatLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case german = "de"

    var id: String { rawValue }
    var label: String { self == .english ? "English" : "Deutsch" }
}

/// A roleplay character. (Named `CharacterCard` because `Character` is a Swift type.)
struct CharacterCard: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var avatar: Data?
    var language = ChatLanguage.english
    var personality = ""
    var scenario = ""
    var greeting = ""
    var exampleDialogue = ""
    var systemPrompt = ""
    /// Facts that are always part of the prompt, however long the chat gets.
    var coreMemories: [String] = []

    enum CodingKeys: String, CodingKey {
        case id, name, avatar, language, personality, scenario, greeting, exampleDialogue, systemPrompt, coreMemories
    }
}

extension CharacterCard {
    // Characters saved before core memories existed have no such key and must still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        avatar = try values.decodeIfPresent(Data.self, forKey: .avatar)
        language = try values.decode(ChatLanguage.self, forKey: .language)
        personality = try values.decode(String.self, forKey: .personality)
        scenario = try values.decode(String.self, forKey: .scenario)
        greeting = try values.decode(String.self, forKey: .greeting)
        exampleDialogue = try values.decode(String.self, forKey: .exampleDialogue)
        systemPrompt = try values.decode(String.self, forKey: .systemPrompt)
        coreMemories = try values.decodeIfPresent([String].self, forKey: .coreMemories) ?? []
    }
}

struct Persona: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var pronouns = ""
    var bio = ""
}

struct ChatMessage: Identifiable, Codable, Hashable {
    enum Role: String, Codable {
        case user, assistant
    }

    var id = UUID()
    var role: Role
    /// Alternative replies; the user swipes between them. User messages have exactly one.
    var variants: [String]
    var selected = 0

    var text: String {
        get { variants.indices.contains(selected) ? variants[selected] : "" }
        set {
            if variants.indices.contains(selected) { variants[selected] = newValue }
        }
    }
}

struct AppSettings: Codable {
    var temperature = 0.8
    var topP = 0.95
    var repeatPenalty = 1.1
    var maxContext = 2048
    var maxReply = 400
    var personaID: UUID?
    var modelFile: String?
    var lockEnabled = false

    init() {}

    // Decode field by field so settings saved by an older version keep working.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        temperature = try values.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.8
        topP = try values.decodeIfPresent(Double.self, forKey: .topP) ?? 0.95
        repeatPenalty = try values.decodeIfPresent(Double.self, forKey: .repeatPenalty) ?? 1.1
        maxContext = try values.decodeIfPresent(Int.self, forKey: .maxContext) ?? 2048
        maxReply = try values.decodeIfPresent(Int.self, forKey: .maxReply) ?? 400
        personaID = try values.decodeIfPresent(UUID.self, forKey: .personaID)
        modelFile = try values.decodeIfPresent(String.self, forKey: .modelFile)
        lockEnabled = try values.decodeIfPresent(Bool.self, forKey: .lockEnabled) ?? false
    }
}

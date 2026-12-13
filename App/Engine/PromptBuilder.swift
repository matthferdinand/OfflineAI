import Foundation

struct PromptTurn: Sendable {
    enum Role: String, Sendable {
        case system, user, assistant
    }

    var role: Role
    var content: String
}

/// Everything needed to build a prompt. The engine decides how much history fits.
struct PromptRequest: Sendable {
    var system: String
    var examples: String
    var history: [PromptTurn]
    var sceneOpener: String
    var stopSequences: [String]

    /// Builds the turn list without the `dropping` oldest history messages.
    ///
    /// Several chat templates (Gemma, Mistral) require strictly alternating user/assistant
    /// turns starting with the user, so neighbours are merged and an opener is inserted.
    func turns(dropping: Int, includeExamples: Bool) -> [PromptTurn] {
        let systemText = includeExamples && !examples.isEmpty ? system + "\n\n" + examples : system
        var turns = [PromptTurn(role: .system, content: systemText)]
        let kept = history.dropFirst(dropping)

        if kept.first?.role != .user {
            turns.append(PromptTurn(role: .user, content: sceneOpener))
        }
        for turn in kept {
            if let last = turns.last, last.role == turn.role {
                turns[turns.count - 1].content += "\n\n" + turn.content
            } else {
                turns.append(turn)
            }
        }
        // Regenerating a greeting leaves only the opener, which is a valid request on its own.
        return turns
    }
}

enum PromptBuilder {
    static func request(character: CharacterCard, persona: Persona, messages: [ChatMessage]) -> PromptRequest {
        let german = character.language == .german
        let userName = persona.name.trimmed.isEmpty ? (german ? "Du" : "User") : persona.name.trimmed

        func fill(_ text: String) -> String {
            text.replacingOccurrences(of: "{{char}}", with: character.name)
                .replacingOccurrences(of: "{{user}}", with: userName)
                .trimmed
        }

        var sections: [String] = []

        let base = fill(character.systemPrompt)
        if base.isEmpty {
            sections.append(german
                ? "Du bist \(character.name) und führst ein Rollenspiel mit \(userName). Bleib in deiner Rolle, antworte natürlich auf Deutsch und setze Handlungen zwischen *Sternchen*. Sprich und handle nie für \(userName)."
                : "You are \(character.name) in a roleplay with \(userName). Stay in character, answer naturally and write actions between *asterisks*. Never speak or act for \(userName).")
        } else {
            sections.append(base)
        }

        func add(_ title: String, _ body: String) {
            let text = fill(body)
            if !text.isEmpty { sections.append("\(title):\n\(text)") }
        }

        add(german ? "Persönlichkeit von \(character.name)" : "\(character.name)'s personality", character.personality)
        add(german ? "Szenario" : "Scenario", character.scenario)

        // Part of the system prompt, which is never trimmed.
        let memories = character.coreMemories.map(fill).filter { !$0.isEmpty }
        add(german ? "Kernerinnerungen (immer wahr, vergiss sie nie)" : "Core memories (always true, never forget them)",
            memories.map { "- " + $0 }.joined(separator: "\n"))

        var about: [String] = ["Name: " + userName]
        if !persona.pronouns.trimmed.isEmpty {
            about.append((german ? "Pronomen: " : "Pronouns: ") + persona.pronouns.trimmed)
        }
        if !persona.bio.trimmed.isEmpty {
            about.append((german ? "Über die Person: " : "About them: ") + persona.bio.trimmed)
        }
        sections.append((german ? "Dein Gegenüber:\n" : "Who you are talking to:\n") + about.joined(separator: "\n"))

        let dialogue = fill(character.exampleDialogue)
        let examples = dialogue.isEmpty ? "" :
            (german ? "Beispiel für deinen Sprechstil (nicht wörtlich wiederholen):\n"
                    : "Example of how you talk (do not repeat it word for word):\n") + dialogue

        let history = messages.compactMap { message -> PromptTurn? in
            let text = message.text.trimmed
            guard !text.isEmpty else { return nil }
            return PromptTurn(role: message.role == .user ? .user : .assistant, content: text)
        }

        return PromptRequest(
            system: sections.joined(separator: "\n\n"),
            examples: examples,
            history: history,
            sceneOpener: german ? "(Die Szene beginnt.)" : "(The scene begins.)",
            stopSequences: [
                "\n\(userName):", "<|im_end|>", "<|im_start|>", "<|eot_id|>",
                "<|end_of_text|>", "<|end|>", "<end_of_turn>", "</s>", "[INST]"
            ]
        )
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

import Foundation

struct PromptTurn: Sendable {
    enum Role: String, Sendable {
        case system, user, assistant
    }

    var role: Role
    var content: String
    /// The chat message this came from, if any.
    var id: UUID?
}

/// Everything needed to build a prompt. The engine decides how much history fits.
struct PromptRequest: Sendable {
    /// Character card and core memories.
    var card: String
    /// Who the character is talking to.
    var persona: String
    var examples: String
    var history: [PromptTurn]
    var sceneOpener: String
    var stopSequences: [String]
    var userName: String
    var characterName: String
    var language: ChatLanguage

    /// Builds the turn list without the `dropping` oldest history messages.
    ///
    /// Several chat templates (Gemma, Mistral) require strictly alternating user/assistant
    /// turns starting with the user, so neighbours are merged and an opener is inserted.
    func turns(dropping: Int, includeExamples: Bool, summary: String) -> [PromptTurn] {
        var sections = [card]
        if !summary.isEmpty {
            let title = language == .german ? "Was bisher geschah" : "The story so far"
            sections.append("\(title):\n\(summary)")
        }
        sections.append(persona)
        if includeExamples && !examples.isEmpty { sections.append(examples) }

        var turns = [PromptTurn(role: .system, content: sections.joined(separator: "\n\n"))]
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

    func transcriptLine(_ turn: PromptTurn) -> String {
        "\(turn.role == .user ? userName : characterName): \(turn.content)"
    }

    /// The request that asks the model to update the story summary.
    func summaryTurns(previous: String, lines: [String]) -> [PromptTurn] {
        let german = language == .german
        let instructions = german
            ? "Du führst Notizen zu einem Rollenspiel zwischen \(userName) und \(characterName). Fasse die bisherige Zusammenfassung und die neuen Ereignisse in höchstens 150 Wörtern zusammen. Behalte Namen, Orte, Daten, Versprechen, Entscheidungen, Gefühle zueinander und offene Fragen. Schreib in der dritten Person, erfinde nichts und antworte nur mit der Zusammenfassung."
            : "You keep notes on a roleplay between \(userName) and \(characterName). Merge the previous summary and the new events into one summary of at most 150 words. Keep names, places, dates, promises, decisions, how they feel about each other and unresolved threads. Write in the third person, invent nothing, and reply with the summary only."

        var body = ""
        if !previous.isEmpty {
            body += (german ? "Bisherige Zusammenfassung:\n" : "Previous summary:\n") + previous + "\n\n"
        }
        body += (german ? "Neue Ereignisse:\n" : "New events:\n") + lines.joined(separator: "\n")
        body += german ? "\n\nNeue Zusammenfassung:" : "\n\nUpdated summary:"

        return [PromptTurn(role: .system, content: instructions), PromptTurn(role: .user, content: body)]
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

        let dialogue = fill(character.exampleDialogue)
        let examples = dialogue.isEmpty ? "" :
            (german ? "Beispiel für deinen Sprechstil (nicht wörtlich wiederholen):\n"
                    : "Example of how you talk (do not repeat it word for word):\n") + dialogue

        let history = messages.compactMap { message -> PromptTurn? in
            let text = message.text.trimmed
            guard !text.isEmpty else { return nil }
            return PromptTurn(role: message.role == .user ? .user : .assistant, content: text, id: message.id)
        }

        return PromptRequest(
            card: sections.joined(separator: "\n\n"),
            persona: (german ? "Dein Gegenüber:\n" : "Who you are talking to:\n") + about.joined(separator: "\n"),
            examples: examples,
            history: history,
            sceneOpener: german ? "(Die Szene beginnt.)" : "(The scene begins.)",
            stopSequences: [
                "\n\(userName):", "<|im_end|>", "<|im_start|>", "<|eot_id|>",
                "<|end_of_text|>", "<|end|>", "<end_of_turn>", "</s>", "[INST]"
            ],
            userName: userName,
            characterName: character.name,
            language: character.language
        )
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

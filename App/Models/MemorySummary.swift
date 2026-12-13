import Foundation

/// Turns a chat message into a short line for the core memories. It only picks out text (no
/// model call), and the user can rewrite it before saving.
enum MemorySummary {
    static func make(from message: String, speaker: String, limit: Int = 200) -> String {
        // Prefer what was said over *actions*.
        let parts = message.replacingOccurrences(of: "**", with: "*").components(separatedBy: "*")
        var spoken = parts.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element }.joined(separator: " ")
        if spoken.trimmed.isEmpty { spoken = parts.joined(separator: " ") }
        let flat = spoken.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        // Whole sentences up to the limit; a single long sentence is cut.
        var summary = ""
        flat.enumerateSubstrings(in: flat.startIndex..<flat.endIndex, options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            if summary.count + sentence.count > limit {
                stop = true
            } else {
                summary += sentence
            }
        }
        if summary.isEmpty {
            summary = flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
        }
        return "\(speaker): \(summary.trimmed)"
    }
}

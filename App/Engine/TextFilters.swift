import Foundation

/// Turns the raw bytes of model tokens into valid UTF-8 text. A single character such as
/// "ü", "ß" or an emoji can be split across two tokens, so incomplete tails are held back.
struct UTF8Accumulator {
    private var pending: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> String {
        pending.append(contentsOf: bytes)
        let complete = pending.count - incompleteTailLength()
        guard complete > 0 else { return "" }
        let text = String(decoding: pending[0..<complete], as: UTF8.self)
        pending.removeFirst(complete)
        return text
    }

    private func incompleteTailLength() -> Int {
        var back = 1
        while back <= min(4, pending.count) {
            let byte = pending[pending.count - back]
            if byte & 0b1100_0000 != 0b1000_0000 {
                // Found the lead byte of the last character.
                let expected: Int
                if byte & 0b1000_0000 == 0 { expected = 1 }
                else if byte & 0b1110_0000 == 0b1100_0000 { expected = 2 }
                else if byte & 0b1111_0000 == 0b1110_0000 { expected = 3 }
                else if byte & 0b1111_1000 == 0b1111_0000 { expected = 4 }
                else { expected = 1 }
                return back < expected ? back : 0
            }
            back += 1
        }
        return 0
    }
}

/// Cuts the reply at the first stop sequence (end-of-turn markers, or the model starting to
/// speak as the user) while still streaming everything that is safe to show.
struct StopSequenceFilter {
    let stops: [String]
    private var held = ""
    private(set) var didStop = false

    init(stops: [String]) {
        self.stops = stops.filter { !$0.isEmpty }
    }

    mutating func push(_ piece: String) -> String {
        guard !didStop else { return "" }
        held += piece

        var cut: String.Index?
        for stop in stops {
            if let range = held.range(of: stop, options: .literal),
               cut == nil || range.lowerBound < cut! {
                cut = range.lowerBound
            }
        }
        if let cut {
            didStop = true
            let out = String(held[..<cut])
            held = ""
            return out
        }

        // Hold back a tail that might be the beginning of a stop sequence.
        var keep = 0
        let scalars = held.unicodeScalars
        for stop in stops {
            let stopScalars = Array(stop.unicodeScalars)
            var length = min(stopScalars.count - 1, scalars.count)
            while length > keep {
                if scalars.suffix(length).elementsEqual(stopScalars.prefix(length)) {
                    keep = length
                    break
                }
                length -= 1
            }
        }
        let split = scalars.index(scalars.endIndex, offsetBy: -keep)
        let out = String(scalars[..<split])
        held = String(scalars[split...])
        return out
    }

    /// Releases held-back text once generation ends normally.
    mutating func flush() -> String {
        guard !didStop else { return "" }
        defer { held = "" }
        return held
    }
}

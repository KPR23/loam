import Foundation

/// The code friends connect with: eight characters, without the ones that are easy to mix up.
enum ConnectionCode {
    static let length = 8
    private static let alphabet = Set("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
    private static let confusing = Set("01IO")

    /// The code in what was typed or pasted. A whole message with a code in it counts too, so the
    /// invitation doesn't have to be trimmed by hand.
    static func parse(_ input: String) -> String {
        for token in input.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }) {
            let candidate = String(token.filter { $0 != "-" })
            if candidate.count == length, candidate.allSatisfy(alphabet.contains) { return candidate }
        }
        return String(input.uppercased().filter(alphabet.contains).prefix(length))
    }

    /// Whether the input has a character that no code uses because it looks like another one.
    static func hasConfusingCharacter(_ input: String) -> Bool {
        input.uppercased().contains(where: confusing.contains)
    }

    /// Two groups of four, easier to read out loud.
    static func grouped(_ code: String) -> String {
        guard code.count == length else { return code }
        return "\(code.prefix(length / 2))-\(code.suffix(length / 2))"
    }
}

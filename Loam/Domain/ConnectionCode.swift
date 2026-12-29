import Foundation

/// The code friends connect with: eight characters, without the ones that are easy to mix up.
enum ConnectionCode {
    static let length = 8
    private static let alphabet = Set("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
    private static let confusing = Set("01IO")

    /// The code in what was typed or pasted. A whole message with a code in it counts too, so the
    /// invitation doesn't have to be trimmed by hand.
    static func parse(_ input: String) -> String {
        let tokens = input.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map { token in String(token.filter { $0 != "-" }) }
        if let code = tokens.first(where: isCode) { return code }
        // Typed in lowercase, a code looks like any eight-letter word, so in a message only one with a digit counts.
        if tokens.count > 1, let code = tokens.first(where: { $0.contains(where: \.isNumber) && isCode($0.uppercased()) }) {
            return code.uppercased()
        }
        return String(input.uppercased().filter(alphabet.contains).prefix(length))
    }

    private static func isCode(_ token: String) -> Bool {
        token.count == length && token.allSatisfy(alphabet.contains)
    }

    /// Whether the input has a character that no code uses because it looks like another one.
    static func hasConfusingCharacter(_ input: String) -> Bool {
        input.uppercased().contains(where: confusing.contains)
    }

    /// Whether what was typed or pasted is this code, however it is written.
    static func matches(_ input: String, _ code: String?) -> Bool {
        code.map { parse(input) == parse($0) } ?? false
    }

    /// Two groups of four, easier to read out loud.
    static func grouped(_ code: String) -> String {
        guard code.count == length else { return code }
        return "\(code.prefix(length / 2))-\(code.suffix(length / 2))"
    }
}

import Foundation

public enum HashText {
    /// Removes all whitespace (spaces, tabs, newlines, etc.) from pasted text
    /// and returns the result only if it is exactly 64 hexadecimal characters.
    public static func normalizedClipboardHash(_ text: String) -> String? {
        let cleaned = String(text.filter { !$0.isWhitespace })
        let bytes = Array(cleaned.utf8)
        guard bytes.count == 64 else { return nil }
        for byte in bytes {
            let isDigit = byte >= 48 && byte <= 57       // 0-9
            let isUpper = byte >= 65 && byte <= 70       // A-F
            let isLower = byte >= 97 && byte <= 102      // a-f
            if !(isDigit || isUpper || isLower) { return nil }
        }
        return cleaned
    }

    /// Compares two hash characters ignoring ASCII/Unicode letter case.
    public static func charactersMatch(_ a: Character, _ b: Character) -> Bool {
        a.lowercased() == b.lowercased()
    }

    /// Compares two whole hashes ignoring case.
    public static func hashesMatch(_ a: String, _ b: String) -> Bool {
        a.lowercased() == b.lowercased()
    }
}

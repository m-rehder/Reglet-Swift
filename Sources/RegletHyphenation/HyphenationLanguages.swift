import Foundation
import RegletCore

/// The hyphenation patterns that ship with this package: the TeX patterns of the `hyph-utf8`
/// project for several languages, unmodified. Pass the result to the PDF write options
/// (`hyphenation`). The licences of the patterns are in `THIRD-PARTY-NOTICES.md` of the package.
public enum HyphenationLanguages {
    /// language key, least characters before and after a break.
    private static let languages: [(key: String, left: Int, right: Int)] = [
        ("de-1996", 2, 2), ("de-1901", 2, 2), ("de-CH-1901", 2, 2), ("en-US", 2, 3), ("en-GB", 2, 3),
        ("fr", 2, 2), ("es", 2, 2), ("it", 2, 2), ("nl", 2, 2), ("pt", 2, 3), ("pl", 2, 2),
        ("da", 2, 2), ("nb", 2, 2), ("sk", 2, 3), ("lt", 2, 2), ("et", 2, 3), ("uk", 2, 2), ("sl", 2, 2),
        ("el-monoton", 1, 1), ("be", 2, 2), ("sq", 2, 2), ("gl", 2, 2), ("bg", 2, 2), ("eu", 2, 2),
    ]

    /// Regional and short names that map to a language of the package.
    private static let aliases: [String: String] = [
        "de": "de-1996", "de-de": "de-1996", "de-at": "de-1996", "de-ch": "de-CH-1901",
        "en": "en-US", "fr-fr": "fr", "es-es": "es", "it-it": "it", "nl-nl": "nl",
        "pt-pt": "pt", "pt-br": "pt", "pl-pl": "pl", "da-dk": "da", "nb-no": "nb", "no": "nb",
        "sk-sk": "sk", "lt-lt": "lt", "et-ee": "et", "uk-ua": "uk", "sl-si": "sl", "el": "el-monoton",
        "el-gr": "el-monoton", "be-by": "be", "sq-al": "sq", "gl-es": "gl", "bg-bg": "bg", "eu-es": "eu",
    ]

    private static let cache = Cache()

    /// The language keys of the package, for example `de-1996` and `en-US`.
    public static var available: [String] { languages.map(\.key) }

    /// Whether patterns exist for the language. Case does not matter; `de`, `de-DE` and `en` name
    /// the usual variant of the language.
    public static func isAvailable(_ language: String) -> Bool { resolve(language) != nil }

    /// Loads the patterns of a language (parsed once, then shared).
    /// - Throws: `RegletError.invalidArgument` if the language is empty or not in the package.
    public static func load(_ language: String) throws -> HyphenationPatterns {
        guard !language.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw RegletError.invalidArgument("The language must not be empty.")
        }
        guard let key = resolve(language) else {
            throw RegletError.invalidArgument(
                "No hyphenation patterns for '\(language)'. Available: \(available.joined(separator: ", ")).")
        }
        return try cache.patterns(for: key)
    }

    private static func resolve(_ language: String) -> String? {
        let name = language.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-").lowercased()
        return languages.first { $0.key.lowercased() == name }?.key ?? aliases[name]
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var loaded: [String: HyphenationPatterns] = [:]

        func patterns(for key: String) throws -> HyphenationPatterns {
            lock.lock()
            defer { lock.unlock() }
            if let existing = loaded[key] { return existing }
            let entry = HyphenationLanguages.languages.first { $0.key == key }!
            let name = "hyph-\(key.lowercased()).pat"
            guard let url = Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Patterns"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw RegletError.write("The pattern resource '\(name).txt' is missing.")
            }
            let parsed = HyphenationPatterns.parse(text, leftMinimum: entry.left, rightMinimum: entry.right)
            loaded[key] = parsed
            return parsed
        }
    }
}

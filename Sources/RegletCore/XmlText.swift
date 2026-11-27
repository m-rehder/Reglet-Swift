/// Cleans text for XML 1.0. Allowed are #x9, #xA, #xD, #x20–#xD7FF and
/// #xE000–#xFFFD; other characters are replaced (U+FFFD) or rejected.
package enum XmlText {
    package static func isXml10Allowed(_ scalar: UInt32) -> Bool {
        (scalar == 0x9 || scalar == 0xA || scalar == 0xD)
            || (0x20...0xD7FF).contains(scalar)
            || (0xE000...0xFFFD).contains(scalar)
            || (0x10000...0x10FFFF).contains(scalar)
    }

    /// Cleans text for XML 1.0 according to the configured behavior
    /// (the counterpart of the .NET `XmlText.Clean`).
    package static func clean(_ text: String, _ behavior: InvalidXmlCharacterBehavior) throws -> String {
        try sanitize(text, behavior: behavior)
    }

    /// Sanitizes text according to the configured behavior.
    package static func sanitize(_ text: String, behavior: InvalidXmlCharacterBehavior) throws -> String {
        if behavior == .replace {
            var result = ""
            result.reserveCapacity(text.count)
            for unit in text.unicodeScalars {
                result.unicodeScalars.append(
                    isXml10Allowed(unit.value) ? unit : UnicodeScalar(0xFFFD)!
                )
            }
            return result
        }
        // .fail
        for unit in text.unicodeScalars where !isXml10Allowed(unit.value) {
            throw RegletError.invalidXmlCharacter(
                "Character U+\(String(unit.value, radix: 16, uppercase: true)) is not allowed in XML 1.0.")
        }
        return text
    }

    /// Escapes text for use inside an XML element body. Works on Unicode scalars:
    /// a `Character` would merge `&` with a following combining mark and leave it unescaped.
    package static func escapeElement(_ text: String) -> String {
        escape(text, quotes: false)
    }

    /// Escapes text for use inside a double-quoted XML attribute value.
    package static func escapeAttribute(_ text: String) -> String {
        escape(text, quotes: true)
    }

    /// Quotes a double-quoted XML attribute, escaping the value.
    package static func quoted(_ text: String) -> String {
        "\"\(escapeAttribute(text))\""
    }

    private static func escape(_ text: String, quotes: Bool) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"" where quotes: result += "&quot;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

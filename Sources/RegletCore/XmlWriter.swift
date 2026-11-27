// A small, namespace-aware streaming XML writer producing UTF-8 output that
// matches the shape of .NET's `XmlWriter` (no indentation, namespace
// declarations at the end of the start tag in reverse declaration order,
// self-closing empty elements). Used by the DOCX/ODT package writers.

/// Streams XML elements, attributes and text into a byte buffer.
package final class XmlWriter {
    private struct Declaration {
        let prefix: String
        let uri: String
    }

    private struct Frame {
        let prefix: String
        let localName: String
        var declarations: [Declaration] = []
        var previousBindings: [(prefix: String, previous: String?)] = []
    }

    private var output = ""
    /// In-scope namespace bindings (prefix → URI; the empty prefix is the
    /// default namespace). The `xml` prefix is implicitly bound.
    private var scope: [String: String] = ["xml": "http://www.w3.org/XML/1998/namespace"]
    private var frames: [Frame] = []
    /// The unclosed start tag of the current element (`<prefix:local attrs…`).
    private var pendingStart: String?
    /// Whether `bytes()` prepends the XML declaration. A fragment (used as a
    /// body inside a wrapper root) omits it, like .NET's
    /// `OmitXmlDeclaration = true`.
    private let includeDeclaration: Bool
    /// With `.replace`, every text and attribute value has its characters XML 1.0 forbids replaced
    /// with U+FFFD (names, field codes and languages reach the writer uncleaned). Otherwise
    /// `bytes()` rejects them.
    private let replacesInvalidCharacters: Bool

    package init(includeDeclaration: Bool = true, invalidCharacters: InvalidXmlCharacterBehavior? = nil) {
        self.includeDeclaration = includeDeclaration
        replacesInvalidCharacters = invalidCharacters == .replace
    }

    /// Starts an element in the given namespace (with the given prefix). An
    /// empty namespace means the name has no namespace of its own; an
    /// unprefixed name then inherits the in-scope default namespace, as .NET's
    /// `WriteStartElement(localName)` does.
    package func startElement(_ prefix: String, _ localName: String, _ namespace: String) {
        finalizeCurrentStart()
        frames.append(Frame(prefix: prefix, localName: localName))
        ensureNamespace(prefix: prefix, uri: namespace)
        pendingStart = "<" + qualified(prefix, localName)
    }

    /// Adds an attribute to the currently open start tag. Must be called before
    /// any child element or text. An empty namespace means an unprefixed
    /// (namespaceless) attribute.
    package func attribute(_ prefix: String, _ localName: String, _ namespace: String, _ value: String) {
        precondition(pendingStart != nil, "Attributes must be written directly after startElement.")
        if prefix == "xmlns" {
            // `WriteAttributeString("xmlns", "vt", null, uri)` is a namespace declaration for the
            // prefix `vt` in .NET; like there it is written in place, while the declarations a
            // name needs come at the end of the start tag.
            var frame = frames[frames.count - 1]
            if let pending = frame.declarations.firstIndex(where: { $0.prefix == localName }) {
                // The name of the element or an attribute already needs this prefix: write it here
                // instead of at the end, but never bind the prefix twice.
                guard frame.declarations[pending].uri == value else { return }
                frame.declarations.remove(at: pending)
            } else if scope[localName] != value {
                frame.previousBindings.append((prefix: localName, previous: scope[localName]))
                scope[localName] = value
            }
            frames[frames.count - 1] = frame
            pendingStart! += declarationText(Declaration(prefix: localName, uri: value))
            return
        }
        ensureNamespace(prefix: prefix, uri: namespace)
        pendingStart! += " " + qualified(prefix, localName) + "=\"" + escapeAttribute(value) + "\""
    }

    /// Writes an explicit namespace declaration (`xmlns="…"` or
    /// `xmlns:prefix="…"`) on the current element.
    package func namespaceDeclaration(_ prefix: String, _ uri: String) {
        precondition(pendingStart != nil, "A namespace declaration must follow startElement directly.")
        let previous = scope[prefix]
        scope[prefix] = uri
        frames[frames.count - 1].declarations.append(Declaration(prefix: prefix, uri: uri))
        frames[frames.count - 1].previousBindings.append((prefix: prefix, previous: previous))
    }

    /// Ends the current element.
    package func endElement() {
        precondition(!frames.isEmpty, "endElement without a matching startElement.")
        let frame = frames.removeLast()
        if pendingStart != nil {
            // No child element and no text: emit a self-closing element.
            var start = pendingStart!
            for declaration in frame.declarations.reversed() {
                start += declarationText(declaration)
            }
            output += start + " />"
            pendingStart = nil
        } else {
            output += "</" + qualified(frame.prefix, frame.localName) + ">"
        }
        for binding in frame.previousBindings.reversed() {
            if let previous = binding.previous {
                scope[binding.prefix] = previous
            } else {
                scope.removeValue(forKey: binding.prefix)
            }
        }
    }

    /// Writes escaped character data into the current element. An empty string
    /// still closes the start tag, so the element is not self-closing (matching
    /// .NET's `WriteString`).
    package func writeString(_ text: String) {
        finalizeCurrentStart()
        output += escapeText(text)
    }

    /// Writes a complete element with escaped text content. An empty string
    /// produces a self-closing element, matching .NET's `WriteElementString`.
    package func element(_ prefix: String, _ localName: String, _ namespace: String, _ value: String) {
        startElement(prefix, localName, namespace)
        if !value.isEmpty {
            writeString(value)
        }
        endElement()
    }

    /// Writes a complete element; a nil value produces a self-closing element,
    /// as .NET's `WriteElementString` with a null value does.
    package func element(_ prefix: String, _ localName: String, _ namespace: String, _ value: String?) {
        guard let value else {
            startElement(prefix, localName, namespace)
            endElement()
            return
        }
        element(prefix, localName, namespace, value)
    }

    /// The accumulated document as UTF-8 bytes including the XML declaration.
    ///
    /// As .NET's `XmlWriter`, this rejects characters XML 1.0 does not allow
    /// (the caller must run user text through `XmlText.clean` for the
    /// replace/fail behavior; anything left is a programming error and would
    /// otherwise produce malformed XML).
    /// - Throws: `RegletError.invalidXmlCharacter` if the output contains
    ///   a character XML 1.0 forbids.
    package func bytes() throws -> [UInt8] {
        for scalar in output.unicodeScalars where !XmlText.isXml10Allowed(scalar.value) {
            throw RegletError.invalidXmlCharacter(
                "Character U+\(String(scalar.value, radix: 16, uppercase: true)) is not allowed in XML 1.0.")
        }
        let prefix = includeDeclaration ? #"<?xml version="1.0" encoding="utf-8"?>"# : ""
        return Array((prefix + output).utf8)
    }

    // MARK: - Internals

    /// Closes the current element's start tag, emitting namespace declarations.
    private func finalizeCurrentStart() {
        guard let start = pendingStart, let frame = frames.last else { return }
        var tag = start
        for declaration in frame.declarations.reversed() {
            tag += declarationText(declaration)
        }
        output += tag + ">"
        pendingStart = nil
    }

    private func ensureNamespace(prefix: String, uri: String) {
        // A name with an empty namespace does not need (and must not get) a
        // declaration; an unprefixed name then inherits the in-scope default
        // namespace, exactly like .NET's `XmlWriter`.
        guard !uri.isEmpty, scope[prefix] != uri, !frames.isEmpty else { return }
        let previous = scope[prefix]
        scope[prefix] = uri
        frames[frames.count - 1].declarations.append(Declaration(prefix: prefix, uri: uri))
        frames[frames.count - 1].previousBindings.append((prefix: prefix, previous: previous))
    }

    /// An `xmlns`/`xmlns:prefix` declaration attribute.
    private func declarationText(_ declaration: Declaration) -> String {
        let name = declaration.prefix.isEmpty ? "xmlns" : "xmlns:" + declaration.prefix
        return " " + name + "=\"" + escapeAttribute(declaration.uri) + "\""
    }

    private func qualified(_ prefix: String, _ localName: String) -> String {
        prefix.isEmpty ? localName : prefix + ":" + localName
    }

    /// Escapes text for an element body: `&`, `<` and `>`. As .NET's
    /// `XmlWriter.WriteString`, a carriage return (and CRLF) is normalized to a
    /// line feed.
    private func escapeText(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&":
                result += "&amp;"
            case "<":
                result += "&lt;"
            case ">":
                result += "&gt;"
            case "\r":
                result.append("\n")
                previousWasCR = true
                continue
            case "\n":
                // A CRLF pair becomes a single LF (already emitted with the CR).
                if !previousWasCR { result.append("\n") }
            default:
                result.unicodeScalars.append(allowed(scalar))
            }
            previousWasCR = false
        }
        return result
    }

    private func allowed(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        replacesInvalidCharacters && !XmlText.isXml10Allowed(scalar.value) ? "\u{FFFD}" : scalar
    }

    /// Escapes text for a double-quoted attribute value: `&`, `<`, `>`, `"` and
    /// the whitespace characters tab/newline/carriage return.
    private func escapeAttribute(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\t": result += "&#x9;"
            case "\n": result += "&#xA;"
            case "\r": result += "&#xD;"
            default:
                result.unicodeScalars.append(allowed(scalar))
            }
        }
        return result
    }
}

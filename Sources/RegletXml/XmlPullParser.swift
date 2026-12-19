// A streaming, namespace-aware XML pull parser over a byte buffer.
//
// Scope for Reglet: the readers consume well-formed documents produced by
// Office applications. The parser supports elements, attributes, namespace
// declarations, text, character/entity references, comments, CDATA and the XML
// declaration. DOCTYPE is rejected (no DTD/entity processing, so no XXE),
// matching the .NET readers' `DtdProcessing.Prohibit`.

/// Parser options.
public struct XmlParserOptions: Sendable {
    /// Maximum element nesting depth (guards against stack exhaustion).
    public var maxDepth: Int
    /// Maximum number of attributes per element.
    public var maxAttributes: Int
    /// Namespace URIs read as other URIs (a declared URI → the one names resolve to).
    public var namespaceAliases: [String: String]

    public init(maxDepth: Int = 256, maxAttributes: Int = 4096, namespaceAliases: [String: String] = [:]) {
        self.maxDepth = maxDepth
        self.maxAttributes = maxAttributes
        self.namespaceAliases = namespaceAliases
    }

    public static let `default` = XmlParserOptions()
}

/// A pull parser over a UTF-8 byte buffer.
public final class XmlPullParser {
    private let bytes: [UInt8]
    private var offset = 0
    private let options: XmlParserOptions

    /// Resolved namespace bindings currently in scope (prefix → URI); the empty
    /// prefix holds the default namespace.
    private var namespaces: [String: String] = [:]
    private var depth = 0
    private var stack: [XmlElement] = []
    private var root: XmlElement?
    private var sawRoot = false

    public init(_ bytes: [UInt8], options: XmlParserOptions = .default) {
        self.bytes = bytes
        self.options = options
        // A UTF-8 byte order mark is allowed before the document (XML 1.0, appendix F); offsets stay file offsets.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { offset = 3 }
    }

    /// Parses a whole document into a tree and returns its root element.
    /// - Throws: `XmlError` if the document is not well-formed.
    public static func parse(_ bytes: [UInt8], options: XmlParserOptions = .default) throws -> XmlElement {
        try XmlPullParser(bytes, options: options).parseDocument()
    }

    /// Parses the whole document and returns its root element.
    public func parseDocument() throws -> XmlElement {
        while try nextElement() != nil {}
        guard let root else {
            throw XmlError("The document has no root element.", offset: offset)
        }
        return root
    }

    /// Advances to the next element start and returns it. Nested elements are
    /// returned as they are encountered; nil marks the end of the document.
    public func nextElement() throws -> XmlElement? {
        while let token = try nextToken() {
            if case let .elementStart(element) = token { return element }
        }
        return nil
    }

    private enum Token {
        case elementStart(XmlElement)
        case elementEnd
        case text
    }

    private func current() -> XmlElement? { stack.last }

    private func nextToken() throws -> Token? {
        while true {
            guard offset < bytes.count else {
                if depth != 0 {
                    throw XmlError("Unexpected end of document inside an element.", offset: offset)
                }
                return nil
            }
            let byte = bytes[offset]
            if byte == UInt8(ascii: "<") {
                if peek(1) == UInt8(ascii: "!") {
                    if matches("<!--") {
                        try readComment()
                        continue
                    }
                    if matches("<![CDATA[") {
                        try readCData()
                        continue
                    }
                    if matches("<!DOCTYPE") {
                        throw XmlError("DOCTYPE is not allowed.", offset: offset)
                    }
                    throw XmlError("Unsupported markup declaration.", offset: offset)
                }
                if peek(1) == UInt8(ascii: "?") {
                    try readProcessingInstruction()
                    continue
                }
                if peek(1) == UInt8(ascii: "/") {
                    return try readEndTag()
                }
                return .elementStart(try readStartTag())
            }

            // Text content. Outside the root only whitespace is allowed.
            if depth == 0 {
                if isXmlWhitespace(byte) {
                    offset += 1
                    continue
                }
                throw XmlError("Text outside the root element.", offset: offset)
            }
            let start = offset
            while offset < bytes.count && bytes[offset] != UInt8(ascii: "<") {
                offset += 1
            }
            appendText(try decodeText(Self.withLineFeeds(bytes[start..<offset])))
            return .text
        }
    }

    // MARK: - Comments, CDATA, processing instructions

    private func readComment() throws {
        offset += 4 // "<!--"
        guard let end = indexOf("-->") else {
            throw XmlError("Unterminated comment.", offset: offset)
        }
        // "--" must not occur inside a comment; indexOf stops at the first
        // "-->" so any earlier "--" is a violation.
        let content = bytes[offset..<end]
        if containsSequence(content, [UInt8(ascii: "-"), UInt8(ascii: "-")]) {
            throw XmlError("Invalid '--' inside a comment.", offset: offset)
        }
        offset = end + 3
    }

    private func readCData() throws {
        offset += 9 // "<![CDATA["
        guard let end = indexOf("]]>") else {
            throw XmlError("Unterminated CDATA section.", offset: offset)
        }
        appendText(String(decoding: Self.withLineFeeds(bytes[offset..<end]), as: UTF8.self))
        offset = end + 3
    }

    private func readProcessingInstruction() throws {
        offset += 2 // "<?"
        guard let end = indexOf("?>") else {
            throw XmlError("Unterminated processing instruction.", offset: offset)
        }
        offset = end + 2
    }

    // MARK: - Tags

    private func readStartTag() throws -> XmlElement {
        let tagStart = offset
        offset += 1 // '<'
        let qualified = try readName()
        var rawAttributes: [(String, String)] = []
        var declarations: [(String, String, Int)] = []

        while true {
            skipWhitespace()
            guard offset < bytes.count else {
                throw XmlError("Unterminated start tag.", offset: offset)
            }
            let byte = bytes[offset]
            if byte == UInt8(ascii: ">") {
                offset += 1
                return try finishStartTag(qualified, rawAttributes, declarations, selfClosing: false, at: tagStart)
            }
            if byte == UInt8(ascii: "/"), peek(1) == UInt8(ascii: ">") {
                offset += 2
                return try finishStartTag(qualified, rawAttributes, declarations, selfClosing: true, at: tagStart)
            }
            guard rawAttributes.count < options.maxAttributes else {
                throw XmlError("Too many attributes.", offset: offset)
            }
            let name = try readName()
            skipWhitespace()
            guard offset < bytes.count, bytes[offset] == UInt8(ascii: "=") else {
                throw XmlError("Expected '=' after attribute name.", offset: offset)
            }
            offset += 1
            skipWhitespace()
            let value = try readAttributeValue()
            if name == "xmlns" {
                declarations.append(("", value, rawAttributes.count))
            } else if name.hasPrefix("xmlns:") {
                declarations.append((String(name.dropFirst(6)), value, rawAttributes.count))
            } else {
                rawAttributes.append((name, value))
            }
        }
    }

    private func finishStartTag(
        _ qualified: String,
        _ rawAttributes: [(String, String)],
        _ declarations: [(String, String, Int)],
        selfClosing: Bool,
        at tagStart: Int
    ) throws -> XmlElement {
        guard !qualified.isEmpty else {
            throw XmlError("Empty element name.", offset: offset)
        }
        let savedNamespaces = namespaces
        var declaredHere = Set<String>()
        for (prefix, uri, _) in declarations {
            guard declaredHere.insert(prefix).inserted else {
                throw XmlError("Duplicate namespace declaration for '\(prefix)'.", offset: offset)
            }
            guard prefix != "xmlns" else {
                throw XmlError("The 'xmlns' prefix must not be declared.", offset: offset)
            }
            if prefix == "xml" {
                guard uri == Self.xmlNamespace else {
                    throw XmlError("The 'xml' prefix must be bound to the XML namespace.", offset: offset)
                }
            } else if prefix.isEmpty {
                guard uri != Self.xmlNamespace else {
                    throw XmlError("The default namespace must not be the XML namespace.", offset: offset)
                }
            }
            namespaces[prefix] = options.namespaceAliases[uri] ?? uri
        }

        let name = try resolveName(qualified)
        var attributes: [XmlAttribute] = []
        attributes.reserveCapacity(rawAttributes.count)
        var seenNames = Set<XmlName>()
        for (attributeName, value) in rawAttributes {
            // Per XML Namespaces, the default namespace does not apply to
            // attributes; an unprefixed attribute has no namespace.
            let resolved = try resolveName(attributeName, attribute: true)
            guard seenNames.insert(resolved).inserted else {
                throw XmlError("Duplicate attribute '\(attributeName)'.", offset: offset)
            }
            attributes.append(XmlAttribute(name: resolved, value: value))
        }

        let element = XmlElement(name: name, attributes: attributes, namespaces: namespaces)
        element.declarations = declarations.map { XmlNamespaceDeclaration(prefix: $0.0, uri: $0.1, position: $0.2) }
        element.sourceOffset = tagStart
        if let parent = current() {
            parent.children.append(.element(element))
        } else if sawRoot {
            throw XmlError("More than one root element.", offset: offset)
        } else {
            root = element
            sawRoot = true
        }

        if selfClosing {
            element.sourceEnd = offset
            namespaces = savedNamespaces
            return element
        }

        depth += 1
        guard depth <= options.maxDepth else {
            throw XmlError("Maximum element depth exceeded.", offset: offset)
        }
        stack.append(element)
        return element
    }

    private func readEndTag() throws -> Token {
        offset += 2 // "</"
        let qualified = try readName()
        skipWhitespace()
        guard offset < bytes.count, bytes[offset] == UInt8(ascii: ">") else {
            throw XmlError("Unterminated end tag.", offset: offset)
        }
        offset += 1
        guard let element = current() else {
            throw XmlError("Unexpected end tag '</\(qualified)>'.", offset: offset)
        }
        guard try resolveName(qualified) == element.name else {
            throw XmlError(
                "Mismatched end tag: expected '</\(element.name.qualifiedName)>'.", offset: offset)
        }
        element.sourceEnd = offset
        _ = stack.popLast()
        namespaces = current()?.namespaces ?? [:]
        depth -= 1
        return .elementEnd
    }

    private func readAttributeValue() throws -> String {
        guard offset < bytes.count else {
            throw XmlError("Missing attribute value.", offset: offset)
        }
        let quote = bytes[offset]
        guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") else {
            throw XmlError("Attribute value must be quoted.", offset: offset)
        }
        offset += 1
        var raw: [UInt8] = []
        while offset < bytes.count && bytes[offset] != quote {
            raw.append(bytes[offset])
            offset += 1
        }
        guard offset < bytes.count else {
            throw XmlError("Unterminated attribute value.", offset: offset)
        }
        offset += 1
        return try decodeText(raw)
    }

    // MARK: - Names

    private func readName() throws -> String {
        let start = offset
        guard offset < bytes.count, isNameStartByte(bytes[offset]) else {
            throw XmlError("Expected a name.", offset: offset)
        }
        offset += 1
        while offset < bytes.count, isNameByte(bytes[offset]) {
            offset += 1
        }
        return String(decoding: bytes[start..<offset], as: UTF8.self)
    }

    private func isNameStartByte(_ byte: UInt8) -> Bool {
        if (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) { return true }
        return byte == UInt8(ascii: "_") || byte == UInt8(ascii: ":") || byte >= 0x80
    }

    private func isNameByte(_ byte: UInt8) -> Bool {
        if isNameStartByte(byte) { return true }
        if byte >= 0x30 && byte <= 0x39 { return true }
        return byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
    }

    private func resolveName(_ qualified: String, attribute: Bool = false) throws -> XmlName {
        if let colon = qualified.firstIndex(of: ":") {
            let prefix = String(qualified[qualified.startIndex..<colon])
            let local = String(qualified[qualified.index(after: colon)...])
            guard !prefix.isEmpty, !local.isEmpty else {
                throw XmlError("Invalid qualified name '\(qualified)'.", offset: offset)
            }
            if prefix == "xml" {
                // The `xml` prefix is implicitly bound to the XML namespace.
                return XmlName(namespace: Self.xmlNamespace, localName: local, prefix: prefix)
            }
            guard prefix != "xmlns" else {
                throw XmlError("The 'xmlns' prefix is reserved.", offset: offset)
            }
            guard let uri = namespaces[prefix] else {
                throw XmlError("Undeclared namespace prefix '\(prefix)'.", offset: offset)
            }
            return XmlName(namespace: uri, localName: local, prefix: prefix)
        }
        // An unprefixed element inherits the default namespace; an unprefixed
        // attribute never does.
        let namespace = attribute ? "" : (namespaces[""] ?? "")
        return XmlName(namespace: namespace, localName: qualified)
    }

    /// The namespace implicitly bound to the `xml` prefix.
    static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    /// Appends text to the innermost open element.
    private func appendText(_ text: String) {
        guard !text.isEmpty, let element = current() else { return }
        element.children.append(.text(text))
    }

    // MARK: - Text and entities

    /// The text with the line ends of XML 1.0, 2.11: CR LF and a lone CR are one line feed ("&#13;" stays).
    private static func withLineFeeds(_ raw: ArraySlice<UInt8>) -> [UInt8] {
        guard raw.contains(0x0D) else { return Array(raw) }
        var result: [UInt8] = []
        result.reserveCapacity(raw.count)
        var afterReturn = false
        for byte in raw {
            if !(afterReturn && byte == 0x0A) { result.append(byte == 0x0D ? 0x0A : byte) }
            afterReturn = byte == 0x0D
        }
        return result
    }

    private func decodeText(_ raw: [UInt8]) throws -> String {
        guard raw.contains(UInt8(ascii: "&")) else {
            return String(decoding: raw, as: UTF8.self)
        }
        var result = ""
        result.reserveCapacity(raw.count)
        var index = 0
        while index < raw.count {
            if raw[index] == UInt8(ascii: "&") {
                guard let semicolon = raw[index...].firstIndex(of: UInt8(ascii: ";")) else {
                    throw XmlError("Unterminated entity reference.", offset: offset)
                }
                let entity = String(decoding: raw[(index + 1)..<semicolon], as: UTF8.self)
                result += try expand(entity)
                index = semicolon + 1
            } else {
                result.unicodeScalars.append(decodeScalar(raw, &index))
            }
        }
        return result
    }

    private func decodeScalar(_ raw: [UInt8], _ index: inout Int) -> Unicode.Scalar {
        let byte = raw[index]
        let length: Int
        if byte < 0x80 { length = 1 }
        else if byte >= 0xF0 { length = 4 }
        else if byte >= 0xE0 { length = 3 }
        else { length = 2 }
        let slice = Array(raw[index..<min(index + length, raw.count)])
        index += slice.count
        return String(decoding: slice, as: UTF8.self).unicodeScalars.first ?? "?"
    }

    private func expand(_ entity: String) throws -> String {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            break
        }
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            let hex = entity.dropFirst(2)
            guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else {
                throw XmlError("Invalid character reference '&#\(hex);'.", offset: offset)
            }
            return String(scalar)
        }
        if entity.hasPrefix("#") {
            let decimal = entity.dropFirst()
            guard let value = UInt32(decimal), let scalar = Unicode.Scalar(value) else {
                throw XmlError("Invalid character reference '&#\(decimal);'.", offset: offset)
            }
            return String(scalar)
        }
        throw XmlError("Unknown entity '&\(entity);'.", offset: offset)
    }

    // MARK: - Byte helpers

    private func peek(_ ahead: Int) -> UInt8? {
        let index = offset + ahead
        return index < bytes.count ? bytes[index] : nil
    }

    private func matches(_ literal: String) -> Bool {
        let literalBytes = Array(literal.utf8)
        guard offset + literalBytes.count <= bytes.count else { return false }
        return Array(bytes[offset..<(offset + literalBytes.count)]) == literalBytes
    }

    private func indexOf(_ literal: String) -> Int? {
        let literalBytes = Array(literal.utf8)
        guard !literalBytes.isEmpty, bytes.count >= literalBytes.count else { return nil }
        let limit = bytes.count - literalBytes.count
        var index = offset
        while index <= limit {
            if Array(bytes[index..<(index + literalBytes.count)]) == literalBytes {
                return index
            }
            index += 1
        }
        return nil
    }

    private func containsSequence(_ slice: ArraySlice<UInt8>, _ sequence: [UInt8]) -> Bool {
        let array = Array(slice)
        guard !sequence.isEmpty, array.count >= sequence.count else { return false }
        for start in 0...(array.count - sequence.count) {
            if Array(array[start..<(start + sequence.count)]) == sequence { return true }
        }
        return false
    }

    private func skipWhitespace() {
        while offset < bytes.count && isXmlWhitespace(bytes[offset]) {
            offset += 1
        }
    }
}

/// Whether a byte is one of the XML whitespace characters.
public func isXmlWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
}

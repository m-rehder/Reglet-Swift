import Foundation

/// A datatype of a RELAX NG or XML Schema: the built-in `string` and `token`, and the XML Schema datatypes the
/// schemas use, with the facets `pattern`, `length`, `minLength`, `maxLength` and the numeric bounds.
/// shortcut: ID uniqueness and IDREF targets are not checked (RELAX NG DTD compatibility); add it when needed.
final class Datatype {
    static let xsdLibrary = "http://www.w3.org/2001/XMLSchema-datatypes"

    private let type: String
    private let parameters: [(name: String, value: String)]
    private let patterns: [NSRegularExpression]
    private let check: ((String) -> Bool)?
    /// A key equal for equal datatypes (type and parameters).
    let key: String

    /// A datatype that a closure checks (an XML Schema simple type built from several restrictions).
    init(key: String, check: @escaping (String) -> Bool) {
        type = "custom"
        parameters = []
        patterns = []
        self.check = check
        self.key = key
    }

    private init(_ library: String, _ type: String, _ parameters: [(name: String, value: String)]) throws {
        self.type = library == Self.xsdLibrary ? type : type == "string" ? "builtin-string" : "builtin-token"
        self.parameters = parameters
        patterns = try parameters.filter { $0.name == "pattern" }.map { try Self.pattern($0.value) }
        check = nil
        key = self.type + "|" + parameters.map { "\($0.name)=\($0.value)" }.joined(separator: "|")
    }

    /// - Throws: `ValidatorSchemaError` when the library or type is not supported.
    static func create(_ library: String, _ type: String, _ parameters: [(name: String, value: String)]) throws -> Datatype {
        guard library == "" || library == xsdLibrary, library != "" || type == "string" || type == "token" else {
            throw ValidatorSchemaError("The datatype \(library)#\(type) is not supported.")
        }
        let datatype = try Datatype(library, type, parameters)
        _ = try datatype.lexical("") // rejects an unknown XML Schema type at load time
        return datatype
    }

    /// Whether the value is in the lexical space (and within the facets).
    func allows(_ value: String) -> Bool {
        if let check { return check(value) }
        let text = type == "string" || type == "builtin-string" ? value : Self.collapse(value)
        guard (try? lexical(text)) == true else { return false }
        let range = NSRange(text.startIndex..., in: text)
        for regex in patterns where regex.firstMatch(in: text, range: range) == nil { return false }
        // The length facets count octets for the binary types, characters for the others (XML Schema 2, 4.3.1).
        let length: Int
        switch type {
        case "hexBinary": length = text.count / 2
        case "base64Binary": length = Data(base64Encoded: text.filter { !$0.isWhitespace })?.count ?? 0
        default: length = text.count
        }
        for (name, parameter) in parameters {
            let ok: Bool
            switch name {
            case "length": ok = length == Self.int(parameter)
            case "minLength": ok = length >= Self.int(parameter)
            case "maxLength": ok = length <= Self.int(parameter)
            case "minInclusive": ok = Self.number(text) >= Self.number(parameter)
            case "maxInclusive": ok = Self.number(text) <= Self.number(parameter)
            case "minExclusive": ok = Self.number(text) > Self.number(parameter)
            case "maxExclusive": ok = Self.number(text) < Self.number(parameter)
            default: ok = true
            }
            if !ok { return false }
        }
        return true
    }

    /// Whether a value equals the schema's value, compared in this datatype's value space.
    func equal(_ schemaValue: String, _ value: String) -> Bool {
        switch type {
        case "string", "builtin-string": return schemaValue == value
        case "double", "decimal", "integer", "nonNegativeInteger", "positiveInteger", "int", "unsignedInt", "long", "unsignedLong",
             "short", "unsignedShort", "byte", "unsignedByte", "float":
            return allows(value) && Self.number(Self.collapse(value)) == Self.number(Self.collapse(schemaValue))
        default: return Self.collapse(schemaValue) == Self.collapse(value)
        }
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func compile(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let ncName = compile(#"^[\p{L}_][\p{L}\p{Nd}\p{Mn}\p{Mc}\p{Pc}\p{Lm}._\-·]*$"#)
    private static let language = compile("^[a-zA-Z]{1,8}(-[a-zA-Z0-9]{1,8})*$")
    private static let integer = compile("^[+-]?[0-9]+$")
    private static let decimal = compile(#"^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)$"#)
    private static let date = compile("^-?[0-9]{4,}-[0-9]{2}-[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})?$")
    private static let time = compile(#"^[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})?$"#)
    private static let dateTime = compile(#"^-?[0-9]{4,}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})?$"#)
    private static let duration = compile(#"^-?P(?=[0-9T])([0-9]+Y)?([0-9]+M)?([0-9]+D)?(T(?=[0-9])([0-9]+H)?([0-9]+M)?([0-9]+(\.[0-9]+)?S)?)?$"#)
    private static let gYear = compile("^-?[0-9]{4,}(Z|[+-][0-9]{2}:[0-9]{2})?$")
    private static let gYearMonth = compile("^-?[0-9]{4,}-[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})?$")

    /// The integer types of XML Schema and their bounds.
    private static let integerBounds: [String: ClosedRange<Double>] = [
        "long": Double(Int64.min)...Double(Int64.max), "int": -2_147_483_648...2_147_483_647,
        "short": -32_768...32_767, "byte": -128...127, "unsignedLong": 0...Double(UInt64.max),
        "unsignedInt": 0...4_294_967_295, "unsignedShort": 0...65_535, "unsignedByte": 0...255,
    ]

    private func lexical(_ text: String) throws -> Bool {
        switch type {
        case "string", "builtin-string", "builtin-token", "token", "anyURI", "normalizedString", "anySimpleType", "custom": return true
        case "NCName", "ID", "IDREF": return Self.matches(Self.ncName, text)
        case "IDREFS": return !text.isEmpty && text.split(separator: " ").allSatisfy { Self.matches(Self.ncName, String($0)) }
        case "QName":
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            return (parts.count == 1 || parts.count == 2) && parts.allSatisfy { Self.matches(Self.ncName, String($0)) }
        case "language": return Self.matches(Self.language, text)
        case "integer": return Self.matches(Self.integer, text)
        case "nonNegativeInteger": return Self.matches(Self.integer, text) && Self.number(text) >= 0
        case "positiveInteger": return Self.matches(Self.integer, text) && Self.number(text) > 0
        case let bounded where Self.integerBounds[bounded] != nil:
            return Self.matches(Self.integer, text) && Self.integerBounds[bounded]!.contains(Self.number(text))
        case "decimal": return Self.matches(Self.decimal, text)
        case "double", "float":
            // Swift also reads "inf", "nan" and hex floats, which XML Schema does not know.
            return text == "INF" || text == "-INF" || text == "NaN"
                || (Double(text) != nil && text.allSatisfy { "0123456789+-.eE".contains($0) })
        case "boolean": return ["true", "false", "1", "0"].contains(text)
        case "date": return Self.matches(Self.date, text)
        case "time": return Self.matches(Self.time, text)
        case "dateTime": return Self.matches(Self.dateTime, text)
        case "duration": return Self.matches(Self.duration, text)
        case "gYear": return Self.matches(Self.gYear, text)
        case "gYearMonth": return Self.matches(Self.gYearMonth, text)
        case "base64Binary":
            let compact = text.filter { !$0.isWhitespace }
            return compact.count % 4 == 0 && Data(base64Encoded: compact) != nil
        case "hexBinary": return text.count % 2 == 0 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
        default: throw ValidatorSchemaError("The XML Schema datatype \(type) is not supported.")
        }
    }

    private static func number(_ text: String) -> Double {
        switch text {
        case "INF": return .infinity
        case "-INF": return -.infinity
        default: return Double(text) ?? .nan
        }
    }

    private static func int(_ text: String) -> Int { Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }

    static func collapse(_ value: String) -> String {
        value.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }).joined(separator: " ")
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]

    /// An XML Schema regular expression as an ICU one: the whole value must match, `^` and `$` are literals,
    /// `\i`/`\c` (XML name start and name characters) become classes, class subtraction `-[` becomes `--[`
    /// and block escapes `\p{IsX}` become `\p{Block=X}`.
    /// shortcut: ICU has no match time limit (.NET uses one second); the patterns come from the embedded
    /// schemas and do not backtrack badly, add a length cap before matching foreign patterns.
    static func pattern(_ expression: String) throws -> NSRegularExpression {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cache[expression] { return cached }
        let nameStart = "_:A-Za-z\u{C0}-\u{D6}\u{D8}-\u{F6}\u{F8}-\u{2FF}\u{370}-\u{37D}\u{37F}-\u{1FFF}\u{200C}-\u{200D}\u{2070}-\u{218F}\u{2C00}-\u{2FEF}\u{3001}-\u{D7FF}\u{F900}-\u{FDCF}\u{FDF0}-\u{FFFD}"
        let nameChar = nameStart + "\\-.0-9\u{B7}\u{300}-\u{36F}\u{203F}-\u{2040}"
        var result = "^(?:"
        var inClass = 0
        let characters = Array(expression)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\" && index + 1 < characters.count {
                index += 1
                switch characters[index] {
                case "i": result += inClass > 0 ? nameStart : "[" + nameStart + "]"
                case "I":
                    guard inClass == 0 else { throw ValidatorSchemaError(#"\I inside a class is not supported."#) }
                    result += "[^" + nameStart + "]"
                case "c": result += inClass > 0 ? nameChar : "[" + nameChar + "]"
                case "C":
                    guard inClass == 0 else { throw ValidatorSchemaError(#"\C inside a class is not supported."#) }
                    result += "[^" + nameChar + "]"
                case let letter where (letter == "p" || letter == "P") && index + 3 < characters.count
                    && characters[index + 1] == "{" && characters[index + 2] == "I" && characters[index + 3] == "s":
                    // XML Schema's block escape \p{IsBasicLatin} is ICU's \p{Block=BasicLatin} (names match loosely).
                    result += "\\" + String(characters[index]) + "{Block="
                    index += 3
                default: result += "\\" + String(characters[index])
                }
                index += 1
                continue
            }
            if character == "[" {
                inClass += 1
            } else if character == "]" && inClass > 0 {
                inClass -= 1
            } else if inClass > 0 && character == "-" && index + 1 < characters.count && characters[index + 1] == "[" {
                result += "--"
                index += 1
                continue
            } else if inClass == 0 && (character == "^" || character == "$") {
                result += "\\"
            }
            result.append(character)
            index += 1
        }
        result += ")$"
        guard let regex = try? NSRegularExpression(pattern: result) else {
            throw ValidatorSchemaError("The pattern '\(expression)' cannot be compiled.")
        }
        cache[expression] = regex
        return regex
    }
}

/// A schema construct the validator does not support (a fault of the embedded schemas, not of a document).
struct ValidatorSchemaError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

import Foundation
import RegletCore
import RegletXml

/// Flat OPC (ADR-0053 phase 2): a DOCX package as one XML file, as Word saves a "Word XML Document" (`.xml`). Each
/// part is a `pkg:part` with its name and content type, XML parts inline (`pkg:xmlData`), the others in Base64
/// (`pkg:binaryData`). The conversion keeps every part as it is, without going through the model.
public enum DocxFlatOpc {
    private static let pkg = "http://schemas.microsoft.com/office/2006/xmlPackage"
    private static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let contentTypesPart = "[Content_Types].xml"
    private static let maxParts = 10_000
    private static let declaration = Array("<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\"?>".utf8)

    /// Converts a Flat OPC file into a DOCX package.
    /// - Throws: `RegletError.validation` if the XML is not a Flat OPC package or exceeds a limit.
    public static func toDocx(_ flat: [UInt8]) throws -> [UInt8] {
        try toPackage(flat)
    }

    /// Converts a DOCX package (not encrypted) into a Flat OPC file (UTF-8).
    /// - Throws: `RegletError.validation` if the package is damaged.
    public static func fromDocx(_ docx: [UInt8]) throws -> [UInt8] {
        try fromPackage(docx)
    }

    /// Whether the bytes are XML rather than a ZIP package or compound file (a Flat OPC candidate).
    static func isXml(_ bytes: [UInt8]) -> Bool {
        // UTF-16 with a byte order mark.
        if bytes.count >= 4,
           (bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == UInt8(ascii: "<") && bytes[3] == 0)
            || (bytes[0] == 0xFE && bytes[1] == 0xFF && bytes[2] == 0 && bytes[3] == UInt8(ascii: "<")) {
            return true
        }
        var start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        while start < bytes.count, [0x20, 0x09, 0x0D, 0x0A].contains(bytes[start]) { start += 1 }
        return start < bytes.count && bytes[start] == UInt8(ascii: "<")
    }

    static func toPackage(_ input: [UInt8]) throws -> [UInt8] {
        // Base64 makes the parts a third larger than the decoded limit allows; beyond that (plus room for the markup)
        // the file is refused before it is parsed, which takes several times its size in memory.
        guard input.count <= ReaderGuard.maxDecodedBytes / 3 * 4 + 32 * 1024 * 1024 else {
            throw RegletError.validation("The Flat OPC file exceeds the size limit.")
        }
        return try ReaderGuard.run("Flat OPC") {
            // The parser reads UTF-8; a UTF-16 file is re-encoded first, so the offsets below are into these bytes.
            var flat = input
            if flat.starts(with: [0xFF, 0xFE]) {
                flat = Array(String(decoding: utf16Units(flat.dropFirst(2), bigEndian: false), as: UTF16.self).utf8)
            } else if flat.starts(with: [0xFE, 0xFF]) {
                flat = Array(String(decoding: utf16Units(flat.dropFirst(2), bigEndian: true), as: UTF16.self).utf8)
            } else if let encoding = declaredEncoding(flat), !isUtf8Name(encoding) {
                // The parts are cut out byte for byte: another 8-bit encoding cannot be carried into UTF-8 parts.
                throw RegletError.validation("The Flat OPC file is in the encoding '\(encoding)'; UTF-8 and UTF-16 are read.")
            }
            // Re-encoded UTF-16 may be larger (CJK); invalid UTF-8 would make byte offsets and names disagree.
            guard flat.count <= ReaderGuard.maxDecodedBytes / 3 * 4 + 32 * 1024 * 1024 else {
                throw RegletError.validation("The Flat OPC file exceeds the size limit.")
            }
            guard isValidUtf8(flat) else {
                throw RegletError.validation("The Flat OPC file is not valid UTF-8.")
            }
            let root = try XmlPullParser.parse(flat)
            guard root.name.namespace == pkg, root.name.localName == "package" else {
                throw RegletError.validation("The XML is not a Flat OPC package (pkg:package).")
            }

            var parts: [(name: String, contentType: String, data: [UInt8])] = []
            var names = Set<String>()
            var total = 0
            for part in root.elements(pkg, "part") {
                guard parts.count < maxParts else {
                    throw RegletError.validation("The Flat OPC package has too many parts.")
                }
                let name = part.attribute(pkg, "name") ?? ""
                let contentType = part.attribute(pkg, "contentType") ?? ""
                guard isPartName(name), !contentType.isEmpty, names.insert(name.lowercased()).inserted else {
                    throw RegletError.validation(
                        "The Flat OPC part '\(name)' has no valid name or content type, or comes twice.")
                }
                let data: [UInt8]
                if let xmlData = part.firstElement(pkg, "xmlData") {
                    let elements = xmlData.elements
                    guard elements.count == 1 else {
                        throw RegletError.validation("The Flat OPC part '\(name)' must hold one XML element.")
                    }
                    data = declaration + withAncestorNamespaces(elements[0], ancestors: [xmlData, part, root], in: flat)
                } else if let binaryData = part.firstElement(pkg, "binaryData") {
                    // Whitespace by scalar: "\r\n" is one Character, so a Character filter would miss a lone "\n".
                    var base64 = String.UnicodeScalarView()
                    base64.append(contentsOf: binaryData.text.unicodeScalars.filter { !" \t\r\n".unicodeScalars.contains($0) })
                    guard let decoded = Data(base64Encoded: String(base64)) else {
                        throw RegletError.validation("The Flat OPC part '\(name)' has invalid Base64 data.")
                    }
                    data = [UInt8](decoded)
                } else {
                    throw RegletError.validation("The Flat OPC part '\(name)' has no data.")
                }
                total += data.count
                try ReaderGuard.checkDecodedLength(total, "Flat OPC")
                parts.append((name, contentType, data))
            }

            var types = "<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\"?><Types xmlns=\"\(contentTypes)\">"
            for part in parts {
                types += "<Override PartName=\"\(XmlText.escapeAttribute(part.name))\" ContentType=\"\(XmlText.escapeAttribute(part.contentType))\" />"
            }
            types += "</Types>"
            let zip = ZipWriter()
            try zip.add(contentTypesPart, Array(types.utf8))
            for part in parts {
                try zip.add(String(part.name.dropFirst()), part.data)
            }
            return zip.finalize()
        }
    }

    static func fromPackage(_ package: [UInt8]) throws -> [UInt8] {
        try ReaderGuard.run("DOCX") {
            let zip = try ZipReader(package)
            var parts: [(name: String, data: [UInt8])] = []
            var remaining = ReaderGuard.maxDecodedBytes
            for entry in zip.allEntries {
                let data = try ReaderGuard.readBoundedBytes(zip, entry, limit: remaining)
                remaining -= data.count
                parts.append((entry.name, data))
            }
            guard let typesBytes = parts.first(where: { $0.name == contentTypesPart })?.data else {
                throw RegletError.validation("The DOCX package has no [Content_Types].xml.")
            }

            // The first entry of a key counts, as a duplicate does not stop the reader either.
            let types = try XmlPullParser.parse(typesBytes)
            var defaults: [String: String] = [:]
            var overrides: [String: String] = [:]
            for element in types.elements(contentTypes, "Default") {
                let key = (element.attribute("", "Extension") ?? "").lowercased()
                if defaults[key] == nil { defaults[key] = element.attribute("", "ContentType") ?? "" }
            }
            for element in types.elements(contentTypes, "Override") {
                let key = (element.attribute("", "PartName") ?? "").lowercased()
                if overrides[key] == nil { overrides[key] = element.attribute("", "ContentType") ?? "" }
            }

            var output = declaration + Array("<?mso-application progid=\"Word.Document\"?><pkg:package xmlns:pkg=\"\(pkg)\">".utf8)
            // Relationships first, as Word writes them; then the parts in package order.
            let ordered = parts.filter { $0.name.hasSuffix(".rels") } + parts.filter { !$0.name.hasSuffix(".rels") }
            for (entry, data) in ordered {
                guard !entry.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
                    throw RegletError.validation("The DOCX package has a part name with a control character.")
                }
                // A signature covers the part bytes, which Flat OPC does not keep: it is left out with its origin.
                if entry == contentTypesPart || entry.hasSuffix("/") || entry.lowercased().hasPrefix("_xmlsignatures/") {
                    continue
                }
                let name = "/" + entry
                // The text after the last dot of the file name, as .NET's Path.GetExtension (".rels" counts).
                let fileName = entry.split(separator: "/").last.map(String.init) ?? entry
                let fileExtension = fileName.lastIndex(of: ".").map { String(fileName[fileName.index(after: $0)...]).lowercased() } ?? ""
                let contentType = overrides[name.lowercased()] ?? defaults[fileExtension] ?? "application/octet-stream"
                output += Array("<pkg:part pkg:name=\"\(XmlText.escapeAttribute(name))\" pkg:contentType=\"\(XmlText.escapeAttribute(contentType))\"".utf8)
                // XML parts inline (not images such as SVG, which Word keeps as bytes); a part that does not parse stays bytes.
                let lowered = contentType.lowercased()
                // Only UTF-8 parts go inline: their bytes are copied into the UTF-8 file as they are.
                if lowered.hasSuffix("xml"), !lowered.hasPrefix("image/"), isValidUtf8(data),
                   declaredEncoding(data).map(isUtf8Name) ?? true, let root = try? XmlPullParser.parse(data) {
                    var element = Array(data[root.sourceOffset..<root.sourceEnd])
                    if entry == "_rels/.rels" {
                        // Cut the signature origin relationships out of the part's own bytes, last first.
                        for relationship in root.elements.reversed()
                        where (relationship.attribute("", "Type") ?? "").hasSuffix("/digital-signature/origin") {
                            element.removeSubrange((relationship.sourceOffset - root.sourceOffset)..<(relationship.sourceEnd - root.sourceOffset))
                        }
                    }
                    output += Array("><pkg:xmlData>".utf8) + element + Array("</pkg:xmlData></pkg:part>".utf8)
                } else {
                    let base64 = Data(data).base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
                    output += Array(" pkg:compression=\"store\"><pkg:binaryData>\(base64)</pkg:binaryData></pkg:part>".utf8)
                }
            }
            output += Array("</pkg:package>".utf8)
            return output
        }
    }

    /// The part's root element as it was written, with the namespace declarations of its ancestors (pkg:package,
    /// pkg:part, pkg:xmlData) it does not declare itself, so prefixes keep their names: mc:Ignorable lists prefixes.
    private static func withAncestorNamespaces(_ element: XmlElement, ancestors: [XmlElement], in flat: [UInt8]) -> [UInt8] {
        var bytes = Array(flat[element.sourceOffset..<element.sourceEnd])
        var declared = Set(element.declarations.map(\.prefix))
        var added = ""
        // The pkg declaration only where the part itself uses its prefix.
        let used = Set(element.descendantsAndSelf().flatMap { [$0.name.prefix] + $0.attributes.map(\.name.prefix) })
        for ancestor in ancestors {
            for declaration in ancestor.declarations
            where (declaration.uri != pkg || (!declaration.prefix.isEmpty && used.contains(declaration.prefix)))
                && declared.insert(declaration.prefix).inserted {
                let attribute = declaration.prefix.isEmpty ? "xmlns" : "xmlns:" + declaration.prefix
                added += " \(attribute)=\"\(XmlText.escapeAttribute(declaration.uri))\""
            }
        }
        if !added.isEmpty {
            // After the element name as written (found in the bytes, not from the decoded name).
            var at = 1
            while at < bytes.count, ![0x20, 0x09, 0x0D, 0x0A, UInt8(ascii: "/"), UInt8(ascii: ">")].contains(bytes[at]) { at += 1 }
            bytes.insert(contentsOf: Array(added.utf8), at: at)
        }
        return bytes
    }

    /// Whether the bytes are well-formed UTF-8 (decoded without allocating).
    static func isValidUtf8(_ bytes: [UInt8]) -> Bool {
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }

    /// The `encoding` of an XML declaration at the start (after a UTF-8 byte order mark); nil without one.
    static func declaredEncoding(_ bytes: [UInt8]) -> String? {
        let start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        guard bytes.count > start + 5, Array(bytes[start..<(start + 5)]) == Array("<?xml".utf8) else { return nil }
        guard let end = bytes[start...].firstIndex(of: UInt8(ascii: ">")) else { return nil }
        let head = String(decoding: bytes[start..<end], as: UTF8.self)
        guard let range = head.range(of: "encoding") else { return nil }
        let value = head[range.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\"" || $0 == "'" }
        return String(value.prefix { $0 != "\"" && $0 != "'" && $0 != " " && $0 != "?" })
    }

    private static func isUtf8Name(_ encoding: String) -> Bool {
        ["utf-8", "utf8"].contains(encoding.lowercased())
    }

    /// A part name as OPC allows it: absolute, no empty or dot segments, no backslash.
    private static func isPartName(_ name: String) -> Bool {
        // No drive (a colon): a ZIP entry such as "C:/x" is refused by the package checks too.
        guard name.count > 1, name.count < 1024, name.hasPrefix("/"), !name.hasSuffix("/"), !name.contains("\\"), !name.contains(":"),
              name.caseInsensitiveCompare("/" + contentTypesPart) != .orderedSame else { return false }
        return name.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func utf16Units(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = bytes.startIndex
        while index + 1 < bytes.endIndex {
            let first = UInt16(bytes[index]), second = UInt16(bytes[index + 1])
            units.append(bigEndian ? first << 8 | second : second << 8 | first)
            index += 2
        }
        return units
    }
}

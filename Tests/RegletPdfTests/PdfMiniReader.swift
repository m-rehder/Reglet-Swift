import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// A minimal, scan-based PDF reader for the encryption checks. The full reader is
/// Meilenstein E; this helper only resolves the object graph far enough to read an
/// encrypted document's text. It mirrors the relevant `PdfFile` behaviour: scan
/// for `N G obj` headers (last definition wins), decrypt strings and streams with
/// the standard security handler.
struct MiniPdf {
    private let data: [UInt8]
    private var offsets: [Int: Int] = [:]
    private let decryptor: PdfDecryptor?
    private let generations: [Int: Int]

    let trailer: PdfDictionary
    let encryptDictionary: PdfDictionary?

    init(_ data: [UInt8], password: String? = nil) throws {
        self.data = data
        var offsets: [Int: Int] = [:]
        var generations: [Int: Int] = [:]
        // Prefer the cross-reference table; encrypted streams may contain byte
        // sequences that look like object headers, so scanning is a fallback only.
        if !Self.readXref(data, &offsets, &generations) {
            Self.scanObjectHeaders(data) { number, generation, offset in
                offsets[number] = offset
                generations[number] = generation
            }
        }
        self.offsets = offsets
        self.generations = generations

        let trailer = try Self.parseTrailer(data)
        self.trailer = trailer

        if case let .reference(encryptNumber)? = trailer["Encrypt"] {
            guard let offset = offsets[encryptNumber] else {
                throw RegletError.validation("The PDF /Encrypt dictionary is missing.")
            }
            let value = try Self.parseObject(data, offset)
            guard case let .dictionary(dictionary) = value else {
                throw RegletError.validation("The PDF /Encrypt dictionary is invalid.")
            }
            self.encryptDictionary = dictionary
            self.decryptor = try PdfDecryptor.open(dictionary, trailer, password)
        } else {
            self.encryptDictionary = nil
            self.decryptor = nil
        }
    }

    /// Resolves an indirect reference to its (decrypted) value.
    func resolve(_ value: PdfValue) throws -> PdfValue {
        guard case let .reference(number) = value, let offset = offsets[number] else {
            return value
        }
        return try parseAndDecrypt(number, offset)
    }

    /// Concatenates the (decrypted, inflated) content streams reachable from the
    /// catalog's page tree. The full text extraction is Meilenstein E; the checks
    /// here only need to know whether a substring survived the round trip.
    func allText() throws -> String {
        guard let root = trailer["Root"] else { return "" }
        guard case let .dictionary(catalog) = try resolve(root),
              let pagesValue = catalog["Pages"],
              case let .dictionary(pages) = try resolve(pagesValue),
              let kidsValue = pages["Kids"],
              case let .array(kids) = try resolve(kidsValue) else {
            return ""
        }

        var text = ""
        for kid in kids {
            guard case let .dictionary(page) = try resolve(kid),
                  let contents = page["Contents"] else { continue }
            text += try contentText(contents)
        }
        return text
    }

    private func contentText(_ value: PdfValue) throws -> String {
        let resolved = try resolve(value)
        var streams: [PdfStreamValue] = []
        switch resolved {
        case let .stream(stream): streams = [stream]
        case let .array(items):
            for item in items {
                if case let .stream(stream) = try resolve(item) { streams.append(stream) }
            }
        default: break
        }

        var text = ""
        for stream in streams {
            var bytes = stream.raw
            if name(stream.dictionary["Filter"]) == "FlateDecode",
               let decoded = try? PdfStreamCompressor.decompress(bytes) {
                bytes = decoded
            }
            text += Self.extractTj(bytes)
        }
        // The real reader normalizes runs of layout whitespace to a single space.
        return text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    private func parseAndDecrypt(_ number: Int, _ offset: Int) throws -> PdfValue {
        var value = try Self.parseObject(data, offset)
        if let decryptor {
            value = try Self.decryptValue(
                decryptor, value, number, generations[number] ?? 0)
        }
        return value
    }

    private func name(_ value: PdfValue?) -> String? {
        if case let .name(name)? = value { return name }
        return nil
    }

    // MARK: - Static parsing helpers

    /// Finds all `N G obj` headers. The last definition of a number wins.
    static func scanObjectHeaders(
        _ data: [UInt8], _ visit: (Int, Int, Int) -> Void
    ) {
        var index = 0
        while index < data.count {
            guard data[index] >= UInt8(ascii: "0"), data[index] <= UInt8(ascii: "9"),
                  index == 0 || isBoundary(data[index - 1]) else {
                index += 1
                continue
            }
            let numberStart = index
            while index < data.count, isDigit(data[index]) { index += 1 }
            let number = Int(String(decoding: data[numberStart..<index], as: UTF8.self)) ?? 0
            while index < data.count, data[index] == 32 { index += 1 }
            let generationStart = index
            while index < data.count, isDigit(data[index]) { index += 1 }
            guard index > generationStart else { continue }
            let generation = Int(String(decoding: data[generationStart..<index], as: UTF8.self)) ?? 0
            while index < data.count, data[index] == 32 { index += 1 }
            guard index + 3 <= data.count,
                  data[index] == UInt8(ascii: "o"), data[index + 1] == UInt8(ascii: "b"),
                  data[index + 2] == UInt8(ascii: "j") else {
                continue
            }
            visit(number, generation, numberStart)
            index += 3
        }
    }

    /// Reads the classic cross-reference table (no xref streams here; the writer
    /// emits a classic table). Returns false if no usable table is found.
    static func readXref(
        _ data: [UInt8], _ offsets: inout [Int: Int], _ generations: inout [Int: Int]
    ) -> Bool {
        // Follow the last `startxref` offset so the `xref` inside that keyword is
        // not mistaken for the table.
        guard let startMarker = lastIndex(data, Array("startxref".utf8)) else { return false }
        var scan = startMarker + Array("startxref".utf8).count
        guard let (tableOffset, _) = readInt(data, scan), tableOffset >= 0, tableOffset < data.count else {
            return false
        }
        scan = tableOffset
        guard scan + 4 <= data.count, Array(data[scan..<(scan + 4)]) == Array("xref".utf8) else {
            return false
        }
        var cursor = scan + 4
        var found = false
        // One or more subsections: "first count" then count 20-byte entries.
        while true {
            skipEol(data, &cursor)
            guard let (first, afterFirst) = readInt(data, cursor) else { break }
            cursor = afterFirst
            skipSpaces(data, &cursor)
            guard let (count, afterCount) = readInt(data, cursor) else { break }
            cursor = afterCount
            skipEol(data, &cursor)
            guard first >= 0, count >= 0, count < 1_000_000 else { break }
            for entry in 0..<count {
                guard cursor + 20 <= data.count else { return found }
                let number = first + entry
                if data[cursor + 17] == UInt8(ascii: "n"),
                   let (offset, _) = readInt(data, cursor) {
                    offsets[number] = offset
                    generations[number] = 0
                    found = true
                }
                cursor += 20
            }
            // A following "trailer" ends the table.
            skipEol(data, &cursor)
            if cursor + 7 <= data.count, Array(data[cursor..<(cursor + 7)]) == Array("trailer".utf8) {
                break
            }
        }
        return found
    }

    private static func readInt(_ data: [UInt8], _ start: Int) -> (Int, Int)? {
        var index = start
        while index < data.count, data[index] == 32 { index += 1 }
        let digitStart = index
        while index < data.count, isDigit(data[index]) { index += 1 }
        guard index > digitStart else { return nil }
        guard let value = Int(String(decoding: data[digitStart..<index], as: UTF8.self)) else { return nil }
        return (value, index)
    }

    private static func skipSpaces(_ data: [UInt8], _ cursor: inout Int) {
        while cursor < data.count, data[cursor] == 32 { cursor += 1 }
    }

    private static func skipEol(_ data: [UInt8], _ cursor: inout Int) {
        while cursor < data.count, data[cursor] == 13 || data[cursor] == 10 || data[cursor] == 32 {
            cursor += 1
        }
    }

    static func parseObject(_ data: [UInt8], _ offset: Int) throws -> PdfValue {
        let parser = PdfObjectParser(PdfLexer(data, position: offset))
        // Skip the "N G obj" header.
        guard parser.peek(0).kind == .integer, parser.peek(1).kind == .integer,
              parser.peek(2).kind == .keyword, parser.peek(2).text == "obj" else {
            throw RegletError.validation("PDF object has no valid object header.")
        }
        _ = parser.advance(); _ = parser.advance(); _ = parser.advance()
        let value = try parser.parseValue()

        guard case let .dictionary(dictionary) = value,
              parser.peek(0).kind == .keyword, parser.peek(0).text == "stream" else {
            return value
        }
        _ = parser.advance()
        var start = parser.pos
        if start < data.count, data[start] == 13 { start += 1 }
        if start < data.count, data[start] == 10 { start += 1 }

        let length: Int
        if case let .integer(size)? = dictionary["Length"], size >= 0, Int(size) <= data.count - start {
            length = Int(size)
        } else {
            length = readUntilEndstream(data, start)
        }
        return .stream(PdfStreamValue(dictionary: dictionary, raw: Array(data[start..<(start + length)])))
    }

    static func parseTrailer(_ data: [UInt8]) throws -> PdfDictionary {
        let marker = Array("trailer".utf8)
        guard let index = lastIndex(data, marker) else {
            throw RegletError.validation("PDF trailer is missing.")
        }
        let parser = PdfObjectParser(PdfLexer(data, position: index + marker.count))
        guard case let .dictionary(trailer) = try parser.parseValue() else {
            throw RegletError.validation("PDF trailer is invalid.")
        }
        return trailer
    }

    static func decryptValue(
        _ decryptor: PdfDecryptor, _ value: PdfValue, _ objectNumber: Int, _ generation: Int
    ) throws -> PdfValue {
        switch value {
        case let .string(bytes):
            return .string(try decryptor.decrypt(bytes, objectNumber, generation))
        case let .array(items):
            return .array(try items.map { try decryptValue(decryptor, $0, objectNumber, generation) })
        case let .dictionary(entries):
            let result = PdfDictionary()
            for (key, item) in entries.entries {
                result[key] = try decryptValue(decryptor, item, objectNumber, generation)
            }
            return .dictionary(result)
        case let .stream(stream):
            let dictionary = PdfDictionary()
            for (key, item) in stream.dictionary.entries {
                dictionary[key] = try decryptValue(decryptor, item, objectNumber, generation)
            }
            let raw = decryptor.decryptsStream(dictionary)
                ? try decryptor.decrypt(stream.raw, objectNumber, generation)
                : stream.raw
            return .stream(PdfStreamValue(dictionary: dictionary, raw: raw))
        default:
            return value
        }
    }

    /// Extracts the pieces of all `( … ) Tj` show operations. The full text
    /// extraction (with ToUnicode) is Meilenstein E.
    static func extractTj(_ bytes: [UInt8]) -> String {
        let characters = Array(String(decoding: bytes, as: UTF8.self))
        var pieces: [String] = []
        var index = 0
        while index < characters.count {
            guard characters[index] == "(" else { index += 1; continue }
            var depth = 1
            var current = ""
            var cursor = index + 1
            while cursor < characters.count, depth > 0 {
                let value = characters[cursor]
                if value == "\\", cursor + 1 < characters.count {
                    current.append(characters[cursor + 1])
                    cursor += 2
                    continue
                }
                if value == "(" { depth += 1 }
                if value == ")" { depth -= 1; if depth == 0 { break } }
                current.append(value)
                cursor += 1
            }
            var after = cursor + 1
            while after < characters.count, characters[after] == " " { after += 1 }
            if after + 1 < characters.count, characters[after] == "T", characters[after + 1] == "j" {
                pieces.append(current)
            }
            index = cursor + 1
        }
        return pieces.joined(separator: " ")
    }

    private static func readUntilEndstream(_ data: [UInt8], _ start: Int) -> Int {
        let marker = Array("\nendstream".utf8)
        var index = start
        while index + marker.count <= data.count {
            if Array(data[index..<(index + marker.count)]) == marker { return index - start }
            index += 1
        }
        return data.count - start
    }

    private static func lastIndex(_ data: [UInt8], _ needle: [UInt8]) -> Int? {
        var result: Int?
        var index = 0
        while index + needle.count <= data.count {
            if Array(data[index..<(index + needle.count)]) == needle { result = index }
            index += 1
        }
        return result
    }

    private static func isDigit(_ value: UInt8) -> Bool {
        value >= UInt8(ascii: "0") && value <= UInt8(ascii: "9")
    }

    private static func isBoundary(_ value: UInt8) -> Bool {
        PdfLexer.isWhitespace(value) || value == UInt8(ascii: "<")
            || value == UInt8(ascii: "/") || value == UInt8(ascii: "[")
            || value == UInt8(ascii: "(")
    }
}

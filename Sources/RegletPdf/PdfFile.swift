import Foundation
import RegletCore

/// Loads a PDF (subset): classic xref tables and xref streams (PDF 1.5+),
/// trailer, indirect objects, object streams (`/ObjStm`) and stream decoding.
/// `/Prev` chains and hybrid references are followed. Damaged cross-reference
/// data is rebuilt by scanning for `N G obj` headers.
package final class PdfFile {
    private let data: [UInt8]
    private var offsets: [Int: Int]
    private var compressed: [Int: (container: Int, index: Int)]
    private var cache: [Int: PdfValue] = [:]
    private var objectStreams: [Int: ObjectStreamIndex] = [:]
    private var scannedOffsets: [Int: Int]?
    private var decryptor: PdfDecryptor?
    private var encryptDictionary: PdfDictionary?
    private var password: String?
    private var encryptObjectNumber = -1

    package let trailer: PdfDictionary

    private init(
        data: [UInt8], offsets: [Int: Int],
        compressed: [Int: (container: Int, index: Int)], trailer: PdfDictionary
    ) {
        self.data = data
        self.offsets = offsets
        self.compressed = compressed
        self.trailer = trailer
    }

    /// The highest object number of the cross-reference table, 0 without objects.
    var highestObjectNumber: Int { max(offsets.keys.max() ?? 0, compressed.keys.max() ?? 0) }

    /// Whether the document is encrypted (the trailer contains `/Encrypt`).
    package var isEncrypted: Bool { trailer["Encrypt"] != nil }

    /// Loads a PDF; `password` opens an encrypted file (phase AD).
    package static func load(_ data: [UInt8], password: String? = nil) throws -> PdfFile {
        var offsets: [Int: Int] = [:]
        var compressed: [Int: (container: Int, index: Int)] = [:]
        var trailer: PdfDictionary
        do {
            let entries = XrefEntries()
            trailer = try loadCrossReferences(data, entries)
            offsets = entries.offsets
            compressed = entries.compressed
        } catch let error as RegletError {
            // Damaged or missing cross-reference data is common in real files
            // (truncated downloads, wrong offsets after hand edits). Like other
            // readers, rebuild the object directory by scanning for headers.
            switch error {
            case .validation, .unsupported:
                let reconstructed = try reconstruct(data)
                offsets = reconstructed.offsets
                trailer = reconstructed.trailer
                compressed.removeAll()
            default:
                throw error
            }
        }

        let file = PdfFile(data: data, offsets: offsets, compressed: compressed, trailer: trailer)
        if let encryptValue = trailer["Encrypt"] {
            if case let .reference(number) = encryptValue {
                file.encryptObjectNumber = number
            }
            guard let dictionary = try file.dictionary(encryptValue) else {
                throw RegletError.validation("The PDF /Encrypt dictionary is missing.")
            }
            file.encryptDictionary = dictionary
            file.password = password
        }
        return file
    }

    /// The cross-references as the file states them, without the repair `load` falls back to: object
    /// offsets, objects in object streams and the merged trailer (for the validator).
    /// - Throws: `RegletError.validation` when the cross-reference data cannot be read.
    package static func readCrossReferencesStrict(
        _ data: [UInt8]
    ) throws -> (offsets: [Int: Int], compressed: [Int: (container: Int, index: Int)], trailer: PdfDictionary) {
        let entries = XrefEntries()
        let trailer = try loadCrossReferences(data, entries)
        return (entries.offsets, entries.compressed, trailer)
    }

    private static func loadCrossReferences(
        _ data: [UInt8], _ entries: XrefEntries
    ) throws -> PdfDictionary {
        var trailer: PdfDictionary?
        var visited: Set<Int> = []
        var offset = try findStartXref(data)

        var guardCount = 0
        while guardCount < 64, offset >= 0, offset < data.count, visited.insert(offset).inserted {
            let (sectionTrailer, previous) = try parseXrefSection(data, offset, entries)
            if let existing = trailer {
                trailer = mergeTrailers(existing, sectionTrailer)
            } else {
                trailer = sectionTrailer
            }
            offset = previous
            guardCount += 1
        }

        guard let result = trailer else {
            throw RegletError.validation("PDF trailer is missing.")
        }
        return result
    }

    /// Rebuilds the object directory from the object headers in the file (the
    /// last definition of an object number wins, as with incremental updates)
    /// and finds the trailer: the last `trailer` dictionary with a `/Root`,
    /// else the last xref stream dictionary with a `/Root`, else a synthesized
    /// one pointing to the catalog.
    private static func reconstruct(
        _ data: [UInt8]
    ) throws -> (offsets: [Int: Int], trailer: PdfDictionary) {
        let offsets = scanObjectHeaders(data)
        var trailer: PdfDictionary?

        let marker = Array("trailer".utf8)
        var index = lastIndexOf(data, marker)
        while index >= 0 && trailer == nil {
            do {
                let parser = PdfObjectParser(PdfLexer(data, position: index + marker.count))
                if case let .dictionary(candidate) = try parser.parseValue(),
                   case .reference = candidate["Root"] {
                    trailer = candidate
                }
            } catch {
                // try the previous trailer
            }
            index = lastIndexOf(data, marker, index - 1)
        }

        var catalog: Int?
        if trailer == nil {
            for (number, offset) in offsets.sorted(by: { $0.value > $1.value }) {
                if trailer != nil { break }
                do {
                    let value = try parseIndirectObjectAt(data, offset, number, decryptor: nil)
                    if case let .stream(stream) = value,
                       nameValue(stream.dictionary["Type"]) == "XRef",
                       case .reference = stream.dictionary["Root"] {
                        trailer = stream.dictionary
                    } else if catalog == nil, case let .dictionary(candidate) = value,
                              nameValue(candidate["Type"]) == "Catalog" {
                        catalog = number
                    }
                } catch {
                    // skip damaged objects
                }
            }
        }

        if trailer == nil, let root = catalog {
            trailer = PdfDictionary(["Root": .reference(root)])
        }

        guard let result = trailer else {
            throw RegletError.validation(
                "PDF contains neither a readable cross-reference table nor a catalog.")
        }
        return (offsets, result)
    }

    /// Finds all `N G obj` headers at the start of a line; the last one per
    /// number wins.
    private static func scanObjectHeaders(_ data: [UInt8]) -> [Int: Int] {
        var offsets: [Int: Int] = [:]
        var index = 0
        while index + 5 < data.count {
            if !isDigit(data[index])
                || (index > 0 && !isSpace(data[index - 1])) {
                index += 1
                continue
            }

            var position = index
            var number: Int64 = 0
            // Bound the accumulation like .NET's `number <= int.MaxValue` so a
            // hostile run of digits cannot overflow the multiplication.
            while position < data.count, isDigit(data[position]), number <= Int64(Int32.max) {
                number = number * 10 + Int64(data[position] - UInt8(ascii: "0"))
                position += 1
            }

            guard skipSpaces(data, &position), position < data.count, isDigit(data[position]) else {
                index += 1
                continue
            }

            while position < data.count, isDigit(data[position]) { position += 1 }

            if skipSpaces(data, &position),
               position + 3 <= data.count,
               Array(data[position..<(position + 3)]) == Array("obj".utf8),
               number > 0, number <= Int64(Int32.max) {
                offsets[Int(number)] = index
                index = position + 3
            } else {
                index += 1
            }
        }
        return offsets
    }

    /// The security handler of an encrypted file (opened with its password), which also encrypts an update.
    func encryptor() throws -> PdfDecryptor? { try resolvedDecryptor() }

    /// The decryptor, opened lazily on the first object access. A caller that
    /// merely inspects the trailer does not need a password; accessing content
    /// of an encrypted file without one raises a clear error.
    private func resolvedDecryptor() throws -> PdfDecryptor? {
        if decryptor == nil, let encryptDictionary {
            decryptor = try PdfDecryptor.open(encryptDictionary, trailer, password)
        }
        return decryptor
    }

    /// Resolves references recursively (at most 32 levels).
    package func resolve(_ value: PdfValue?) throws -> PdfValue {
        var current = value
        var guardCount = 0
        while case let .reference(number)? = current, guardCount < 32 {
            current = try getObject(number)
            guardCount += 1
        }
        return current ?? .null
    }

    /// The generation of an object stored at an offset (0 for one in an object stream or unknown).
    func generationOf(_ number: Int) -> Int {
        guard let offset = offsets[number], offset >= 0, offset < data.count else { return 0 }
        let lexer = PdfLexer(data, position: offset)
        let first = lexer.next()
        let second = lexer.next()
        return first.kind == .integer && second.kind == .integer ? Int(second.integer) : 0
    }

    package func getObject(_ number: Int) throws -> PdfValue {
        if let cached = cache[number] { return cached }

        let objectDecryptor = number == encryptObjectNumber ? nil : try resolvedDecryptor()
        let value: PdfValue
        if let offset = offsets[number] {
            if headerMatches(offset, number) {
                value = try Self.parseIndirectObjectAt(data, offset, number, decryptor: objectDecryptor)
            } else if let scanned = scannedOffset(number) {
                value = try Self.parseIndirectObjectAt(data, scanned, number, decryptor: objectDecryptor)
            } else {
                throw RegletError.validation(
                    "PDF object \(number) has no valid object header.")
            }
        } else if compressed[number] != nil {
            value = try parseCompressedObject(number)
        } else {
            // ISO 32000-1, 7.3.10: a reference to an undefined object is null.
            value = .null
        }

        cache[number] = value
        return value
    }

    /// Whether the xref offset really points to the header of the object
    /// (wrong offsets are common).
    private func headerMatches(_ offset: Int, _ number: Int) -> Bool {
        guard offset >= 0, offset < data.count else { return false }
        let lexer = PdfLexer(data, position: offset)
        let first = lexer.next()
        let second = lexer.next()
        let keyword = lexer.next()
        return first.kind == .integer && first.integer == Int64(number)
            && second.kind == .integer
            && keyword.kind == .keyword && keyword.text == "obj"
    }

    private func scannedOffset(_ number: Int) -> Int? {
        if scannedOffsets == nil { scannedOffsets = Self.scanObjectHeaders(data) }
        return scannedOffsets?[number]
    }

    package func getStream(_ value: PdfValue?) throws -> PdfStreamValue? {
        if case let .stream(stream) = try resolve(value) { return stream }
        return nil
    }

    package func dictionary(_ value: PdfValue?) throws -> PdfDictionary? {
        if case let .dictionary(dictionary) = try resolve(value) { return dictionary }
        return nil
    }

    package func array(_ value: PdfValue?) throws -> [PdfValue]? {
        if case let .array(items) = try resolve(value) { return items }
        return nil
    }

    package func name(_ value: PdfValue?) throws -> String? {
        if case let .name(name) = try resolve(value) { return name }
        return nil
    }

    package func integer(_ value: PdfValue?) throws -> Int64? {
        switch try resolve(value) {
        case let .integer(integer): return integer
        case let .real(real) where abs(real.truncatingRemainder(dividingBy: 1)) < 1e-9:
            return Int64(real)
        default: return nil
        }
    }

    package func number(_ value: PdfValue?) throws -> Double? {
        switch try resolve(value) {
        case let .integer(integer): return Double(integer)
        case let .real(real): return real
        default: return nil
        }
    }

    /// Decodes a stream according to its filters.
    package func decodeStream(_ stream: PdfStreamValue) throws -> [UInt8] {
        try Self.decode(stream)
    }

    private func parseCompressedObject(_ number: Int) throws -> PdfValue {
        guard let (container, objectIndex) = compressed[number] else {
            throw RegletError.validation(
                "PDF object \(number) does not reference an object stream.")
        }

        // Object streams must not themselves be compressed (ISO 32000-1,
        // 7.5.7). This also prevents endless recursion over self-containing
        // streams.
        guard offsets[container] != nil else {
            throw RegletError.validation(
                "PDF object \(number) does not reference a valid object stream.")
        }

        let containerValue = try getObject(container)
        guard case let .stream(stream) = containerValue,
              Self.nameValue(stream.dictionary["Type"]) == "ObjStm" else {
            throw RegletError.validation(
                "PDF object \(number) does not reference an object stream.")
        }

        let index: ObjectStreamIndex
        if let existing = objectStreams[container] {
            index = existing
        } else {
            index = try ObjectStreamIndex.build(
                Self.decode(stream), stream.dictionary, number)
            objectStreams[container] = index
        }
        return try index.parse(objectIndex, number)
    }

    /// A decoded object stream with its parsed header. Decoded once per
    /// container instead of once per contained object.
    private final class ObjectStreamIndex {
        private let data: [UInt8]
        private let first: Int64
        private let offsets: [Int64]

        private init(data: [UInt8], first: Int64, offsets: [Int64]) {
            self.data = data
            self.first = first
            self.offsets = offsets
        }

        static func build(
            _ data: [UInt8], _ dictionary: PdfDictionary, _ number: Int
        ) throws -> ObjectStreamIndex {
            let count = integerDirect(dictionary["N"]) ?? 0
            let first = integerDirect(dictionary["First"]) ?? 0
            guard count >= 0, first >= 0, first < Int64(data.count) else {
                throw RegletError.validation(
                    "The PDF object stream for object \(number) is invalid.")
            }

            let header = PdfObjectParser(PdfLexer(data))
            var offsets: [Int64] = []
            var item: Int64 = 0
            while item < count, item <= Int64(data.count) {
                guard case .integer = try header.parseValue(),
                      case let .integer(offset) = try header.parseValue() else {
                    throw RegletError.validation(
                        "The header of the PDF object stream for object \(number) is invalid.")
                }
                offsets.append(offset)
                item += 1
            }
            return ObjectStreamIndex(data: data, first: first, offsets: offsets)
        }

        func parse(_ index: Int, _ number: Int) throws -> PdfValue {
            guard index >= 0, index < offsets.count else {
                throw RegletError.validation(
                    "PDF object \(number) is outside the object stream.")
            }
            let position = first + offsets[index]
            guard offsets[index] >= 0, position < Int64(data.count) else {
                throw RegletError.validation(
                    "PDF object \(number) is outside the object stream.")
            }
            return try PdfObjectParser(
                PdfLexer(data, position: Int(position))).parseValue()
        }
    }

    private static func parseIndirectObjectAt(
        _ data: [UInt8], _ offset: Int, _ number: Int, decryptor: PdfDecryptor?
    ) throws -> PdfValue {
        guard offset >= 0, offset < data.count else {
            throw RegletError.validation("PDF object \(number) is outside the file.")
        }

        let parser = PdfObjectParser(PdfLexer(data, position: offset))
        guard parser.peek(0).kind == .integer,
              parser.peek(1).kind == .integer,
              parser.peek(2).kind == .keyword,
              parser.peek(2).text == "obj" else {
            throw RegletError.validation(
                "PDF object \(number) has no valid object header.")
        }

        let generation = Int(truncatingIfNeeded: parser.peek(1).integer)
        _ = parser.advance()
        _ = parser.advance()
        _ = parser.advance()

        var value = try parser.parseValue()
        if case let .dictionary(dictionary) = value,
           parser.peek(0).kind == .keyword,
           parser.peek(0).text == "stream" {
            let streamToken = parser.advance()
            let declared = integerDirect(dictionary["Length"])
            let length: Int
            if let declared, declared >= 0, declared <= Int64(Int.max) {
                length = Int(declared)
            } else {
                length = -1
            }
            let start = skipEndOfLine(data, streamToken.end)
            let raw: [UInt8]
            if length >= 0, Int64(start) + Int64(length) <= Int64(data.count) {
                raw = Array(data[start..<(start + length)])
            } else {
                raw = readUntilEndstream(data, start)
            }
            value = .stream(PdfStreamValue(dictionary: dictionary, raw: raw))
        }

        if let decryptor, number > 0 {
            value = try decryptValue(decryptor, value, number, generation)
        }
        return value
    }

    /// Decrypts every string and stream of an indirect object (phase AD).
    private static func decryptValue(
        _ decryptor: PdfDecryptor, _ value: PdfValue, _ objectNumber: Int, _ generation: Int
    ) throws -> PdfValue {
        ReaderGuard.ensureStack()
        switch value {
        case let .string(bytes):
            return .string(try decryptor.decrypt(bytes, objectNumber, generation))
        case let .array(items):
            return .array(try items.map {
                try decryptValue(decryptor, $0, objectNumber, generation)
            })
        case let .dictionary(entries):
            let result = PdfDictionary()
            for (key, item) in entries.entries {
                result[key] = try decryptValue(decryptor, item, objectNumber, generation)
            }
            return .dictionary(result)
        case let .stream(stream):
            let result = PdfDictionary()
            for (key, item) in stream.dictionary.entries {
                result[key] = try decryptValue(decryptor, item, objectNumber, generation)
            }
            let raw = decryptor.decryptsStream(result)
                ? try decryptor.decrypt(stream.raw, objectNumber, generation)
                : stream.raw
            return .stream(PdfStreamValue(dictionary: result, raw: raw))
        default:
            return value
        }
    }

    private static func parseXrefSection(
        _ data: [UInt8], _ offset: Int, _ entries: XrefEntries
    ) throws -> (trailer: PdfDictionary, previous: Int) {
        let parser = PdfObjectParser(PdfLexer(data, position: offset))
        if parser.peek(0).kind == .keyword, parser.peek(0).text == "xref" {
            _ = parser.advance()
            try parseClassicXref(parser, entries)

            _ = parser.advance() // 'trailer'
            guard case let .dictionary(trailer) = try parser.parseValue() else {
                throw RegletError.validation("PDF trailer is missing.")
            }

            // Hybrid reference: classic table plus XRef stream for compressed
            // objects.
            if let hybrid = integerDirect(trailer["XRefStm"]),
               case let .stream(hybridStream) = try parseIndirectObjectAt(data, Int(hybrid), -1, decryptor: nil) {
                try parseXrefStreamEntries(hybridStream, entries)
            }

            return (trailer, previousOffset(trailer))
        }

        guard case let .stream(stream) = try parseIndirectObjectAt(data, offset, -1, decryptor: nil),
              nameValue(stream.dictionary["Type"]) == "XRef" else {
            throw RegletError.unsupported(
                "The PDF xref directory is neither a table nor a stream.")
        }

        try parseXrefStreamEntries(stream, entries)
        return (stream.dictionary, previousOffset(stream.dictionary))
    }

    private static func previousOffset(_ trailer: PdfDictionary) -> Int {
        if let previous = integerDirect(trailer["Prev"]),
           previous >= 0, previous <= Int64(Int.max) {
            return Int(previous)
        }
        return -1
    }

    private static func parseClassicXref(
        _ parser: PdfObjectParser, _ entries: XrefEntries
    ) throws {
        while !(parser.peek(0).kind == .keyword && parser.peek(0).text == "trailer") {
            guard case let .integer(start) = try parser.parseValue(),
                  case let .integer(count) = try parser.parseValue() else {
                throw RegletError.validation("xref section is invalid.")
            }

            var index: Int64 = 0
            while index < count {
                let offsetToken = parser.advance()
                _ = parser.advance() // Generation
                let typeToken = parser.advance()
                guard offsetToken.kind == .integer, typeToken.kind == .keyword else {
                    throw RegletError.validation("xref entry is invalid.")
                }
                if typeToken.text == "n" {
                    entries.addOffset(start + index, offsetToken.integer)
                }
                index += 1
            }
        }
    }

    private static func parseXrefStreamEntries(
        _ stream: PdfStreamValue, _ entries: XrefEntries
    ) throws {
        let dictionary = stream.dictionary
        guard case let .array(widths)? = dictionary["W"], widths.count >= 2 else {
            throw RegletError.validation("PDF xref stream without a /W field.")
        }

        let w0 = integerDirect(widths[0]) ?? 0
        let w1 = integerDirect(widths[1]) ?? 0
        let w2 = widths.count > 2 ? integerDirect(widths[2]) ?? 0 : 0
        if w0 < 0 || w0 > 8 || w1 < 0 || w1 > 8 || w2 < 0 || w2 > 8 || w0 + w1 + w2 == 0 {
            throw RegletError.validation("PDF xref stream has an invalid entry width.")
        }

        let width0 = Int(w0), width1 = Int(w1), width2 = Int(w2)
        let entrySize = width0 + width1 + width2
        let size = integerDirect(dictionary["Size"]) ?? 0
        let index: [Int64]
        if case let .array(indexArray)? = dictionary["Index"] {
            index = indexArray.map { integerDirect($0) ?? 0 }
        } else {
            index = [0, size]
        }

        let data = try decode(stream)
        var position = 0
        var pair = 0
        while pair + 1 < index.count {
            let start = index[pair]
            let count = index[pair + 1]
            var item: Int64 = 0
            while item < count, position + entrySize <= data.count {
                let type = width0 == 0 ? 1 : readBigEndian(data, position, width0)
                let field2 = readBigEndian(data, position + width0, width1)
                let field3 = readBigEndian(data, position + width0 + width1, width2)
                let number = start + item

                if type == 1 {
                    entries.addOffset(number, field2)
                } else if type == 2 {
                    entries.addCompressed(number, field2, field3)
                }
                item += 1
                position += entrySize
            }
            pair += 2
        }
    }

    private static func readBigEndian(_ data: [UInt8], _ offset: Int, _ width: Int) -> Int64 {
        var value: Int64 = 0
        for index in 0..<width { value = (value << 8) | Int64(data[offset + index]) }
        return value
    }

    private static func mergeTrailers(
        _ newest: PdfDictionary, _ older: PdfDictionary
    ) -> PdfDictionary {
        var entries = newest.entries
        for (key, value) in older.entries where entries[key] == nil {
            entries[key] = value
        }
        return PdfDictionary(entries)
    }

    private static func decode(_ stream: PdfStreamValue) throws -> [UInt8] {
        try PdfStreamFilters.decode(stream.raw, buildFilters(stream.dictionary))
    }

    package static func buildFilters(_ dictionary: PdfDictionary) -> [PdfFilter] {
        let names = filterNames(dictionary)
        let parameters = decodeParameters(dictionary)
        var filters: [PdfFilter] = []
        for (index, name) in names.enumerated() {
            filters.append(PdfFilter(name, index < parameters.count ? parameters[index] : nil))
        }
        return filters
    }

    private static func filterNames(_ dictionary: PdfDictionary) -> [String] {
        switch dictionary["Filter"] {
        case let .name(name): return [name]
        case let .array(items): return items.compactMap { if case let .name(name) = $0 { return name } else { return nil } }
        default: return []
        }
    }

    private static func decodeParameters(_ dictionary: PdfDictionary) -> [PdfDictionary?] {
        switch dictionary["DecodeParms"] {
        case let .dictionary(single): return [single]
        case let .array(items): return items.map { if case let .dictionary(entry) = $0 { return entry } else { return nil } }
        default: return []
        }
    }

    private static func skipEndOfLine(_ data: [UInt8], _ position: Int) -> Int {
        if position < data.count, data[position] == 13,
           position + 1 < data.count, data[position + 1] == 10 {
            return position + 2
        }
        if position < data.count, data[position] == 13 || data[position] == 10 {
            return position + 1
        }
        return position
    }

    private static func readUntilEndstream(_ data: [UInt8], _ start: Int) -> [UInt8] {
        let marker = Array("endstream".utf8)
        var end = indexOf(data, marker, start)
        if end < 0 { end = data.count }

        var length = end - start
        if length > 0, data[start + length - 1] == 10 { length -= 1 }
        if length > 0, data[start + length - 1] == 13 { length -= 1 }
        return Array(data[start..<(start + max(0, length))])
    }

    private static func findStartXref(_ data: [UInt8]) throws -> Int {
        let marker = Array("startxref".utf8)
        let index = lastIndexOf(data, marker)
        guard index >= 0 else {
            throw RegletError.validation("PDF contains no 'startxref'.")
        }
        let parser = PdfObjectParser(PdfLexer(data, position: index + marker.count))
        guard case let .integer(integer) = try parser.parseValue() else {
            throw RegletError.validation("'startxref' does not point to a valid position.")
        }
        return Int(truncatingIfNeeded: integer)
    }

    private static func nameValue(_ value: PdfValue?) -> String? {
        if case let .name(name)? = value { return name }
        return nil
    }

    private static func integerDirect(_ value: PdfValue?) -> Int64? {
        switch value {
        case let .integer(integer): return integer
        case let .real(real) where abs(real.truncatingRemainder(dividingBy: 1)) < 1e-9:
            return Int64(real)
        default: return nil
        }
    }

    private static func isDigit(_ value: UInt8) -> Bool {
        value >= UInt8(ascii: "0") && value <= UInt8(ascii: "9")
    }

    private static func isSpace(_ value: UInt8) -> Bool {
        value == 10 || value == 13 || value == 32 || value == 9 || value == 12 || value == 0
    }

    private static func skipSpaces(_ data: [UInt8], _ position: inout Int) -> Bool {
        let start = position
        while position < data.count, isSpace(data[position]) { position += 1 }
        return position > start && position < data.count
    }

    private static func lastIndexOf(_ data: [UInt8], _ pattern: [UInt8]) -> Int {
        lastIndexOf(data, pattern, data.count - pattern.count)
    }

    private static func lastIndexOf(_ data: [UInt8], _ pattern: [UInt8], _ start: Int) -> Int {
        guard !pattern.isEmpty else { return -1 }
        var index = min(start, data.count - pattern.count)
        while index >= 0 {
            if Array(data[index..<(index + pattern.count)]) == pattern { return index }
            index -= 1
        }
        return -1
    }

    private static func indexOf(_ data: [UInt8], _ pattern: [UInt8], _ start: Int) -> Int {
        guard !pattern.isEmpty else { return -1 }
        var index = start
        while index <= data.count - pattern.count {
            if Array(data[index..<(index + pattern.count)]) == pattern { return index }
            index += 1
        }
        return -1
    }
}

/// Collects xref entries. The sections are read from newest to oldest
/// (`/Prev` chain); the first-seen entry of an object number wins, so that
/// incremental updates override older versions.
private final class XrefEntries {
    private(set) var offsets: [Int: Int] = [:]
    private(set) var compressed: [Int: (container: Int, index: Int)] = [:]

    func addOffset(_ number: Int64, _ offset: Int64) {
        guard isValidNumber(number), offset >= 0, offset <= Int64(Int.max),
              compressed[Int(number)] == nil else { return }
        if offsets[Int(number)] == nil { offsets[Int(number)] = Int(offset) }
    }

    func addCompressed(_ number: Int64, _ container: Int64, _ index: Int64) {
        guard isValidNumber(number), isValidNumber(container),
              index >= 0, index <= Int64(Int.max),
              offsets[Int(number)] == nil else { return }
        if compressed[Int(number)] == nil {
            compressed[Int(number)] = (Int(container), Int(index))
        }
    }

    private func isValidNumber(_ number: Int64) -> Bool {
        number > 0 && number <= Int64(Int32.max)
    }
}

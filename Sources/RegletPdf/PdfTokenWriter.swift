import Foundation

/// Writes PDF tokens (names, numbers, strings, arrays, dictionaries) ASCII
/// encoded with correct escaping. The content is collected in a byte buffer;
/// `position` is the number of bytes written and drives the xref offsets.
final class PdfTokenWriter {
    var bytes: [UInt8] = []
    /// Bytes written and then dropped (`discard()`): they still count for the offsets.
    private var discarded = 0

    var position: Int { discarded + bytes.count }

    /// Drops the buffered bytes but keeps counting them (a layout pass only needs the offsets).
    func discard() {
        discarded += bytes.count
        bytes.removeAll(keepingCapacity: true)
    }

    /// Active security handler (phase AD). If set, strings are encrypted with the
    /// current object number unless `suppressEncryption` is set (the `/Encrypt`
    /// dictionary stays unencrypted).
    var security: PdfEncryptor?
    /// Object number used for the per-object key.
    var objectNumber = 0
    /// Suppresses encryption for the current scope (default: no encryption).
    var suppressEncryption = true

    /// Writes raw ASCII characters (structural tokens).
    func writeRaw(_ ascii: String) {
        bytes.append(contentsOf: ascii.utf8)
    }

    func writeInteger(_ value: Int64) {
        writeRaw(String(value) + " ")
    }

    func writeNumber(_ value: Double) {
        writeRaw(PdfFormat.number(value, decimals: 5) + " ")
    }

    func writeBoolean(_ value: Bool) {
        writeRaw(value ? "true " : "false ")
    }

    /// Writes a PDF name (with `/` and `#XX` escaping).
    func writeName(_ name: String) {
        bytes.append(UInt8(ascii: "/"))
        for value in Array(name.utf8) {
            if Self.isRegularNameCharacter(value) {
                bytes.append(value)
            } else {
                writeRaw("#" + String(format: "%02X", value))
            }
        }
        bytes.append(UInt8(ascii: " "))
    }

    /// Writes a literal string from Latin-1 bytes with escape sequences.
    func writeLiteralString(_ data: [UInt8]) {
        if let encrypted = tryEncrypt(data) {
            writeHexStringRaw(encrypted)
            return
        }
        bytes.append(UInt8(ascii: "("))
        for value in data {
            if value == UInt8(ascii: "(") || value == UInt8(ascii: ")") || value == UInt8(ascii: "\\") {
                bytes.append(UInt8(ascii: "\\"))
                bytes.append(value)
            } else if value < 32 || value > 126 {
                bytes.append(UInt8(ascii: "\\"))
                writeRaw(String(format: "%03o", value))
            } else {
                bytes.append(value)
            }
        }
        bytes.append(UInt8(ascii: ")"))
        bytes.append(UInt8(ascii: " "))
    }

    /// Writes ASCII directly and other texts losslessly as a UTF-16BE PDF string.
    func writeLiteralString(_ value: String) {
        if value.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            writeLiteralString(Array(value.utf8))
            return
        }
        var encoded: [UInt8] = [0xFE, 0xFF]
        encoded.append(contentsOf: PdfTextString.utf16BE(value))
        writeHexString(encoded)
    }

    /// Writes a hex string from bytes.
    func writeHexString(_ data: [UInt8]) {
        if let encrypted = tryEncrypt(data) {
            writeHexStringRaw(encrypted)
            return
        }
        bytes.append(UInt8(ascii: "<"))
        for value in data {
            writeRaw(String(format: "%02X", value))
        }
        bytes.append(UInt8(ascii: ">"))
        bytes.append(UInt8(ascii: " "))
    }

    private func writeHexStringRaw(_ data: [UInt8]) {
        bytes.append(UInt8(ascii: "<"))
        for value in data {
            writeRaw(String(format: "%02X", value))
        }
        bytes.append(UInt8(ascii: ">"))
        bytes.append(UInt8(ascii: " "))
    }

    /// Encrypts `data` with the active handler unless encryption is suppressed.
    private func tryEncrypt(_ data: [UInt8]) -> [UInt8]? {
        guard let security, !suppressEncryption else { return nil }
        return security.encrypt(data, objectNumber: objectNumber)
    }

    /// Writes an indirect reference `N 0 R`.
    func writeReference(_ objectNumber: Int) {
        writeRaw(String(objectNumber) + " 0 R ")
    }

    func writeNull() { writeRaw("null ") }

    /// Writes an array `[ … ]`.
    func writeArray(_ body: (PdfTokenWriter) -> Void) {
        bytes.append(UInt8(ascii: "["))
        body(self)
        bytes.append(UInt8(ascii: "]"))
    }

    /// Writes a dictionary `<< … >>`.
    func writeDictionary(_ body: (PdfTokenWriter) -> Void) {
        writeRaw("<<")
        body(self)
        writeRaw(">>")
    }

    private static func isRegularNameCharacter(_ value: UInt8) -> Bool {
        guard value > 32, value < 127 else { return false }
        switch value {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"),
             UInt8(ascii: "/"), UInt8(ascii: "%"), UInt8(ascii: "#"):
            return false
        default:
            return true
        }
    }
}

/// Assigns stable, consecutive PDF object numbers and prevents duplicate objects
/// via a logical key (e.g. the same font on several pages).
final class PdfObjectRegistry {
    private var byKey: [String: Int] = [:]
    private var last = 0

    /// The last assigned object number.
    var lastObjectNumber: Int { last }

    /// Reserves the next object number.
    func reserve() -> Int {
        last += 1
        return last
    }

    /// Returns the object number for a key, if present.
    func tryGet(_ key: String) -> Int? { byKey[key] }

    /// Returns the existing object number for the key or creates it via `create`
    /// and remembers it.
    func getOrAdd(_ key: String, _ create: () -> Int) -> Int {
        if let existing = byKey[key] { return existing }
        let objectNumber = create()
        byKey[key] = objectNumber
        return objectNumber
    }
}

/// Manages the resources of a PDF document and assigns stable names
/// (`F1`, `Im1`, `GS1`). Equal keys yield the same name.
final class PdfResourceManager {
    private struct Entry { let name: String; let objectNumber: Int }

    private var fonts: [Entry] = []
    private var images: [Entry] = []
    private var extGStates: [Entry] = []
    private var shadings: [Entry] = []
    private var patterns: [Entry] = []
    private var patternNames: [String: String] = [:]
    private var shadingNames: [String: String] = [:]
    private var fontNames: [String: String] = [:]
    private var imageNames: [String: String] = [:]
    private var extGStateNames: [String: String] = [:]

    func addFont(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &fonts, &fontNames, "F")
    }

    func addImage(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &images, &imageNames, "Im")
    }

    func addExtGState(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &extGStates, &extGStateNames, "GS")
    }

    /// A form XObject (an SVG transparency group); forms live in the XObject group.
    func addForm(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &images, &imageNames, "Fm")
    }

    func addPattern(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &patterns, &patternNames, "P")
    }

    func addShading(_ key: String, _ objectNumber: Int) -> String {
        add(key, objectNumber, &shadings, &shadingNames, "Sh")
    }

    /// Writes the resource dictionary with every resource (for forms and appearance streams).
    func write(_ tokens: PdfTokenWriter) { write(tokens, images) }

    /// Writes the resource dictionary of a page: the resources registered so far, and of the images and forms only those
    /// its content draws, so that a page taken out on its own does not carry the pictures of the others.
    func writePage(_ tokens: PdfTokenWriter, _ content: [UInt8]) {
        // shortcut: a form drawn on the page still points at the shared dictionary with every image; split it if SVG pages get extracted often.
        write(tokens, images.isEmpty ? [] : images.filter { Self.drawnXObjects(content).contains($0.name) })
    }

    /// The names in `/Im1 Do` and `/Fm2 Do` (the pattern `/((?:Im|Fm)\d+)\s+Do\b` read over Latin-1), scanned on the bytes:
    /// turning every page into a string for a regular expression was a sixth of writing a long document.
    static func drawnXObjects(_ content: [UInt8]) -> Set<String> {
        func isSpace(_ byte: UInt8) -> Bool { (0x09...0x0D).contains(byte) || byte == 0x20 || byte == 0x85 || byte == 0xA0 }
        func isWord(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F
                || byte == 0xAA || byte == 0xB5 || byte == 0xBA || (byte >= 0xC0 && byte != 0xD7 && byte != 0xF7)
        }
        var names = Set<String>()
        var index = 0
        while index + 3 < content.count {
            guard content[index] == 0x2F,
                  (content[index + 1] == 0x49 && content[index + 2] == 0x6D) || (content[index + 1] == 0x46 && content[index + 2] == 0x6D)
            else {
                index += 1
                continue
            }
            var end = index + 3
            while end < content.count, (0x30...0x39).contains(content[end]) { end += 1 }
            var after = end
            while after < content.count, isSpace(content[after]) { after += 1 }
            if end > index + 3, after > end, after + 1 < content.count, content[after] == 0x44, content[after + 1] == 0x6F {
                // \b of ICU passes over a soft hyphen (a format character), and finds no boundary when only those follow.
                var next = after + 2
                while next < content.count, content[next] == 0xAD { next += 1 }
                if next == content.count ? next == after + 2 : !isWord(content[next]) {
                    names.insert(String(decoding: content[(index + 1)..<end], as: UTF8.self))
                }
            }
            index = end
        }
        return names
    }

    private func write(_ tokens: PdfTokenWriter, _ xObjects: [Entry]) {
        tokens.writeDictionary { resources in
            Self.writeGroup(resources, "Font", fonts)
            Self.writeGroup(resources, "XObject", xObjects)
            Self.writeGroup(resources, "ExtGState", extGStates)
            Self.writeGroup(resources, "Shading", shadings)
            Self.writeGroup(resources, "Pattern", patterns)
        }
    }

    private func add(
        _ key: String, _ objectNumber: Int, _ entries: inout [Entry],
        _ names: inout [String: String], _ prefix: String
    ) -> String {
        if let existing = names[key] { return existing }
        let name = prefix + String(entries.count + 1)
        entries.append(Entry(name: name, objectNumber: objectNumber))
        names[key] = name
        return name
    }

    private static func writeGroup(_ tokens: PdfTokenWriter, _ groupName: String, _ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        tokens.writeName(groupName)
        tokens.writeDictionary { group in
            for entry in entries {
                group.writeName(entry.name)
                group.writeReference(entry.objectNumber)
            }
        }
    }
}

/// Writes a PDF 1.7: header, indirect objects, streams and the classic
/// cross-reference table. Records all byte offsets of the objects.
/// Where PDF objects are written: a new file (`PdfFileWriter`) or an incremental update.
protocol PdfObjectSink {
    func writeObject(_ objectNumber: Int, _ body: (PdfTokenWriter) -> Void)
    func writeStreamObject(_ objectNumber: Int, _ data: [UInt8], _ extraDictionary: String?)
}

final class PdfFileWriter: PdfObjectSink {
    private static let binaryComment: [UInt8] = [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]

    let tokens = PdfTokenWriter()
    let registry = PdfObjectRegistry()
    private var offsets: [Int] = [0]
    private let start: Int
    private var security: PdfStandardSecurity?
    private var encryptObject = -1
    /// A layout pass only counts: its output is never read, so it is not kept in memory.
    private let counting: Bool

    init(counting: Bool = false) {
        self.counting = counting
        start = tokens.position
        tokens.writeRaw("%PDF-1.7\n")
        tokens.bytes.append(contentsOf: Self.binaryComment)
    }

    /// The written bytes.
    var data: [UInt8] { tokens.bytes }

    /// Takes the bytes of another finished file, written in place of this unused one.
    func adopt(_ other: PdfFileWriter) {
        tokens.bytes = other.tokens.bytes
    }

    var position: Int { tokens.position - start }

    /// Enables encryption of strings and streams (phase AD). The `/Encrypt`
    /// dictionary itself is exempt; it must have been reserved beforehand.
    func enableEncryption(_ security: PdfStandardSecurity, encryptObjectNumber: Int) {
        self.security = security
        self.encryptObject = encryptObjectNumber
        tokens.security = security
    }

    /// Reserves an object number.
    func reserveObject() -> Int { registry.reserve() }

    /// Writes an indirect object and remembers its offset.
    func writeObject(_ objectNumber: Int, _ body: (PdfTokenWriter) -> Void) {
        ensureSlot(objectNumber)
        offsets[objectNumber] = position

        let previousObject = tokens.objectNumber
        let previousSuppression = tokens.suppressEncryption
        tokens.objectNumber = objectNumber
        tokens.suppressEncryption = security == nil || objectNumber == encryptObject
        tokens.writeRaw(String(objectNumber) + " 0 obj\n")
        body(tokens)
        tokens.writeRaw("\nendobj\n")
        tokens.objectNumber = previousObject
        tokens.suppressEncryption = previousSuppression
        if counting { tokens.discard() }
    }

    /// Writes a stream object (e.g. content or image data).
    func writeStreamObject(_ objectNumber: Int, _ data: [UInt8], _ extraDictionary: String? = nil) {
        ensureSlot(objectNumber)
        offsets[objectNumber] = position

        let payload: [UInt8]
        if let security, objectNumber != encryptObject {
            payload = security.encrypt(data, objectNumber: objectNumber)
        } else {
            payload = data
        }
        writeStreamObjectCore(objectNumber, payload, extraDictionary)
    }

    private func writeStreamObjectCore(_ objectNumber: Int, _ data: [UInt8], _ extraDictionary: String?) {
        tokens.writeRaw(String(objectNumber) + " 0 obj\n")
        tokens.writeRaw(
            "<< /Length " + String(data.count)
                + (extraDictionary == nil ? "" : " " + extraDictionary!)
                + " >>\nstream\n")
        tokens.bytes.append(contentsOf: data)
        tokens.writeRaw("\nendstream\nendobj\n")
        if counting { tokens.discard() }
    }

    /// Writes the xref table and returns its byte offset (for `startxref`).
    func writeCrossReferenceTable() -> Int {
        let offset = position
        tokens.writeRaw("xref\n")
        tokens.writeRaw("0 " + String(offsets.count) + "\n")
        tokens.writeRaw("0000000000 65535 f \n")
        for index in 1..<offsets.count {
            tokens.writeRaw(String(format: "%010d", offsets[index]) + " 00000 n \n")
        }
        return offset
    }

    /// Writes trailer, startxref and the EOF marker.
    func writeTrailer(
        rootObjectNumber: Int, infoObjectNumber: Int?, crossReferenceOffset: Int,
        idOriginal: [UInt8]? = nil, idChanging: [UInt8]? = nil,
        encryptObjectNumber: Int? = nil
    ) {
        tokens.writeRaw("trailer\n")
        tokens.writeDictionary { writer in
            writer.writeName("Size")
            writer.writeInteger(Int64(offsets.count))
            writer.writeName("Root")
            writer.writeReference(rootObjectNumber)
            if let info = infoObjectNumber {
                writer.writeName("Info")
                writer.writeReference(info)
            }
            if let encrypt = encryptObjectNumber {
                writer.writeName("Encrypt")
                writer.writeReference(encrypt)
            }
            if let idOriginal, let idChanging {
                writer.writeName("ID")
                writer.writeArray { array in
                    array.writeHexString(idOriginal)
                    array.writeHexString(idChanging)
                }
            }
        }
        tokens.writeRaw("\nstartxref\n")
        tokens.writeRaw(String(crossReferenceOffset) + "\n")
        tokens.writeRaw("%%EOF\n")
    }

    /// Writes the xref table and trailer; the file is complete afterwards.
    func complete(
        rootObjectNumber: Int, infoObjectNumber: Int? = nil,
        idOriginal: [UInt8]? = nil, idChanging: [UInt8]? = nil,
        encryptObjectNumber: Int? = nil
    ) {
        let offset = writeCrossReferenceTable()
        writeTrailer(
            rootObjectNumber: rootObjectNumber, infoObjectNumber: infoObjectNumber,
            crossReferenceOffset: offset, idOriginal: idOriginal, idChanging: idChanging,
            encryptObjectNumber: encryptObjectNumber)
    }

    private func ensureSlot(_ objectNumber: Int) {
        while offsets.count <= objectNumber {
            offsets.append(0)
        }
    }
}

extension PdfTokenWriter {
    /// Writes a name read from a file.
    func writeParsedName(_ name: String) { writeName(name) }

    /// Writes a number from a foreign file without rounding it to the writer's precision.
    func writeExactNumber(_ value: Double) {
        guard value.isFinite else { writeRaw("0 "); return }
        if value == value.rounded(), abs(value) < 1e15 {
            writeRaw(String(Int64(value)) + " ")
        } else {
            // PDF has no exponent notation; 15 significant digits are what a PDF carries.
            writeRaw(PdfFormat.number(value, decimals: 15) + " ")
        }
    }
}

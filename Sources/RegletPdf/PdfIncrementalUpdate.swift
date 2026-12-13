import Foundation
import RegletCore

/// Appends a revision to an existing PDF (ISO 32000-1, 7.5.6): new and replaced objects, a
/// cross-reference section that lists only them, and a trailer with `/Prev`. The bytes of the earlier
/// revisions stay untouched, so a signature over them keeps its value. In an encrypted file the appended strings and
/// streams are encrypted with its key and method (ADR-0052).
final class PdfIncrementalUpdate: PdfObjectSink {
    private let encryptor: PdfDecryptor?
    private let file: PdfFile
    private let existing: [UInt8]
    private var objects: [(number: Int, body: [UInt8])] = []
    private var offsets: [Int: Int] = [:]
    private var next: Int
    private var bytes = 0
    private var overflow: String?
    private let previousOffset: Int

    init(_ file: PdfFile, _ existing: [UInt8]) throws {
        guard case .reference? = file.trailer["Root"] else {
            throw RegletError.validation("PDF catalog is missing.")
        }
        self.file = file
        encryptor = file.isEncrypted ? try file.encryptor() : nil
        self.existing = existing
        // Above every object the file has: /Size may be missing (a rebuilt trailer) or smaller than the cross-reference
        // table, and a new object with a number in use would replace that object.
        var size = 1
        if case let .integer(given)? = file.trailer["Size"] { size = Int(clamping: given) }
        let first = max(size, file.highestObjectNumber + 1)
        if first > Int(Int32.max) - 1_000_000 {
            throw RegletError.validation("The PDF leaves no free object numbers; an incremental update is not possible.")
        }
        next = first
        previousOffset = try Self.findStartXref(existing)
    }

    /// Reserves a new object number.
    func reserve() -> Int {
        if next == Int(Int32.max) {
            overflow = overflow ?? "The update needs more objects than a PDF can have."
            return next
        }
        defer { next += 1 }
        return next
    }

    /// Keeps an object; the update as a whole is bounded like a decoded stream, whatever the file asks for. Past the
    /// limit nothing more is kept and `complete()` throws (the sink's writes cannot).
    private func add(_ number: Int, _ body: [UInt8]) {
        guard overflow == nil else { return }
        bytes += body.count
        if bytes > ReaderGuard.maxDecodedBytes {
            overflow = "The update of the PDF exceeds the size limit."
            return
        }
        objects.append((number, body))
    }

    func writeObject(_ number: Int, _ body: (PdfTokenWriter) -> Void) {
        let tokens = PdfTokenWriter()
        tokens.writeRaw("\(number) 0 obj\n")
        tokens.security = encryptor
        tokens.objectNumber = number
        tokens.suppressEncryption = encryptor == nil
        body(tokens)
        tokens.suppressEncryption = true
        tokens.writeRaw("\nendobj\n")
        add(number, tokens.bytes)
    }

    /// An object whose body is already serialised.
    func writeRawObject(_ number: Int, _ body: [UInt8]) throws {
        if encryptor != nil {
            throw RegletError.validation("A prepared object cannot be appended to an encrypted PDF; its strings would not be encrypted.")
        }
        add(number, Array("\(number) 0 obj\n".utf8) + body + Array("\nendobj\n".utf8))
    }

    func writeStreamObject(_ number: Int, _ plain: [UInt8], extraDictionary: String? = nil) {
        let data = encryptor?.encryptStream(plain, objectNumber: number) ?? plain
        let extra = extraDictionary.map { " " + $0 } ?? ""
        add(number, Array("\(number) 0 obj\n<< /Length \(data.count)\(extra) >>\nstream\n".utf8)
                + data + Array("\nendstream\nendobj\n".utf8))
    }

    func writeStreamObject(_ objectNumber: Int, _ data: [UInt8], _ extraDictionary: String?) {
        writeStreamObject(objectNumber, data, extraDictionary: extraDictionary)
    }

    /// The offset an object had in the result of `complete()`.
    func offsetOf(_ number: Int) throws -> Int {
        guard let offset = offsets[number] else {
            throw RegletError.validation("The update does not write object \(number).")
        }
        return offset
    }

    /// The file with the revision appended.
    func complete() throws -> [UInt8] {
        if let overflow { throw RegletError.validation(overflow) }
        var output = existing
        if let last = output.last, last != UInt8(ascii: "\n") { output.append(UInt8(ascii: "\n")) }

        var sorted: [Int: Int] = [:]
        for (number, body) in objects {
            sorted[number] = output.count
            offsets[number] = output.count
            output += body
        }
        let crossReference = output.count
        let tokens = PdfTokenWriter()
        tokens.writeRaw("xref\n")
        for number in sorted.keys.sorted() {
            tokens.writeRaw("\(number) 1\n" + String(format: "%010d", sorted[number]!) + " 00000 n \n")
        }
        tokens.writeRaw("trailer\n")
        tokens.writeDictionary { writer in
            writer.writeName("Size"); writer.writeInteger(Int64(max(next, (sorted.keys.max() ?? 0) + 1)))
            writer.writeName("Root"); PdfValueWriter.write(writer, file.trailer["Root"]!)
            if let info = file.trailer["Info"] { writer.writeName("Info"); PdfValueWriter.write(writer, info) }
            if let encrypt = file.trailer["Encrypt"] { writer.writeName("Encrypt"); PdfValueWriter.write(writer, encrypt) }
            if let id = file.trailer["ID"] { writer.writeName("ID"); PdfValueWriter.write(writer, id) }
            writer.writeName("Prev"); writer.writeInteger(Int64(previousOffset))
        }
        tokens.writeRaw("\nstartxref\n\(crossReference)\n%%EOF\n")
        return output + tokens.bytes
    }

    private static func findStartXref(_ data: [UInt8]) throws -> Int {
        let marker = Array("startxref".utf8)
        var index = data.count - marker.count
        while index >= 0 {
            if Array(data[index..<index + marker.count]) == marker {
                var position = index + marker.count
                while position < data.count, data[position] <= 32 { position += 1 }
                let start = position
                while position < data.count, data[position] >= 48, data[position] <= 57 { position += 1 }
                if position > start, let value = Int(String(decoding: data[start..<position], as: UTF8.self)) {
                    return value
                }
            }
            index -= 1
        }
        throw RegletError.validation("The PDF has no startxref; an incremental update is not possible.")
    }
}

/// Writes a parsed `PdfValue` back as PDF syntax (an object copied into a new revision).
enum PdfValueWriter {
    static func write(_ writer: PdfTokenWriter, _ value: PdfValue) {
        switch value {
        case .null: writer.writeNull()
        case let .boolean(flag): writer.writeBoolean(flag)
        case let .integer(number): writer.writeInteger(number)
        case let .real(number): writer.writeRaw(real(number) + " ")
        case let .string(bytes): writer.writeLiteralString(bytes)
        case let .name(name): writer.writeName(name)
        case let .reference(number): writer.writeReference(number)
        case let .array(items): writer.writeArray { inner in for item in items { write(inner, item) } }
        case let .dictionary(dictionary): writeDictionary(writer, dictionary)
        case let .stream(stream): writeDictionary(writer, stream.dictionary)
        }
    }

    static func writeDictionary(_ writer: PdfTokenWriter, _ dictionary: PdfDictionary, skipping skipped: Set<String> = []) {
        writer.writeDictionary { inner in
            for key in dictionary.entries.keys.sorted() where !skipped.contains(key) {
                inner.writeName(key)
                write(inner, dictionary.entries[key]!)
            }
        }
    }

    private static func real(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty || text == "-" ? "0" : text
    }
}

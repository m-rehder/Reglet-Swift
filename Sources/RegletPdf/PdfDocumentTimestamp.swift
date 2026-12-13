import Foundation
import RegletCore
import RegletCrypto

/// Adds a document timestamp (RFC 3161, `ETSI.RFC3161`) to a PDF (OF-E03, PAdES B-LTA): an
/// incremental update with a hidden signature field whose value is a time-stamp token over the whole
/// file before it. Earlier signatures stay valid.
public enum PdfDocumentTimestamp {
    private static let byteRangeDigits = 12
    private static let reservedSize = 16_384

    /// Returns the PDF with a document timestamp appended.
    /// - Throws: `RegletError.validation` if the PDF is invalid or encrypted or the authority refuses;
    ///   `RegletError.invalidArgument` without a configured authority.
    public static func add(
        to pdf: [UInt8], timestamp: PdfTimestampOptions, options: PdfReadOptions = .default
    ) throws -> [UInt8] {
        guard timestamp.isConfigured else {
            throw RegletError.invalidArgument("The timestamp has neither a responder nor a URL.")
        }
        return try ReaderGuard.run("PDF") { try build(pdf, timestamp, options) }
    }

    private static func build(_ data: [UInt8], _ timestamp: PdfTimestampOptions, _ options: PdfReadOptions) throws -> [UInt8] {
        let file = try PdfFile.load(data, password: options.password)
        let update = try PdfIncrementalUpdate(file, data)
        let fieldObject = update.reserve()
        let timestampObject = update.reserve()

        // The placeholders of the byte range and of the token are patched after the file is complete
        // (the range covers the cross-reference section too).
        let body = PdfTokenWriter()
        var byteRangeOffset = 0, contentsStart = 0, contentsEnd = 0
        let zeros = String(repeating: "0", count: byteRangeDigits)
        body.writeDictionary { dictionary in
            dictionary.writeName("Type"); dictionary.writeName("DocTimeStamp")
            dictionary.writeName("Filter"); dictionary.writeName("Adobe.PPKLite")
            dictionary.writeName("SubFilter"); dictionary.writeName("ETSI.RFC3161")
            dictionary.writeName("ByteRange")
            byteRangeOffset = body.position
            body.writeRaw("[0 \(zeros) \(zeros) \(zeros)]")
            dictionary.writeName("Contents")
            contentsStart = body.position + 1 // after "<"
            body.writeRaw("<" + String(repeating: "0", count: reservedSize * 2) + ">")
            contentsEnd = body.position + 1 // after ">"
        }
        try update.writeRawObject(timestampObject, body.bytes)

        // The field that carries the timestamp, and the revisions of the page and the catalog.
        let (pageNumber, page) = try firstPage(file)
        writeField(update, fieldObject, timestampObject, nextFieldName(file))
        writePageAnnotation(update, fieldObject, pageNumber, page, file)
        try writeAcroFormField(update, fieldObject, file)

        var result = try update.complete()
        let objectStart = try update.offsetOf(timestampObject) + "\(timestampObject) 0 obj\n".utf8.count
        // The gap is the whole contents string including "<" and ">", as in a signature.
        let start = objectStart + contentsStart - 1
        let end = objectStart + contentsEnd - 1

        func digits(_ value: Int) -> String { String(format: "%0\(byteRangeDigits)d", value) }
        let range = Array("[0 \(digits(start)) \(digits(end)) \(digits(result.count - end))]".utf8)
        result.replaceSubrange((objectStart + byteRangeOffset)..<(objectStart + byteRangeOffset + range.count), with: range)

        // The authority hashes the file without the token.
        let signed = Array(result[0..<start]) + Array(result[end...])
        let token = try timestamp.authority().token(for: signed)
        let hex = Array(token.map { String(format: "%02X", $0) }.joined().utf8)
        guard hex.count <= reservedSize * 2 else {
            throw RegletError.write("The time-stamp token needs \(token.count) bytes, but only \(reservedSize) are reserved.")
        }
        let padded = hex + [UInt8](repeating: UInt8(ascii: "0"), count: reservedSize * 2 - hex.count)
        result.replaceSubrange((start + 1)..<(start + 1 + padded.count), with: padded)
        return result
    }

    private static func writeField(_ update: PdfIncrementalUpdate, _ field: Int, _ timestamp: Int, _ name: String) {
        update.writeObject(field) { tokens in
            tokens.writeDictionary { field in
                field.writeName("Type"); field.writeName("Annot")
                field.writeName("Subtype"); field.writeName("Widget")
                field.writeName("FT"); field.writeName("Sig")
                field.writeName("T"); tokens.writeLiteralString(name)
                field.writeName("V"); field.writeReference(timestamp)
                field.writeName("Rect")
                field.writeArray { rect in for _ in 0..<4 { rect.writeInteger(0) } }
                // Hidden: the timestamp has no visible appearance.
                field.writeName("F"); field.writeInteger(2)
            }
        }
    }

    private static func writePageAnnotation(
        _ update: PdfIncrementalUpdate, _ field: Int, _ pageNumber: Int, _ page: PdfDictionary, _ file: PdfFile
    ) {
        update.writeObject(pageNumber) { tokens in
            tokens.writeDictionary { rewritten in
                for name in page.entries.keys.sorted() where name != "Annots" {
                    rewritten.writeName(name)
                    PdfValueWriter.write(rewritten, page.entries[name]!)
                }
                rewritten.writeName("Annots")
                rewritten.writeArray { annots in
                    if let existing = try? file.array(page["Annots"]) {
                        for item in existing { PdfValueWriter.write(annots, item) }
                    }
                    annots.writeReference(field)
                }
            }
        }
    }

    private static func writeAcroFormField(_ update: PdfIncrementalUpdate, _ field: Int, _ file: PdfFile) throws {
        guard case let .reference(root)? = file.trailer["Root"], let catalog = try file.dictionary(file.trailer["Root"]) else {
            throw RegletError.validation("PDF catalog is missing.")
        }
        let acroForm = try file.dictionary(catalog["AcroForm"])
        let existing = try acroForm.flatMap { try file.array($0["Fields"]) } ?? []
        update.writeObject(root) { tokens in
            tokens.writeDictionary { rewritten in
                for name in catalog.entries.keys.sorted() where name != "AcroForm" {
                    rewritten.writeName(name)
                    PdfValueWriter.write(rewritten, catalog.entries[name]!)
                }
                rewritten.writeName("AcroForm")
                rewritten.writeDictionary { form in
                    if let acroForm {
                        for name in acroForm.entries.keys.sorted() where name != "Fields" {
                            form.writeName(name)
                            PdfValueWriter.write(form, acroForm.entries[name]!)
                        }
                    }
                    form.writeName("Fields")
                    form.writeArray { fields in
                        for item in existing { PdfValueWriter.write(fields, item) }
                        fields.writeReference(field)
                    }
                }
            }
        }
    }

    /// The first page of the page tree (object number and dictionary).
    private static func firstPage(_ file: PdfFile) throws -> (Int, PdfDictionary) {
        guard let catalog = try file.dictionary(file.trailer["Root"]), case let .reference(pages)? = catalog["Pages"] else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }
        var visited = Set<Int>()
        func walk(_ number: Int, _ depth: Int) throws -> (Int, PdfDictionary)? {
            guard depth < 64, visited.insert(number).inserted, let node = try file.dictionary(.reference(number)) else { return nil }
            if let kids = try file.array(node["Kids"]) {
                for kid in kids {
                    if case let .reference(child) = kid, let found = try walk(child, depth + 1) { return found }
                }
                return nil
            }
            return (number, node)
        }
        guard let first = try walk(pages, 0) else {
            throw RegletError.validation("The PDF has no page to carry the timestamp field.")
        }
        return first
    }

    private static func nextFieldName(_ file: PdfFile) -> String {
        var names = Set<String>()
        if let catalog = try? file.dictionary(file.trailer["Root"]),
           let acroForm = try? file.dictionary(catalog["AcroForm"]),
           let fields = try? file.array(acroForm["Fields"]) {
            for item in fields {
                if let field = try? file.dictionary(item), case let .string(bytes)? = try? file.resolve(field["T"]) {
                    names.insert(PdfTextString.decode(bytes))
                }
            }
        }
        var index = 1
        while names.contains("Timestamp\(index)") { index += 1 }
        return "Timestamp\(index)"
    }
}

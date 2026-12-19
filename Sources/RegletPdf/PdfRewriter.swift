import RegletCore

/// Rewrites a PDF while preserving the whole reachable object graph (phase AF, AF15) and optionally
/// replaces the document metadata (AF16). Unlike `PdfPageOperations` the catalog is copied as is, so
/// outlines, name trees, metadata and forms survive; the output is normalised (classic xref, filters
/// kept). An encrypted source is decrypted with the password from the options and the output is
/// **not** re-encrypted.
public enum PdfRewriter {
    /// Reads `source` and writes an equivalent, normalised PDF. Signatures do not survive the rewrite: their values are
    /// left out and the signature fields stay empty.
    /// - Throws: `RegletError.validation` if the PDF is invalid or the password is wrong or missing.
    public static func rewrite(_ source: [UInt8], options: PdfReadOptions = .default) throws -> [UInt8] {
        try rewriteCore(source, metadata: nil, options: options)
    }

    /// Writes a normalised PDF with the Info dictionary and the catalog's XMP metadata replaced by
    /// `metadata`; everything else is preserved.
    public static func rewrite(
        _ source: [UInt8], metadata: DocumentMetadata, options: PdfReadOptions = .default
    ) throws -> [UInt8] {
        try rewriteCore(source, metadata: metadata, options: options)
    }

    private static func rewriteCore(
        _ data: [UInt8], metadata: DocumentMetadata?, options: PdfReadOptions
    ) throws -> [UInt8] {
        try ReaderGuard.run("PDF") {
            let file = try PdfFile.load(data, password: options.password)
            guard case let .reference(root)? = file.trailer["Root"] else {
                throw RegletError.validation("PDF catalog is missing.")
            }
            guard let catalog = try file.dictionary(.reference(root)), catalog["Pages"] != nil else {
                throw RegletError.validation("PDF catalog or page tree is missing.")
            }
            var xmpOldNumber: Int?
            if case let .reference(number)? = catalog["Metadata"] { xmpOldNumber = number }
            var infoOldNumber: Int?
            if case let .reference(number)? = file.trailer["Info"] { infoOldNumber = number }

            let writer = PdfFileWriter()
            var map: [Int: Int] = [:]
            var queue: [(newNumber: Int, oldNumber: Int)] = []
            let newObject = Int.min

            func copyReference(_ oldNumber: Int) -> Int {
                if let existing = map[oldNumber] { return existing }
                let newNumber = writer.reserveObject()
                map[oldNumber] = newNumber
                queue.append((newNumber, oldNumber))
                return newNumber
            }
            func remap(_ value: PdfValue) -> PdfValue {
                ReaderGuard.ensureStack()
                switch value {
                case let .reference(number): return .reference(copyReference(number))
                case let .array(items): return .array(items.map(remap))
                case let .dictionary(dictionary): return .dictionary(remapDictionary(dictionary))
                case let .stream(stream): return .stream(PdfStreamValue(dictionary: remapDictionary(stream.dictionary), raw: stream.raw))
                default: return value
                }
            }
            func remapDictionary(_ dictionary: PdfDictionary) -> PdfDictionary {
                // Sorted keys keep the references numbered, and so the output, the same on every run.
                var entries: [String: PdfValue] = [:]
                for key in dictionary.entries.keys.sorted() where !PdfPageOperations.isBrokenSignature(file, dictionary, key, dictionary.entries[key]!) {
                    entries[key] = remap(dictionary.entries[key]!)
                }
                return PdfDictionary(entries)
            }

            let newRoot = copyReference(root)
            var newInfo: Int?
            if metadata != nil {
                if let infoOldNumber {
                    newInfo = copyReference(infoOldNumber)
                } else {
                    newInfo = writer.reserveObject()
                    queue.append((newInfo!, newObject))
                }
            } else if let infoOldNumber {
                newInfo = copyReference(infoOldNumber)
            }

            var index = 0
            while index < queue.count {
                let (newNumber, oldNumber) = queue[index]
                index += 1
                if let metadata, oldNumber == newObject || oldNumber == infoOldNumber {
                    writer.writeObject(newNumber) { PdfDocumentBuilder.writeInfo($0, metadata) }
                    continue
                }
                if let metadata, oldNumber == xmpOldNumber {
                    writer.writeStreamObject(
                        newNumber, PdfDocumentBuilder.buildXmp(metadata, try PdfAIdentity.conformance(file), try PdfAIdentity.claimsPdfUA(file)),
                        "/Type /Metadata /Subtype /XML")
                    continue
                }
                let remapped = remap(try file.getObject(oldNumber))
                if case let .stream(stream) = remapped {
                    writer.writeStreamObject(newNumber, stream.raw, PdfPageOperations.serializeDictionary(stream.dictionary))
                } else {
                    writer.writeObject(newNumber) { PdfPageOperations.writeValue($0, remapped) }
                }
            }

            let id = PdfAIdentity.fileId(file)
            writer.complete(rootObjectNumber: newRoot, infoObjectNumber: newInfo, idOriginal: id.original, idChanging: id.changing)
            return writer.data
        }
    }
}

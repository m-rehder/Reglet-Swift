import RegletCore
import RegletPdf

/// PDF files: the header, the end-of-file marker, the cross-references read as the file states them (no
/// repair), every object offset landing on its object header, and a trailer whose /Root is the catalog and
/// whose /Size covers every object; then the structure (`PdfStructure`). Readers repair such faults silently
/// or with a prompt; Acrobat asks to save the repaired file. An encrypted file gets the first part only (its
/// objects need the password).
enum PdfValidator {
    private static let file = "[file]"

    static func looksLikePdf(_ data: [UInt8]) -> Bool { indexOf(data, Array("%PDF-".utf8), 0, min(data.count, 1024)) != nil }

    static func validate(_ data: [UInt8], _ issues: IssueList, _ isCancelled: () -> Bool) throws -> String {
        issues.format = "PDF"
        if let header = indexOf(data, Array("%PDF-".utf8), 0, min(data.count, 1024)), header > 0 {
            try issues.warning(file, nil, "The header %PDF- starts at byte \(header), not at the start of the file.")
        }
        if indexOf(data, Array("%%EOF".utf8), max(0, data.count - 1024), data.count) == nil {
            try issues.error(file, nil, "There is no %%EOF marker in the last 1024 bytes; the file may be truncated.")
        }
        let references: (offsets: [Int: Int], compressed: [Int: (container: Int, index: Int)], trailer: PdfDictionary)
        do {
            references = try PdfFile.readCrossReferencesStrict(data)
        } catch {
            try issues.error(file, nil, "The cross-reference data cannot be read (readers have to rebuild it): \(PackageXml.message(error))")
            return "PDF"
        }
        for (number, offset) in references.offsets.sorted(by: { $0.key < $1.key }) where number != 0 {
            try DocumentValidator.checkCancelled(isCancelled)
            if !isObjectHeader(data, offset, number) {
                try issues.error("object \(number)", nil, "The cross-reference offset \(offset) does not point to the header '\(number) … obj'.")
            }
        }
        for (number, entry) in references.compressed.sorted(by: { $0.key < $1.key }) where references.offsets[entry.container] == nil {
            try issues.error("object \(number)", nil, "The object stream \(entry.container) that holds it has no cross-reference entry.")
        }
        let trailer = references.trailer
        let highest = (Array(references.offsets.keys) + Array(references.compressed.keys)).max() ?? 0
        if case let .integer(size)? = trailer["Size"] {
            if size <= Int64(highest) { try issues.error("trailer", nil, "The trailer's /Size \(size) does not cover object \(highest).") }
        } else {
            try issues.error("trailer", nil, "The trailer has no /Size.")
        }
        guard trailer["Root"] != nil else {
            try issues.error("trailer", nil, "The trailer has no /Root (document catalog).")
            return "PDF"
        }
        // The catalog of an encrypted file needs the password; its structure was checked above.
        if trailer["Encrypt"] != nil { return "PDF" }
        do {
            let pdf = try PdfFile.load(data)
            guard try pdf.name(try pdf.dictionary(trailer["Root"])?["Type"]) == "Catalog" else {
                try issues.error("trailer", nil, "/Root is not a dictionary of /Type /Catalog.")
                return "PDF"
            }
            try PdfStructure.check(data, pdf, references.offsets, trailer, issues, isCancelled)
        } catch let full as IssueList.Full {
            throw full
        } catch let cancelled as DocumentValidator.Cancelled {
            throw cancelled
        } catch {
            try issues.error("trailer", nil, "The document catalog cannot be read: \(PackageXml.message(error))")
        }
        return "PDF"
    }

    /// Whether `number generation obj` starts at the offset (white space before it allowed).
    private static func isObjectHeader(_ data: [UInt8], _ offset: Int, _ number: Int) -> Bool {
        var index = offset
        guard index >= 0 else { return false }
        while index < data.count && isWhite(data[index]) { index += 1 }
        let expected = Array(String(number).utf8)
        guard index + expected.count <= data.count, Array(data[index..<(index + expected.count)]) == expected else { return false }
        index += expected.count
        guard index < data.count, isWhite(data[index]) else { return false }
        while index < data.count && isWhite(data[index]) { index += 1 }
        let digits = index
        while index < data.count && (0x30...0x39).contains(data[index]) { index += 1 }
        guard index > digits else { return false }
        while index < data.count && isWhite(data[index]) { index += 1 }
        return index + 3 <= data.count && Array(data[index..<(index + 3)]) == Array("obj".utf8)
    }

    static func isWhite(_ value: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(value) }

    static func indexOf(_ data: [UInt8], _ pattern: [UInt8], _ start: Int, _ end: Int) -> Int? {
        guard !pattern.isEmpty, end - start >= pattern.count else { return nil }
        var index = start
        while index + pattern.count <= end {
            if data[index] == pattern[0] && data[index..<(index + pattern.count)].elementsEqual(pattern) { return index }
            index += 1
        }
        return nil
    }
}



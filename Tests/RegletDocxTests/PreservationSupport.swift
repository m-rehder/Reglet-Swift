import Foundation
import RegletCore
import RegletDocx

/// AF02: classification of a package part between an original and a rewritten
/// document. A `removed` part is data loss.
enum PackagePartStatus: Equatable {
    case unchanged
    case changed
    case added
    case removed
}

struct PackagePartDiff: Equatable {
    let name: String
    let status: PackagePartStatus
}

/// AF02: compares the package parts of an original and a rewritten document
/// (the acceptance tool for the preserving round trip).
enum PreservationDiff {
    static func compare(_ original: [UInt8], _ rewritten: [UInt8]) -> [PackagePartDiff] {
        guard isZip(original), isZip(rewritten) else {
            return [PackagePartDiff(name: "<document>", status: original == rewritten ? .unchanged : .changed)]
        }
        return comparePackages(original, rewritten)
    }

    static func losses(_ differences: [PackagePartDiff]) -> [PackagePartDiff] {
        differences.filter { $0.status == .removed }
    }

    private static func comparePackages(_ original: [UInt8], _ rewritten: [UInt8]) -> [PackagePartDiff] {
        let before = readParts(original)
        let after = readParts(rewritten)
        let names = Set(before.keys).union(after.keys).sorted()
        var result: [PackagePartDiff] = []
        for name in names {
            if before[name] == nil {
                result.append(PackagePartDiff(name: name, status: .added))
            } else if after[name] == nil {
                result.append(PackagePartDiff(name: name, status: .removed))
            } else {
                result.append(PackagePartDiff(
                    name: name, status: before[name] == after[name] ? .unchanged : .changed))
            }
        }
        return result
    }

    private static func readParts(_ package: [UInt8]) -> [String: [UInt8]] {
        guard let reader = try? ZipReader(package) else { return [:] }
        var parts: [String: [UInt8]] = [:]
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            // The comparison is by content; SHA-256 is unnecessary for tests.
            if let bytes = try? reader.read(entry) { parts[entry.name] = bytes }
        }
        return parts
    }

    private static func isZip(_ data: [UInt8]) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04
    }
}

/// Shared helpers for the preservation harness: write a model, read it back and
/// splice an extra part into a ZIP package (to model unmodelled content).
enum TestPackages {
    /// A representative document covering the model surface the readers support.
    static func sampleDocument() throws -> PortableDocument {
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("A"), TableCell("B")], isHeader: true),
            try TableRow(cells: [TableCell("1"), TableCell("2")]),
        ])
        let section = try Section(blocks: [
            Heading(.level1, inlines: [TextRun(text: "Heading")]),
            Paragraph(inlines: [TextRun(text: "Normal "), try TextRun(text: "bold", bold: true)]),
            TestLists.bullet([ListItem(Paragraph(TextRun(text: "item")))]),
            table,
            PageBreak(),
        ])
        return try PortableDocument(
            DocumentMetadata(title: "Title", author: "Author", language: "en-US"),
            sections: [section], numbering: TestLists.all)
    }

    static func writeDocx(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    static func readDocx(_ package: [UInt8]) throws -> PortableDocument {
        try DocxDocumentReader.read(package).document
    }

    /// Appends one extra part (unknown content for the reader).
    static func addPart(_ package: [UInt8], _ name: String, _ content: [UInt8]) throws -> [UInt8] {
        let reader = try ZipReader(package)
        let writer = ZipWriter()
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            try writer.add(entry.name, try reader.read(entry))
        }
        try writer.add(name, content)
        return writer.finalize()
    }

    static func readPart(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return bytes
    }

    static func replacePart(_ package: [UInt8], _ name: String, _ content: [UInt8]) throws -> [UInt8] {
        let reader = try ZipReader(package)
        let writer = ZipWriter()
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            try writer.add(entry.name, entry.name == name ? content : try reader.read(entry))
        }
        return writer.finalize()
    }

    /// Returns a copy with one block appended (a body change, so the body is
    /// regenerated).
    static func withAddedBlock(_ document: PortableDocument) throws -> PortableDocument {
        var sections = document.sections
        let section = sections[0]
        let blocks = try Section(
            blocks: section.blocks + [Paragraph(TextRun(text: "added"))],
            pageSize: section.pageSize, orientation: section.orientation, margins: section.margins,
            header: section.header, footer: section.footer, firstHeader: section.firstHeader,
            firstFooter: section.firstFooter, evenHeader: section.evenHeader,
            evenFooter: section.evenFooter, pageNumberStart: section.pageNumberStart,
            textColumns: section.textColumns)
        sections[0] = blocks
        return try document.with(sections: sections)
    }
}

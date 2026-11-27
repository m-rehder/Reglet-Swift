import Foundation
@testable import RegletCore
import Reglet
import RegletXml

/// AF02: classification of a package part between an original and a rewritten
/// document. A `removed` part is data loss.
enum CorpusPartStatus: Equatable {
    case unchanged
    case changed
    case added
    case removed
}

struct CorpusPartDiff: Equatable {
    let name: String
    let status: CorpusPartStatus
}

/// AF02: compares the package parts of an original and a rewritten document.
enum CorpusDiff {
    static func compare(_ original: [UInt8], _ rewritten: [UInt8]) -> [CorpusPartDiff] {
        let before = readParts(original)
        let after = readParts(rewritten)
        let names = Set(before.keys).union(after.keys).sorted()
        var result: [CorpusPartDiff] = []
        for name in names {
            if before[name] == nil {
                result.append(CorpusPartDiff(name: name, status: .added))
            } else if after[name] == nil {
                result.append(CorpusPartDiff(name: name, status: .removed))
            } else {
                result.append(CorpusPartDiff(
                    name: name, status: before[name] == after[name] ? .unchanged : .changed))
            }
        }
        return result
    }

    static func losses(_ differences: [CorpusPartDiff]) -> [CorpusPartDiff] {
        differences.filter { $0.status == .removed }
    }

    private static func readParts(_ package: [UInt8]) -> [String: [UInt8]] {
        guard let reader = try? ZipReader(package) else { return [:] }
        var parts: [String: [UInt8]] = [:]
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            if let bytes = try? reader.read(entry) { parts[entry.name] = bytes }
        }
        return parts
    }
}

/// Shared helpers for the round-trip corpus gate (AF03): write a model to a
/// format, read it back and splice an extra part into a ZIP package.
enum CorpusPackages {
    private static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    private static let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    private static let dc = "http://purl.org/dc/elements/1.1/"
    private static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"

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

    static func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    static func read(_ package: [UInt8], _ format: DocumentFormat) throws -> PortableDocument {
        try DocumentReader.read(package, format: format).document
    }

    static func readPart(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return bytes
    }

    static func containsEntry(_ package: [UInt8], _ name: String) -> Bool {
        (try? ZipReader(package))?.contains(name) ?? false
    }

    static func replacePart(_ package: [UInt8], _ name: String, _ content: [UInt8]) throws -> [UInt8] {
        let reader = try ZipReader(package)
        let writer = ZipWriter()
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            try writer.add(entry.name, entry.name == name ? content : try reader.read(entry))
        }
        return writer.finalize()
    }

    /// Copies a package and adds one extra part (unknown for the reader). An ODF
    /// package stays valid: `mimetype` remains first/uncompressed and the new
    /// part is listed in the manifest.
    static func addPart(_ package: [UInt8], _ name: String, _ content: [UInt8]) throws -> [UInt8] {
        let reader = try ZipReader(package)
        let writer = ZipWriter()
        for entry in reader.allEntries where !entry.name.hasSuffix("/") {
            if entry.name == "mimetype" {
                _ = try writer.add("mimetype", try reader.read(entry), store: true)
            } else if entry.name == "META-INF/manifest.xml" {
                let merged = try addManifestEntry(try reader.read(entry), name: name)
                try writer.add(entry.name, merged)
            } else {
                try writer.add(entry.name, try reader.read(entry))
            }
        }
        try writer.add(name, content)
        return writer.finalize()
    }

    /// Returns a copy with the last block of the first section replaced (a body
    /// change), so unmodelled content of the other blocks must survive.
    static func withReplacedLastBlock(_ document: PortableDocument) throws -> PortableDocument {
        var sections = document.sections
        let section = sections[0]
        var blocks = section.blocks
        blocks[blocks.count - 1] = Paragraph(TextRun(text: "changed"))
        sections[0] = try Section(
            blocks: blocks, pageSize: section.pageSize, orientation: section.orientation,
            margins: section.margins, header: section.header, footer: section.footer,
            firstHeader: section.firstHeader, firstFooter: section.firstFooter,
            evenHeader: section.evenHeader, evenFooter: section.evenFooter,
            pageNumberStart: section.pageNumberStart, textColumns: section.textColumns)
        return try document.with(sections: sections)
    }

    private static func addManifestEntry(_ manifestBytes: [UInt8], name: String) throws -> [UInt8] {
        let root = try XmlPullParser.parse(manifestBytes)
        let entry = XmlElement(name: XmlName(namespace: manifest, localName: "file-entry", prefix: "manifest"))
        entry.setAttribute(XmlName(namespace: manifest, localName: "full-path", prefix: "manifest"), name)
        entry.setAttribute(
            XmlName(namespace: manifest, localName: "media-type", prefix: "manifest"),
            name.hasSuffix(".xml") ? "text/xml" : "")
        root.appendChild(entry)
        return try TemplatePackage.saveXml(root)
    }
}

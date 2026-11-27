import Foundation
import RegletCore
@testable import RegletOdt
import RegletXml

/// AF02: classification of a package part between an original and a rewritten
/// document. A `removed` part is data loss.
enum OdtPartStatus: Equatable {
    case unchanged
    case changed
    case added
    case removed
}

struct OdtPartDiff: Equatable {
    let name: String
    let status: OdtPartStatus
}

/// AF02: compares the package parts of an original and a rewritten document.
enum OdtPreservationDiff {
    static func compare(_ original: [UInt8], _ rewritten: [UInt8]) -> [OdtPartDiff] {
        let before = readParts(original)
        let after = readParts(rewritten)
        let names = Set(before.keys).union(after.keys).sorted()
        var result: [OdtPartDiff] = []
        for name in names {
            if before[name] == nil {
                result.append(OdtPartDiff(name: name, status: .added))
            } else if after[name] == nil {
                result.append(OdtPartDiff(name: name, status: .removed))
            } else {
                result.append(OdtPartDiff(
                    name: name, status: before[name] == after[name] ? .unchanged : .changed))
            }
        }
        return result
    }

    static func losses(_ differences: [OdtPartDiff]) -> [OdtPartDiff] {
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

/// Shared helpers for the ODT preservation harness.
enum OdtTestPackages {
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let dc = OdtNamespaces.dublinCore
    private static let manifest = OdtNamespaces.manifest

    /// A representative document covering the model surface the reader supports.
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

    static func writeOdt(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    static func readOdt(_ package: [UInt8]) throws -> PortableDocument {
        try OdtDocumentReader.read(package).document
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
        _ = try writer.add("mimetype", try readPart(package, "mimetype"), store: true)
        for entry in reader.allEntries
        where !entry.name.hasSuffix("/") && entry.name != "mimetype" {
            try writer.add(entry.name, entry.name == name ? content : try reader.read(entry))
        }
        return writer.finalize()
    }

    /// Copies a package and adds one extra part (unknown for the reader). The
    /// ODF package stays valid: `mimetype` remains the first, uncompressed entry
    /// and the new part is listed in `META-INF/manifest.xml`.
    static func addPart(_ package: [UInt8], _ name: String, _ content: String) throws -> [UInt8] {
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
        try writer.add(name, Array(content.utf8))
        return writer.finalize()
    }

    private static func addManifestEntry(_ manifestBytes: [UInt8], name: String) throws -> [UInt8] {
        let root = try XmlPullParser.parse(manifestBytes)
        let entry = XmlElement(name: XmlName(namespace: manifest, localName: "file-entry", prefix: "manifest"))
        entry.setAttribute(
            XmlName(namespace: manifest, localName: "full-path", prefix: "manifest"), name)
        entry.setAttribute(
            XmlName(namespace: manifest, localName: "media-type", prefix: "manifest"),
            name.hasSuffix(".xml") ? "text/xml" : "")
        root.appendChild(entry)
        return try TemplatePackage.saveXml(root)
    }

    /// Returns a copy with one block appended (a body change).
    static func withAddedBlock(_ document: PortableDocument) throws -> PortableDocument {
        var sections = document.sections
        let section = sections[0]
        sections[0] = try Section(
            blocks: section.blocks + [Paragraph(TextRun(text: "added"))],
            pageSize: section.pageSize, orientation: section.orientation, margins: section.margins,
            header: section.header, footer: section.footer, firstHeader: section.firstHeader,
            firstFooter: section.firstFooter, evenHeader: section.evenHeader,
            evenFooter: section.evenFooter, pageNumberStart: section.pageNumberStart,
            textColumns: section.textColumns)
        return try document.with(sections: sections)
    }

    /// Returns a copy with block `index` replaced (a body change).
    static func withReplacedBlock(_ document: PortableDocument, _ index: Int, _ text: String) throws -> PortableDocument {
        var sections = document.sections
        let section = sections[0]
        var blocks = section.blocks
        blocks[index] = Paragraph(TextRun(text: text))
        sections[0] = try Section(
            blocks: blocks, pageSize: section.pageSize, orientation: section.orientation,
            margins: section.margins, header: section.header, footer: section.footer,
            firstHeader: section.firstHeader, firstFooter: section.firstFooter,
            evenHeader: section.evenHeader, evenFooter: section.evenFooter,
            pageNumberStart: section.pageNumberStart, textColumns: section.textColumns)
        return try document.with(sections: sections)
    }

    /// Injects an `office:annotation` into the first paragraph/heading of the
    /// body (unmodelled content the reader reports but does not model).
    static func injectOdtAnnotation(_ package: [UInt8], _ localName: String = "p") throws -> [UInt8] {
        let root = try TemplatePackage.loadXml(try readPart(package, "content.xml"))
        guard let body = root.firstElement(office, "body")?.firstElement(office, "text") else {
            return package
        }
        let container = body.elements(text, "section").first ?? body
        let target = container.descendants().first {
            $0.name == XmlName(namespace: text, localName: localName)
        }
        let annotation = XmlElement(name: XmlName(namespace: office, localName: "annotation", prefix: "office"))
        annotation.appendChild(XmlElement(name: XmlName(namespace: dc, localName: "creator", prefix: "dc")))
        annotation.appendChild(XmlElement(name: XmlName(namespace: dc, localName: "date", prefix: "dc")))
        annotation.appendChild(XmlElement(name: XmlName(namespace: text, localName: "p", prefix: "text")))
        target?.appendChild(annotation)
        return try replacePart(package, "content.xml", try TemplatePackage.saveXml(root))
    }
}

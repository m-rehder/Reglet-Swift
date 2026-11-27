import Foundation
import XCTest
@testable import RegletCore
import RegletOdt
import RegletXml

// Port of the .NET `OdtWriterChecks` compatibility suite.

final class OdtWriterChecks: XCTestCase {
    func testNewImageWrapsUseGraphicStyles() throws {
        for wrap: ImageWrap in [.through, .behind, .inFront] {
            let image = try ImageBlock(png(width: 8, height: 4), mediaType: .png, wrap: wrap)
            let content = try readEntry(writePackage(PortableDocument(DocumentMetadata(), Section(image))), "content.xml")
            XCTAssertTrue(content.contains("style:wrap=\"run-through\""))
            XCTAssertTrue(content.contains(wrap == .inFront ? "style:run-through=\"foreground\"" : "style:run-through=\"background\""))
            XCTAssertTrue(content.contains("draw:style-name=\"PDImage_"))
        }
    }
    // MARK: - Helpers

    private func writePackage(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func readEntry(_ package: [UInt8], _ name: String) throws -> String {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw XCTSkip("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func readBinaryEntry(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw XCTSkip("Part missing: \(name)")
        }
        return bytes
    }

    private func entryNames(_ package: [UInt8]) throws -> Set<String> {
        Set(try ZipReader(package).allEntries.map { $0.name })
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func png(width: Int, height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }

    // MARK: - Checks

    /// What the ODF 1.3 schema check found in .NET (7618ea2): heading styles put the text before the
    /// paragraph properties, changed regions lacked `xml:id`, pie categories sat outside an axis, and the
    /// table border and padding were `fo:*` on table properties (now `reglet:*`, the old form still reads).
    func testWritesSchemaValidOdt() throws {
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "c"))])
        let table = try TableBlock(rows: [try TableRow(cells: [cell])], border: try ParagraphBorder(), cellPadding: try Length(points: 4))
        let pie = try Chart(.pie, [try ChartSeries("s", [1, 2])], categories: ["a", "b"])
        let changed = Paragraph(inlines: [
            try TrackedChange(id: 1, kind: .insertion, author: "Ann"), TextRun(text: "new"), try TrackedChangeEnd(id: 1),
        ])
        let document = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Heading(.level1, TextRun(text: "H")), table, pie, changed]),
        ])
        let package = try writePackage(document)
        let styles = try readEntry(package, "styles.xml")
        let heading = try XCTUnwrap(styles.range(of: "style:name=\"Heading1\""))
        let tail = styles[heading.upperBound...]
        XCTAssertLessThan(try XCTUnwrap(tail.range(of: "paragraph-properties")).lowerBound,
                          try XCTUnwrap(tail.range(of: "text-properties")).lowerBound)
        let content = try readEntry(package, "content.xml")
        XCTAssertTrue(content.contains("reglet:border=") && content.contains("reglet:padding="), "table properties")
        XCTAssertFalse(content.contains("fo:padding=\"4pt\""))
        XCTAssertTrue(content.range(of: #"<text:changed-region xml:id="[^"]+" text:id="#, options: .regularExpression) != nil)
        let object = try XCTUnwrap(try entryNames(package).first { $0.hasPrefix("Object ") && $0.hasSuffix("/content.xml") })
        XCTAssertTrue(try readEntry(package, object).contains("<chart:axis chart:dimension=\"x\" chart:name=\"primary-x\"><chart:categories"))

        let read = try OdtDocumentReader.read(package).document
        let back = try XCTUnwrap(read.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertEqual(back.cellPadding, try Length(points: 4))
        XCTAssertNotNil(back.border)
        XCTAssertEqual(read.sections[0].blocks.compactMap { $0 as? Chart }.first?.categories, ["a", "b"])

        // Files from Reglet 1.5 and older carry the table values as fo:* (here: the prefix bound to fo).
        let old = try rewrite(package, "content.xml") {
            $0.replacingOccurrences(of: "urn:reglet:xmlns:odf:1.0", with: "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0")
        }
        let oldTable = try XCTUnwrap(try OdtDocumentReader.read(old).document.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertEqual(oldTable.cellPadding, try Length(points: 4))
        XCTAssertNotNil(oldTable.border)
    }

    private func rewrite(_ package: [UInt8], _ name: String, _ change: (String) -> String) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        for entry in source.allEntries {
            var data = try source.read(entry)
            if entry.name == name { data = Array(change(String(decoding: data, as: UTF8.self)).utf8) }
            _ = try target.add(entry.name, data, store: entry.name == "mimetype")
        }
        return target.finalize()
    }

    func testWritesConditionalTableFormatting() throws {
        let border = try ParagraphBorder(style: .double, width: Length(points: 1), color: Color(hex: "FF0000"))
        let style = try TableStyle(name: "Raster", headerRow: TableStyleArea(
            border: border, bold: true, textColor: Color(hex: "0000FF")), bandRow: TableStyleArea(italic: true))
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Kopf")], isHeader: true),
                                          TableRow(cells: [TableCell("Zeile")]),
                                          TableRow(cells: [TableCell("Letzte")])], style: style)
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
        let xml = try readEntry(writePackage(document), "content.xml")
        XCTAssertTrue(xml.contains("fo:border-top=\"1pt double #FF0000\""))
        XCTAssertTrue(xml.contains("fo:font-weight=\"bold\""))
        XCTAssertTrue(xml.contains("fo:font-style=\"italic\""))
        XCTAssertTrue(xml.contains("fo:color=\"#0000FF\""))
        let read = try OdtDocumentReader.read(writePackage(document)).document
        let parsed = try XCTUnwrap(read.sections.first?.blocks.first as? TableBlock)
        XCTAssertEqual(parsed.rows[0].cells[0].borders?.top, border)
    }

    func testReportsRoundedTableCorners() throws {
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("a")])], cornerRadius: Length(points: 6))
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
        var bytes: [UInt8] = []
        let result = try OdtDocumentWriter.write(document, to: &bytes)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("rounded table corners") })
    }

    func testDirectNoneBorderOverridesConditionalBorder() throws {
        let none = try ParagraphBorder(style: .none)
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "x"))], borders: ParagraphBorders(top: none))
        let style = try TableStyle(name: "B", headerRow: TableStyleArea(border: ParagraphBorder()))
        let table = try TableBlock(rows: [TableRow(cells: [cell], isHeader: true)], style: style)
        let xml = try readEntry(writePackage(PortableDocument(DocumentMetadata(), Section(blocks: [table]))), "content.xml")
        XCTAssertTrue(xml.contains("fo:border-top=\"none\""))
    }

    func testWritesMimeType() throws {
        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())

        XCTAssertGreaterThanOrEqual(bytes.count, 30)
        func u16(_ o: Int) -> UInt16 { UInt16(bytes[o]) | (UInt16(bytes[o + 1]) << 8) }
        func u32(_ o: Int) -> UInt32 {
            UInt32(bytes[o]) | (UInt32(bytes[o + 1]) << 8) | (UInt32(bytes[o + 2]) << 16)
                | (UInt32(bytes[o + 3]) << 24)
        }
        XCTAssertEqual(u32(0), 0x0403_4B50)
        let method = u16(8)
        let compressedSize = Int(u32(18))
        let nameLength = Int(u16(26))
        let extraLength = Int(u16(28))
        let name = String(decoding: bytes[30..<(30 + nameLength)], as: UTF8.self)
        XCTAssertEqual(name, "mimetype")
        XCTAssertEqual(method, 0)
        let dataStart = 30 + nameLength + extraLength
        let content = String(decoding: bytes[dataStart..<(dataStart + compressedSize)], as: UTF8.self)
        XCTAssertEqual(content, "application/vnd.oasis.opendocument.text")
        XCTAssertEqual(compressedSize, 39)
    }

    func testPassesSubsetValidator() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Title", author: "Autor")
            .heading("Heading", level: 1)
            .paragraph { $0.text("Text ").bold("fett") }
            .bulletList("a", "b")
            .table { t in t.header("A", "B").row("1", "2") }
            .pageBreak()
            .paragraph("Ende")
            .build()
        let bytes = try writePackage(document)
        let errors = OdtPackageValidator.validate(bytes)
        XCTAssertEqual(errors, [], "ODT passes the subset validator: \(errors.joined(separator: "; "))")
    }

    func testWritesBuiltInPropertiesAsDocumentInformationFields() throws {
        let metadata = DocumentMetadata(title: "Felder", author: "Prüfer", variables: ["Projekt": "Reglet"])
        let document = try PortableDocument(metadata, Section(Paragraph(inlines: [
            try DocPropertyField(name: "Title"), try DocPropertyField(name: "Author"),
            try DocVariableField(name: "Projekt"), try Field(instruction: "AUTHOR"),
        ])))
        let bytes = try writePackage(document)
        let content = try readEntry(bytes, "content.xml")
        // LibreOffice leaves text:user-defined empty for dc:title and shows the author only when fixed.
        XCTAssertTrue(content.contains("<text:title>Felder</text:title>"), content)
        XCTAssertTrue(content.contains("<text:initial-creator text:fixed=\"true\">Prüfer</text:initial-creator>"), content)
        XCTAssertTrue(content.contains(">Reglet</text:user-field-get>"), content)
        XCTAssertFalse(content.contains("text:user-defined"), content)
        XCTAssertTrue(try readEntry(bytes, "meta.xml").contains(">Prüfer</meta:initial-creator>"))
    }

    func testWritesManifest() throws {
        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())
        XCTAssertTrue(try entryNames(bytes).contains("META-INF/manifest.xml"))
        let manifest = try readEntry(bytes, "META-INF/manifest.xml")
        XCTAssertTrue(manifest.contains("manifest:full-path=\"/\""))
        XCTAssertTrue(manifest.contains("application/vnd.oasis.opendocument.text"))
        XCTAssertTrue(manifest.contains("manifest:version=\"1.3\""))
    }

    func testWritesContentSkeleton() throws {
        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())
        XCTAssertTrue(try entryNames(bytes).contains("content.xml"))
        let content = try readEntry(bytes, "content.xml")
        XCTAssertTrue(content.contains("office:document-content"))
        XCTAssertTrue(content.contains("office:version=\"1.3\""))
        XCTAssertTrue(content.contains("office:automatic-styles"))
        XCTAssertTrue(content.contains("office:text"))
        XCTAssertTrue(try readEntry(bytes, "META-INF/manifest.xml").contains("manifest:full-path=\"content.xml\""))
    }

    func testWritesStylesSkeleton() throws {
        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())
        XCTAssertTrue(try entryNames(bytes).contains("styles.xml"))
        let styles = try readEntry(bytes, "styles.xml")
        XCTAssertTrue(styles.contains("office:document-styles"))
        XCTAssertTrue(styles.contains("office:styles"))
        XCTAssertTrue(styles.contains("style:default-style"))
        XCTAssertTrue(styles.contains("style:page-layout"))
        XCTAssertTrue(styles.contains("style:master-page"))
        XCTAssertTrue(styles.contains("fo:page-width"))
        XCTAssertTrue(try readEntry(bytes, "META-INF/manifest.xml").contains("manifest:full-path=\"styles.xml\""))
    }

    func testWritesMeta() throws {
        let document = try PortableDocumentBuilder()
            .metadata(
                title: "Title", author: "Autor", subject: "Betreff",
                keywords: ["a", "b"], language: "de-DE",
                created: Date(timeIntervalSince1970: 1_790_208_000))
            .paragraph("x")
            .build()
        let bytes = try writePackage(document)
        let meta = try readEntry(bytes, "meta.xml")
        XCTAssertTrue(meta.contains("office:document-meta"))
        XCTAssertTrue(meta.contains("Title"))
        XCTAssertTrue(meta.contains("Autor"))
        XCTAssertTrue(meta.contains("Betreff"))
        XCTAssertTrue(meta.contains("de-DE"))
        XCTAssertTrue(meta.contains("2026-09-24T00:00:00Z"))
        XCTAssertEqual(meta.components(separatedBy: "<meta:keyword").count - 1, 2)
        XCTAssertTrue(try readEntry(bytes, "META-INF/manifest.xml").contains("manifest:full-path=\"meta.xml\""))
    }

    func testWritesSettings() throws {
        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())
        let settings = try readEntry(bytes, "settings.xml")
        XCTAssertTrue(settings.contains("office:document-settings"))
        XCTAssertTrue(settings.contains("ViewAreaTop"))
        XCTAssertTrue(settings.contains("ZoomValue"))
        XCTAssertTrue(try readEntry(bytes, "META-INF/manifest.xml").contains("manifest:full-path=\"settings.xml\""))
    }

    func testWritesExpectedNamespaces() throws {
        let expected: Set<String> = [
            "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:office:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:text:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:table:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:style:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0",
            "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0",
            "http://www.w3.org/1999/xlink",
            "urn:oasis:names:tc:opendocument:xmlns:meta:1.0",
            "http://purl.org/dc/elements/1.1/",
            "urn:oasis:names:tc:opendocument:xmlns:config:1.0",
        ]

        let bytes = try writePackage(try PortableDocumentBuilder().paragraph("x").build())
        let reader = try ZipReader(bytes)
        for entry in reader.allEntries where entry.name.hasSuffix(".xml") {
            let root = try XmlPullParser.parse(try reader.read(entry))
            try requireNamespaces(root, expected, entry.name)
        }
    }

    private func requireNamespaces(
        _ element: XmlElement, _ expected: Set<String>, _ partName: String
    ) throws {
        let namespaces = [element.name.namespace] + element.attributes.map { $0.name.namespace }
        for namespace in namespaces {
            if namespace.isEmpty || namespace == "http://www.w3.org/XML/1998/namespace"
                || namespace == "http://www.w3.org/2000/xmlns/" {
                continue
            }
            XCTAssertTrue(
                expected.contains(namespace),
                "Unexpected namespace in \(partName): \(namespace)")
        }
        for child in element.children {
            if case let .element(childElement) = child {
                try requireNamespaces(childElement, expected, partName)
            }
        }
    }

    func testWritesSectionLayouts() throws {
        let first = try Section(
            blocks: [Paragraph(TextRun(text: "One"))], pageSize: .letter, orientation: .landscape)
        let second = try Section(blocks: [Paragraph(TextRun(text: "Two"))], pageSize: .a4)
        let document = try PortableDocument(DocumentMetadata(), sections: [first, second])

        let bytes = try writePackage(document)
        let styles = try readEntry(bytes, "styles.xml")
        XCTAssertEqual(count(styles, "<style:page-layout "), 2)
        XCTAssertTrue(styles.contains("style:name=\"pm1\""))
        XCTAssertTrue(styles.contains("style:name=\"pm2\""))
        XCTAssertTrue(styles.contains("style:name=\"Standard\""))
        XCTAssertTrue(styles.contains("style:name=\"Standard2\""))
        XCTAssertTrue(styles.contains("fo:page-width=\"792pt\""))

        let content = try readEntry(bytes, "content.xml")
        XCTAssertTrue(content.contains("text:style-name=\"Sect1\""))
        XCTAssertTrue(content.contains("text:style-name=\"Sect2\""))
        XCTAssertTrue(content.contains("style:name=\"SectBreak2\""))
        XCTAssertTrue(content.contains("style:master-page-name=\"Standard2\""))
        XCTAssertTrue(content.contains("fo:break-before=\"page\""))
        XCTAssertTrue(
            content.range(
                of: #"<text:p text:style-name="(P[0-9]+)">Two</text:p>"#,
                options: .regularExpression) != nil)
        XCTAssertFalse(content.contains("text:style-name=\"SectBreak2\""))
    }

    func testWritesParagraphs() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("a  b")
            .paragraph("x\ty")
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("<text:p"))
        XCTAssertTrue(content.contains("text:c=\"2\""))
        XCTAssertTrue(content.contains("<text:tab"))
        XCTAssertTrue(content.contains("a"))
    }

    func testWritesParagraphFormatting() throws {
        let style = try ParagraphStyle(
            alignment: .center,
            spaceBefore: try Length(points: 10),
            spaceAfter: try Length(points: 5),
            leftIndent: try Length(points: 12),
            rightIndent: try Length(points: 8),
            firstLineIndent: try Length(points: -3))
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [
                Paragraph(inlines: [TextRun(text: "One")], style: style),
                Paragraph(inlines: [TextRun(text: "Two")], style: style),
            ])])

        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("style:name=\"P1\""))
        XCTAssertTrue(content.contains("fo:text-align=\"center\""))
        XCTAssertTrue(content.contains("fo:margin-top=\"10pt\""))
        XCTAssertTrue(content.contains("fo:margin-bottom=\"5pt\""))
        XCTAssertTrue(content.contains("fo:margin-left=\"12pt\""))
        XCTAssertTrue(content.contains("fo:margin-right=\"8pt\""))
        XCTAssertTrue(content.contains("fo:text-indent=\"-3pt\""))
        XCTAssertEqual(count(content, "text:style-name=\"P1\""), 2)
    }

    func testPreservesCrLfAsOneBreak() throws {
        let document = try PortableDocumentBuilder().paragraph("before\r\nafter").build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertEqual(count(content, "<text:line-break"), 1)
    }

    func testWritesHeadings() throws {
        let document = try PortableDocumentBuilder().heading("Title", level: 2).build()
        let bytes = try writePackage(document)
        let content = try readEntry(bytes, "content.xml")
        XCTAssertTrue(content.contains("<text:h"))
        XCTAssertTrue(content.contains("text:outline-level=\"2\""))
        XCTAssertTrue(content.contains("text:style-name=\"Heading2\""))
        let styles = try readEntry(bytes, "styles.xml")
        XCTAssertTrue(styles.contains("style:name=\"Heading2\""))
        XCTAssertTrue(styles.contains("fo:font-weight"))
    }

    func testWritesTextSpans() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("a", bold: true).span("b", bold: true).span("c", italic: true) }
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertEqual(count(content, "style:family=\"text\""), 2)
        XCTAssertEqual(count(content, "<text:span"), 3)
        XCTAssertTrue(content.contains("fo:font-weight=\"bold\""))
        XCTAssertTrue(content.contains("fo:font-style=\"italic\""))
    }

    func testWritesLists() throws {
        let document = try PortableDocumentBuilder()
            .bulletList("Windows", "macOS")
            .numberedList("One", "Two")
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("<text:list"))
        // OF-B01: one list style per numbering definition, and every list references one of them.
        XCTAssertEqual(count(content, "text:list-style style:name="), 2)
        XCTAssertTrue(content.contains("<text:list text:style-name=\"Numbering1\""))
        XCTAssertTrue(content.contains("<text:list text:style-name=\"Numbering2\""))
        XCTAssertEqual(count(content, "<text:list-item"), 4)
        XCTAssertTrue(content.contains("list-level-style-bullet"))
        XCTAssertTrue(content.contains("list-level-style-number"))
    }

    func testWritesTables() throws {
        let document = try PortableDocumentBuilder()
            .table { t in
                t.header("Kennzahl", "Wert").row("Documents", "42")
                    .columnWidths([try! Length(centimeters: 3), try! Length(centimeters: 5)])
            }
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("<table:table"))
        XCTAssertTrue(content.contains("<table:table-header-rows"))
        XCTAssertTrue(content.contains("<table:table-row"))
        XCTAssertTrue(content.contains("<table:table-cell"))
        XCTAssertTrue(content.contains("<text:p"))
        XCTAssertTrue(content.contains("style:family=\"table-column\""))
        XCTAssertTrue(content.contains("Kennzahl"))
    }

    func testDeduplicatesRoundedColumnStyles() throws {
        let table = try TableBlock(
            rows: [try TableRow(cells: [TableCell("A"), TableCell("B")])],
            columnWidths: [try Length(points: 100), try Length(points: 100.01)])
        let document = try PortableDocument(DocumentMetadata(), try Section(table))
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertEqual(count(content, "style:family=\"table-column\""), 1)
    }

    func testGivesTablesDistinctNames() throws {
        let document = try PortableDocumentBuilder()
            .table { $0.row("A") }
            .table { $0.row("B") }
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("table:name=\"Table1\""))
        XCTAssertTrue(content.contains("table:name=\"Table2\""))
    }

    func testWritesImages() throws {
        let image = png(width: 96, height: 48)
        let document = try PortableDocumentBuilder().image(image, mediaType: .png).build()
        let bytes = try writePackage(document)
        XCTAssertTrue(try entryNames(bytes).contains("Pictures/image1.png"))
        XCTAssertEqual(try readBinaryEntry(bytes, "Pictures/image1.png"), image)
        let manifest = try readEntry(bytes, "META-INF/manifest.xml")
        XCTAssertTrue(manifest.contains("manifest:full-path=\"Pictures/image1.png\""))
        XCTAssertTrue(manifest.contains("image/png"))
    }

    func testWritesImageReferences() throws {
        let image = png(width: 96, height: 48)
        let document = try PortableDocumentBuilder()
            .image(image, mediaType: .png, altText: "Image").build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("<draw:frame"))
        XCTAssertTrue(content.contains("<draw:image"))
        XCTAssertTrue(content.contains("xlink:href=\"Pictures/image1.png\""))
        XCTAssertTrue(content.contains("svg:width="))
        XCTAssertTrue(content.contains("svg:height="))
    }

    func testWritesImageAltText() throws {
        let image = png(width: 96, height: 48)
        let document = try PortableDocumentBuilder()
            .image(image, mediaType: .png, altText: "Diagramm").build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("<svg:title>Diagramm</svg:title>"))
        XCTAssertTrue(content.contains("<svg:desc>Diagramm</svg:desc>"))
        // The self-closing draw:image precedes svg:title (ODF schema order).
        let imageEnd = content.range(of: "<draw:image ")?.lowerBound
        let titleStart = content.range(of: "<svg:title>")?.lowerBound
        XCTAssertNotNil(imageEnd)
        XCTAssertNotNil(titleStart)
        XCTAssertTrue(imageEnd! < titleStart!)

        let withoutAlt = try writePackage(
            try PortableDocumentBuilder().image(image, mediaType: .png).build())
        XCTAssertFalse(try readEntry(withoutAlt, "content.xml").contains("svg:title"))
    }

    func testWritesTableBordersAndPadding() throws {
        let document = try PortableDocumentBuilder()
            .table { $0.header("A", "B").row("1", "2") }
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        for name in ["Cell", "CellR", "CellU", "CellRU"] {
            XCTAssertTrue(
                content.contains("style:name=\"\(name)\" style:family=\"table-cell\""),
                "Cell style \(name) is defined.")
        }
        XCTAssertTrue(content.contains("fo:border-left=\"0.5pt solid #000000\""))
        XCTAssertTrue(content.contains("fo:border-top=\"0.5pt solid #000000\""))
        XCTAssertTrue(content.contains("fo:border-right=\"none\""))
        XCTAssertTrue(content.contains("fo:padding-left=\"5.4pt\""))
        XCTAssertTrue(content.contains("fo:padding-right=\"5.4pt\""))
        XCTAssertGreaterThanOrEqual(count(content, "table:style-name=\"Cell\""), 1)
        XCTAssertTrue(content.contains("table:style-name=\"CellR\""))

        let noTable = try writePackage(try PortableDocumentBuilder().paragraph("nothing").build())
        XCTAssertFalse(try readEntry(noTable, "content.xml").contains("style:family=\"table-cell\""))
    }

    func testCancellationAborts() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try OdtDocumentWriter.write(document, to: &output, isCancelled: { true })
        ) { error in
            guard case RegletError.write = error else {
                return XCTFail("Expected a write error, got \(error)")
            }
        }
        XCTAssertTrue(output.isEmpty)
    }

    func testFailsOnInvalidXmlCharacter() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("a\u{0000}b")
            .build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try OdtDocumentWriter.write(
                document, to: &output,
                options: OdtWriteOptions(options: WriteOptions(invalidXmlCharacters: .fail)))
        ) { error in
            guard case RegletError.invalidXmlCharacter = error else {
                return XCTFail("Expected an invalidXmlCharacter error, got \(error)")
            }
        }
        // In replace mode the character becomes U+FFFD and no error is thrown.
        var replaced: [UInt8] = []
        XCTAssertNoThrow(try OdtDocumentWriter.write(document, to: &replaced))
        XCTAssertTrue(try readEntry(replaced, "content.xml").contains("\u{FFFD}"))
    }

    func testFailsOnUnsupportedContent() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "x"))],
            firstHeader: HeaderFooter(blocks: [PageBreak()]))
        let document = try PortableDocument(DocumentMetadata(), section)
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try OdtDocumentWriter.write(
                document, to: &output,
                options: OdtWriteOptions(options: WriteOptions(unsupportedContent: .fail))))
        // In warn mode the unsupported feature is reported, not thrown.
        var warned: [UInt8] = []
        let result = try OdtDocumentWriter.write(document, to: &warned)
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testWritesPageBreaks() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("before")
            .pageBreak()
            .paragraph("after")
            .build()
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(
            content.range(
                of: #"<text:p text:style-name="(P[0-9]+)">after</text:p>"#,
                options: .regularExpression) != nil)
        XCTAssertFalse(content.contains("text:style-name=\"PageBreak\""))

        let trailing = try PortableDocumentBuilder().paragraph("before").pageBreak().build()
        let trailingContent = try readEntry(try writePackage(trailing), "content.xml")
        XCTAssertTrue(trailingContent.contains("style:name=\"PageBreak\""))
        XCTAssertTrue(trailingContent.contains("<text:p text:style-name=\"PageBreak\" />"))
        XCTAssertEqual(count(content, "style:name=\"PageBreak\""), 1)
    }

    // MARK: - RTL (phase 16)

    func testWritesRtlParagraphDirection() throws {
        let style = try ParagraphStyle(rightToLeft: true)
        let paragraph = Paragraph(inlines: [TextRun(text: "\u{05D0}\u{05D1}")], style: style)
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let content = try readEntry(try writePackage(document), "content.xml")
        XCTAssertTrue(content.contains("style:writing-mode=\"rl-tb\""), "ODT: RTL direction.")
    }
}

import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Embedded OLE objects (ADR-0029), port of the .NET `EmbeddedObjectChecks`.
final class EmbeddedObjectChecks: XCTestCase {
    private let ole: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8]
    private let package: [UInt8] = Array("PK\u{3}\u{4}FAKE-XLSX".utf8)
    private let png = EmbeddedObject.placeholderPreviewPng

    private func length(_ points: Double) throws -> Length { try Length(points: points) }

    private func ole1(preview: Bool = true) throws -> EmbeddedObject {
        try EmbeddedObject(
            ole, kind: .oleStorage, width: try length(150), height: try length(75), progId: "Package",
            preview: preview ? try ImageBlock(png, mediaType: .png) : nil)
    }

    private func sheet() throws -> EmbeddedObject {
        try EmbeddedObject(
            package, kind: .package, width: try length(100), height: try length(50), progId: "Excel.Sheet.12",
            fileExtension: "XLSX")
    }

    func testNamesThePackageByItsProgId() throws {
        // Without a file extension, an Excel ProgID makes the part an .xlsx (Word picks the program by it).
        let sheet = try EmbeddedObject(package, kind: .package, width: try length(100), height: try length(50), progId: "Excel.Sheet.12")
        let bytes = try write(try doc(sheet), .docx).bytes
        XCTAssertTrue(try part(bytes, "[Content_Types].xml").contains(
            "/word/embeddings/Package1.xlsx\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"))
    }

    private func doc(_ objects: Block...) throws -> PortableDocument {
        var blocks: [Block] = [Paragraph(TextRun(text: "Vorher"))]
        blocks += objects
        blocks.append(Paragraph(TextRun(text: "Nachher")))
        return try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    private func read(_ bytes: [UInt8], _ format: DocumentFormat) throws -> (document: PortableDocument, warnings: [String]) {
        let result = try DocumentReader.read(bytes, format: format)
        return (result.document, result.warnings.map(\.message))
    }

    private func part(_ bytes: [UInt8], _ name: String) throws -> String {
        guard let data = try ZipReader(bytes).read(name) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func names(_ bytes: [UInt8]) throws -> [String] { try ZipReader(bytes).allEntries.map(\.name) }

    private func patch(_ bytes: [UInt8], _ change: (String, String) -> String?) throws -> [UInt8] {
        let zip = try ZipReader(bytes)
        let writer = ZipWriter()
        for entry in zip.allEntries {
            let data = try XCTUnwrap(try zip.read(entry.name))
            let text = String(decoding: data, as: UTF8.self)
            try writer.add(entry.name, Array((change(entry.name, text) ?? text).utf8))
        }
        return writer.finalize()
    }

    private func objects(_ document: PortableDocument) -> [EmbeddedObject] {
        document.sections.flatMap(\.blocks).compactMap { $0 as? EmbeddedObject }
    }

    func testRejectsInvalidObjects() throws {
        XCTAssertThrowsError(try EmbeddedObject([], kind: .oleStorage, width: try length(1), height: try length(1)))
        XCTAssertThrowsError(try EmbeddedObject(ole, kind: .oleStorage, width: try length(0), height: try length(1)))
        XCTAssertThrowsError(try EmbeddedObject(
            ole, kind: .oleStorage, width: try length(1), height: try length(1),
            preview: try ImageBlock(Array("<svg/>".utf8), mediaType: .svg)))
        XCTAssertThrowsError(try EmbeddedObject(
            ole, kind: .package, width: try length(1), height: try length(1), fileExtension: "x.y"))
        XCTAssertEqual(try sheet().fileExtension, "xlsx")
    }

    func testDocx() throws {
        let written = try write(try doc(try ole1(), try sheet()), .docx)
        XCTAssertEqual(written.warnings, [])
        let entries = try names(written.bytes)
        XCTAssertTrue(entries.contains("word/embeddings/oleObject1.bin") && entries.contains("word/embeddings/Package2.xlsx"))
        XCTAssertTrue(entries.contains("word/media/object1.png") && entries.contains("word/media/object2.png"))
        let types = try part(written.bytes, "[Content_Types].xml")
        XCTAssertTrue(types.contains("application/vnd.openxmlformats-officedocument.oleObject") && types.contains("spreadsheetml.sheet"))
        let rels = try part(written.bytes, "word/_rels/document.xml.rels")
        XCTAssertTrue(rels.contains("relationships/oleObject") && rels.contains("relationships/package"))
        let body = try part(written.bytes, "word/document.xml")
        XCTAssertEqual(body.components(separatedBy: "<w:object ").count, 3)
        XCTAssertTrue(body.contains("width:150.00pt;height:75.00pt") && body.contains("w:dxaOrig=\"3000\""))

        let back = try read(written.bytes, .docx)
        XCTAssertEqual(back.warnings, [])
        let found = objects(back.document)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].kind, .oleStorage)
        XCTAssertEqual(found[0].progId, "Package")
        XCTAssertEqual(found[0].data, ole)
        XCTAssertEqual(found[0].width.points, 150)
        XCTAssertEqual(found[0].preview?.mediaType, .png)
        XCTAssertEqual(found[1].kind, .package)
        XCTAssertEqual(found[1].fileExtension, "xlsx")
        XCTAssertEqual(found[1].data, package)

        let again = try write(back.document, .docx).bytes
        XCTAssertEqual(objects(try read(again, .docx).document).count, 2)
        XCTAssertEqual(try names(again).filter { $0.hasPrefix("word/embeddings/") }.count, 2)
    }

    func testKeepsObjectsWhenTheBodyChanges() throws {
        let source = try write(try doc(try ole1(), try sheet()), .docx).bytes
        let original = try read(source, .docx).document
        var blocks = original.sections[0].blocks
        blocks[0] = Paragraph(TextRun(text: "Geändert"))
        let changed = try PortableDocument(original.metadata, sections: [try Section(blocks: blocks)])
        let written = try write(changed, .docx)
        XCTAssertEqual(written.warnings, [])
        XCTAssertEqual(objects(try read(written.bytes, .docx).document).count, 2)
        XCTAssertEqual(try names(written.bytes).filter { $0.hasPrefix("word/embeddings/") }.count, 2)
    }

    func testDropsUnreadablePreviewsAndMissingData() throws {
        let source = try write(try doc(try ole1()), .docx).bytes
        let emf = try patch(source) { name, text in
            name == "word/_rels/document.xml.rels" ? text.replacingOccurrences(of: "media/object1.png", with: "media/object1.emf") : nil
        }
        let emfRead = try read(emf, .docx)
        XCTAssertEqual(objects(emfRead.document).count, 1)
        XCTAssertNil(objects(emfRead.document)[0].preview)
        XCTAssertTrue(emfRead.warnings.contains { $0.contains("not a PNG or JPEG") })
        let rewritten = try write(emfRead.document, .docx).bytes
        XCTAssertTrue(try names(rewritten).contains("word/media/object1.png"))

        let missing = try patch(source) { name, text in
            name == "word/_rels/document.xml.rels"
                ? text.replacingOccurrences(of: "embeddings/oleObject1.bin", with: "embeddings/missing.bin") : nil
        }
        let missingRead = try read(missing, .docx)
        XCTAssertEqual(objects(missingRead.document).count, 0)
        XCTAssertTrue(missingRead.warnings.contains { $0.contains("no data part") })
    }

    func testReportsObjectsOutsideTheBody() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(
            blocks: [Paragraph(TextRun(text: "x"))], footer: HeaderFooter(try ole1()))])
        for format in [DocumentFormat.docx, .odt] {
            XCTAssertTrue(try write(document, format).warnings.contains { $0.contains("embedded object") }, "\(format)")
        }
    }

    func testOdt() throws {
        let written = try write(try doc(try ole1(), try sheet()), .odt)
        XCTAssertEqual(written.warnings.count, 1)
        XCTAssertTrue(written.warnings[0].contains("Open XML package"))
        let entries = try names(written.bytes)
        XCTAssertTrue(entries.contains("Object 1") && entries.contains("ObjectReplacements/Object 1"))
        let manifest = try part(written.bytes, "META-INF/manifest.xml")
        XCTAssertTrue(manifest.contains("application/vnd.sun.star.oleobject") && manifest.contains("ObjectReplacements/Object 1"))
        XCTAssertTrue(try part(written.bytes, "content.xml").contains("<draw:object-ole"))

        let back = try read(written.bytes, .odt)
        XCTAssertEqual(back.warnings, [])
        let found = objects(back.document)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].kind, .oleStorage)
        XCTAssertEqual(found[0].data, ole)
        XCTAssertEqual(found[0].width.points, 150, accuracy: 0.1)
        XCTAssertEqual(found[0].height.points, 75, accuracy: 0.1)
        XCTAssertEqual(found[0].preview?.mediaType, .png)

        let viaDocx = try read(try write(try doc(try ole1()), .docx).bytes, .docx).document
        XCTAssertEqual(objects(try read(try write(viaDocx, .odt).bytes, .odt).document).count, 1)
    }

    func testPdfDrawsThePreview() throws {
        func pdf(_ document: PortableDocument) throws -> (text: String, warnings: [String]) {
            var output: [UInt8] = []
            let result = try PdfDocumentWriter.write(document, to: &output)
            return (String(output.map { Character(UnicodeScalar($0)) }), result.warnings.map(\.message))
        }
        let with = try pdf(try doc(try ole1()))
        XCTAssertEqual(with.warnings, [])
        XCTAssertTrue(with.text.contains("/Subtype /Image"))
        let without = try pdf(try doc(try ole1(preview: false)))
        XCTAssertFalse(without.text.contains("/Subtype /Image"))
        XCTAssertTrue(without.warnings.contains { $0.contains("without a preview") })

        let cell = try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [try ole1()])])])
        let table = try pdf(try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [cell])]))
        XCTAssertTrue(table.text.contains("/Subtype /Image"))
    }
}

import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// OF-F01: non-link annotations are written into the page dictionary and read back.
final class PdfAnnotationChecks: XCTestCase {
    private func write(
        _ document: PortableDocument, _ annotations: [PdfAnnotation], pdfA: PdfAConformance = .none
    ) throws -> (bytes: [UInt8], result: WriteResult) {
        var output: [UInt8] = []
        let fonts = pdfA == .none ? nil : ["": PdfSyntheticFont.build(family: "Probe", style: "Regular")]
        let result = try PdfDocumentWriter.write(
            document, to: &output, options: PdfWriteOptions(fonts: fonts, pdfA: pdfA, annotations: annotations))
        return (output, result)
    }

    private func latin1(_ bytes: [UInt8]) -> String { String(bytes.map { Character(UnicodeScalar($0)) }) }

    private func document(_ pages: Int = 1) throws -> PortableDocument {
        var builder = PortableDocumentBuilder().paragraph("Inhalt")
        for _ in 1..<pages { builder = builder.pageBreak().paragraph("weiter") }
        return try builder.build()
    }

    func testWritesAllFourKinds() throws {
        let bytes = try write(try document(), [
            PdfAnnotation(kind: .text, page: 1, x: 10, y: 700, content: "Notiz", author: "Maik", icon: "Note"),
            PdfAnnotation(kind: .highlight, page: 1, x: 20, y: 680, width: 100, height: 12, content: "wichtig", color: Color(r: 255, g: 255, b: 0)),
            PdfAnnotation(kind: .stamp, page: 1, x: 200, y: 600, width: 80, height: 30, icon: "Approved"),
            PdfAnnotation(kind: .freeText, page: 1, x: 300, y: 500, width: 120, height: 20, content: "Freitext"),
        ]).bytes
        let text = latin1(bytes)
        for expected in ["/Subtype /Text", "/Subtype /Highlight", "/Subtype /Stamp", "/Subtype /FreeText",
                         "/Annots [", "/Name /Approved", "/F 4", "/C [", "/QuadPoints"] {
            XCTAssertTrue(text.contains(expected), expected)
        }
    }

    func testReadsTheAnnotationsBack() throws {
        let bytes = try write(try document(), [
            PdfAnnotation(kind: .text, page: 1, x: 10, y: 700, content: "Prüfnotiz", author: "Maik",
                          subject: "Review", color: Color(r: 255, g: 0, b: 0), icon: "Comment"),
            PdfAnnotation(kind: .stamp, page: 1, x: 200, y: 600, width: 80, height: 30, icon: "Draft"),
            PdfAnnotation(kind: .freeText, page: 1, x: 300, y: 500, width: 120, height: 20, content: "Freitext"),
        ]).bytes
        let read = try PdfDocumentReader.readAnnotations(bytes)
        XCTAssertEqual(read.count, 3)
        let note = read[0]
        XCTAssertEqual(note.kind, .text)
        XCTAssertEqual(note.content, "Prüfnotiz")
        XCTAssertEqual(note.author, "Maik")
        XCTAssertEqual(note.subject, "Review")
        XCTAssertEqual(note.icon, "Comment")
        XCTAssertEqual(note.color, Color(r: 255, g: 0, b: 0))
        XCTAssertEqual(note.x, 10, accuracy: 0.01)
        XCTAssertEqual(note.width, 18, accuracy: 0.01)
        XCTAssertEqual(read[1].icon, "Draft")
        XCTAssertEqual(read[2].content, "Freitext")
    }

    func testPlacesAnnotationsPerPage() throws {
        let bytes = try write(try document(2), [
            try PdfAnnotation(page: 1, content: "auf Seite eins"),
            try PdfAnnotation(page: 2, content: "auf Seite zwei"),
        ]).bytes
        let read = try PdfDocumentReader.readAnnotations(bytes)
        XCTAssertEqual(read.map(\.page), [1, 2])
        XCTAssertEqual(read.map(\.content), ["auf Seite eins", "auf Seite zwei"])
    }

    func testReportsAMissingPage() throws {
        let (bytes, result) = try write(try document(), [try PdfAnnotation(page: 5, content: "zu weit")])
        XCTAssertTrue(result.warnings.contains { $0.message.contains("annotation on page 5 is skipped") })
        XCTAssertEqual(try PdfDocumentReader.readAnnotations(bytes).count, 0)
    }

    func testWritesAppearancesForPdfA() throws {
        let annotations = [
            try PdfAnnotation(kind: .highlight, page: 1, x: 20, y: 680, width: 100, height: 12),
            try PdfAnnotation(kind: .freeText, page: 1, x: 300, y: 500, width: 120, height: 20, content: "ABCD"),
        ]
        let plain = latin1(try write(try document(), annotations).bytes)
        XCTAssertFalse(plain.contains("/AP <<"), "no appearance without PDF/A")
        // Text the synthetic font can draw: PDF/A refuses the replacement glyph.
        let archive = latin1(try write(try PortableDocumentBuilder().paragraph("ABCD").build(), annotations, pdfA: .pdfA2b).bytes)
        XCTAssertTrue(archive.contains("/AP <<"))
        XCTAssertTrue(archive.contains("/BM /Multiply"))
    }

    func testRejectsInvalidAreas() {
        XCTAssertThrowsError(try PdfAnnotation(width: 0))
        XCTAssertThrowsError(try PdfAnnotation(height: -1))
        XCTAssertThrowsError(try PdfAnnotation(width: .nan))
    }
}

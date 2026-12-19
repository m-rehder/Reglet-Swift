import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletOdt
@testable import RegletPdf
import RegletXml

/// Internal references without a reachable target (OF-C03; port of the .NET `BookmarkChecks.ReportsReferencesWithoutATarget`
/// and `ResolvesRefField`): DOCX and ODT report links and page references that lead nowhere or into a band, the PDF gives a
/// band-only bookmark a destination on the first page.
final class ReferenceChecks: XCTestCase {
    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    private func write(_ document: PortableDocument, _ format: String) throws -> ([UInt8], [String]) {
        var bytes: [UInt8] = []
        let result = switch format {
        case "docx": try DocxDocumentWriter.write(document, to: &bytes)
        case "odt": try OdtDocumentWriter.write(document, to: &bytes)
        default: try PdfDocumentWriter.write(document, to: &bytes)
        }
        return (bytes, result.warnings.map(\.message))
    }

    func testReportsReferencesWithoutATarget() throws {
        let section = try Section(blocks: [
            Paragraph(inlines: [try Hyperlink(target: "#Reachable", text: "the target"), TextRun(text: " comes later.")]),
            Paragraph(inlines: [try Hyperlink(target: "#Absent", text: "a link without a target")]),
            Paragraph(inlines: [try PageRefField(bookmarkName: "Absent"), TextRun(text: " and "), try Hyperlink(target: "#Absent", text: "the same name again")]),
            Paragraph(inlines: [try Hyperlink(target: "#BandTarget", text: "a link into the footer"), TextRun(text: " and "), try PageRefField(bookmarkName: "BandTarget")]),
            Paragraph(inlines: [try Hyperlink(target: "https://example.com", inlines: [try Bookmark(name: "Reachable"), TextRun(text: "the target itself")])]),
            Paragraph(inlines: [
                TextRun(text: "A note "),
                Footnote(Paragraph(inlines: [try Bookmark(name: "NoteTarget"), try Hyperlink(target: "#AbsentNote", text: "a link inside the note")])),
            ]),
            Paragraph(inlines: [try Hyperlink(target: "#NoteTarget", text: "a link into the note")]),
        ], footer: HeaderFooter(Paragraph(inlines: [
            try Bookmark(name: "BandTarget"), TextRun(text: "the footer "), try Hyperlink(target: "#Reachable", text: "jumps up"),
        ])))
        let document = try PortableDocument(DocumentMetadata(), section)

        let (docx, docxMessages) = try write(document, "docx")
        func has(_ messages: [String], _ text: String) -> Bool { messages.contains { $0.contains(text) } }
        XCTAssertTrue(has(docxMessages, "DOCX: the link to the bookmark 'Absent' has no target"), "\(docxMessages)")
        XCTAssertTrue(has(docxMessages, "the link to the bookmark 'BandTarget' points into a header or footer"))
        XCTAssertTrue(has(docxMessages, "the page reference to the bookmark 'Absent' has no target"))
        XCTAssertTrue(has(docxMessages, "the page reference to the bookmark 'BandTarget' points into a header or footer"))
        XCTAssertTrue(has(docxMessages, "the link to the bookmark 'AbsentNote'"))
        XCTAssertEqual(docxMessages.filter { $0.contains("'Absent'") }.count, 2, "a name is reported once per kind of reference")
        XCTAssertFalse(has(docxMessages, "'Reachable'"))
        XCTAssertFalse(has(docxMessages, "'NoteTarget'"))
        let body = try part(docx, "word/document.xml")
        XCTAssertTrue(body.contains("w:anchor=\"Absent\"") && body.contains("PAGEREF Absent"), "the unresolved reference is written as it is")

        let (odt, odtMessages) = try write(document, "odt")
        XCTAssertTrue(has(odtMessages, "ODT: the link to the bookmark 'Absent' has no target"), "\(odtMessages)")
        XCTAssertTrue(has(odtMessages, "ODT: the page reference to the bookmark 'BandTarget' points into a header or footer"))
        XCTAssertTrue(has(odtMessages, "the link to the bookmark 'AbsentNote'"))
        XCTAssertFalse(has(odtMessages, "'Reachable'"))
        XCTAssertFalse(has(odtMessages, "'NoteTarget'"))
        let content = try part(odt, "content.xml")
        XCTAssertTrue(content.contains("xlink:href=\"#Absent\"") && content.contains("text:ref-name=\"Absent\""))

        let (pdf, pdfMessages) = try write(document, "pdf")
        XCTAssertTrue(has(pdfMessages, "PDF: the link to the bookmark 'Absent' has no target"), "\(pdfMessages)")
        XCTAssertFalse(has(pdfMessages, "'BandTarget'"), "a band bookmark gets a destination: \(pdfMessages)")
        XCTAssertTrue(has(pdfMessages, "the link to the bookmark 'AbsentNote'"))
        XCTAssertTrue(has(pdfMessages, "the page reference to the bookmark 'Absent' is not resolved (bookmark not found)"))
        XCTAssertTrue(PdfStreams.decompress(pdf).contains("(1) Tj"), "the page reference to a band bookmark resolves to the first page")
        XCTAssertFalse(has(pdfMessages, "'NoteTarget'"))
        XCTAssertFalse(has(pdfMessages, "'Reachable'"))
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/Dest (Absent)"), "the unresolved link keeps its annotation")
    }

    /// A REF field shows the text of its bookmark; a missing target is reported once, a band bookmark is a target for it.
    func testReportsRefFieldsWithoutATarget() throws {
        let section = try Section(blocks: [
            Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "range text"), try BookmarkEnd(name: "Range")]),
            Paragraph(inlines: [try Field(instruction: "REF Range")]),
            Paragraph(inlines: [try Field(instruction: "REF Missing")]),
            Paragraph(inlines: [try Field(instruction: "REF \"Two Words\"")]),
            Paragraph(inlines: [try Field(instruction: "REF InBand")]),
        ], footer: HeaderFooter(Paragraph(inlines: [try Bookmark(name: "InBand"), TextRun(text: "band")])))
        let document = try PortableDocument(DocumentMetadata(), section)
        for format in ["docx", "odt", "pdf"] {
            let (_, messages) = try write(document, format)
            XCTAssertTrue(messages.contains { $0.contains("the REF field to the bookmark 'Missing' has no target") }, "\(format): \(messages)")
            XCTAssertEqual(messages.filter { $0.contains("'Missing'") }.count, 1, "\(format): reported once: \(messages)")
            XCTAssertFalse(messages.contains { $0.contains("'Range'") || $0.contains("'InBand'") }, "\(format): \(messages)")
            if format == "docx" {
                XCTAssertTrue(messages.contains { $0.contains("the REF field to the bookmark 'Two Words' has no target") }, "a quoted name is checked")
            }
        }
        XCTAssertNil(ReferenceScan.refTarget("REF \\h"))
        XCTAssertEqual(ReferenceScan.refTarget("ref \"Two Words\" \\h"), "Two Words")
    }
}

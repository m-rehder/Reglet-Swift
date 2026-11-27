import XCTest
import Foundation
@testable import RegletCore
@testable import RegletCrypto
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
import RegletXml

/// Form fields (ADR-0024; port of the .NET `PdfFormChecks`): model rules, the AcroForm in the PDF, the
/// DOCX content controls and the ODT form controls.
final class PdfFormChecks: XCTestCase {
    private static let keys = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures/keys")

    private func pt(_ value: Double) throws -> Length { try Length(points: value) }

    private func text(_ value: String) throws -> Paragraph { Paragraph(inlines: [TextRun(text: value)]) }

    private func field(
        _ kind: FormFieldKind, _ name: String, options: [String]? = nil, value: String? = nil, checked: Bool = false,
        exportValue: String? = nil, multiline: Bool = false, maxLength: Int? = nil, readOnly: Bool = false,
        required: Bool = false, toolTip: String? = nil, fontSize: Double? = nil, width: Length? = nil, height: Length? = nil
    ) throws -> FormField {
        try FormField(
            kind, name: name, width: width, height: height, options: options, value: value, isChecked: checked,
            exportValue: exportValue, multiline: multiline, maxLength: maxLength, readOnly: readOnly, required: required,
            fontSize: try fontSize.map { try Length(points: $0) }, toolTip: toolTip)
    }

    private func document(_ blocks: [Block]) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(blocks: blocks))
    }

    private func writePdf(_ document: PortableDocument, _ options: PdfWriteOptions = .default) throws -> (String, [WriteWarning]) {
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(document, to: &output, options: options)
        return (String(decoding: output, as: UTF8.self), result.warnings)
    }

    private func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    func testRejectsInvalidFields() throws {
        XCTAssertThrowsError(try field(.text, ""))
        XCTAssertThrowsError(try field(.text, "a.b"))
        XCTAssertThrowsError(try field(.dropDown, "d"))
        XCTAssertThrowsError(try field(.dropDown, "d", options: []))
        XCTAssertThrowsError(try field(.dropDown, "d", options: ["a", ""]))
        XCTAssertThrowsError(try field(.text, "t", options: ["a"]))
        XCTAssertThrowsError(try field(.text, "t", width: .zero))
        XCTAssertThrowsError(try field(.dropDown, "d", options: ["a"], value: "b"))
        XCTAssertThrowsError(try field(.text, "t", maxLength: 0))

        let box = try field(.checkBox, "c")
        XCTAssertTrue(box.width.points == 12 && box.height.points == 12)
        let text = try field(.text, "t")
        XCTAssertTrue(text.width.points == 150 && text.height.points == 20)
    }

    func testWritesAcroForm() throws {
        let (pdf, warnings) = try writePdf(document([
            text("Form"),
            field(.text, "name", value: "Maik", maxLength: 20, required: true, toolTip: "Your name"),
            field(.text, "note", multiline: true, readOnly: true),
            field(.dropDown, "country", options: ["DE", "AT"], value: "AT"),
            field(.checkBox, "agree", checked: true),
            field(.radioButton, "pay", exportValue: "card"),
            field(.radioButton, "pay", checked: true, exportValue: "bank"),
            try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [field(.text, "cell")])])]),
        ]))
        XCTAssertTrue(warnings.isEmpty, "\(warnings)")
        XCTAssertEqual(count(pdf, "/Subtype /Widget"), 7)
        XCTAssertTrue(pdf.contains("/AcroForm") && pdf.contains("/DA (/Helv 0 Tf 0 g)") && pdf.contains("/DA (0 g /Helv 10 Tf)"))
        XCTAssertEqual(count(pdf, "/FT /Tx"), 3)
        XCTAssertEqual(count(pdf, "/FT /Ch"), 1)
        XCTAssertEqual(count(pdf, "/FT /Btn"), 2)
        XCTAssertTrue(pdf.contains("/T (name)") && pdf.contains("/T (pay)") && pdf.contains("/Kids ["))
        XCTAssertTrue(pdf.contains("/V /bank") && pdf.contains("/AS /bank") && pdf.contains("/AS /Off"))
        XCTAssertTrue(pdf.contains("/Opt [(DE) (AT) ]") && pdf.contains("/MaxLen 20") && pdf.contains("/TU (Your name)"))
        XCTAssertTrue(pdf.contains("/Ff 2 "))
    }

    func testReportsProblems() throws {
        let (pdf, warnings) = try writePdf(document([
            field(.text, "a"), field(.checkBox, "a"), field(.radioButton, "r"),
            field(.radioButton, "g", exportValue: "x"), field(.radioButton, "g", exportValue: "x"),
        ]))
        let messages = warnings.map(\.message).joined(separator: "|")
        XCTAssertTrue(messages.contains("'a' is used twice"), messages)
        XCTAssertTrue(messages.contains("'r' has no export value"), messages)
        XCTAssertTrue(messages.contains("value 'x' of 'g' is used twice"), messages)
        XCTAssertEqual(count(pdf, "/Subtype /Widget"), 2)
    }

    func testWorksWithSignature() throws {
        let certificate = try X509Certificate(der: [UInt8](Data(contentsOf: Self.keys.appendingPathComponent("signer.cer"))))
        let key = try RsaPrivateKey(pem: String(contentsOf: Self.keys.appendingPathComponent("signer-pkcs8.pem"), encoding: .utf8))
        var options = PdfWriteOptions()
        options.signature = try PdfSignatureOptions(certificate: certificate, privateKey: key)
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(try document([text("x"), field(.text, "name")]), to: &output, options: options)
        let pdf = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(pdf.contains("/SigFlags 3") && pdf.contains("/FT /Tx"))
        XCTAssertTrue(try XCTUnwrap(PdfSignatureReader.read(output).first).isValid)
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    private func allKinds(odt: Bool) throws -> [Block] {
        [
            try text("before"),
            try field(.text, "name", value: "Maik & <Co>", maxLength: odt ? 30 : nil, toolTip: "Your name",
                      fontSize: odt ? nil : 12, width: odt ? try Length(centimeters: 5) : nil, height: odt ? try Length(centimeters: 0.8) : nil),
            try field(.text, "note", value: "one\ntwo", multiline: true, readOnly: true),
            try field(.text, "empty"),
            try field(.dropDown, "country", options: ["DE", "AT"], value: "AT"),
            try field(.checkBox, "agree", checked: true),
            try field(.checkBox, "later"),
            try field(.radioButton, "pay", exportValue: "card"),
            try field(.radioButton, "pay", checked: true, exportValue: "bank"),
            try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [try field(.checkBox, "cell", checked: true)])])]),
            try text("after"),
        ]
    }

    private func checkRead(_ read: [Block], odt: Bool) throws {
        let fields = read.compactMap { $0 as? FormField }
        XCTAssertEqual(fields.count, 8)
        func named(_ name: String) throws -> FormField { try XCTUnwrap(fields.first { $0.name == name }) }
        let name = try named("name")
        XCTAssertTrue(name.value == "Maik & <Co>" && name.toolTip == "Your name")
        if odt {
            XCTAssertEqual(name.maxLength, 30)
            XCTAssertEqual(name.width.points, try Length(centimeters: 5).points, accuracy: 0.5)
            XCTAssertEqual(name.height.points, try Length(centimeters: 0.8).points, accuracy: 0.5)
        } else {
            XCTAssertEqual(name.fontSize?.points, 12)
        }
        let note = try named("note")
        XCTAssertTrue(note.multiline && note.readOnly)
        XCTAssertEqual(note.value, "one\ntwo")
        XCTAssertNil(try named("empty").value)
        let country = try named("country")
        XCTAssertTrue(country.kind == .dropDown && country.options == ["DE", "AT"] && country.value == "AT")
        XCTAssertTrue(try named("agree").isChecked)
        XCTAssertFalse(try named("later").isChecked)
        let radios = fields.filter { $0.name == "pay" }
        XCTAssertEqual(radios.count, 2)
        XCTAssertTrue(radios.allSatisfy { $0.kind == .radioButton })
        XCTAssertTrue(radios[0].exportValue == "card" && !radios[0].isChecked && radios[1].exportValue == "bank" && radios[1].isChecked)
        XCTAssertEqual(read.filter { $0 is Paragraph }.count, 2)
        let cell = try XCTUnwrap(read.compactMap { $0 as? TableBlock }.first?.rows[0].cells[0].blocks.first as? FormField)
        XCTAssertTrue(cell.name == "cell" && cell.isChecked)
    }

    func testRoundTripsDocx() throws {
        var output: [UInt8] = []
        let result = try DocxDocumentWriter.write(document(allKinds(odt: false)), to: &output)
        XCTAssertEqual(result.warnings.filter { $0.message.contains("radio button") }.count, 2, "\(result.warnings)")
        let xml = try part(output, "word/document.xml")
        XCTAssertEqual(count(xml, "<w:sdt>"), 9)
        XCTAssertTrue(xml.contains("<w:dropDownList>") && xml.contains("w14:checkbox") && xml.contains("<w:text w:multiLine=\"1\"")
            && xml.contains("sdtContentLocked") && xml.contains("<w:showingPlcHdr"))

        let read = try DocxDocumentReader.read(output).document.sections[0].blocks
        try checkRead(read, odt: false)

        var again: [UInt8] = []
        _ = try DocxDocumentWriter.write(document(read), to: &again)
        XCTAssertEqual(try DocxDocumentReader.read(again).document.sections[0].blocks.filter { $0 is FormField }.count, 8)

        // A date control stays text.
        let date = try XmlPullParser.parse(Array(
            "<w:sdt xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:sdtPr><w:date/></w:sdtPr><w:sdtContent><w:r><w:t>2026-11-17</w:t></w:r></w:sdtContent></w:sdt>".utf8))
        XCTAssertNil(DocxFormControls.tryRead(date))
    }

    func testRoundTripsOdt() throws {
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(document(allKinds(odt: true)), to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let xml = try part(output, "content.xml")
        XCTAssertTrue(xml.contains("<office:forms"))
        XCTAssertEqual(count(xml, "<draw:control "), 9)
        XCTAssertTrue(xml.contains("<form:textarea") && xml.contains("<form:listbox") && xml.contains("<form:checkbox") && xml.contains("<form:radio"))

        let read = try OdtDocumentReader.read(output)
        XCTAssertFalse(read.warnings.contains { $0.message.contains("form control") || $0.message.contains("drawing object") }, "\(read.warnings)")
        try checkRead(read.document.sections[0].blocks, odt: true)

        var again: [UInt8] = []
        _ = try OdtDocumentWriter.write(document(read.document.sections[0].blocks), to: &again)
        XCTAssertEqual(try OdtDocumentReader.read(again).document.sections[0].blocks.filter { $0 is FormField }.count, 8)
    }

    // LibreOffice writes a multi-line text as form:text with the line breaks in the value (checked 2026-11-17).
    func testReadsLibreOfficeMultiline() throws {
        var source: [UInt8] = []
        _ = try OdtDocumentWriter.write(document([field(.text, "note", value: "a\nb", multiline: true)]), to: &source)
        var xml = try part(source, "content.xml")
        let start = try XCTUnwrap(xml.range(of: "<form:textarea"))
        let end = try XCTUnwrap(xml.range(of: "</form:textarea>"))
        let element = String(xml[start.lowerBound..<end.upperBound])
        let attributes = String(element[..<element.firstIndex(of: ">")!]).replacingOccurrences(of: "<form:textarea", with: "<form:text")
        xml.replaceSubrange(start.lowerBound..<end.upperBound, with: attributes + " form:current-value=\"a&#10;b\"/>")
        let zip = try ZipReader(source)
        let target = ZipWriter()
        for entry in zip.allEntries {
            _ = try target.add(entry.name, entry.name == "content.xml" ? Array(xml.utf8) : try XCTUnwrap(try zip.read(entry.name)))
        }
        let field = try XCTUnwrap(try OdtDocumentReader.read(target.finalize()).document.sections[0].blocks.compactMap { $0 as? FormField }.first)
        XCTAssertTrue(field.multiline)
        XCTAssertEqual(field.value, "a\nb")
    }

    func testOdtReportsWhatItDoesNotWrite() throws {
        var plain: [UInt8] = []
        let reported = try OdtDocumentWriter.write(document([field(.text, "r", required: true)]), to: &plain)
        XCTAssertTrue(reported.warnings.contains { $0.message.contains("'Required' and 'FontSize' of the form field 'r'") })

        let banded = try PortableDocument(DocumentMetadata(), Section(
            blocks: [text("body")], header: HeaderFooter(try field(.text, "h"))))
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(banded, to: &output)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("form fields in the header") })
    }
}

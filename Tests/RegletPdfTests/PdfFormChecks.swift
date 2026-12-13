import XCTest
import Foundation
@testable import RegletCore
@testable import RegletCrypto
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
@testable import RegletFonts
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

        // Review: flattening every field keeps the signature (it is no field to draw); named, it is reported and kept.
        var flat: [UInt8] = []
        let all = try PdfForm.flatten(output, to: &flat)
        XCTAssertTrue(try PdfSignatureReader.read(flat).count == 1 && all.warnings.count == 1
                      && all.warnings[0].message.contains("report the signature as broken"),
                      "flattening keeps the signature and says that it breaks: " + all.warnings.map(\.message).joined(separator: " | "))
        let signatureName = try XCTUnwrap(try PdfForm.read(output).fields.first { $0.kind == .signature }).name
        var ignored: [UInt8] = []
        let named = try PdfForm.flatten(output, to: &ignored, names: [signatureName])
        XCTAssertTrue(named.warnings.contains { $0.message.contains("is a signature") }, "a named signature is reported")

        // A form field updated after signing: the signature stays valid over its revision.
        var filled: [UInt8] = []
        let afterSigning = try PdfForm.fill(output, to: &filled, values: ["name": "Ada"])
        XCTAssertTrue(afterSigning.warnings.contains { $0.message.contains("changes after the signature") }, "filling a signed form is reported")
        XCTAssertTrue(try XCTUnwrap(PdfSignatureReader.read(filled).first).isValid)
        XCTAssertEqual(try PdfForm.read(filled).fields.first { $0.name == "name" }?.value, "Ada")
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
        let original = try part(source, "content.xml")
        // LibreOffice reads a text area as one line (and exports it to PDF so) unless the control says MultiLine.
        XCTAssertTrue(original.contains("form:property-name=\"MultiLine\""))

        // LibreOffice saves it as form:text: with line breaks in the value, or with the MultiLine property.
        func patched(_ replacement: String) throws -> FormField {
            var xml = original
            let start = try XCTUnwrap(xml.range(of: "<form:textarea"))
            let end = try XCTUnwrap(xml.range(of: "</form:textarea>"))
            let element = String(xml[start.lowerBound..<end.upperBound])
            let attributes = String(element[..<element.firstIndex(of: ">")!]).replacingOccurrences(of: "<form:textarea", with: "<form:text")
            xml.replaceSubrange(start.lowerBound..<end.upperBound, with: attributes + replacement)
            let zip = try ZipReader(source)
            let target = ZipWriter()
            for entry in zip.allEntries {
                _ = try target.add(entry.name, entry.name == "content.xml" ? Array(xml.utf8) : try XCTUnwrap(try zip.read(entry.name)))
            }
            return try XCTUnwrap(try OdtDocumentReader.read(target.finalize()).document.sections[0].blocks.compactMap { $0 as? FormField }.first)
        }
        let broken = try patched(" form:current-value=\"a&#10;b\"/>")
        XCTAssertTrue(broken.multiline)
        XCTAssertEqual(broken.value, "a\nb")
        let marked = try patched(" form:current-value=\"ab\"><form:properties><form:property form:property-name=\"MultiLine\" office:value-type=\"boolean\" office:boolean-value=\"true\"/></form:properties></form:text>")
        XCTAssertTrue(marked.multiline)
        XCTAssertEqual(marked.value, "ab")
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

    // MARK: Existing forms (ADR-0052)

    private func pdfBytes(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: .default)
        return output
    }

    func testReadsFillsAndFlattensOwnForm() throws {
        let original = try pdfBytes(try document([
            text("Form"),
            field(.text, "name", value: "x", maxLength: 30),
            field(.checkBox, "news"),
            field(.radioButton, "size", exportValue: "s"),
            field(.radioButton, "size", checked: true, exportValue: "l"),
            field(.dropDown, "country", options: ["DE", "CH"], value: "DE"),
            field(.text, "note", multiline: true, readOnly: true, height: pt(60)),
        ]))
        let read = try PdfForm.read(original)
        let fields = Dictionary(uniqueKeysWithValues: read.fields.map { ($0.name, $0) })
        XCTAssertEqual(fields.count, 5)
        XCTAssertEqual(fields["name"]?.kind, .text)
        XCTAssertEqual(fields["name"]?.value, "x")
        XCTAssertEqual(fields["name"]?.maxLength, 30)
        XCTAssertEqual(fields["name"]?.page, 1)
        XCTAssertEqual(fields["news"]?.kind, .checkBox)
        XCTAssertEqual(fields["size"]?.kind, .radioButton)
        XCTAssertEqual(fields["size"]?.value, "l")
        XCTAssertEqual(fields["size"]?.options.map(\.exportValue), ["s", "l"])
        XCTAssertEqual(fields["country"]?.kind, .comboBox)
        XCTAssertEqual(fields["country"]?.options.map(\.text), ["DE", "CH"])
        XCTAssertTrue(fields["note"]?.multiline == true && fields["note"]?.readOnly == true)

        var filled: [UInt8] = []
        let result = try PdfForm.fill(original, to: &filled, values: [
            "name": "Ada Lovelace", "news": "true", "size": "s", "country": "CH", "note": "First line\nSecond line",
            "missing": "x", "size2": "x",
        ])
        XCTAssertEqual(Array(filled.prefix(original.count)), original, "an update keeps the original bytes")
        XCTAssertEqual(result.warnings.filter { $0.message.contains("no field is named") }.count, 2)
        let again = Dictionary(uniqueKeysWithValues: try PdfForm.read(filled).fields.map { ($0.name, $0.value) })
        XCTAssertEqual(again["name"], "Ada Lovelace")
        XCTAssertEqual(again["size"], "s")
        XCTAssertEqual(again["country"], "CH")
        XCTAssertEqual(again["note"], "First line\nSecond line")
        XCTAssertNotEqual(again["news"], "Off")
        var wrongOutput: [UInt8] = []
        let wrong = try PdfForm.fill(original, to: &wrongOutput, values: ["country": "FR", "size": "m", "news": "maybe", "name": String(repeating: "a", count: 31), "note": "Ω"])
        XCTAssertEqual(wrong.warnings.count, 5, wrong.warnings.map(\.message).joined(separator: " | "))

        var flat: [UInt8] = []
        let flatResult = try PdfForm.flatten(filled, to: &flat)
        XCTAssertTrue(flatResult.warnings.isEmpty, flatResult.warnings.map(\.message).joined(separator: " | "))
        XCTAssertTrue(try PdfForm.read(flat).fields.isEmpty)
        let page = try PdfDocumentReader.readPageTexts(flat)[0]
        XCTAssertTrue(page.contains("Ada Lovelace") && page.contains("CH") && page.contains("Second line"), page)
        var partly: [UInt8] = []
        try PdfForm.flatten(filled, to: &partly, names: ["name"])
        XCTAssertEqual(try PdfForm.read(partly).fields.map(\.name).sorted(), ["country", "news", "note", "size"])
        // Review: a page flattened in two steps keeps both values.
        var twice: [UInt8] = []
        try PdfForm.flatten(partly, to: &twice, names: ["country"])
        let twiceText = try PdfDocumentReader.readPageTexts(twice)[0]
        XCTAssertTrue(twiceText.contains("Ada Lovelace") && twiceText.contains("CH"), twiceText)
    }

    func testReadsForeignFieldTree() throws {
        // A form as other programs write it: a parent with kids, inherited entries, a radio group with /Opt, the
        // AcroForm in the catalog itself with an XFA entry and a calculation order.
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 7 0 R] /DA (/Helv 0 Tf 0 0 1 rg) /XFA 9 0 R /CO [5 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [5 0 R 6 0 R 8 0 R 10 0 R] /Resources << >> >>",
            "<< /T (person) /FT /Tx /Kids [5 0 R 6 0 R] >>",
            "<< /T (name) /Type /Annot /Subtype /Widget /Rect [10 250 150 270] /P 3 0 R /Parent 4 0 R /Q 1 >>",
            "<< /T (city) /Type /Annot /Subtype /Widget /Rect [10 220 150 240] /P 3 0 R /Parent 4 0 R /V (Bern) >>",
            "<< /T (choice) /FT /Btn /Ff 49152 /Opt [(yes) (no)] /V /1 /Kids [8 0 R 10 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /Rect [10 180 22 192] /Parent 7 0 R /AS /Off /AP << /N << /0 11 0 R /Off 11 0 R >> >> >>",
            "<< /Length 0 >>\nstream\n\nendstream",
            "<< /Type /Annot /Subtype /Widget /Rect [30 180 42 192] /Parent 7 0 R /AS /1 /AP << /N << /1 11 0 R /Off 11 0 R >> >> >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 12 12] /Length 0 >>\nstream\n\nendstream",
        ]
        var pdf = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let bytes = Array(pdf.utf8)
        let read = try PdfForm.read(bytes)
        XCTAssertEqual(read.fields.map { "\($0.name):\($0.kind):\($0.value ?? "")" }, ["person.name:text:", "person.city:text:Bern", "choice:radioButton:1"])
        XCTAssertTrue(read.warnings.contains { $0.message.contains("XFA") } && read.warnings.contains { $0.message.contains("JavaScript") })

        var filled: [UInt8] = []
        let result = try PdfForm.fill(bytes, to: &filled, values: ["person.name": "Grace", "choice": "yes"])
        let after = try PdfForm.read(filled)
        XCTAssertEqual(after.fields.map { "\($0.name):\($0.value ?? "")" }, ["person.name:Grace", "person.city:Bern", "choice:0"])
        XCTAssertFalse(after.warnings.contains { $0.message.contains("XFA") })
        XCTAssertTrue(result.warnings.contains { $0.message.contains("XFA form is removed") })
        let appended = String(decoding: filled[bytes.count...], as: UTF8.self)
        XCTAssertTrue(appended.contains("0 0 1 rg") && appended.contains("(Grace) Tj"), appended)
        var flat: [UInt8] = []
        try PdfForm.flatten(filled, to: &flat)
        XCTAssertTrue(try PdfForm.read(flat).fields.isEmpty)
        XCTAssertTrue(try PdfDocumentReader.readPageTexts(flat)[0].contains("Grace"))
        // Review: one kid flattened leaves its sibling in the parent; both flattened, the parent goes too.
        var one: [UInt8] = []
        try PdfForm.flatten(filled, to: &one, names: ["person.name"])
        XCTAssertEqual(try PdfForm.read(one).fields.map(\.name), ["person.city", "choice"])
        var both: [UInt8] = []
        try PdfForm.flatten(one, to: &both, names: ["person.city"])
        XCTAssertEqual(try PdfForm.read(both).fields.map(\.name), ["choice"])
    }

    func testFillsWithEmbeddedFont() throws {
        // ADR-0052: a value Helvetica cannot show is drawn in an embedded font of the options (a subset with ToUnicode).
        let original = try pdfBytes(try document([field(.text, "name"), field(.text, "city")]))
        let cmap = PdfSyntheticTrueTypeFont.cmap12([(0x03A9, 1), (0x03BC, 2), (0x03B5, 3), (0x20, 4)]) // Ω μ ε space
        let greek = try FontFace.load(PdfShapingFixture.font(cmap: cmap))
        let options = PdfFormFillOptions(fonts: try FontCollection.empty.add("GreekSans", greek))
        var filled: [UInt8] = []
        let result = try PdfForm.fill(original, to: &filled, values: ["name": "Ωμε με", "city": "Bern"], options: options)
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.map(\.message).joined(separator: " | "))
        let appended = String(decoding: filled[original.count...], as: UTF8.self)
        XCTAssertTrue(appended.contains("/Type0") && appended.contains("/FontFile2") && appended.contains("(Bern) Tj"))
        XCTAssertEqual(try PdfForm.read(filled).fields.first { $0.name == "name" }?.value, "Ωμε με")
        var flat: [UInt8] = []
        try PdfForm.flatten(filled, to: &flat)
        let text = try PdfDocumentReader.readPageTexts(flat)[0]
        XCTAssertTrue(text.contains("Ωμε με") && text.contains("Bern"), text)

        // One family for every value: a value it cannot show is reported; without fonts the Greek value is not filled.
        var forced: [UInt8] = []
        let only = try PdfForm.fill(original, to: &forced, values: ["name": "Ωμ", "city": "Bern"],
                                    options: PdfFormFillOptions(fonts: options.fonts, fontFamily: "GreekSans"))
        XCTAssertEqual(only.warnings.count, 1)
        XCTAssertTrue(only.warnings.first?.message.contains("\"city\"") == true)
        var plain: [UInt8] = []
        XCTAssertEqual(try PdfForm.fill(original, to: &plain, values: ["name": "Ωμ"]).warnings.count, 1)
    }

    /// A PDF from object bodies: object n is the n-th string, the catalog is object 1.
    private func handmade(_ objects: String...) -> [UInt8] {
        var pdf = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Array(pdf.utf8)
    }

    func testFillsCombsRichTextAndLists() throws {
        // ADR-0052: a comb field draws a character per cell, a rich text field drops its stale rich value, a list box
        // with multiple selection takes several entries (an array value, /I) and shows all entries with the chosen ones.
        let form = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R 6 0 R] /DA (/Helv 10 Tf 0 g) >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R 5 0 R 6 0 R] >>",
            "<< /T (zip) /FT /Tx /Ff 16777216 /MaxLen 5 /Subtype /Widget /Rect [10 250 110 270] >>",
            "<< /T (rich) /FT /Tx /Ff 33554432 /V (old) /RV (<body>old</body>) /Subtype /Widget /Rect [10 220 150 240] >>",
            "<< /T (colors) /FT /Ch /Ff 2097152 /Opt [(Red) (Green) (Blue)] /Subtype /Widget /Rect [10 150 150 210] >>")
        var filled: [UInt8] = []
        let result = try PdfForm.fill(form, to: &filled, values: ["zip": "12345", "rich": "new", "colors": "Red\nBlue"])
        let appended = String(decoding: filled[form.count...], as: UTF8.self)
        let read = Dictionary(uniqueKeysWithValues: try PdfForm.read(filled).fields.map { ($0.name, $0.value) })
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.map(\.message).joined(separator: " | "))
        XCTAssertEqual(read["zip"], "12345")
        XCTAssertEqual(read["rich"], "new")
        XCTAssertEqual(read["colors"], "Red, Blue")
        XCTAssertTrue(appended.contains("(1) Tj") && appended.contains("(5) Tj"), "a comb draws each character")
        XCTAssertTrue(!appended.contains("/RV") && appended.contains("/I [0 2 ]") && appended.contains("(Green) Tj")
            && appended.contains("0.6 0.75 0.85 rg"), "no rich value; the list with its indexes and highlight: " + appended)
        var ignored: [UInt8] = []
        let single = try PdfForm.fill(handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R] >>",
            "<< /T (one) /FT /Ch /Opt [(A) (B)] /Subtype /Widget /Rect [10 150 150 210] >>"), to: &ignored, values: ["one": "A\nB"])
        XCTAssertEqual(single.warnings.count, 1)
        XCTAssertTrue(single.warnings.first?.message.contains("takes one entry") == true, "a list without multiple selection takes one entry")

        // Flatten draws a value the form leaves to the viewer in a font of the options.
        let cmap = PdfSyntheticTrueTypeFont.cmap12([(0x03A9, 1), (0x03BC, 2)]) // Ω μ
        let greek = try FontFace.load(PdfShapingFixture.font(cmap: cmap))
        let viewer = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /NeedAppearances true >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R] >>",
            "<< /T (name) /FT /Tx /V <FEFF03A903BC> /Subtype /Widget /Rect [10 250 150 270] >>")
        var flat: [UInt8] = []
        let flatResult = try PdfForm.flatten(viewer, to: &flat, options: PdfFormFillOptions(fonts: try FontCollection.empty.add("GreekSans", greek)))
        XCTAssertTrue(flatResult.warnings.isEmpty, "flattened in the font of the options: " + flatResult.warnings.map(\.message).joined(separator: " | "))
        XCTAssertTrue(try PdfDocumentReader.readPageTexts(flat)[0].contains("Ωμ"))
    }

    func testFillsEncryptedForm() throws {
        // ADR-0052: an encrypted form is filled and flattened with its password; the update is encrypted with its key.
        var writeOptions = PdfWriteOptions.default
        writeOptions.encryption = PdfEncryptionOptions(userPassword: "user", ownerPassword: "owner")
        var source: [UInt8] = []
        _ = try PdfDocumentWriter.write(try document([field(.text, "name"), field(.checkBox, "ok")]), to: &source, options: writeOptions)
        var filled: [UInt8] = []
        let result = try PdfForm.fill(source, to: &filled, values: ["name": "Secret Agent", "ok": "true"], options: PdfFormFillOptions(password: "user"))
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.map(\.message).joined(separator: " | "))
        let appended = String(decoding: filled[source.count...].map { UInt16($0) }, as: UTF16.self)
        XCTAssertTrue(!appended.contains("Secret Agent") && appended.contains("/Encrypt"), "the update is encrypted and names its handler")
        let read = Dictionary(uniqueKeysWithValues: try PdfForm.read(filled, options: PdfReadOptions(password: "owner")).fields.map { ($0.name, $0.value) })
        XCTAssertEqual(read["name"], "Secret Agent")
        XCTAssertNotEqual(read["ok"], "Off")
        var flat: [UInt8] = []
        try PdfForm.flatten(filled, to: &flat, options: PdfFormFillOptions(password: "user"))
        XCTAssertTrue(try PdfDocumentReader.readPageTexts(flat, options: PdfReadOptions(password: "user"))[0].contains("Secret Agent"), "flattened in the encrypted file")
        var ignored: [UInt8] = []
        XCTAssertThrowsError(try PdfForm.fill(source, to: &ignored, values: ["name": "x"], options: PdfFormFillOptions(password: "wrong"))) { error in
            guard case .validation = error as? RegletError else { return XCTFail("a wrong password is an error before anything is written: \(error)") }
        }

        // Review: the permissions of the user password hold; the owner password may do all.
        var lockedOptions = PdfWriteOptions.default
        lockedOptions.encryption = PdfEncryptionOptions(userPassword: "user", ownerPassword: "owner", permissions: .print)
        var locked: [UInt8] = []
        _ = try PdfDocumentWriter.write(try document([field(.text, "name"), field(.checkBox, "ok")]), to: &locked, options: lockedOptions)
        for flatten in [false, true] {
            XCTAssertThrowsError(flatten
                ? try PdfForm.flatten(locked, to: &ignored, options: PdfFormFillOptions(password: "user"))
                : try PdfForm.fill(locked, to: &ignored, values: ["name": "x"], options: PdfFormFillOptions(password: "user"))) { error in
                guard case let .validation(message)? = error as? RegletError, message.contains("permissions") else {
                    return XCTFail("refused by the permissions (flatten: \(flatten)): \(error)")
                }
            }
        }
        XCTAssertTrue(try PdfForm.fill(locked, to: &ignored, values: ["name": "x"], options: PdfFormFillOptions(password: "owner")).warnings.isEmpty, "the owner may fill")
    }

    func testFillsAuditCases() throws {
        let pageObject = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R] >>"
        let pages = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
        func tail(_ original: [UInt8], _ result: [UInt8]) -> String { "\n" + String(decoding: result[original.count...].map { UInt16($0) }, as: UTF16.self) }
        func fill(_ form: [UInt8], _ values: [String: String]) throws -> ([UInt8], WriteResult) {
            var output: [UInt8] = []
            let result = try PdfForm.fill(form, to: &output, values: values)
            return (output, result)
        }
        func flatten(_ form: [UInt8]) throws -> ([UInt8], WriteResult) {
            var output: [UInt8] = []
            let result = try PdfForm.flatten(form, to: &output)
            return (output, result)
        }

        // A trailer whose /Size is below the objects of the table: the new objects get numbers above all of them, not
        // the page's.
        let small = Array(String(decoding: handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>", pages, pageObject, "<< >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /Rect [100 700 300 720] >>"), as: UTF8.self)
            .replacingOccurrences(of: "/Size 6", with: "/Size 3").utf8)
        let (smallFilled, smallResult) = try fill(small, ["name": "Hello"])
        let smallTail = tail(small, smallFilled)
        XCTAssertTrue(smallResult.warnings.isEmpty && smallTail.contains("\n6 0 obj\n") && !smallTail.contains("\n3 0 obj\n")
                      && !smallTail.contains("\n4 0 obj\n"), "a small /Size does not make the update replace objects")
        XCTAssertEqual(try PdfForm.read(smallFilled).fields.first?.value, "Hello", "the form with a small /Size is filled")

        // A check box whose on states are named like the words for true: the named state is set, not the first one.
        let boxes = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>", pages,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R 6 0 R] >>",
            "<< /FT /Btn /T (choice) /V /Off /Kids [5 0 R 6 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /Parent 4 0 R /Rect [10 180 22 192] /AS /Off /AP << /N << /0 7 0 R /Off 7 0 R >> >> >>",
            "<< /Type /Annot /Subtype /Widget /Parent 4 0 R /Rect [30 180 42 192] /AS /Off /AP << /N << /1 7 0 R /Off 7 0 R >> >> >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 12 12] /Length 0 >>\nstream\n\nendstream")
        XCTAssertTrue(tail(boxes, try fill(boxes, ["choice": "1"]).0).contains("/V /1"), "the state \"1\" of a check box is that state")
        XCTAssertTrue(tail(boxes, try fill(boxes, ["choice": "true"]).0).contains("/V /0"), "true is the first state of a check box")

        // Two fields of one name: both get the value.
        let twins = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 4 0 R] >> >>", pages,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R 4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /Rect [100 600 300 620] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /Rect [100 700 300 720] >>")
        XCTAssertEqual(try PdfForm.read(try fill(twins, ["name": "Hello"]).0).fields.map(\.value), ["Hello", "Hello"], "fields of one name are all filled")

        // One widget listed many times, among the kids and the annotations: one appearance, not one for each mention.
        let times = 300
        let repeated = Array(repeating: "5 0 R", count: times).joined(separator: " ")
        let list = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>", pages,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [\(repeated)] >>",
            "<< /FT /Ch /T (list) /Opt [\((0..<times).map { "(o\($0))" }.joined(separator: " "))] /V (o1) /Kids [\(repeated)] >>",
            "<< /Type /Annot /Subtype /Widget /Parent 4 0 R /Rect [100 600 300 700] >>")
        let listFilled = try fill(list, ["list": "o2"]).0
        let listFlat = try flatten(list).0
        XCTAssertTrue(listFilled.count < 10 * list.count && listFlat.count < 10 * list.count,
                      "a repeated widget is drawn once (\(list.count) -> \(listFilled.count) and \(listFlat.count) bytes)")

        // A long value in a very wide multiline field: wrapped in linear time (it took seconds).
        let wide = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>", pages, pageObject, "<< >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /Ff 4096 /T (note) /Rect [0 0 1000000000 50] /V (\(Array(repeating: "a", count: 40_000).joined(separator: " "))) >>")
        let start = Date()
        _ = try flatten(wide)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "a long line is wrapped in linear time")
        let wrapped = try fill(handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>", pages, pageObject, "<< >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /Ff 4096 /T (note) /DA (/Helv 10 Tf 0 g) /Rect [0 0 60 100] >>"), ["note": "aaaa bbbb cccc  dddd\neeee"]).0
        let wrappedText = String(decoding: wrapped.map { UInt16($0) }, as: UTF16.self)
        XCTAssertTrue(wrappedText.contains("(aaaa bbbb) Tj") && wrappedText.contains("(cccc  dddd) Tj") && wrappedText.contains("(eeee) Tj"),
                      "a multiline value breaks at the spaces that fit")

        // A certified file (/Perms /DocMDP): filling says that the values are changes after the signature.
        let certified = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> /Perms << /DocMDP 4 0 R >> >>", pages, pageObject, "<< /Type /Sig >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /Rect [100 700 300 720] >>")
        let certifiedResult = try fill(certified, ["name": "Hello"]).1
        XCTAssertTrue(certifiedResult.warnings.count == 1 && certifiedResult.warnings[0].message.contains("signed or certified"), "filling a certified form is reported")

        // A signed signature field (/V): flattening the other fields changes the pages the signature covers.
        let signed = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 4 0 R] /SigFlags 3 >> >>", pages,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R 4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (sig) /Rect [0 0 0 0] /V << /Type /Sig >> >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ada) /Rect [100 700 300 720] >>")
        let signedFlat = try flatten(signed).1
        XCTAssertTrue(signedFlat.warnings.count == 1 && signedFlat.warnings[0].message.contains("report the signature as broken"), "flattening a signed form is reported")
        let untouched = try fill(certified, ["other": "Hello"]).1
        XCTAssertTrue(untouched.warnings.count == 1 && untouched.warnings[0].message.contains("no field is named"), "a certified form that stays as it is has no signature warning")
    }

    func testFillsReviewCases() throws {
        // The form's /DA is the default of a field without one; a password field shows stars; nothing to fill writes nothing.
        let form = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R] /DA (/Helv 20 Tf 1 0 0 rg) >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Annots [4 0 R 5 0 R] >>",
            "<< /T (plain) /FT /Tx /Subtype /Widget /Rect [10 250 150 280] >>",
            "<< /T (pw) /FT /Tx /Ff 8192 /Subtype /Widget /Rect [10 200 150 230] >>")
        var filled: [UInt8] = []
        try PdfForm.fill(form, to: &filled, values: ["plain": "Big", "pw": "s3cret"])
        let appended = String(decoding: filled[form.count...].map { UInt16($0) }, as: UTF16.self)
        let big = try XCTUnwrap(appended.range(of: "(Big) Tj"))
        let streamStart = try XCTUnwrap(appended[..<big.lowerBound].range(of: "stream", options: .backwards))
        let plainStream = appended[streamStart.lowerBound..<big.lowerBound]
        XCTAssertTrue(plainStream.contains("/Helv 20 Tf") && plainStream.contains("1 0 0 rg"), "the form's /DA: " + plainStream)
        XCTAssertTrue(appended.contains("(******) Tj") && !appended.contains("(s3cret) Tj"), "a password field draws stars")
        var same: [UInt8] = []
        try PdfForm.fill(form, to: &same, values: ["missing": "x"])
        XCTAssertEqual(same, form, "nothing to fill: the file unchanged")

        // An object of another generation is reported (the update writes generation 0).
        var lines = String(decoding: form, as: UTF8.self).replacingOccurrences(of: "4 0 obj", with: "4 1 obj")
            .components(separatedBy: "\n")
        let entry = try XCTUnwrap(lines.firstIndex(of: "xref")) + 2 + 4
        lines[entry] = lines[entry].replacingOccurrences(of: " 00000 n", with: " 00001 n")
        var ignored: [UInt8] = []
        let generation = try PdfForm.fill(Array(lines.joined(separator: "\n").utf8), to: &ignored, values: ["plain": "x"])
        XCTAssertTrue(generation.warnings.contains { $0.message.contains("generation 1") }, "another generation is reported: "
            + generation.warnings.map(\.message).joined(separator: " | "))
    }

    func testTagsFields() throws {
        // PDF/UA: each widget has a Form element in the reading order that references it (OBJR) and a /StructParent key
        // the parent tree maps to that element; a skipped field leaves no element behind.
        let bytes = try pdfBytes(try document([text("Before"), field(.text, "name", toolTip: "Your name"), field(.text, "name"), text("After")]))
        let pdf = String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
        let form = try XCTUnwrap(pdf.range(of: #"/S /Form /P \d+ 0 R /Pg \d+ 0 R /Alt \(Your name\) /K <</Type /OBJR /Obj (\d+) 0 R"#, options: .regularExpression))
        XCTAssertEqual(pdf.components(separatedBy: "/S /Form").count, 2)
        let widget = String(pdf[form].split(separator: " ").dropLast(2).last!)
        let structParent = try XCTUnwrap(pdf.range(of: widget + #" 0 obj\n<</Type /Annot /Subtype /Widget [^>]*?/StructParent (\d+)"#, options: .regularExpression))
        let key = String(pdf[structParent].split(separator: " ").last!)
        let elementRange = try XCTUnwrap(pdf.range(of: #"(\d+) 0 obj\n<</Type /StructElem /S /Form"#, options: .regularExpression))
        let element = String(pdf[elementRange].split(separator: " ").first!)
        let numsStart = try XCTUnwrap(pdf.range(of: "/Nums ["))
        let nums = pdf[numsStart.lowerBound...].prefix { $0 != ">" }
        XCTAssertTrue(nums.contains("]" + key + " " + element + " 0 R"), String(nums))

        // Review: a field in a table cell is a kid of the cell's paragraph, next to its content, so the tree reaches it.
        let cellBytes = try pdfBytes(try document([
            try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [field(.text, "inCell")])])]),
        ]))
        let cell = String(decoding: cellBytes.map { UInt16($0) }, as: UTF16.self)
        let formMatch = try XCTUnwrap(cell.firstMatch(of: try Regex(#"(\d+) 0 obj\n<</Type /StructElem /S /Form /P (\d+) 0 R"#)))
        let formNumber = String(try XCTUnwrap(formMatch.output[1].substring))
        let parentNumber = String(try XCTUnwrap(formMatch.output[2].substring))
        let parentObject = try XCTUnwrap(cell.firstMatch(of: try Regex(parentNumber + #" 0 obj\n<</Type /StructElem [^\n]*"#)))
        XCTAssertTrue(cell[parentObject.range].contains(formNumber + " 0 R"), "the Form element is reachable: " + cell[parentObject.range])
    }

    func testWritesFieldsInBands() throws {
        // A field of a header is drawn on every page: one field with a widget per page, filled and flattened on all.
        var blocks: [Block] = []
        for page in 1...3 {
            blocks.append(try text("Page \(page)"))
            if page < 3 { blocks.append(PageBreak()) }
        }
        let section = try Section(blocks: blocks, header: HeaderFooter(try field(.text, "reference", value: "R-1")))
        var output: [UInt8] = []
        let written = try PdfDocumentWriter.write(try PortableDocument(DocumentMetadata(), section), to: &output, options: .default)
        let fields = try PdfForm.read(output).fields
        XCTAssertTrue(written.warnings.isEmpty, written.warnings.map(\.message).joined(separator: " | "))
        XCTAssertEqual(fields.map(\.name), ["reference"])
        XCTAssertEqual(fields.first?.value, "R-1")
        XCTAssertEqual(fields.first?.page, 1)
        let text = String(decoding: output.map { UInt16($0) }, as: UTF16.self)
        XCTAssertNotNil(text.range(of: #"/Kids \[\d+ 0 R \d+ 0 R \d+ 0 R \]"#, options: .regularExpression))
        XCTAssertEqual(text.components(separatedBy: "/S /Form").count, 4, "each widget of the header is tagged")
        var filled: [UInt8] = []
        try PdfForm.fill(output, to: &filled, values: ["reference": "R-2"])
        var flat: [UInt8] = []
        try PdfForm.flatten(filled, to: &flat)
        let pages = try PdfDocumentReader.readPageTexts(flat)
        XCTAssertEqual(pages.count, 3)
        XCTAssertTrue(pages.allSatisfy { $0.contains("R-2") }, pages.joined(separator: " / "))

        // The same name in the first page's own header is the same field, not a duplicate.
        let first = try Section(blocks: blocks, header: HeaderFooter(try field(.text, "reference", value: "R-1")),
                                firstHeader: HeaderFooter(try field(.text, "reference", value: "R-1")))
        var both: [UInt8] = []
        let bothWritten = try PdfDocumentWriter.write(try PortableDocument(DocumentMetadata(), first), to: &both, options: .default)
        let bothText = String(decoding: both.map { UInt16($0) }, as: UTF16.self)
        let bothFields = try PdfForm.read(both).fields
        XCTAssertTrue(bothWritten.warnings.isEmpty && bothFields.count == 1
            && bothText.range(of: #"/Kids \[\d+ 0 R \d+ 0 R \d+ 0 R \]"#, options: .regularExpression) != nil,
            "first and other headers share the field: " + bothWritten.warnings.map(\.message).joined(separator: " | "))
    }

    func testFillsLegacyEncryptionForPoppler() throws {
        // RC4 128 bit and AES-128 forms, filled and flattened with the user password, as poppler reads them: the update's
        // strings and streams use the form's own method. Skipped without pdftotext.
        for aes in [false, true] {
            let form = try legacyEncryptedForm(aes)
            let options = PdfFormFillOptions(password: "user")
            var filled: [UInt8] = []
            XCTAssertTrue(try PdfForm.fill(form, to: &filled, values: ["enc": "Poppler reads me"], options: options).warnings.isEmpty, "filled")
            var flat: [UInt8] = []
            try PdfForm.flatten(filled, to: &flat, options: options)
            XCTAssertEqual(try PdfForm.read(flat, options: PdfReadOptions(password: "user")).fields.count, 0, "flattened")
            if let text = poppler(flat, "user") {
                XCTAssertTrue(text.contains("Poppler reads me"), (aes ? "AES-128" : "RC4") + " update read by poppler: " + text)
            }
        }
    }

    /// A one-field form encrypted with RC4 128 bit (V2 R3) or AES-128 (V4 R4), user password "user".
    private func legacyEncryptedForm(_ aes: Bool) throws -> [UInt8] {
        let id = (1...16).map { UInt8($0) }
        let revision = aes ? 4 : 3
        let owner = PdfStandardSecurity.computeOwnerEntry("owner", "user", revision, 16)
        let key = PdfStandardSecurity.computeEncryptionKey(PdfStandardSecurity.padPassword("user"), owner, -4, id, revision, 16)
        let user = PdfStandardSecurity.computeUserEntry(key, id, revision)
        let objectKey = PdfStandardSecurity.computeObjectKey(key, 4, 0, aes)
        let name = Array("enc".utf8)
        let iv = [UInt8](repeating: 0, count: 16)
        let encryptedName = aes
            ? iv + (try AES.encryptCBC(key: objectKey, iv: iv, plaintext: name, padding: .pkcs7))
            : PdfStandardSecurity.rc4(objectKey, name)
        let hex: ([UInt8]) -> String = { $0.map { String(format: "%02X", $0) }.joined() }
        let filters = aes ? "/V 4 /R 4 /CF << /StdCF << /CFM /AESV2 /Length 16 >> >> /StmF /StdCF /StrF /StdCF" : "/V 2 /R 3"
        let plain = handmade(
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [4 0 R] >>",
            "<< /T <\(hex(encryptedName))> /FT /Tx /Subtype /Widget /Rect [20 300 380 330] /P 3 0 R >>",
            "<< /Filter /Standard \(filters) /Length 128 /P -4 /O <\(hex(owner))> /U <\(hex(user))> >>")
        return Array(String(decoding: plain, as: UTF8.self).replacingOccurrences(
            of: "/Root 1 0 R", with: "/Root 1 0 R /Encrypt 5 0 R /ID [<\(hex(id))><\(hex(id))>]").utf8)
    }

    /// The text pdftotext reads, or nil when poppler is not installed.
    private func poppler(_ pdf: [UInt8], _ password: String) -> String? {
        #if os(macOS) || os(Linux)
        guard let tool = ["/opt/homebrew/bin/pdftotext", "/usr/local/bin/pdftotext", "/usr/bin/pdftotext"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil } // not installed
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-form-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: path) }
        do {
            try Data(pdf).write(to: path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = ["-upw", password, path.path, "-"]
            let output = Pipe(), error = Pipe()
            process.standardOutput = output
            process.standardError = error
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return process.terminationStatus == 0
                ? text : "pdftotext failed: " + String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    func testRejectsMalformedFormsCleanly() throws {
        // Damaged copies of a filled form: reading, filling and flattening either work or fail with a Reglet error.
        let form = try pdfBytes(try document([try text("x"), try field(.text, "name", value: "Ada"), try field(.checkBox, "ok")]))
        let alphabet = Array("0123456789/<>[]() R".utf8)
        var random = SeededRandom(seed: 7)
        for _ in 0..<150 {
            var damaged = form
            for _ in 0..<8 {
                damaged[Int.random(in: 0..<damaged.count, using: &random)] = alphabet[Int.random(in: 0..<alphabet.count, using: &random)]
            }
            let actions: [() throws -> Void] = [
                { _ = try PdfForm.read(damaged) },
                { var out: [UInt8] = []; try PdfForm.fill(damaged, to: &out, values: ["name": "x", "ok": "true"]) },
                { var out: [UInt8] = []; try PdfForm.flatten(damaged, to: &out) },
            ]
            for action in actions {
                do {
                    try action()
                } catch is RegletError {
                } catch {
                    XCTFail("only Reglet errors may escape: \(error)")
                }
            }
        }
    }
}

/// SplitMix64: a seeded generator, so the damaged copies are the same on every run.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

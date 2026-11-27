import Foundation
import XCTest
@testable import RegletCore
import Reglet
@testable import RegletDocx
@testable import RegletOdt

/// Port of the .NET `MailMergeChecks` (AB): binds a template with data rows
/// (AB01/AB03) and writes one document per row; conditionals and invalid values.
final class MailMergeChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML

    func testBindsDataRow() throws {
        let template = try DocumentTemplate.fromBytes(templateBytes(.docx))
            .bind(["Name": "Ada", "City": "London", "Missing": nil])
        XCTAssertNotNil(template.placeholders["Name"])
        XCTAssertNotNil(template.placeholders["City"])
        XCTAssertNil(template.placeholders["Missing"], "a null value is skipped")
    }

    func testMergesToFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let rows: [[String: String?]] = [
            ["Name": "Ada", "City": "London"],
            ["Name": "Grace", "City": "Paris"],
        ]

        for format in [DocumentFormat.docx, DocumentFormat.odt] {
            let template = try DocumentTemplate.fromBytes(templateBytes(format))
            let target = directory.appendingPathComponent("\(format)")
            let paths = try MailMerge.merge(
                template: template, rows: rows, directory: target.path, format: format)

            XCTAssertEqual(paths.count, 2, "\(format): two files")
            let first = try documentText(paths[0], format)
            let second = try documentText(paths[1], format)
            XCTAssertTrue(first.contains("Ada") && first.contains("London"), "\(format): first row bound")
            XCTAssertTrue(second.contains("Grace") && second.contains("Paris"), "\(format): second row bound")
        }
    }

    func testHandlesConditionals() throws {
        for format in [DocumentFormat.docx, DocumentFormat.odt] {
            let bytes = try textTemplate("A {{If:Show}}{{Name}}{{EndIf}} B", format)

            let hidden = try DocumentTemplate.fromBytes(bytes)
                .condition("Show", false).bindText("Name", "Hidden")
            XCTAssertFalse(try writeTemplate(hidden, format).contains("Hidden"),
                           "\(format): false condition removes the region")

            let shown = try DocumentTemplate.fromBytes(bytes)
                .condition("Show", true).bindText("Name", "Shown")
            XCTAssertTrue(try writeTemplate(shown, format).contains("Shown"),
                          "\(format): true condition keeps the region")

            let empty = try DocumentTemplate.fromBytes(
                try textTemplate("{{Optional}}", format)).bindEmpty("Optional")
            XCTAssertFalse(try writeTemplate(empty, format).contains("Optional"),
                           "\(format): empty binding removes the paragraph")
        }
    }

    func testBindsImageAndField() throws {
        let image = try ImageBlock(Self.png(4, 2), mediaType: .png)
        let template = try DocumentTemplate.fromBytes(templateBytes(.docx))
            .bind("Name", image as Block)
            .bind("City", Paragraph(DateField(value: Date(timeIntervalSince1970: 1_767_312_000))) as Block)
        XCTAssertNotNil(template.placeholders["Name"], "AB04: image bound")
        XCTAssertNotNil(template.placeholders["City"], "AB04: field bound")
    }

    func testRejectsInvalidValues() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let template = try DocumentTemplate.fromBytes(templateBytes(.docx))

        XCTAssertThrowsError(try MailMerge.merge(
            template: template, rows: [], directory: directory.path, format: .pdf)) { error in
            guard case RegletError.unsupported = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try MailMerge.merge(
            template: template, rows: [], directory: " ", format: .docx)) { error in
            guard case RegletError.invalidArgument = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Helpers

    private func templateBytes(_ format: DocumentFormat) throws -> [UInt8] {
        try textTemplate("Hello {{Name}} from {{City}}.", format)
    }

    private func textTemplate(_ text: String, _ format: DocumentFormat) throws -> [UInt8] {
        let document = try PortableDocumentBuilder().paragraph(text).build()
        var output: [UInt8] = []
        switch format {
        case .docx: _ = try DocxDocumentWriter.write(document, to: &output)
        case .odt: _ = try OdtDocumentWriter.write(document, to: &output)
        default: throw RegletError.unsupported("no template format")
        }
        return output
    }

    private func writeTemplate(_ template: DocumentTemplate, _ format: DocumentFormat) throws -> String {
        var document: PortableDocument
        var output: [UInt8] = []
        switch format {
        case .docx:
            document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])])
            var options = DocxWriteOptions()
            options.template = template
            _ = try DocxDocumentWriter.write(document, to: &output, options: options)
        case .odt:
            document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])])
            var options = OdtWriteOptions()
            options.template = template
            _ = try OdtDocumentWriter.write(document, to: &output, options: options)
        default:
            throw RegletError.unsupported("no template format")
        }
        _ = document
        return try documentText(output, format)
    }

    private func documentText(_ package: [UInt8], _ format: DocumentFormat) throws -> String {
        let name = format == .docx ? "word/document.xml" : "content.xml"
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func documentText(_ path: String, _ format: DocumentFormat) throws -> String {
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        return try documentText(bytes, format)
    }

    private static func png(_ width: Int, _ height: Int) -> [UInt8] {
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

    private static func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }
}

import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx

/// VBA preservation (ADR-0028), port of the .NET `MacroChecks`.
final class MacroChecks: XCTestCase {
    private let project: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8]

    private func doc(_ macro: [UInt8]? = nil, text: String = "Hallo") throws -> PortableDocument {
        try PortableDocument(
            DocumentMetadata(macroProject: try macro.map { try MacroProject(data: $0) }),
            sections: [try Section(blocks: [Paragraph(TextRun(text: text))])])
    }

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: .docx)
        return output
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        guard let data = try ZipReader(package).read(name) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func has(_ package: [UInt8], _ name: String) throws -> Bool { try ZipReader(package).contains(name) }

    private func read(_ package: [UInt8], keep: Bool) throws -> ReadResult {
        try DocxDocumentReader.read(package, keepMacros: keep)
    }

    func testRejectsEmptyProject() throws {
        XCTAssertThrowsError(try MacroProject(data: []))
    }

    func testWritesMacroEnabledPackage() throws {
        let package = try write(try doc(project))
        XCTAssertTrue(try has(package, "word/vbaProject.bin"))
        let types = try part(package, "[Content_Types].xml")
        XCTAssertTrue(types.contains("macroEnabled.main+xml") && types.contains("application/vnd.ms-office.vbaProject"))
        XCTAssertTrue(try part(package, "word/_rels/document.xml.rels").contains("relationships/vbaProject"))
        let plain = try write(try doc())
        XCTAssertFalse(try has(plain, "word/vbaProject.bin"))
        XCTAssertFalse(try part(plain, "[Content_Types].xml").contains("macroEnabled"))
    }

    func testDropsByDefault() throws {
        let source = try write(try doc(project))
        let result = try read(source, keep: false)
        XCTAssertNil(result.document.metadata.macroProject)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("KeepMacros") })

        let unchanged = try write(result.document)
        XCTAssertFalse(try has(unchanged, "word/vbaProject.bin"))
        let types = try part(unchanged, "[Content_Types].xml")
        XCTAssertFalse(types.contains("macroEnabled") || types.contains("vbaProject"))
        XCTAssertFalse(try part(unchanged, "word/_rels/document.xml.rels").contains("vbaProject"))
        XCTAssertFalse(try read(unchanged, keep: false).warnings.contains { $0.message.contains("KeepMacros") })

        let rebuilt = try write(try PortableDocument(
            result.document.metadata, sections: [try Section(blocks: [Paragraph(TextRun(text: "Neu"))])]))
        XCTAssertFalse(try has(rebuilt, "word/vbaProject.bin"))
        XCTAssertFalse(try part(rebuilt, "[Content_Types].xml").contains("macroEnabled"))
    }

    func testKeepsOnRequest() throws {
        let source = try write(try doc(project))
        let result = try read(source, keep: true)
        XCTAssertEqual(result.document.metadata.macroProject?.data, project)
        XCTAssertFalse(result.warnings.contains { $0.message.contains("KeepMacros") })
        XCTAssertEqual(try write(result.document), source)

        let rebuilt = try write(try PortableDocument(
            result.document.metadata, sections: [try Section(blocks: [Paragraph(TextRun(text: "Neu"))])]))
        XCTAssertTrue(try has(rebuilt, "word/vbaProject.bin"))
        XCTAssertTrue(try part(rebuilt, "[Content_Types].xml").contains("macroEnabled.main+xml"))
        XCTAssertEqual(try read(rebuilt, keep: true).document.metadata.macroProject?.data, project)
        XCTAssertEqual(try part(rebuilt, "word/_rels/document.xml.rels").components(separatedBy: "relationships/vbaProject").count, 2)
    }

    func testAddsAndReplacesProject() throws {
        let plain = try read(try write(try doc()), keep: false).document
        let added = try PortableDocument(
            DocumentMetadata(macroProject: try MacroProject(data: project)), sections: plain.sections)
        XCTAssertTrue(try has(try write(added), "word/vbaProject.bin"))

        let other: [UInt8] = [7, 7, 7]
        let kept = try read(try write(try doc(project)), keep: true).document
        let replaced = try write(try PortableDocument(
            DocumentMetadata(macroProject: try MacroProject(data: other)), sections: kept.sections))
        XCTAssertEqual(try read(replaced, keep: true).document.metadata.macroProject?.data, other)
    }
}

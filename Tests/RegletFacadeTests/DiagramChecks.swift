import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Flow diagrams (ADR-0030), port of the .NET `DiagramChecks`.
final class DiagramChecks: XCTestCase {
    private func p(_ points: Double) throws -> Length { try Length(points: points) }

    private func node(_ id: String, _ kind: FlowNodeKind, _ text: String, _ x: Double, _ y: Double,
                      _ w: Double = 120, _ h: Double = 44) throws -> FlowNode {
        try FlowNode(id: id, kind: kind, text: text, x: p(x), y: p(y), width: p(w), height: p(h))
    }

    /// A static helper: on Linux a test case cannot be created outside XCTest.
    static func sample() throws -> Diagram {
        func p(_ points: Double) throws -> Length { try Length(points: points) }
        func node(_ id: String, _ kind: FlowNodeKind, _ text: String, _ x: Double, _ y: Double,
                  _ w: Double = 120, _ h: Double = 44) throws -> FlowNode {
            try FlowNode(id: id, kind: kind, text: text, x: p(x), y: p(y), width: p(w), height: p(h))
        }
        return try Diagram(
            width: p(400), height: p(330),
            nodes: [
                node("start", .terminator, "Start", 140, 0),
                node("read", .inputOutput, "Eingabe lesen", 140, 66),
                node("check", .decision, "Gültig?", 140, 132, 120, 70),
                node("work", .process, "Verarbeiten", 140, 224),
                node("fail", .process, "Fehler melden", 290, 145, 110, 44),
                node("end", .terminator, "Ende", 140, 286),
            ],
            connectors: [
                FlowConnector(from: "start", fromSide: .bottom, to: "read", toSide: .top),
                FlowConnector(from: "read", fromSide: .bottom, to: "check", toSide: .top),
                FlowConnector(from: "check", fromSide: .bottom, to: "work", toSide: .top, label: "Ja"),
                FlowConnector(from: "check", fromSide: .right, to: "fail", toSide: .left, label: "Nein"),
                FlowConnector(from: "work", fromSide: .bottom, to: "end", toSide: .top),
                FlowConnector(from: "fail", fromSide: .bottom, to: "end", toSide: .right, dash: .dash),
            ],
            altText: "Ablauf der Eingabeprüfung")
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "Vorher")), try Self.sample(), Paragraph(TextRun(text: "Nachher")),
        ])])
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func part(_ bytes: [UInt8], _ name: String) throws -> String {
        guard let data = try ZipReader(bytes).read(name) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func testRejectsInvalidDiagrams() throws {
        let a = try node("a", .process, "A", 0, 0)
        XCTAssertThrowsError(try Diagram(width: p(200), height: p(100), nodes: []))
        XCTAssertThrowsError(try Diagram(width: p(200), height: p(100), nodes: [a, a]))
        XCTAssertThrowsError(try Diagram(width: p(100), height: p(100), nodes: [a]))
        XCTAssertThrowsError(try Diagram(
            width: p(200), height: p(100), nodes: [a],
            connectors: [FlowConnector(from: "a", fromSide: .right, to: "b", toSide: .left)]))
        XCTAssertThrowsError(try Diagram(width: p(0), height: p(100), nodes: [a]))
        XCTAssertThrowsError(try node("", .process, "x", 0, 0))
    }

    func testRoutesConnectors() throws {
        let diagram = try Self.sample()
        let freeforms = diagram.shapes.filter { $0.shape.kind == .freeform }.count
        XCTAssertEqual(freeforms, 4 + 6 + 6)
        XCTAssertEqual(diagram.shapes.filter { $0.shape.kind == .textBox && $0.shape.fill == nil }.count, 4 + 2)

        let straight = try Diagram(
            width: p(200), height: p(200),
            nodes: [node("a", .process, "A", 40, 0), node("b", .process, "B", 40, 100)],
            connectors: [FlowConnector(from: "a", fromSide: .bottom, to: "b", toSide: .top)])
        let line = straight.shapes.first { $0.shape.kind == .freeform }!
        XCTAssertEqual(line.shape.width.points, 1, accuracy: 0.01)
        XCTAssertEqual(line.shape.height.points, 49, accuracy: 0.51)
        XCTAssertEqual(line.x.points, 99.5, accuracy: 0.01)

        let elbow = try Diagram(
            width: p(300), height: p(200),
            nodes: [node("a", .process, "A", 0, 0), node("b", .process, "B", 180, 120)],
            connectors: [FlowConnector(from: "a", fromSide: .right, to: "b", toSide: .top)])
        let elbowLine = elbow.shapes.first { $0.shape.kind == .freeform && $0.shape.fill == nil }!.shape
        XCTAssertEqual(elbowLine.path!.count, 3)
    }

    func testWritesAndReadsDocxOdtAndPdf() throws {
        let doc = try document()
        let docx = try write(doc, .docx)
        let xml = try part(docx, "word/document.xml")
        XCTAssertTrue(xml.contains("<wpg:wgp") && xml.contains("wpg:grpSpPr"))
        XCTAssertEqual(xml.components(separatedBy: "<wps:wsp").count - 1, try Self.sample().shapes.count)
        XCTAssertTrue(xml.contains("<wp:extent ") && !xml.contains("<a:extent"), "Word rejects a:extent in wp:inline")
        XCTAssertTrue(xml.contains("Ablauf der Eingabeprüfung"))

        let odt = try write(doc, .odt)
        let content = try part(odt, "content.xml")
        XCTAssertTrue(content.contains("<draw:g "))
        XCTAssertTrue(content.contains("Verarbeiten"))

        let pdf = try write(doc, .pdf)
        XCTAssertEqual(String(decoding: pdf.prefix(4), as: UTF8.self), "%PDF")

        for (bytes, format) in [(docx, DocumentFormat.docx), (odt, .odt)] {
            let read = try DocumentReader.read(bytes, format: format)
            // The parts of the group do not turn into loose shapes or paragraphs: DOCX reads it as one area, ODT reports it.
            let blocks = read.document.sections[0].blocks
            if format == .docx {
                XCTAssertEqual(blocks.count, 3)
                XCTAssertEqual(blocks.compactMap { $0 as? PositionedArea }.map(\.items.count), [try Self.sample().shapes.count])
                continue
            }
            XCTAssertEqual(blocks.count, 2, "\(format)")
            XCTAssertTrue(read.warnings.contains { $0.message.contains("not mapped") }, "\(format)")
        }
    }

}

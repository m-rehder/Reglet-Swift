import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletXml

/// Port of the DOCX parts of the .NET `PreservationChecks` (AF05–AF09): the
/// preserving round trip — byte-identical open+save, metadata-only adoption,
/// verbatim re-emission of unchanged blocks, and source styles/settings/
/// numbering/side parts surviving a changed-body rewrite.
final class PreservationChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML
    private let wp = DocxConstants.drawingWordprocessingNamespace

    private func wName(_ localName: String) -> XmlName {
        XmlName(namespace: w, localName: localName, prefix: "w")
    }

    private func wElement(_ localName: String) -> XmlElement {
        XmlElement(name: wName(localName))
    }

    // MARK: - AF02: package diff

    func testClassifiesIdenticalPackageAsUnchanged() throws {
        let package = try TestPackages.writeDocx(try TestPackages.sampleDocument())
        let differences = PreservationDiff.compare(package, package)
        XCTAssertFalse(differences.isEmpty)
        XCTAssertTrue(differences.allSatisfy { $0.status == .unchanged })
    }

    func testDetectsAddedAndRemovedParts() throws {
        let package = try TestPackages.writeDocx(try TestPackages.sampleDocument())
        let extended = try TestPackages.addPart(package, "custom/extra.xml", Array("<extra/>".utf8))

        let losses = PreservationDiff.losses(PreservationDiff.compare(extended, package))
        XCTAssertEqual(losses.count, 1)
        XCTAssertEqual(losses[0].name, "custom/extra.xml")

        let added = PreservationDiff.compare(package, extended)
            .first { $0.name == "custom/extra.xml" }
        XCTAssertEqual(added?.status, .added)
    }

    // MARK: - AF05: unmodelled parts

    func testPreservesUnknownPartByteIdentical() throws {
        let package = try TestPackages.addPart(
            try TestPackages.writeDocx(try TestPackages.sampleDocument()),
            "custom/extra.xml", Array("<extra value=\"42\"/>".utf8))

        let rewritten = try TestPackages.writeDocx(try TestPackages.readDocx(package))
        try requireValidDocx(rewritten, "AF05 unknown part")
        let part = PreservationDiff.compare(package, rewritten)
            .first { $0.name == "custom/extra.xml" }
        XCTAssertEqual(part?.status, .unchanged)
    }

    // MARK: - AF07: open+save and body-unchanged

    func testWritesUnmodifiedDocumentVerbatim() throws {
        let source = try TestPackages.addPart(
            try TestPackages.writeDocx(try TestPackages.sampleDocument()),
            "custom/extra.xml", Array("<extra/>".utf8))

        let document = try TestPackages.readDocx(source)
        XCTAssertEqual(try TestPackages.writeDocx(document), source, "open+save is byte-identical")

        let modified = document.with(metadata: DocumentMetadata(title: "Changed"))
        let regenerated = try TestPackages.writeDocx(modified)
        try requireValidDocx(regenerated, "AF07 body unchanged")
        XCTAssertNotEqual(source, regenerated, "a modified DOCX is rewritten")

        let part = PreservationDiff.compare(source, regenerated)
            .first { $0.name == "custom/extra.xml" }
        XCTAssertEqual(part?.status, .unchanged, "AF07 keeps the unknown part after a metadata edit")
    }

    func testPreservesBodyWhenOnlyMetadataChanges() throws {
        let package = try injectCommentRange(
            try TestPackages.writeDocx(try TestPackages.sampleDocument()))
        let document = try TestPackages.readDocx(package)

        let modified = document.with(metadata: DocumentMetadata(title: "Renamed"))
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF07 body unchanged")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "unmodelled body XML survives")
        let core = try readPartString(rewritten, "docProps/core.xml")
        XCTAssertTrue(core.contains("Renamed"), "metadata updated in the adopted package")

        XCTAssertEqual(
            try TestPackages.readPart(package, "word/document.xml"),
            try TestPackages.readPart(rewritten, "word/document.xml"),
            "document.xml is byte-identical for an untouched body")
    }

    // MARK: - AF06: per-block verbatim

    func testPreservesUnmodelledBlockWhenAnotherBlockChanges() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("first").paragraph("second").paragraph("third").build()
        let package = try injectCommentRange(try TestPackages.writeDocx(document))

        let modified = try replaceBlock(try TestPackages.readDocx(package), 1, "changed")
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 per-block")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "the unmodelled block is kept")
        XCTAssertTrue(documentXml.contains("changed"), "the changed block is regenerated")
        XCTAssertNotEqual(
            try TestPackages.readPart(package, "word/document.xml"),
            try TestPackages.readPart(rewritten, "word/document.xml"),
            "the changed body differs from the source")
    }

    func testPreservesUnmodelledStyledBlockWhenAnotherBlockChanges() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                Heading(.level1, inlines: [TextRun(text: "title")]),
                Paragraph(TextRun(text: "body")),
                Paragraph(TextRun(text: "tail")),
            ])])
        let package = try injectCommentRange(try TestPackages.writeDocx(document))

        let modified = try replaceBlock(try TestPackages.readDocx(package), 1, "changed")
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 styled block")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "the styled unmodelled block is kept")
        XCTAssertTrue(documentXml.contains("changed"), "the changed block is regenerated")
    }

    func testPreservesHyperlinkBlockWhenAnotherBlockChanges() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                Paragraph(try Hyperlink(target: "https://example.com/", text: "link")),
                Paragraph(TextRun(text: "body")),
            ])])
        let package = try injectCommentRange(try TestPackages.writeDocx(document))

        let modified = try replaceBlock(try TestPackages.readDocx(package), 1, "changed")
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 hyperlink block")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "the hyperlink block is kept")
        XCTAssertTrue(documentXml.contains("w:hyperlink"), "the hyperlink survives")

        let rels = try readPartString(rewritten, "word/_rels/document.xml.rels")
        XCTAssertTrue(rels.contains("https://example.com/"), "the hyperlink relationship is preserved")
    }

    func testPreservesDrawingBlockAndManagesIds() throws {
        let image = png(2, 2)
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                Paragraph(TextRun(text: "first")),
                try ImageBlock(image, mediaType: .png),
                Paragraph(TextRun(text: "tail")),
            ])])
        let package = try injectDrawingShape(try TestPackages.writeDocx(document), 7)

        let read = try TestPackages.readDocx(package)
        var sections = read.sections
        let original = sections[0]
        sections[0] = try Section(
            blocks: [original.blocks[0], try ImageBlock(image, mediaType: .png), original.blocks[2]],
            pageSize: original.pageSize, orientation: original.orientation, margins: original.margins)
        let modified = try read.with(sections: sections)
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 drawing block")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("id=\"7\""), "the preserved drawing keeps its docPr id")
        XCTAssertTrue(documentXml.contains("id=\"8\""), "the regenerated drawing is offset above the source maximum")
    }

    func testPreservesUnmodelledBlockAcrossSections() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [
                try Section(blocks: [Paragraph(TextRun(text: "first")), Paragraph(TextRun(text: "second"))]),
                try Section(blocks: [Paragraph(TextRun(text: "third"))]),
            ])
        let package = try injectCommentRange(try TestPackages.writeDocx(document))

        let modified = try replaceBlock(try TestPackages.readDocx(package), 1, "changed")
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 multi-section")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "the unmodelled block survives across sections")
        XCTAssertTrue(documentXml.contains("changed"), "the changed block is regenerated")
    }

    // MARK: - AF08: settings / styles / numbering

    func testPreservesSourceSettings() throws {
        var package = try TestPackages.writeDocx(try TestPackages.sampleDocument())
        let settings = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<w:settings xmlns:w=\"\(w)\">"
            + "<w:rsids><w:rsidRoot w:val=\"00AB12CD\"/></w:rsids>"
            + "</w:settings>"
        package = try TestPackages.replacePart(
            package, "word/settings.xml", Array(settings.utf8))

        let document = try TestPackages.readDocx(package)
        let rewritten = try TestPackages.writeDocx(try TestPackages.withAddedBlock(document))
        try requireValidDocx(rewritten, "AF08 settings")

        let rewrittenSettings = try readPartString(rewritten, "word/settings.xml")
        XCTAssertTrue(rewrittenSettings.contains("rsidRoot"), "source settings survive")
        XCTAssertTrue(rewrittenSettings.contains("compat"), "the managed compat setting is present")
    }

    func testPreservesSourceStyles() throws {
        var package = try TestPackages.writeDocx(try TestPackages.sampleDocument())
        let styles = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<w:styles xmlns:w=\"\(w)\">"
            + "<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Georgia\"/></w:rPr></w:rPrDefault></w:docDefaults>"
            + "<w:style w:type=\"paragraph\" w:styleId=\"CustomX\"><w:name w:val=\"Custom X\"/></w:style>"
            + "</w:styles>"
        package = try TestPackages.replacePart(package, "word/styles.xml", Array(styles.utf8))

        let document = try TestPackages.readDocx(package)
        let rewritten = try TestPackages.writeDocx(try TestPackages.withAddedBlock(document))
        try requireValidDocx(rewritten, "AF08 styles")

        let rewrittenStyles = try readPartString(rewritten, "word/styles.xml")
        XCTAssertTrue(rewrittenStyles.contains("CustomX"), "the source style survives")
        XCTAssertTrue(rewrittenStyles.contains("Georgia"), "the source docDefaults survive")
        XCTAssertTrue(rewrittenStyles.contains("Heading1"), "a missing generated style is merged in")

        // Changing the defaults must not silently keep the source styles.
        let changed = document.with(defaults: try DocumentDefaults(fontFamily: "Arial", fontSize: Length(points: 11)))
        let regenerated = try TestPackages.writeDocx(changed)
        let regeneratedStyles = try readPartString(regenerated, "word/styles.xml")
        XCTAssertFalse(regeneratedStyles.contains("Georgia"), "changed defaults regenerate the styles")
        XCTAssertTrue(regeneratedStyles.contains("Arial"), "the changed default wins")
    }

    func testPreservesSourceNumbering() throws {
        var package = try TestPackages.writeDocx(try TestPackages.sampleDocument())

        // Add custom definitions (abstractNumId 5, numId 7) so the document's
        // own list references stay resolvable.
        let numbering = try TemplatePackage.loadXml(
            try TestPackages.readPart(package, "word/numbering.xml"))
        let customAbstract = wElement("abstractNum")
        customAbstract.setAttribute(wName("abstractNumId"), "5")
        customAbstract.appendChild(wElement("lvl"))
        customAbstract.elements(w, "lvl").first?.setAttribute(wName("ilvl"), "0")

        let firstNum = numbering.elements(w, "num").first!
        guard let firstNumIndex = childIndex(numbering, firstNum) else {
            return XCTFail("generated numbering has no w:num")
        }
        numbering.insertChild(customAbstract, at: firstNumIndex)

        let customNum = wElement("num")
        customNum.setAttribute(wName("numId"), "7")
        let abstractRef = wElement("abstractNumId")
        abstractRef.setAttribute(wName("val"), "5")
        customNum.appendChild(abstractRef)
        numbering.appendChild(customNum)

        package = try TestPackages.replacePart(
            package, "word/numbering.xml", try TemplatePackage.saveXml(numbering))

        let document = try TestPackages.readDocx(package)
        let rewritten = try TestPackages.writeDocx(try TestPackages.withAddedBlock(document))
        try requireValidDocx(rewritten, "AF08 numbering")

        let rewrittenNumbering = try readPartString(rewritten, "word/numbering.xml")
        XCTAssertTrue(rewrittenNumbering.contains("w:abstractNumId=\"5\""), "the source abstractNum survives")
        XCTAssertTrue(rewrittenNumbering.contains("w:numId=\"7\""), "the source num survives")
        XCTAssertTrue(rewrittenNumbering.contains("w:numId=\"8\""), "the generated numId is offset above the source maximum")

        // ECMA-376: all abstractNum before all num.
        let rewrittenDoc = try TemplatePackage.loadXml(Array(rewrittenNumbering.utf8))
        let names = rewrittenDoc.elements.map { $0.name.localName }
        XCTAssertLessThan(names.lastIndex(of: "abstractNum") ?? -1, names.firstIndex(of: "num") ?? Int.max,
                          "numbering.xml keeps the schema order")
    }

    // MARK: - AF09: unmodelled content warning

    func testWarnsWhenUnmodelledContentIsLost() throws {
        let package = try injectEmbeddedObject(
            try TestPackages.writeDocx(try TestPackages.sampleDocument()))
        let document = try TestPackages.readDocx(package)
        XCTAssertTrue(document.sourceHasUnmodelledContent, "the reader recorded the embedded object")

        let unchanged = try writeWithResult(document, .default)
        XCTAssertFalse(unchanged.warnings.contains { $0.message.contains("not preserved") },
                       "open+save does not warn (verbatim)")

        let modified = try TestPackages.withAddedBlock(document)
        let result = try writeWithResult(modified, .default)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("not preserved") },
                      "AF09: a change warns that unmodelled content is lost")

        var fail = DocxWriteOptions()
        fail.unsupportedContent = .fail
        XCTAssertThrowsError(try writeWithResult(modified, fail)) { error in
            guard case RegletError.unsupported = error else {
                return XCTFail("AF09: Fail turns the loss into an error, got \(error)")
            }
        }
    }

    // MARK: - Helpers

    func testPreservesBlockWithNoteReferenceAndKeepsItsId() throws {
        let document = try PortableDocumentBuilder().build()
            .with(sections: [try Section(blocks: [
                Paragraph(Footnote(Paragraph(TextRun(text: "source note")))),
                Paragraph(Footnote(Paragraph(TextRun(text: "other note")))),
                Paragraph(TextRun(text: "second")),
            ])])
        let package = try injectCommentRange(try TestPackages.writeDocx(document))
        let read = try TestPackages.readDocx(package)
        XCTAssertEqual((read.sections[0].blocks[1] as? Paragraph)?.inlines.compactMap { ($0 as? Footnote)?.sourceId }, [2])

        let modified = try replaceBlock(read, 2, "changed")
        let rewritten = try TestPackages.writeDocx(modified)
        try requireValidDocx(rewritten, "AF06 note reference")

        let documentXml = try readPartString(rewritten, "word/document.xml")
        XCTAssertTrue(documentXml.contains("commentRangeStart"), "the block with the note reference is kept")
        XCTAssertEqual(noteIds(documentXml), ["1", "2"], "the preserved references keep their source ids")
        let footnotes = try readPartString(rewritten, "word/footnotes.xml")
        XCTAssertTrue(footnotes.contains("other note") && footnotes.contains("source note"))
    }

    private func noteIds(_ xml: String) -> [String] {
        xml.components(separatedBy: "<w:footnoteReference w:id=\"").dropFirst()
            .map { String($0.prefix { $0 != "\"" }) }
    }

    private func writeWithResult(_ document: PortableDocument, _ options: DocxWriteOptions) throws -> WriteResult {
        var output: [UInt8] = []
        return try DocxDocumentWriter.write(document, to: &output, options: options)
    }

    private func replaceBlock(_ document: PortableDocument, _ index: Int, _ text: String) throws -> PortableDocument {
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

    private func injectCommentRange(_ package: [UInt8]) throws -> [UInt8] {
        let xml = try TemplatePackage.loadXml(try TestPackages.readPart(package, "word/document.xml"))
        let body = xml.firstElement(w, "body")!
        let paragraph = body.elements(w, "p").first!
        let start = wElement("commentRangeStart")
        start.setAttribute(wName("id"), "1")
        paragraph.insertChild(start, at: 0)
        let end = wElement("commentRangeEnd")
        end.setAttribute(wName("id"), "1")
        paragraph.appendChild(end)
        return try TestPackages.replacePart(
            package, "word/document.xml", try TemplatePackage.saveXml(xml))
    }

    private func injectEmbeddedObject(_ package: [UInt8]) throws -> [UInt8] {
        let xml = try TemplatePackage.loadXml(try TestPackages.readPart(package, "word/document.xml"))
        let body = xml.firstElement(w, "body")!
        let paragraph = body.elements(w, "p").first!
        let run = wElement("r")
        run.appendChild(wElement("object"))
        paragraph.appendChild(run)
        return try TestPackages.replacePart(
            package, "word/document.xml", try TemplatePackage.saveXml(xml))
    }

    private func injectDrawingShape(_ package: [UInt8], _ id: Int) throws -> [UInt8] {
        let xml = try TemplatePackage.loadXml(try TestPackages.readPart(package, "word/document.xml"))
        let body = xml.firstElement(w, "body")!
        let paragraph = body.elements(w, "p").first!
        let run = wElement("r")
        let drawing = wElement("drawing")
        let inline = XmlElement(name: XmlName(namespace: wp, localName: "inline", prefix: "wp"))
        let docPr = XmlElement(name: XmlName(namespace: wp, localName: "docPr", prefix: "wp"))
        docPr.setAttribute(XmlName(namespace: "", localName: "id"), String(id))
        docPr.setAttribute(XmlName(namespace: "", localName: "name"), "shape")
        inline.appendChild(docPr)
        drawing.appendChild(inline)
        run.appendChild(drawing)
        paragraph.appendChild(run)
        return try TestPackages.replacePart(
            package, "word/document.xml", try TemplatePackage.saveXml(xml))
    }

    private func childIndex(_ parent: XmlElement, _ child: XmlElement) -> Int? {
        for (index, node) in parent.children.enumerated() {
            if case let .element(element) = node, element === child { return index }
        }
        return nil
    }

    private func readPartString(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try TestPackages.readPart(package, name), as: UTF8.self)
    }

    private func requireValidDocx(_ package: [UInt8], _ context: String) throws {
        let errors = DocxPackageValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "\(context): invalid DOCX package: \(errors.joined(separator: "; "))")
    }

    private func png(_ width: Int, _ height: Int) -> [UInt8] {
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
}

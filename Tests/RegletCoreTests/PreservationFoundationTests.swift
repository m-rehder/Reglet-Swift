import Foundation
import XCTest
@testable import RegletCore
@testable import RegletXml

/// Phase 24 (Preservation-Fundament): the shared package/XML helpers
/// (`TemplatePackage`, `XmlFragment`), the shared DOM serializer and the
/// source-snapshot change detection used by the format writers (AF07/AF12).
final class TemplatePackageTests: XCTestCase {
    func testSaveThenLoadXmlRoundTrips() throws {
        let root = try XmlPullParser.parse(
            Array(#"<root xmlns:a="urn:a"><a:child a:value="x">t&amp;x</a:child></root>"#.utf8))
        let saved = try TemplatePackage.saveXml(root)

        // The declaration is present and the namespace declaration survived.
        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("<?xml version=\"1.0\" encoding=\"utf-8\"?>"))
        XCTAssertTrue(text.contains("xmlns:a=\"urn:a\""))

        let loaded = try TemplatePackage.loadXml(saved)
        XCTAssertEqual(loaded.name, root.name)
        let child = try XCTUnwrap(loaded.firstElement("urn:a", "child"))
        XCTAssertEqual(child.text, "t&x")
        XCTAssertEqual(child.attribute("urn:a", "value"), "x")
    }

    func testSaveXmlRejectsForbiddenCharacter() throws {
        let root = try XmlPullParser.parse(Array("<a>b</a>".utf8))
        // An invalid XML 1.0 control character must not silently produce a
        // broken package (the callers run user text through XmlText.clean).
        root.children.append(.text("\u{0001}"))
        XCTAssertThrowsError(try TemplatePackage.saveXml(root)) { error in
            XCTAssertNotNil(error as? RegletError)
        }
    }

    func testLoadXmlRejectsMalformedInput() {
        XCTAssertThrowsError(try TemplatePackage.loadXml(Array("<a>".utf8))) { error in
            guard case RegletError.validation = error else {
                return XCTFail("expected a validation error, got \(error)")
            }
        }
    }

    func testReadEntryIsBounded() throws {
        // A small ZIP entry with extra data is read byte-identically.
        let writer = ZipWriter()
        try writer.add("word/document.xml", Array("<a/>".utf8))
        let package = writer.finalize()
        let reader = try ZipReader(package)
        let entry = try XCTUnwrap(reader.allEntries.first)
        XCTAssertEqual(try TemplatePackage.readEntry(reader, entry), Array("<a/>".utf8))
    }
}

final class XmlFragmentTests: XCTestCase {
    func testWritesAndReadsNodesWithNamespaces() throws {
        let nodes = try XmlFragment.write(
            { writer in
                writer.startElement("w", "p", "urn:w")
                writer.startElement("w", "r", "urn:w")
                writer.element("w", "t", "urn:w", "hello")
                writer.endElement()
                writer.endElement()
            },
            namespaces: [("w", "urn:w")])

        XCTAssertEqual(nodes.count, 1)
        let paragraph = try XCTUnwrap(nodes[0].element)
        XCTAssertEqual(paragraph.name.namespace, "urn:w")
        let run = try XCTUnwrap(paragraph.firstElement("urn:w", "r"))
        XCTAssertEqual(try XCTUnwrap(run.firstElement("urn:w", "t")).text, "hello")
    }

    func testEmptyBodyYieldsNoNodes() throws {
        let nodes = try XmlFragment.write({ _ in }, namespaces: [("w", "urn:w")])
        XCTAssertTrue(nodes.isEmpty)
    }

    func testTextNodesAreReturnedInOrder() throws {
        let nodes = try XmlFragment.write(
            { writer in
                writer.writeString("a")
                writer.element("w", "r", "urn:w", "b")
                writer.writeString("c")
            },
            namespaces: [("w", "urn:w")])

        XCTAssertEqual(nodes.count, 3)
        if case let .text(value) = nodes[0] { XCTAssertEqual(value, "a") } else { XCTFail("first") }
        XCTAssertNotNil(nodes[1].element)
        if case let .text(value) = nodes[2] { XCTAssertEqual(value, "c") } else { XCTFail("third") }
    }
}

final class SourceSnapshotTests: XCTestCase {
    private func makeReadDocument() throws -> PortableDocument {
        let section = try Section(blocks: [Paragraph(TextRun(text: "one"))])
        let document = try PortableDocument(
            DocumentMetadata(title: "t"), sections: [section],
            sourcePackage: [0x50, 0x4B, 0x03, 0x04])
        SourcePreservation.markPristine(document)
        return document
    }

    func testWithMetadataCarriesSourceSnapshot() throws {
        let source = try makeReadDocument()
        let changed = source.with(metadata: DocumentMetadata(title: "renamed"))

        XCTAssertEqual(changed.metadata.title, "renamed")
        XCTAssertEqual(changed.sourceMetadata?.title, "t")
        XCTAssertTrue(changed.sourceSections?[0] === source.sourceSections?[0])
        XCTAssertNotNil(changed.sourcePackage)
        // A copy is a different instance, so it is no longer pristine, but the
        // body is unchanged (same section instances) with untouched defaults.
        XCTAssertFalse(SourcePreservation.isPristine(changed))
        XCTAssertTrue(SourcePreservation.isBodyUnchanged(changed))
    }

    func testWithSectionsOfSameInstancesKeepsBodyUnchanged() throws {
        let source = try makeReadDocument()
        let changed = try source.with(sections: source.sections)
        XCTAssertTrue(SourcePreservation.isBodyUnchanged(changed))
    }

    func testWithReplacedSectionMarksBodyChanged() throws {
        let source = try makeReadDocument()
        let rebuilt = try Section(blocks: [Paragraph(TextRun(text: "one"))])
        let changed = try source.with(sections: [rebuilt])
        XCTAssertFalse(SourcePreservation.isBodyUnchanged(changed))
    }

    func testWithDefaultsMarksBodyChanged() throws {
        let source = try makeReadDocument()
        let changed = source.with(
            defaults: try DocumentDefaults(fontFamily: "Arial", fontSize: Length(points: 11)))
        XCTAssertFalse(SourcePreservation.isBodyUnchanged(changed))
    }

    func testWithStylesMarksBodyChanged() throws {
        let source = try makeReadDocument()
        let changed = source.with(
            styles: [try ParagraphStyle(styleName: "Custom")])
        XCTAssertFalse(SourcePreservation.isBodyUnchanged(changed))
    }

    /// A scratch document has no source package, so the writers regenerate it;
    /// the body predicate itself is true because the snapshot equals the model.
    /// The package gate (not the predicate) is what excludes it, exactly as in
    /// the .NET writer (`SourcePackage is { IsEmpty: false }`).
    func testScratchDocumentHasNoSourcePackage() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        XCTAssertNil(document.sourcePackage)
        XCTAssertTrue(SourcePreservation.isBodyUnchanged(document))
    }
}

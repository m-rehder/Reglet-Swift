import Foundation
import XCTest
import RegletXml

final class XmlParserTests: XCTestCase {
    private func parse(_ xml: String) throws -> XmlElement {
        try XmlPullParser.parse(Array(xml.utf8))
    }

    func testSimpleElement() throws {
        let root = try parse("<root><child>hello</child></root>")
        XCTAssertEqual(root.name.localName, "root")
        XCTAssertEqual(root.elements.count, 1)
        XCTAssertEqual(root.elements[0].name.localName, "child")
        XCTAssertEqual(root.elements[0].text, "hello")
    }

    func testAttributes() throws {
        let root = try parse("<a href=\"x\" rel='y'>t</a>")
        XCTAssertEqual(root.attribute("", "href"), "x")
        XCTAssertEqual(root.attribute("", "rel"), "y")
    }

    func testSelfClosing() throws {
        let root = try parse("<root><br/><br/></root>")
        XCTAssertEqual(root.elements.count, 2)
        XCTAssertEqual(root.elements[0].name.localName, "br")
    }

    func testNestedTextConcatenation() throws {
        let root = try parse("<p>a<b>c</b>d</p>")
        XCTAssertEqual(root.text, "ad")
        XCTAssertEqual(root.allText, "acd")
    }

    func testEntities() throws {
        let root = try parse("<p>&amp;&lt;&gt;&quot;&apos;</p>")
        XCTAssertEqual(root.text, "&<>\"'")
    }

    func testCharacterReferences() throws {
        let root = try parse("<p>&#65;&#x42;&#x1F600;</p>")
        XCTAssertEqual(root.text, "AB\u{1F600}")
    }

    func testNamespaces() throws {
        let root = try parse("""
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body><w:p>hi</w:p></w:body>
        </w:document>
        """)
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        XCTAssertEqual(root.name.namespace, w)
        XCTAssertEqual(root.firstElement(w, "body")?.firstElement(w, "p")?.text, "hi")
    }

    func testDefaultNamespace() throws {
        let root = try parse("<doc xmlns=\"urn:ns\"><x/></doc>")
        XCTAssertEqual(root.name.namespace, "urn:ns")
        XCTAssertEqual(root.name.localName, "doc")
        XCTAssertEqual(root.elements[0].name.namespace, "urn:ns")
    }

    func testNestedNamespaceOverride() throws {
        let root = try parse("<a xmlns=\"urn:1\"><b xmlns=\"urn:2\"/><c/></a>")
        XCTAssertEqual(root.elements[0].name.namespace, "urn:2")
        XCTAssertEqual(root.elements[1].name.namespace, "urn:1")
    }

    func testPrefixedAttribute() throws {
        let root = try parse("<r xmlns:x=\"urn:x\" x:a=\"1\"/>")
        XCTAssertEqual(root.attribute("urn:x", "a"), "1")
        XCTAssertEqual(root.attributes[0].name.prefix, "x")
    }

    func testBuiltinXmlPrefix() throws {
        let root = try parse("<a xml:space=\"preserve\">  x  </a>")
        XCTAssertEqual(root.attribute("http://www.w3.org/XML/1998/namespace", "space"), "preserve")
    }

    func testPrefixReboundOnInnerElement() throws {
        let root = try parse("<a xmlns:x=\"urn:1\"><x:b xmlns:x=\"urn:2\"/><x:c/></a>")
        XCTAssertEqual(root.elements[0].name.namespace, "urn:2")
        XCTAssertEqual(root.elements[1].name.namespace, "urn:1")
    }

    func testComments() throws {
        let root = try parse("<a><!-- a comment --><b/></a>")
        XCTAssertEqual(root.elements.count, 1)
        XCTAssertEqual(root.elements[0].name.localName, "b")
    }

    func testCData() throws {
        let root = try parse("<a><![CDATA[<not> & markup]]></a>")
        XCTAssertEqual(root.text, "<not> & markup")
    }

    func testProcessingInstruction() throws {
        let root = try parse("<?xml version=\"1.0\"?><a>t</a>")
        XCTAssertEqual(root.text, "t")
    }

    func testCommentsOutsideRoot() throws {
        let root = try parse("<!-- lead --><a/><!-- trail -->")
        XCTAssertEqual(root.name.localName, "a")
    }

    func testWhitespaceInsidePreserved() throws {
        let root = try parse("<a>  spaced  </a>")
        XCTAssertEqual(root.text, "  spaced  ")
    }

    func testDeclarationThenContent() throws {
        let root = try parse("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<a>x</a>\n")
        XCTAssertEqual(root.text, "x")
    }
}

final class XmlParserMalformedTests: XCTestCase {
    private func expect(_ xml: String, _ message: String = "") {
        XCTAssertThrowsError(try XmlPullParser.parse(Array(xml.utf8)), message) { error in
            XCTAssertTrue(error is XmlError, "expected XmlError, got \(error)")
        }
    }

    func testMismatchedEndTag() { expect("<a></b>") }
    func testUnclosedElement() { expect("<a><b></a>") }
    func testTrailingOpen() { expect("<a>") }
    func testUnterminatedAttribute() { expect("<a x=\"1>") }
    func testUnquotedAttribute() { expect("<a x=1></a>") }
    func testMissingEquals() { expect("<a x 1></a>") }
    func testUndeclaredPrefix() { expect("<x:a></x:a>") }
    func testUnknownEntity() { expect("<a>&nope;</a>") }
    func testUnterminatedEntity() { expect("<a>&amp</a>") }
    func testDOCTYPE() { expect("<!DOCTYPE html><a/>") }
    func testMultipleRoots() { expect("<a/><b/>") }
    func testTextOutsideRoot() { expect("hello<a/>") }
    func testEmpty() { expect("") }
    func testUnterminatedComment() { expect("<a><!-- x</a>") }
    func testDoubleDashComment() { expect("<a><!-- a--b --></a>") }
    func testUnterminatedCData() { expect("<a><![CDATA[x</a>") }
    func testInvalidCharReference() { expect("<a>&#xZZ;</a>") }
    func testStrayClose() { expect("<a/></a>") }
    func testDuplicateAttribute() { expect("<a b=\"1\" b=\"2\"/>") }
    func testDuplicateNamespaceDeclaration() { expect("<a xmlns:x=\"1\" xmlns:x=\"2\"/>") }
    func testNameStartingWithDigit() { expect("<1a/>") }
    func testNameStartingWithDash() { expect("<-a/>") }
    func testAttributeStartingWithDigit() { expect("<a 1b=\"1\"/>") }
    func testReservedXmlnsPrefix() { expect("<a xmlns:xmlns=\"u\"/>") }
    func testReservedXmlPrefixWrongUri() { expect("<a xmlns:xml=\"urn:wrong\"/>") }

    func testMaxDepth() {
        let deep = String(repeating: "<a>", count: 300) + String(repeating: "</a>", count: 300)
        XCTAssertThrowsError(try XmlPullParser.parse(Array(deep.utf8), options: XmlParserOptions(maxDepth: 64)))
    }

    func testMaxAttributes() {
        let attrs = (0..<10).map { "a\($0)=\"1\"" }.joined(separator: " ")
        XCTAssertThrowsError(
            try XmlPullParser.parse(Array("<r \(attrs)/>".utf8), options: XmlParserOptions(maxAttributes: 5)))
    }

    func testErrorCarriesOffset() {
        do {
            _ = try XmlPullParser.parse(Array("<a></b>".utf8))
            XCTFail("expected error")
        } catch let error as XmlError {
            XCTAssertGreaterThan(error.offset, 0)
        } catch {
            XCTFail("expected XmlError")
        }
    }
}

final class XmlDomHelperTests: XCTestCase {
    func testDescendants() throws {
        let root = try XmlPullParser.parse(Array("<a><b><c/></b><d/></a>".utf8))
        XCTAssertEqual(root.descendants().map { $0.name.localName }, ["b", "c", "d"])
    }

    func testElementsFilter() throws {
        let root = try XmlPullParser.parse(Array("<a><b/><b/><c/></a>".utf8))
        XCTAssertEqual(root.elements("", "b").count, 2)
        XCTAssertEqual(root.elements("", "c").count, 1)
    }

    func testQualifiedName() {
        let name = XmlName(namespace: "urn:x", localName: "p", prefix: "w")
        XCTAssertEqual(name.qualifiedName, "w:p")
        XCTAssertEqual(XmlName(namespace: "", localName: "p").qualifiedName, "p")
    }

    func testNameEqualityIgnoresPrefix() {
        let lhs = XmlName(namespace: "urn:x", localName: "p", prefix: "w")
        let rhs = XmlName(namespace: "urn:x", localName: "p", prefix: "x")
        XCTAssertEqual(lhs, rhs)
    }

    func testSkipsUtf8ByteOrderMark() throws {
        let root = try XmlPullParser.parse([0xEF, 0xBB, 0xBF] + Array("<a><b/></a>".utf8))
        XCTAssertEqual(root.name.localName, "a")
        XCTAssertEqual(root.sourceOffset, 3, "offsets stay file offsets")
        XCTAssertThrowsError(try XmlPullParser.parse(Array("x<a/>".utf8)), "other text before the root is still an error")
    }
}

import XCTest
@testable import RegletCore
import RegletXml

final class TemplateSupportChecks: XCTestCase {
    /// Word writes `xmlns:w` first and declares prefixes only `mc:Ignorable` names; both DOMs write the
    /// declarations back in their place, so a merged settings part stays valid.
    func testNamespaceDeclarationsSurviveALoadAndSave() throws {
        let xml = #"<?xml version="1.0" encoding="utf-8"?><w:settings xmlns:w="urn:w" xmlns:mc="urn:mc" xmlns:w15="urn:w15" mc:Ignorable="w15" xmlns:x="urn:x"><w:zoom w:percent="100" /><w:inner xmlns:y="urn:y" /></w:settings>"#
        let parsed = try TemplatePackage.loadXml(Array(xml.utf8))
        XCTAssertEqual(String(decoding: try TemplatePackage.saveXml(parsed), as: UTF8.self), xml)
        XCTAssertEqual(String(decoding: try TemplateXmlElement.from(parsed).serialized(), as: UTF8.self), xml)
        XCTAssertEqual(String(decoding: try TemplateXmlElement.from(parsed).clone().serialized(), as: UTF8.self), xml)
    }

    func testLiteralValuesRoundTrip() {
        let literals = TemplateLiteralValues()
        let token = literals.protect("{{Other}}")
        XCTAssertNotEqual(token, "{{Other}}")
        XCTAssertEqual(literals.restore("a \(token) b"), "a {{Other}} b")
        XCTAssertEqual(literals.restoredLength("a \(token) b"), 13)
        XCTAssertEqual(literals.restore("plain"), "plain")
    }

    func testReplaceFieldsKeepsUnboundPlaceholders() {
        let text = TemplatePlaceholders.replaceFields("A {{x}} B {{y}} C", "", ["x": "1", "y": nil])
        XCTAssertEqual(text, "A 1 B {{y}} C")
        XCTAssertEqual(TemplatePlaceholders.tryIfMarker("{{If:a}}"), "a")
        XCTAssertEqual(TemplatePlaceholders.tryIfMarker("{{If a}}"), "a")
        XCTAssertNil(TemplatePlaceholders.tryIfMarker("{{If:a}}text{{EndIf}}"))
    }

    func testTextCutsRemoveARangeAcrossNodes() {
        let cuts = TemplateTextCuts(["ab{{", "x", "}}cd"])
        let (first, last, suffix) = cuts.cut(2, 7)
        XCTAssertEqual(first, 0)
        XCTAssertEqual(last, 2)
        XCTAssertEqual(suffix, "cd")
        var written: [Int: String] = [:]
        cuts.apply { written[$0] = $1 }
        XCTAssertEqual(written, [0: "ab", 1: "", 2: ""])
    }

    func testTypedPlaceholdersValidate() throws {
        let template = try DocumentTemplate.fromBytes([1]).declare("N", .number).declare("D", .date)
        XCTAssertNoThrow(try template.bindText("N", "-12.5e3"))
        XCTAssertThrowsError(try template.bindText("N", "abc"))
        XCTAssertNoThrow(try template.bindText("D", "2026-11-17"))
        XCTAssertThrowsError(try template.bindText("D", "2026-02-30"))
        XCTAssertThrowsError(try template.repeatRows("r", [["N": "x"]]))
        XCTAssertThrowsError(try template.declare("N", .text).body("N"))
    }

    func testRegionRowRejectsBadNestedName() {
        XCTAssertThrowsError(try TemplateRegionRow([:], regions: ["{bad}": []]))
    }
}

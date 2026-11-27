import XCTest
@testable import RegletCore

final class FieldEvaluatorTests: XCTestCase {
    func testEmptyNamesAreRejected() {
        XCTAssertThrowsError(try Field(instruction: " \n"))
        XCTAssertThrowsError(try BookmarkEnd(name: "\t"))
    }
    func testResolverPreservesCachedResultsAndOriginal() throws {
        let input = try Field(instruction: "DOCPROPERTY Title")
        let cached = try Field(instruction: "QUOTE replacement", result: "cached")
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(inlines: [input, cached])))
        let resolved = try FieldResolver.resolve(document, context: .create(properties: ["Title": "Report"]))
        let paragraph = try XCTUnwrap(resolved.sections[0].blocks[0] as? Paragraph)
        XCTAssertEqual((paragraph.inlines[0] as? Field)?.result, "Report")
        XCTAssertTrue(paragraph.inlines[1] === cached)
        XCTAssertNil(input.result)
        XCTAssertTrue(try FieldResolver.resolve(document, context: .empty) === document)
    }
    func testLookupsAndNestedFieldsTreatValuesAsData() {
        let context = FieldContext.create(mergeValues: ["Name": "Bob Ross", "Hostile": "\" = \"b"])
        XCTAssertEqual(FieldEvaluator.evaluate("IF { MERGEFIELD Name } = \"Bob Ross\" \"yes\" \"no\"", context: context), "yes")
        XCTAssertEqual(FieldEvaluator.evaluate("IF \"{ MERGEFIELD Hostile }\" = \"b\" \"yes\" \"no\"", context: context), "no")
        XCTAssertEqual(FieldEvaluator.evaluate("MERGEFIELD name \\* Upper", context: context), "BOB ROSS")
        XCTAssertNil(FieldEvaluator.evaluate("MERGEFIELD missing", context: context))
        XCTAssertNil(FieldEvaluator.evaluate(String(repeating: "{", count: 66) + "QUOTE x" + String(repeating: "}", count: 66), context: context))
    }

    func testSequencesSharePageContextAndSaturate() {
        let context = FieldContext()
        XCTAssertEqual(FieldEvaluator.evaluate("SEQ Figure", context: context), "1")
        XCTAssertEqual(FieldEvaluator.evaluate("SEQ figure \\* ROMAN", context: context.forPage(2, 3)), "II")
        XCTAssertEqual(FieldEvaluator.evaluate("SEQ Figure \\r 2147483647", context: context), "2147483647")
        XCTAssertEqual(FieldEvaluator.evaluate("SEQ Figure", context: context), "2147483647")
        XCTAssertEqual(FieldEvaluator.evaluate("SEQ Figure \\c", context: context), "2147483647")
    }

    func testMetadataAndUnknownValues() {
        let context = FieldContext.fromMetadata(DocumentMetadata(title: "Old", customProperties: ["TITLE": "New"], variables: ["Version": "2"]))
        XCTAssertEqual(FieldEvaluator.evaluate("DOCPROPERTY title", context: context), "New")
        XCTAssertEqual(FieldEvaluator.evaluate("DOCVARIABLE VERSION", context: context), "2")
        XCTAssertNil(FieldEvaluator.evaluate("PAGE", context: context))
        XCTAssertNil(FieldEvaluator.evaluate("CREATEDATE", context: context))
    }

    func testNumericComparisonHandlesNaN() {
        XCTAssertEqual(FieldEvaluator.evaluate("IF NaN < 1 yes no", context: .empty), "yes")
        XCTAssertEqual(FieldEvaluator.evaluate("IF NaN = NaN yes no", context: .empty), "yes")
    }

    func testDatePicturesAndUnbalancedBraces() {
        let context = FieldContext()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        context.now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 14, minute: 5, second: 6))
        XCTAssertEqual(FieldEvaluator.evaluate("DATE \\@ \"ddd, d MMMM yyyy H:mm\"", context: context), "Wed, 4 March 2026 14:05")
        XCTAssertEqual(FieldEvaluator.evaluate("QUOTE {broken {QUOTE x}", context: context), "{broken {QUOTE x}")
    }
}

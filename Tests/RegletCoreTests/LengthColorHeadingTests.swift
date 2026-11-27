import XCTest
@testable import RegletCore

final class LengthTests: XCTestCase {
    func testPoints() throws {
        XCTAssertEqual(try Length(points: 72).points, 72)
        XCTAssertEqual(Length.zero.points, 0)
    }

    func testConversions() throws {
        XCTAssertEqual(try Length(inches: 1).points, 72, accuracy: 1e-9)
        XCTAssertEqual(try Length(millimeters: 25.4).points, 72, accuracy: 1e-9)
        XCTAssertEqual(try Length(centimeters: 2.54).points, 72, accuracy: 1e-9)
        XCTAssertEqual(try Length(value: 1, unit: .inches).points, 72, accuracy: 1e-9)
    }

    func testTo() throws {
        let length = try Length(inches: 1)
        XCTAssertEqual(length.to(.points), 72, accuracy: 1e-9)
        XCTAssertEqual(length.to(.inches), 1, accuracy: 1e-9)
        XCTAssertEqual(length.to(.millimeters), 25.4, accuracy: 1e-9)
        XCTAssertEqual(length.to(.centimeters), 2.54, accuracy: 1e-9)
    }

    func testRoundTripThroughUnits() throws {
        let length = try Length(millimeters: 210)
        XCTAssertEqual(try Length(centimeters: length.to(.centimeters)).points, length.points,
                       accuracy: 1e-9)
    }

    func testNonFiniteThrows() {
        XCTAssertThrowsError(try Length(points: .nan))
        XCTAssertThrowsError(try Length(points: .infinity))
        XCTAssertThrowsError(try Length(points: -.infinity))
        XCTAssertThrowsError(try Length(inches: .nan))
    }

    func testNegativeIsAllowed() throws {
        XCTAssertEqual(try Length(points: -5).points, -5)
    }

    func testDescription() throws {
        XCTAssertEqual(try Length(points: 72).description, "72pt")
        XCTAssertEqual(try Length(points: 0.5).description, "0.5pt")
        XCTAssertEqual(try Length(points: 0).description, "0pt")
        XCTAssertEqual(try Length(points: 595.27559).description, "595.276pt")
    }
}

final class ColorTests: XCTestCase {
    func testFromHex() throws {
        let color = try Color(hex: "#1A2B3C")
        XCTAssertEqual(color.red, 0x1A)
        XCTAssertEqual(color.green, 0x2B)
        XCTAssertEqual(color.blue, 0x3C)
    }

    func testFromHexWithoutHash() throws {
        let color = try Color(hex: "1a2b3c")
        XCTAssertEqual(color.red, 0x1A)
        XCTAssertEqual(color.green, 0x2B)
        XCTAssertEqual(color.blue, 0x3C)
    }

    func testInvalidHexThrows() {
        XCTAssertThrowsError(try Color(hex: "12345"))
        XCTAssertThrowsError(try Color(hex: "1234567"))
        XCTAssertThrowsError(try Color(hex: "GGHHII"))
        XCTAssertThrowsError(try Color(hex: ""))
        XCTAssertThrowsError(try Color(hex: "12 34 56"))
        // Fullwidth digits report `isHexDigit == true` in Swift but are not
        // ASCII hex; the initializer must throw instead of trapping.
        XCTAssertThrowsError(try Color(hex: "ＦＦ００ＡＢ"))
    }

    func testNamedColors() {
        XCTAssertEqual(Color.black, Color(r: 0, g: 0, b: 0))
        XCTAssertEqual(Color.white, Color(r: 255, g: 255, b: 255))
    }

    func testDescription() throws {
        XCTAssertEqual(try Color(hex: "#1A2B3C").description, "#1A2B3C")
        XCTAssertEqual(Color.black.description, "#000000")
        XCTAssertEqual(Color.white.description, "#FFFFFF")
    }
}

final class HeadingTests: XCTestCase {
    func testStyleName() throws {
        let heading = Heading(.level1, TextRun(text: "Title"))
        XCTAssertEqual(heading.style.styleName, "Heading1")
        XCTAssertEqual(Heading(.level6, inlines: []).style.styleName, "Heading6")
        XCTAssertEqual(Heading.styleName(for: .level3), "Heading3")
    }

    func testExplicitStyle() throws {
        let style = try ParagraphStyle(alignment: .center)
        let heading = Heading(.level2, inlines: [TextRun(text: "x")], style: style)
        XCTAssertEqual(heading.style, style)
    }
}
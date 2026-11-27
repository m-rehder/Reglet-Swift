import XCTest
@testable import RegletCore

final class SectionFormattingTests: XCTestCase {
    func testLineNumberingDefaultsAndValidation() throws {
        let numbering = try LineNumbering()
        XCTAssertEqual(numbering.countBy, 1)
        XCTAssertEqual(numbering.start, 1)
        XCTAssertEqual(numbering.distance.points, 12)
        XCTAssertEqual(numbering.restart, .newPage)
        XCTAssertThrowsError(try LineNumbering(countBy: 0))
        XCTAssertThrowsError(try LineNumbering(start: -1))
        XCTAssertThrowsError(try LineNumbering(distance: Length(points: -1)))
    }

    func testPictureWatermarkValidation() throws {
        XCTAssertThrowsError(try PictureWatermark([], mediaType: .png))
        XCTAssertThrowsError(try PictureWatermark([1], mediaType: .png, opacity: .nan))
        XCTAssertThrowsError(try PictureWatermark([1], mediaType: .png, width: Length(points: 0)))
        XCTAssertEqual(try PictureWatermark([1], mediaType: .png).opacity, 0.1)
    }

    func testBuilderKeepsLineNumbering() throws {
        let numbering = try LineNumbering(countBy: 3)
        let document = try PortableDocumentBuilder().page(size: .a4, lineNumbering: numbering).build()
        XCTAssertEqual(document.sections[0].lineNumbering, numbering)
        XCTAssertTrue(PageBorders().isEmpty)
    }
}

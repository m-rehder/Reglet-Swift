import XCTest
@testable import RegletCore

final class SvgLayoutTests: XCTestCase {
    func testOptionalColorParsing() throws {
        XCTAssertEqual(Color.parseHex("#1a2B3c"), try Color(hex: "1A2B3C"))
        XCTAssertNil(Color.parseHex(nil))
        XCTAssertNil(Color.parseHex("invalid"))
    }
    func testIntrinsicSizeAndExplicitDimension() throws {
        let data = Array("<svg viewBox='0 0 200 100'/>".utf8)
        let size = try ImageLayout.resolve(ImageBlock(data, mediaType: .svg))
        XCTAssertEqual(size.width.points, 150)
        XCTAssertEqual(size.height.points, 75)
        let sized = try ImageLayout.resolve(ImageBlock(data, mediaType: .svg, height: Length(points: 20)))
        XCTAssertEqual(sized.width.points, 40)
        XCTAssertEqual(sized.height.points, 20)
        let units = try ImageLayout.resolve(ImageBlock(Array("<svg width='1in' height='25.4mm'/>".utf8), mediaType: .svg))
        XCTAssertEqual(units.width.points, 72, accuracy: 0.0001)
        XCTAssertEqual(units.height.points, 72, accuracy: 0.0001)
    }

    func testInvalidSvgRequiresExplicitSize() throws {
        for xml in ["<svg viewBox='0 0 0 1'/>", "<!DOCTYPE svg><svg width='1' height='1'/>", "<svg width='1' height='1'>"] {
            XCTAssertThrowsError(try ImageLayout.resolve(ImageBlock(Array(xml.utf8), mediaType: .svg)))
        }
    }
}

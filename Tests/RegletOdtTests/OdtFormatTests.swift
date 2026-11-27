import XCTest
@testable import RegletOdt

/// The number formatting must match .NET's `"0.##"`/`"0.###"` (round half away
/// from zero, trailing zeros trimmed, negative zero preserved).
final class OdtFormatTests: XCTestCase {
    func testRoundsHalfAwayFromZero() {
        XCTAssertEqual(OdtFormat.number(2.675), "2.68")
        XCTAssertEqual(OdtFormat.number(1.005), "1.01")
        XCTAssertEqual(OdtFormat.number(0.505), "0.51")
        XCTAssertEqual(OdtFormat.number(-2.675), "-2.68")
    }

    func testTrimsTrailingZeros() {
        XCTAssertEqual(OdtFormat.number(5.4), "5.4")
        XCTAssertEqual(OdtFormat.number(6.0), "6")
        XCTAssertEqual(OdtFormat.number(100.01), "100.01")
        XCTAssertEqual(OdtFormat.number(7.9599), "7.96")
    }

    func testZeroAndNegativeZero() {
        XCTAssertEqual(OdtFormat.number(0), "0")
        XCTAssertEqual(OdtFormat.number(-0.0), "-0")
        XCTAssertEqual(OdtFormat.number(-0.004), "-0")
        XCTAssertEqual(OdtFormat.number(0.0001), "0")
    }

    func testCentimeters() {
        XCTAssertEqual(OdtFormat.centimeters(100.0), "3.528cm")
        XCTAssertEqual(OdtFormat.centimeters(72.0), "2.54cm")
    }
}

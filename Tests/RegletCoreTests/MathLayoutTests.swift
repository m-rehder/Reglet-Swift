import XCTest
@testable import RegletCore

final class MathLayoutTests: XCTestCase {
    /// The estimate counts by general category as .NET's char.IsDigit and char.IsLetter do: "²" is no digit (.NET 02119.docx).
    func testEstimatesWidthsLikeDotNet() {
        XCTAssertEqual(MathLayout.estimateWidth("²", false, 10), 4, accuracy: 1e-9)
        XCTAssertEqual(MathLayout.estimateWidth("0", false, 10), 5, accuracy: 1e-9)
        XCTAssertEqual(MathLayout.estimateWidth("Pä", false, 10), 11, accuracy: 1e-9)
        XCTAssertEqual(MathLayout.estimateWidth("+~", false, 10), 10, accuracy: 1e-9)
    }
}

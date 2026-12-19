import XCTest
@testable import RegletPdf

/// Link targets as .NET's Uri.AbsoluteUri writes them (and Reglet for Java).
final class PdfUriChecks: XCTestCase {
    func testWritesUrisAsDotNetDoes() {
        XCTAssertEqual(PdfTextString.toAsciiUri("http://ScientificAmerican.com"), "http://scientificamerican.com/")
        XCTAssertEqual(PdfTextString.toAsciiUri("HTTPS://Example.COM:8080/Path?Q=1#X"), "https://example.com:8080/Path?Q=1#X")
        XCTAssertEqual(PdfTextString.toAsciiUri("https://café.example/crème"), "https://xn--caf-dma.example/cr%C3%A8me")
        XCTAssertEqual(PdfTextString.toAsciiUri("http://bücher.de?x"), "http://xn--bcher-kva.de/?x")
        XCTAssertEqual(PdfTextString.toAsciiUri("mailto:Max@Example.COM?subject=Hi"), "mailto:Max@example.com?subject=Hi")
        XCTAssertEqual(PdfTextString.toAsciiUri("http://a/{b}"), "http://a/%7Bb%7D")
        XCTAssertEqual(PdfTextString.toAsciiUri("file.pdf"), "file.pdf")
    }
}

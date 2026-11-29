import XCTest
import Foundation
@testable import RegletCore
@testable import RegletPdf

/// Forms, charts and barcodes stay PDF/A-2b conformant (checked with veraPDF when it and a system font exist).
final class PdfAFeatureChecks: XCTestCase {
    /// Arial on macOS, the metric-compatible Liberation Sans on Linux (package fonts-liberation).
    static func systemFont() -> Data? {
        ["/System/Library/Fonts/Supplemental/Arial.ttf", "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf"]
            .lazy.compactMap(FileManager.default.contents(atPath:)).first
    }

    private func validate(_ document: PortableDocument, _ name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        let verapdf = environment["REGLET_VERAPDF"] ?? environment["PATH"]?
            .split(separator: ":").map { "\($0)/verapdf" }
            .first(where: FileManager.default.isExecutableFile(atPath:))
        guard let verapdf, let font = PdfAFeatureChecks.systemFont()
        else { throw XCTSkip("veraPDF or the system font is not available.") }
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(
            document, to: &output, options: PdfWriteOptions(fonts: ["": [UInt8](font)], pdfA: .pdfA2b))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-\(name)-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(output).write(to: path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: verapdf)
        process.arguments = ["--flavour", "2b", "--format", "text", path.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let report = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "veraPDF reports deviations in \(name): \(report)")
    }

    func testFormsAreConformant() throws {
        try validate(PortableDocument(DocumentMetadata(), Section(blocks: [
            Paragraph(inlines: [TextRun(text: "Form")]),
            FormField(.text, name: "name", value: "Maik"),
            FormField(.dropDown, name: "land", options: ["DE", "AT"], value: "AT"),
            FormField(.checkBox, name: "ok", isChecked: true),
            FormField(.radioButton, name: "pay", exportValue: "card"),
            FormField(.radioButton, name: "pay", isChecked: true, exportValue: "bank"),
        ])), "forms")
    }

    func testChartsAreConformant() throws {
        func s(_ n: String, _ v: [Double]) throws -> ChartSeries { try ChartSeries(n, v) }
        let c = ["A", "B", "C"]
        try validate(PortableDocument(DocumentMetadata(), Section(blocks: [
            Chart(.column, [s("x", [1, 2, 3]), s("y", [3, 1, 2])], categories: c, title: "Title", valueAxisTitle: "Value"),
            Chart(.bar, [s("", [1, 2, 3])], categories: c, stacked: true),
            Chart(.line, [s("l", [1, 2.5, 3])], categories: c),
            Chart(.area, [s("a", [1, 2, 3]), s("b", [2, 2, 2])], categories: c, stacked: true),
            Chart(.pie, [s("p", [1, 2, 3])], categories: c),
            Chart(.scatter, [ChartSeries("s", [1, 2], xValues: [0, 5])]),
        ])), "charts")
    }

    func testBarcodesAreConformant() throws {
        try validate(PortableDocument(DocumentMetadata(), Section(blocks: [
            Barcode.create(.code128, "Reglet 123"),
            Barcode.create(.ean13, "400638133393"),
            Barcode.create(.qrCode, "https://example.com"),
        ])), "barcodes")
    }
}

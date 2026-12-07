import XCTest
import Foundation
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
import RegletXml

/// Charts (ADR-0025; port of the .NET `ChartChecks`): model rules, the axis scale, PDF, DOCX and ODT.
final class ChartChecks: XCTestCase {
    private let categories = ["A", "B", "C"]

    private func series(_ name: String = "s") throws -> ChartSeries { try ChartSeries(name, [1, 2, 3]) }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    private func has(_ package: [UInt8], _ name: String) throws -> Bool {
        try ZipReader(package).allEntries.contains { $0.name == name }
    }

    private func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    private func document(_ blocks: [Block], header: Block? = nil, footer: Block? = nil) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(
            blocks: blocks, header: header.map { HeaderFooter($0) }, footer: footer.map { HeaderFooter($0) }))
    }

    private func cellChart(_ chart: Chart) throws -> TableBlock {
        try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [chart])])])
    }

    func testRejectsInvalidCharts() throws {
        let one = try series()
        XCTAssertThrowsError(try ChartSeries("s", []))
        XCTAssertThrowsError(try ChartSeries("s", [1, .nan]))
        XCTAssertThrowsError(try ChartSeries("s", [1, 2], xValues: [1]))
        XCTAssertThrowsError(try Chart(.column, []))
        XCTAssertThrowsError(try Chart(.pie, [one, one]))
        XCTAssertThrowsError(try Chart(.scatter, [one]))
        XCTAssertThrowsError(try Chart(.column, [ChartSeries("s", [1], xValues: [1])]))
        XCTAssertThrowsError(try Chart(.column, [one], categories: ["a", "b"]))
        XCTAssertThrowsError(try Chart(.column, [one], width: .zero))
        XCTAssertThrowsError(try Chart(.column, [one], minimum: .infinity))

        let chart = try Chart(.column, [one, ChartSeries("t", [1], color: Color(hex: "#112233"))])
        XCTAssertTrue(chart.width.points == 400 && chart.height.points == 250)
        XCTAssertEqual(chart.seriesColor(0), Chart.defaultPalette[0])
        XCTAssertEqual(chart.seriesColor(1), try Color(hex: "#112233"))
        XCTAssertNil(try Chart(.scatter, [ChartSeries("s", [1], xValues: [2])]).categories)
    }

    /// ODT column letters ran from A to Z and then on to '[' (and trapped past 190): series 26 and later
    /// (scatter: 13) had no valid address (.NET afe9848).
    func testManySeriesRoundTrip() throws {
        for kind in [ChartKind.column, .scatter] {
            let series = try (0..<30).map { index in
                try ChartSeries("s\(index)", [Double(index), Double(index) + 0.5], xValues: kind == .scatter ? [1, 2] : nil)
            }
            let chart = try Chart(kind, series, categories: kind == .scatter ? nil : ["a", "b"])
            let doc = try document([chart])
            var docx: [UInt8] = []
            _ = try DocxDocumentWriter.write(doc, to: &docx)
            var odt: [UInt8] = []
            _ = try OdtDocumentWriter.write(doc, to: &odt)
            for (format, read) in [("DOCX", try DocxDocumentReader.read(docx)), ("ODT", try OdtDocumentReader.read(odt))] {
                let back = try XCTUnwrap(read.document.sections[0].blocks.compactMap { $0 as? Chart }.first, "\(format) \(kind)")
                XCTAssertEqual(back.series.count, 30, "\(format) \(kind)")
                XCTAssertEqual(back.series.last?.name, "s29", "\(format) \(kind)")
                XCTAssertEqual(back.series.last?.values, [29, 29.5], "\(format) \(kind)")
            }
        }
    }

    func testNiceScale() {
        let cases: [(Double, Double, Double, Double, Double)] = [
            (0, 19, 0, 20, 5), (0, 45, 0, 50, 10), (-3, 19, -5, 20, 5), (0.12, 0.97, 0, 1, 0.2),
            (0, 1000, 0, 1000, 200), (7, 7, 6, 8, 0.5),
        ]
        for (low, high, min, max, step) in cases {
            let scale = PdfChartPainter.niceScale(low, high)
            XCTAssertTrue(abs(scale.min - min) < 1e-9 && abs(scale.max - max) < 1e-9 && abs(scale.step - step) < 1e-9, "\(low)..\(high): \(scale)")
            XCTAssertTrue(scale.min <= low && scale.max >= high)
        }
    }

    func testWritesPdf() throws {
        let doc = try document([
            Chart(.column, [series("x"), series("y")], categories: categories, title: "Title", altText: "Column chart"),
            Chart(.bar, [series()], categories: categories, stacked: true),
            Chart(.line, [series()], categories: categories),
            Chart(.area, [series("a"), series("b")], categories: categories, stacked: true),
            Chart(.pie, [ChartSeries("p", [1, 2, 3])], categories: categories),
            Chart(.scatter, [ChartSeries("s", [1, 2], xValues: [0, 5])]),
            cellChart(Chart(.column, [series()], categories: categories, width: Length(points: 150), height: Length(points: 100))),
        ])
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(doc, to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let pdf = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(pdf.contains("/Figure") && pdf.contains("Column chart"))

        var second: [UInt8] = []
        let reported = try PdfDocumentWriter.write(
            document([Chart(.pie, [ChartSeries("p", [1, -2])])]), to: &second)
        XCTAssertTrue(reported.warnings.contains { $0.message.contains("negative value of a pie") })
    }

    /// Long category labels are cut by halving, not one character at a time (a fuzz case took minutes per chart).
    func testShortensLongLabelsQuickly() throws {
        let labels = (0..<10).map { _ in String(repeating: "W", count: 20_000) }
        let doc = try document([Chart(.column, [ChartSeries("s", Array(repeating: 1, count: 10))], categories: labels)])
        let start = Date()
        var output: [UInt8] = []
        try PdfDocumentWriter.write(doc, to: &output)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertTrue(PdfStreams.decompress(output).contains("W\\205) Tj"), "a shortened label ends in an ellipsis")
    }

    func testWritesDocx() throws {
        let doc = try document([
            Chart(.column, [series("x"), series("y")], categories: categories, title: "Title & <more>", valueAxisTitle: "Value",
                  minimum: 0, maximum: 10, altText: "Column chart"),
            Chart(.bar, [series()], categories: categories, legend: .right, stacked: true),
            Chart(.line, [series()], categories: categories),
            Chart(.area, [series("a"), series("b")], categories: categories, stacked: true),
            Chart(.pie, [ChartSeries("p", [1, 2, 3])], categories: categories),
            Chart(.scatter, [ChartSeries("s", [1, 2], xValues: [0, 5])], categoryAxisTitle: "x"),
            cellChart(Chart(.column, [series()], categories: categories, width: Length(points: 400), height: Length(points: 200))),
        ], header: Chart(.pie, [series()], categories: categories))
        var output: [UInt8] = []
        let result = try DocxDocumentWriter.write(doc, to: &output)
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
        XCTAssertTrue(result.warnings[0].message.contains("chart in a header"))

        for i in 1...7 { _ = try XmlPullParser.parse(Array(try part(output, "word/charts/chart\(i).xml").utf8)) }
        XCTAssertFalse(try has(output, "word/charts/chart8.xml"))
        XCTAssertEqual(count(try part(output, "[Content_Types].xml"), "drawingml.chart+xml"), 7)
        XCTAssertEqual(count(try part(output, "word/_rels/document.xml.rels"), "relationships/chart\""), 7)
        let body = try part(output, "word/document.xml")
        XCTAssertEqual(count(body, "<c:chart "), 7)
        XCTAssertTrue(body.contains("descr=\"Column chart\""))
        let first = try part(output, "word/charts/chart1.xml")
        XCTAssertTrue(first.contains("<c:barDir val=\"col\"") && first.contains("clustered") && first.contains("<c:max val=\"10\"")
            && first.contains("Title &amp; &lt;more&gt;") && first.contains("<c:numLit>"))
        XCTAssertFalse(first.contains("externalData"))
        let second = try part(output, "word/charts/chart2.xml")
        XCTAssertTrue(second.contains("<c:barDir val=\"bar\"") && second.contains("stacked") && second.contains("legendPos val=\"r\""))
        XCTAssertTrue(try part(output, "word/charts/chart5.xml").contains("<c:pieChart>"))
        XCTAssertTrue(try part(output, "word/charts/chart5.xml").contains("showPercent"))
        XCTAssertTrue(try part(output, "word/charts/chart6.xml").contains("<c:xVal>"))
        XCTAssertTrue(try part(output, "word/charts/chart3.xml").contains("<c:legend>"))

        var plain: [UInt8] = []
        _ = try DocxDocumentWriter.write(document([Chart(.column, [ChartSeries("", [1])])]), to: &plain)
        XCTAssertFalse(try part(plain, "word/charts/chart1.xml").contains("<c:legend>"))
    }

    func testWritesOdt() throws {
        let doc = try document([
            Chart(.column, [series("x"), series("y")], categories: categories, title: "Title & <more>", valueAxisTitle: "Value",
                  minimum: 0, maximum: 10, altText: "Column chart"),
            Chart(.pie, [ChartSeries("p", [1, 2, 3])], categories: categories),
            Chart(.scatter, [ChartSeries("s", [1, 2], xValues: [0, 5])]),
            cellChart(Chart(.line, [series()], categories: categories)),
        ], footer: Chart(.pie, [series()], categories: categories))
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(doc, to: &output)
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
        XCTAssertTrue(result.warnings[0].message.contains("chart in the footer"))

        for i in 1...4 { _ = try XmlPullParser.parse(Array(try part(output, "Object \(i)/content.xml").utf8)) }
        XCTAssertFalse(try has(output, "Object 5/content.xml"))
        XCTAssertEqual(count(try part(output, "META-INF/manifest.xml"), "application/vnd.oasis.opendocument.chart"), 4)
        let body = try part(output, "content.xml")
        XCTAssertEqual(count(body, "<draw:object "), 4)
        XCTAssertTrue(body.contains("Column chart"))
        let first = try part(output, "Object 1/content.xml")
        XCTAssertTrue(first.contains("chart:class=\"chart:bar\"") && first.contains("$B$2:.$B$4")
            && first.contains("Title &amp; &lt;more&gt;") && first.contains("chart:maximum=\"10\""))
        XCTAssertTrue(try part(output, "Object 2/content.xml").contains("chart:class=\"chart:circle\""))
        XCTAssertTrue(try part(output, "Object 3/content.xml").contains("<chart:domain"))
    }

    private func sampleCharts() throws -> [Chart] {
        func s(_ name: String, _ values: [Double], _ color: String? = nil) throws -> ChartSeries {
            try ChartSeries(name, values, color: color.map { try Color(hex: $0) })
        }
        return [
            try Chart(.column, [s("x", [1, 2.5, 3]), s("y", [3, 1, 2], "#112233")], categories: categories, width: Length(points: 300),
                      height: Length(points: 200), title: "Title & <more>", categoryAxisTitle: "Cat", valueAxisTitle: "Val", minimum: 0, maximum: 10,
                      altText: "Alt"),
            try Chart(.bar, [s("", [1, 2, 3])], categories: categories, legend: .right, stacked: true),
            try Chart(.line, [s("l", [1, 2, 3])], categories: categories),
            try Chart(.area, [s("a", [1, 2, 3]), s("b", [2, 2, 2])], categories: categories, stacked: true),
            try Chart(.pie, [s("p", [1, 2, 3])], categories: categories, title: "Pie"),
            try Chart(.scatter, [ChartSeries("s", [1, 4, 9], xValues: [1, 2, 3])], categoryAxisTitle: "x", valueAxisTitle: "y"),
        ]
    }

    private func assertSame(_ read: Chart, _ original: Chart, _ format: String) {
        let label = "\(format) \(original.kind)"
        XCTAssertEqual(read.kind, original.kind, label)
        XCTAssertEqual(read.series.map(\.name), original.series.map(\.name), label)
        XCTAssertEqual(read.series.map(\.values), original.series.map(\.values), label)
        XCTAssertEqual(read.series.map { $0.xValues }, original.series.map { $0.xValues }, label)
        XCTAssertEqual(read.categories, original.categories, label)
        XCTAssertEqual(read.title, original.title, label)
        XCTAssertEqual(read.categoryAxisTitle, original.categoryAxisTitle, label)
        XCTAssertEqual(read.valueAxisTitle, original.valueAxisTitle, label)
        XCTAssertEqual(read.minimum, original.minimum, label)
        XCTAssertEqual(read.maximum, original.maximum, label)
        XCTAssertEqual(read.stacked, original.stacked, label)
        XCTAssertEqual(read.altText, original.altText, label)
        XCTAssertEqual(read.width.points, original.width.points, accuracy: 0.5, label)
        XCTAssertEqual(read.height.points, original.height.points, accuracy: 0.5, label)
        for i in original.series.indices { XCTAssertEqual(read.seriesColor(i), original.seriesColor(i), label) }
    }

    /// Charts are read into the model (DOCX chart part, ODT chart object) and written again.
    func testReadsChartsIntoTheModel() throws {
        let charts = try sampleCharts()
        let doc = try document(charts)
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(doc, to: &docx)
        let readDocx = try DocxDocumentReader.read(docx)
        XCTAssertTrue(readDocx.warnings.isEmpty, "\(readDocx.warnings)")
        let docxCharts = readDocx.document.sections[0].blocks.compactMap { $0 as? Chart }
        XCTAssertEqual(docxCharts.count, charts.count)
        for (read, original) in zip(docxCharts, charts) { assertSame(read, original, "DOCX") }

        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(doc, to: &odt)
        let readOdt = try OdtDocumentReader.read(odt)
        XCTAssertTrue(readOdt.warnings.isEmpty, "\(readOdt.warnings)")
        let odtCharts = readOdt.document.sections[0].blocks.compactMap { $0 as? Chart }
        XCTAssertEqual(odtCharts.count, charts.count)
        for (read, original) in zip(odtCharts, charts) { assertSame(read, original, "ODT") }
    }

    /// A changed document keeps its charts now, because they are part of the model.
    func testKeepsChartsWhenTheDocumentChanges() throws {
        let doc = try document([Paragraph(inlines: [TextRun(text: "head")])] + sampleCharts())
        for ext in ["docx", "odt"] {
            var source: [UInt8] = []
            _ = ext == "docx" ? try DocxDocumentWriter.write(doc, to: &source) : try OdtDocumentWriter.write(doc, to: &source)
            let read = ext == "docx" ? try DocxDocumentReader.read(source) : try OdtDocumentReader.read(source)
            let blocks = read.document.sections[0].blocks + [Paragraph(inlines: [TextRun(text: "new")])]
            var out: [UInt8] = []
            let changed = try read.document.with(sections: [Section(blocks: blocks)])
            let result = ext == "docx" ? try DocxDocumentWriter.write(changed, to: &out) : try OdtDocumentWriter.write(changed, to: &out)
            XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
            let back = ext == "docx" ? try DocxDocumentReader.read(out) : try OdtDocumentReader.read(out)
            XCTAssertEqual(back.document.sections[0].blocks.compactMap { $0 as? Chart }.count, 6, ext)
        }
    }

    /// A chart the reader cannot map is reported on reading and on writing a changed document.
    func testReportsAChartItCannotMap() throws {
        let doc = try document([Paragraph(inlines: [TextRun(text: "head")]), Chart(.column, [series()], categories: categories)])
        var source: [UInt8] = []
        _ = try DocxDocumentWriter.write(doc, to: &source)
        // A 3-D bar chart is not mapped.
        let zip = try ZipReader(source)
        let target = ZipWriter()
        for entry in zip.allEntries {
            var data = try XCTUnwrap(try zip.read(entry.name))
            if entry.name == "word/charts/chart1.xml" {
                data = Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "c:barChart", with: "c:bar3DChart").utf8)
            }
            _ = try target.add(entry.name, data)
        }
        let read = try DocxDocumentReader.read(target.finalize())
        XCTAssertTrue(read.warnings.contains { $0.message.contains("c:bar3DChart") }, "\(read.warnings)")
        XCTAssertEqual(read.document.sections[0].blocks.compactMap { $0 as? Chart }.count, 0)
        let changed = try read.document.with(sections: [Section(blocks: read.document.sections[0].blocks + [try text("new")])])
        var out: [UInt8] = []
        let result = try DocxDocumentWriter.write(changed, to: &out)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("does not model") && $0.message.contains("c:bar3DChart") }, "\(result.warnings)")
    }

    private func text(_ value: String) throws -> Paragraph { Paragraph(inlines: [TextRun(text: value)]) }
}

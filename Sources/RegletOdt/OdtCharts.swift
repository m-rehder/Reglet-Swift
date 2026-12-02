import Foundation
import RegletCore

/// `Chart` as an ODF chart object (ADR-0025): `draw:object` in a frame, the chart itself is a sub-document
/// `Object N/content.xml` with `chart:chart` and a local table that holds the values.
enum OdtCharts {
    static let chartNamespace = "urn:oasis:names:tc:opendocument:xmlns:chart:1.0"
    private static let chartMediaType = "application/vnd.oasis.opendocument.chart"
    private static let ns = chartNamespace
    private static let office = OdtNamespaces.office
    private static let style = OdtNamespaces.style
    private static let text = OdtNamespaces.text
    private static let table = OdtNamespaces.table
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg

    /// The charts of the body in document order (also in tables, lists, text boxes and diagrams) with their object names.
    static func collect(_ document: PortableDocument) -> [(chart: Chart, name: String)] {
        let charts = document.sections.flatMap { enumerate($0.blocks) as [Chart] }
        return charts.enumerated().map { ($0.element, "Object \($0.offset + 1)") }
    }

    /// All blocks of type `T` in document order; ODT also places the text of diagram shapes.
    static func enumerate<T: Block>(_ blocks: [Block]) -> [T] {
        BlockScan.enumerate(blocks) { block in
            (block as? ShapeGroup).map { OdtDiagrams.shapes($0).flatMap { $0.shape.content ?? [] } }
        }
    }

    static func hasChart(_ blocks: [Block]) -> Bool { !(enumerate(blocks) as [Chart]).isEmpty }

    static func writeParts(_ package: OdtPackageWriter, _ charts: [(chart: Chart, name: String)], _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        for (chart, name) in charts {
            try package.addDirectoryEntry(name, chartMediaType)
            try package.addXmlPart(name + "/content.xml") { try writeContent($0, chart, xmlBehavior) }
        }
    }

    static func cm(_ length: Length) -> String {
        var text = String(format: "%.4f", length.points / 72 * 2.54)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "cm"
    }

    private static func hex(_ color: Color) -> String { String(format: "#%02x%02x%02x", color.red, color.green, color.blue) }

    private static func num(_ value: Double) -> String { Chart.invariantNumber(value) }

    /// The paragraph with the frame and the object.
    static func writePlacement(_ writer: XmlWriter, _ chart: Chart, _ objectName: String, _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        writer.startElement("text", "p", text)
        writer.startElement("draw", "frame", draw)
        writer.attribute("draw", "name", draw, "Chart " + objectName.dropFirst("Object ".count))
        writer.attribute("text", "anchor-type", text, "as-char")
        writer.attribute("svg", "width", svg, cm(chart.width))
        writer.attribute("svg", "height", svg, cm(chart.height))
        writer.startElement("draw", "object", draw)
        writer.attribute("xlink", "href", OdtNamespaces.xlink, "./" + objectName)
        writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
        writer.attribute("xlink", "show", OdtNamespaces.xlink, "embed")
        writer.attribute("xlink", "actuate", OdtNamespaces.xlink, "onLoad")
        writer.endElement()
        if let alt = chart.altText ?? chart.title, !alt.isEmpty {
            writer.element("svg", "title", svg, try XmlText.clean(alt, xmlBehavior))
        }
        writer.endElement()
        writer.endElement()
    }

    // A … Z, AA … AZ, BA …: the reader takes up to three letters.
    private static func column(_ index: Int) -> String {
        (index < 26 ? "" : column(index / 26 - 1)) + String(UnicodeScalar(UInt8(65 + index % 26)))
    }

    // The address form of ODF: absolute, the table name only before the first cell ("local-table.$B$2:.$B$5").
    private static func range(_ firstColumn: Int, _ firstRow: Int, _ lastColumn: Int, _ lastRow: Int) -> String {
        "local-table.$\(column(firstColumn))$\(firstRow):.$\(column(lastColumn))$\(lastRow)"
    }

    private static func cell(_ column: Int, _ row: Int) -> String { "local-table.$\(Self.column(column))$\(row)" }

    private static func writeStyle(
        _ writer: XmlWriter, _ name: String, graphic: ((XmlWriter) -> Void)? = nil, chart: ((XmlWriter) -> Void)? = nil
    ) {
        writer.startElement("style", "style", style)
        writer.attribute("style", "name", style, name)
        writer.attribute("style", "family", style, "chart")
        if let chart {
            writer.startElement("style", "chart-properties", style)
            chart(writer)
            writer.endElement()
        }
        if let graphic {
            writer.startElement("style", "graphic-properties", style)
            graphic(writer)
            writer.endElement()
        }
        writer.endElement()
    }

    private static func writeContent(_ writer: XmlWriter, _ chart: Chart, _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        func clean(_ value: String) throws -> String { try XmlText.clean(value, xmlBehavior) }
        let scatter = chart.kind == .scatter
        let pie = chart.kind == .pie
        let count = chart.series.map(\.values.count).max()!
        let seriesCount = chart.series.count
        let categories = (0..<count).map { i in
            if let names = chart.categories, i < names.count { return names[i] }
            return String(i + 1)
        }

        // Local table: scatter has an x and a y column per series, the others one category column and one per series.
        let columns = scatter ? 2 * seriesCount : 1 + seriesCount

        writer.startElement("office", "document-content", office)
        writer.attribute("office", "version", office, "1.3")

        // Automatic styles: the chart, the axes and one per series (the pie colors its slices).
        writer.startElement("office", "automatic-styles", office)
        writeStyle(writer, "chart", chart: { w in
            let stacked = chart.stacked && (chart.kind == .column || chart.kind == .bar || chart.kind == .area)
            w.attribute("chart", "stacked", ns, stacked ? "true" : "false")
            w.attribute("chart", "vertical", ns, chart.kind == .bar ? "true" : "false")
            w.attribute("chart", "symbol-type", ns, chart.kind == .line || scatter ? "automatic" : "none")
            w.attribute("chart", "include-hidden-cells", ns, "false")
            w.attribute("chart", "series-source", ns, "columns")
        })
        for i in 0..<seriesCount {
            let color = hex(chart.seriesColor(i))
            writeStyle(writer, "ser\(i)", graphic: { w in
                if chart.kind == .line {
                    w.attribute("draw", "stroke", draw, "solid")
                    w.attribute("svg", "stroke-width", svg, "0.07cm")
                    w.attribute("svg", "stroke-color", svg, color)
                } else if scatter {
                    w.attribute("draw", "stroke", draw, "none")
                    w.attribute("draw", "fill-color", draw, color)
                } else {
                    w.attribute("draw", "stroke", draw, "none")
                    w.attribute("draw", "fill", draw, "solid")
                    w.attribute("draw", "fill-color", draw, color)
                }
            }, chart: { w in
                if chart.kind == .line || scatter { w.attribute("chart", "symbol-type", ns, "automatic") }
            })
        }

        if pie {
            for i in 0..<count {
                let color = hex(Chart.defaultPalette[i % Chart.defaultPalette.count])
                writeStyle(writer, "pt\(i)", graphic: { w in
                    w.attribute("draw", "stroke", draw, "none")
                    w.attribute("draw", "fill", draw, "solid")
                    w.attribute("draw", "fill-color", draw, color)
                }, chart: { $0.attribute("chart", "data-label-number", ns, "percentage") })
            }
        }

        writeStyle(writer, "wall", graphic: { w in
            w.attribute("draw", "stroke", draw, "none")
            w.attribute("draw", "fill", draw, "none")
        })
        writeStyle(writer, "axisX", chart: { w in
            w.attribute("chart", "display-label", ns, "true")
            if chart.kind == .bar { w.attribute("chart", "reverse-direction", ns, "true") }
        })
        writeStyle(writer, "axisY", chart: { w in
            w.attribute("chart", "display-label", ns, "true")
            if let minimum = chart.minimum { w.attribute("chart", "minimum", ns, num(minimum)) }
            if let maximum = chart.maximum { w.attribute("chart", "maximum", ns, num(maximum)) }
        })
        writer.endElement()

        writer.startElement("office", "body", office)
        writer.startElement("office", "chart", office)
        writer.startElement("chart", "chart", ns)
        let chartClass: String
        switch chart.kind {
        case .column, .bar: chartClass = "bar"
        case .line: chartClass = "line"
        case .area: chartClass = "area"
        case .pie: chartClass = "circle"
        case .scatter: chartClass = "scatter"
        }
        writer.attribute("chart", "class", ns, "chart:" + chartClass)
        writer.attribute("chart", "style-name", ns, "chart")
        writer.attribute("svg", "width", svg, cm(chart.width))
        writer.attribute("svg", "height", svg, cm(chart.height))

        if let title = chart.title, !title.isEmpty {
            writer.startElement("chart", "title", ns)
            writer.element("text", "p", text, try clean(title))
            writer.endElement()
        }

        let hasLegend = chart.legend != .none && (pie || seriesCount > 1 || !chart.series[0].name.isEmpty)
        if hasLegend {
            writer.startElement("chart", "legend", ns)
            writer.attribute("chart", "legend-position", ns, chart.legend == .right ? "end" : "bottom")
            writer.endElement()
        }

        writer.startElement("chart", "plot-area", ns)
        writer.attribute("chart", "style-name", ns, "chart")
        writer.attribute("table", "cell-range-address", table, range(0, 1, columns - 1, count + 1))
        writer.attribute("chart", "data-source-has-labels", ns, "both")

        if !pie {
            try writeAxis(writer, "x", "axisX", chart.categoryAxisTitle, scatter ? nil : range(0, 2, 0, count + 1), clean)
            try writeAxis(writer, "y", "axisY", chart.valueAxisTitle, nil, clean, grid: true)
        } else {
            // The slice names come from the categories of the first column; the schema keeps them in an
            // x axis (before the series), as LibreOffice writes a pie chart.
            writer.startElement("chart", "axis", ns)
            writer.attribute("chart", "dimension", ns, "x")
            writer.attribute("chart", "name", ns, "primary-x")
            writer.startElement("chart", "categories", ns)
            writer.attribute("table", "cell-range-address", table, range(0, 2, 0, count + 1))
            writer.endElement()
            writer.endElement()
        }

        for s in 0..<seriesCount {
            let valueColumn = scatter ? 2 * s + 1 : 1 + s
            let points = chart.series[s].values.count
            writer.startElement("chart", "series", ns)
            writer.attribute("chart", "style-name", ns, "ser\(s)")
            writer.attribute("chart", "values-cell-range-address", ns, range(valueColumn, 2, valueColumn, points + 1))
            writer.attribute("chart", "label-cell-address", ns, cell(valueColumn, 1))
            writer.attribute("chart", "attached-axis", ns, "primary-y")
            if pie {
                writer.attribute("chart", "class", ns, "chart:circle")
                for i in 0..<count {
                    writer.startElement("chart", "data-point", ns)
                    writer.attribute("chart", "style-name", ns, "pt\(i)")
                    writer.endElement()
                }
            }
            if scatter {
                writer.startElement("chart", "domain", ns)
                writer.attribute("table", "cell-range-address", table, range(2 * s, 2, 2 * s, points + 1))
                writer.endElement()
            }
            writer.endElement()
        }

        if !pie {
            writer.startElement("chart", "wall", ns)
            writer.attribute("chart", "style-name", ns, "wall")
            writer.endElement()
        }
        writer.endElement()  // plot-area

        // The values themselves.
        writer.startElement("table", "table", table)
        writer.attribute("table", "name", table, "local-table")
        writer.startElement("table", "table-header-columns", table)
        writer.startElement("table", "table-column", table)
        writer.endElement()
        writer.endElement()
        writer.startElement("table", "table-columns", table)
        writer.startElement("table", "table-column", table)
        writer.attribute("table", "number-columns-repeated", table, String(max(1, columns - 1)))
        writer.endElement()
        writer.endElement()

        writer.startElement("table", "table-header-rows", table)
        writer.startElement("table", "table-row", table)
        if scatter {
            for series in chart.series {
                try stringCell(writer, "x", clean)
                try stringCell(writer, series.name, clean)
            }
        } else {
            writer.startElement("table", "table-cell", table)
            writer.endElement()
            for series in chart.series { try stringCell(writer, series.name, clean) }
        }
        writer.endElement()
        writer.endElement()

        writer.startElement("table", "table-rows", table)
        for i in 0..<count {
            writer.startElement("table", "table-row", table)
            if scatter {
                for series in chart.series {
                    numberCell(writer, i < series.values.count ? series.xValues![i] : nil)
                    numberCell(writer, i < series.values.count ? series.values[i] : nil)
                }
            } else {
                try stringCell(writer, categories[i], clean)
                for series in chart.series {
                    numberCell(writer, i < series.values.count ? (pie ? max(0, series.values[i]) : series.values[i]) : nil)
                }
            }
            writer.endElement()
        }
        writer.endElement()
        writer.endElement()  // table
        writer.endElement()  // chart:chart
        writer.endElement()  // office:chart
        writer.endElement()  // office:body
        writer.endElement()  // document-content
    }

    private static func writeAxis(
        _ writer: XmlWriter, _ dimension: String, _ styleName: String, _ title: String?, _ categories: String?,
        _ clean: (String) throws -> String, grid: Bool = false
    ) throws {
        writer.startElement("chart", "axis", ns)
        writer.attribute("chart", "dimension", ns, dimension)
        writer.attribute("chart", "name", ns, "primary-" + dimension)
        writer.attribute("chart", "style-name", ns, styleName)
        if let title, !title.isEmpty {
            writer.startElement("chart", "title", ns)
            writer.element("text", "p", text, try clean(title))
            writer.endElement()
        }
        if let categories {
            writer.startElement("chart", "categories", ns)
            writer.attribute("table", "cell-range-address", table, categories)
            writer.endElement()
        }
        if grid {
            writer.startElement("chart", "grid", ns)
            writer.attribute("chart", "class", ns, "major")
            writer.endElement()
        }
        writer.endElement()
    }

    private static func stringCell(_ writer: XmlWriter, _ value: String, _ clean: (String) throws -> String) throws {
        writer.startElement("table", "table-cell", table)
        writer.attribute("office", "value-type", office, "string")
        // An empty name must stay <text:p></text:p> like in .NET, not a self-closing element.
        writer.startElement("text", "p", text)
        writer.writeString(try clean(value))
        writer.endElement()
        writer.endElement()
    }

    private static func numberCell(_ writer: XmlWriter, _ value: Double?) {
        writer.startElement("table", "table-cell", table)
        if let value {
            writer.attribute("office", "value-type", office, "float")
            writer.attribute("office", "value", office, num(value))
            writer.element("text", "p", text, num(value))
        }
        writer.endElement()
    }
}

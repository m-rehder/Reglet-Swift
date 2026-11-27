import Foundation
import RegletCore

/// `Chart` as a native DrawingML chart (ADR-0025): an inline `c:chart` in the body and a chart part
/// `word/charts/chartN.xml` that holds the values as literals. There is no embedded workbook, so Word shows
/// the chart but cannot edit its data.
enum DocxCharts {
    static let chartNamespace = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    static let chartRelationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart"
    static let chartContentType = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    private static let drawingMain = DocxConstants.drawingMainNamespace
    private static let relationshipsNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The paragraph with the inline chart that points at the relationship.
    static func writeInline(
        _ writer: XmlWriter, _ chart: Chart, _ relationshipId: String, _ drawingId: Int,
        _ xmlBehavior: InvalidXmlCharacterBehavior, availableWidth: Int64
    ) throws {
        let wml = DocxConstants.wordprocessingML
        let wp = DocxConstants.drawingWordprocessingNamespace
        // A chart wider than the text area (a table cell) is scaled down with its proportions.
        let scale = min(1, Double(availableWidth) / 20.0 / chart.width.points)
        writer.startElement("w", "p", wml)
        writer.startElement("w", "r", wml)
        writer.startElement("w", "drawing", wml)
        writer.startElement("wp", "inline", wp)
        for distance in ["distT", "distB", "distL", "distR"] { writer.attribute("", distance, "", "0") }
        writer.startElement("wp", "extent", wp)
        writer.attribute("", "cx", "", String(emu(chart.width.points * scale)))
        writer.attribute("", "cy", "", String(emu(chart.height.points * scale)))
        writer.endElement()
        writer.startElement("wp", "effectExtent", wp)
        for side in ["l", "t", "r", "b"] { writer.attribute("", side, "", "0") }
        writer.endElement()
        writer.startElement("wp", "docPr", wp)
        writer.attribute("", "id", "", String(drawingId))
        writer.attribute("", "name", "", "Chart \(drawingId)")
        if let alt = chart.altText ?? chart.title, !alt.isEmpty {
            writer.attribute("", "descr", "", try XmlText.clean(alt, xmlBehavior))
        }
        writer.endElement()
        writer.startElement("wp", "cNvGraphicFramePr", wp)
        writer.endElement()
        writer.startElement("a", "graphic", drawingMain)
        writer.startElement("a", "graphicData", drawingMain)
        writer.attribute("", "uri", "", chartNamespace)
        writer.startElement("c", "chart", chartNamespace)
        writer.attribute("r", "id", relationshipsNamespace, relationshipId)
        writer.endElement()
        writer.endElement()
        writer.endElement()
        writer.endElement()  // inline
        writer.endElement()  // drawing
        writer.endElement()  // r
        writer.endElement()  // p
    }

    private static func emu(_ points: Double) -> Int64 { DocxXml.emu(points) }

    /// Writes the chart part.
    static func writePart(_ writer: XmlWriter, _ chart: Chart, _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        try PartWriter(writer, chart, xmlBehavior).write()
    }

    private struct PartWriter {
        let writer: XmlWriter
        let chart: Chart
        let xmlBehavior: InvalidXmlCharacterBehavior
        private let c = DocxCharts.chartNamespace
        private let a = DocxCharts.drawingMain

        init(_ writer: XmlWriter, _ chart: Chart, _ xmlBehavior: InvalidXmlCharacterBehavior) {
            self.writer = writer
            self.chart = chart
            self.xmlBehavior = xmlBehavior
        }

        private func hex(_ color: Color) -> String {
            String(format: "%02X%02X%02X", color.red, color.green, color.blue)
        }

        private func num(_ value: Double) -> String { Chart.invariantNumber(value) }

        private func clean(_ text: String) throws -> String { try XmlText.clean(text, xmlBehavior) }

        private func val(_ element: String, _ value: String) {
            writer.startElement("c", element, c)
            writer.attribute("", "val", "", value)
            writer.endElement()
        }

        private func empty(_ prefix: String, _ element: String, _ namespace: String) {
            writer.startElement(prefix, element, namespace)
            writer.endElement()
        }

        func write() throws {
            writer.startElement("c", "chartSpace", c)
            writer.namespaceDeclaration("r", DocxCharts.relationshipsNamespace)
            writer.namespaceDeclaration("a", a)
            val("roundedCorners", "0")
            writer.startElement("c", "chart", c)
            if let title = chart.title, !title.isEmpty { try writeTitle(title, main: true) }

            val("autoTitleDeleted", (chart.title ?? "").isEmpty ? "1" : "0")
            writer.startElement("c", "plotArea", c)
            empty("c", "layout", c)
            switch chart.kind {
            case .column, .bar: try bars()
            case .line: try lines()
            case .area: try areas()
            case .pie: try pie()
            case .scatter: try scatter()
            }

            if chart.kind != .pie { try axes() }

            writer.endElement()  // plotArea
            if hasLegend {
                writer.startElement("c", "legend", c)
                val("legendPos", chart.legend == .right ? "r" : "b")
                val("overlay", "0")
                writer.endElement()
            }

            val("plotVisOnly", "1")
            val("dispBlanksAs", "gap")
            writer.endElement()  // chart

            // The text of the axes and the legend is 9 pt like in the PDF.
            writer.startElement("c", "txPr", c)
            empty("a", "bodyPr", a)
            empty("a", "lstStyle", a)
            writer.startElement("a", "p", a)
            writer.startElement("a", "pPr", a)
            writer.startElement("a", "defRPr", a)
            writer.attribute("", "sz", "", "900")
            writer.endElement()
            writer.endElement()
            writer.startElement("a", "endParaRPr", a)
            writer.attribute("", "lang", "", "en-US")
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.endElement()  // chartSpace
        }

        // As in the PDF: a single unnamed series needs no legend, a pie always names its slices.
        private var hasLegend: Bool {
            chart.legend != .none && (chart.kind == .pie || chart.series.count > 1 || !chart.series[0].name.isEmpty)
        }

        private func writeTitle(_ text: String, main: Bool = false) throws {
            writer.startElement("c", "title", c)
            writer.startElement("c", "tx", c)
            writer.startElement("c", "rich", c)
            empty("a", "bodyPr", a)
            writer.startElement("a", "p", a)
            writer.startElement("a", "r", a)
            writer.startElement("a", "rPr", a)
            writer.attribute("", "lang", "", "en-US")
            writer.attribute("", "sz", "", main ? "1200" : "900")
            writer.attribute("", "b", "", "1")
            writer.endElement()
            writer.element("a", "t", a, try clean(text))
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.endElement()
            val("overlay", "0")
            writer.endElement()
        }

        private func seriesHeader(_ index: Int) throws {
            val("idx", String(index))
            val("order", String(index))
            writer.startElement("c", "tx", c)
            writer.element("c", "v", c, try clean(chart.series[index].name))
            writer.endElement()
        }

        private func fill(_ color: Color, line: Bool = false) {
            writer.startElement("c", "spPr", c)
            if line {
                writer.startElement("a", "ln", a)
                writer.attribute("", "w", "", "28575")
                solidFill(color)
                writer.endElement()
            } else {
                solidFill(color)
            }
            writer.endElement()
        }

        private func solidFill(_ color: Color) {
            writer.startElement("a", "solidFill", a)
            writer.startElement("a", "srgbClr", a)
            writer.attribute("", "val", "", hex(color))
            writer.endElement()
            writer.endElement()
        }

        private var categoryCount: Int { chart.series.map(\.values.count).max()! }

        private func categories() throws {
            let count = categoryCount
            writer.startElement("c", "cat", c)
            writer.startElement("c", "strLit", c)
            val("ptCount", String(count))
            for i in 0..<count {
                let label: String
                if let names = chart.categories, i < names.count { label = names[i] } else { label = String(i + 1) }
                try point(i, try clean(label))
            }
            writer.endElement()
            writer.endElement()
        }

        private func point(_ index: Int, _ value: String) throws {
            writer.startElement("c", "pt", c)
            writer.attribute("", "idx", "", String(index))
            writer.element("c", "v", c, value)
            writer.endElement()
        }

        private func numbers(_ element: String, _ values: [Double], _ count: Int) throws {
            writer.startElement("c", element, c)
            writer.startElement("c", "numLit", c)
            writer.element("c", "formatCode", c, "General")
            val("ptCount", String(count))
            for i in 0..<values.count { try point(i, num(values[i])) }
            writer.endElement()
            writer.endElement()
        }

        private func bars() throws {
            writer.startElement("c", "barChart", c)
            val("barDir", chart.kind == .bar ? "bar" : "col")
            val("grouping", chart.stacked ? "stacked" : "clustered")
            val("varyColors", "0")
            for i in 0..<chart.series.count {
                writer.startElement("c", "ser", c)
                try seriesHeader(i)
                fill(chart.seriesColor(i))
                val("invertIfNegative", "0")
                try categories()
                try numbers("val", chart.series[i].values, chart.series[i].values.count)
                writer.endElement()
            }
            val("gapWidth", "50")
            if chart.stacked { val("overlap", "100") }
            val("axId", "111111111")
            val("axId", "222222222")
            writer.endElement()
        }

        private func lines() throws {
            writer.startElement("c", "lineChart", c)
            val("grouping", "standard")
            val("varyColors", "0")
            for i in 0..<chart.series.count {
                writer.startElement("c", "ser", c)
                try seriesHeader(i)
                fill(chart.seriesColor(i), line: true)
                marker(chart.seriesColor(i), "circle")
                try categories()
                try numbers("val", chart.series[i].values, chart.series[i].values.count)
                val("smooth", "0")
                writer.endElement()
            }
            val("marker", "1")
            val("axId", "111111111")
            val("axId", "222222222")
            writer.endElement()
        }

        private func marker(_ color: Color, _ symbol: String) {
            writer.startElement("c", "marker", c)
            val("symbol", symbol)
            val("size", "6")
            fill(color)
            writer.endElement()
        }

        private func areas() throws {
            writer.startElement("c", "areaChart", c)
            val("grouping", chart.stacked ? "stacked" : "standard")
            val("varyColors", "0")
            for i in 0..<chart.series.count {
                writer.startElement("c", "ser", c)
                try seriesHeader(i)
                fill(chart.seriesColor(i))
                try categories()
                try numbers("val", chart.series[i].values, chart.series[i].values.count)
                writer.endElement()
            }
            val("axId", "111111111")
            val("axId", "222222222")
            writer.endElement()
        }

        private func pie() throws {
            writer.startElement("c", "pieChart", c)
            val("varyColors", "1")
            writer.startElement("c", "ser", c)
            try seriesHeader(0)
            for i in 0..<chart.series[0].values.count {
                writer.startElement("c", "dPt", c)
                val("idx", String(i))
                val("bubble3D", "0")
                fill(Chart.defaultPalette[i % Chart.defaultPalette.count])
                writer.endElement()
            }

            writer.startElement("c", "dLbls", c)
            for (name, value) in [
                ("showLegendKey", "0"), ("showVal", "0"), ("showCatName", "0"), ("showSerName", "0"), ("showPercent", "1"), ("showBubbleSize", "0"),
            ] { val(name, value) }
            writer.endElement()
            try categories()
            try numbers("val", chart.series[0].values.map { max(0, $0) }, chart.series[0].values.count)
            writer.endElement()
            val("firstSliceAng", "0")
            writer.endElement()
        }

        private func scatter() throws {
            writer.startElement("c", "scatterChart", c)
            val("scatterStyle", "lineMarker")
            val("varyColors", "0")
            for i in 0..<chart.series.count {
                writer.startElement("c", "ser", c)
                try seriesHeader(i)

                // Markers only: the line is switched off.
                writer.startElement("c", "spPr", c)
                writer.startElement("a", "ln", a)
                writer.attribute("", "w", "", "19050")
                empty("a", "noFill", a)
                writer.endElement()
                writer.endElement()
                marker(chart.seriesColor(i), "circle")
                try numbers("xVal", chart.series[i].xValues!, chart.series[i].xValues!.count)
                try numbers("yVal", chart.series[i].values, chart.series[i].values.count)
                val("smooth", "0")
                writer.endElement()
            }
            val("axId", "111111111")
            val("axId", "222222222")
            writer.endElement()
        }

        private func axes() throws {
            let horizontal = chart.kind == .bar
            if chart.kind == .scatter {
                try valueAxis("111111111", "222222222", "b", chart.categoryAxisTitle, nil, nil, crossesMax: false)
                try valueAxis("222222222", "111111111", "l", chart.valueAxisTitle, chart.minimum, chart.maximum, crossesMax: false)
                return
            }

            writer.startElement("c", "catAx", c)
            val("axId", "111111111")
            writer.startElement("c", "scaling", c)
            val("orientation", horizontal ? "maxMin" : "minMax")
            writer.endElement()
            val("delete", "0")
            val("axPos", horizontal ? "l" : "b")
            if let title = chart.categoryAxisTitle, !title.isEmpty { try writeTitle(title) }

            val("majorTickMark", "out")
            val("minorTickMark", "none")
            val("tickLblPos", "low")
            val("crossAx", "222222222")
            val("crosses", "autoZero")
            val("auto", "1")
            val("lblAlgn", "ctr")
            val("lblOffset", "100")
            writer.endElement()
            try valueAxis("222222222", "111111111", horizontal ? "b" : "l", chart.valueAxisTitle, chart.minimum, chart.maximum, crossesMax: horizontal)
        }

        private func valueAxis(
            _ id: String, _ cross: String, _ position: String, _ title: String?, _ minimum: Double?, _ maximum: Double?,
            crossesMax: Bool
        ) throws {
            writer.startElement("c", "valAx", c)
            val("axId", id)
            writer.startElement("c", "scaling", c)
            val("orientation", "minMax")
            if let maximum { val("max", num(maximum)) }
            if let minimum { val("min", num(minimum)) }
            writer.endElement()
            val("delete", "0")
            val("axPos", position)
            empty("c", "majorGridlines", c)
            if let title, !title.isEmpty { try writeTitle(title) }

            writer.startElement("c", "numFmt", c)
            writer.attribute("", "formatCode", "", "General")
            writer.attribute("", "sourceLinked", "", "0")
            writer.endElement()
            val("majorTickMark", "out")
            val("minorTickMark", "none")
            val("tickLblPos", "nextTo")
            val("crossAx", cross)
            val("crosses", crossesMax ? "max" : "autoZero")
            val("crossBetween", chart.kind == .scatter ? "midCat" : "between")
            writer.endElement()
        }
    }
}

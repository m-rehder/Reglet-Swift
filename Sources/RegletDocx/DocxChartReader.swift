import Foundation
import RegletCore
import RegletXml

/// Reads a DrawingML chart part (`c:chartSpace`) into a `Chart` (ADR-0025). Reads what the writer writes
/// and the common parts of what Word writes (cached or literal values); other plot kinds, combinations,
/// 3-D charts and formatting beyond series colors are reported and left out.
enum DocxChartReader {
    private static let c = DocxCharts.chartNamespace
    private static let a = DocxConstants.drawingMainNamespace

    /// - Returns: nil with a warning when the chart cannot be mapped.
    static func read(
        _ part: XmlElement, width: Length?, height: Length?, altText: String?, budget: ReaderGuard.ChartBudget,
        warnings: (String) -> Void
    ) -> Chart? {
        do {
            return try readChart(part, width: width, height: height, altText: altText, budget: budget, warnings: warnings)
        } catch {
            warnings("DOCX: a chart above the data point limit of the document is not mapped when reading.")
            return nil
        }
    }

    private static func readChart(
        _ part: XmlElement, width: Length?, height: Length?, altText: String?, budget: ReaderGuard.ChartBudget,
        warnings: (String) -> Void
    ) throws -> Chart? {
        guard let chart = part.firstElement(c, "chart"), let plotArea = chart.firstElement(c, "plotArea") else {
            warnings("DOCX: a chart without a plot area is not mapped when reading.")
            return nil
        }
        let plots = plotArea.elements.filter { $0.name.namespace == c && $0.name.localName.hasSuffix("Chart") }
        guard let plot = plots.first else {
            warnings("DOCX: a chart without a plot is not mapped when reading.")
            return nil
        }
        if plots.count > 1 { warnings("DOCX: a chart with several plot types is read with its first plot only.") }

        let kind: ChartKind
        var stacked = false
        switch plot.name.localName {
        case "barChart":
            kind = plot.firstElement(c, "barDir")?.attribute("", "val") == "bar" ? .bar : .column
            let grouping = plot.firstElement(c, "grouping")?.attribute("", "val")
            stacked = grouping == "stacked" || grouping == "percentStacked"
            if grouping == "percentStacked" { warnings("DOCX: a percent-stacked chart is read as stacked.") }
        case "lineChart": kind = .line
        case "areaChart":
            kind = .area
            let grouping = plot.firstElement(c, "grouping")?.attribute("", "val")
            stacked = grouping == "stacked" || grouping == "percentStacked"
        case "pieChart", "doughnutChart": kind = .pie
        case "scatterChart": kind = .scatter
        default:
            warnings("DOCX: the chart type 'c:\(plot.name.localName)' is not mapped when reading.")
            return nil
        }

        var series: [ChartSeries] = []
        var categories: [String]?
        for (index, ser) in plot.elements(c, "ser").enumerated() {
            let name = try points(budget, ser.firstElement(c, "tx")).first.flatMap { $0 } ?? ""
            let values = try numbers(budget, ser.firstElement(c, kind == .scatter ? "yVal" : "val"))
            if values.isEmpty { continue }
            let xValues = try kind == .scatter ? numbers(budget, ser.firstElement(c, "xVal")) : nil
            if categories == nil, kind != .scatter, let cat = ser.firstElement(c, "cat") {
                categories = try points(budget, cat).map { $0 ?? "" }
            }
            let palette = Chart.defaultPalette[index % Chart.defaultPalette.count]
            var color = seriesColor(ser, line: kind == .line)
            if color == palette { color = nil }
            guard let item = try? ChartSeries(name, values, xValues: xValues?.count == values.count ? xValues : nil, color: color) else {
                warnings("DOCX: a chart series with invalid values is not mapped when reading.")
                continue
            }
            series.append(item)
            if kind == .pie { break }
        }
        if series.isEmpty {
            warnings("DOCX: a chart without values is not mapped when reading.")
            return nil
        }

        if kind == .scatter, series.contains(where: { $0.xValues == nil }) {
            warnings("DOCX: a scatter series without x values is not mapped when reading.")
            return nil
        }

        let valueAxes = plotArea.elements(c, "valAx")
        let categoryAxis = plotArea.elements(c, "catAx").first ?? plotArea.elements(c, "dateAx").first
        var categoryTitle: String?
        var valueTitle: String?
        var valueAxis: XmlElement?
        if kind == .scatter {
            let x = valueAxes.first { $0.firstElement(c, "axPos")?.attribute("", "val") == "b" } ?? valueAxes.first
            let y = valueAxes.first { $0 !== x }
            categoryTitle = title(x)
            valueTitle = title(y)
            valueAxis = y
        } else {
            categoryTitle = title(categoryAxis)
            valueAxis = valueAxes.first
            valueTitle = title(valueAxis)
        }
        let scaling = valueAxis?.firstElement(c, "scaling")
        let minimum = scaling?.firstElement(c, "min")?.attribute("", "val").flatMap(Double.init)
        let maximum = scaling?.firstElement(c, "max")?.attribute("", "val").flatMap(Double.init)

        var legend = ChartLegendPosition.none
        if let position = chart.firstElement(c, "legend") {
            legend = ["r", "tr"].contains(position.firstElement(c, "legendPos")?.attribute("", "val") ?? "r") ? .right : .bottom
        }
        let titleDeleted = chart.firstElement(c, "autoTitleDeleted")?.attribute("", "val") == "1"
        let chartTitle = titleDeleted ? nil : title(chart)

        // The categories must cover the longest series; otherwise they are numbered.
        if let names = categories, names.count < (series.map(\.values.count).max() ?? 0) { categories = nil }
        do {
            return try Chart(
                kind, series, categories: kind == .scatter ? nil : categories, width: width, height: height,
                title: chartTitle, legend: legend, categoryAxisTitle: categoryTitle, valueAxisTitle: valueTitle,
                minimum: minimum, maximum: maximum, stacked: stacked, altText: altText == chartTitle ? nil : altText)
        } catch {
            warnings("DOCX: a chart with invalid data is not mapped when reading.")
            return nil
        }
    }

    /// The text of a `c:title` below the element (all runs, paragraphs joined by a space).
    private static func title(_ element: XmlElement?) -> String? {
        guard let title = element?.firstElement(c, "title"), let rich = title.firstElement(c, "tx")?.firstElement(c, "rich") else {
            return nil
        }
        let text = rich.elements(a, "p").map { paragraph in
            paragraph.descendants(a, "t").map(\.allText).joined()
        }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// The points of a literal or cached string/number list in index order; a gap is nil.
    private static func points(_ budget: ReaderGuard.ChartBudget, _ element: XmlElement?) throws -> [String?] {
        guard let element else { return [] }
        if let direct = element.firstElement(c, "v"), element.name.localName == "tx" { return [direct.allText] }
        let list = element.descendants().first { ["strCache", "strLit", "numCache", "numLit"].contains($0.name.localName) && $0.name.namespace == c }
        guard let list else { return [] }
        let count = list.firstElement(c, "ptCount")?.attribute("", "val").flatMap(Int.init)
        var result = [String?](repeating: nil, count: min(max(count ?? 0, 0), 100_000))
        for point in list.elements(c, "pt") {
            guard let index = point.attribute("", "idx").flatMap(Int.init), index >= 0, index < 100_000 else { continue }
            while result.count <= index { result.append(nil) }
            result[index] = point.firstElement(c, "v")?.allText
        }
        try budget.take(result.count)
        return result
    }

    private static func numbers(_ budget: ReaderGuard.ChartBudget, _ element: XmlElement?) throws -> [Double] {
        try points(budget, element).map { $0.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? 0 }
    }

    /// The solid color of a series: the line for a line chart, else the fill, else the marker fill.
    private static func seriesColor(_ series: XmlElement, line: Bool) -> Color? {
        func hex(_ properties: XmlElement?, _ line: Bool) -> Color? {
            let fillParent = line ? properties?.firstElement(a, "ln") : properties
            guard let value = fillParent?.firstElement(a, "solidFill")?.firstElement(a, "srgbClr")?.attribute("", "val") else { return nil }
            return try? Color(hex: value)
        }
        let properties = series.firstElement(c, "spPr")
        if line { return hex(properties, true) ?? hex(series.firstElement(c, "marker")?.firstElement(c, "spPr"), false) }
        return hex(properties, false) ?? hex(series.firstElement(c, "marker")?.firstElement(c, "spPr"), false)
    }
}

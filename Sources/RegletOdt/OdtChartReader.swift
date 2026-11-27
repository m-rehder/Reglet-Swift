import Foundation
import RegletCore
import RegletXml

/// Reads an ODF chart sub-document (`office:chart` with `chart:chart` and its local table) into a `Chart`
/// (ADR-0025). Values come from the local table through the cell ranges of the series; cell addresses
/// are read in the forms ODF and LibreOffice write (`local-table.$B$2:.$B$5`, `B2:B5`, `.B2:.B5`).
enum OdtChartReader {
    private static let chart = OdtCharts.chartNamespace
    private static let table = OdtNamespaces.table
    private static let office = OdtNamespaces.office
    private static let style = OdtNamespaces.style
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg
    private static let text = OdtNamespaces.text

    static func read(
        _ content: XmlElement, width: Length?, height: Length?, altText: String?, budget: ReaderGuard.ChartBudget,
        warnings: (String) -> Void
    ) -> Chart? {
        do {
            return try readChart(content, width: width, height: height, altText: altText, budget: budget, warnings: warnings)
        } catch {
            warnings("ODT: a chart above the data point limit of the document is not mapped when reading.")
            return nil
        }
    }

    private static func readChart(
        _ content: XmlElement, width: Length?, height: Length?, altText: String?, budget: ReaderGuard.ChartBudget,
        warnings: (String) -> Void
    ) throws -> Chart? {
        guard let body = content.firstElement(office, "body")?.firstElement(office, "chart"),
              let root = body.firstElement(chart, "chart"), let plot = root.firstElement(chart, "plot-area") else {
            warnings("ODT: a chart object without a plot area is not mapped when reading.")
            return nil
        }
        let styles = automaticStyles(content)
        let grid = try readTable(budget, root.descendants(table, "table").first)

        var kind: ChartKind
        switch root.attribute(chart, "class") {
        case "chart:bar":
            let vertical = (plot.attribute(chart, "style-name").flatMap { styles[$0] }?.chart ?? root.attribute(chart, "style-name").flatMap { styles[$0] }?.chart)?
                .attribute(chart, "vertical") == "true"
            kind = vertical ? .bar : .column
        case "chart:line": kind = .line
        case "chart:area": kind = .area
        case "chart:circle": kind = .pie
        case "chart:scatter": kind = .scatter
        default:
            warnings("ODT: the chart class '\(root.attribute(chart, "class") ?? "")' is not mapped when reading.")
            return nil
        }
        let chartProperties = (plot.attribute(chart, "style-name") ?? root.attribute(chart, "style-name")).flatMap { styles[$0] }?.chart
        let stacked = chartProperties?.attribute(chart, "stacked") == "true"

        var series: [ChartSeries] = []
        for (index, element) in plot.elements(chart, "series").enumerated() {
            guard let valuesRange = element.attribute(chart, "values-cell-range-address"),
                  let values = try cells(budget, grid, valuesRange)?.map({ $0.number ?? 0 }), !values.isEmpty else { continue }
            let name = try element.attribute(chart, "label-cell-address").flatMap { try cells(budget, grid, $0)?.first?.string } ?? ""
            var xValues: [Double]?
            if kind == .scatter, let domain = element.firstElement(chart, "domain")?.attribute(table, "cell-range-address"),
               let xs = try cells(budget, grid, domain)?.map({ $0.number ?? 0 }), xs.count == values.count { xValues = xs }
            if kind == .scatter, xValues == nil { continue }
            let graphic = element.attribute(chart, "style-name").flatMap { styles[$0] }?.graphic
            var color = (kind == .line ? graphic?.attribute(svg, "stroke-color") : nil) ?? graphic?.attribute(draw, "fill-color")
                ?? graphic?.attribute(svg, "stroke-color")
            if let value = color, !value.hasPrefix("#") { color = nil }
            var parsed = color.flatMap { try? Color(hex: $0) }
            if parsed == Chart.defaultPalette[index % Chart.defaultPalette.count] { parsed = nil }
            if let item = try? ChartSeries(name, values, xValues: xValues, color: parsed) { series.append(item) }
            if kind == .pie { break }
        }
        if series.isEmpty {
            warnings("ODT: a chart without values is not mapped when reading.")
            return nil
        }

        // Categories: the categories element of the x axis, else of the plot area (a pie).
        var categories: [String]?
        let xAxis = plot.elements(chart, "axis").first { $0.attribute(chart, "dimension") == "x" }
        let categoryRange = (xAxis ?? plot).firstElement(chart, "categories")?.attribute(table, "cell-range-address")
            ?? plot.firstElement(chart, "categories")?.attribute(table, "cell-range-address")
        if kind != .scatter, let range = categoryRange, let found = try cells(budget, grid, range) { categories = found.map { $0.string ?? "" } }
        if let names = categories, names.count < (series.map(\.values.count).max() ?? 0) { categories = nil }

        func title(_ element: XmlElement?) -> String? {
            let value = element?.firstElement(chart, "title")?.elements(text, "p").map(\.allText).joined(separator: " ")
            return (value ?? "").isEmpty ? nil : value
        }
        let yAxis = plot.elements(chart, "axis").first { $0.attribute(chart, "dimension") == "y" }
        let yProperties = yAxis?.attribute(chart, "style-name").flatMap { styles[$0] }?.chart
        let minimum = yProperties?.attribute(chart, "minimum").flatMap(Double.init)
        let maximum = yProperties?.attribute(chart, "maximum").flatMap(Double.init)

        var legend = ChartLegendPosition.none
        if let element = root.firstElement(chart, "legend") {
            let position = element.attribute(chart, "legend-position") ?? "end"
            legend = ["end", "right"].contains(position) ? .right : .bottom
        }
        let chartTitle = title(root)
        do {
            return try Chart(
                kind, series, categories: kind == .scatter ? nil : categories, width: width, height: height, title: chartTitle,
                legend: legend, categoryAxisTitle: title(xAxis), valueAxisTitle: title(yAxis), minimum: minimum,
                maximum: maximum, stacked: stacked, altText: altText == chartTitle ? nil : altText)
        } catch {
            warnings("ODT: a chart with invalid data is not mapped when reading.")
            return nil
        }
    }

    private struct StyleProperties {
        var chart: XmlElement?
        var graphic: XmlElement?
    }

    private static func automaticStyles(_ content: XmlElement) -> [String: StyleProperties] {
        var result: [String: StyleProperties] = [:]
        for container in content.elements(office, "automatic-styles") {
            for element in container.elements(style, "style") {
                guard let name = element.attribute(style, "name") else { continue }
                result[name] = StyleProperties(
                    chart: element.firstElement(style, "chart-properties"), graphic: element.firstElement(style, "graphic-properties"))
            }
        }
        return result
    }

    private struct Cell {
        var string: String?
        var number: Double?
    }

    /// The local table as rows of cells (repeated cells and rows expanded, bounded).
    private static func readTable(_ budget: ReaderGuard.ChartBudget, _ element: XmlElement?) throws -> [[Cell]] {
        guard let element else { return [] }
        var rows: [[Cell]] = []
        for row in element.descendants(table, "table-row") {
            var cells: [Cell] = []
            for cell in row.elements where cell.name.namespace == table && (cell.name.localName == "table-cell" || cell.name.localName == "covered-table-cell") {
                let repeats = min(max(cell.attribute(table, "number-columns-repeated").flatMap(Int.init) ?? 1, 1), 256)
                var item = Cell(string: cell.elements(text, "p").map(\.allText).joined(separator: "\n"))
                if let value = cell.attribute(office, "value").flatMap(Double.init), value.isFinite { item.number = value }
                if item.string?.isEmpty == true { item.string = nil }
                try budget.take(repeats)
                cells.append(contentsOf: Array(repeating: item, count: repeats))
            }
            let rowRepeats = min(max(row.attribute(table, "number-rows-repeated").flatMap(Int.init) ?? 1, 1), 256)
            for _ in 0..<rowRepeats where rows.count < 100_000 { rows.append(cells) }
        }
        return rows
    }

    /// "local-table.$B$2:.$B$5", "B2:B5", ".B2:.B5", "local-table.B2" → the cells in column order.
    private static func cells(_ budget: ReaderGuard.ChartBudget, _ grid: [[Cell]], _ address: String) throws -> [Cell]? {
        func parse(_ part: String) -> (column: Int, row: Int)? {
            var text = part.replacingOccurrences(of: "$", with: "")
            if let dot = text.lastIndex(of: ".") { text = String(text[text.index(after: dot)...]) }
            let letters = text.prefix { $0.isLetter }
            let digits = text.dropFirst(letters.count)
            guard !letters.isEmpty, letters.count <= 3, let row = Int(digits), row >= 1 else { return nil }
            var column = 0
            for letter in letters.uppercased().unicodeScalars { column = column * 26 + Int(letter.value) - 64 }
            return (column - 1, row - 1)
        }
        let parts = address.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let first = parse(parts[0]), let last = parts.count > 1 ? parse(parts[1]) : first else { return nil }
        var result: [Cell] = []
        for column in min(first.column, last.column)...max(first.column, last.column) {
            for row in min(first.row, last.row)...max(first.row, last.row) {
                if result.count == 100_000 { return nil }
                result.append(row < grid.count && column < grid[row].count ? grid[row][column] : Cell())
            }
        }
        try budget.take(result.count)
        return result
    }
}

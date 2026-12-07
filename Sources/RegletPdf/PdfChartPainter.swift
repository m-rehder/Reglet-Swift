import Foundation
import RegletCore

/// Draws a `Chart` as vectors (ADR-0025). The layout follows fixed rules: title on top, legend at the bottom
/// or right, a value axis with ticks from a 1-2-5 scale, light grid lines, the series in the palette. Text uses
/// the font of the document.
final class PdfChartPainter {
    private static let margin = 8.0
    private static let titleSize = 12.0
    private static let textSize = 8.0
    private static let gridColor = Color(r: 0xD9, g: 0xD9, b: 0xD9)
    private static let axisColor = Color(r: 0x80, g: 0x80, b: 0x80)
    private static let textColor = Color(r: 0x40, g: 0x40, b: 0x40)

    private let content: PdfContentWriter
    private let chart: Chart
    private let font: PdfFontHandle
    private let bold: PdfFontHandle
    private let width: Double
    private let height: Double
    private let originX: Double
    private let originY: Double
    private var reported = false
    /// What could not be drawn as asked; the caller reports it.
    private(set) var messages: [String] = []

    private init(
        _ content: PdfContentWriter, _ chart: Chart, _ font: PdfFontHandle, _ bold: PdfFontHandle,
        _ width: Double, _ height: Double, _ x: Double, _ y: Double
    ) {
        self.content = content
        self.chart = chart
        self.font = font
        self.bold = bold
        self.width = width
        self.height = height
        originX = x
        originY = y
    }

    /// Draws the chart into the frame whose bottom left corner is at x/y and returns the messages to report.
    static func paint(
        _ content: PdfContentWriter, _ chart: Chart, _ font: PdfFontHandle, _ bold: PdfFontHandle,
        _ width: Double, _ height: Double, _ x: Double, _ y: Double
    ) -> [String] {
        let painter = PdfChartPainter(content, chart, font, bold, width, height, x, y)
        painter.paint()
        return painter.messages
    }

    /// A 1-2-5 scale over the range: lowest tick, highest tick and the step between ticks.
    static func niceScale(_ low: Double, _ high: Double, targetTicks: Int = 5) -> (min: Double, max: Double, step: Double) {
        var min = low, max = high
        if max < min { swap(&min, &max) }
        if max - min < 1e-12 {
            let pad = max == 0 ? 1 : abs(max) * 0.1
            min -= pad
            max += pad
        }
        let raw = (max - min) / Double(Swift.max(1, targetTicks))
        let magnitude = pow(10, floor(log10(raw)))
        let normalized = raw / magnitude
        let step = (normalized <= 1 ? 1 : normalized <= 2 ? 2 : normalized <= 5 ? 5 : 10) * magnitude
        return (round12(floor(min / step + 1e-9) * step), round12(ceil(max / step - 1e-9) * step), step)
    }

    private static func round12(_ value: Double) -> Double { (value * 1e12).rounded(.toNearestOrEven) / 1e12 }

    private static func number(_ value: Double, _ step: Double) -> String {
        let decimals = step >= 1 ? 0 : Swift.min(Swift.max(Int(ceil(-log10(step) - 1e-9)), 0), 8)
        let rounded = (value * 1e10).rounded(.toNearestOrEven) / 1e10
        let text = String(format: "%.\(decimals)f", rounded)
        return text == "-0" ? "0" : text
    }

    private static func mix(_ color: Color, _ share: Double) -> Color {
        func channel(_ value: UInt8) -> UInt8 { UInt8(Double(value) * share + 255 * (1 - share)) }
        return Color(r: channel(color.red), g: channel(color.green), b: channel(color.blue))
    }

    // Top-down coordinates (y from the top edge) to PDF coordinates.
    private func X(_ x: Double) -> Double { originX + x }
    private func Y(_ y: Double) -> Double { originY + height - y }

    private func safe(_ text: String) -> String {
        if font.canEncode(text) { return text }
        if !reported {
            messages.append("PDF: a chart text has characters the font cannot show; they are replaced by a question mark.")
            reported = true
        }
        return String(text.map { font.canEncode(String($0)) ? $0 : "?" })
    }

    private func textWidth(_ text: String, _ size: Double, bold useBold: Bool = false) -> Double {
        (useBold ? bold : font).measure(safe(text), size)
    }

    /// Draws text with its baseline at y (top-down); align 0 left, 0.5 centered, 1 right of x.
    private func text(_ value: String, _ size: Double, _ color: Color, _ x: Double, _ y: Double, align: Double = 0, bold useBold: Bool = false) {
        let shown = safe(value)
        if shown.isEmpty { return }
        let chosen = useBold ? bold : font
        PdfPageRenderer.writeLineTo(content, chosen, shown, size, color, X(x - align * chosen.measure(shown, size)), Y(y))
    }

    private func shorten(_ value: String, _ available: Double, _ size: Double) -> String {
        if textWidth(value, size) <= available { return value }
        // Binary search for the longest prefix that fits: trying every length measured a 5,000-character label
        // millions of times, on every page that repeats the chart.
        let characters = Array(value)
        var (fits, tooLong) = (0, characters.count)
        while tooLong - fits > 1 {
            let length = (fits + tooLong) / 2
            if textWidth(String(characters[..<length]) + "…", size) <= available {
                fits = length
            } else {
                tooLong = length
            }
        }
        return fits == 0 ? "" : String(characters[..<fits]) + "…"
    }

    private func paint() {
        content.saveState()
        content.fillRectangle(originX, originY, width, height, .white)

        var top = Self.margin
        if let title = chart.title, !title.isEmpty {
            text(title, Self.titleSize, .black, width / 2, top + font.metrics.ascentEm * Self.titleSize, align: 0.5, bold: true)
            top += font.metrics.lineHeightEm * Self.titleSize + 6
        }

        let legend = legendItems()
        var bottom = height - Self.margin
        var right = width - Self.margin
        if !legend.isEmpty && chart.legend == .bottom {
            bottom -= drawBottomLegend(legend, bottom)
        } else if !legend.isEmpty && chart.legend == .right {
            right -= drawRightLegend(legend, top, bottom, right)
        }

        if chart.kind == .pie {
            drawPie(top, bottom, Self.margin, right)
        } else {
            drawAxesChart(top, bottom, Self.margin, right)
        }
        content.restoreState()
    }

    private func legendItems() -> [(name: String, color: Color)] {
        var items: [(String, Color)] = []
        if chart.legend == .none { return items }
        if chart.kind == .pie {
            for i in 0..<chart.series[0].values.count {
                let name = chart.categories.map { $0[i] } ?? String(i + 1)
                items.append((name, Chart.defaultPalette[i % Chart.defaultPalette.count]))
            }
            return items
        }
        if chart.series.count == 1 && chart.series[0].name.isEmpty { return items }
        for i in 0..<chart.series.count { items.append((chart.series[i].name, chart.seriesColor(i))) }
        return items
    }

    private func drawBottomLegend(_ items: [(name: String, color: Color)], _ bottom: Double) -> Double {
        let swatch = 8.0
        let gap = 14.0
        var rows: [[(name: String, color: Color, width: Double)]] = [[]]
        var rowWidth = 0.0
        for (name, color) in items {
            let itemWidth = swatch + 4 + textWidth(name, Self.textSize)
            if !rows[rows.count - 1].isEmpty && rowWidth + gap + itemWidth > width - 2 * Self.margin {
                rows.append([])
                rowWidth = 0
            }
            rowWidth += (rows[rows.count - 1].isEmpty ? 0 : gap) + itemWidth
            rows[rows.count - 1].append((name, color, itemWidth))
        }

        let lineHeight = 13.0
        let total = Double(rows.count) * lineHeight + 4
        var y = bottom - total + 4
        for row in rows {
            var x = (width - (row.reduce(0) { $0 + $1.width } + gap * Double(row.count - 1))) / 2
            for (name, color, itemWidth) in row {
                content.fillRectangle(X(x), Y(y + lineHeight / 2 + swatch / 2 - 1), swatch, swatch, color)
                text(name, Self.textSize, Self.textColor, x + swatch + 4, y + lineHeight / 2 + Self.textSize * 0.35)
                x += itemWidth + gap
            }
            y += lineHeight
        }
        return total
    }

    private func drawRightLegend(_ items: [(name: String, color: Color)], _ top: Double, _ bottom: Double, _ right: Double) -> Double {
        let swatch = 8.0
        let widest = items.map { textWidth($0.name, Self.textSize) }.max()!
        let legendWidth = swatch + 4 + widest + 8
        let x = right - legendWidth + 8
        let total = Double(items.count) * 13.0
        var y = top + max(0, (bottom - top - total) / 2)
        for (name, color) in items {
            content.fillRectangle(X(x), Y(y + 6.5 + swatch / 2 - 1), swatch, swatch, color)
            text(name, Self.textSize, Self.textColor, x + swatch + 4, y + 6.5 + Self.textSize * 0.35)
            y += 13
        }
        return legendWidth
    }

    private func valueScale() -> (min: Double, max: Double, step: Double) {
        var low: Double, high: Double
        if chart.kind == .scatter {
            low = chart.series.map { $0.values.min()! }.min()!
            high = chart.series.map { $0.values.max()! }.max()!
        } else if chart.stacked && (chart.kind == .column || chart.kind == .bar || chart.kind == .area) {
            let count = chart.series.map(\.values.count).max()!
            low = 0
            high = 0
            for i in 0..<count {
                var positive = 0.0, negative = 0.0
                for series in chart.series where i < series.values.count {
                    if series.values[i] > 0 { positive += series.values[i] }
                    if series.values[i] < 0 { negative += series.values[i] }
                }
                high = max(high, positive)
                low = min(low, negative)
            }
        } else {
            low = chart.series.map { $0.values.min()! }.min()!
            high = chart.series.map { $0.values.max()! }.max()!
        }

        if chart.kind == .column || chart.kind == .bar || chart.kind == .area {
            low = min(low, 0)
            high = max(high, 0)
        }

        let scale = Self.niceScale(chart.minimum ?? low, chart.maximum ?? high)
        if chart.minimum != nil || chart.maximum != nil {
            let minimum = chart.minimum ?? scale.min
            var maximum = chart.maximum ?? scale.max
            if maximum <= minimum { maximum = minimum + scale.step }
            return (minimum, maximum, scale.step)
        }
        return scale
    }

    private func drawAxesChart(_ top: Double, _ bottom: Double, _ left: Double, _ right: Double) {
        let horizontal = chart.kind == .bar
        let scatter = chart.kind == .scatter
        let (minimum, maximum, step) = valueScale()
        var ticks: [Double] = []
        var tick = minimum
        while tick <= maximum + step * 1e-6 {
            ticks.append(tick)
            tick = Self.round12(tick + step)
        }

        // The x scale of a scatter is a value scale as well.
        let xScale = scatter
            ? Self.niceScale(chart.series.map { $0.xValues!.min()! }.min()!, chart.series.map { $0.xValues!.max()! }.max()!)
            : (min: 0.0, max: 0.0, step: 1.0)
        var xTicks: [Double] = []
        if scatter {
            var xTick = xScale.min
            while xTick <= xScale.max + xScale.step * 1e-6 {
                xTicks.append(xTick)
                xTick = Self.round12(xTick + xScale.step)
            }
        }

        let categories = scatter ? 0 : max(chart.series.map(\.values.count).max()!, 1)
        let categoryLabels: [String] = scatter ? [] : (0..<categories).map { i in
            if let names = chart.categories, i < names.count { return names[i] }
            return String(i + 1)
        }

        // Room for the axis labels and titles.
        let valueLabelWidth = ticks.map { textWidth(Self.number($0, step), Self.textSize) }.max()!
        let categoryLabelWidth = horizontal ? categoryLabels.map { textWidth($0, Self.textSize) }.max()! : 0
        let sideTitle = horizontal ? chart.categoryAxisTitle : chart.valueAxisTitle
        let bottomTitle = horizontal ? chart.valueAxisTitle : chart.categoryAxisTitle
        let leftSpace = left + (horizontal ? categoryLabelWidth + 6 : valueLabelWidth + 6)
            + ((sideTitle ?? "").isEmpty ? 0 : Self.textSize + 6)
        let bottomSpace = (Self.textSize + 6) + ((bottomTitle ?? "").isEmpty ? 0 : Self.textSize + 6)
        let plotLeft = leftSpace
        let plotRight = right - 6
        let plotTop = top + 4
        let plotBottom = bottom - bottomSpace
        if plotRight - plotLeft < 20 || plotBottom - plotTop < 20 { return }

        func valueToPosition(_ value: Double) -> Double {
            horizontal
                ? plotLeft + (value - minimum) / (maximum - minimum) * (plotRight - plotLeft)
                : plotBottom - (value - minimum) / (maximum - minimum) * (plotBottom - plotTop)
        }
        func xToPosition(_ value: Double) -> Double {
            plotLeft + (value - xScale.min) / (xScale.max - xScale.min) * (plotRight - plotLeft)
        }

        // Grid lines and value axis labels.
        for tick in ticks {
            let position = valueToPosition(tick)
            if horizontal {
                line(position, plotTop, position, plotBottom, Self.gridColor, 0.5)
                text(Self.number(tick, step), Self.textSize, Self.textColor, position, plotBottom + 4 + Self.textSize, align: 0.5)
            } else {
                line(plotLeft, position, plotRight, position, Self.gridColor, 0.5)
                text(Self.number(tick, step), Self.textSize, Self.textColor, plotLeft - 4, position + Self.textSize * 0.35, align: 1)
            }
        }

        if scatter {
            for tick in xTicks {
                let position = xToPosition(tick)
                line(position, plotTop, position, plotBottom, Self.gridColor, 0.5)
                text(Self.number(tick, xScale.step), Self.textSize, Self.textColor, position, plotBottom + 4 + Self.textSize, align: 0.5)
            }
        }

        // Bars and areas are cut at the axis range; lines and markers are only when the range is fixed
        // (a marker on the axis would otherwise be cut in half).
        content.saveState()
        if chart.kind == .column || chart.kind == .bar || chart.kind == .area || chart.minimum != nil || chart.maximum != nil {
            content.rectangle(X(plotLeft), Y(plotBottom), plotRight - plotLeft, plotBottom - plotTop)
            content.clip()
        }

        let span = horizontal ? plotBottom - plotTop : plotRight - plotLeft
        let band = span / Double(max(1, categories))
        let baseline = min(max(0, minimum), maximum)
        switch chart.kind {
        case .column, .bar:
            drawBars(horizontal, categories, band, plotLeft, plotTop, plotBottom, valueToPosition, baseline)
        case .line, .area:
            drawLines(chart.kind == .area, categories, band, plotLeft, plotBottom, valueToPosition, baseline)
        case .scatter:
            for s in 0..<chart.series.count {
                let series = chart.series[s]
                for i in 0..<series.values.count {
                    marker(xToPosition(series.xValues![i]), valueToPosition(series.values[i]), 3.5, chart.seriesColor(s))
                }
            }
        case .pie:
            break
        }
        content.restoreState()

        // Axes on top of the data and the category labels.
        let zero = valueToPosition(baseline)
        if horizontal {
            line(zero, plotTop, zero, plotBottom, Self.axisColor, 1)
            line(plotLeft, plotBottom, plotRight, plotBottom, Self.axisColor, 1)
        } else {
            line(plotLeft, plotTop, plotLeft, plotBottom, Self.axisColor, 1)
            line(plotLeft, scatter ? plotBottom : zero, plotRight, scatter ? plotBottom : zero, Self.axisColor, 1)
        }

        if !scatter {
            for i in 0..<categories {
                if horizontal {
                    let label = shorten(categoryLabels[i], categoryLabelWidth + 2, Self.textSize)
                    text(label, Self.textSize, Self.textColor, plotLeft - 4, plotTop + (Double(i) + 0.5) * band + Self.textSize * 0.35, align: 1)
                } else {
                    let label = shorten(categoryLabels[i], band - 2, Self.textSize)
                    text(label, Self.textSize, Self.textColor, plotLeft + (Double(i) + 0.5) * band, plotBottom + 4 + Self.textSize, align: 0.5)
                }
            }
        }

        drawAxisTitles(plotLeft, plotRight, plotTop, plotBottom, horizontal)
    }

    private func drawAxisTitles(_ plotLeft: Double, _ plotRight: Double, _ plotTop: Double, _ plotBottom: Double, _ horizontal: Bool) {
        let bottomTitle = horizontal ? chart.valueAxisTitle : chart.categoryAxisTitle
        let leftTitle = horizontal ? chart.categoryAxisTitle : chart.valueAxisTitle
        if let bottomTitle, !bottomTitle.isEmpty {
            text(bottomTitle, Self.textSize, .black, (plotLeft + plotRight) / 2, plotBottom + 4 + 2 * Self.textSize + 6, align: 0.5, bold: true)
        }

        if let leftTitle, !leftTitle.isEmpty {
            // Rotated a quarter turn counter-clockwise, centered on the plot height.
            content.saveState()
            let shown = safe(leftTitle)
            let titleWidth = bold.measure(shown, Self.textSize)
            content.concatMatrix(0, 1, -1, 0, X(Self.margin + Self.textSize), Y((plotTop + plotBottom) / 2 + titleWidth / 2))
            PdfPageRenderer.writeLineTo(content, bold, shown, Self.textSize, .black, 0, 0)
            content.restoreState()
        }
    }

    private func drawBars(
        _ horizontal: Bool, _ categories: Int, _ band: Double, _ plotLeft: Double, _ plotTop: Double, _ plotBottom: Double,
        _ position: (Double) -> Double, _ baseline: Double
    ) {
        let seriesCount = chart.series.count
        let groupShare = band * 0.8
        let barSize = chart.stacked ? groupShare : groupShare / Double(seriesCount)
        for i in 0..<categories {
            var positive = 0.0
            var negative = 0.0
            for s in 0..<seriesCount {
                let values = chart.series[s].values
                if i >= values.count { continue }

                var from = baseline, to = values[i]
                if chart.stacked {
                    from = to >= 0 ? positive : negative
                    to += from
                    if values[i] >= 0 { positive = to } else { negative = to }
                }

                let offset = (chart.stacked ? 0 : Double(s) * barSize) + (band - groupShare) / 2
                let (a, b) = (position(from), position(to))
                let color = chart.seriesColor(s)
                if horizontal {
                    let y = plotTop + Double(i) * band + offset
                    content.fillRectangle(X(min(a, b)), Y(y + barSize), abs(b - a), barSize, color)
                } else {
                    let x = plotLeft + Double(i) * band + offset
                    content.fillRectangle(X(x), Y(max(a, b)), barSize, abs(b - a), color)
                }
            }
        }
    }

    private func drawLines(
        _ area: Bool, _ categories: Int, _ band: Double, _ plotLeft: Double, _ plotBottom: Double,
        _ position: (Double) -> Double, _ baseline: Double
    ) {
        var cumulative = [Double](repeating: 0, count: categories)
        var rendered: [(index: Int, top: [(x: Double, y: Double)], low: [(x: Double, y: Double)])] = []
        for s in 0..<chart.series.count {
            let values = chart.series[s].values
            var top: [(Double, Double)] = []
            var low: [(Double, Double)] = []
            for i in 0..<min(values.count, categories) {
                let before = area && chart.stacked ? cumulative[i] : baseline
                let after = area && chart.stacked ? cumulative[i] + values[i] : values[i]
                cumulative[i] = area && chart.stacked ? after : 0
                let x = plotLeft + (Double(i) + 0.5) * band
                top.append((x, position(after)))
                low.append((x, position(before)))
            }
            rendered.append((s, top, low))
        }

        // A stacked area is drawn from the last series to the first so the lower ones stay visible.
        for (s, top, low) in area && chart.stacked ? rendered.reversed() : rendered {
            if top.isEmpty { continue }
            let color = chart.seriesColor(s)
            if area {
                content.saveState().setFillColor(Self.mix(color, 0.55))
                content.moveTo(X(top[0].x), Y(low[0].y))
                for (x, y) in top { content.lineTo(X(x), Y(y)) }
                for i in stride(from: low.count - 1, through: 0, by: -1) { content.lineTo(X(low[i].x), Y(low[i].y)) }
                content.closePath().fill().restoreState()
            }

            content.saveState().setStrokeColor(color).setLineWidth(2)
            content.moveTo(X(top[0].x), Y(top[0].y))
            for (x, y) in top.dropFirst() { content.lineTo(X(x), Y(y)) }
            content.stroke().restoreState()
            if !area {
                for (x, y) in top { marker(x, y, 3, color) }
            }
        }
    }

    private func marker(_ x: Double, _ y: Double, _ radius: Double, _ color: Color) {
        content.saveState().setFillColor(color)
        PdfFormWriter.circle(content, X(x), Y(y), radius)
        content.fill().restoreState()
    }

    private func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ color: Color, _ lineWidth: Double) {
        content.saveState().setStrokeColor(color).setLineWidth(lineWidth)
        content.moveTo(X(x1), Y(y1)).lineTo(X(x2), Y(y2)).stroke().restoreState()
    }

    private func drawPie(_ top: Double, _ bottom: Double, _ left: Double, _ right: Double) {
        let values = chart.series[0].values
        if values.contains(where: { $0 < 0 }) {
            messages.append("PDF: a negative value of a pie is drawn as zero.")
        }

        let slices = values.map { max(0, $0) }
        let total = slices.reduce(0, +)
        let radius = min(right - left, bottom - top) / 2 - 6
        if total <= 0 || radius < 10 { return }

        let (cx, cy) = ((left + right) / 2, (top + bottom) / 2)
        var start = Double.pi / 2
        for i in 0..<slices.count {
            let sweep = slices[i] / total * 2 * Double.pi
            if sweep <= 0 { continue }

            let color = Chart.defaultPalette[i % Chart.defaultPalette.count]
            content.saveState().setFillColor(color).setStrokeColor(.white).setLineWidth(1)
            if slices.filter({ $0 > 0 }).count == 1 {
                PdfFormWriter.circle(content, X(cx), Y(cy), radius)
            } else {
                content.moveTo(X(cx), Y(cy))
                arc(cx, cy, radius, start, -sweep)
                content.closePath()
            }

            content.fillAndStroke().restoreState()
            if sweep / (2 * Double.pi) >= 0.05 {
                let middle = start - sweep / 2
                let luminance = (0.299 * Double(color.red) + 0.587 * Double(color.green) + 0.114 * Double(color.blue)) / 255
                let percent = Int((sweep / (2 * Double.pi) * 100).rounded(.toNearestOrAwayFromZero))
                text("\(percent)%", Self.textSize + 1, luminance > 0.6 ? .black : .white,
                     cx + cos(middle) * radius * 0.62, cy - sin(middle) * radius * 0.62 + Self.textSize * 0.35, align: 0.5, bold: true)
            }
            start -= sweep
        }
    }

    // An arc from the angle by the sweep (radians, mathematical direction; negative = clockwise) as Bézier segments.
    private func arc(_ cx: Double, _ cy: Double, _ radius: Double, _ start: Double, _ sweep: Double) {
        let segments = max(1, Int(ceil(abs(sweep) / (Double.pi / 2))))
        let each = sweep / Double(segments)
        let k = 4.0 / 3 * tan(each / 4)
        var angle = start
        content.lineTo(X(cx + radius * cos(angle)), Y(cy - radius * sin(angle)))
        for _ in 0..<segments {
            let next = angle + each
            let x1 = cos(angle) - k * sin(angle), y1 = sin(angle) + k * cos(angle)
            let x2 = cos(next) + k * sin(next), y2 = sin(next) - k * cos(next)
            content.curveTo(
                X(cx + radius * x1), Y(cy - radius * y1), X(cx + radius * x2), Y(cy - radius * y2),
                X(cx + radius * cos(next)), Y(cy - radius * sin(next)))
            angle = next
        }
    }
}

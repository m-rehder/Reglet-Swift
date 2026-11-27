import Foundation

/// The kind of a `Chart` (ADR-0025).
public enum ChartKind: Int, Sendable {
    /// Vertical bars, grouped by category.
    case column
    /// Horizontal bars, grouped by category.
    case bar
    /// Lines with markers through the values of each series.
    case line
    /// Filled areas below the values of each series.
    case area
    /// A pie of the values of the single series.
    case pie
    /// Points at (x, y) pairs; every series needs x values.
    case scatter
}

/// Where the legend of a chart stands.
public enum ChartLegendPosition: Int, Sendable {
    case none
    /// Below the plot area.
    case bottom
    /// Right of the plot area.
    case right
}

/// One data series of a `Chart`.
public final class ChartSeries {
    /// The name shown in the legend.
    public let name: String
    /// The values (the y values of a scatter).
    public let values: [Double]
    /// The x values of a scatter; nil otherwise.
    public let xValues: [Double]?
    /// The color of the series; the palette color when nil.
    public let color: Color?

    /// Creates a series.
    /// - Parameters:
    ///   - name: The name shown in the legend; may be empty.
    ///   - values: The values; at least one, all finite.
    ///   - xValues: The x values of a scatter, as many as `values`; nil for another kind.
    /// - Throws: `RegletError.invalidArgument` if there are no values, a value is not finite or the
    ///   x values do not match.
    public init(_ name: String, _ values: [Double], xValues: [Double]? = nil, color: Color? = nil) throws {
        guard !values.isEmpty, values.allSatisfy(\.isFinite) else {
            throw RegletError.invalidArgument("A series needs at least one value and every value must be finite.")
        }
        if let xValues, xValues.count != values.count || !xValues.allSatisfy(\.isFinite) {
            throw RegletError.invalidArgument("The x values must be finite and as many as the values.")
        }
        self.name = name
        self.values = values
        self.xValues = xValues
        self.color = color
    }
}

/// A chart (ADR-0025), inline in the text flow like a shape. The PDF writer draws it, DOCX and ODT carry
/// it as a native chart object.
public final class Chart: Block {
    /// The palette used when a series has no color (readable for color-blind viewers).
    public static let defaultPalette: [Color] = [
        Color(r: 0x00, g: 0x72, b: 0xB2), Color(r: 0xE6, g: 0x9F, b: 0x00), Color(r: 0x00, g: 0x9E, b: 0x73),
        Color(r: 0xCC, g: 0x79, b: 0xA7), Color(r: 0x56, g: 0xB4, b: 0xE9), Color(r: 0xD5, g: 0x5E, b: 0x00),
        Color(r: 0xF0, g: 0xE4, b: 0x42), Color(r: 0x99, g: 0x99, b: 0x99),
    ]

    public let kind: ChartKind
    public let series: [ChartSeries]
    /// The category labels; nil for numbers.
    public let categories: [String]?
    public let width: Length
    public let height: Length
    /// The title above the chart.
    public let title: String?
    /// Where the legend stands; at the bottom by default (a single series without a name shows none).
    public let legend: ChartLegendPosition
    /// The title of the category axis (the x axis of a scatter).
    public let categoryAxisTitle: String?
    /// The title of the value axis.
    public let valueAxisTitle: String?
    /// The lowest value of the value axis; computed from the data when nil.
    public let minimum: Double?
    /// The highest value of the value axis; computed from the data when nil.
    public let maximum: Double?
    /// Whether the series of a column, bar or area chart are stacked.
    public let stacked: Bool
    /// The description for screen readers.
    public let altText: String?

    /// Creates a chart.
    /// - Parameters:
    ///   - series: The series; at least one (exactly one for a pie).
    ///   - categories: The category labels (the pie slices); nil numbers them 1, 2, 3 ...; ignored by a scatter.
    ///   - width: The width; 400 pt when nil.
    ///   - height: The height; 250 pt when nil.
    /// - Throws: `RegletError.invalidArgument` if there is no series, a pie has several, a scatter
    ///   series lacks x values or another kind has them, the categories are fewer than the longest series,
    ///   a size is not positive or a limit is not finite.
    public init(
        _ kind: ChartKind, _ series: [ChartSeries], categories: [String]? = nil, width: Length? = nil, height: Length? = nil,
        title: String? = nil, legend: ChartLegendPosition = .bottom, categoryAxisTitle: String? = nil,
        valueAxisTitle: String? = nil, minimum: Double? = nil, maximum: Double? = nil, stacked: Bool = false,
        altText: String? = nil
    ) throws {
        guard !series.isEmpty else { throw RegletError.invalidArgument("A chart needs at least one series.") }
        guard kind != .pie || series.count == 1 else {
            throw RegletError.invalidArgument("A pie shows exactly one series.")
        }
        guard series.allSatisfy({ ($0.xValues != nil) == (kind == .scatter) }) else {
            throw RegletError.invalidArgument("Only a scatter has x values, and every series of a scatter needs them.")
        }
        let width = try width ?? Length(points: 400)
        let height = try height ?? Length(points: 250)
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("A chart needs a positive size.")
        }
        if let categories, categories.count < series.map(\.values.count).max()!, kind != .scatter {
            throw RegletError.invalidArgument("There must be a category label for every value.")
        }
        if let minimum, !minimum.isFinite { throw RegletError.invalidArgument("The minimum must be finite.") }
        if let maximum, !maximum.isFinite { throw RegletError.invalidArgument("The maximum must be finite.") }
        self.kind = kind
        self.series = series
        self.categories = categories
        self.width = width
        self.height = height
        self.title = title
        self.legend = legend
        self.categoryAxisTitle = categoryAxisTitle
        self.valueAxisTitle = valueAxisTitle
        self.minimum = minimum
        self.maximum = maximum
        self.stacked = stacked
        self.altText = altText
        super.init()
    }

    /// The color of a series: its own, else the palette color of its index.
    public func seriesColor(_ index: Int) -> Color {
        series[index].color ?? Self.defaultPalette[index % Self.defaultPalette.count]
    }
}

extension Chart {
    /// A number as the .NET round-trip format ("R", invariant culture) writes it: no ".0" for whole values.
    package static func invariantNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return "\(value)".replacingOccurrences(of: "e", with: "E")
    }
}

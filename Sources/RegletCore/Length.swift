/// Unit for specifying a length.
public enum LengthUnit: Int, CaseIterable, Sendable {
    /// Points (1/72 inch), the canonical unit.
    case points = 0
    /// Millimeters.
    case millimeters = 1
    /// Centimeters.
    case centimeters = 2
    /// Inches.
    case inches = 3
}

/// A canonical length value. Stored internally in points; other units are
/// converted with low loss (1 inch = 72 points). Negative values are allowed
/// (e.g. for indents); non-finite values are rejected.
public struct Length: Hashable, Sendable, CustomStringConvertible {
    private static let pointsPerInch = 72.0
    private static let pointsPerMillimeter = pointsPerInch / 25.4
    private static let pointsPerCentimeter = pointsPerMillimeter * 10.0

    /// Value in points (1/72 inch).
    public let points: Double

    /// Creates a length from a point value.
    /// - Throws: `RegletError.invalidArgument` if the value is not finite.
    public init(points: Double) throws {
        guard points.isFinite else {
            throw RegletError.invalidArgument("Length must be a finite value.")
        }
        self.points = points
    }

    /// Length of zero points.
    public static let zero = try! Length(points: 0.0)

    /// Creates a length from a value the caller has already proven finite.
    /// Mirrors the .NET `Length.FromPoints` (which does not validate), used by
    /// the writers for derived values such as sums and differences.
    package static func unchecked(_ points: Double) -> Length {
        precondition(points.isFinite, "Length must be finite.")
        return Length(pointsChecked: points)
    }

    /// Non-throwing initializer used by `unchecked` and other proven-finite
    /// call sites.
    private init(pointsChecked points: Double) {
        self.points = points
    }

    /// Creates a length from millimeters.
    public init(millimeters: Double) throws {
        try self.init(points: millimeters * Length.pointsPerMillimeter)
    }

    /// Creates a length from centimeters.
    public init(centimeters: Double) throws {
        try self.init(points: centimeters * Length.pointsPerCentimeter)
    }

    /// Creates a length from inches.
    public init(inches: Double) throws {
        try self.init(points: inches * Length.pointsPerInch)
    }

    /// Creates a length from value and unit.
    public init(value: Double, unit: LengthUnit) throws {
        switch unit {
        case .points: try self.init(points: value)
        case .millimeters: try self.init(millimeters: value)
        case .centimeters: try self.init(centimeters: value)
        case .inches: try self.init(inches: value)
        }
    }

    /// Converts the length into the specified unit.
    public func to(_ unit: LengthUnit) -> Double {
        switch unit {
        case .points: return points
        case .millimeters: return points / Length.pointsPerMillimeter
        case .centimeters: return points / Length.pointsPerCentimeter
        case .inches: return points / Length.pointsPerInch
        }
    }

    public var description: String {
        var text = String(format: "%.3f", points)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text + "pt"
    }
}
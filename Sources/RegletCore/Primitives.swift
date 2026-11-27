/// Line spacing of a paragraph: a multiple or a fixed minimum/exact line height.
public struct LineSpacing: Hashable, Sendable {
    /// Rule of the line spacing.
    public let rule: LineSpacingRule
    /// Multiple (only for `LineSpacingRule.multiple`).
    public let factor: Double
    /// Height (only for `LineSpacingRule.atLeast` or `LineSpacingRule.exactly`).
    public let height: Length

    init(rule: LineSpacingRule, factor: Double, height: Length) {
        self.rule = rule
        self.factor = factor
        self.height = height
    }

    /// Creates a line spacing as a multiple of a single line.
    /// - Throws: if the multiple is not positive or finite.
    public static func multiple(_ factor: Double) throws -> LineSpacing {
        guard factor.isFinite, factor > 0 else {
            throw RegletError.invalidArgument("Multiple must be positive and finite.")
        }
        return LineSpacing(rule: .multiple, factor: factor, height: .zero)
    }

    /// Creates a line spacing with a minimum height.
    /// - Throws: if the height is not positive.
    public static func atLeast(_ height: Length) throws -> LineSpacing {
        guard height.points > 0 else {
            throw RegletError.invalidArgument("Height must be positive.")
        }
        return LineSpacing(rule: .atLeast, factor: 1, height: height)
    }

    /// Creates a fixed line spacing.
    /// - Throws: if the height is not positive.
    public static func exactly(_ height: Length) throws -> LineSpacing {
        guard height.points > 0 else {
            throw RegletError.invalidArgument("Height must be positive.")
        }
        return LineSpacing(rule: .exactly, factor: 1, height: height)
    }
}

/// Alignment of a tab stop.
public struct TabStop: Hashable, Sendable {
    /// Position from the left edge.
    public let position: Length
    /// Alignment.
    public let alignment: TabStopAlignment
    /// Leader.
    public let leader: TabStopLeader

    /// Creates a tab stop.
    /// - Throws: if the position or the alignment/leader is invalid.
    public init(
        position: Length,
        alignment: TabStopAlignment = .left,
        leader: TabStopLeader = .none
    ) throws {
        guard position.points >= 0 else {
            throw RegletError.invalidArgument("Tab stop position must not be negative.")
        }
        self.position = position
        self.alignment = alignment
        self.leader = leader
    }
}

/// A border (line style, width, color).
public struct ParagraphBorder: Hashable, Sendable {
    /// Line style.
    public let style: BorderStyle
    /// Line width.
    public let width: Length
    /// Line color.
    public let color: Color

    /// No border; on a `TableBlock` it removes the default grid. Write it out as `ParagraphBorder.none` where a
    /// `ParagraphBorder?` is expected: a bare `.none` there is `Optional.none`, that is nil.
    public static let none = try! ParagraphBorder(style: .none)

    /// Creates a border with style, width and color.
    /// - Throws: if the width is not positive.
    public init(
        style: BorderStyle = .single,
        width: Length? = nil,
        color: Color? = nil
    ) throws {
        guard let width else {
            self.style = style
            self.width = try Length(points: 0.5)
            self.color = color ?? .black
            return
        }
        guard width.points > 0 else {
            throw RegletError.invalidArgument("Border width must be positive.")
        }
        self.style = style
        self.width = width
        self.color = color ?? .black
    }
}

/// Borders of a paragraph (per side optional).
public struct ParagraphBorders: Hashable, Sendable {
    /// Top border.
    public let top: ParagraphBorder?
    /// Right border.
    public let right: ParagraphBorder?
    /// Bottom border.
    public let bottom: ParagraphBorder?
    /// Left border.
    public let left: ParagraphBorder?

    public init(
        top: ParagraphBorder? = nil,
        right: ParagraphBorder? = nil,
        bottom: ParagraphBorder? = nil,
        left: ParagraphBorder? = nil
    ) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    /// Creates borders on all four sides.
    /// No borders on any side: an explicit state that clears inherited borders (ADR-0016).
    public static let none = ParagraphBorders()

    public static func all(_ border: ParagraphBorder) -> ParagraphBorders {
        ParagraphBorders(top: border, right: border, bottom: border, left: border)
    }
}

/// Cropping of an image: the fraction cut off on each side (0 to 0.5 of the
/// image size).
public struct ImageCrop: Hashable, Sendable {
    public let left: Double
    public let top: Double
    public let right: Double
    public let bottom: Double

    /// Creates a crop from the fractions cut off on each side.
    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    /// No cropping.
    public static let none = ImageCrop(left: 0, top: 0, right: 0, bottom: 0)

    /// Whether nothing is cropped.
    public var isEmpty: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
}

import Foundation

/// The kind of a `DrawingShape` (ADR-0022).
public enum ShapeKind: Int, Sendable {
    /// A straight line from the top left to the bottom right corner of the bounding box.
    case line
    /// A rectangle.
    case rectangle
    /// A rectangle with rounded corners.
    case roundRectangle
    /// An ellipse (a circle for equal width and height).
    case ellipse
    /// A free path of `ShapePathStep`s.
    case freeform
    /// A rectangle that holds paragraphs.
    case textBox
}

/// The dash pattern of the outline of a shape.
public enum ShapeDash: Int, Sendable {
    case solid, dash, dot
}

/// The command of a `ShapePathStep`.
public enum ShapePathCommand: Int, Sendable {
    /// Starts a new sub path at the point.
    case moveTo
    /// A straight line to the point.
    case lineTo
    /// A cubic Bézier curve to the point with two control points.
    case cubicTo
    /// Closes the current sub path; the points are ignored.
    case close
}

/// One step of the path of a freeform. Coordinates are measured from the top left corner of the
/// bounding box of the shape.
public struct ShapePathStep: Sendable {
    public let command: ShapePathCommand
    public let x: Length
    public let y: Length
    /// The first control point (`cubicTo`).
    public let x1: Length
    public let y1: Length
    /// The second control point (`cubicTo`).
    public let x2: Length
    public let y2: Length

    public init(
        _ command: ShapePathCommand, x: Length, y: Length,
        x1: Length = .zero, y1: Length = .zero, x2: Length = .zero, y2: Length = .zero
    ) {
        self.command = command
        self.x = x
        self.y = y
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }
}

/// A vector shape or a text box (ADR-0022), inline or anchored like an `ImageBlock`. In version 1
/// the fill is a solid color, a text box holds paragraphs, headings and form fields.
public final class DrawingShape: Block {
    public let kind: ShapeKind
    /// The width of the bounding box.
    public let width: Length
    /// The height of the bounding box.
    public let height: Length
    /// The paragraphs of a text box; nil for another kind.
    public let content: [Block]?
    /// The path of a freeform; nil for another kind.
    public let path: [ShapePathStep]?
    /// The fill color; nil means no fill.
    public let fill: Color?
    /// The outline color; nil means no outline.
    public let outline: Color?
    /// The outline width (default one point).
    public let outlineWidth: Length
    /// The dash pattern of the outline.
    public let dash: ShapeDash
    /// Rotation in degrees, clockwise.
    public let rotation: Double
    /// Wrapping of the text; `.none` is inline.
    public let wrap: ImageWrap
    /// Horizontal offset of an anchored shape; nil means 0.
    public let offsetX: Length?
    /// Vertical offset of an anchored shape; nil means 0.
    public let offsetY: Length?
    /// What `offsetX` or `horizontalAlignment` of a floating object counts from; the column by default.
    public let horizontalRelativeTo: HorizontalAnchor
    /// What `offsetY` or `verticalAlignment` of a floating object counts from; the paragraph by default.
    public let verticalRelativeTo: VerticalAnchor
    /// Aligns a floating object within `horizontalRelativeTo`; when set, `offsetX` is ignored.
    public let horizontalAlignment: HorizontalFloatAlignment?
    /// Aligns a floating object within `verticalRelativeTo`; when set, `offsetY` is ignored. The PDF
    /// writer aligns within the page or the margin; relative to the paragraph or line it places the
    /// object at the top.
    public let verticalAlignment: VerticalFloatAlignment?
    /// Alternative text for accessibility.
    public let altText: String?

    /// Creates a shape.
    /// - Throws: `RegletError.invalidArgument` if a size is negative or not finite, both
    ///   sizes are zero (or one is zero for a kind other than a line), content or a path is given
    ///   for the wrong kind or missing, the content has a block other than a paragraph or
    ///   heading, the path does not start with `moveTo`, or a value is not finite.
    public init(
        _ kind: ShapeKind, width: Length, height: Length,
        content: [Block]? = nil, path: [ShapePathStep]? = nil,
        fill: Color? = nil, outline: Color? = nil, outlineWidth: Length? = nil,
        dash: ShapeDash = .solid, rotation: Double = 0, wrap: ImageWrap = .none,
        offsetX: Length? = nil, offsetY: Length? = nil,
        horizontalRelativeTo: HorizontalAnchor = .column,
        verticalRelativeTo: VerticalAnchor = .paragraph,
        horizontalAlignment: HorizontalFloatAlignment? = nil,
        verticalAlignment: VerticalFloatAlignment? = nil,
        altText: String? = nil
    ) throws {
        guard width.points >= 0, height.points >= 0 else {
            throw RegletError.invalidArgument("A size must be finite and not negative.")
        }
        let flat = width.points == 0 || height.points == 0
        if (width.points == 0 && height.points == 0) || (flat && kind != .line) {
            throw RegletError.invalidArgument("Only a line may have a size of zero in one direction.")
        }
        if (content != nil) != (kind == .textBox) {
            throw RegletError.invalidArgument("Only a text box has content, and a text box needs it.")
        }
        if (path != nil) != (kind == .freeform) {
            throw RegletError.invalidArgument("Only a freeform has a path, and a freeform needs it.")
        }
        // A form field in a text box places it in a positioned area (ADR-0051).
        if let content, content.contains(where: { !($0 is Paragraph || $0 is Heading || $0 is FormField) }) {
            throw RegletError.invalidArgument("A text box holds paragraphs, headings and form fields only.")
        }
        if let path {
            let finite = path.allSatisfy {
                [$0.x, $0.y, $0.x1, $0.y1, $0.x2, $0.y2].allSatisfy { $0.points.isFinite }
            }
            guard let first = path.first, first.command == .moveTo, finite else {
                throw RegletError.invalidArgument("A path starts with MoveTo and has finite coordinates.")
            }
        }
        if let outlineWidth, !(outlineWidth.points > 0) {
            throw RegletError.invalidArgument("The outline width must be positive.")
        }
        guard rotation.isFinite else {
            throw RegletError.invalidArgument("The rotation must be finite.")
        }
        self.kind = kind
        self.width = width
        self.height = height
        self.content = content
        self.path = path
        self.fill = fill
        self.outline = outline
        self.outlineWidth = outlineWidth ?? (try! Length(points: 1))
        self.dash = dash
        self.rotation = rotation
        self.wrap = wrap
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.horizontalRelativeTo = horizontalRelativeTo
        self.verticalRelativeTo = verticalRelativeTo
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.altText = altText
        super.init()
    }
}

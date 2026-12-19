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

/// The mark at an end of a line or an open path, as Word (`a:headEnd`, `a:tailEnd`) and LibreOffice draw it.
public enum ShapeArrow: Int, Sendable {
    /// No mark: the line ends plainly.
    case none
    /// A filled triangle.
    case triangle
    /// A filled arrowhead with a notch at its back.
    case stealth
    /// A filled diamond.
    case diamond
    /// A filled circle.
    case oval
    /// An open arrowhead: two strokes.
    case open
}

/// The width or length of an arrowhead relative to the line, as Word's `w` and `len` (`sm`, `med`, `lg`): two, three or
/// five times the line width.
public enum ShapeArrowSize: Int, Sendable {
    /// Medium: three times the line width (the default).
    case medium
    /// Small: twice the line width.
    case small
    /// Large: five times the line width.
    case large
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
/// the fill is a solid color; a text box holds paragraphs, headings, form fields, lists and tables.
public final class DrawingShape: Block {
    public let kind: ShapeKind
    /// The width of the bounding box.
    public let width: Length
    /// The height of the bounding box.
    public let height: Length
    /// The paragraphs of a text box, or the label of a line or freeform: text aligned in its bounding box (centred by
    /// default), as LibreOffice draws the text of a connector. Nil for a shape without text.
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
    /// The mark at the start of a line (its top left end) or of an open freeform (its first point); other kinds draw none.
    public let startArrow: ShapeArrow
    /// The mark at the end of a line (its bottom right end) or of an open freeform (its last point).
    public let endArrow: ShapeArrow
    /// The width of the start mark across the line.
    public let startArrowWidth: ShapeArrowSize
    /// The length of the start mark along the line.
    public let startArrowLength: ShapeArrowSize
    /// The width of the end mark across the line.
    public let endArrowWidth: ShapeArrowSize
    /// The length of the end mark along the line.
    public let endArrowLength: ShapeArrowSize
    /// Where the label stands across its bounding box: centred by default.
    public let labelHorizontalAlignment: HorizontalFloatAlignment
    /// Where the label stands up and down its bounding box: centred by default.
    public let labelVerticalAlignment: VerticalFloatAlignment
    /// Moves the label from its aligned place to the right (negative: to the left), as the padding of LibreOffice's text
    /// area does; it may move the label outside the box.
    public let labelOffsetX: Length
    /// Moves the label from its aligned place down (negative: up).
    public let labelOffsetY: Length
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

    /// The space between the edge of a text box and its text. Nil means the default of the format written: Word's
    /// 0.1 in left and right and 0.05 in top and bottom in DOCX and RTF, 0.14 cm (4 pt) in ODT and PDF. The readers set
    /// it as the source means it, so a text box keeps the room for its text across formats.
    public let textInsets: PageMargins?

    /// Whether a text box grows with its text: `height` is then the least height and the box is as tall as its text needs
    /// (ODT fo:min-height, DOCX a:spAutoFit). Without it the text is cut off at the height.
    public let growsWithText: Bool

    /// Whether the label stands elsewhere than on the middle of the box.
    package var hasLabelPlacement: Bool {
        labelHorizontalAlignment != .center || labelVerticalAlignment != .center
            || labelOffsetX.points != 0 || labelOffsetY.points != 0
    }

    /// Creates a shape.
    /// - Throws: `RegletError.invalidArgument` if a size is negative or not finite, both
    ///   sizes are zero (or one is zero for a kind other than a line), content or a path is given
    ///   for the wrong kind or missing, the content has a block other than a paragraph or
    ///   heading, the path does not start with `moveTo`, or a value is not finite.
    public init(
        _ kind: ShapeKind, width: Length, height: Length,
        content: [Block]? = nil, path: [ShapePathStep]? = nil,
        fill: Color? = nil, outline: Color? = nil, outlineWidth: Length? = nil,
        dash: ShapeDash = .solid, startArrow: ShapeArrow = .none, endArrow: ShapeArrow = .none,
        startArrowWidth: ShapeArrowSize = .medium, startArrowLength: ShapeArrowSize = .medium,
        endArrowWidth: ShapeArrowSize = .medium, endArrowLength: ShapeArrowSize = .medium,
        labelHorizontalAlignment: HorizontalFloatAlignment = .center,
        labelVerticalAlignment: VerticalFloatAlignment = .center,
        labelOffsetX: Length = .zero, labelOffsetY: Length = .zero,
        rotation: Double = 0, wrap: ImageWrap = .none,
        offsetX: Length? = nil, offsetY: Length? = nil,
        horizontalRelativeTo: HorizontalAnchor = .column,
        verticalRelativeTo: VerticalAnchor = .paragraph,
        horizontalAlignment: HorizontalFloatAlignment? = nil,
        verticalAlignment: VerticalFloatAlignment? = nil,
        altText: String? = nil,
        textInsets: PageMargins? = nil,
        growsWithText: Bool = false
    ) throws {
        guard width.points >= 0, height.points >= 0 else {
            throw RegletError.invalidArgument("A size must be finite and not negative.")
        }
        let flat = width.points == 0 || height.points == 0
        if (width.points == 0 && height.points == 0) || (flat && kind != .line) {
            throw RegletError.invalidArgument("Only a line may have a size of zero in one direction.")
        }
        if kind == .textBox ? content == nil : content != nil && kind != .line && kind != .freeform {
            throw RegletError.invalidArgument("A text box needs content; only a line or freeform may have it as a label.")
        }
        if (path != nil) != (kind == .freeform) {
            throw RegletError.invalidArgument("Only a freeform has a path, and a freeform needs it.")
        }
        // A form field in a text box places it in a positioned area (ADR-0051).
        // A text box holds lists and tables too (Word's and LibreOffice's templates put tables in boxes); a label does not.
        if let content, kind == .textBox ? !TextBoxContent.holds(content)
            : content.contains(where: { !($0 is Paragraph || $0 is Heading || $0 is FormField) }) {
            throw RegletError.invalidArgument(
                "A text box holds paragraphs, headings, form fields, and lists and tables of them only; a label paragraphs, headings and form fields.")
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
        guard labelOffsetX.points.isFinite, labelOffsetY.points.isFinite, rotation.isFinite else {
            throw RegletError.invalidArgument("The label offsets and the rotation must be finite.")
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
        self.startArrow = startArrow
        self.endArrow = endArrow
        self.startArrowWidth = startArrowWidth
        self.startArrowLength = startArrowLength
        self.endArrowWidth = endArrowWidth
        self.endArrowLength = endArrowLength
        self.labelHorizontalAlignment = labelHorizontalAlignment
        self.labelVerticalAlignment = labelVerticalAlignment
        self.labelOffsetX = labelOffsetX
        self.labelOffsetY = labelOffsetY
        self.rotation = rotation
        self.wrap = wrap
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.horizontalRelativeTo = horizontalRelativeTo
        self.verticalRelativeTo = verticalRelativeTo
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.altText = altText
        self.textInsets = textInsets
        self.growsWithText = growsWithText
        super.init()
    }
}

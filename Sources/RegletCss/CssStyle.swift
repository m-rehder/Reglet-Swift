import RegletCore

enum CssDisplay {
    case none, block, inline, listItem
    case table, tableRowGroup, tableHeaderGroup, tableFooterGroup, tableRow, tableCell, tableCaption, tableColumn, tableColumnGroup
    case inlineBlock
}

enum CssWhiteSpace { case normal, pre, noWrap, preWrap, preLine }

/// `hidden` is no border, and in the collapsing model none of the borders it meets either.
enum CssBorderStyle { case none, hidden, solid, dashed, dotted, double }

enum CssBreak { case auto, page, avoid }

enum CssTextAlign { case left, right, center, justify }

struct CssDecoration: OptionSet {
    let rawValue: Int
    static let underline = CssDecoration(rawValue: 1)
    static let overline = CssDecoration(rawValue: 2)
    static let lineThrough = CssDecoration(rawValue: 4)
}

/// One side of a border; a side whose style is none has no width (as .NET `CssBorder`).
struct CssBorder: Equatable {
    var width: Double = 0
    var style: CssBorderStyle = .none
    var color: Color?
    var transparent = false

    var used: Double { style == .none || style == .hidden ? 0 : width }

    /// Takes room and is drawn (a transparent border takes room only).
    var visible: Bool { used > 0 && !transparent }
}

/// The computed style of a box (CSS 2.1): lengths in points except percentages and `auto`, which layout resolves
/// against the containing block. The first group is inherited, the second is not.
final class CssStyle {
    // Inherited.
    var fontFamily = "serif"
    var fontSize = 12.0
    var fontWeight = 400
    var italic = false
    var color = Color.black
    /// A factor of the font size, or NaN for `normal` (the font's own line height).
    var lineHeightFactor = Double.nan
    /// A line height in points; wins over `lineHeightFactor`.
    var lineHeightPoints: Double?
    var textAlign = CssTextAlign.left
    var textIndent = CssLength.zero
    var textTransform = "none"
    var whiteSpace = CssWhiteSpace.normal
    var listStyleType = "disc"
    var listStyleInside = false
    var letterSpacing = 0.0
    var wordSpacing = 0.0
    var hidden = false
    var orphans = 2
    var widows = 2
    /// Text decorations of this box and its ancestors (propagated, not inherited, but drawn alike).
    var decorations: CssDecoration = []
    var borderCollapse = false
    /// The horizontal and vertical `border-spacing` of a table in points.
    var borderSpacingX = 0.0
    var borderSpacingY = 0.0
    var emptyCellsHidden = false
    var captionBottom = false

    // Not inherited.
    var display = CssDisplay.inline
    /// Top, right, bottom, left.
    var margin: [CssLength] = [.zero, .zero, .zero, .zero]
    /// Top, right, bottom, left.
    var padding: [CssLength] = [.zero, .zero, .zero, .zero]
    /// Top, right, bottom, left; a nil colour is the current colour until the cascade ends.
    var border: [CssBorder] = [CssBorder(), CssBorder(), CssBorder(), CssBorder()]
    var borderRadius = 0.0
    var background: Color?
    var width = CssLength.auto
    var height = CssLength.auto
    var minWidth = CssLength.zero
    var maxWidth = CssLength.none
    var minHeight = CssLength.zero
    var maxHeight = CssLength.none
    var borderBox = false
    /// How far the baseline is raised (sub and super, a length or percentage of `vertical-align`).
    var baselineShift = 0.0
    var breakBefore = CssBreak.auto
    var breakAfter = CssBreak.auto
    var avoidBreakInside = false
    var float = "none"
    var position = "static"
    /// The insets of a positioned box: top, right, bottom, left (auto unless given).
    var inset: [CssLength] = [.auto, .auto, .auto, .auto]
    /// The `z-index` of a positioned box; nil for auto.
    var zIndex: Int?
    /// Taken out of the flow (absolute or fixed).
    var outOfFlow: Bool { position == "absolute" || position == "fixed" }
    /// Offset after the layout (relative, and sticky as relative).
    var relative: Bool { position == "relative" || position == "sticky" }
    /// none, left, right or both.
    var clear = "none"
    /// The `page` of a box (CSS Paged Media §7.1): the name of the pages it goes on, lower case; nil for auto.
    var page: String?
    /// The `string-set` value of the box as written (CSS GCPM §1.1); nil for none. Not inherited.
    var stringSet: String?
    /// The keyword of `overflow`: anything but visible makes the box a block formatting context.
    var overflow = "visible"
    /// `display: flow-root`: a block that is a block formatting context.
    var flowRoot = false
    /// `display: inline-table`: a table standing on the line like an inline-block.
    var inlineTable = false

    /// Floats to the left or right (positioned boxes do not float).
    var floats: Bool { (float == "left" || float == "right") && position != "absolute" && position != "fixed" }

    /// Lays out its content in a block formatting context of its own, which holds the floats inside it.
    var ownContext: Bool { overflow != "visible" || flowRoot }
    /// The keyword of `vertical-align`, for table cells (top, middle, bottom; the others stand at the top).
    var verticalAlign = "baseline"
    var fixedTableLayout = false
    /// The original display when it is one 10a lays out as a block (a table part, inline-block, flex).
    var displayAsBlock: String?

    var bold: Bool { fontWeight >= 600 }

    /// A copy of every property (a box split over a change of page width, step 11c), as .NET `CssStyle.Copy`.
    func copy() -> CssStyle {
        let copy = CssStyle()
        copy.fontFamily = fontFamily
        copy.fontSize = fontSize
        copy.fontWeight = fontWeight
        copy.italic = italic
        copy.color = color
        copy.lineHeightFactor = lineHeightFactor
        copy.lineHeightPoints = lineHeightPoints
        copy.textAlign = textAlign
        copy.textIndent = textIndent
        copy.textTransform = textTransform
        copy.whiteSpace = whiteSpace
        copy.listStyleType = listStyleType
        copy.listStyleInside = listStyleInside
        copy.letterSpacing = letterSpacing
        copy.wordSpacing = wordSpacing
        copy.hidden = hidden
        copy.orphans = orphans
        copy.widows = widows
        copy.decorations = decorations
        copy.borderCollapse = borderCollapse
        copy.borderSpacingX = borderSpacingX
        copy.borderSpacingY = borderSpacingY
        copy.emptyCellsHidden = emptyCellsHidden
        copy.captionBottom = captionBottom
        copy.display = display
        copy.margin = margin
        copy.padding = padding
        copy.border = border
        copy.borderRadius = borderRadius
        copy.background = background
        copy.width = width
        copy.height = height
        copy.minWidth = minWidth
        copy.maxWidth = maxWidth
        copy.minHeight = minHeight
        copy.maxHeight = maxHeight
        copy.borderBox = borderBox
        copy.baselineShift = baselineShift
        copy.breakBefore = breakBefore
        copy.breakAfter = breakAfter
        copy.avoidBreakInside = avoidBreakInside
        copy.float = float
        copy.position = position
        copy.inset = inset
        copy.zIndex = zIndex
        copy.clear = clear
        copy.page = page
        copy.stringSet = stringSet
        copy.overflow = overflow
        copy.flowRoot = flowRoot
        copy.inlineTable = inlineTable
        copy.verticalAlign = verticalAlign
        copy.fixedTableLayout = fixedTableLayout
        copy.displayAsBlock = displayAsBlock
        return copy
    }

    /// The style a child starts from: the inherited properties of this one, the others at their initial values.
    func inherit() -> CssStyle {
        let child = CssStyle()
        child.fontFamily = fontFamily
        child.fontSize = fontSize
        child.fontWeight = fontWeight
        child.italic = italic
        child.color = color
        child.lineHeightFactor = lineHeightFactor
        child.lineHeightPoints = lineHeightPoints
        child.textAlign = textAlign
        child.textIndent = textIndent
        child.textTransform = textTransform
        child.whiteSpace = whiteSpace
        child.listStyleType = listStyleType
        child.listStyleInside = listStyleInside
        child.letterSpacing = letterSpacing
        child.wordSpacing = wordSpacing
        child.hidden = hidden
        child.orphans = orphans
        child.widows = widows
        child.decorations = decorations
        child.borderCollapse = borderCollapse
        child.borderSpacingX = borderSpacingX
        child.borderSpacingY = borderSpacingY
        child.emptyCellsHidden = emptyCellsHidden
        child.captionBottom = captionBottom
        return child
    }

    /// The line height in points for this box's font, given the font's own line height factor for `normal`.
    func lineHeight(_ normalFactor: Double) -> Double {
        lineHeightPoints ?? fontSize * (lineHeightFactor.isNaN ? normalFactor : lineHeightFactor)
    }

    var preservesSpaces: Bool { whiteSpace == .pre || whiteSpace == .preWrap }
    var preservesNewlines: Bool { whiteSpace == .pre || whiteSpace == .preWrap || whiteSpace == .preLine }
    var wraps: Bool { !(whiteSpace == .pre || whiteSpace == .noWrap) }
}

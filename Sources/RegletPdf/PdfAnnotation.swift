import RegletCore

/// The kind of a PDF annotation (OF-F01). Only the four kinds below are read; a link is not an
/// annotation of this kind (hyperlinks come from the model).
public enum PdfAnnotationKind: Sendable {
    /// A sticky note at a position of the page (`/Text`).
    case text
    /// A highlighted area of the page (`/Highlight`).
    case highlight
    /// A stamp over an area of the page (`/Stamp`).
    case stamp
    /// A text box drawn on the page (`/FreeText`).
    case freeText
}

/// A non-link annotation on a page of the PDF (OF-F01): a sticky note, a highlight, a stamp or a
/// free text box. The position is given in points from the lower left corner of the page.
public struct PdfAnnotation: Sendable {
    /// The kind of the annotation.
    public var kind: PdfAnnotationKind
    /// The 1-based page the annotation is placed on.
    public var page: Int
    /// The horizontal position of the left edge in points.
    public var x: Double
    /// The vertical position of the bottom edge in points.
    public var y: Double
    /// The width of the annotation area in points (positive).
    public let width: Double
    /// The height of the annotation area in points (positive).
    public let height: Double
    /// The text of the annotation (`/Contents`).
    public var content: String?
    /// The author of the annotation (`/T`).
    public var author: String?
    /// The subject of the annotation (`/Subj`).
    public var subject: String?
    /// The colour of the annotation (`/C`); nil means the viewer default.
    public var color: Color?
    /// The icon of a text annotation or the stamp name of a stamp (`/Name`).
    public var icon: String?

    /// - Throws: `RegletError.invalidArgument` if width or height is not positive and finite.
    public init(
        kind: PdfAnnotationKind = .text, page: Int = 1, x: Double = 0, y: Double = 0,
        width: Double = 18, height: Double = 18, content: String? = nil, author: String? = nil,
        subject: String? = nil, color: Color? = nil, icon: String? = nil
    ) throws {
        guard width.isFinite, width > 0 else { throw RegletError.invalidArgument("The width must be positive.") }
        guard height.isFinite, height > 0 else { throw RegletError.invalidArgument("The height must be positive.") }
        self.kind = kind
        self.page = page
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.content = content
        self.author = author
        self.subject = subject
        self.color = color
        self.icon = icon
    }
}

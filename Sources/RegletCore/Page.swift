/// Paper size of a page.
public struct PageSize: Hashable, Sendable {
    /// Width of the page.
    public let width: Length
    /// Height of the page.
    public let height: Length

    /// Creates a paper size from width and height.
    /// - Throws: if width or height is not positive.
    public init(width: Length, height: Length) throws {
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("Paper width and height must be positive.")
        }
        self.width = width
        self.height = height
    }

    /// DIN A4 (210 × 297 mm).
    public static let a4 = try! PageSize(
        width: Length(millimeters: 210), height: Length(millimeters: 297))
    /// DIN A5 (148 × 210 mm).
    public static let a5 = try! PageSize(
        width: Length(millimeters: 148), height: Length(millimeters: 210))
    /// DIN A3 (297 × 420 mm).
    public static let a3 = try! PageSize(
        width: Length(millimeters: 297), height: Length(millimeters: 420))
    /// US Letter (8.5 × 11 inch).
    public static let letter = try! PageSize(
        width: Length(inches: 8.5), height: Length(inches: 11))
    /// US Legal (8.5 × 14 inch).
    public static let legal = try! PageSize(
        width: Length(inches: 8.5), height: Length(inches: 14))
}

/// Page margins.
public struct PageMargins: Hashable, Sendable {
    /// Equal margin on all sides (default: 1 inch).
    public static let normal = try! PageMargins(
        top: Length(inches: 1), right: Length(inches: 1),
        bottom: Length(inches: 1), left: Length(inches: 1))

    /// Creates uniform margins.
    public init(_ all: Length) throws {
        try self.init(top: all, right: all, bottom: all, left: all)
    }

    /// Upper margin.
    public let top: Length
    /// Right margin.
    public let right: Length
    /// Bottom margin.
    public let bottom: Length
    /// Left margin.
    public let left: Length

    /// Creates margins with individual values.
    /// - Throws: if a margin is negative.
    public init(top: Length, right: Length, bottom: Length, left: Length) throws {
        guard top.points >= 0, right.points >= 0, bottom.points >= 0, left.points >= 0 else {
            throw RegletError.invalidArgument("Page margins must not be negative.")
        }
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }
}

/// A simple header or footer with blocks.
public final class HeaderFooter {
    /// The blocks of the header/footer.
    public let blocks: [Block]

    /// Creates a header/footer with exactly one block.
    public init(_ block: Block) {
        self.blocks = [block]
    }

    /// Creates a header/footer with several blocks.
    public init(blocks: [Block]) {
        self.blocks = blocks
    }
}

/// A document section with page settings and blocks.
public final class Section {
    /// Paper size.
    public let pageSize: PageSize
    /// Orientation (portrait or landscape).
    public let orientation: PageOrientation
    /// Page margins.
    public let margins: PageMargins
    /// Distance of the header from the top edge of the sheet (Word's `w:pgMar w:header`); nil means
    /// 0.5 in. Larger than the top margin, the PDF starts the header there and the body below
    /// max(top margin, distance + header height), as Word does.
    public let headerDistance: Length?
    /// Distance of the footer from the bottom edge of the sheet (`w:pgMar w:footer`); nil means 0.5 in.
    public let footerDistance: Length?
    /// Whether a header taller than the top margin pushes the body down (true, the default, as in
    /// Word). False keeps the body at the top margin, and the header may overlap it (MigraDoc's
    /// behaviour). The PDF honours it; DOCX and ODT report it.
    public let headerPushesBody: Bool
    /// Optional header.
    public let header: HeaderFooter?
    /// Optional footer.
    public let footer: HeaderFooter?
    /// Optional header of the first page.
    public let firstHeader: HeaderFooter?
    /// Optional footer of the first page.
    public let firstFooter: HeaderFooter?
    /// Optional header of even pages.
    public let evenHeader: HeaderFooter?
    /// Optional footer of even pages.
    public let evenFooter: HeaderFooter?
    /// First page number of the section; nil means continuous.
    public let pageNumberStart: Int?
    /// How the section's page numbers are shown (Word's `w:pgNumType w:fmt`, RTF's `\pgnlcrm` …): i, ii, iii for
    /// `ListNumberFormat.lowerRoman`. Nil (default) means Arabic numerals.
    public let pageNumberFormat: ListNumberFormat?
    /// Line numbering for this section, if enabled.
    public let lineNumbering: LineNumbering?
    /// How this section starts.
    public let startType: SectionStartType
    /// Border around the section's text area.
    public let pageBorders: PageBorders?
    /// Number of text columns (1 = single-column); nil means single-column.
    public let textColumns: Int?
    /// The blocks of the section.
    public let blocks: [Block]

    /// Creates a section with exactly one block.
    public convenience init(_ block: Block) throws {
        try self.init(blocks: [block])
    }

    /// Creates a section with several blocks and default page settings (A4, 1 inch).
    /// - Throws: if a page setting is invalid.
    public init(
        blocks: [Block],
        pageSize: PageSize = .a4,
        orientation: PageOrientation = .portrait,
        margins: PageMargins = .normal,
        header: HeaderFooter? = nil,
        footer: HeaderFooter? = nil,
        firstHeader: HeaderFooter? = nil,
        firstFooter: HeaderFooter? = nil,
        evenHeader: HeaderFooter? = nil,
        evenFooter: HeaderFooter? = nil,
        pageNumberStart: Int? = nil,
        textColumns: Int? = nil,
        lineNumbering: LineNumbering? = nil,
        startType: SectionStartType = .nextPage,
        pageBorders: PageBorders? = nil,
        headerDistance: Length? = nil,
        footerDistance: Length? = nil,
        headerPushesBody: Bool = true,
        pageNumberFormat: ListNumberFormat? = nil
    ) throws {
        for distance in [headerDistance, footerDistance] {
            if let distance, !distance.points.isFinite || distance.points < 0 {
                throw RegletError.invalidArgument("The header and footer distance must not be negative.")
            }
        }
        if let pageNumberStart, pageNumberStart < 0 {
            throw RegletError.invalidArgument(
                "Starting page number must not be negative.")
        }
        if let textColumns, !(1...12).contains(textColumns) {
            throw RegletError.invalidArgument(
                "Column count must be between 1 and 12.")
        }
        self.pageSize = pageSize
        self.orientation = orientation
        self.margins = margins
        self.header = header
        self.footer = footer
        self.firstHeader = firstHeader
        self.firstFooter = firstFooter
        self.evenHeader = evenHeader
        self.evenFooter = evenFooter
        self.pageNumberStart = pageNumberStart
        self.pageNumberFormat = pageNumberFormat
        self.lineNumbering = lineNumbering
        self.startType = startType
        self.pageBorders = pageBorders
        self.headerDistance = headerDistance
        self.footerDistance = footerDistance
        self.headerPushesBody = headerPushesBody
        self.textColumns = textColumns
        self.blocks = blocks
    }
}

extension Section {
    /// Width of the content area in points, taking orientation into account.
    package var contentWidth: Double {
        let pageWidth = effectivePageSize.0
        return pageWidth - margins.left.points - margins.right.points
    }

    /// Height of the content area in points, taking orientation into account.
    package var contentHeight: Double {
        let pageHeight = effectivePageSize.1
        return pageHeight - margins.top.points - margins.bottom.points
    }

    /// Effective (width, height) of the page in points after orientation.
    package var effectivePageSize: (Double, Double) {
        orientation == .landscape
            ? (pageSize.height.points, pageSize.width.points)
            : (pageSize.width.points, pageSize.height.points)
    }
}

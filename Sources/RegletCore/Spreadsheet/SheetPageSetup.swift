/// How a worksheet prints: paper, orientation, scaling, margins, print area and repeated rows. The writer
/// checks the ranges.
public struct SheetPageSetup: Hashable, Sendable {
    /// Excel's default margins: 0.75 in top and bottom, 0.7 in left and right.
    public static let defaultMargins = try! PageMargins(
        top: Length(inches: 0.75), right: Length(inches: 0.7), bottom: Length(inches: 0.75), left: Length(inches: 0.7))

    public var orientation: PageOrientation
    public var paperSize: SheetPaperSize
    /// Fits the print to this many pages wide (≥ 0); nil prints at 100 %. With `fitToPagesTall` 0 the
    /// sheet is one page wide and as many pages tall as it needs ("fit all columns on one page").
    public var fitToPagesWide: Int?
    /// Fits the print to this many pages tall (≥ 0), 0 meaning as many as needed; nil with a width means 1.
    public var fitToPagesTall: Int?
    public var margins: PageMargins
    /// The printed range; nil prints the used range.
    public var printArea: CellRange?
    /// The first and last 1-based row repeated at the top of every printed page; nil means none.
    public var repeatRows: ClosedRange<Int>?

    public init(
        orientation: PageOrientation = .portrait, paperSize: SheetPaperSize = .a4, fitToPagesWide: Int? = nil,
        fitToPagesTall: Int? = nil, margins: PageMargins = SheetPageSetup.defaultMargins, printArea: CellRange? = nil,
        repeatRows: ClosedRange<Int>? = nil
    ) {
        self.orientation = orientation
        self.paperSize = paperSize
        self.fitToPagesWide = fitToPagesWide
        self.fitToPagesTall = fitToPagesTall
        self.margins = margins
        self.printArea = printArea
        self.repeatRows = repeatRows
    }
}

/// The paper a worksheet prints on.
public enum SheetPaperSize: CaseIterable, Sendable {
    /// A4 (210 × 297 mm).
    case a4
    /// US Letter (8.5 × 11 in).
    case letter
}

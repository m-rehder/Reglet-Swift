import Foundation
import RegletCore

/// Manages pages, the vertical cursor, page changes and reserved headers/footers.
/// Writes text lines into the content stream of the current page.
final class PdfPageRenderer {
    private static let footnoteFontSize = 8.0
    /// A header or footer may take at most this share of the page height.
    private static let maxBandShare = 1.0 / 3.0
    /// Slant of synthetic italic (tangent of 10°).
    private static let syntheticItalicSlant = 0.1763
    /// Stroke width of synthetic bold relative to the font size.
    private static let syntheticBoldStrokeFactor = 0.04

    private let file: PdfFileWriter
    private let resources: PdfResourceManager
    private let fonts: PdfFontCatalog
    private let structure: PdfStructureTree
    private let pagesObject: Int
    private let resourcesObject: Int
    private let decoration: PdfPageDecoration?
    private var pageObjects: [Int] = []
    private var annotations: [(target: String, x1: Double, y1: Double, x2: Double, y2: Double, structKey: Int)] = []
    // Artifacts started by beginArtifact: content inside them is not tagged. Whether each beginTagged wrote marked content.
    private var artifacts = 0
    private var tags: [Bool] = []
    // The offset of the translations in force, which links follow as well.
    private var shift = (x: 0.0, y: 0.0)
    private var shifts: [(x: Double, y: Double)] = []
    private var pageComments: [PdfAnnotation] = []
    /// Whether the comments of the document are written as sticky notes (ADR-0026).
    var writeComments = false
    /// The signature field (BJ02): its widget belongs to the annotations of the first page.
    var signatureWidget: Int?
    /// The non-link annotations of the document (OF-F01); each is written on its page.
    var pdfAnnotations: [PdfAnnotation] = []
    /// Whether an annotation gets an appearance stream (required for PDF/A).
    var writeAnnotationAppearances = false
    /// Writes the form fields (ADR-0024); nil in a renderer that only measures.
    var forms: PdfFormWriter?
    private var widgets: [(field: FormField, x: Double, y: Double, width: Double, height: Double, tag: (element: Int, key: Int)?, inBand: Bool)] = []

    private var section: Section!
    private var header: HeaderFooter?
    private var footer: HeaderFooter?
    private var firstHeader: HeaderFooter?
    private var firstFooter: HeaderFooter?
    private var evenHeader: HeaderFooter?
    private var evenFooter: HeaderFooter?
    private var pageNumberStart: Int?
    private var pageNumberFormat: ListNumberFormat?
    private var lineNumbering: LineNumbering?
    private var lineCounter = 0
    private var sectionStartPage = 0
    private var content = PdfContentWriter()
    private var deferredDraws: [() -> Void] = []
    private var pageObject = 0
    private var structParents = 0
    private var pageWidth = 0.0
    private var pageHeight = 0.0
    private var contentLeft = 0.0
    private var contentWidth = 0.0
    private var fullContentLeft = 0.0
    private var fullContentWidth = 0.0
    private var columnWidth = 0.0
    private var columnGap = 0.0
    private var columnCount = 1
    private var columnIndex = 0
    private var contentTop = 0.0
    /// The lowest point any column of the current band reached on this page (a new column layout starts below it).
    private var bandLowest = Double.greatestFiniteMagnitude
    private var contentBottom = 0.0
    private var contentBottomBase = 0.0
    private var footnoteHeight = 0.0
    private var pageFootnotes: [(number: Int, lines: [String], continuation: Bool, bookmarks: [String])] = []
    private var pendingFootnotes: [(number: Int, lines: [String], offset: Int, bookmarks: [String])] = []
    private var pendingFootnoteIndex = 0
    var noteBookmark: (([String], Double) -> Void)?
    private var cursorY = 0.0
    private var pageNumber = 0
    private var pageStarted = false
    private var pageStartedByBreak = false
    private var pageStartedByHardBreak = false
    private var inBand = false
    private var suppressAnnotations = false
    private var bandMaxHeight = 0.0
    private var sectionCount = 0
    /// The page limit of the document (`ResourceLimits.maxPages`).
    var maxPages = ResourceLimits.default.maxPages
    /// Checked for every new page, so a long layout can be cancelled.
    var isCancelled: () -> Bool = { false }

    /// The total page count from a previous layout pass (NUMPAGES); nil when
    /// unknown.
    var totalPages: Int?

    /// Draws the blocks of a header or footer from the cursor downward and
    /// returns the height they occupy.
    /// Called with the number of a page as it starts (for the progress of a write).
    var pageStartedHandler: ((Int) -> Void)?

    var bandRenderer: (([Block]) throws -> Double)?

    init(
        _ file: PdfFileWriter, _ resources: PdfResourceManager, _ fonts: PdfFontCatalog,
        _ structure: PdfStructureTree, _ pagesObject: Int, _ resourcesObject: Int,
        _ decoration: PdfPageDecoration? = nil
    ) {
        self.file = file
        self.resources = resources
        self.fonts = fonts
        self.structure = structure
        self.pagesObject = pagesObject
        self.resourcesObject = resourcesObject
        self.decoration = decoration
    }

    var pageObjectNumbers: [Int] { pageObjects }
    var fontCatalog: PdfFontCatalog { fonts }
    /// The page size and the area inside the page margins (all columns), in PDF coordinates.
    var pageBox: (width: Double, height: Double, marginLeft: Double, marginRight: Double, marginTop: Double, marginBottom: Double) {
        (pageWidth, pageHeight, fullContentLeft, fullContentLeft + fullContentWidth,
         pageHeight - section.margins.top.points, section.margins.bottom.points)
    }
    var left: Double { contentLeft }
    var width: Double { contentWidth }
    var height: Double { inBand ? bandMaxHeight : contentTop - contentBottom }
    /// Where a header or footer being drawn is clipped (negative infinity outside a band).
    var bandBottom: Double { inBand ? contentTop - bandMaxHeight : -Double.infinity }
    /// Whether a header or footer being drawn has reached the height it is clipped to.
    var isBelowBand: Bool { cursorY < bandBottom }
    var cursor: Double { cursorY }
    var bottom: Double { contentBottom }
    var isAtPageTop: Bool { cursorY == contentTop }
    var currentPageNumber: Int { pageNumber }
    var currentPageObject: Int { pageObject }

    /// Displayed page number of the section (with `pageNumberStart`).
    var displayPageNumber: Int {
        (pageNumberStart ?? sectionStartPage) + (pageNumber - sectionStartPage)
    }

    /// The displayed page number as the section shows it (`pageNumberFormat`: iii, C …).
    var displayPageNumberText: String {
        ListNumbers.format(displayPageNumber, pageNumberFormat ?? .decimal)
    }

    /// Whether the cursor is at the very top of a page or column that a section break or a hard page or column break
    /// began (not the document start, not the flow). Word (compatibility mode 15) keeps the space before of the first
    /// paragraph there.
    var isAtTopAfterBreak: Bool {
        !inBand && cursorY == contentTop && (pageStartedByHardBreak || (!pageStartedByBreak && sectionCount > 1))
    }

    /// Whether the cursor is at the very top of a page or column that the flow began. As in Word, the space before a
    /// paragraph is dropped there.
    var isAtTopOfContinuedPage: Bool {
        !inBand && pageStartedByBreak && !pageStartedByHardBreak && cursorY == contentTop
    }

    func beginSection(_ section: Section) throws {
        let landscape = section.orientation == .landscape
        let pageWidth = landscape ? section.pageSize.height.points : section.pageSize.width.points
        let pageHeight = landscape ? section.pageSize.width.points : section.pageSize.height.points
        if pageWidth <= section.margins.left.points + section.margins.right.points
            || pageHeight <= section.margins.top.points + section.margins.bottom.points {
            throw RegletError.invalidArgument("Page margins leave no content area.")
        }
        let continuous = pageStarted && section.startType == .continuous && sameLayout(section)
        if pageStarted && !continuous {
            try finishPage()
            try finishPendingFootnotes()
            if section.startType == .oddPage || section.startType == .evenPage {
                let wanted = section.startType == .oddPage ? 1 : 0
                if (pageObjects.count + 1) % 2 != wanted {
                    try startPage()
                    try finishPage()
                }
            }
        }
        header = section.header ?? decoration?.template?.header
        footer = section.footer ?? decoration?.template?.footer
        firstHeader = section.firstHeader
        firstFooter = section.firstFooter
        evenHeader = section.evenHeader
        evenFooter = section.evenFooter
        pageNumberStart = section.pageNumberStart
        pageNumberFormat = section.pageNumberFormat
        sectionStartPage = pageNumber + 1
        lineNumbering = section.lineNumbering
        if lineNumbering?.restart == .newSection { lineCounter = 0 }
        sectionCount += 1
        self.section = section
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        contentLeft = section.margins.left.points
        contentWidth = pageWidth - section.margins.left.points - section.margins.right.points
        fullContentLeft = section.margins.left.points
        fullContentWidth = contentWidth
        let previousColumns = columnCount
        columnCount = min(max(section.textColumns ?? 1, 1), 12)
        columnGap = columnCount > 1 ? 18.0 : 0.0
        columnWidth = columnCount > 1
            ? (fullContentWidth - Double(columnCount - 1) * columnGap) / Double(columnCount)
            : fullContentWidth

        if continuous && previousColumns != columnCount {
            // A new column layout on the same page starts below everything written so far, in its first column.
            let top = min(cursorY, bandLowest)
            contentTop = top
            cursorY = top
            columnIndex = 0
            bandLowest = top
        }

        if continuous {
            columnIndex = min(columnIndex, columnCount - 1)
            contentLeft = fullContentLeft + Double(columnIndex) * (columnWidth + columnGap)
            contentWidth = columnWidth
        } else {
            contentTop = pageHeight - section.margins.top.points
            contentBottomBase = section.margins.bottom.points
            contentBottom = contentBottomBase
            try startPage()
            pageStartedByBreak = false
            pageStartedByHardBreak = false
        }
    }

    func startsNewPage(_ next: Section) -> Bool {
        next.startType != .continuous || !sameLayout(next)
    }

    private func sameLayout(_ next: Section) -> Bool {
        let size = next.effectivePageSize
        return abs(size.0 - pageWidth) < 0.001 && abs(size.1 - pageHeight) < 0.001
            && abs(next.margins.left.points - fullContentLeft) < 0.001
            && abs(next.margins.right.points - (pageWidth - fullContentLeft - fullContentWidth)) < 0.001
            && abs(next.margins.top.points - section.margins.top.points) < 0.001
            && abs(next.margins.bottom.points - section.margins.bottom.points) < 0.001
    }

    /// Starts a new page if needed so that `height` fits.
    /// Whether the height fits above the content bottom (a band always has room).
    func hasSpace(for height: Double) -> Bool { inBand || cursorY - height >= contentBottom }

    func ensureSpace(_ height: Double) throws {
        if cursorY - height < contentBottom { try nextColumn() }
    }

    /// Advances to the next column; after the last column a new page starts.
    func nextColumn() throws {
        if inBand { return }
        if columnIndex + 1 < columnCount {
            bandLowest = min(bandLowest, cursorY)
            columnIndex += 1
            contentLeft = fullContentLeft + Double(columnIndex) * (columnWidth + columnGap)
            cursorY = contentTop
            pageStartedByBreak = true
            pageStartedByHardBreak = false
        } else {
            try newPage()
        }
    }

    func advance(_ height: Double) { cursorY -= height }

    func newPage() throws {
        if inBand { return }
        try finishPage()
        try startPage()
        pageStartedByBreak = true
        pageStartedByHardBreak = false
    }

    /// Starts a new page for a hard page break (a page break block or "page break before").
    func newPageByBreak() throws {
        if inBand { return }
        try newPage()
        pageStartedByHardBreak = true
    }

    /// Moves to the next column (or page) for a hard column break.
    func nextColumnByBreak() throws {
        if inBand { return }
        try nextColumn()
        pageStartedByHardBreak = true
    }

    func writeLine(_ font: PdfFontHandle, _ text: String, _ fontSize: Double, _ color: Color, _ x: Double) {
        writeLine(font, text, fontSize, color, x, cursorY)
    }

    func writeLineNumber(_ baseline: Double, _ defaultFontSize: Double) {
        guard let numbering = lineNumbering, !inBand else { return }
        lineCounter += 1
        let (number, overflow) = numbering.start.addingReportingOverflow(lineCounter - 1)
        guard !overflow, number % numbering.countBy == 0 else { return }
        let text = String(number)
        let font = fonts.getFont(nil, false, false)
        let size = min(10, defaultFontSize)
        let x = contentLeft - numbering.distance.points - font.measure(text, size)
        guard x >= 0 else { return }
        content.beginArtifact()
        writeLine(font, text, size, Color(r: 128, g: 128, b: 128), x, baseline)
        content.endMarkedContent()
    }

    /// Draws the outline of a rectangle (x/y = bottom-left corner).
    func strokeRectangle(
        _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ lineWidth: Double, _ color: Color
    ) {
        content.saveState().setStrokeColor(color).setLineWidth(lineWidth)
            .rectangle(x, y, width, height).stroke().restoreState()
    }

    /// Draws an image XObject at the specified position.
    func drawImage(_ resourceName: String, _ width: Double, _ height: Double, _ x: Double, _ y: Double) {
        content.drawImage(resourceName, width, height, x, y)
    }

    private var alphaStates: [String: String] = [:]
    private var svgShadings: [String: String] = [:]
    private var svgForms: [String: String] = [:]
    private var svgMasks: [String: String] = [:]
    private var svgPatterns: [String: String] = [:]

    /// Registers a tiling pattern of an SVG and returns its resource name.
    func registerSvgPattern(_ pattern: SvgPattern) -> String {
        let number = SvgConverter.number
        let key = ([pattern.x, pattern.y, pattern.width, pattern.height] + pattern.matrix).map { "\($0)" }.joined(separator: ",")
            + ":" + pattern.content
        if let existing = svgPatterns[key] { return existing }
        let objectNumber = file.reserveObject()
        file.writeStreamObject(
            objectNumber, Array(pattern.content.utf8),
            "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /BBox [\(number(pattern.x)) \(number(pattern.y)) "
                + "\(number(pattern.x + pattern.width)) \(number(pattern.y + pattern.height))] "
                + "/XStep \(number(pattern.width)) /YStep \(number(pattern.height)) "
                + "/Matrix [\(pattern.matrix.map(number).joined(separator: " "))] /Resources \(resourcesObject) 0 R")
        let name = resources.addPattern(key, objectNumber)
        svgPatterns[key] = name
        return name
    }

    /// Renders SVG text into content operators at the origin (baseline) and measures it; nil when the
    /// font cannot encode the text.
    func renderSvgText(
        _ text: String, _ family: String?, _ bold: Bool, _ italic: Bool, _ size: Double, _ color: Color
    ) -> (content: String, width: Double)? {
        let font = fonts.getFont(family, bold, italic)
        guard font.canEncode(text) else { return nil }
        let saved = content
        content = PdfContentWriter()
        writeLine(font, text, size, color, 0, 0)
        let operators = String(decoding: content.data, as: UTF8.self)
        content = saved
        return (operators, font.measure(text, size))
    }

    /// Registers an SVG mask as a luminosity soft mask and returns the name of the graphics state
    /// that applies it.
    func registerSvgMask(_ content: String, _ minX: Double, _ minY: Double, _ maxX: Double, _ maxY: Double) -> String {
        registerSvgSoftMask(content, minX, minY, maxX, maxY, alpha: false)
    }

    /// Registers a silhouette as an alpha soft mask (a stroke painted with a paint server).
    func registerSvgAlphaMask(_ content: String, _ minX: Double, _ minY: Double, _ maxX: Double, _ maxY: Double) -> String {
        registerSvgSoftMask(content, minX, minY, maxX, maxY, alpha: true)
    }

    private func registerSvgSoftMask(_ content: String, _ minX: Double, _ minY: Double, _ maxX: Double, _ maxY: Double, alpha: Bool) -> String {
        let key = (alpha ? "alpha:" : "luminosity:") + content
        if let existing = svgMasks[key] { return existing }
        let box = [minX, minY, maxX, maxY].map(SvgConverter.number).joined(separator: " ")
        let groupObject = file.reserveObject()
        file.writeStreamObject(
            groupObject, Array(content.utf8),
            "/Type /XObject /Subtype /Form /FormType 1 /BBox [\(box)] "
                + (alpha ? "/Group << /S /Transparency /CS /DeviceGray >> " : "/Group << /S /Luminosity /CS /DeviceGray >> ")
                + "/Resources \(resourcesObject) 0 R")
        let softMaskObject = file.reserveObject()
        file.writeObject(softMaskObject) { tokens in
            tokens.writeDictionary { mask in
                mask.writeName("Type"); mask.writeName("Mask")
                mask.writeName("S"); mask.writeName(alpha ? "Alpha" : "Luminosity")
                mask.writeName("G"); mask.writeReference(groupObject)
            }
        }
        let stateObject = file.reserveObject()
        file.writeObject(stateObject) { tokens in
            tokens.writeDictionary { state in
                state.writeName("Type"); state.writeName("ExtGState")
                state.writeName("SMask"); state.writeReference(softMaskObject)
            }
        }
        let name = resources.addExtGState("\(key):\(svgMasks.count + 1)", stateObject)
        svgMasks[key] = name
        return name
    }

    /// Registers a transparency group of an SVG as a form XObject and returns its resource name.
    func registerSvgForm(_ content: String, _ minX: Double, _ minY: Double, _ maxX: Double, _ maxY: Double) -> String {
        if let existing = svgForms[content] { return existing }
        let objectNumber = file.reserveObject()
        let box = [minX, minY, maxX, maxY].map(SvgConverter.number).joined(separator: " ")
        file.writeStreamObject(
            objectNumber, Array(content.utf8),
            "/Type /XObject /Subtype /Form /FormType 1 /BBox [\(box)] "
                + "/Group << /S /Transparency /CS /DeviceRGB /I false /K false >> /Resources \(resourcesObject) 0 R")
        let name = resources.addForm("svgform:\(svgForms.count + 1)", objectNumber)
        svgForms[content] = name
        return name
    }

    /// Registers an SVG gradient as an axial or radial shading and returns its resource name.
    func registerSvgGradient(_ gradient: SvgGradient) -> String {
        // Built in parts: one long concatenation is too much for the type checker of older Swift versions on Linux.
        let coordinates: String = gradient.coordinates.map { "\($0)" }.joined(separator: ",")
        let stops: String = gradient.stops.map { "\($0.offset):\($0.color)" }.joined(separator: ",")
        let samples: String = gradient.samples.map { ":s" + $0.map { "\($0)" }.joined() } ?? ""
        let key = (gradient.radial ? "radial:" : "linear:") + coordinates + ":" + stops + (gradient.extend ? "" : ":clip") + samples
        if let existing = svgShadings[key] { return existing }
        let objectNumber = file.reserveObject()
        var functionObject: Int?
        if let samples = gradient.samples {
            let function = file.reserveObject()
            functionObject = function
            file.writeStreamObject(
                function, samples.flatMap { [$0.red, $0.green, $0.blue] },
                "/FunctionType 0 /Domain [0 1] /Range [0 1 0 1 0 1] /Size [\(samples.count)] /BitsPerSample 8 /Order 1 "
                    + "/Encode [0 \(samples.count - 1)] /Decode [0 1 0 1 0 1]")
        }
        func writeColor(_ tokens: PdfTokenWriter, _ color: Color) {
            tokens.writeNumber(Double(color.red) / 255)
            tokens.writeNumber(Double(color.green) / 255)
            tokens.writeNumber(Double(color.blue) / 255)
        }
        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { shading in
                shading.writeName("ShadingType"); shading.writeInteger(gradient.radial ? 3 : 2)
                shading.writeName("ColorSpace"); shading.writeName("DeviceRGB")
                shading.writeName("Coords"); shading.writeArray { array in
                    for value in gradient.coordinates { array.writeNumber(value) }
                }
                shading.writeName("Function")
                if let functionObject {
                    shading.writeReference(functionObject)
                } else {
                shading.writeDictionary { stitched in
                    stitched.writeName("FunctionType"); stitched.writeInteger(3)
                    stitched.writeName("Domain"); stitched.writeArray { $0.writeInteger(0); $0.writeInteger(1) }
                    stitched.writeName("Functions"); stitched.writeArray { array in
                        for index in 0..<(gradient.stops.count - 1) {
                            array.writeDictionary { segment in
                                segment.writeName("FunctionType"); segment.writeInteger(2)
                                segment.writeName("Domain"); segment.writeArray { $0.writeInteger(0); $0.writeInteger(1) }
                                segment.writeName("C0"); segment.writeArray { writeColor($0, gradient.stops[index].color) }
                                segment.writeName("C1"); segment.writeArray { writeColor($0, gradient.stops[index + 1].color) }
                                segment.writeName("N"); segment.writeInteger(1)
                            }
                        }
                    }
                    stitched.writeName("Bounds"); stitched.writeArray { array in
                        for stop in gradient.stops.dropFirst().dropLast() { array.writeNumber(stop.offset) }
                    }
                    stitched.writeName("Encode"); stitched.writeArray { array in
                        for _ in 0..<(gradient.stops.count - 1) { array.writeInteger(0); array.writeInteger(1) }
                    }
                }
                }
                shading.writeName("Extend"); shading.writeArray { $0.writeBoolean(gradient.extend); $0.writeBoolean(gradient.extend) }
            }
        }
        let name = resources.addShading(key, objectNumber)
        svgShadings[key] = name
        return name
    }

    /// Draws a converted SVG scaled into the box; the SVG's y axis points down.
    func drawVector(_ drawing: SvgDrawing, _ width: Double, _ height: Double, _ x: Double, _ y: Double) {
        guard drawing.userWidth > 0, drawing.userHeight > 0, width > 0, height > 0 else { return }
        content.saveState()
        content.concatMatrix(width / drawing.userWidth, 0, 0, -height / drawing.userHeight, x, y + height)
        if drawing.usesPatterns {
            // A pattern's matrix is relative to the enclosing content stream, so a drawing with
            // patterns is a form XObject: the patterns then follow the placement above.
            let form = registerSvgForm(drawing.content, 0, 0, drawing.userWidth, drawing.userHeight)
            content.appendOperators("/\(form) Do\n")
        } else {
            content.appendOperators(drawing.content)
        }
        content.restoreState()
    }

    /// The name of an ExtGState for an opacity key (`fill:0.5`, `stroke:0.5`, `both:0.5`, `pair:fill:stroke`).
    func alphaState(_ key: String) -> String {
        if let existing = alphaStates[key] { return existing }
        let parts = key.split(separator: ":").map(String.init)
        let values = parts.dropFirst().compactMap(Double.init)
        let fill: Double, stroke: Double
        switch (parts.first, values.count) {
        case ("pair", 2): (fill, stroke) = (values[0], values[1])
        case ("stroke", 1): (fill, stroke) = (1, values[0])
        case ("both", 1): (fill, stroke) = (values[0], values[0])
        default: (fill, stroke) = (values.first ?? 1, 1)
        }
        let objectNumber = file.reserveObject()
        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { state in
                state.writeName("Type"); state.writeName("ExtGState")
                state.writeName("ca"); state.writeNumber(fill)
                state.writeName("CA"); state.writeNumber(stroke)
            }
        }
        let name = resources.addExtGState(key, objectNumber)
        alphaStates[key] = name
        return name
    }

    func drawDeferred(_ draw: @escaping () -> Void) {
        deferredDraws.append(draw)
    }

    /// Draws an underline/strikethrough line in the text color.
    func drawRule(
        _ color: Color, _ x1: Double, _ x2: Double, _ y: Double, _ thickness: Double,
        _ style: TextUnderlineStyle
    ) {
        content.rule(color, x1, x2, y, thickness, style)
    }

    /// Fills a rectangle (character background) in the specified color.
    func fillRectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: Color) {
        content.fillRectangle(x, y, width, height, color)
    }

    func fillRoundedRectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double,
                              _ radii: (Double, Double, Double, Double), _ color: Color) {
        let limit = max(0, min(width, height) / 2)
        let (tl, tr, br, bl) = (min(limit, radii.0), min(limit, radii.1),
                                min(limit, radii.2), min(limit, radii.3))
        guard tl > 0 || tr > 0 || br > 0 || bl > 0 else {
            fillRectangle(x, y, width, height, color)
            return
        }
        let right = x + width, top = y + height, k = 0.5522847498307933
        content.saveState().setFillColor(color).moveTo(x + bl, y).lineTo(right - br, y)
        if br > 0 { content.curveTo(right - br + br*k, y, right, y + br - br*k, right, y + br) }
        content.lineTo(right, top - tr)
        if tr > 0 { content.curveTo(right, top - tr + tr*k, right - tr + tr*k, top, right - tr, top) }
        content.lineTo(x + tl, top)
        if tl > 0 { content.curveTo(x + tl - tl*k, top, x, top - tl + tl*k, x, top - tl) }
        content.lineTo(x, y + bl)
        if bl > 0 { content.curveTo(x, y + bl - bl*k, x + bl - bl*k, y, x + bl, y) }
        content.closePath().fill().restoreState()
    }

    /// Draws the outline of a rectangle with rounded corners; the radius is clamped to half of the shorter side.
    func strokeRoundedRectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ radius: Double,
                                _ lineWidth: Double, _ color: Color) {
        let r = min(radius, min(width, height) / 2)
        guard r > 0 else {
            strokeRectangle(x, y, width, height, lineWidth, color)
            return
        }
        let right = x + width, top = y + height, k = 0.5522847498307933
        content.saveState().setStrokeColor(color).setLineWidth(lineWidth).moveTo(x + r, y).lineTo(right - r, y)
            .curveTo(right - r + r*k, y, right, y + r - r*k, right, y + r).lineTo(right, top - r)
            .curveTo(right, top - r + r*k, right - r + r*k, top, right - r, top).lineTo(x + r, top)
            .curveTo(x + r - r*k, top, x, top - r + r*k, x, top - r).lineTo(x, y + r)
            .curveTo(x, y + r - r*k, x + r - r*k, y, x + r, y).closePath().stroke().restoreState()
    }

    func strokeCurve(_ x1: Double, _ y1: Double, _ cx1: Double, _ cy1: Double,
                     _ cx2: Double, _ cy2: Double, _ x2: Double, _ y2: Double,
                     _ border: ParagraphBorder) {
        content.saveState().setStrokeColor(border.color).setLineWidth(border.width.points)
            .moveTo(x1, y1).curveTo(cx1, cy1, cx2, cy2, x2, y2).stroke().restoreState()
    }

    /// Draws a line with an optional dash pattern.
    func drawLine(
        _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ color: Color, _ width: Double,
        _ style: TextUnderlineStyle
    ) {
        content.strokeLine(x1, y1, x2, y2, color, width, style)
    }

    /// Starts marked content with alternative text (/Span) around an object.
    func beginMarkedContentWithAlt(_ alt: String) { content.beginMarkedContentWithAlt("Span", alt) }
    func beginActualText(_ text: String) { content.beginActualText(text) }
    func endMarkedContent() { content.endMarkedContent() }

    /// Starts a tagged content element (paragraph, heading, figure).
    func beginStructure(_ role: String, _ alt: String?) {
        if inBand { return }
        let mcid = structure.beginContent(role, alt, pageObject, structParents)
        content.beginStructure(role, mcid)
    }

    func endStructure() {
        if inBand { return }
        content.endMarkedContent()
        structure.end()
    }

    /// Starts a container element (table, row, cell).
    func beginContainer(_ role: String) {
        if !inBand { structure.beginContainer(role, pageObject) }
    }

    func endContainer() {
        if !inBand { structure.end() }
    }

    func beginArtifact() {
        artifacts += 1
        content.beginArtifact()
    }

    func endArtifact() {
        artifacts = max(0, artifacts - 1)
        content.endMarkedContent()
    }

    /// Starts marked content of a tag's element (the CSS layout's tagged PDF); `key` places it among the element's
    /// kids. Inside an artifact or a band nothing is tagged.
    func beginTagged(_ tag: PdfTag, _ key: Int64) {
        let isTagged = artifacts == 0 && !inBand
        tags.append(isTagged)
        if isTagged { content.beginStructure(tag.role, structure.beginTagged(tag, key, pageObject, structParents)) }
    }

    /// Ends what `beginTagged` started.
    func endTagged() {
        if let isTagged = tags.popLast(), isTagged { content.endMarkedContent() }
    }

    /// Clips to a rectangle until `endClip` (for cropped images).
    func beginClip(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        content.saveState()
        content.rectangle(x, y, width, height)
        content.clip()
    }

    func endClip() { content.restoreState() }

    /// Moves everything drawn until `endTranslation`, links included (a relatively positioned box).
    func beginTranslation(_ dx: Double, _ dy: Double) {
        content.saveState()
        _ = content.concatMatrix(1, 0, 0, 1, dx, dy)
        shifts.append(shift)
        shift = (shift.x + dx, shift.y + dy)
    }

    /// Ends the translation started by `beginTranslation`.
    func endTranslation() {
        content.restoreState()
        shift = shifts.removeLast()
    }

    /// Rotates everything drawn until `endRotation` clockwise around a point.
    func beginRotation(_ centerX: Double, _ centerY: Double, _ degrees: Double) {
        let radians = -degrees * Double.pi / 180.0
        let sine = sin(radians), cosine = cos(radians)
        content.saveState()
        content.concatMatrix(1, 0, 0, 1, centerX, centerY)
        content.concatMatrix(cosine, sine, -sine, cosine, 0, 0)
        content.concatMatrix(1, 0, 0, 1, -centerX, -centerY)
    }

    func endRotation() { content.restoreState() }

    /// Draws a chart (ADR-0025) into the frame whose bottom left corner is at x/y; returns what could not
    /// be drawn as asked, for the caller to report.
    func drawChart(_ chart: Chart, _ width: Double, _ height: Double, _ x: Double, _ y: Double) -> [String] {
        PdfChartPainter.paint(
            content, chart, fonts.getFont(nil, false, false), fonts.getFont(nil, true, false), width, height, x, y)
    }

    /// The layout of a formula (ADR-0031) with the metrics of the document font.
    func mathLayout() -> MathLayout {
        MathLayout { [fonts] text, italic, size in fonts.getFont(nil, false, italic).measure(text, size) }
    }

    /// Whether the document font has every character of a formula text.
    func canEncodeMath(_ text: String, italic: Bool) -> Bool { fonts.getFont(nil, false, italic).canEncode(text) }

    /// Draws a laid-out formula with its baseline start at x/y, scaled by `scale`.
    func drawMath(_ box: MathBox, _ x: Double, _ y: Double, _ scale: Double) {
        for item in box.items {
            switch item {
            case let .glyphs(text, italic, gx, gy, size):
                PdfPageRenderer.writeLineTo(
                    content, fonts.getFont(nil, false, italic), text, size * scale, .black, x + gx * scale, y + gy * scale)
            case let .rule(rx, ry, width, thickness):
                content.saveState().setFillColor(.black)
                    .rectangle(x + rx * scale, y + ry * scale, width * scale, thickness * scale).fill().restoreState()
            case let .path(points, thickness):
                content.saveState().setStrokeColor(.black).setLineWidth(thickness * scale)
                for (index, point) in points.enumerated() {
                    if index == 0 { content.moveTo(x + point.x * scale, y + point.y * scale) }
                    else { content.lineTo(x + point.x * scale, y + point.y * scale) }
                }
                content.stroke().restoreState()
            }
        }
    }

    /// Draws the geometry of a shape (ADR-0022) into the frame whose bottom-left corner is at x/y:
    /// fill, outline and dash; the text of a text box is drawn by the caller.
    func drawShape(_ shape: DrawingShape, _ width: Double, _ height: Double, _ x: Double, _ y: Double) {
        let kappa = 0.5522847498
        let top = y + height
        content.saveState()
        if let fill = shape.fill { content.setFillColor(fill) }
        if let outline = shape.outline {
            // A shape that was scaled down keeps its proportions, so the outline scales with it.
            let scale = shape.width.points > 0 ? width / shape.width.points : 1
            let lineWidth = shape.outlineWidth.points * (scale > 0 ? scale : 1)
            content.setStrokeColor(outline)
            content.setLineWidth(lineWidth)
            if shape.dash != .solid {
                content.setDash(shape.dash == .dash ? [4 * lineWidth, 3 * lineWidth] : [lineWidth, 2 * lineWidth])
            }
        }

        switch shape.kind {
        case .line:
            let (start, end) = Self.shortened(shape, (x, top), (x + width, y), (x + width, y), (x, top), width)
            content.moveTo(start.x, start.y)
            content.lineTo(end.x, end.y)
        case .ellipse, .roundRectangle:
            if shape.kind == .ellipse {
                let rx = width / 2, ry = height / 2, cx = x + rx, cy = y + ry
                content.moveTo(cx + rx, cy)
                content.curveTo(cx + rx, cy + kappa * ry, cx + kappa * rx, cy + ry, cx, cy + ry)
                content.curveTo(cx - kappa * rx, cy + ry, cx - rx, cy + kappa * ry, cx - rx, cy)
                content.curveTo(cx - rx, cy - kappa * ry, cx - kappa * rx, cy - ry, cx, cy - ry)
                content.curveTo(cx + kappa * rx, cy - ry, cx + rx, cy - kappa * ry, cx + rx, cy)
                content.closePath()
            } else {
                let r = min(width, height) / 6, k = r * kappa
                content.moveTo(x + r, y)
                content.lineTo(x + width - r, y)
                content.curveTo(x + width - r + k, y, x + width, y + r - k, x + width, y + r)
                content.lineTo(x + width, top - r)
                content.curveTo(x + width, top - r + k, x + width - r + k, top, x + width - r, top)
                content.lineTo(x + r, top)
                content.curveTo(x + r - k, top, x, top - r + k, x, top - r)
                content.lineTo(x, y + r)
                content.curveTo(x, y + r - k, x + r - k, y, x + r, y)
                content.closePath()
            }
        case .freeform:
            let scaleX = shape.width.points > 0 ? width / shape.width.points : 1
            let scaleY = shape.height.points > 0 ? height / shape.height.points : 1
            func px(_ value: Length) -> Double { x + value.points * scaleX }
            func py(_ value: Length) -> Double { top - value.points * scaleY }
            let path = shape.path ?? []
            // A straight first and last segment end under a filled head; a curve keeps its ends.
            // shortcut: a curve that ends in a filled head is not shortened; cut it when thick curved arrows show the line.
            var firstPoint = (x: px(path[0].x), y: py(path[0].y))
            var lastPoint = (x: px(path[path.count - 1].x), y: py(path[path.count - 1].y))
            if path.count > 1, path[1].command == .lineTo, path[path.count - 1].command == .lineTo, !path.contains(where: { $0.command == .close }) {
                (firstPoint, lastPoint) = Self.shortened(
                    shape, firstPoint, lastPoint, (px(path[1].x), py(path[1].y)), (px(path[path.count - 2].x), py(path[path.count - 2].y)), width)
            }
            for (index, step) in path.enumerated() {
                switch step.command {
                case .moveTo:
                    let point: (x: Double, y: Double) = index == 0 ? firstPoint : (px(step.x), py(step.y))
                    content.moveTo(point.x, point.y)
                case .lineTo:
                    let point: (x: Double, y: Double) = index == path.count - 1 ? lastPoint : (px(step.x), py(step.y))
                    content.lineTo(point.x, point.y)
                case .cubicTo:
                    content.curveTo(px(step.x1), py(step.y1), px(step.x2), py(step.y2), px(step.x), py(step.y))
                case .close: content.closePath()
                }
            }
        default:
            content.rectangle(x, y, width, height)
        }

        // A line has no inside: only its outline is painted.
        let fills = shape.fill != nil && shape.kind != .line
        if fills && shape.outline != nil {
            content.fillAndStroke()
        } else if fills {
            content.fill()
        } else if shape.outline != nil {
            content.stroke()
        } else {
            content.endPath()
        }
        if shape.startArrow != .none || shape.endArrow != .none {
            drawArrows(shape, width, height, x, y)
        }
        content.restoreState()
    }

    /// How long and wide an arrowhead is: two, three or five times the line as Word draws a small, medium or large one, and at
    /// least 0.2 cm for a medium one (in proportion for the others).
    private static func arrowSize(_ size: ShapeArrowSize, _ lineWidth: Double) -> Double {
        let factor = size == .small ? 2.0 : size == .large ? 5.0 : 3.0
        return max(factor * lineWidth, 0.2 * 72 / 2.54 * factor / 3)
    }

    /// The line width an arrowhead of the shape scales with, drawn at this width.
    private static func arrowLineWidth(_ shape: DrawingShape, _ width: Double) -> Double {
        let scale = shape.width.points > 0 ? width / shape.width.points : 1
        return shape.outlineWidth.points * (scale > 0 ? scale : 1)
    }

    /// The ends of a line moved back under a filled head that ends at the tip (triangle, stealth), so that a thick line does not
    /// show past the head's point: the head covers the line there, being wider than it.
    private static func shortened(
        _ shape: DrawingShape, _ start: (x: Double, y: Double), _ end: (x: Double, y: Double),
        _ afterStart: (x: Double, y: Double), _ beforeEnd: (x: Double, y: Double), _ width: Double
    ) -> ((x: Double, y: Double), (x: Double, y: Double)) {
        guard shape.outline != nil else { return (start, end) }
        let lineWidth = arrowLineWidth(shape, width)
        func back(_ arrow: ShapeArrow, _ length: ShapeArrowSize) -> Double {
            switch arrow {
            case .triangle: 0.8 * arrowSize(length, lineWidth)
            case .stealth: 0.5 * arrowSize(length, lineWidth)
            default: 0
            }
        }
        func toward(_ from: (x: Double, y: Double), _ to: (x: Double, y: Double), _ by: Double) -> (x: Double, y: Double) {
            let length = ((to.x - from.x) * (to.x - from.x) + (to.y - from.y) * (to.y - from.y)).squareRoot()
            return length <= by || length == 0 ? from : (from.x + (to.x - from.x) * by / length, from.y + (to.y - from.y) * by / length)
        }
        let (startBack, endBack) = (back(shape.startArrow, shape.startArrowLength), back(shape.endArrow, shape.endArrowLength))
        // A single segment too short for both cuts stays as it is, so that its ends do not cross.
        let span = ((end.x - start.x) * (end.x - start.x) + (end.y - start.y) * (end.y - start.y)).squareRoot()
        if afterStart == end, span <= startBack + endBack { return (start, end) }
        return (startBack > 0 ? toward(start, afterStart, startBack) : start, endBack > 0 ? toward(end, beforeEnd, endBack) : end)
    }

    /// The arrowheads of a line or an open path, in the outline colour, sized as Word sizes them (`arrowSize`); a diamond and a
    /// circle sit centred on the end, the others end at it.
    private func drawArrows(_ shape: DrawingShape, _ width: Double, _ height: Double, _ x: Double, _ y: Double) {
        guard let color = shape.outline, shape.kind == .line || shape.kind == .freeform else { return }
        let top = y + height
        let lineWidth = Self.arrowLineWidth(shape, width)
        var points: [(x: Double, y: Double)] = []
        if shape.kind == .line {
            points = [(x, top), (x + width, y)]
        } else {
            let path = shape.path ?? []
            if path.contains(where: { $0.command == .close }) { return }
            let scaleX = shape.width.points > 0 ? width / shape.width.points : 1
            let scaleY = shape.height.points > 0 ? height / shape.height.points : 1
            func at(_ px: Length, _ py: Length) -> (x: Double, y: Double) { (x + px.points * scaleX, top - py.points * scaleY) }
            for step in path {
                // A curve leaves and reaches its ends along its control points.
                if step.command == .cubicTo {
                    points.append(at(step.x1, step.y1))
                    points.append(at(step.x2, step.y2))
                }
                points.append(at(step.x, step.y))
            }
        }
        func toward<S: Sequence>(_ rest: S, _ tip: (x: Double, y: Double)) -> (x: Double, y: Double)? where S.Element == (x: Double, y: Double) {
            rest.first { abs($0.x - tip.x) > 1e-6 || abs($0.y - tip.y) > 1e-6 }
        }
        content.setDash([])
        content.setFillColor(color)
        content.setStrokeColor(color)
        content.setLineWidth(lineWidth)
        guard points.count >= 2 else { return }
        if let afterStart = toward(points.dropFirst(), points[0]) {
            drawArrow(shape.startArrow, points[0], afterStart,
                      Self.arrowSize(shape.startArrowLength, lineWidth), Self.arrowSize(shape.startArrowWidth, lineWidth))
        }
        if let beforeEnd = toward(points.reversed().dropFirst(), points[points.count - 1]) {
            drawArrow(shape.endArrow, points[points.count - 1], beforeEnd,
                      Self.arrowSize(shape.endArrowLength, lineWidth), Self.arrowSize(shape.endArrowWidth, lineWidth))
        }
    }

    private func drawArrow(
        _ arrow: ShapeArrow, _ tip: (x: Double, y: Double), _ from: (x: Double, y: Double), _ size: Double, _ across: Double
    ) {
        guard arrow != .none else { return }
        let length = ((tip.x - from.x) * (tip.x - from.x) + (tip.y - from.y) * (tip.y - from.y)).squareRoot()
        let ux = (tip.x - from.x) / length, uy = (tip.y - from.y) / length, nx = -uy, ny = ux
        func p(_ along: Double, _ across: Double) -> (x: Double, y: Double) {
            (tip.x + ux * along + nx * across, tip.y + uy * along + ny * across)
        }
        func polygon(_ corners: [(x: Double, y: Double)]) {
            content.moveTo(corners[0].x, corners[0].y)
            for corner in corners.dropFirst() { content.lineTo(corner.x, corner.y) }
            content.closePath()
            content.fill()
        }
        // size runs along the line, across it the head is as wide as its own width.
        let half = across / 2
        switch arrow {
        case .triangle:
            polygon([tip, p(-size, half), p(-size, -half)])
        case .stealth:
            polygon([tip, p(-size, half), p(-size * 0.6, 0), p(-size, -half)])
        case .diamond:
            polygon([p(half, 0), p(0, half), p(-half, 0), p(0, -half)])
        case .oval:
            let kappa = 0.5522847498
            let (cx, cy, r) = (tip.x, tip.y, half)
            content.moveTo(cx + r, cy)
            content.curveTo(cx + r, cy + kappa * r, cx + kappa * r, cy + r, cx, cy + r)
            content.curveTo(cx - kappa * r, cy + r, cx - r, cy + kappa * r, cx - r, cy)
            content.curveTo(cx - r, cy - kappa * r, cx - kappa * r, cy - r, cx, cy - r)
            content.curveTo(cx + kappa * r, cy - r, cx + r, cy - kappa * r, cx + r, cy)
            content.closePath()
            content.fill()
        default:
            let (left, right) = (p(-size, half), p(-size, -half))
            content.moveTo(left.x, left.y)
            content.lineTo(tip.x, tip.y)
            content.lineTo(right.x, right.y)
            content.stroke()
        }
    }

    func writeLine(
        _ font: PdfFontHandle, _ text: String, _ fontSize: Double, _ color: Color, _ x: Double,
        _ y: Double, _ characterSpacing: Double = 0, _ horizontalScaling: Double = 100,
        _ bidiLevels: [UInt8]? = nil
    ) {
        Self.writeLineTo(content, font, text, fontSize, color, x, y, characterSpacing, horizontalScaling, bidiLevels)
    }

    /// Writes a line of text into any content stream (a page, an appearance stream, a chart).
    static func writeLineTo(
        _ content: PdfContentWriter, _ font: PdfFontHandle, _ text: String, _ fontSize: Double, _ color: Color,
        _ x: Double, _ y: Double, _ characterSpacing: Double = 0, _ horizontalScaling: Double = 100,
        _ bidiLevels: [UInt8]? = nil
    ) {
        if text.isEmpty { return }

        if font.syntheticBold || font.syntheticItalic {
            content.saveState()
            if font.syntheticItalic {
                content.concatMatrix(1, 0, 0, 1, x, y)
                content.concatMatrix(1, syntheticItalicSlant, 0, 1, 0, 0)
                try? writeTextAt(content, font, text, fontSize, color, 0, 0, characterSpacing, horizontalScaling, bidiLevels)
            } else {
                try? writeTextAt(content, font, text, fontSize, color, x, y, characterSpacing, horizontalScaling, bidiLevels)
            }
            content.restoreState()
            return
        }

        try? writeTextAt(content, font, text, fontSize, color, x, y, characterSpacing, horizontalScaling, bidiLevels)
    }

    private static func writeTextAt(
        _ content: PdfContentWriter, _ font: PdfFontHandle, _ text: String, _ fontSize: Double, _ color: Color,
        _ x: Double, _ y: Double, _ characterSpacing: Double, _ horizontalScaling: Double, _ bidiLevels: [UInt8]?
    ) throws {
        let shaped = font.shape(text, bidiLevels)
        content.beginText()
        content.setFillColor(color)
        content.setFont(font.resourceName, fontSize)
        if abs(characterSpacing) > 1e-9 { content.setCharacterSpacing(characterSpacing) }
        if abs(horizontalScaling - 100) > 1e-9 { content.setHorizontalScaling(horizontalScaling) }
        if font.syntheticBold {
            content.setTextRenderMode(2)
            content.setLineWidth(fontSize * syntheticBoldStrokeFactor)
        }
        content.moveText(x, y)
        if let shaped {
            font.recordShapedGlyphs(text, shaped)
            content.showShapedGlyphs(shaped)
        } else if font.isEmbedded {
            content.showHexText(try font.encode(text))
        } else {
            content.showText(try font.encode(text))
        }
        content.endText()
        // Character spacing, scaling and the render mode are text state, kept past ET: back to their defaults, or every
        // later piece of text would be spaced, scaled or only stroked.
        if abs(characterSpacing) > 1e-9 { content.setCharacterSpacing(0) }
        if abs(horizontalScaling - 100) > 1e-9 { content.setHorizontalScaling(100) }
        if font.syntheticBold { content.setTextRenderMode(0) }
    }

    /// Places the widget of a form field (ADR-0024) on the current page; the frame's bottom left
    /// corner is at x/y. Nothing happens while the layout is only measured.
    func addFormWidget(_ field: FormField, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        // PDF/UA: a Form element in the reading order where the field stands, its widget referenced once written.
        // A field of a header or footer is tagged too (PDF/UA wants every visible annotation in the tree), where the page's
        // reading order stands when the band is drawn.
        if !suppressAnnotations {
            widgets.append((field, x, y, width, height, structure.addAnnotation("Form", field.toolTip ?? field.name, pageObject), inBand))
        }
    }

    /// Places the sticky note of a comment in the right margin of the current page, level with its anchor (top is
    /// the top of the anchor's line); notes of the same line stand side by side. The replies follow the text of the
    /// comment in the contents of the note.
    func addComment(_ comment: Comment, _ top: Double) {
        let size = 18.0
        let sameLine = pageComments.filter { abs($0.y - (top - size)) < size }.count
        let x = pageWidth - size - 4 - Double(sameLine) * size
        var lines = comment.paragraphs
        for reply in comment.replies {
            for (index, paragraph) in reply.paragraphs.enumerated() {
                lines.append(index == 0 ? "\(reply.author): \(paragraph)" : paragraph)
            }
        }
        if let note = try? PdfAnnotation(
            kind: .text, page: pageNumber,
            x: min(max(x, 0), max(0, pageWidth - size)),
            y: min(max(top - size, 0), max(0, pageHeight - size)),
            width: size, height: size, content: lines.joined(separator: "\n"),
            author: comment.author, icon: "Comment") {
            pageComments.append(note)
        }
    }

    /// Records a link annotation for a drawn hyperlink.
    /// `tag` is the link's structure element (the CSS layout's tagged PDF), unless in an artifact.
    func addLinkAnnotation(_ target: String, _ x1: Double, _ x2: Double, _ baseline: Double, _ fontSize: Double, tag: PdfTag? = nil) {
        if suppressAnnotations { return }
        let ascent = fontSize * 0.8
        let descent = fontSize * 0.25
        // An annotation cannot be an artifact: a link in a repeated header or a margin box is another object reference of its element.
        let key = tag != nil && !inBand ? structure.addTaggedAnnotation(tag!, pageObject) : -1
        annotations.append((target, x1 + shift.x, baseline - descent + shift.y, x2 + shift.x, baseline + ascent + shift.y, key))
    }

    func finish() throws -> [Int] {
        if pageStarted {
            try finishPage()
            try finishPendingFootnotes()
        }
        return pageObjects
    }
    /// Reserves the first part of a note on its reference page; the rest continues on later pages.
    func addFootnote(_ number: Int, _ text: String, _ notesOnLine: Int = 1, _ bookmarks: [String] = []) {
        let lines = Self.wrapFootnote(number, text, fonts.getFont(nil, false, false), contentWidth)
        let count = min(footnoteLinesPerNote(notesOnLine), lines.count)
        addFootnoteLines(number, Array(lines.prefix(count)), false, bookmarks)
        if count < lines.count { pendingFootnotes.append((number, lines, count, bookmarks)) }
    }

    var hasPendingFootnotes: Bool { pendingFootnoteIndex < pendingFootnotes.count }

    func heightOfFootnote(_ number: Int, _ text: String, _ notesOnLine: Int = 1) -> Double {
        Double(min(footnoteLinesPerNote(notesOnLine),
                   Self.wrapFootnote(number, text, fonts.getFont(nil, false, false), contentWidth).count))
            * footnoteLineHeight
    }

    // shortcut: footnotes reserve at most half a page per batch; use joint pagination for tighter packing.
    private var maxFootnoteLines: Int {
        let count = (contentTop - contentBottomBase) / (2 * footnoteLineHeight)
        // Match .NET's unchecked Int32 cast for out-of-range page sizes.
        return count >= 1 && count < Double(Int32.max) + 1 ? Int(count) : 1
    }

    private func footnoteLinesPerNote(_ count: Int) -> Int { max(1, maxFootnoteLines / count) }

    private func reservePendingFootnotes() {
        // Without pending notes the footnote font is not needed (PDF/A and PDF/UA may have no default font).
        guard hasPendingFootnotes else { return }
        var remaining = max(0, maxFootnoteLines - Int((footnoteHeight / footnoteLineHeight).rounded(.toNearestOrEven)))
        while remaining > 0 && hasPendingFootnotes {
            let note = pendingFootnotes[pendingFootnoteIndex]
            let count = min(remaining, note.lines.count - note.offset)
            addFootnoteLines(note.number, Array(note.lines[note.offset..<(note.offset + count)]),
                             note.offset > 0, note.bookmarks)
            remaining -= count
            if note.offset + count < note.lines.count {
                pendingFootnotes[pendingFootnoteIndex].offset += count
            } else {
                pendingFootnoteIndex += 1
            }
        }
        if !hasPendingFootnotes {
            pendingFootnotes.removeAll(keepingCapacity: true)
            pendingFootnoteIndex = 0
        }
    }

    private func addFootnoteLines(_ number: Int, _ lines: [String], _ continuation: Bool, _ bookmarks: [String]) {
        pageFootnotes.append((number, lines, continuation, bookmarks))
        let height = Double(lines.count) * footnoteLineHeight
        footnoteHeight += height
        contentBottom += height
    }

    private func finishPendingFootnotes() throws {
        while hasPendingFootnotes {
            try startPage()
            try finishPage()
        }
    }

    private var footnoteLineHeight: Double {
        fonts.getFont(nil, false, false).metrics.lineHeightEm * Self.footnoteFontSize
    }

    private static func wrapFootnote(
        _ number: Int, _ text: String, _ font: PdfFontHandle, _ available: Double
    ) -> [String] {
        let indent = String(number) + ". "
        let indentWidth = font.measure(indent, footnoteFontSize)
        let limit = max(1, available - indentWidth)
        let spaceWidth = font.measure(" ", footnoteFontSize)
        var lines: [String] = []
        let paragraphs = text.components(separatedBy: "\n")

        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            var paragraphLines: [String] = []
            var current = ""
            var currentWidth = 0.0

            for word in paragraph.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
                let wordWidth = font.measure(word, footnoteFontSize)
                if !current.isEmpty, currentWidth + spaceWidth + wordWidth > limit {
                    paragraphLines.append(current)
                    current = ""
                    currentWidth = 0
                }
                if wordWidth > limit {
                    for character in word {
                        let element = String(character)
                        let elementWidth = font.measure(element, footnoteFontSize)
                        if !current.isEmpty, currentWidth + elementWidth > limit {
                            paragraphLines.append(current)
                            current = ""
                            currentWidth = 0
                        }
                        current += element
                        currentWidth += elementWidth
                    }
                    continue
                }
                if !current.isEmpty {
                    current += " "
                    currentWidth += spaceWidth
                }
                current += word
                currentWidth += wordWidth
            }

            paragraphLines.append(current)
            if paragraphIndex == 0, !paragraphLines.isEmpty {
                paragraphLines[0] = indent + paragraphLines[0]
            }
            lines.append(contentsOf: paragraphLines)
        }
        return lines
    }

    private func drawFootnotes() {
        guard !pageFootnotes.isEmpty else { return }
        let font = fonts.getFont(nil, false, false)
        let lineHeight = footnoteLineHeight
        let top = contentBottom

        content.beginArtifact()
        drawLine(
            contentLeft, top + 4, contentLeft + contentWidth / 3, top + 4, .black, 0.5, .single)

        var baseline = top - font.metrics.ascentEm * Self.footnoteFontSize
        for (number, lines, continuation, bookmarks) in pageFootnotes {
            if !continuation && !bookmarks.isEmpty { noteBookmark?(bookmarks, baseline) }
            let continuationIndent = font.measure(String(number) + ". ", Self.footnoteFontSize)
            for (index, line) in lines.enumerated() {
                writeLine(
                    font, line, Self.footnoteFontSize, .black,
                    contentLeft + (index == 0 && !continuation ? 0 : continuationIndent), baseline)
                baseline -= lineHeight
            }
        }
        content.endMarkedContent()
    }

    private func startPage() throws {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        guard pageObjects.count < maxPages else {
            throw RegletError.validation("PDF: the document needs more than \(maxPages) pages (ResourceLimits.maxPages).")
        }
        pageStartedHandler?(pageObjects.count + 1)
        content = PdfContentWriter()
        columnIndex = 0
        contentLeft = fullContentLeft
        contentWidth = columnWidth
        footnoteHeight = 0
        pageFootnotes.removeAll()
        annotations.removeAll()
        pageNumber += 1
        if lineNumbering?.restart == .newPage { lineCounter = 0 }
        pageStarted = true
        pageObject = file.reserveObject()
        structParents = structure.beginPage()
        try drawWatermark()
        drawPictureWatermark()
        drawPageFrame()
        drawPageBorders()

        let (top, bottom) = try drawHeaderFooter()
        contentTop = top
        contentBottomBase = bottom
        contentBottom = bottom
        cursorY = contentTop
        bandLowest = contentTop
        reservePendingFootnotes()
    }

    private func finishPage() throws {
        pageStarted = false
        let draws = deferredDraws
        deferredDraws.removeAll()
        for draw in draws { draw() }
        drawFootnotes()
        let contentBytes = content.data

        let contentObject = file.reserveObject()
        if contentBytes.isEmpty {
            file.writeStreamObject(contentObject, [])
        } else {
            file.writeStreamObject(
                contentObject, try PdfStreamCompressor.compress(contentBytes), "/Filter /FlateDecode")
        }

        let pageObject = self.pageObject
        var annotationObjects: [Int] = []
        if pageObjects.isEmpty, let signatureWidget { annotationObjects.append(signatureWidget) }
        let taggedAnnotations = annotations.contains { $0.structKey >= 0 }
        for annotation in annotations {
            let annotationObject = file.reserveObject()
            if annotation.structKey >= 0 { structure.setTaggedAnnotation(annotation.structKey, annotationObject, pageObject) }
            file.writeObject(annotationObject) { tokens in
                tokens.writeDictionary { annot in
                    annot.writeName("Type"); annot.writeName("Annot")
                    annot.writeName("Subtype"); annot.writeName("Link")
                    annot.writeName("Rect")
                    annot.writeArray { rect in
                        rect.writeNumber(annotation.x1)
                        rect.writeNumber(annotation.y1)
                        rect.writeNumber(annotation.x2)
                        rect.writeNumber(annotation.y2)
                    }
                    annot.writeName("Border")
                    annot.writeArray { border in
                        border.writeInteger(0); border.writeInteger(0); border.writeInteger(0)
                    }
                    annot.writeName("F"); annot.writeInteger(4)
                    if annotation.structKey >= 0 {
                        // A tagged link describes itself (PDF/UA 7.18.5).
                        annot.writeName("StructParent"); annot.writeInteger(Int64(annotation.structKey))
                        annot.writeName("Contents")
                        annot.writeLiteralString(annotation.target.hasPrefix("#") ? "Link to " + annotation.target.dropFirst() : annotation.target)
                    }
                    if annotation.target.hasPrefix("#"), annotation.target.count > 1 {
                        annot.writeName("Dest")
                        annot.writeLiteralString(String(annotation.target.dropFirst()))
                    } else {
                        annot.writeName("A")
                        annot.writeDictionary { action in
                            action.writeName("S"); action.writeName("URI")
                            action.writeName("URI")
                            action.writeLiteralString(PdfTextString.toAsciiUri(annotation.target))
                        }
                    }
                }
            }
            annotationObjects.append(annotationObject)
        }

        // OF-F01: sticky notes, highlights, stamps and free text boxes of this page.
        for annotation in pdfAnnotations where annotation.page == pageNumber {
            annotationObjects.append(writeAnnotation(annotation))
        }

        for note in pageComments {
            annotationObjects.append(writeAnnotation(note))
        }
        pageComments.removeAll()

        // ADR-0024: the widgets of the form fields of this page.
        for widget in widgets {
            if let formWidget = try forms?.writeWidget(
                widget.field, widget.x, widget.y, widget.width, widget.height, pageObject, structParent: widget.tag?.key, inBand: widget.inBand) {
                annotationObjects.append(formWidget)
                if let tag = widget.tag { structure.setReference(tag.element, formWidget, pageObject) }
            } else if let tag = widget.tag {
                structure.remove(tag.element, tag.key)
            }
        }
        widgets.removeAll()

        file.writeObject(pageObject) { tokens in
            tokens.writeDictionary { page in
                page.writeName("Type"); page.writeName("Page")
                page.writeName("Parent"); page.writeReference(self.pagesObject)
                page.writeName("Resources"); self.resources.writePage(page, contentBytes)
                page.writeName("MediaBox")
                page.writeArray { mediaBox in
                    mediaBox.writeInteger(0); mediaBox.writeInteger(0)
                    mediaBox.writeNumber(self.pageWidth); mediaBox.writeNumber(self.pageHeight)
                }
                page.writeName("StructParents"); page.writeInteger(Int64(self.structParents))
                if taggedAnnotations {
                    // Annotations in the order of the structure (PDF/UA 7.18.3).
                    page.writeName("Tabs"); page.writeName("S")
                }
                page.writeName("Contents"); page.writeReference(contentObject)
                if !annotationObjects.isEmpty {
                    page.writeName("Annots")
                    page.writeArray { annots in
                        for annotation in annotationObjects { annots.writeReference(annotation) }
                    }
                }
            }
        }
        pageObjects.append(pageObject)
    }

    /// Writes one non-link annotation object and returns its object number (OF-F01).
    private func writeAnnotation(_ annotation: PdfAnnotation) -> Int {
        let objectNumber = file.reserveObject()
        let appearance = writeAnnotationAppearances ? writeAnnotationAppearance(annotation) : nil
        let subtype: String
        switch annotation.kind {
        case .highlight: subtype = "Highlight"
        case .stamp: subtype = "Stamp"
        case .freeText: subtype = "FreeText"
        case .text: subtype = "Text"
        }
        let (left, bottom) = (annotation.x, annotation.y)
        let (right, top) = (annotation.x + annotation.width, annotation.y + annotation.height)

        func writeText(_ annot: PdfTokenWriter, _ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            annot.writeName(key)
            annot.writeHexString([0xFE, 0xFF] + PdfTextString.utf16BE(value))
        }

        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { annot in
                annot.writeName("Type"); annot.writeName("Annot")
                annot.writeName("Subtype"); annot.writeName(subtype)
                annot.writeName("Rect")
                annot.writeArray { rect in
                    rect.writeNumber(left); rect.writeNumber(bottom)
                    rect.writeNumber(right); rect.writeNumber(top)
                }
                // Print flag: the annotation belongs to the printed output (required for PDF/A).
                annot.writeName("F"); annot.writeInteger(4)
                if let color = annotation.color {
                    annot.writeName("C")
                    annot.writeArray { components in
                        components.writeNumber(Double(color.red) / 255.0)
                        components.writeNumber(Double(color.green) / 255.0)
                        components.writeNumber(Double(color.blue) / 255.0)
                    }
                }
                // Required by the annotation types: without them a viewer draws nothing.
                if annotation.kind == .highlight {
                    annot.writeName("QuadPoints")
                    annot.writeArray { points in
                        for value in [left, top, right, top, left, bottom, right, bottom] { points.writeNumber(value) }
                    }
                } else if annotation.kind == .freeText {
                    annot.writeName("DA")
                    annot.writeLiteralString("0 g /Helv 10 Tf")
                }
                if let appearance {
                    annot.writeName("AP")
                    annot.writeDictionary { entries in
                        entries.writeName("N"); entries.writeReference(appearance)
                    }
                }
                writeText(annot, "T", annotation.author)
                writeText(annot, "Subj", annotation.subject)
                writeText(annot, "Contents", annotation.content)
                if annotation.kind == .text || annotation.kind == .stamp,
                   let icon = annotation.icon, !icon.isEmpty {
                    annot.writeName("Name"); annot.writeName(icon)
                }
            }
        }
        return objectNumber
    }

    /// The appearance of an annotation as a form: a marked area, or a framed text in the font of the
    /// document. The bounding box clips what does not fit.
    private func writeAnnotationAppearance(_ annotation: PdfAnnotation) -> Int {
        let (width, height) = (annotation.width, annotation.height)
        let color = annotation.color ?? Color(r: 255, g: 255, b: 0)
        let saved = content
        content = PdfContentWriter()
        switch annotation.kind {
        case .highlight, .text:
            content.fillRectangle(0, 0, width, height, color)
        case .stamp, .freeText:
            let fontSize = 10.0
            if annotation.kind == .stamp {
                content.strokeRectangle(0.5, 0.5, max(0, width - 1), max(0, height - 1), annotation.color ?? Color.black, 1)
            }
            // shortcut: only explicit line breaks, no wrapping; wrap with the block renderer when long texts are needed.
            let font = fonts.getFont(nil, false, false)
            var y = height - font.metrics.ascentEm * fontSize - 2
            let text = annotation.content ?? annotation.icon ?? ""
            // By scalars: "\r\n" is one Character and would not split.
            for line in text.components(separatedBy: "\n") {
                writeLine(font, String(line).trimmingCharacters(in: CharacterSet(charactersIn: "\r")), fontSize, Color.black, 3, y)
                y -= font.metrics.lineHeightEm * fontSize
            }
        }
        var operators = content.data
        content = saved

        // Multiply keeps the marked text readable.
        let multiply = annotation.kind == .highlight
        let form = file.reserveObject()
        let box = "/Type /XObject /Subtype /Form /BBox [0 0 \(SvgConverter.number(width)) \(SvgConverter.number(height))] "
        if multiply { operators = Array("/M gs\n".utf8) + operators }
        file.writeStreamObject(
            form, operators,
            box + (multiply
                ? "/Resources << /ExtGState << /M << /Type /ExtGState /BM /Multiply >> >> >>"
                : "/Resources \(resourcesObject) 0 R"))
        return form
    }

    private func drawHeaderFooter() throws -> (top: Double, bottom: Double) {
        let marginTop = section.margins.top.points
        let marginBottom = section.margins.bottom.points
        var top = pageHeight - marginTop
        var bottom = marginBottom
        let isFirst = pageNumber == sectionStartPage
        let isEven = displayPageNumber % 2 == 0

        let headerBand = Self.selectBand(header, firstHeader, evenHeader, isFirst, isEven)
        let footerBand = Self.selectBand(footer, firstFooter, evenFooter, isFirst, isEven)
        let maxHeight = pageHeight * Self.maxBandShare

        if let headerBand, !headerBand.blocks.isEmpty {
            let distance = (section.headerDistance ?? Typography.headerFooterDistance).points
            let bandTop = pageHeight - distance
            let height = try renderBand(headerBand, bandTop, maxHeight, measureOnly: false)
            if section.headerPushesBody { top = min(top, bandTop - height) }
        }

        if let footerBand, !footerBand.blocks.isEmpty {
            let distance = (section.footerDistance ?? Typography.headerFooterDistance).points
            let height = try renderBand(footerBand, distance + maxHeight, maxHeight, measureOnly: true)
            _ = try renderBand(footerBand, distance + height, maxHeight, measureOnly: false)
            bottom = max(bottom, distance + height)
        }

        return (top, bottom)
    }

    private func renderBand(
        _ band: HeaderFooter, _ top: Double, _ maxHeight: Double, measureOnly: Bool
    ) throws -> Double {
        guard bandRenderer != nil else { return 0 }
        // A band without page-dependent content looks the same on every page: lay it out once (a large
        // header repeated on thousands of pages cost most of the writing time).
        guard Self.isPageIndependent(band) else { return try renderBandCore(band, top, maxHeight, measureOnly: measureOnly) }
        let key = BandKey(
            band: ObjectIdentifier(band), top: top, maxHeight: maxHeight, measureOnly: measureOnly,
            left: fullContentLeft, width: fullContentWidth, pageWidth: pageWidth, pageHeight: pageHeight)
        if let hit = bandCache[key] {
            if !measureOnly {
                content.appendBytes(hit.bytes)
                annotations.append(contentsOf: hit.links)
                replayWidgets(hit.widgets)
            }
            return hit.height
        }
        let outer = content
        content = PdfContentWriter()
        defer { content = outer }
        let firstLink = annotations.count
        let firstWidget = widgets.count
        let height = try renderBandCore(band, top, maxHeight, measureOnly: measureOnly)
        let drawn = measureOnly ? [] : content.data
        // The links of the band (no structure element: a band is an artifact) are added again with its bytes, and its
        // form fields get a widget on each page, tagged where the page's reading order stands.
        bandCache[key] = BandCacheEntry(
            bytes: drawn, height: height, links: Array(annotations[firstLink...]),
            widgets: widgets[firstWidget...].map { ($0.field, $0.x, $0.y, $0.width, $0.height) })
        outer.appendBytes(drawn)
        return height
    }

    private struct BandCacheEntry {
        let bytes: [UInt8]
        let height: Double
        let links: [(target: String, x1: Double, y1: Double, x2: Double, y2: Double, structKey: Int)]
        let widgets: [(field: FormField, x: Double, y: Double, width: Double, height: Double)]
    }

    private func replayWidgets(_ items: [(field: FormField, x: Double, y: Double, width: Double, height: Double)]) {
        let wasInBand = inBand
        inBand = true
        defer { inBand = wasInBand }
        for item in items { addFormWidget(item.field, item.x, item.y, item.width, item.height) }
    }

    private struct BandKey: Hashable {
        let band: ObjectIdentifier
        let top, maxHeight: Double
        let measureOnly: Bool
        let left, width, pageWidth, pageHeight: Double
    }

    /// Laid-out bands of this pass (the band objects live as long as the document being written).
    private var bandCache: [BandKey: BandCacheEntry] = [:]

    /// Whether a band draws the same on every page of a layout pass (the renderer, and so the cache, lives for one pass):
    /// text, notes written as text, tabs, images, charts, links (their annotations are cached with the bytes), bookmarks
    /// (only the first page records one), comments (a band gets no note), form fields (their widgets are cached and
    /// placed again), and fields whose value is the same on every page of the pass: dates, properties, variables, the page
    /// count, page references, fields with a stored result and calculated fields other than PAGE, NUMPAGES, SECTIONPAGES
    /// and SEQ. Blocks a band does not draw (breaks, tables of contents and indexes) do not count. Page numbers and other
    /// blocks and inlines differ per page or are not known to be the same.
    private static func isPageIndependent(_ band: HeaderFooter) -> Bool {
        func inlines(_ items: [Inline]) -> Bool {
            items.allSatisfy { inline in
                switch inline {
                case let link as Hyperlink: return inlines(link.inlines)
                case let field as Field: return field.result != nil || !isPageDependentField(field.instruction)
                default:
                    return inline is Comment || inline is CommentEnd || inline is TextRun || inline is Footnote
                        || inline is AlignmentTab || inline is IndexEntry || inline is DateField || inline is DocPropertyField
                        || inline is DocVariableField || inline is PageCountField || inline is PageRefField || inline is Bookmark
                        || inline is BookmarkEnd || inline is InlineImage || inline is TrackedChange || inline is TrackedChangeEnd
                }
            }
        }
        func blocks(_ items: [Block]) -> Bool {
            items.allSatisfy { block in
                switch block {
                case let paragraph as Paragraph: return inlines(paragraph.inlines)
                case let heading as Heading: return inlines(heading.inlines)
                case let list as ListBlock: return blocks(list.items.flatMap(\.blocks))
                case let table as TableBlock: return blocks(table.rows.flatMap(\.cells).flatMap(\.blocks))
                case is ImageBlock, is Chart, is FormField, is PageBreak, is ColumnBreak, is TableOfContents,
                     is TableOfFigures, is AlphabeticalIndex: return true
                default: return false
                }
            }
        }
        return blocks(band.blocks)
    }

    /// PAGE, NUMPAGES and SECTIONPAGES change with the page or the pass; SEQ counts on.
    private static func isPageDependentField(_ instruction: String) -> Bool {
        let upper = instruction.uppercased()
        return upper.contains("PAGE") || upper.contains("SEQ")
    }

    private func renderBandCore(
        _ band: HeaderFooter, _ top: Double, _ maxHeight: Double, measureOnly: Bool
    ) throws -> Double {
        guard let render = bandRenderer else { return 0 }

        let saved = (cursorY, contentLeft, contentWidth, contentTop, contentBottom)
        let savedContent = content
        if measureOnly { content = PdfContentWriter() }

        inBand = true
        suppressAnnotations = measureOnly
        bandMaxHeight = maxHeight
        cursorY = top
        contentTop = top
        contentBottom = -Double.infinity
        contentLeft = fullContentLeft
        contentWidth = fullContentWidth
        let height: Double
        do {
            content.beginArtifact()
            beginClip(0, top - maxHeight, pageWidth, maxHeight)
            height = try render(band.blocks)
            endClip()
            content.endMarkedContent()
        } catch {
            inBand = false
            suppressAnnotations = false
            content = savedContent
            (cursorY, contentLeft, contentWidth, contentTop, contentBottom) = saved
            throw error
        }

        inBand = false
        suppressAnnotations = false
        content = savedContent
        (cursorY, contentLeft, contentWidth, contentTop, contentBottom) = saved

        if height > maxHeight + 1e-6, !measureOnly {
            try decoration?.handler.report("PDF: a header or footer is taller than a third of the page and is cut off.")
        }
        return min(max(0, height), maxHeight)
    }

    private static func selectBand(
        _ defaultBand: HeaderFooter?, _ first: HeaderFooter?, _ even: HeaderFooter?,
        _ isFirst: Bool, _ isEven: Bool
    ) -> HeaderFooter? {
        if isFirst, let first { return first }
        if isEven, let even { return even }
        return defaultBand
    }

    private func drawWatermark() throws {
        guard let watermark = decoration?.template?.watermark,
              let extGState = decoration?.watermarkExtGState
        else { return }

        let font = fonts.getFont(nil, false, false)
        if !font.canEncode(watermark.text) {
            try decoration?.handler.report("PDF: characters outside WinAnsi in the watermark are replaced with '?'.")
        }

        let size = watermark.fontSize.points
        let width = font.measure(watermark.text, size)
        let radians = watermark.rotation * Double.pi / 180.0
        let cosValue = cos(radians)
        let sinValue = sin(radians)

        content.beginArtifact()
        content.saveState()
        content.setExtGState(extGState)
        content.setFillColor(watermark.color)
        content.concatMatrix(cosValue, sinValue, -sinValue, cosValue, pageWidth / 2, pageHeight / 2)
        content.beginText()
        content.setFont(font.resourceName, size)
        content.moveText(-width / 2, -size * 0.35)
        content.showText(try font.encode(watermark.text))
        content.endText()
        content.restoreState()
        content.endMarkedContent()
    }

    private func drawPageFrame() {
        guard let frame = decoration?.template?.pageFrame else { return }
        let inset = frame.inset.points
        let width = pageWidth - 2 * inset
        let height = pageHeight - 2 * inset
        if width <= 0 || height <= 0 { return }

        content.beginArtifact()
        content.strokeRectangle(inset, inset, width, height, frame.color, frame.width.points)
        content.endMarkedContent()
    }

    private func drawPictureWatermark() {
        guard let picture = decoration?.template?.pictureWatermark,
              let handle = decoration?.picture, let state = decoration?.pictureExtGState,
              handle.width > 0, handle.height > 0 else { return }
        let width: Double
        let height: Double
        if let w = picture.width, let h = picture.height {
            let scale = min(w.points / handle.width, h.points / handle.height)
            width = handle.width * scale
            height = handle.height * scale
        } else if let w = picture.width {
            width = w.points
            height = width * handle.height / handle.width
        } else if let h = picture.height {
            height = h.points
            width = height * handle.width / handle.height
        } else {
            width = pageWidth / 2
            height = width * handle.height / handle.width
        }
        content.beginArtifact()
        content.saveState()
        content.setExtGState(state)
        content.drawImage(handle.resourceName, width, height,
                          (pageWidth - width) / 2 + (picture.offsetX?.points ?? 0),
                          (pageHeight - height) / 2 + (picture.offsetY?.points ?? 0))
        content.restoreState()
        content.endMarkedContent()
    }

    private func drawPageBorders() {
        guard let borders = section.pageBorders, !borders.isEmpty else { return }
        let offset = borders.offset?.points ?? 24
        let left = section.margins.left.points - offset
        let right = pageWidth - section.margins.right.points + offset
        let bottom = section.margins.bottom.points - offset
        let top = pageHeight - section.margins.top.points + offset
        guard right > left, top > bottom else { return }
        content.beginArtifact()
        for (border, x1, y1, x2, y2) in [
            (borders.bottom, left, bottom, right, bottom), (borders.top, left, top, right, top),
            (borders.left, left, bottom, left, top), (borders.right, right, bottom, right, top)
        ] {
            guard let border else { continue }
            let style: TextUnderlineStyle
            switch border.style {
            case .none: style = .none
            case .double: style = .double
            case .dotted: style = .dotted
            case .dashed: style = .dashed
            default: style = .single
            }
            content.strokeLine(x1, y1, x2, y2, border.color, border.width.points, style)
        }
        content.endMarkedContent()
    }
}

import RegletCore
import RegletPdf

/// A drawing on one page, in PDF coordinates of that page; `stack` and `clip` are the stacking context and clip it
/// belongs to (0: the root, none).
struct CssOperation {
    var page: Int
    var draw: (PdfCanvasPage) -> Void
    var stack = 0
    var clip = 0
}

/// The drawings of one box's background and borders, filled once its height is known (held by reference, as the
/// layout takes runs of slots out again when it lays a box out anew).
final class CssSlot {
    var operations: [CssOperation] = []
    /// 0 for blocks in the flow, 1 for floats and inline-blocks and what is inside them (painted above the flow's).
    let layer: Int
    let stack: Int
    let clip: Int

    init(_ layer: Int, stack: Int = 0, clip: Int = 0) {
        self.layer = layer
        self.stack = stack
        self.clip = clip
    }
}

/// The block layout of step 10a (CSS 2.1 §8, §9.4.1, §10.3.3, §10.6.3, §13.3), as .NET `CssLayout`: boxes stacked in
/// one flow whose y runs through the pages, each page holding the height of its page area (step 11c: per page, from its `@page` rules). Margins collapse (siblings, parent and
/// first or last child, empty boxes); a margin that reaches over a page break is cut there; forced breaks,
/// `break-inside: avoid`, orphans and widows move content to the next page. Backgrounds and borders are drawn on every
/// page a box covers, its top border on the first and its bottom border on the last.
final class CssLayout {
    private static let epsilon = 1e-6

    /// A box whose top border edge is placed once the margins above it are resolved.
    private final class Frame {
        var top: Double?
    }

    private let fonts: CssFonts
    private let inline: CssInlineLayout
    private let pageBoxOf: (Int, String?) -> CssPageBox
    // The pages laid out so far: where each starts in the flow and its paper. Only added, or the last one replaced when
    // a named box starts it (the pages after it are then dropped and come again with the new name).
    private var pages: [(start: Double, box: CssPageBox)] = []
    private let warn: (String) -> Void
    private let isCancelled: () -> Bool
    // CSS 2.1 Appendix E without positioned boxes: the page background, then the backgrounds and borders of all blocks
    // in tree order (each group filled once its box's height is known), then the content (text, images, markers).
    private var canvas: [CssOperation] = []
    private var backgrounds: [CssSlot] = []
    private var content: [CssOperation] = []
    // Named places: the destinations of ids (set nil) and the string-set assignments (CSS GCPM §1.1), in layout order.
    private var bookmarks: [(page: Int, name: String, y: Double, set: CssStringSet?)] = []

    /// The named destinations of ids: page, name and y on the paper.
    var destinations: [(page: Int, name: String, y: Double)] { bookmarks.filter { $0.set == nil }.map { (min($0.page, lastPage), $0.name, $0.y) } }

    /// The string-set assignments with their page and y on the paper.
    var strings: [(page: Int, y: Double, set: CssStringSet)] { bookmarks.compactMap { place in place.set.map { (min(place.page, lastPage), place.y, $0) } } }

    /// The paper and margins of a laid out page.
    func pageBox(_ page: Int) -> CssPageBox { pageAt(page).box }
    private var waiting: [Frame] = []
    private var y = 0.0
    private var positive = 0.0
    private var negative = 0.0
    private var breakPending = false
    private var markers: [(marker: CssMarker, x: Double)] = []
    private var insideMarker: CssMarker?
    private var lastPage = 0
    private let sizing: CssTableSizing
    // Inside a table cell: forced page breaks do not apply (CSS 2.1 §13.3.1 allows breaks between rows only).
    private var cellDepth = 0
    // How many of those levels are flex items in the flow: in them forced page breaks do apply.
    private var flexItemDepth = 0
    private var forcedBreaks: Bool { cellDepth == flexItemDepth }
    private var floats = FloatList()
    private var stacks = [StackContext(parent: -1, z: 0, order: 0)]
    private var clips = [ClipArea(parent: -1, stack: 0)]
    private var containers: [Container] = []
    private let fixedBoxes = Container()
    private var stack = 0
    private var clip = 0
    // Inside a repeated table header: its absolute boxes are not noted again.
    private var repeating = 0
    private var pageLeft = 0.0
    private var pageWidth = 0.0
    // The padding box of the block or table laid out last, for the absolute boxes it holds.
    private var paddingBox = (left: 0.0, top: 0.0, width: 0.0, bottom: 0.0)
    // 0 for blocks in the flow, 1 while a float or inline-block is laid out (their backgrounds paint above the flow's).
    private var layer = 0
    // Inside a measurement: floats are placed by their measured size and inline-blocks are not drawn.
    private var measuring = 0
    private var measured: [MeasureKey: (height: Double, first: Double?, last: Double?)] = [:]
    // The baselines of the first and last line drawn, for the baseline of an inline-block (CSS 2.1 §10.8.1).
    private var firstBaseline: Double?
    private var lastBaseline: Double?
    // The baseline of the first item of the flex container being laid out, from its first line (phase 14).
    private var flexBaseline: Double?
    // The height layoutOwnBox gives the flex container it lays out next (a stretched or flexed item); nil without one.
    private var flexDefinite: Double?
    // The part of that height its content takes by moving down at page breaks (.NET `_flexGrowth`).
    private var flexGrowth = 0.0
    // Flex items laid out once to see how far they grow across page breaks, nested (14c; .NET `_flexProbes`).
    private var flexProbes = 0
    private var deepFlexProbes = 0
    private var tried: Set<ObjectIdentifier> = []
    // Heights found by those trial layouts, by box and place (.NET `_probed`).
    private var probed: [ProbeKey: Double] = [:]
    // The forced page breaks of a box (.NET `_breaks`).
    private var breaksOf: [ObjectIdentifier: BoxBreaks] = [:]

    /// What a layout pass changes, to go back to and lay out again (a box or row moved to the next page).
    private struct Snapshot {
        let backgrounds: Int
        let content: Int
        let bookmarks: Int
        let page: Int
        let markers: [(marker: CssMarker, x: Double)]
        let inside: CssMarker?
        let floats: Int
        let container: Container?
        let pending: Int
        let fixed: Int
        let pageNames: Int
        let lastName: (page: Int, name: String?)
        let flowName: String?
        let currentPage: Int
        let current: (start: Double, box: CssPageBox)
        let nameChanges: Int
    }

    private func save() -> Snapshot {
        Snapshot(
            backgrounds: backgrounds.count, content: content.count, bookmarks: bookmarks.count, page: lastPage, markers: markers,
            inside: insideMarker, floats: floats.boxes.count, container: containers.last, pending: containers.last?.pending.count ?? 0,
            fixed: fixedBoxes.pending.count, pageNames: pageNames.count, lastName: pageNames.last ?? (0, nil), flowName: flowName,
            currentPage: page(y), current: pageAt(page(y)), nameChanges: nameChanges.count)
    }

    private func restore(_ snapshot: Snapshot) {
        backgrounds.removeSubrange(snapshot.backgrounds...)
        content.removeSubrange(snapshot.content...)
        bookmarks.removeSubrange(snapshot.bookmarks...)
        lastPage = snapshot.page
        markers = snapshot.markers
        insideMarker = snapshot.inside
        positive = 0
        negative = 0
        floats.truncate(snapshot.floats)
        snapshot.container?.truncate(snapshot.pending)
        fixedBoxes.truncate(snapshot.fixed)
        // Names are only added, or the last one replaced on the same page.
        pageNames.removeSubrange(snapshot.pageNames...)
        if snapshot.pageNames > 0 { pageNames[pageNames.count - 1] = snapshot.lastName }
        flowName = snapshot.flowName
        nameChanges.removeSubrange(snapshot.nameChanges...)
        // Only the page being filled can have been named since; the pages after it come again with the restored name.
        if snapshot.currentPage < pages.count {
            pages.removeSubrange((snapshot.currentPage + 1)...)
            pages[snapshot.currentPage] = snapshot.current
        }
    }

    /// - Parameters:
    ///   - pageBox: The paper and margins of the page at an index with a name.
    init(_ fonts: CssFonts, pageBox: @escaping (Int, String?) -> CssPageBox, warn: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) {
        self.fonts = fonts
        inline = CssInlineLayout(fonts)
        sizing = CssTableSizing(inline)
        pageBoxOf = pageBox
        pages = [(0, pageBox(0, nil))]
        self.warn = warn
        self.isCancelled = isCancelled
    }

    /// The drawings in painting order, without those clipped away on pages the document does not have.
    var operations: [CssOperation] { (canvas + painted()).filter { $0.page <= lastPage } }

    var pageCount: Int { lastPage + 1 }

    /// Where the flow ended: the height of what was laid out.
    var height: Double { y }

    /// The min-content and max-content widths of a box with its margins, borders and padding (a margin box's, step 10e).
    func intrinsic(_ box: CssBlock) throws -> (min: Double, max: Double) {
        inline.inlineBlockSize = { [unowned self] box, lineWidth in try self.inlineBlockSize(box, lineWidth) }
        inline.outerIntrinsic = { [unowned self] box in try self.outerIntrinsic(box) }
        inline.pageHeight = { [unowned self] in self.pageHeight(self.page(self.y)) }
        return try outerIntrinsic(box)
    }

    /// The name of the page each named run of pages starts on (CSS Paged Media §7.1), in page order.
    private var pageNames: [(page: Int, name: String?)] = []
    // The page name of the box being laid out (its own or its ancestor's), and that of the pages being filled.
    private var pageName: String?
    private var flowName: String?

    /// The name of each page (lower case), nil for an unnamed one.
    func namesOfPages() -> [String?] {
        var names = [String?](repeating: nil, count: pageCount)
        var next = 0
        var name: String?
        for page in 0..<names.count {
            while next < pageNames.count && pageNames[next].page <= page {
                name = pageNames[next].name
                next += 1
            }
            names[page] = name
        }
        return names
    }

    /// The page name a box starts with (css-page-3 §7.1): its own, else that of its first child in the flow (a top caption
    /// of a table), so a wrapper with padding around a named first child does not stay behind on the page before.
    static func startName(_ box: CssBlock) -> String? {
        var current: CssBlock? = box
        while let block = current {
            if let name = block.style.page { return name }
            if let table = block.table {
                current = table.captions.first { !$0.style.captionBottom }
            } else {
                current = block.inlines == nil ? block.children.first { !$0.style.outOfFlow && $0.style.float == "none" } : nil
            }
        }
        return nil
    }

    /// A box in the flow whose page name differs from that of the pages being filled starts a page of that name: `name`
    /// is the name the box starts with, `own` that of the box itself, which the boxes in it take unless they have their own.
    private func namePage(_ box: CssBlock, _ name: String?, _ own: String?) {
        pageName = own
        if name == flowName { return }
        // A float or absolute box from before may already reach onto the next page: the named page starts after it.
        forcedBreak()
        skipDrawnPages()
        flowName = name
        let page = self.page(y)
        nameChanges.append((box, name, pageBoxOf(page, name).areaWidth))
        if let last = pageNames.last, last.page >= page {
            pageNames[pageNames.count - 1] = (page, name)
        } else {
            pageNames.append((page, name))
        }

        // The page takes the paper of its name; the pages after it, looked at ahead, come again.
        if ensurePage(page) < pages.count {
            pages.removeSubrange((page + 1)...)
            pages[page] = (pages[page].start, pageBoxOf(page, name))
        }
    }

    /// Lays out the root box in a page area of width `width` starting at `left`.
    func layout(_ root: CssBlock, left: Double, width: Double) throws { try layout([(root, nil)], left: left, width: width) }

    /// Lays out the parts of a split box tree one after the other in one flow (step 11c): the first in a page area of
    /// width `width` starting at `left`, each other one on a new page of its name in the area of that page.
    func layout(_ parts: [(root: CssBlock, name: String?)], left: Double, width: Double) throws {
        inline.inlineBlockSize = { [unowned self] box, lineWidth in try self.inlineBlockSize(box, lineWidth) }
        inline.outerIntrinsic = { [unowned self] box in try self.outerIntrinsic(box) }
        inline.pageHeight = { [unowned self] in self.pageHeight(self.page(self.y)) }
        pageLeft = left
        pageWidth = width
        flows.append((0, left, width))
        let initial = pushContainer()
        var (left, width) = (left, width)
        for (i, part) in parts.enumerated() {
            if i > 0 {
                // The page the part starts on, named as its first box names it.
                forcedBreak()
                skipDrawnPages()
                let page = self.page(y)
                let box = pageBoxOf(page, part.name)
                (left, width) = (box.left, box.areaWidth)
                flows.append((page, left, width))
            }
            try block(part.root, left, width)
            _ = try resolve()
        }

        // The page holds the floats that reach below the content.
        y = max(y, floatBottom("both"))
        try use(endPage(y))

        // Boxes positioned against the first page, then those fixed on every page.
        // shortcut: absolute boxes without a positioned ancestor take the first page's area also in a later part of a split
        // tree, off by the difference of the left margins there; a containing block per part when it matters.
        try popContainer(initial, (pageLeft, 0, pageWidth, pageHeight(0)))
        try layoutFixed()
    }

    // The flow's area from a page on: its left edge and width (step 11c, one entry per part of a split tree).
    private var flows: [(page: Int, left: Double, width: Double)] = []

    /// The left edge and width of the flow on a page.
    func flow(_ page: Int) -> (left: Double, width: Double) {
        let flow = flows.last { $0.page <= page }!
        return (flow.left, flow.width)
    }

    /// The boxes that started a page of another name, with the name and the area width of that page, in layout order.
    private(set) var nameChanges: [(box: CssBlock, name: String?, width: Double)] = []

    /// Moves a page start past the pages already drawn on (a float or absolute box reaching onto them).
    private func skipDrawnPages() {
        while y > Self.epsilon && page(y) <= lastPage { y = nextPageStart(y) }
    }

    /// The named destination of a box with an id and its string-set assignments, where the box starts. An assignment of a
    /// box that starts its page stands at the top of the page area; those of a repeated table header are not taken again.
    private func anchor(_ box: CssBlock, _ top: Double, _ startsPage: Bool? = nil) throws {
        let id = box.id.flatMap { $0.isEmpty ? nil : $0 }
        guard id != nil || box.strings != nil else { return }
        let page = page(top)
        try use(page)
        if let id { bookmarks.append((page, id, paperY(top, page), nil)) }
        if repeating == 0 {
            let y = startsPage ?? atPageStart(top) ? pageBox(page).top : paperY(top, page)
            for set in box.strings ?? [] { bookmarks.append((page, set.name, y, set)) }
        }
    }

    /// The index of a page, its pages before it laid out (with the name of the pages being filled) when they are not yet.
    /// Beyond the page limit no page is kept: those after it repeat the last one, and placing anything there fails (`use`).
    @discardableResult
    private func ensurePage(_ page: Int) -> Int {
        while pages.count <= page && pages.count <= ResourceLimits.default.maxPages {
            let last = pages[pages.count - 1]
            pages.append((last.start + last.box.areaHeight, pageBoxOf(pages.count, flowName)))
        }
        return page
    }

    private func pageAt(_ page: Int) -> (start: Double, box: CssPageBox) {
        if ensurePage(page) < pages.count { return pages[page] }
        let last = pages[pages.count - 1]
        return (last.start + Double(page - pages.count + 1) * last.box.areaHeight, last.box)
    }

    private func pageStart(_ page: Int) -> Double { pageAt(page).start }

    private func pageHeight(_ page: Int) -> Double { pageAt(page).box.areaHeight }

    /// The page a flow position is on: the last one starting at or before it.
    private func page(_ y: Double) -> Int {
        guard y + Self.epsilon >= 0 else { return 0 }
        while pages.count <= ResourceLimits.default.maxPages, pages[pages.count - 1].start + pages[pages.count - 1].box.areaHeight <= y + Self.epsilon {
            ensurePage(pages.count)
        }
        let last = pages[pages.count - 1]
        if last.start + last.box.areaHeight <= y + Self.epsilon {
            return pages.count - 1 + Int(min(Double(Int.max / 2), ((y + Self.epsilon - last.start) / last.box.areaHeight).rounded(.down)))
        }
        var (low, high) = (0, pages.count - 1)
        while low < high {
            let middle = (low + high + 1) / 2
            if pages[middle].start <= y + Self.epsilon { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The page an end position belongs to: one that falls on a page break ends the page before it.
    private func endPage(_ y: Double) -> Int { page(y - 2 * Self.epsilon) }

    private func atPageStart(_ y: Double) -> Bool { y - pageStart(page(y)) < Self.epsilon }

    private func nextPageStart(_ y: Double) -> Double { pageStart(page(y) + 1) }

    /// Whether a height fits on the page after the one a flow position is on (where it moves to).
    private func fitsNextPage(_ height: Double, _ y: Double) -> Bool { height <= pageHeight(page(y) + 1) }

    /// The height on the paper (from its top) of a flow position on its page.
    private func paperY(_ y: Double, _ page: Int) -> Double { pageBox(page).top + (y - pageStart(page)) }

    /// The PDF y (from the bottom of the paper) of a flow position on its page.
    private func pdfY(_ y: Double, _ page: Int) -> Double { pageBox(page).height - paperY(y, page) }

    private func use(_ page: Int) throws {
        guard page > lastPage else { return }
        if page >= ResourceLimits.default.maxPages { throw RegletError.validation("The HTML document lays out to too many pages.") }
        lastPage = page
    }

    private func newSlot() -> CssSlot {
        let slot = CssSlot(layer, stack: stack, clip: clip)
        backgrounds.append(slot)
        return slot
    }

    private func draw(_ page: Int, _ draw: @escaping (PdfCanvasPage) -> Void) throws {
        try use(page)
        var draw = draw
        if repeating > 0 {
            // A repeated table header is a pagination artifact: its content is tagged once, where it first stands.
            let repeated = draw
            draw = { page in
                page.layoutBeginArtifact()
                repeated(page)
                page.layoutEndArtifact()
            }
        }
        content.append(CssOperation(page: page, draw: draw, stack: stack, clip: clip))
    }

    /// Draws content: marked as its element's, or as an artifact without one.
    private static func tagged(_ page: PdfCanvasPage, _ tag: PdfTag?, _ key: Int64, _ draw: () -> Void) {
        if let tag { page.layoutBeginTagged(tag, key: key) } else { page.layoutBeginArtifact() }
        draw()
        if tag != nil { page.layoutEndTagged() } else { page.layoutEndArtifact() }
    }

    private func margin(_ margin: Double) {
        if margin >= 0 { positive = max(positive, margin) } else { negative = min(negative, margin) }
    }

    /// Places the collapsed margins: the boxes waiting for their top get it. A margin that reaches over a page break
    /// ends there, so the content after it starts at the top of the next page.
    private func resolve() throws -> [Frame] {
        let before = y
        var after = before + positive + negative
        let pageStart = self.pageStart(page(before))
        if after < pageStart {
            after = pageStart
        } else if page(after) > page(before) && !atPageStart(after) {
            after = nextPageStart(before)
        }
        y = after
        positive = 0
        negative = 0
        let placed = waiting
        for frame in waiting { frame.top = y }
        waiting.removeAll()
        return placed
    }

    /// Starts a new page, dropping the margins before the break.
    private func forcedBreak() {
        breakPending = false
        if y <= Self.epsilon { return }
        if !atPageStart(y) { y = nextPageStart(y) }
        positive = 0
        negative = 0
    }

    private func flowBlock(_ box: CssBlock, _ containingLeft: Double, _ containingWidth: Double) throws {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        let style = box.style
        if forcedBreaks && (breakPending || breaks(box).before) { forcedBreak() }
        var (containingLeft, containingWidth) = (containingLeft, containingWidth)
        if style.clear != "none" && floatBottom(style.clear) > y + Self.epsilon {
            // Clearance: the box starts below the floats (shortcut: its top margin is taken into the clearance).
            _ = try resolve()
            y = max(y, floatBottom(style.clear))
        }
        var room: (left: Double, width: Double)?
        if (box.table != nil || box.image != nil || style.ownContext) && floatBottom("both") > y + max(0, positive) + Self.epsilon {
            // A table, picture or box with its own context does not overlap floats: it stands beside them or below.
            _ = try resolve()
            room = (containingLeft, containingWidth)
            (containingLeft, containingWidth) = beside(try needed(box, containingWidth), containingLeft, containingWidth)
        }
        if box.table != nil {
            try table(box, containingLeft, containingWidth, room: room)
            return
        }

        // Horizontal: CSS 2.1 §10.3.3, and §10.3.4 for a replaced element.
        let borderLeft = style.border[3].used, borderRight = style.border[1].used
        let borderTop = style.border[0].used, borderBottom = style.border[2].used
        let paddingLeft = style.padding[3].resolve(containingWidth), paddingRight = style.padding[1].resolve(containingWidth)
        let paddingTop = style.padding[0].resolve(containingWidth), paddingBottom = style.padding[2].resolve(containingWidth)
        let (frame, marginLeft, contentWidth, imageHeight) = Self.horizontal(
            box, containingWidth, pageHeight(page(y)) - borderTop - borderBottom - paddingTop - paddingBottom,
            borderLeft + borderRight + paddingLeft + paddingRight)
        let borderBoxLeft = containingLeft + marginLeft
        let contentLeft = borderBoxLeft + borderLeft + paddingLeft
        let borderBoxWidth = contentWidth + borderLeft + borderRight + paddingLeft + paddingRight

        // Vertical start: the top margin collapses with the margins before it unless a border or padding stands between.
        let flowBefore = y
        margin(style.margin[0].resolve(containingWidth))
        let hasTopEdge = borderTop > 0 || paddingTop > 0 || box.image != nil || box.continued
        if box.image != nil {
            // A replaced box does not break: it moves to the next page whole.
            _ = try resolve()
            let total = borderTop + paddingTop + imageHeight + paddingBottom + borderBottom
            if fitsNextPage(total, y) && page(y) != endPage(y + total) && !atPageStart(y) { y = nextPageStart(y) }
            frame.top = y
        } else if style.avoidBreakInside || hasTopEdge {
            // shortcut: a box that avoids breaks inside resolves its top margin first, so its first child's margin no longer collapses through it.
            _ = try resolve()
            frame.top = y
        } else {
            waiting.append(frame)
        }

        let start = save()
        var slot = newSlot()
        mark(box.marker, contentLeft)

        let topEdge = hasTopEdge ? borderTop + paddingTop : 0

        // overflow other than visible clips what is inside to the padding box.
        let clips = style.overflow != "visible" && box.image == nil
        let outerClip = clip
        let pagesBefore = lastPage
        func openClip() {
            guard clips else { return }
            clip = newClip()
            if style.relative { containers[containers.count - 1].clip = clip }
        }
        openClip()
        try boxContent(box, contentLeft, contentWidth, imageHeight, topEdge)
        var bottom = try close(box, frame, hasTopEdge, borderTop + paddingTop, borderBottom + paddingBottom, containingWidth)

        if style.avoidBreakInside, let top = frame.top, page(top) != endPage(bottom), fitsNextPage(bottom - top, top), !atPageStart(top) {
            // Laid out again from the top of the next page.
            restore(start)
            y = nextPageStart(top)
            frame.top = y
            clip = outerClip
            slot = newSlot()
            mark(box.marker, contentLeft)
            openClip()
            try boxContent(box, contentLeft, contentWidth, imageHeight, topEdge)
            bottom = try close(box, frame, hasTopEdge, borderTop + paddingTop, borderBottom + paddingBottom, containingWidth)
        }

        if let own = box.marker {
            let pending = markers.count
            markers.removeAll { $0.marker === own }
            if markers.count < pending || insideMarker === own {
                // A list item without a line: its marker stands at its top.
                if insideMarker === own { insideMarker = nil }
                try drawMarker(own, contentLeft, frame.top! + inline.strut(own.style).top)
            }
        }

        if let anchorTop = frame.top {
            // Nothing but margins before it on its page: it starts the page (for string(name, start)).
            try anchor(box, anchorTop, atPageStart(flowBefore) || page(anchorTop) > page(flowBefore))
        }

        paddingBox = (borderBoxLeft + borderLeft, frame.top! + borderTop, borderBoxWidth - borderLeft - borderRight, bottom - borderBottom)
        if clips {
            setClip(clip, paddingBox)
            clip = outerClip
            dropClippedPages(pagesBefore, bottom)
        }
        try paint(slot, style, borderBoxLeft, frame.top!, borderBoxWidth, bottom)
        if forcedBreaks && (style.itemContainer ? breaks(box).after : style.breakAfter == .page) { breakPending = true }
    }

    /// A list item's marker waits for the first line inside the item: an outside marker beside it (the markers of items
    /// that start with another item all stand at that line), an inside marker opening it.
    private func mark(_ marker: CssMarker?, _ contentLeft: Double) {
        guard let marker else { return }
        if marker.inside { insideMarker = marker } else { markers.append((marker, contentLeft)) }
    }

    /// The frame, left margin, used width and, for a replaced element, height of a box.
    private static func horizontal(
        _ box: CssBlock, _ containingWidth: Double, _ pageHeight: Double, _ edges: Double
    ) -> (Frame, marginLeft: Double, contentWidth: Double, imageHeight: Double) {
        let style = box.style
        let left = style.margin[3], right = style.margin[1]
        let boxEdges = style.borderBox ? edges : 0
        var imageHeight = 0.0
        var width: Double?
        if let image = box.image {
            let size = CssImageSize.resolve(image, style, containingWidth, pageHeight)
            width = size.width
            imageHeight = size.height
        } else if !style.width.isAuto {
            width = style.width.resolve(containingWidth) - boxEdges
        }

        let maxWidth = style.maxWidth.isNone ? Double.infinity : style.maxWidth.resolve(containingWidth) - boxEdges
        let minWidth = style.minWidth.resolve(containingWidth) - boxEdges
        if let fixed = width { width = max(min(fixed, maxWidth), minWidth) }

        if width == nil {
            let marginLeft = left.resolve(containingWidth)
            let auto = containingWidth - marginLeft - right.resolve(containingWidth) - edges
            let contentWidth = max(0, max(min(auto, maxWidth), minWidth))
            if contentWidth < auto && (left.isAuto || right.isAuto) {
                width = contentWidth
            } else {
                return (Frame(), marginLeft, contentWidth, imageHeight)
            }
        }

        let contentWidth = max(0, width!)
        let free = containingWidth - contentWidth - edges
        let marginLeft: Double
        switch (left.isAuto, right.isAuto) {
        case (true, true): marginLeft = max(0, free / 2)
        case (true, false): marginLeft = max(0, free - right.resolve(containingWidth))
        default: marginLeft = left.resolve(containingWidth)
        }
        return (Frame(), marginLeft, contentWidth, imageHeight)
    }

    private func boxContent(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double, _ imageHeight: Double, _ topEdge: Double) throws {
        if box.style.ownContext {
            try ownContext(box, contentLeft, contentWidth, imageHeight, topEdge)
        } else {
            try content(box, contentLeft, contentWidth, imageHeight, topEdge)
        }
    }

    private func content(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double, _ imageHeight: Double, _ topEdge: Double) throws {
        y += topEdge
        if let image = box.image {
            let top = y
            let page = page(top)
            try drawImage(page, image, contentLeft, pdfY(top + imageHeight, page), contentWidth, imageHeight, box.tag)
            y = top + imageHeight
        } else if box.inlines != nil {
            try lines(box, contentLeft, contentWidth)
        } else if box.style.itemContainer {
            try layOutItems(box, contentLeft, contentWidth)
        } else {
            for child in box.children { try block(child, contentLeft, contentWidth) }
        }
    }

    /// Ends a box: its height, padding and border at the bottom, and the margin that follows it. Returns the bottom of its border box.
    private func close(_ box: CssBlock, _ frame: Frame, _ hasTopEdge: Bool, _ topEdge: Double, _ bottomEdge: Double, _ containingWidth: Double) throws -> Double {
        let style = box.style
        // A replaced box is as high as its picture, which already took the CSS height into account.
        let sized = box.image == nil
        let edges = style.borderBox ? topEdge + bottomEdge : 0
        let height: Double? = sized && style.height.kind == .points ? style.height.value - edges : nil
        let minHeight = sized && style.minHeight.kind == .points ? style.minHeight.value - edges : 0
        let maxHeight = sized && style.maxHeight.kind == .points ? style.maxHeight.value - edges : Double.infinity
        let hasBottomEdge = bottomEdge > 0 || (height ?? 0) > 0 || minHeight > 0
        var empty = false
        if frame.top == nil {
            if hasBottomEdge {
                _ = try resolve()
            } else {
                // An empty box: its margins collapse through it.
                waiting.removeAll { $0 === frame }
                frame.top = y + positive + negative
                empty = true
            }
        } else if hasBottomEdge {
            _ = try resolve()
        }

        let contentTop = frame.top! + (hasTopEdge ? topEdge : 0)
        var contentHeight = max(0, y - contentTop)
        if let height { contentHeight = max(0, height) }
        contentHeight = max(min(contentHeight, maxHeight), minHeight)
        if !empty && (hasBottomEdge || height != nil || contentHeight < y - contentTop) {
            y = contentTop + contentHeight + bottomEdge
        }

        try use(endPage(y))
        margin(style.margin[2].resolve(containingWidth))
        return y
    }

    private func lines(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double) throws {
        if CssInlineLayout.hasFloats(box) || floatBottom("both") > y + max(0, positive) + Self.epsilon {
            try floatLines(box, contentLeft, contentWidth)
            return
        }
        let lines = try inline.lines(box, contentWidth, insideMarker, isCancelled)
        if lines.isEmpty { return }
        insideMarker = nil

        let placedFrames = try resolve()
        let start = y
        let positions = self.positions(lines, box.style)
        if positions[0] > start + Self.epsilon {
            // The first line moved to the next page; the boxes that start with it move along.
            for frame in placedFrames { frame.top = positions[0] }
        }

        for (i, line) in lines.enumerated() {
            let top = positions[i]
            let page = page(top)
            let baseline = top + line.top
            for (outside, markerX) in markers { try drawMarker(outside, markerX, baseline) }
            markers.removeAll()
            try drawLine(line, page, contentLeft, baseline)
        }
        y = positions[positions.count - 1] + lines[lines.count - 1].height
    }

    /// The tops of the lines in the flow: a line that would cross a page break starts the next page, keeping orphans and widows.
    private func positions(_ lines: [CssLine], _ style: CssStyle) -> [Double] {
        var positions = [Double](repeating: 0, count: lines.count)
        var y = self.y
        var firstOnPage = 0
        var startedAtTop = atPageStart(y)
        var i = 0
        while i < lines.count {
            let height = lines[i].height
            let moves = fitsNextPage(height, y) && page(y) != endPage(y + height) && !atPageStart(y)

            // A line that starts a page exactly where the one before ended is a break as well.
            let falls = !moves && i > firstOnPage && atPageStart(y) && page(y) > page(positions[i - 1])
            if moves || falls {
                var breakAt = i
                if firstOnPage == 0 && !startedAtTop && i < style.orphans {
                    breakAt = 0
                } else if lines.count - i < style.widows {
                    let earlier = lines.count - style.widows
                    if earlier > firstOnPage && (firstOnPage > 0 || startedAtTop || earlier >= style.orphans) { breakAt = earlier }
                }
                firstOnPage = breakAt
                startedAtTop = true
                if breakAt < i || moves {
                    y = nextPageStart(breakAt < i ? positions[breakAt] : y)
                    i = breakAt
                    continue
                }
            }
            positions[i] = y
            y += height
            i += 1
        }
        return positions
    }

    private func drawLine(_ line: CssLine, _ page: Int, _ contentLeft: Double, _ baseline: Double) throws {
        var x = contentLeft + line.left
        for atom in line.atoms {
            atom.x = x
            x += atom.width + atom.extra
        }

        let pdfBaseline = pdfY(baseline, page)
        let hidden = !line.atoms.isEmpty && line.atoms.allSatisfy { $0.style.hidden }

        // Backgrounds of inline elements behind the text, the outer element first.
        var spans: [(span: CssSpan, left: Double, right: Double, link: PdfTag?)] = []
        var indexes: [ObjectIdentifier: Int] = [:]
        for atom in line.atoms {
            var current = atom.span
            while let span = current {
                let right = atom.x + atom.width + (atom.kind == .space ? atom.extra : 0)
                if let index = indexes[ObjectIdentifier(span)] {
                    spans[index] = (span, min(spans[index].left, atom.x), max(spans[index].right, right), spans[index].link)
                } else {
                    // The link element of this line's part of a link: that of its first atom here (a link split by a block has one in each).
                    var link = atom.tag
                    while let found = link, found.role != "Link" { link = found.parent }
                    indexes[ObjectIdentifier(span)] = spans.count
                    spans.append((span, atom.x, right, link))
                }
                current = span.parent
            }
        }

        // A trailing space does not stretch a background or link.
        let lastContent = line.atoms.lastIndex { $0.kind != .space && $0.kind != .anchor }
        let contentRight = lastContent.map { line.atoms[$0].x + line.atoms[$0].width } ?? x
        for (span, left, right, linkElement) in spans.enumerated().sorted(by: { ($0.element.span.depth, $0.offset) < ($1.element.span.depth, $1.offset) }).map(\.element) {
            let spanRight = min(right, contentRight)
            if spanRight <= left { continue }
            if let background = span.style.background, !span.style.hidden {
                let font = fonts.font(span.style)
                let ascent = font.metrics.ascentEm * span.style.fontSize
                let descent = font.metrics.descentEm * span.style.fontSize
                let bottom = pdfBaseline + span.style.baselineShift - descent
                try draw(page) { $0.layoutFill(x: left, y: bottom, width: spanRight - left, height: ascent + descent, color: background) }
            }
            if let link = span.link, span.parent == nil || span.parent!.link != link {
                let (size, linkTag) = (span.style.fontSize, linkElement)
                try draw(page) { $0.layoutLink(link, x1: left, x2: spanRight, baseline: pdfBaseline, fontSize: size, tag: linkTag) }
            }
        }

        for atom in line.atoms {
            switch atom.kind {
            case .anchor where atom.set == nil || repeating == 0:
                bookmarks.append((page, atom.text, pageBox(page).height - pdfBaseline - line.top, atom.set))
            case .image where !atom.style.hidden:
                try drawImage(page, atom.image!, atom.x, pdfBaseline + atom.style.baselineShift, atom.width, atom.imageHeight, atom.tag)
            case .bullet where !atom.style.hidden:
                try drawBullet(page, atom.text, atom.style, atom.x, pdfBaseline)
            case .inlineBlock where measuring == 0:
                try layoutInlineBlock(atom, baseline)
            default:
                break
            }
        }

        if !hidden { try drawText(line, page, pdfBaseline) }
        if firstBaseline == nil { firstBaseline = baseline }
        lastBaseline = baseline
    }

    /// The words and spaces of a line as runs of one style, with their decorations.
    private func drawText(_ line: CssLine, _ page: Int, _ pdfBaseline: Double) throws {
        guard let end = line.atoms.lastIndex(where: { $0.kind != .space && $0.kind != .anchor }) else { return }
        var i = 0
        while i <= end {
            let atom = line.atoms[i]
            if (atom.kind != .word && atom.kind != .space) || atom.style.hidden {
                i += 1
                continue
            }

            // A run: atoms of the same style up to a justified space or one widened by word-spacing, which ends it (drawn, so
            // extracted text keeps the space; the PDF's word spacing does not reach the two-byte codes of embedded fonts).
            var text = atom.text
            var j = i + 1
            while j <= end, line.atoms[j].kind == .word || line.atoms[j].kind == .space, line.atoms[j].style === atom.style,
                  line.atoms[j].tag === atom.tag, line.atoms[j - 1].extra == 0, !(line.atoms[j - 1].kind == .space && atom.style.wordSpacing != 0) {
                text += line.atoms[j].text
                j += 1
            }

            let last = line.atoms[j - 1]
            let (x, right) = (atom.x, last.x + last.width)
            let style = atom.style
            let baseline = pdfBaseline + style.baselineShift
            if !CssValues.trim(text).isEmpty {
                let font = fonts.font(style).canvasFont
                let (size, color, spacing, content, tag, key) = (style.fontSize, style.color, style.letterSpacing, text, atom.tag, atom.key)
                try draw(page) { page in
                    Self.tagged(page, tag, key) { page.layoutText(content, font: font, size: size, color: color, x: x, baseline: baseline, characterSpacing: spacing) }
                }
            }
            try decorate(page, style, atom.font!, x, right + (last.kind == .space ? last.extra : 0), baseline)
            i = j
        }
    }

    private func decorate(_ page: Int, _ style: CssStyle, _ font: CssFont, _ left: Double, _ right: Double, _ baseline: Double) throws {
        if style.decorations.isEmpty || right <= left { return }
        let size = style.fontSize
        let thickness = max(size * 0.05, 0.5)
        let color = style.color
        if style.decorations.contains(.underline) {
            try draw(page) { $0.layoutRule(x1: left, x2: right, y: baseline - size * 0.1, thickness: thickness, color: color) }
        }
        if style.decorations.contains(.lineThrough) {
            try draw(page) { $0.layoutRule(x1: left, x2: right, y: baseline + size * 0.3, thickness: thickness, color: color) }
        }
        if style.decorations.contains(.overline) {
            let ascent = font.metrics.ascentEm * size
            try draw(page) { $0.layoutRule(x1: left, x2: right, y: baseline + ascent, thickness: thickness, color: color) }
        }
    }

    /// A picture: the content of its figure element, or an artifact without one (an empty `alt`).
    private func drawImage(_ page: Int, _ image: CssImage, _ x: Double, _ bottom: Double, _ width: Double, _ height: Double, _ tag: PdfTag?) throws {
        if width <= 0 || height <= 0 { return }
        let warn = self.warn
        try draw(page) {
            $0.layoutImage(image.data, type: image.type, x: x, y: bottom, width: width, height: height, tag: tag) { warn("HTML to PDF: " + $0) }
        }
    }

    /// An outside marker: a bullet left of the first line, or the marker text ending at the content edge.
    private func drawMarker(_ marker: CssMarker, _ contentLeft: Double, _ baseline: Double) throws {
        if marker.style.hidden { return }
        let page = endPage(baseline)
        let pdfBaseline = pdfY(baseline, page)
        let style = marker.style
        let font = fonts.font(style)
        let space = font.measure(" ", style.fontSize)
        if CssMarkers.isBullet(marker.type) {
            try drawBullet(page, marker.type, style, contentLeft - space - style.fontSize * 0.55, pdfBaseline)
            return
        }

        // The marker ends one space before the content; the space is drawn so extracted text keeps it.
        let text = CssMarkers.text(marker.type, marker.ordinal)
        let x = contentLeft - space - font.measure(text, style.fontSize)
        let (canvasFont, size, color, tag) = (font.canvasFont, style.fontSize, style.color, marker.tag)
        try draw(page) { page in
            Self.tagged(page, tag, tag?.key ?? 0) { page.layoutText(text + " ", font: canvasFont, size: size, color: color, x: x, baseline: pdfBaseline) }
        }
    }

    private func drawBullet(_ page: Int, _ type: String, _ style: CssStyle, _ left: Double, _ pdfBaseline: Double) throws {
        let size = style.fontSize * 0.35
        let bottom = pdfBaseline + style.fontSize * 0.3 - size / 2
        let color = style.color
        try draw(page) { canvas in
            switch type {
            case "square":
                canvas.layoutFill(x: left, y: bottom, width: size, height: size, color: color)
            case "circle":
                canvas.layoutStrokeRounded(x: left + size * 0.08, y: bottom + size * 0.08, width: size * 0.84, height: size * 0.84,
                                           radius: size, lineWidth: size * 0.16, color: color)
            default:
                canvas.layoutFill(x: left, y: bottom, width: size, height: size, radius: size / 2, color: color)
            }
        }
    }

    /// The background and borders of a box, slice by slice over the pages it covers.
    private func paint(_ slot: CssSlot, _ style: CssStyle, _ left: Double, _ top: Double, _ width: Double, _ bottom: Double) throws {
        let hasBorder = style.border.contains { $0.visible }
        if style.hidden || (style.background == nil && !hasBorder) || width <= 0 || (bottom - top <= Self.epsilon && !hasBorder) { return }

        let first = page(top)
        let last = max(first, endPage(bottom))
        for page in first...last {
            try use(page)
            let sliceTop = max(top, pageStart(page))
            let sliceBottom = min(bottom, pageStart(page + 1))
            let (pdfTop, pdfBottom) = (pdfY(sliceTop, page), pdfY(sliceBottom, page))
            let radius = first == last ? style.borderRadius : 0
            let (drawTop, drawBottom) = (page == first, page == last)
            if let background = style.background {
                slot.operations.append(CssOperation(page: page) {
                    $0.layoutFill(x: left, y: pdfBottom, width: width, height: pdfTop - pdfBottom, radius: radius, color: background)
                })
            }
            if hasBorder {
                let borders = style.border
                slot.operations.append(CssOperation(page: page) {
                    Self.borders($0, borders, left, pdfBottom, width, pdfTop - pdfBottom, radius, drawTop, drawBottom)
                })
            }
        }
    }

    private static func borders(
        _ canvas: PdfCanvasPage, _ borders: [CssBorder], _ x: Double, _ y: Double, _ width: Double, _ height: Double,
        _ radius: Double, _ top: Bool, _ bottom: Bool
    ) {
        let uniform = borders.allSatisfy { $0 == borders[0] } && top && bottom
        if uniform && radius > 0 && borders[0].style == .solid {
            let w = borders[0].used
            canvas.layoutStrokeRounded(x: x + w / 2, y: y + w / 2, width: width - w, height: height - w,
                                       radius: max(0, radius - w / 2), lineWidth: w, color: borders[0].color ?? .black)
            return
        }

        // Top, right, bottom, left as bands inside the border box.
        side(canvas, borders[0], top, x, y + height - borders[0].used, width, borders[0].used, horizontal: true)
        side(canvas, borders[1], true, x + width - borders[1].used, y, borders[1].used, height, horizontal: false)
        side(canvas, borders[2], bottom, x, y, width, borders[2].used, horizontal: true)
        side(canvas, borders[3], true, x, y, borders[3].used, height, horizontal: false)
    }

    private static func side(
        _ canvas: PdfCanvasPage, _ border: CssBorder, _ draw: Bool, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
        horizontal: Bool
    ) {
        guard draw, border.visible, width > 0, height > 0 else { return }
        let color = border.color ?? .black
        switch border.style {
        case .dashed, .dotted:
            let style: TextUnderlineStyle = border.style == .dashed ? .dashed : .dotted
            if horizontal {
                canvas.layoutLine(x1: x, y1: y + height / 2, x2: x + width, y2: y + height / 2, width: height, color: color, style: style)
            } else {
                canvas.layoutLine(x1: x + width / 2, y1: y, x2: x + width / 2, y2: y + height, width: width, color: color, style: style)
            }
        case .double where border.used >= 3 * CssValues.pixel:
            if horizontal {
                canvas.layoutFill(x: x, y: y, width: width, height: height / 3, color: color)
                canvas.layoutFill(x: x, y: y + height * 2 / 3, width: width, height: height / 3, color: color)
            } else {
                canvas.layoutFill(x: x, y: y, width: width / 3, height: height, color: color)
                canvas.layoutFill(x: x + width * 2 / 3, y: y, width: width / 3, height: height, color: color)
            }
        default:
            canvas.layoutFill(x: x, y: y, width: width, height: height, color: color)
        }
    }

    /// The background of the root or body element covers every page (CSS 2.1 §14.2, as a PDF converter prints backgrounds).
    func paintCanvas(_ background: Color) {
        for page in 0...lastPage {
            // The whole paper, against the move of the page's drawings to its left margin.
            let paper = pageBox(page)
            let x = flow(page).left - paper.left
            canvas.append(CssOperation(page: page) { $0.layoutFill(x: x, y: 0, width: paper.width, height: paper.height, color: background) })
        }
    }
}

// MARK: - Tables (step 10b)

/// The table layout of step 10b (CSS 2.1 §17), as .NET `CssLayout.Tables`: the table box with its captions, the rows one
/// after another in the flow, each cell a block formatting context of its own. A row that fits on a page moves to the
/// next one whole, and the header rows repeat on every page the table continues on.
extension CssLayout {
    /// A cell as a row pass placed it: the top and width of its box, its height (at least its CSS height), the height of
    /// its content with padding and borders, its background slot, and where its drawings stand in the lists.
    private struct PlacedCell {
        var top = 0.0
        var left = 0.0
        var width = 0.0
        var height = 0.0
        var natural = 0.0
        var slot = CssSlot(0)
        var drawn = (backgrounds: 0, backgroundsEnd: 0, content: 0, contentEnd: 0, bookmarks: 0, bookmarksEnd: 0)
        var markers: [(marker: CssMarker, x: Double)] = []
        var inside: CssMarker?
    }

    /// A cell box whose collapsed borders are drawn once the table is laid out.
    private struct CellEdges {
        let cell: CssGridCell
        let left: Double
        let width: Double
        let top: Double
        let bottom: Double
    }

    /// The cells spanning rows that have started and not ended yet.
    private final class PendingCells {
        var cells: [CssGridCell] = []
    }

    /// The column positions and spacing a table's rows are laid out with.
    private struct TableFrame {
        let pending = PendingCells()
        let grid: CssTableGrid
        let x: [Double]
        let collapse: Bool
        let spacingX: Double
        let spacingY: Double
    }

    // Cells holding tables are aligned in the outer two table levels only, so nested tables are laid out a bounded number of times.
    private static var alignedTableDepth: Int { 2 }

    /// - Parameters:
    ///   - room: The containing block before floats narrowed it, to measure the room again on a new page.
    ///   - restarted: Laid out again at the top of a page: the margin above was dropped at the break.
    private func table(
        _ box: CssBlock, _ containingLeft: Double, _ containingWidth: Double, room: (left: Double, width: Double)? = nil, restarted: Bool = false
    ) throws {
        let style = box.style
        let (grid, outer) = try sizing.grid(box)
        let edges = CssTableSizing.edges(box, grid, outer, containingWidth)
        let left = style.margin[3], right = style.margin[1]
        let available = containingWidth - (left.isAuto ? 0 : left.resolve(containingWidth)) - (right.isAuto ? 0 : right.resolve(containingWidth))
        let (width, columns) = try sizing.layout(box, grid, edges, containingWidth, available)
        let free = containingWidth - width
        let marginLeft: Double
        switch (left.isAuto, right.isAuto) {
        case (true, true): marginLeft = max(0, free / 2)
        case (true, false): marginLeft = max(0, free - right.resolve(containingWidth))
        default: marginLeft = left.resolve(containingWidth)
        }
        let tableLeft = containingLeft + marginLeft

        // A table's margins collapse with its siblings', never with its content.
        let flowBefore = y
        if !restarted {
            margin(style.margin[0].resolve(containingWidth))
            _ = try resolve()
        }
        var outerTop = y
        let state = save()

        // A table whose first row moves to the next page, or that avoids breaks inside and fits on a page, starts there
        // again whole: its captions, top border and background go along.
        let placed = try tableBody(box, outer, tableLeft, width, columns, containingWidth, outerTop, mayRestart: !atPageStart(outerTop))
        if !placed || (style.avoidBreakInside && page(outerTop) != endPage(y) && fitsNextPage(y - outerTop, outerTop) && !atPageStart(outerTop)) {
            restore(state)
            outerTop = nextPageStart(outerTop)
            y = outerTop
            if let before = room {
                // Beside floats the table was narrower: on the new page it takes the room there.
                let (roomLeft, roomWidth) = beside(try needed(box, before.width), before.left, before.width)
                if abs(roomLeft - containingLeft) > Self.epsilon || abs(roomWidth - containingWidth) > Self.epsilon {
                    try table(box, roomLeft, roomWidth, room: before, restarted: true)
                    return
                }
            }
            _ = try tableBody(box, outer, tableLeft, width, columns, containingWidth, outerTop, mayRestart: false)
        }

        try use(endPage(y))
        paddingBox = (tableLeft, outerTop, width, y)
        try anchor(box, outerTop, atPageStart(flowBefore) || atPageStart(outerTop) || page(outerTop) > page(flowBefore))
        margin(style.margin[2].resolve(containingWidth))
        if style.breakAfter == .page && forcedBreaks { breakPending = true }
    }

    /// The captions, the table box and its rows from `outerTop`. False when the table should start on the next page.
    private func tableBody(
        _ box: CssBlock, _ outer: (top: Double, right: Double, bottom: Double, left: Double), _ tableLeft: Double, _ width: Double,
        _ columns: [Double], _ containingWidth: Double, _ outerTop: Double, mayRestart: Bool
    ) throws -> Bool {
        let style = box.style
        let grid = try sizing.grid(box).grid
        let collapse = style.borderCollapse
        y = outerTop
        for caption in box.table!.captions where !caption.style.captionBottom { try block(caption, tableLeft, width) }
        _ = try resolve()
        let tableTop = y
        let tableSlot = newSlot()

        let borderTop, borderBottom, borderLeft, paddingTop, paddingBottom, paddingLeft, spacingX, spacingY: Double
        if collapse {
            (borderTop, borderBottom, borderLeft) = (outer.top / 2, outer.bottom / 2, outer.left / 2)
            (paddingTop, paddingBottom, paddingLeft, spacingX, spacingY) = (0, 0, 0, 0, 0)
        } else {
            (borderTop, borderBottom, borderLeft) = (style.border[0].used, style.border[2].used, style.border[3].used)
            paddingTop = style.padding[0].resolve(containingWidth)
            paddingBottom = style.padding[2].resolve(containingWidth)
            paddingLeft = style.padding[3].resolve(containingWidth)
            (spacingX, spacingY) = (style.borderSpacingX, style.borderSpacingY)
        }

        // The left edge of each column's cell boxes; a cell spans to the left edge of the column after it, less the spacing.
        var x = [Double](repeating: 0, count: grid.columns + 1)
        x[0] = tableLeft + borderLeft + paddingLeft + spacingX
        for c in 0..<grid.columns { x[c + 1] = x[c] + columns[c] + spacingX }

        y = tableTop + borderTop + paddingTop + (grid.rows.isEmpty ? 0 : spacingY)
        var cellEdges: [CellEdges] = []
        let frame = TableFrame(grid: grid, x: x, collapse: collapse, spacingX: spacingX, spacingY: spacingY)
        if try !rows(frame, &cellEdges, mayRestart, outerTop) { return false }
        y += paddingBottom + borderBottom

        // shortcut: a table taller by its height than its rows leaves the room at its bottom (a browser gives it to the rows).
        if style.height.kind == .points { y = max(y, tableTop + style.height.value) }

        let tableBottom = y
        if collapse {
            try fill(tableSlot, style.hidden ? nil : style.background, tableLeft, tableTop, width, tableBottom)
            try drawCollapsedBorders(newSlot(), cellEdges)
        } else {
            try paint(tableSlot, style, tableLeft, tableTop, width, tableBottom)
        }
        for caption in box.table!.captions where caption.style.captionBottom { try block(caption, tableLeft, width) }
        _ = try resolve()
        return true
    }

    /// The rows in display order, block by block (rows joined by cells spanning rows make one block): a block that fits
    /// on a page moves to the next one whole, with the header repeated before it. Returns false when the first block
    /// should move and the table may start on the next page instead.
    private func rows(_ frame: TableFrame, _ cellEdges: inout [CellEdges], _ mayRestart: Bool, _ outerTop: Double) throws -> Bool {
        let grid = frame.grid
        var placed = [PlacedCell](repeating: PlacedCell(), count: grid.cells.count)
        var bodyStarted = false
        var breakAfter = false
        var lastPage = -1
        // The header repeats when it takes at most a quarter of the page (as Firefox; a taller one would crowd out the rows).
        var headerHeight = Double.infinity
        // Where a header repeated at the top of a page ends: a row there gains nothing by moving.
        var headerEnd = Double.nan
        var r = 0

        func repeats() -> Bool { grid.headerRows > 0 && headerHeight <= pageHeight(page(outerTop)) / 4 }

        func repeatHeader() throws {
            let top = y
            // The absolute boxes of the header stand where it was first laid out.
            repeating += 1
            defer { repeating -= 1 }
            for h in 0..<grid.headerRows { y = try row(frame, h, y, &placed, &cellEdges) + frame.spacingY }
            if atPageStart(top) { headerEnd = y }
        }

        func block(_ first: Int, _ last: Int, _ start: Double) throws -> Double {
            var (top, bottom) = (start, start)
            for index in first...last {
                bottom = try row(frame, index, top, &placed, &cellEdges)
                top = bottom + frame.spacingY
            }
            return bottom
        }

        while r < grid.rows.count {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            let end = grid.blockEnd[r]
            let header = r < grid.headerRows
            if !header && forcedBreaks && (breakAfter || grid.rows[r].row.style.breakBefore == .page) && !atPageStart(y) && lastPage >= 0 {
                y = nextPageStart(y)
            }
            breakAfter = false

            // A body row that starts a page the table continues on: the header comes first.
            if !header && repeats() && lastPage >= 0 && page(y) > lastPage { try repeatHeader() }

            let start = save()
            let edges = cellEdges.count
            var top = y
            var bottom = try block(r, end, top)
            if page(top) != endPage(bottom) && fitsNextPage(bottom - top, top) && !atPageStart(top) && top != headerEnd {
                if mayRestart && !bodyStarted && fitsNextPage(bottom - outerTop, outerTop) { return false }
                restore(start)
                cellEdges.removeSubrange(edges...)
                frame.pending.cells.removeAll()
                y = nextPageStart(top)
                if !header && repeats() { try repeatHeader() }
                top = y
                bottom = try block(r, end, top)
            }
            if header && end == grid.headerRows - 1 && headerHeight.isInfinite { headerHeight = bottom - outerTop }
            if !header { bodyStarted = true }
            lastPage = endPage(bottom)
            breakAfter = grid.rows[end].row.style.breakAfter == .page
            y = bottom + frame.spacingY
            r = end + 1
        }
        return true
    }

    /// Lays out a row from `top`, aligns its cells vertically and paints the cells that end in it. Returns its bottom.
    private func row(_ frame: TableFrame, _ r: Int, _ top: Double, _ placed: inout [PlacedCell], _ cellEdges: inout [CellEdges]) throws -> Double {
        let grid = frame.grid
        for cell in grid.starting[r] where cell.rowSpan > 1 { frame.pending.cells.append(cell) }
        let rowStyle = grid.rows[r].row.style
        var bottom = top + (rowStyle.height.kind == .points ? rowStyle.height.value : 0)
        for cell in grid.starting[r] {
            placed[cell.index] = try placeCell(frame, cell, top, 0)
            if cell.rowSpan == 1 { bottom = max(bottom, top + placed[cell.index].height) }
        }
        for cell in grid.ending[r] where cell.rowSpan > 1 {
            bottom = max(bottom, placed[cell.index].top + placed[cell.index].height)
        }

        // Cells shorter than their rows stand in the middle or at the bottom: laid out again lower, when the cell's box stays
        // on one page. A cell spanning rows is aligned in its last row. Only those cells are laid out again; their drawings
        // are taken out first, the last one first, and the cells spanning on past this row keep track of where theirs stand.
        var shifts: [(cell: CssGridCell, top: Double, shift: Double)] = []
        for cell in grid.starting[r].filter({ $0.rowSpan == 1 }) + grid.ending[r].filter({ $0.rowSpan > 1 }) {
            let factor: Double
            switch cell.style.verticalAlign {
            case "middle": factor = 0.5
            case "bottom": factor = 1
            default: factor = 0
            }
            let cellTop = placed[cell.index].top
            let room = bottom - cellTop - placed[cell.index].natural
            if factor > 0 && room > Self.epsilon && page(cellTop) == endPage(bottom)
                && (cellDepth < Self.alignedTableDepth || !sizing.containsTable(cell.cell.block)) {
                shifts.append((cell, cellTop, room * factor))
            }
        }
        for item in shifts.sorted(by: { placed[$0.cell.index].drawn.backgrounds > placed[$1.cell.index].drawn.backgrounds }) {
            let drawn = placed[item.cell.index].drawn
            bookmarks.removeSubrange(drawn.bookmarks..<drawn.bookmarksEnd)
            content.removeSubrange(drawn.content..<drawn.contentEnd)
            backgrounds.removeSubrange(drawn.backgrounds..<drawn.backgroundsEnd)
            let lengths = (drawn.backgroundsEnd - drawn.backgrounds, drawn.contentEnd - drawn.content, drawn.bookmarksEnd - drawn.bookmarks)
            for pending in frame.pending.cells where pending.lastRow > r && placed[pending.index].drawn.backgrounds > drawn.backgrounds {
                let later = placed[pending.index].drawn
                placed[pending.index].drawn = (later.backgrounds - lengths.0, later.backgroundsEnd - lengths.0, later.content - lengths.1,
                                               later.contentEnd - lengths.1, later.bookmarks - lengths.2, later.bookmarksEnd - lengths.2)
            }
        }
        // Each cell again from the list markers as they stood before it (a marker its first line drew goes along).
        if !shifts.isEmpty {
            let (savedMarkers, savedInside) = (markers, insideMarker)
            for (cell, cellTop, shift) in shifts {
                (markers, insideMarker) = (placed[cell.index].markers, placed[cell.index].inside)
                placed[cell.index] = try placeCell(frame, cell, cellTop, shift)
            }
            (markers, insideMarker) = (savedMarkers, savedInside)
        }
        frame.pending.cells.removeAll { $0.lastRow <= r }

        for cell in grid.ending[r] { try paintCell(grid, cell, placed[cell.index], bottom, frame.collapse, &cellEdges) }
        return bottom
    }

    /// Lays out a cell whose box starts at `top`, its content lowered by `shift`.
    private func placeCell(_ frame: TableFrame, _ cell: CssGridCell, _ top: Double, _ shift: Double) throws -> PlacedCell {
        let left = frame.x[cell.column]
        let width = max(0, frame.x[cell.column + cell.columnSpan] - left - frame.spacingX)
        let (insetLeft, insetRight) = CssTableSizing.insets(cell, frame.collapse, width)
        let insetTop = cell.style.padding[0].resolve(width) + (frame.collapse ? cell.edges[0].used / 2 : cell.edges[0].used)
        let insetBottom = cell.style.padding[2].resolve(width) + (frame.collapse ? cell.edges[2].used / 2 : cell.edges[2].used)
        let (backgroundsStart, contentStart, bookmarksStart) = (backgrounds.count, content.count, bookmarks.count)
        let (markersBefore, insideBefore) = (markers, insideMarker)
        let slot = newSlot()
        let height = try layoutCell(cell.cell.block, left + insetLeft, max(0, width - insetLeft - insetRight), top + insetTop + shift)
        let natural = insetTop + height + insetBottom
        var boxHeight = natural
        if cell.style.height.kind == .points {
            boxHeight = max(boxHeight, cell.style.height.value + (cell.style.borderBox ? 0 : insetTop + insetBottom))
        }
        return PlacedCell(
            top: top, left: left, width: width, height: max(boxHeight, shift + natural), natural: natural, slot: slot,
            drawn: (backgroundsStart, backgrounds.count, contentStart, content.count, bookmarksStart, bookmarks.count),
            markers: markersBefore, inside: insideBefore)
    }

    /// The content of a cell, a block formatting context: margins inside it stay inside. Returns its height.
    private func layoutCell(_ block: CssBlock, _ left: Double, _ width: Double, _ top: Double) throws -> Double {
        let height = try contained(block, left, width, top)
        y = top + height
        try anchor(block, top)
        return height
    }

    /// The layers under a cell's content (CSS 2.1 §17.5.1): column group, column, row group, row, then the cell itself.
    private func paintCell(_ grid: CssTableGrid, _ cell: CssGridCell, _ placed: PlacedCell, _ bottom: Double, _ collapse: Bool, _ cellEdges: inout [CellEdges]) throws {
        let (row, group) = grid.rows[cell.row]
        let (column, columnGroup) = cell.column < grid.columnStyles.count ? grid.columnStyles[cell.column] : (nil, nil)
        for layer in [columnGroup, column, group.style, row.style] {
            if let layer, !layer.hidden { try fill(placed.slot, layer.background, placed.left, placed.top, placed.width, bottom) }
        }
        if collapse {
            try fill(placed.slot, cell.style.hidden ? nil : cell.style.background, placed.left, placed.top, placed.width, bottom)
            if !cell.style.hidden { cellEdges.append(CellEdges(cell: cell, left: placed.left, width: placed.width, top: placed.top, bottom: bottom)) }
        } else if !(cell.style.emptyCellsHidden && cell.isEmpty) {
            try paint(placed.slot, cell.style, placed.left, placed.top, placed.width, bottom)
        }
    }

    /// A background colour over a rectangle of the flow, slice by slice over its pages.
    private func fill(_ slot: CssSlot, _ color: Color?, _ left: Double, _ top: Double, _ width: Double, _ bottom: Double) throws {
        guard let color, width > 0, bottom - top > Self.epsilon else { return }
        let first = page(top)
        for page in first...max(first, endPage(bottom)) {
            try use(page)
            let pdfTop = pdfY(max(top, pageStart(page)), page)
            let pdfBottom = pdfY(min(bottom, pageStart(page + 1)), page)
            slot.operations.append(CssOperation(page: page) { $0.layoutFill(x: left, y: pdfBottom, width: width, height: pdfTop - pdfBottom, color: color) })
        }
    }

    /// The collapsed borders: each cell's edges centred on the grid lines, the horizontal ones reaching over the half of
    /// the vertical ones they meet. Neighbours draw a shared edge alike, so drawing it twice changes nothing.
    private func drawCollapsedBorders(_ slot: CssSlot, _ cells: [CellEdges]) throws {
        for item in cells {
            let edges = item.cell.edges
            let (top, bottom) = (item.top, item.bottom)
            let x0 = item.left - edges[3].used / 2
            let x1 = item.left + item.width + edges[1].used / 2

            func horizontal(_ border: CssBorder, _ y: Double, _ page: Int) throws {
                guard border.visible else { return }
                try use(page)
                let w = border.used
                let pdf = pdfY(y, page)
                slot.operations.append(CssOperation(page: page) { Self.side($0, border, true, x0, pdf - w / 2, x1 - x0, w, horizontal: true) })
            }

            func vertical(_ border: CssBorder, _ x: Double) throws {
                guard border.visible, bottom - top > Self.epsilon else { return }
                let w = border.used
                let first = page(top)
                for page in first...max(first, endPage(bottom)) {
                    try use(page)
                    let pdfTop = pdfY(max(top, pageStart(page)), page)
                    let pdfBottom = pdfY(min(bottom, pageStart(page + 1)), page)
                    slot.operations.append(CssOperation(page: page) { Self.side($0, border, true, x - w / 2, pdfBottom, w, pdfTop - pdfBottom, horizontal: false) })
                }
            }

            try horizontal(edges[0], top, page(top))
            try horizontal(edges[2], bottom, endPage(bottom))
            try vertical(edges[3], item.left)
            try vertical(edges[1], item.left + item.width)
        }
    }
}

/// Floats and inline-blocks of step 10c (CSS 2.1 §9.5, §10.3.5, §10.3.9), as .NET `CssLayout.Floats`: each block
/// formatting context keeps the floats placed in it; lines beside them are broken one by one to the width left free,
/// boxes that make their own context stand beside them, and `clear` moves below them. Floats and inline-blocks are
/// measured before they are placed (kept per box and width, so nested ones are measured once) and laid out once.
extension CssLayout {
    /// A float placed in the current block formatting context: its margin box in flow coordinates.
    fileprivate struct FloatBox {
        let left: Bool
        let x0: Double
        let x1: Double
        let top: Double
        let bottom: Double
    }

    /// The floats of a block formatting context, with the lowest bottom on each side kept, so a block beside no float costs nothing.
    fileprivate struct FloatList {
        private(set) var boxes: [FloatBox] = []
        private(set) var leftBottom = 0.0
        private(set) var rightBottom = 0.0
        var bottom: Double { max(leftBottom, rightBottom) }

        mutating func add(_ box: FloatBox) {
            boxes.append(box)
            if box.left { leftBottom = max(leftBottom, box.bottom) } else { rightBottom = max(rightBottom, box.bottom) }
        }

        mutating func truncate(_ count: Int) {
            guard count < boxes.count else { return }
            boxes.removeSubrange(count...)
            (leftBottom, rightBottom) = (0, 0)
            for box in boxes {
                if box.left { leftBottom = max(leftBottom, box.bottom) } else { rightBottom = max(rightBottom, box.bottom) }
            }
        }
    }

    fileprivate struct MeasureKey: Hashable {
        let box: ObjectIdentifier
        let width: Double
    }

    /// Margins (auto as 0) and the borders with padding of each side of a box, in points.
    private struct BoxEdges: Hashable {
        let marginTop: Double, marginRight: Double, marginBottom: Double, marginLeft: Double
        let top: Double, right: Double, bottom: Double, left: Double
        var horizontal: Double { left + right }
        var vertical: Double { top + bottom }
        var margins: Double { marginLeft + marginRight }
    }

    private static func edgesOf(_ style: CssStyle, _ containingWidth: Double) -> BoxEdges {
        func margin(_ length: CssLength) -> Double { length.isAuto ? 0 : length.resolve(containingWidth) }
        return BoxEdges(
            marginTop: margin(style.margin[0]), marginRight: margin(style.margin[1]), marginBottom: margin(style.margin[2]),
            marginLeft: margin(style.margin[3]),
            top: style.border[0].used + style.padding[0].resolve(containingWidth), right: style.border[1].used + style.padding[1].resolve(containingWidth),
            bottom: style.border[2].used + style.padding[2].resolve(containingWidth), left: style.border[3].used + style.padding[3].resolve(containingWidth))
    }

    /// The lowest bottom of the floats on a side (left, right or both), or 0 without any.
    private func floatBottom(_ side: String) -> Double {
        switch side {
        case "left": return floats.leftBottom
        case "right": return floats.rightBottom
        default: return floats.bottom
        }
    }

    /// The stretch from `left` over `width` left free by the floats between `top` and `top + height`.
    private func space(_ top: Double, _ height: Double, _ left: Double, _ width: Double) -> (left: Double, right: Double) {
        var (from, to) = (left, left + width)
        if floats.bottom <= top + Self.epsilon { return (from, to) }
        for box in floats.boxes where box.top < top + max(height, Self.epsilon) - Self.epsilon && box.bottom > top + Self.epsilon {
            if box.left { from = max(from, box.x1) } else { to = min(to, box.x0) }
        }
        return (from, max(from, to))
    }

    /// The nearest bottom of the floats beside that stretch: where to look next for more room. Nil without any.
    private func nextFloatBottom(_ top: Double, _ height: Double) -> Double? {
        var next: Double?
        if floats.bottom <= top + Self.epsilon { return nil }
        for box in floats.boxes where box.top < top + max(height, Self.epsilon) - Self.epsilon && box.bottom > top + Self.epsilon {
            next = min(next ?? box.bottom, box.bottom)
        }
        return next
    }

    /// Where a box that may not overlap floats (a table, a picture, a box with its own context) fits: moves the flow
    /// position down until `needed` is free beside them, and returns that stretch.
    private func beside(_ needed: Double, _ left: Double, _ width: Double) -> (Double, Double) {
        while true {
            let (from, to) = space(y, 1, left, width)
            guard to - from < needed - Self.epsilon, let below = nextFloatBottom(y, 1) else { return (from, to - from) }
            y = below
        }
    }

    /// The narrowest margin box a box that stands beside floats needs: its width if given, else its narrowest content.
    private func needed(_ box: CssBlock, _ containingWidth: Double) throws -> Double {
        let style = box.style
        let edges = Self.edgesOf(style, containingWidth)
        if let image = box.image {
            return CssImageSize.resolve(image, style, containingWidth, pageHeight(page(y))).width + edges.horizontal + edges.margins
        }
        if !style.width.isAuto && !style.width.isNone {
            return style.width.resolve(containingWidth) + (style.borderBox ? 0 : edges.horizontal) + edges.margins
        }
        return try sizing.intrinsic(box).min + edges.horizontal + edges.margins
    }

    /// The narrowest and widest margin box of a float or inline-block, for the widths of what holds it.
    private func outerIntrinsic(_ box: CssBlock) throws -> (min: Double, max: Double) {
        let style = box.style
        func fixed(_ length: CssLength) -> Double { length.kind == .points ? length.value : 0 }
        let edges = style.border[1].used + style.border[3].used + fixed(style.padding[1]) + fixed(style.padding[3])
        let margins = max(0, fixed(style.margin[1])) + max(0, fixed(style.margin[3]))
        if let image = box.image {
            let (width, _) = CssImageSize.resolve(image, style, 0, .infinity)
            return (width + edges + margins, width + edges + margins)
        }
        if style.width.kind == .points {
            let width = style.width.value + (style.borderBox ? 0 : edges) + margins
            return (width, width)
        }
        let (low, high) = try sizing.intrinsic(box)
        return (low + edges + margins, high + edges + margins)
    }

    /// The content width of a float or inline-block: its width if given, else shrink-to-fit (CSS 2.1 §10.3.5).
    private func shrinkWidth(_ box: CssBlock, _ containingWidth: Double, _ edges: BoxEdges) throws -> Double {
        let style = box.style
        let inside = style.borderBox ? edges.horizontal : 0
        var width: Double
        if !style.width.isAuto && !style.width.isNone {
            width = style.width.resolve(containingWidth) - inside
        } else {
            let (low, high) = try sizing.intrinsic(box)
            width = min(max(low, containingWidth - edges.horizontal - edges.margins), high)
        }
        if !style.maxWidth.isNone { width = min(width, style.maxWidth.resolve(containingWidth) - inside) }
        return max(0, max(width, style.minWidth.resolve(containingWidth) - inside))
    }

    /// The height of a box's content laid out at a width, with the baselines of its first and last line from its top;
    /// measured once per box and width.
    private func measureContent(_ box: CssBlock, _ contentWidth: Double) throws -> (height: Double, first: Double?, last: Double?) {
        let key = MeasureKey(box: ObjectIdentifier(box), width: (contentWidth * 1000).rounded() / 1000)
        if let known = measured[key] { return known }
        let state = save()
        let saved = (y, firstBaseline, lastBaseline)
        (firstBaseline, lastBaseline) = (nil, nil)
        // List markers waiting for a line stay outside (restore puts them back).
        markers.removeAll()
        insideMarker = nil
        measuring += 1
        defer {
            measuring -= 1
            restore(state)
            (y, firstBaseline, lastBaseline) = saved
        }
        let height = try contained(box, 0, contentWidth, 0)
        let result = (height, firstBaseline, lastBaseline)
        measured[key] = result
        return result
    }

    /// The content height of a float or inline-block at a content width: a picture's, its CSS height, or its measured content.
    private func contentHeight(_ box: CssBlock, _ contentWidth: Double, _ containingWidth: Double, _ edges: BoxEdges) throws -> Double {
        let style = box.style
        if let image = box.image { return CssImageSize.resolve(image, style, containingWidth, pageHeight(page(y))).height }
        let inside = style.borderBox ? edges.vertical : 0
        var height = style.height.kind == .points ? style.height.value - inside : try measureContent(box, contentWidth).height
        if style.minHeight.kind == .points { height = max(height, style.minHeight.value - inside) }
        return max(0, height)
    }

    /// The outer width and height of an inline-block on a line of the given width, and how far its baseline lies below
    /// its top margin edge: its last line's (an inline table's first row's), or its bottom margin edge without a line or
    /// with `overflow` other than visible (CSS 2.1 §10.8.1).
    private func inlineBlockSize(_ box: CssBlock, _ lineWidth: Double) throws -> (width: Double, height: Double, ascent: Double) {
        let edges = Self.edgesOf(box.style, lineWidth)
        let width = try shrinkWidth(box, lineWidth, edges)
        let height = try contentHeight(box, width, lineWidth, edges) + edges.vertical + edges.marginTop + edges.marginBottom
        var ascent = height
        if (!box.style.ownContext || box.style.itemContainer) && box.image == nil {
            let (_, first, last) = try measureContent(box, width)
            let table = box.children.count == 1 && box.children[0].table != nil
            if let baseline = table ? first : last { ascent = min(height, edges.marginTop + edges.top + baseline) }
        }
        return (width + edges.horizontal + edges.margins, height, ascent)
    }

    /// Lays out a float or inline-block whose margin box stands at (`left`, `top`): its background and borders above the
    /// flow's, its content a context of its own. Returns the height of its margin box.
    private func layoutOwnBox(
        _ box: CssBlock, _ left: Double, _ top: Double, _ contentWidth: Double, _ containingWidth: Double, _ edges: BoxEdges,
        layer ownLayer: Int = 1, fixedHeight: Double? = nil, breaks: Bool = false, growth: Double = 0
    ) throws -> Double {
        let style = box.style
        let saved = (layer, markers, insideMarker)
        layer = ownLayer
        // List markers waiting for a line wait for the flow's next line, not for one inside this box.
        markers.removeAll()
        insideMarker = nil
        defer { (layer, markers, insideMarker) = saved }
        let slot = newSlot()
        let contentTop = top + edges.marginTop + edges.top
        let contentLeft = left + edges.marginLeft + edges.left
        // A list item as a flex item keeps its marker (floats and inline-blocks have none).
        mark(box.marker, contentLeft)
        var height: Double
        if let image = box.image {
            height = CssImageSize.resolve(image, style, containingWidth, pageHeight(page(y))).height
            let page = page(contentTop)
            if !style.hidden { try drawImage(page, image, contentLeft, pdfY(contentTop + height, page), contentWidth, height, box.tag) }
        } else {
            // An absolute box holds the absolute boxes inside it; overflow other than visible clips its content.
            let container = style.outOfFlow ? pushContainer() : nil
            let outerClip = clip
            let pagesBefore = lastPage
            let clips = style.overflow != "visible"
            if clips { clip = newClip() }
            container?.clip = clip
            // A flex or grid container stretched or flexed to a height lays its items out in it (css-flexbox-1 §9.8).
            (flexDefinite, flexGrowth) = style.itemContainer ? (fixedHeight, growth) : (nil, 0)
            height = try contained(box, contentLeft, contentWidth, contentTop, breaks: breaks)
            (flexDefinite, flexGrowth) = (nil, 0)
            let inside = style.borderBox ? edges.vertical : 0
            if let fixedHeight {
                height = fixedHeight
            } else if style.height.kind == .points {
                height = max(0, style.height.value - inside)
            } else if style.minHeight.kind == .points {
                height = max(height, style.minHeight.value - inside)
            }
            let padding = (contentLeft - edges.left + style.border[3].used, contentTop - edges.top + style.border[0].used,
                           contentWidth + edges.horizontal - style.border[1].used - style.border[3].used,
                           contentTop + height + edges.bottom - style.border[2].used)
            if clips { setClip(clip, padding) }
            clip = outerClip
            if let container { try popContainer(container, padding) }
            if clips { dropClippedPages(pagesBefore, padding.3) }
        }
        if let own = box.marker, markers.contains(where: { $0.marker === own }) || insideMarker === own {
            try drawMarker(own, contentLeft, contentTop + inline.strut(own.style).top)
        }
        try paint(slot, style, left + edges.marginLeft, top + edges.marginTop, contentWidth + edges.horizontal, contentTop + height + edges.bottom)
        try anchor(box, top)
        return height + edges.vertical + edges.marginTop + edges.marginBottom
    }

    /// Places a float met at `top` (CSS 2.1 §9.5.1): as high as it fits, not above earlier floats, at the left or right of
    /// what the floats before it leave free; a float that fits on a page and would cross a page break moves to the next page.
    private func placeFloat(_ box: CssBlock, _ top: Double, _ left: Double, _ width: Double) throws {
        let style = box.style
        let edges = Self.edgesOf(style, width)
        let contentWidth = try box.image.map { CssImageSize.resolve($0, style, width, pageHeight(page(self.y))).width } ?? shrinkWidth(box, width, edges)
        let outerWidth = contentWidth + edges.horizontal + edges.margins
        var outerHeight = try contentHeight(box, contentWidth, width, edges) + edges.vertical + edges.marginTop + edges.marginBottom
        let onLeft = style.float == "left"
        // Not above an earlier float: their tops only grow, so the last one's is the highest.
        var y = max(top, floats.boxes.last?.top ?? top)
        if style.clear != "none" { y = max(y, floatBottom(style.clear)) }
        var x: Double
        while true {
            if fitsNextPage(outerHeight, y) && page(y) != endPage(y + outerHeight) && !atPageStart(y) {
                y = nextPageStart(y)
                continue
            }
            let (from, to) = space(y, outerHeight, left, width)
            if to - from >= outerWidth - Self.epsilon || nextFloatBottom(y, outerHeight) == nil {
                x = onLeft ? from : max(from, to - outerWidth)
                break
            }
            y = nextFloatBottom(y, outerHeight)!
        }
        if measuring == 0 { outerHeight = try layoutOwnBox(box, x, y, contentWidth, width, edges) }
        floats.add(FloatBox(left: onLeft, x0: x, x1: x + outerWidth, top: y, bottom: y + outerHeight))
        try use(endPage(y + outerHeight))
    }

    /// An inline-block on its line: its margin box rises from the baseline by the atom's height.
    private func layoutInlineBlock(_ atom: CssAtom, _ baseline: Double) throws {
        let box = atom.box!
        let edges = Self.edgesOf(box.style, atom.containing)
        let contentWidth = max(0, atom.width - edges.horizontal - edges.margins)
        _ = try layoutOwnBox(box, atom.x, baseline - atom.top, contentWidth, atom.containing, edges)
    }

    /// Content laid out in a block formatting context of its own (a table cell, a float, an inline-block): margins stay
    /// inside, forced page breaks do not apply (but with `breaks`, in a flex item in the flow), and its floats are held in
    /// it. Returns its height; the flow position is kept.
    private func contained(_ block: CssBlock, _ left: Double, _ width: Double, _ top: Double, breaks: Bool = false) throws -> Double {
        let itemDepth = flexItemDepth
        if breaks && forcedBreaks { flexItemDepth += 1 }
        let saved = (y, positive, negative, breakPending, floats, waiting)
        waiting.removeAll()
        positive = 0
        negative = 0
        breakPending = false
        floats = FloatList()
        cellDepth += 1
        defer {
            cellDepth -= 1
            flexItemDepth = itemDepth
            (y, positive, negative, breakPending, floats, waiting) = saved
        }
        y = top
        try content(block, left, width, 0, 0)
        _ = try resolve()
        y = max(y, floatBottom("both"))
        return max(0, y - top)
    }

    /// The content of a box with `overflow` other than visible or `display: flow-root`: a context of its own that holds its floats.
    private func ownContext(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double, _ imageHeight: Double, _ topEdge: Double) throws {
        let saved = floats
        floats = FloatList()
        defer { floats = saved }
        try content(box, contentLeft, contentWidth, imageHeight, topEdge)
        _ = try resolve()
        y = max(y, floatBottom("both"))
    }

    /// The lines of a block beside floats, broken one by one to the width the floats leave at each line: floats met in
    /// the text are placed at the top of their line (before its content) or of the next one; a line too wide for the
    /// room beside the floats moves below them; a forced break with `clear` moves below the floats. Shortcut: orphans and
    /// widows do not apply here.
    private func floatLines(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double) throws {
        // Floats before any line stand where the next content would: below the margins waiting above, which stay waiting
        // until a line comes (a block of floats alone takes no room, so they collapse with what follows).
        var placedFrames: [Frame]?
        let style = box.style
        let atoms = try inline.prepare(box, contentWidth, insideMarker)
        insideMarker = nil
        let indent = style.textIndent.resolve(contentWidth)
        let strut = inline.strut(style)
        var y = self.y + positive + negative
        var first = true
        var index = 0
        var later: [CssAtom] = []
        while true {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            for floating in later { try outOfFlow(floating, y, contentLeft, contentWidth) }
            later.removeAll()

            // Floats before the line's first content stand at its top; leading collapsible spaces go anyway.
            while index < atoms.count, let leading = atoms[index],
                  leading.kind == .float || leading.kind == .outOfFlow || (leading.kind == .space && leading.collapsible) {
                if leading.kind == .float || leading.kind == .outOfFlow { try outOfFlow(leading, y, contentLeft, contentWidth) }
                index += 1
            }
            if index >= atoms.count { break }
            if placedFrames == nil {
                placedFrames = try resolve()
                y = self.y
            }

            let guess = strut.top + strut.bottom
            let (from, to) = space(y, guess, contentLeft, contentWidth)
            let limit = to - from - (first ? indent : 0)
            let save = index
            guard let line = inline.next(atoms, &index, limit) else { break }
            let used = line.atoms.reduce(0.0) { $0 + ($1.kind == .space ? 0 : $1.width) }
            if line.hasContent && used > limit + Self.epsilon, let below = nextFloatBottom(y, guess) {
                // Not even its first piece fits beside the floats: the line goes below them.
                index = save
                y = below
                continue
            }

            let last = line.forced || atoms[index...].allSatisfy { atom in
                guard let atom else { return false }
                return atom.kind == .float || atom.kind == .outOfFlow || atom.kind == .anchor || (atom.kind == .space && atom.collapsible)
            }
            inline.place(line, style, to - from, first: first && line.hasContent, last: last)
            if !line.forced && !line.hasContent {
                // Anchors alone take no room: they stand where the next line would.
                line.top = 0
                line.bottom = 0
            }
            if fitsNextPage(line.height, y) && page(y) != endPage(y + line.height) && !atPageStart(y) {
                index = save
                y = nextPageStart(y)
                // The first line moved to the next page; the boxes that start with it move along.
                if first { for frame in placedFrames ?? [] { frame.top = y } }
                continue
            }

            let baseline = y + line.top
            for (outside, markerX) in markers { try drawMarker(outside, markerX, baseline) }
            markers.removeAll()
            try drawLine(line, page(y), from, baseline)
            y += line.height
            if line.forced && line.clear != "none" { y = max(y, floatBottom(line.clear)) }
            later += line.floats
            first = first && !line.hasContent
        }
        for floating in later { try outOfFlow(floating, y, contentLeft, contentWidth) }
        if placedFrames != nil { self.y = y }
    }
}

/// Positioning of step 10d (CSS 2.1 §9.3, §9.6, §9.9, §10.3.7, §10.6.4, §11.1.1, Appendix E), as .NET
/// `CssLayout.Positioning`: relative boxes are laid out in the flow and their drawings moved; absolute boxes are laid out
/// when their containing block closes; fixed boxes are drawn on every page. Every positioned box is a stacking context
/// (shortcut: also with `z-index: auto`); `overflow` other than visible clips. Offsets and clips are applied to each
/// drawing once, when the pages are painted.
extension CssLayout {
    /// A stacking context: the one it stands in, its `z-index`, the order of its box in the tree, and its offset.
    fileprivate final class StackContext {
        let parent: Int
        let z: Int
        let order: Int
        var dx = 0.0
        var dy = 0.0

        init(parent: Int, z: Int, order: Int) {
            self.parent = parent
            self.z = z
            self.order = order
        }
    }

    /// A clip: the one it stands in, the stacking context of its box (whose offset it follows) and its padding box.
    fileprivate final class ClipArea {
        let parent: Int
        let stack: Int
        var box = (left: 0.0, top: 0.0, width: 0.0, bottom: 0.0)

        init(parent: Int, stack: Int) {
            self.parent = parent
            self.stack = stack
        }
    }

    /// A containing block for absolute boxes: the boxes waiting for it, with their static positions and reserved stacking contexts.
    fileprivate final class Container {
        /// The clip inside the box (its own, with `overflow` other than visible): its absolute boxes are clipped by it.
        var clip = 0
        private(set) var pending: [(box: CssBlock, x: Double, y: Double, stack: Int)] = []
        private var index: [ObjectIdentifier: Int] = [:]

        /// Adds a box, or moves it when it is met again (a cell laid out anew).
        func add(_ box: CssBlock, _ x: Double, _ y: Double, _ stack: () -> Int) {
            if let at = index[ObjectIdentifier(box)] {
                pending[at] = (box, x, y, pending[at].stack)
                return
            }
            index[ObjectIdentifier(box)] = pending.count
            pending.append((box, x, y, stack()))
        }

        func truncate(_ count: Int) {
            while pending.count > count { index[ObjectIdentifier(pending.removeLast().box)] = nil }
        }
    }

    // Drawings of fixed boxes copied to the other pages, at most (a document of many pages and fixed boxes is bounded).
    private static var maxFixedCopies: Int { 200_000 }

    /// A new stacking context inside the current one.
    private func newStack(_ z: Int?) -> Int {
        stacks.append(StackContext(parent: stack, z: z ?? 0, order: stacks.count))
        return stacks.count - 1
    }

    /// A new clip inside the current one, its box set once known.
    private func newClip() -> Int {
        clips.append(ClipArea(parent: clip, stack: stack))
        return clips.count - 1
    }

    private func setClip(_ clip: Int, _ box: (Double, Double, Double, Double)) { clips[clip].box = box }

    /// Content clipped away below a box's bottom takes no pages: the last page is the box's, or the one used before it.
    private func dropClippedPages(_ before: Int, _ bottom: Double) { lastPage = max(before, min(lastPage, endPage(bottom))) }

    private func pushContainer() -> Container {
        let container = Container()
        container.clip = clip
        containers.append(container)
        return container
    }

    /// Ends a containing block: the absolute boxes waiting for it are laid out against its padding box.
    private func popContainer(_ container: Container, _ box: (left: Double, top: Double, width: Double, bottom: Double)) throws {
        containers.removeLast()
        guard measuring == 0 else { return }
        for (positioned, x, y, stack) in container.pending {
            try layoutAbsolute(positioned, (box.left, box.top, box.width, box.bottom - box.top), x, y, stack, container.clip)
        }
    }

    /// A box in the flow: a relatively positioned one is laid out in a stacking context of its own and is the containing
    /// block of the absolute boxes inside it; its drawings are moved by its offsets afterwards.
    private func block(_ box: CssBlock, _ containingLeft: Double, _ containingWidth: Double) throws {
        let outerName = pageName
        defer { pageName = outerName }
        if cellDepth == 0 && measuring == 0 { namePage(box, Self.startName(box) ?? pageName, box.style.page ?? pageName) }
        try positionedBlock(box, containingLeft, containingWidth)
    }

    private func positionedBlock(_ box: CssBlock, _ containingLeft: Double, _ containingWidth: Double) throws {
        let style = box.style
        guard style.relative else {
            try flowBlock(box, containingLeft, containingWidth)
            return
        }
        let outer = stack
        stack = newStack(style.zIndex)
        let own = stack
        let container = pushContainer()
        let marks = bookmarks.count
        try flowBlock(box, containingLeft, containingWidth)
        let (pagesBefore, box4) = (lastPage, paddingBox)
        try popContainer(container, box4)
        if style.overflow != "visible" && box.table == nil { dropClippedPages(pagesBefore, box4.3) }
        stack = outer

        // A sticky box keeps its place: a printed page does not scroll.
        if style.position == "sticky" { return }
        // Percentages of top and bottom resolve against a height the containing block does not know yet: 0 (shortcut).
        func offset(_ length: CssLength, _ reference: Double?) -> Double {
            if length.isAuto { return 0 }
            guard let reference else { return length.kind == .percent ? 0 : length.resolve(0) }
            return length.resolve(reference)
        }
        let dx = !style.inset[3].isAuto ? offset(style.inset[3], containingWidth) : -offset(style.inset[1], containingWidth)
        let dy = !style.inset[0].isAuto ? offset(style.inset[0], nil) : -offset(style.inset[2], nil)
        stacks[own].dx = dx
        stacks[own].dy = dy
        for i in marks..<bookmarks.count { bookmarks[i].y += dy }
    }

    /// Notes an absolute or fixed box at its static position, to be laid out when its containing block closes.
    private func register(_ box: CssBlock, _ x: Double, _ y: Double) {
        guard measuring == 0 && repeating == 0 else { return }
        let fixed = box.style.position == "fixed"
        let parent = fixed ? 0 : stack
        (fixed ? fixedBoxes : containers[containers.count - 1]).add(box, x, y) {
            stacks.append(StackContext(parent: parent, z: box.style.zIndex ?? 0, order: stacks.count))
            return stacks.count - 1
        }
    }

    /// A float or an absolute or fixed box met in the text at `top`.
    private func outOfFlow(_ atom: CssAtom, _ top: Double, _ left: Double, _ width: Double) throws {
        if atom.kind == .outOfFlow {
            register(atom.box!, left, top)
        } else {
            try placeFloat(atom.box!, top, left, width)
        }
    }

    /// Lays out an absolute box against its containing block (CSS 2.1 §10.3.7, §10.6.4): left and right, else the
    /// static position; a width if given, else what left and right leave, else shrink-to-fit; top and bottom likewise.
    private func layoutAbsolute(
        _ box: CssBlock, _ block: (left: Double, top: Double, width: Double, height: Double), _ staticX: Double, _ staticY: Double,
        _ ownStack: Int, _ ownClip: Int
    ) throws {
        let style = box.style
        let edges = Self.edgesOf(style, block.width)
        let (top, right, bottom, left) = (style.inset[0], style.inset[1], style.inset[2], style.inset[3])
        let contentWidth: Double
        if let image = box.image {
            contentWidth = CssImageSize.resolve(image, style, block.width, pageHeight(page(y))).width
        } else if style.width.isAuto && !left.isAuto && !right.isAuto {
            contentWidth = max(0, block.width - left.resolve(block.width) - right.resolve(block.width) - edges.horizontal - edges.margins)
        } else {
            let room = block.width - (left.isAuto ? 0 : left.resolve(block.width)) - (right.isAuto ? 0 : right.resolve(block.width))
            contentWidth = try shrinkWidth(box, room, edges)
        }
        var height: Double?
        if box.image == nil && style.height.kind == .percent {
            height = max(0, style.height.resolve(block.height) - (style.borderBox ? edges.vertical : 0))
        } else if box.image == nil && style.height.kind != .points && !top.isAuto && !bottom.isAuto {
            height = max(0, block.height - top.resolve(block.height) - bottom.resolve(block.height) - edges.vertical - edges.marginTop - edges.marginBottom)
        }
        let outerWidth = contentWidth + edges.horizontal + edges.margins
        var x = !left.isAuto ? block.left + left.resolve(block.width)
            : !right.isAuto ? block.left + block.width - right.resolve(block.width) - outerWidth
            : staticX
        // left, width and right all given: auto margins share what is left (§10.3.7; auto margins counted 0 above).
        if !left.isAuto && !right.isAuto && (box.image != nil || !style.width.isAuto) {
            x += Self.autoMargin(style.margin[3], style.margin[1], block.width - left.resolve(block.width) - right.resolve(block.width) - outerWidth)
        }
        var y: Double
        if !top.isAuto {
            y = block.top + top.resolve(block.height)
            // top, height and bottom all given: auto margins share what is left (§10.6.4).
            if !bottom.isAuto && (box.image != nil || style.height.kind == .points || style.height.kind == .percent) {
                let content = try height ?? contentHeight(box, contentWidth, block.width, edges)
                let outerHeight = content + edges.vertical + edges.marginTop + edges.marginBottom
                y += Self.autoMargin(style.margin[0], style.margin[2], block.height - top.resolve(block.height) - bottom.resolve(block.height) - outerHeight)
            }
        } else if !bottom.isAuto {
            let content = try height ?? contentHeight(box, contentWidth, block.width, edges)
            y = block.top + block.height - bottom.resolve(block.height) - (content + edges.vertical + edges.marginTop + edges.marginBottom)
        } else {
            y = staticY
        }
        let outer = (stack, clip)
        (stack, clip) = (ownStack, ownClip)
        defer { (stack, clip) = outer }
        _ = try layoutOwnBox(box, x, max(0, y), contentWidth, block.width, edges, layer: 0, fixedHeight: height)
    }

    /// How far auto margins move a box in the room left beside it: half each when both are auto, all of it for the first alone.
    private static func autoMargin(_ first: CssLength, _ second: CssLength, _ free: Double) -> Double {
        switch (first.isAuto, second.isAuto) {
        case (true, true): return max(0, free / 2)
        case (true, false): return free
        default: return 0
        }
    }

    /// The fixed boxes, laid out against the page area of the first page and drawn on every page, as browsers print
    /// them; what reaches past the first page is left out.
    private func layoutFixed() throws {
        if fixedBoxes.pending.isEmpty { return }
        let last = lastPage
        let (backgroundStart, contentStart) = (backgrounds.count, content.count)
        // A fixed box inside a fixed box is noted while they are laid out: it comes after them.
        var i = 0
        while i < fixedBoxes.pending.count {
            let (box, x, y, stack) = fixedBoxes.pending[i]
            i += 1
            try layoutAbsolute(box, (pageLeft, 0, pageWidth, pageHeight(0)), x, y - pageStart(page(y)), stack, 0)
        }
        lastPage = last
        var copies = 0
        func copy(_ operations: [CssOperation]) -> [CssOperation] {
            var result: [CssOperation] = []
            for operation in operations where operation.page == 0 {
                result.append(operation)
                // The copies are pagination artifacts: the box's content is tagged once, on the first page. On a page with
                // other paper they keep their place to the top of the page area.
                let draw = operation.draw
                let areaTop = pageBox(0).height - pageBox(0).top
                var page = 1
                while page <= last && copies < Self.maxFixedCopies {
                    let shift = pageBox(page).height - pageBox(page).top - areaTop
                    // Laid out against the first page's area; the page moves its drawings from its own flow's left edge.
                    let shiftX = flow(page).left - pageLeft
                    var copied = operation
                    copied.draw = { page in
                        page.layoutBeginArtifact()
                        if shift != 0 || shiftX != 0 { page.layoutBeginTranslation(dx: shiftX, dy: shift) }
                        draw(page)
                        if shift != 0 || shiftX != 0 { page.layoutEndTranslation() }
                        page.layoutEndArtifact()
                    }
                    copied.page = page
                    result.append(copied)
                    page += 1
                    copies += 1
                }
            }
            return result
        }
        for slot in backgrounds[backgroundStart...] { slot.operations = copy(slot.operations) }
        let drawn = copy(Array(content[contentStart...]))
        content.removeSubrange(contentStart...)
        content += drawn
        if copies >= Self.maxFixedCopies { warn("HTML to PDF: fixed boxes are drawn on the first pages only (too many drawings to repeat).") }
    }

    /// The drawings in painting order (CSS 2.1 Appendix E): in each stacking context, those with a negative z-index,
    /// then the backgrounds of the blocks, of floats and inline-blocks, the content, then the positioned boxes by z-index
    /// and tree order; each drawing moved by the offsets of its contexts and clipped by its clips.
    private func painted() -> [CssOperation] {
        let count = stacks.count
        var lower = [[CssOperation]](repeating: [], count: count)
        var upper = lower
        var text = lower
        var children = [[Int]](repeating: [], count: count)
        for i in 1..<max(1, count) { children[stacks[i].parent].append(i) }
        for slot in backgrounds {
            for var operation in slot.operations {
                (operation.stack, operation.clip) = (slot.stack, slot.clip)
                if slot.layer == 0 { lower[slot.stack].append(operation) } else { upper[slot.stack].append(operation) }
            }
        }
        for operation in content { text[operation.stack].append(operation) }

        // Offsets add up through the contexts (a parent's is known before its children, which come later in the list).
        var dx = [Double](repeating: 0, count: count)
        var dy = dx
        for i in 1..<max(1, count) {
            dx[i] = dx[stacks[i].parent] + stacks[i].dx
            dy[i] = dy[stacks[i].parent] + stacks[i].dy
        }

        var result: [CssOperation] = []
        var pending: [(stack: Int, phase: Int)] = [(0, 0)]
        while let (stack, phase) = pending.popLast() {
            let ordered = children[stack].sorted { (stacks[$0].z, stacks[$0].order) < (stacks[$1].z, stacks[$1].order) }
            if phase == 0 {
                // Children with a negative z-index first, then this context's own drawings, then the others.
                pending.append((stack, 1))
                for child in ordered.filter({ stacks[$0].z < 0 }).reversed() { pending.append((child, 0)) }
                continue
            }
            for operation in lower[stack] + upper[stack] + text[stack] { result.append(placed(operation, dx, dy)) }
            for child in ordered.filter({ stacks[$0].z >= 0 }).reversed() { pending.append((child, 0)) }
        }
        return result
    }

    /// A drawing with the offset of its stacking context and the clip of its clips on its page.
    private func placed(_ operation: CssOperation, _ dx: [Double], _ dy: [Double]) -> CssOperation {
        let (shiftX, shiftY) = (dx[operation.stack], -dy[operation.stack])
        var area: (left: Double, bottom: Double, right: Double, top: Double)?
        var c = operation.clip
        while c > 0 {
            // The clip's padding box on this page, moved with its own box.
            let clipArea = clips[c]
            let page = operation.page
            let top = max(clipArea.box.top, pageStart(page))
            let bottom = min(clipArea.box.bottom, pageStart(page + 1))
            let rect = (left: clipArea.box.left + dx[clipArea.stack], bottom: pdfY(max(top, bottom), page) - dy[clipArea.stack],
                        right: clipArea.box.left + clipArea.box.width + dx[clipArea.stack], top: pdfY(top, page) - dy[clipArea.stack])
            if let known = area {
                area = (max(known.left, rect.left), max(known.bottom, rect.bottom), min(known.right, rect.right), min(known.top, rect.top))
            } else {
                area = rect
            }
            c = clipArea.parent
        }
        if area == nil && shiftX == 0 && shiftY == 0 { return operation }
        let draw = operation.draw
        var result = operation
        result.draw = { canvas in
            if let area {
                canvas.layoutBeginClip(x: area.left, y: area.bottom, width: max(0, area.right - area.left), height: max(0, area.top - area.bottom))
            }
            if shiftX != 0 || shiftY != 0 { canvas.layoutBeginTranslation(dx: shiftX, dy: shiftY) }
            draw(canvas)
            if shiftX != 0 || shiftY != 0 { canvas.layoutEndTranslation() }
            if area != nil { canvas.layoutEndClip() }
        }
        return result
    }
}

/// Flex containers (ADR-0053 phase 14, steps 14a to 14c; .NET `CssLayout.Flex.cs`): lines of items along a row or a
/// column, sized by css-flexbox-1 §9. The items are laid out as inline-blocks are (their own context, painted above the
/// flow); their sizes come from the measurement of floats and inline-blocks, once per box and width. Across page breaks
/// (14c) a line moves whole when it fits on the next page, else breaks inside its items, as it does at a forced break; a
/// column item breaks as a block.
/// Shortcut: several columns side by side move together, they do not break.
extension CssLayout {
    // Each round of resolving the flexible lengths freezes at least one item; past this many the rest keep their sizes.
    private static let maxFlexRounds = 1000
    // Items laid out once to see how far they grow across page breaks, nested. With the cache below a chain of nested
    // containers tries each item once at any depth; where the place of an item differs between the trial and the final
    // layout, each level can double the trials of the one below. So only this many repeated trials are made deeper than
    // the first three levels; after that an item keeps its measured height.
    private static let maxFlexProbeDepth = 3
    private static let maxDeepFlexProbes = 1000

    // In a chain of nested containers the outer trial and the final layout put an inner item at the same place. The place
    // decides the pages, so the height is the same each time.
    private struct ProbeKey: Hashable {
        let box: ObjectIdentifier, y: Double, width: Double, edges: BoxEdges, fixed: Double?
    }

    /// The forced page breaks of a box: before it, between its parts, and after it.
    private struct BoxBreaks { var before: Bool, inside: Bool, after: Bool }

    /// The forced page breaks of a box. A flex container takes over the breaks before its first line and after its last
    /// (css-flexbox-1 §10), a block those after its last child.
    private func breaks(_ box: CssBlock) -> BoxBreaks {
        if let known = breaksOf[ObjectIdentifier(box)] { return known }
        let style = box.style
        var result = BoxBreaks(before: style.breakBefore == .page, inside: false, after: style.breakAfter == .page)
        if let table = box.table {
            let rows = table.groups.flatMap(\.rows)
            result.inside = rows.dropFirst().contains { $0.style.breakBefore == .page } || rows.dropLast().contains { $0.style.breakAfter == .page }
        } else if box.inlines == nil {
            var children = box.children.filter { !$0.outsideFlex }
            let row = style.flexDirection == "row" || style.flexDirection == "row-reverse"
            if style.itemContainer {
                children = children.enumerated().sorted { ($0.element.style.order, $0.offset) < ($1.element.style.order, $1.offset) }.map(\.element)
                if style.flexContainer && (style.flexDirection == "column-reverse" || (style.flexWrap == "wrap-reverse" && row)) { children.reverse() }
            }
            // The items of one line break together. Shortcut: which items share the first and last line of a wrapping row
            // or of a grid is not known before its layout, so only its first and last item count for the container.
            let oneLine = style.flexContainer && style.flexWrap == "nowrap" && row
            for (index, child) in children.enumerated() {
                let inner = breaks(child)
                let (first, last) = (oneLine || index == 0, oneLine || index == children.count - 1)
                if style.itemContainer && first && inner.before { result.before = true }
                if last && inner.after { result.after = true }
                if inner.inside || (inner.before && !(style.itemContainer && first)) || (inner.after && !last) { result.inside = true }
            }
        }
        breaksOf[ObjectIdentifier(box)] = result
        return result
    }

    /// Lays an item out at its place to see how high it grows across page breaks, and undoes the layout; nil past the
    /// limit of trials.
    private func probe(_ box: CssBlock, _ x: Double, _ y: Double, _ contentWidth: Double, _ containingWidth: Double, _ edges: BoxEdges, _ fixedHeight: Double?) throws -> Double? {
        let key = ProbeKey(box: ObjectIdentifier(box), y: (y * 1000).rounded() / 1000, width: (contentWidth * 1000).rounded() / 1000, edges: edges, fixed: fixedHeight)
        if let known = probed[key] { return known }
        if !tried.insert(ObjectIdentifier(box)).inserted && flexProbes >= Self.maxFlexProbeDepth {
            deepFlexProbes += 1
            if deepFlexProbes > Self.maxDeepFlexProbes { return nil }
        }
        flexProbes += 1
        let start = save()
        let height = try layoutOwnBox(box, x, y, contentWidth, containingWidth, edges, fixedHeight: fixedHeight, breaks: true)
        restore(start)
        flexProbes -= 1
        probed[key] = height
        return height
    }

    private final class FlexItem {
        let box: CssBlock
        let edges: BoxEdges
        var style: CssStyle { box.style }
        /// Borders, padding and margins along the main axis.
        var extra = 0.0
        var base = 0.0
        var min = 0.0
        var max = Double.infinity
        /// The content size along the main axis: hypothetical, then resolved.
        var target = 0.0
        var frozen = false
        /// The content size along the cross axis.
        var cross = 0.0
        var align = "stretch"
        /// Its place among the items in the document, the order they are laid out in.
        let index: Int
        /// For an item aligned by its baseline: how far that lies below its margin box top.
        var ascent: Double?
        /// Held to its max-height, so laid out at that height.
        var clamped = false
        /// In a row: the height of its margin box before it is stretched.
        var natural = 0.0
        /// How far its content grows across page breaks: no free space to share out when it is a container itself.
        var growth = 0.0
        /// Its forced breaks fell at the top of a page: they stay without effect where the item is aligned.
        var unbroken = false

        init(_ box: CssBlock, _ edges: BoxEdges, _ index: Int) {
            self.box = box
            self.edges = edges
            self.index = index
        }
    }

    /// A container's height: definite, or a range its content's height is held in.
    private struct FlexHeight {
        let definite: Double?
        let min: Double
        let max: Double
    }

    private static func edges(_ edges: BoxEdges, marginTop: Double, marginRight: Double, marginBottom: Double, marginLeft: Double) -> BoxEdges {
        BoxEdges(marginTop: marginTop, marginRight: marginRight, marginBottom: marginBottom, marginLeft: marginLeft,
                 top: edges.top, right: edges.right, bottom: edges.bottom, left: edges.left)
    }

    /// The content of a flex or grid container: its items in their places; out-of-flow children stand where the container starts.
    private func layOutItems(_ box: CssBlock, _ contentLeft: Double, _ contentWidth: Double) throws {
        // Taken before anything else is laid out, so that only this container gets it.
        let (stretchedTo, growth) = (flexDefinite, flexGrowth)
        (flexDefinite, flexGrowth) = (nil, 0)
        _ = try resolve()
        let style = box.style
        let top = y
        var items: [FlexItem] = []
        for child in box.children {
            if child.outsideFlex {
                try block(child, contentLeft, contentWidth)
                y = top
                continue
            }
            let item = FlexItem(child, Self.edgesOf(child.style, contentWidth), items.count)
            item.align = child.style.alignSelf == "auto" ? style.alignItems : child.style.alignSelf
            items.append(item)
        }
        // order moves the boxes (the document order decides among equals: Swift's sort is not stable), not the reading order.
        items.sort { ($0.style.order, $0.index) < ($1.style.order, $1.index) }

        // shortcut: vertical padding in percent is taken of the content width, not of the containing block's.
        let vertical = style.border[0].used + style.border[2].used + style.padding[0].resolve(contentWidth) + style.padding[2].resolve(contentWidth)
        func height(_ length: CssLength) -> Double? { length.kind == .points ? Swift.max(0, length.value - (style.borderBox ? vertical : 0)) : nil }
        let range: FlexHeight
        if let given = stretchedTo ?? height(style.height) {
            range = FlexHeight(definite: given, min: given, max: given)
        } else {
            range = FlexHeight(definite: nil, min: height(style.minHeight) ?? 0, max: height(style.maxHeight) ?? .infinity)
        }
        let reverse = style.flexDirection.hasSuffix("-reverse")
        let outerFirst = firstBaseline

        // A flex container inside an item records its own baseline and gives the outer one back.
        let outerFlex = flexBaseline
        flexBaseline = nil
        let used = style.gridContainer ? try grid(box, contentLeft, contentWidth, top, range, growth)
            : style.flexDirection == "row" || style.flexDirection == "row-reverse"
            ? try flexRow(items, style, contentLeft, contentWidth, top, range, reverse, growth)
            : try flexColumn(items, style, contentLeft, contentWidth, top, range, reverse, growth)
        y = top + used

        // The container's baseline is its first item's (css-flexbox-1 §8.5), for an inline-flex box on its line.
        let own = flexBaseline
        flexBaseline = outerFlex
        if let baseline = own { (firstBaseline, lastBaseline) = (outerFirst ?? baseline, baseline) }
    }

    /// The justify-content keyword along the flex direction: start, end, left and right are physical (css-align-3 §6.1).
    private static func justification(_ keyword: String, row: Bool, reverse: Bool) -> String {
        switch keyword {
        case "start", "left": return reverse ? "flex-end" : "flex-start"
        case "end": return reverse ? "flex-start" : "flex-end"
        case "right": return !row ? (reverse ? "flex-end" : "flex-start") : reverse ? "flex-start" : "flex-end"
        default: return keyword
        }
    }

    /// Records the first item's baseline: its first line's, or for an item without a line (a picture, an empty box) its
    /// bottom border edge (css-flexbox-1 §8.5, css-align-3 §9.1).
    private func recordFlexBaseline(_ item: FlexItem, _ marginBoxTop: Double, _ marginTop: Double, _ contentWidth: Double, _ contentHeight: Double) throws {
        guard flexBaseline == nil else { return }
        let first = item.box.image == nil ? try measureContent(item.box, contentWidth).first : nil
        flexBaseline = marginBoxTop + marginTop + item.edges.top + (first ?? contentHeight + item.edges.bottom)
    }

    /// Items side by side, on one line or wrapped onto several (css-flexbox-1 §9.3); returns the height the lines take
    /// (with the moves to later pages). The places are found in the order the items show; the items are laid out in the
    /// order of the document, so that the text of the page keeps it.
    private func flexRow(_ items: [FlexItem], _ style: CssStyle, _ left: Double, _ width: Double, _ top: Double, _ height: FlexHeight, _ reverse: Bool, _ growth: Double) throws -> Double {
        let gap = style.columnGap.resolve(width)
        let wrap = style.flexWrap != "nowrap"
        for item in items {
            let (itemStyle, edges) = (item.style, item.edges)
            let adjust = itemStyle.borderBox ? edges.horizontal : 0
            item.extra = edges.horizontal + edges.margins
            let image = item.box.image.map { CssImageSize.resolve($0, itemStyle, width, pageHeight(page(top))).width }
            let (contentMin, contentMax) = try image.map { ($0, $0) } ?? sizing.intrinsic(item.box)
            let basis: Double
            if !itemStyle.flexBasis.isAuto && !itemStyle.flexBasisContent {
                basis = itemStyle.flexBasis.resolve(width) - adjust
            } else if !itemStyle.flexBasisContent && !itemStyle.width.isAuto {
                basis = itemStyle.width.resolve(width) - adjust
            } else {
                basis = contentMax
            }
            item.base = Swift.max(0, basis)
            item.max = itemStyle.maxWidth.isNone ? .infinity : Swift.max(0, itemStyle.maxWidth.resolve(width) - adjust)
            if !itemStyle.minWidth.isAuto {
                item.min = Swift.max(0, itemStyle.minWidth.resolve(width) - adjust)
            } else if itemStyle.overflow != "visible" {
                item.min = 0
            } else {
                let suggestion = itemStyle.width.isAuto ? contentMin : Swift.min(contentMin, Swift.max(0, itemStyle.width.resolve(width) - adjust))
                item.min = Swift.min(suggestion, item.max)
            }
        }

        // Each line: its items grown or shrunk into the width, measured at their widths; as high as its highest item,
        // or as its baseline-aligned items above and below their shared baseline.
        let lines = wrap ? Self.flexLines(items, width, gap) : [items]
        var sizes = [Double](repeating: 0, count: lines.count)
        var ascents = [Double](repeating: 0, count: lines.count)
        var descents = [Double](repeating: 0, count: lines.count)
        for (index, line) in lines.enumerated() {
            Self.resolveFlexible(line, width - gap * Double(Swift.max(0, line.count - 1)))
            var (highest, ascent, descent) = (0.0, 0.0, 0.0)
            for item in line {
                try measureItem(item, item.target, width)
                if let itemAscent = item.ascent {
                    ascent = Swift.max(ascent, itemAscent)
                    descent = Swift.max(descent, item.natural - itemAscent)
                } else {
                    highest = Swift.max(highest, item.natural)
                }
            }
            (sizes[index], ascents[index], descents[index]) = (Swift.max(highest, ascent + descent), ascent, descent)
        }

        // The lines in the container's height: a single line fills it, several share it by align-content.
        let lineGap = wrap ? Self.rowGap(style, height, width) : 0
        let natural = sizes.reduce(0, +) + lineGap * Double(Swift.max(0, lines.count - 1))
        let total = height.definite ?? Swift.min(Swift.max(natural, height.min), Swift.max(height.min, height.max))
        let wrapReverse = style.flexWrap == "wrap-reverse"
        var positions: [Double] = [0]
        if wrap {
            positions = Self.placeLines(&sizes, total - Swift.min(growth, Swift.max(0, total - natural)), lineGap, style.alignContent, wrapReverse)
        } else {
            sizes[0] = total
        }

        // Top down: a line that crosses a page break moves to the next page whole when it fits there, else it breaks
        // inside its items as a table row breaks inside its cells (14c); either pushes the lines below it.
        var placements: [FlexPlacement] = []
        var shift = 0.0
        var firstLine = true
        var grown = 0.0
        var previous: [FlexItem]?
        for index in (0..<lines.count).sorted(by: { (positions[$0], $0) < (positions[$1], $1) }) {
            let line = lines[index]
            var size = sizes[index]
            var lineTop = top + positions[index] + shift

            // break-before and break-after of the items are the line's (css-flexbox-1 §10).
            if forcedBreaks, let previous, !atPageStart(lineTop),
               line.contains(where: { breaks($0.box).before }) || previous.contains(where: { breaks($0.box).after }) {
                shift += nextPageStart(lineTop) - lineTop
                lineTop = nextPageStart(lineTop)
            }
            // A line with a forced break inside an item breaks there: it does not move as a whole, unless an item that does
            // not break would cross the page end.
            let forced = forcedBreaks && line.contains { breaks($0.box).inside }
            let whole = !forced || line.contains {
                ($0.box.image != nil || ($0.style.avoidBreakInside && !breaks($0.box).inside)) && page(lineTop) != endPage(lineTop + $0.natural)
            }
            if whole && page(lineTop) != endPage(lineTop + size) && fitsNextPage(size, lineTop) && !atPageStart(lineTop) {
                shift += nextPageStart(lineTop) - lineTop
                lineTop = nextPageStart(lineTop)
            }
            let free = width - line.reduce(0) { $0 + $1.target + $1.extra } - gap * Double(Swift.max(0, line.count - 1))
            let (lead, between, share) = Self.justify(Self.justification(style.justifyContent, row: true, reverse: reverse), line, free) {
                ($0.style.margin[3].isAuto ? 1 : 0) + ($0.style.margin[1].isAuto ? 1 : 0)
            }

            // A line still crossing a page break is laid out once to see how far its items grow on the pages (lines
            // moved down inside them); it grows to the tallest, its items stand at its top or stretch to it.
            let crosses = page(lineTop) != endPage(lineTop + size)
            var breaking = forced || crosses
            func placeLine(_ size: Double) throws -> [FlexPlacement] {
                var placed: [FlexPlacement] = []
                // The baseline-aligned items stand flush with the line's cross start: its bottom with wrap-reverse.
                let baseline = ascents[index] + (wrapReverse ? size - ascents[index] - descents[index] : 0)
                if firstLine && line.contains(where: { $0.ascent != nil }) && flexBaseline == nil {
                    // The container's baseline is the one its first line's items share (css-flexbox-1 §8.5).
                    flexBaseline = lineTop + baseline
                }
                var offset = lead
                for item in line {
                    let (itemStyle, edges) = (item.style, item.edges)
                    let stretched = Self.stretched(item, itemStyle.height.isAuto && !itemStyle.margin[0].isAuto && !itemStyle.margin[2].isAuto,
                                                   size - edges.vertical - edges.marginTop - edges.marginBottom, edges.vertical)
                    let marginTop: Double, marginBottom: Double
                    if let itemAscent = item.ascent {
                        marginTop = edges.marginTop + baseline - itemAscent
                        marginBottom = size - item.cross - edges.vertical - edges.marginTop - baseline + itemAscent
                    } else if breaking {
                        (marginTop, marginBottom) = (edges.marginTop, edges.marginBottom)
                    } else {
                        (marginTop, marginBottom) = Self.crossMargins(Self.crossAlign(item.align, wrapReverse), itemStyle.margin[0].isAuto, itemStyle.margin[2].isAuto,
                                                                      edges.marginTop, edges.marginBottom, size - item.cross - edges.vertical - edges.marginTop - edges.marginBottom)
                    }
                    let marginLeft = edges.marginLeft + (itemStyle.margin[3].isAuto ? share : 0)
                    let marginRight = edges.marginRight + (itemStyle.margin[1].isAuto ? share : 0)
                    let outer = item.target + edges.horizontal + marginLeft + marginRight
                    let x = reverse ? left + width - offset - outer : left + offset
                    if firstLine { try recordFlexBaseline(item, lineTop, marginTop, item.target, item.cross) }
                    placed.append(FlexPlacement(item: item, x: x, y: lineTop, contentWidth: item.target,
                                                edges: Self.edges(edges, marginTop: marginTop, marginRight: marginRight, marginBottom: marginBottom, marginLeft: marginLeft),
                                                fixedHeight: stretched || item.clamped ? item.cross : nil))
                    offset += outer + gap + between
                }
                return placed
            }
            // A definite height or a max-height holds the growth (max is the definite height when there is one).
            let baselineBefore = flexBaseline
            var linePlacements = try placeLine(size)
            if breaking && measuring == 0 {
                var tallest = size
                for place in linePlacements {
                    let (item, edges) = (place.item, place.edges)
                    guard let height = try probe(item.box, place.x, place.y, place.contentWidth, width, edges, item.clamped ? place.fixedHeight : nil) else { continue }
                    tallest = Swift.max(tallest, height)
                    item.growth = Swift.max(0, height - item.natural - (edges.marginTop - item.edges.marginTop) - (edges.marginBottom - item.edges.marginBottom))
                }
                tallest = Swift.min(tallest, size + Swift.max(0, height.max - total - grown))
                if tallest > size + Self.epsilon {
                    (shift, grown) = (shift + tallest - size, grown + tallest - size)
                    size = tallest
                    flexBaseline = baselineBefore
                    linePlacements = try placeLine(size)
                } else if !crosses && line.allSatisfy({ $0.growth <= Self.epsilon }) {
                    // Its breaks fell at a page start: an ordinary line, aligned as one.
                    breaking = false
                    for item in line { item.unbroken = true }
                    flexBaseline = baselineBefore
                    linePlacements = try placeLine(size)
                }
            }
            placements += linePlacements
            firstLine = false
            previous = line
        }
        try use(endPage(top + total + shift))
        try layOut(placements, width)
        return total + shift
    }

    /// The height of an item at its width: its content's within its limits, its margin box's, and for an item aligned by
    /// its baseline where that lies.
    private func measureItem(_ item: FlexItem, _ contentWidth: Double, _ containingWidth: Double) throws {
        let (style, edges) = (item.style, item.edges)
        item.cross = try contentHeight(item.box, contentWidth, containingWidth, edges)
        item.clamped = false
        let most = style.maxHeight.value - (style.borderBox ? edges.vertical : 0)
        if style.maxHeight.kind == .points && item.cross > most {
            // max-height holds the item, and with it the line (the content overflows or is clipped).
            item.cross = Swift.max(0, most)
            item.clamped = true
        }
        (item.ascent, item.natural) = (nil, item.cross + edges.vertical + edges.marginTop + edges.marginBottom)
        if item.align == "baseline" && !style.margin[0].isAuto && !style.margin[2].isAuto {
            // Its first line's baseline, or its bottom border edge without a line (css-align-3 §9.1).
            let first = item.box.image == nil ? try measureContent(item.box, contentWidth).first : nil
            item.ascent = edges.marginTop + edges.top + (first ?? item.cross + edges.bottom)
        }
    }

    /// Items one below the other, in one column or wrapped into several where the height ends (css-flexbox-1 §9.3);
    /// returns the height the column takes (with the moves to later pages).
    private func flexColumn(_ items: [FlexItem], _ style: CssStyle, _ left: Double, _ width: Double, _ top: Double, _ height: FlexHeight, _ reverse: Bool, _ growth: Double) throws -> Double {
        if items.isEmpty { return height.definite ?? height.min }
        let gap = Self.rowGap(style, height, width)
        let wrap = style.flexWrap != "nowrap"
        for item in items {
            let (itemStyle, edges) = (item.style, item.edges)
            let adjust = itemStyle.borderBox ? edges.vertical : 0
            item.extra = edges.vertical + edges.marginTop + edges.marginBottom

            // The cross size first: a single column's width when stretched, else shrink-to-fit (several columns are as
            // wide as their widest item, and stretch them after).
            if let picture = item.box.image {
                item.cross = CssImageSize.resolve(picture, itemStyle, width, pageHeight(page(top))).width
            } else if !wrap && Self.canStretchAcross(item) {
                item.cross = Self.stretchWidth(item, width, width)
            } else {
                item.cross = try shrinkWidth(item.box, width, edges)
            }

            let content = try item.box.image.map { CssImageSize.resolve($0, itemStyle, width, pageHeight(page(top))).height } ?? measureContent(item.box, item.cross).height
            func points(_ length: CssLength) -> Double? {
                switch length.kind {
                case .points: return length.value - adjust
                case .percent: return height.definite.map { length.resolve($0) - adjust }
                default: return nil
                }
            }
            item.base = Swift.max(0, (itemStyle.flexBasisContent ? nil : points(itemStyle.flexBasis) ?? points(itemStyle.height)) ?? content)
            item.max = points(itemStyle.maxHeight).map { Swift.max(0, $0) } ?? .infinity
            if let least = points(itemStyle.minHeight) {
                item.min = Swift.max(0, least)
            } else if !itemStyle.minHeight.isAuto || itemStyle.overflow != "visible" {
                item.min = 0
            } else {
                item.min = Swift.min(points(itemStyle.height).map { Swift.min(content, Swift.max(0, $0)) } ?? content, item.max)
            }
        }

        // Columns wrap where the height, or else the max-height, ends; an indefinite height is the longest column's,
        // within the container's min-height and max-height (css-flexbox-1 §9.2).
        let lines = wrap ? Self.flexLines(items, height.definite ?? Swift.max(height.min, height.max), gap) : [items]
        func gaps(_ line: [FlexItem]) -> Double { gap * Double(Swift.max(0, line.count - 1)) }
        let longest = lines.map { line in line.reduce(0) { $0 + Swift.max($1.min, Swift.min($1.base, $1.max)) + $1.extra } + gaps(line) }.max() ?? 0
        let main = height.definite ?? Swift.min(Swift.max(longest, height.min), Swift.max(height.min, height.max))

        // The columns across the width: a single one fills it, several share it by align-content.
        var sizes = [Double](repeating: 0, count: lines.count)
        // What the content takes at page breaks is not free space: the items share out the rest, and are pushed into it below.
        let growth = wrap ? 0 : Swift.min(growth, Swift.max(0, main - longest))
        for (index, line) in lines.enumerated() {
            Self.resolveFlexible(line, main - growth - gaps(line))
            sizes[index] = line.map { $0.cross + $0.edges.horizontal + $0.edges.margins }.max() ?? 0
        }
        let wrapReverse = style.flexWrap == "wrap-reverse"
        var positions: [Double] = [0]
        if wrap {
            positions = Self.placeLines(&sizes, width, style.columnGap.resolve(width), style.alignContent, wrapReverse)
        } else {
            sizes[0] = width
        }

        var placements: [FlexPlacement] = []
        for (index, line) in lines.enumerated() {
            let (lineLeft, lineWidth) = (left + positions[index], sizes[index])
            let free = main - growth - line.reduce(0) { $0 + $1.target + $1.extra } - gaps(line)
            let (lead, between, share) = Self.justify(Self.justification(style.justifyContent, row: false, reverse: reverse), line, free) {
                ($0.style.margin[0].isAuto ? 1 : 0) + ($0.style.margin[2].isAuto ? 1 : 0)
            }
            var offset = lead
            for item in line {
                let (itemStyle, edges) = (item.style, item.edges)
                if wrap && item.box.image == nil && Self.canStretchAcross(item) { item.cross = Self.stretchWidth(item, lineWidth, width) }
                let marginTop = edges.marginTop + (itemStyle.margin[0].isAuto ? share : 0)
                let marginBottom = edges.marginBottom + (itemStyle.margin[2].isAuto ? share : 0)
                let outer = item.target + edges.vertical + marginTop + marginBottom
                let (marginLeft, marginRight) = Self.crossMargins(Self.crossAlign(item.align, wrapReverse), itemStyle.margin[3].isAuto, itemStyle.margin[1].isAuto,
                                                                  edges.marginLeft, edges.marginRight, lineWidth - item.cross - edges.horizontal - edges.margins)
                placements.append(FlexPlacement(item: item, x: lineLeft, y: reverse ? top + main - growth - offset - outer : top + offset, contentWidth: item.cross,
                                                edges: Self.edges(edges, marginTop: marginTop, marginRight: marginRight, marginBottom: marginBottom, marginLeft: marginLeft),
                                                fixedHeight: item.target))
                offset += outer + gap + between
            }
        }

        // Pages: a single column breaks between its items and inside them as blocks do (14c): top down, an item crossing
        // a page break that is a picture or avoids breaks inside moves to the next page when it fits there; any other
        // grows by what its content moves down on the pages, and pushes what is below it. The free space after an item
        // (justify-content, auto margins, the end of a definite height) takes up the push first, so a footer held at the
        // bottom of a stretched card stays there. Several columns side by side move to the next page together when they
        // fit there (shortcut: breaking them is left).
        var (shift, end) = (0.0, top)
        if wrap {
            if page(top) != endPage(top + main) && fitsNextPage(main, top) && !atPageStart(top) { shift = nextPageStart(top) - top }
            for index in placements.indices { placements[index].y += shift }
        } else {
            placements = placements.enumerated().sorted(by: { ($0.element.y, $0.offset) < ($1.element.y, $1.offset) }).map(\.element)
            for index in placements.indices {
                var place = placements[index]
                let (item, edges) = (place.item, place.edges)
                let autoTop = edges.marginTop - item.edges.marginTop
                if index > 0 { shift -= Swift.min(Swift.max(0, shift - growth), Swift.max(0, place.y + autoTop - end - gap)) }
                end = place.y + autoTop + item.edges.marginTop + item.target + edges.vertical + item.edges.marginBottom
                var y = place.y + shift
                if forcedBreaks && index > 0 && !atPageStart(y) && (breaks(item.box).before || breaks(placements[index - 1].item.box).after) {
                    shift += nextPageStart(y) - y
                    y = nextPageStart(y)
                }
                let outer = item.target + edges.vertical + edges.marginTop + edges.marginBottom
                let forced = forcedBreaks && breaks(item.box).inside
                if forced || page(y) != endPage(y + outer) {
                    if !forced && (item.box.image != nil || item.style.avoidBreakInside) && fitsNextPage(outer, y) && !atPageStart(y) {
                        shift += nextPageStart(y) - y
                        y = nextPageStart(y)
                    } else if item.box.image == nil && measuring == 0,
                              case let content = try contentHeight(item.box, place.contentWidth, width, item.edges), item.target >= content - Self.epsilon {
                        // An item held below its content (max-height, shrunk) keeps its height; any other grows by what
                        // its content takes beyond its height across the breaks.
                        if let height = try probe(item.box, place.x, y, place.contentWidth, width, edges, nil) {
                            let more = height - outer
                            item.growth = Swift.max(0, more + item.target - content)
                            if more > Self.epsilon {
                                shift += more
                                place.fixedHeight = (place.fixedHeight ?? 0) + more
                            }
                        }
                    }
                }
                place.y = y
                placements[index] = place
            }
        }

        if let first = placements.first(where: { $0.item === items[0] }) {
            try recordFlexBaseline(items[0], first.y, first.edges.marginTop, items[0].cross, items[0].target)
        }
        // What is still pushed past the column's end makes it longer.
        if !wrap { shift = Swift.max(0, shift - (top + main - end)) }
        try use(endPage(top + main + shift))
        try layOut(placements, width, breaks: !wrap)
        return main + shift
    }

    /// Where an item goes: its margin box's left and top, its content width, its margins and borders, and a height it is held to.
    private struct FlexPlacement {
        let item: FlexItem
        let x: Double
        var y: Double
        let contentWidth: Double
        let edges: BoxEdges
        var fixedHeight: Double?
    }

    /// Lays the placed items out in the order of the document (tagged PDF and text order follow it, not `order`).
    private func layOut(_ placements: [FlexPlacement], _ containingWidth: Double, breaks: Bool = true) throws {
        guard measuring == 0 else { return }
        for place in placements.sorted(by: { $0.item.index < $1.item.index }) {
            _ = try layoutOwnBox(place.item.box, place.x, place.y, place.contentWidth, containingWidth, place.edges, fixedHeight: place.fixedHeight,
                                  breaks: breaks && !place.item.unbroken, growth: place.item.growth)
        }
    }

    /// Breaks the items into lines (css-flexbox-1 §9.3 step 5): as many as fit by their hypothetical outer sizes, at least one.
    private static func flexLines(_ items: [FlexItem], _ available: Double, _ gap: Double) -> [[FlexItem]] {
        var lines: [[FlexItem]] = []
        var used = 0.0
        for item in items {
            let outer = Swift.max(item.min, Swift.min(item.base, item.max)) + item.extra
            if lines.isEmpty || used + gap + outer > available + epsilon {
                lines.append([item])
                used = outer
            } else {
                lines[lines.count - 1].append(item)
                used += gap + outer
            }
        }
        return lines.isEmpty ? [[]] : lines
    }

    /// Where the lines of a wrapping container start along its cross axis (css-flexbox-1 §9.4 step 15, `align-content`);
    /// stretch grows `sizes`. With `wrap-reverse` the first line is at the cross end.
    private static func placeLines(_ sizes: inout [Double], _ total: Double, _ gap: Double, _ alignContent: String, _ wrapReverse: Bool) -> [Double] {
        let count = Double(sizes.count)
        let free = total - sizes.reduce(0, +) - gap * Swift.max(0, count - 1)

        // start and end are the container's own sides; flex-start and flex-end turn with wrap-reverse, by the mirror below.
        let align: String
        switch (alignContent, wrapReverse) {
        case ("start", true), ("end", false): align = "flex-end"
        case ("start", false), ("end", true): align = "flex-start"
        default: align = alignContent
        }
        var (lead, between) = (0.0, 0.0)
        switch align {
        case "flex-end": lead = free
        case "center": lead = free / 2
        case "space-between" where count > 1 && free > 0: between = free / (count - 1)
        case "space-around": (lead, between) = free > 0 ? (free / count / 2, free / count) : (free / 2, 0)
        case "space-evenly": (lead, between) = free > 0 ? (free / (count + 1), free / (count + 1)) : (free / 2, 0)
        default: break
        }
        if align == "stretch" && free > 0 {
            for index in sizes.indices { sizes[index] += free / count }
        }
        var positions = [Double](repeating: 0, count: sizes.count)
        var offset = lead
        for index in sizes.indices {
            positions[index] = wrapReverse ? total - offset - sizes[index] : offset
            offset += sizes[index] + gap + between
        }
        return positions
    }

    /// The cross alignment of an item: with wrap-reverse the cross start is the far side, so flex-start and flex-end
    /// swap; start and end are the container's own sides and do not.
    private static func crossAlign(_ align: String, _ wrapReverse: Bool) -> String {
        if align == "start" { return "flex-start" }
        if align == "end" { return "flex-end" }
        guard wrapReverse else { return align }
        switch align {
        case "flex-end": return "flex-start"
        case "center": return "center"
        default: return "flex-end"
        }
    }

    /// A percentage gap between rows is of the container's height, 0 while that is indefinite (css-align-3 §8.1).
    private static func rowGap(_ style: CssStyle, _ height: FlexHeight, _ width: Double) -> Double {
        style.rowGap.kind == .percent ? height.definite.map { style.rowGap.resolve($0) } ?? 0 : style.rowGap.resolve(width)
    }

    /// An item a column stretches to its width: auto width, no auto margins across, aligned stretch.
    private static func canStretchAcross(_ item: FlexItem) -> Bool {
        item.align == "stretch" && item.style.width.isAuto && !item.style.margin[1].isAuto && !item.style.margin[3].isAuto
    }

    /// The content width of an item stretched across a line of the given width, within its min-width and max-width.
    private static func stretchWidth(_ item: FlexItem, _ lineWidth: Double, _ containingWidth: Double) -> Double {
        let (style, edges) = (item.style, item.edges)
        let horizontal = style.borderBox ? edges.horizontal : 0
        let maxWidth = style.maxWidth.isNone ? Double.infinity : style.maxWidth.resolve(containingWidth) - horizontal
        return Swift.max(0, Swift.max(Swift.min(lineWidth - edges.horizontal - edges.margins, maxWidth), style.minWidth.resolve(containingWidth) - horizontal))
    }

    /// Resolves the flexible lengths of a line (css-flexbox-1 §9.7): grows or shrinks the items into `available`.
    private static func resolveFlexible(_ items: [FlexItem], _ available: Double) {
        func clamp(_ item: FlexItem, _ size: Double) -> Double { Swift.max(item.min, Swift.min(size, item.max)) }
        var hypothetical = 0.0
        for item in items {
            item.target = clamp(item, item.base)
            hypothetical += item.target + item.extra
        }
        let grow = hypothetical < available
        for item in items {
            let factor = grow ? item.style.flexGrow : item.style.flexShrink
            item.frozen = factor == 0 || (grow ? item.base > item.target : item.base < item.target)
        }
        func free() -> Double { available - items.reduce(0) { $0 + ($1.frozen ? $1.target : $1.base) + $1.extra } }
        let initial = free()
        for _ in 0..<maxFlexRounds {
            let open = items.filter { !$0.frozen }
            if open.isEmpty { return }
            var remaining = free()
            let factors = open.reduce(0) { $0 + (grow ? $1.style.flexGrow : $1.style.flexShrink) }
            if factors < 1 && abs(initial * factors) < abs(remaining) { remaining = initial * factors }
            let scaled = grow ? factors : open.reduce(0) { $0 + $1.style.flexShrink * $1.base }
            var violation = 0.0
            var violations = [Double](repeating: 0, count: open.count)
            for (index, item) in open.enumerated() {
                let part = grow ? item.style.flexGrow : item.style.flexShrink * item.base
                let target = item.base + (scaled > 0 ? remaining * part / scaled : 0)
                let clamped = clamp(item, target)
                violations[index] = clamped - target
                violation += violations[index]
                item.target = clamped
            }
            for (index, item) in open.enumerated() {
                item.frozen = abs(violation) < epsilon || (violation > 0 ? violations[index] > 0 : violations[index] < 0)
            }
        }
        for item in items { item.frozen = true }
    }

    /// The space before the first item, between items and in each auto margin along the main axis: auto margins take
    /// the free space first, then `justify-content` (css-flexbox-1 §8.1, §8.2); without room the items start at the start.
    private static func justify(_ justify: String, _ items: [FlexItem], _ free: Double, _ autoMargins: (FlexItem) -> Int) -> (lead: Double, between: Double, share: Double) {
        let count = Double(items.count)
        let margins = items.reduce(0) { $0 + autoMargins($1) }
        if margins > 0 && free > 0 { return (0, 0, free / Double(margins)) }
        switch justify {
        case "flex-end": return (free, 0, 0)
        case "center": return (free / 2, 0, 0)
        case "space-between" where items.count > 1 && free > 0: return (0, free / (count - 1), 0)
        case "space-around" where items.count > 0: return free > 0 ? (free / count / 2, free / count, 0) : (free / 2, 0, 0)
        case "space-evenly" where items.count > 0: return free > 0 ? (free / (count + 1), free / (count + 1), 0) : (free / 2, 0, 0)
        default: return (0, 0, 0)
        }
    }

    /// The margins on the cross axis: auto margins take the free space, else the item is aligned in the line (css-flexbox-1 §8.3).
    private static func crossMargins(_ align: String, _ startAuto: Bool, _ endAuto: Bool, _ start: Double, _ end: Double, _ free: Double) -> (Double, Double) {
        if (startAuto || endAuto) && free > 0 {
            switch (startAuto, endAuto) {
            case (true, true): return (start + free / 2, end + free / 2)
            case (true, false): return (start + free, end)
            default: return (start, end + free)
            }
        }
        switch align {
        case "flex-end": return (start + free, end)
        case "center": return (start + free / 2, end + free / 2)
        default: return (start, end + free)
        }
    }

    /// Stretches an item of auto height to the line (css-flexbox-1 §9.4 step 11); returns whether it was.
    private static func stretched(_ item: FlexItem, _ canStretch: Bool, _ room: Double, _ vertical: Double) -> Bool {
        guard item.align == "stretch" && canStretch else { return false }
        let adjust = item.style.borderBox ? vertical : 0
        let maxHeight = item.style.maxHeight.kind == .points ? item.style.maxHeight.value - adjust : Double.infinity
        let minHeight = item.style.minHeight.kind == .points ? item.style.minHeight.value - adjust : 0
        item.cross = Swift.max(0, Swift.max(minHeight, Swift.min(room, maxHeight)))
        return true
    }
}

/// Grid containers (ADR-0053 phase 15; .NET `CssLayout.Grid.cs`): the items in the areas `CssGrid` finds for them, the
/// tracks sized by `CssTrackSizing`; the items are laid out as flex items are. Pages: a row moves whole when it fits on the
/// next page, else it breaks inside its items and grows by what they move down; an item over several rows breaks where its
/// rows do.
/// Shortcut: an out-of-flow child stands where the container starts, not in an area of the grid.
extension CssLayout {
    /// Lays the items out in the rows and columns of a grid; returns the height they take (with the moves to later pages).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func grid(_ box: CssBlock, _ left: Double, _ width: Double, _ top: Double, _ height: FlexHeight, _ given: Double) throws -> Double {
        let style = box.style
        let (columnGap, rowGap) = (style.columnGap.resolve(width), Self.rowGap(style, height, width))
        let grid = try sizing.placement(box, CssTrackList.repetitions(style.gridColumns, width, columnGap), CssTrackList.repetitions(style.gridRows, height.definite, rowGap))
        var columns = try sizing.gridColumns(grid, width, columnGap, maxContent: false, stretch: style.justifyContent == "normal")
        let x = Self.placeLines(&columns, width, columnGap, Self.trackPlaces(style.justifyContent), false)
        func justified(_ item: FlexItem) -> String { item.style.justifySelf == "auto" ? style.justifyItems : item.style.justifySelf }

        // Each item in the width of its area: stretched, or as wide as its content.
        var items: [FlexItem] = []
        var areas: [Double] = []
        var ascents = [Double](repeating: 0, count: grid.rows.count)
        for place in grid.items {
            let last = place.column + place.columnSpan - 1
            let area = max(0, x[last] + columns[last] - x[place.column])
            let itemStyle = place.box.style
            let item = FlexItem(place.box, Self.edgesOf(itemStyle, area), place.index)
            item.align = itemStyle.alignSelf == "auto" ? style.alignItems : itemStyle.alignSelf
            if let picture = place.box.image {
                item.target = CssImageSize.resolve(picture, itemStyle, area, pageHeight(page(top))).width
            } else if justified(item) == "stretch" && itemStyle.width.isAuto && !itemStyle.margin[1].isAuto && !itemStyle.margin[3].isAuto {
                item.target = Self.stretchWidth(item, area, area)
            } else {
                item.target = try shrinkWidth(place.box, area, item.edges)
            }
            try measureItem(item, item.target, area)
            ascents[place.row] = max(ascents[place.row], item.ascent ?? 0)
            items.append(item)
            areas.append(area)
        }

        // Items aligned by their baselines go down to the lowest of their row.
        var shims: [Double] = []
        var demands: [CssTrackDemand] = []
        for (place, item) in zip(grid.items, items) {
            let shim = item.ascent.map { ascents[place.row] - $0 } ?? 0
            shims.append(shim)
            item.natural += shim
            let floor = item.edges.vertical + item.edges.marginTop + item.edges.marginBottom
            let automatic = item.style.height.kind != .points && item.style.minHeight.isAuto && item.box.image == nil
            demands.append(CssTrackDemand(start: place.row, span: place.rowSpan, minimum: automatic && item.style.overflow != "visible" ? floor : item.natural,
                                          min: item.natural, max: item.natural, floor: automatic ? floor : nil))
        }

        // The rows: in a definite height, else by their content within the container's min-height and max-height.
        let gaps = rowGap * Double(max(0, grid.rows.count - 1))
        func sized(_ available: Double?) -> [Double] {
            CssTrackSizing.size(grid.rows, demands, available, gap: rowGap, maxContent: true, stretch: style.alignContent == "stretch")
        }
        var growth = given
        var rows = sized(height.definite)
        let natural = rows.reduce(0, +) + gaps
        let total = height.definite ?? min(max(natural, height.min), max(height.min, height.max))
        if height.definite == nil && abs(total - natural) > Self.epsilon {
            rows = sized(total)
        } else if height.definite != nil && growth > 0 {
            // What the content takes at page breaks is not free space: the rows share out the rest and grow into it below.
            growth = min(growth, max(0, total - sized(nil).reduce(0, +) - gaps))
            rows = sized(total - growth)
        }
        let y = Self.placeLines(&rows, total - (height.definite == nil ? 0 : growth), rowGap, Self.trackPlaces(style.alignContent), false)
        var starting = [[Int]](repeating: [], count: rows.count)
        var ending = starting
        for (index, place) in grid.items.enumerated() {
            starting[place.row].append(index)
            ending[place.row + place.rowSpan - 1].append(index)
        }

        // Top down: the rows on their pages.
        var tops = [Double](repeating: 0, count: rows.count)
        var bottoms = tops
        var aligned = [Bool](repeating: true, count: items.count)
        var (shift, grown) = (0.0, 0.0)
        let room = height.max - rows.reduce(0, +) - gaps
        for row in rows.indices {
            var rowTop = top + y[row] + shift

            // break-before and break-after of the items are the row's, as of a flex line (the first row's may have become
            // the container's, see `breaks`).
            if forcedBreaks && (row > 0 || !breaks(box).before) && !atPageStart(rowTop)
                && (starting[row].contains { breaks(items[$0].box).before } || (row > 0 && ending[row - 1].contains { breaks(items[$0].box).after })) {
                shift += nextPageStart(rowTop) - rowTop
                rowTop = nextPageStart(rowTop)
            }

            // A row crossing a page break moves whole when it fits on the next page, unless a forced break inside an item
            // breaks it; with it what does not break: a picture, or an item with break-inside: avoid, over all its rows.
            var extent = forcedBreaks && starting[row].contains { breaks(items[$0].box).inside } ? 0 : rows[row]
            for index in starting[row] where items[index].box.image != nil || (items[index].style.avoidBreakInside && !breaks(items[index].box).inside) {
                extent = max(extent, items[index].natural)
            }
            if page(rowTop) != endPage(rowTop + extent) && fitsNextPage(extent, rowTop) && !atPageStart(rowTop) {
                shift += nextPageStart(rowTop) - rowTop
                rowTop = nextPageStart(rowTop)
            }
            tops[row] = rowTop
            let bottom = rowTop + rows[row]
            var more = 0.0
            for index in ending[row] {
                let (place, item) = (grid.items[index], items[index])
                let itemTop = tops[place.row]
                let forced = forcedBreaks && breaks(item.box).inside
                let crosses = page(itemTop) != endPage(max(bottom, itemTop + item.natural))
                if !forced && !crosses { continue }

                // Laid out once to see how far it grows on the pages; what it overflows its area by anyway does not count.
                aligned[index] = false
                let edges = Self.edges(item.edges, marginTop: item.edges.marginTop + shims[index], marginRight: item.edges.marginRight,
                                       marginBottom: item.edges.marginBottom, marginLeft: item.edges.marginLeft)
                guard measuring == 0, item.box.image == nil,
                      let tried = try probe(item.box, left + x[place.column], itemTop, item.target, areas[index], edges, item.clamped ? item.cross : nil) else { continue }
                item.growth = max(0, tried - item.natural)
                let overflow = max(0, item.natural - (y[row] + rows[row] - y[place.row]))
                if item.growth > Self.epsilon {
                    more = max(more, itemTop + tried - overflow - bottom)
                } else if !crosses {
                    // Its breaks fell at a page start: an ordinary item.
                    (aligned[index], item.unbroken) = (true, true)
                }
            }

            // A definite height or a max-height holds the growth.
            more = min(more, max(0, room - grown))
            (shift, grown) = (shift + more, grown + more)
            bottoms[row] = bottom + more
        }

        var placed: [(item: FlexItem, x: Double, y: Double, area: Double, edges: BoxEdges, height: Double?)] = []
        for (index, place) in grid.items.enumerated() {
            let item = items[index]
            let (itemStyle, edges) = (item.style, item.edges)
            let (margin, itemTop) = (itemStyle.margin, tops[place.row])
            let area = bottoms[place.row + place.rowSpan - 1] - itemTop
            var fixed = item.clamped
            if item.box.image == nil {
                if Self.stretched(item, itemStyle.height.isAuto && !margin[0].isAuto && !margin[2].isAuto, area - edges.vertical - edges.marginTop - edges.marginBottom, edges.vertical) {
                    fixed = true
                }
                if itemStyle.height.kind == .percent {
                    // A percentage height is of the area, which is known by now.
                    item.cross = max(0, itemStyle.height.resolve(area) - (itemStyle.borderBox ? edges.vertical : 0))
                    fixed = true
                }
            }
            let (marginLeft, marginRight) = Self.crossMargins(Self.crossAlign(justified(item), false), margin[3].isAuto, margin[1].isAuto, edges.marginLeft, edges.marginRight,
                                                              areas[index] - item.target - edges.horizontal - edges.margins)
            var (marginTop, marginBottom) = (edges.marginTop + (item.ascent == nil ? 0 : shims[index]), edges.marginBottom)
            if item.ascent == nil && aligned[index] {
                (marginTop, marginBottom) = Self.crossMargins(Self.crossAlign(item.align, false), margin[0].isAuto, margin[2].isAuto, edges.marginTop, edges.marginBottom,
                                                              area - item.cross - edges.vertical - edges.marginTop - edges.marginBottom)
            }
            placed.append((item, left + x[place.column], itemTop, areas[index],
                           Self.edges(edges, marginTop: marginTop, marginRight: marginRight, marginBottom: marginBottom, marginLeft: marginLeft), fixed ? item.cross : nil))
        }

        // The container's baseline: the one the items of its first row share, else its first item's (css-grid-1 §10.6).
        func rank(_ index: Int) -> (Int, Int, Int, Int) { (grid.items[index].row, items[index].ascent == nil ? 1 : 0, grid.items[index].column, index) }
        if let first = items.indices.min(by: { rank($0) < rank($1) }) {
            try recordFlexBaseline(items[first], placed[first].y, placed[first].edges.marginTop, items[first].target, items[first].cross)
        }
        let end = max(total, bottoms.last.map { $0 - top } ?? 0)
        try use(endPage(top + end))
        if measuring == 0 {
            // In the order of the document, which the tagged PDF and the text of the page keep.
            for place in placed.sorted(by: { $0.item.index < $1.item.index }) {
                _ = try layoutOwnBox(place.item.box, place.x, place.y, place.item.target, place.area, place.edges, fixedHeight: place.height,
                                      breaks: !place.item.unbroken, growth: place.item.growth)
            }
        }
        return end
    }

    /// The keyword for `placeLines`: the tracks of size auto took the space to stretch already.
    private static func trackPlaces(_ keyword: String) -> String {
        switch keyword {
        case "normal", "stretch", "left": return "start"
        case "right": return "end"
        default: return keyword
        }
    }
}

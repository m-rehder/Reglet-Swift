import Foundation
import RegletCore

/// A laid-out table cell.
struct PdfCellLayout {
    let cell: TableCell
    let width: Double
    let padX: Double
    let padY: Double
    var lines: [PdfCellLine]
    let background: Color?
    let continuation: Bool
    let merged: Bool
    let lastContinuation: Bool
    let atSpanStart: Bool
    let atSpanEnd: Bool
    let area: TableStyleArea?
    /// A row-spanning cell whose height is shared among its rows (laid out over all of them).
    var spanned = false
}

/// A line of a cell: a text line (`atoms`) or a box (image, nested table) with
/// its own size, drawn at its top-left corner.
struct PdfCellLine {
    let atoms: [TextAtom]?
    let width: Double
    let height: Double
    let draw: ((Double, Double) throws -> Void)?
    /// A text line's indent, width and tab stops come from its paragraph.
    var lastOfParagraph = false
    /// The lines (start, end) of a paragraph of several lines under widow and orphan control.
    var keptParagraph: (start: Int, end: Int)?
    var indent = 0.0
    var available: Double?
    var tabStops: [TabStop]?
    var heading: (level: Int, title: String, index: Int)?
    var before = 0.0
    var after = 0.0
    var spacing: LineSpacing?
    var figure = false
    var altText: String?
    var notes: [(number: Int, text: String)]?
    /// The line height and ascent of the paragraph mark: the line's height without visible text.
    var empty = (height: 0.0, ascent: 0.0)

    var cellNotes: [(number: Int, text: String)] { notes ?? (atoms ?? []).compactMap(\.note) }

    static func text(_ atoms: [TextAtom], lastOfParagraph: Bool = false, indent: Double = 0,
                     available: Double? = nil, tabStops: [TabStop]? = nil) -> PdfCellLine {
        PdfCellLine(atoms: atoms, width: 0, height: 0, draw: nil, lastOfParagraph: lastOfParagraph,
                    indent: indent, available: available, tabStops: tabStops)
    }
}

/// A laid-out table row; each text line takes its height from its own text (the row's line height is for a row without text).
struct PdfRowLayout {
    let isHeader: Bool
    var cells: [PdfCellLayout]
    let lineHeight: Double
    let ascent: Double
    var minHeight: Double
    let exactHeight: Double
    let padY: Double
    let border: ParagraphBorder?
    /// The height a row-spanning cell needs from this row on; the rows stay on one page.
    var keepHeight = 0.0
    /// As in Word, the table's grid above the row takes its width above the text; a cell's own border stays inside.
    var borderTop = 0.0

    func heightOf(_ line: PdfCellLine) -> Double {
        guard line.atoms != nil else { return line.height }
        let natural = textHeightOf(line)
        let height: Double
        if let spacing = line.spacing {
            switch spacing.rule {
            case .multiple: height = natural * spacing.factor
            case .atLeast: height = max(natural, spacing.height.points)
            case .exactly: height = spacing.height.points
            }
        } else {
            height = natural
        }
        return height + imageExtra(line, PdfBlockRenderer.atomLineHeight, natural) + line.before + line.after
    }

    /// The height of a text line from the fonts of its own text, as in Word: a line in Arial beside a cell in Yu
    /// Gothic keeps Arial's height. An empty line takes its paragraph mark; a line of only pictures the row's.
    func textHeightOf(_ line: PdfCellLine) -> Double { lineMetrics(line).height }

    /// The height above the baseline of a text line, from its own text as `textHeightOf`.
    func ascentOf(_ line: PdfCellLine) -> Double { lineMetrics(line).ascent }

    private func lineMetrics(_ line: PdfCellLine) -> (height: Double, ascent: Double) {
        let measured = PdfBlockRenderer.measured(line.atoms ?? [])
        if measured.isEmpty { return line.empty.height > 0 ? line.empty : (lineHeight, ascent) }
        let text = measured.filter { $0.image == nil }
        guard !text.isEmpty else { return (lineHeight, ascent) }
        return (text.map { $0.font.metrics.lineHeightEm * $0.fontSize }.max()!, text.map { $0.font.metrics.ascentEm * $0.fontSize }.max()!)
    }

    /// The height of the first piece of a row that may split: its first line in every cell.
    var firstPieceHeight: Double {
        let first = cells.filter { !$0.spanned && !$0.lines.isEmpty }.map { heightOf($0.lines[0]) + 2 * $0.padY }.max() ?? 0
        return borderTop + max(max(minHeight, lineHeight + 2 * padY), first)
    }

    /// How far an inline image in the line moves its baseline down, below the line's ascent.
    func imageRise(_ line: PdfCellLine) -> Double { imageExtra(line, PdfBlockRenderer.atomAscent, ascentOf(line)) }

    // As in a paragraph, an image line is as high as its image needs and its baseline as low.
    private func imageExtra(_ line: PdfCellLine, _ measure: (TextAtom) -> Double, _ rowValue: Double) -> Double {
        guard let extra = line.atoms?.filter({ $0.image != nil }).map(measure).max() else { return 0 }
        return max(0, extra - rowValue)
    }

    var naturalHeight: Double {
        guard exactHeight <= 0 else { return exactHeight }
        // Each cell counts with its own padding; a cell spanning rows is laid out over all of them.
        let content = cells.filter { !$0.spanned && !$0.lines.isEmpty }
            .map { $0.lines.reduce(0) { $0 + heightOf($1) } + 2 * $0.padY }.max() ?? 0
        return borderTop + max(minHeight, lineHeight + 2 * padY, content)
    }
}

extension PdfBlockRenderer {
    func renderTable(_ table: TableBlock) throws {
        // A header table drawn on a page break keeps its own indent.
        let outerIndent = tableIndent
        tableIndent = table.leftIndent?.points ?? 0
        defer { tableIndent = outerIndent }
        let rows = try layoutTable(table, page.width, depth: 0)
        if rows.isEmpty { return }

        var headerCount = 0
        while headerCount < rows.count, rows[headerCount].isHeader { headerCount += 1 }

        let header = Array(rows.prefix(headerCount))
        let repeatHeader = headerCount > 0 && headerCount < rows.count
            && header.allSatisfy { $0.cells.allSatisfy { !$0.merged && !$0.continuation } }
            && header.reduce(0) { $0 + $1.naturalHeight } <= page.height / 2

        page.beginContainer("Table")
        for (index, row) in rows.enumerated() {
            // A band is clipped there: the rows below it would be drawn on every page for nothing.
            if page.isBelowBand { break }
            if row.keepHeight > page.cursor - page.bottom && !page.isAtPageTop {
                try newTablePage(repeatHeader && index >= headerCount ? header : nil)
            }
            let radius = table.cornerRadius?.points ?? 0
            try renderTableRow(row, repeatHeader && index >= headerCount ? header : nil,
                               topRadius: index == 0 ? radius : 0,
                               bottomRadius: index == rows.count - 1 ? radius : 0)
        }
        page.advance(min(Self.tableBottomBand(rows), max(0, page.cursor - page.bottom)))
        page.endContainer()
    }

    /// Lays out the rows of a table for the given width.
    func layoutTable(_ table: TableBlock, _ availableWidth: Double, depth: Int) throws -> [PdfRowLayout] {
        var result: [PdfRowLayout] = []
        let logicalColumns = TableLayout.logicalColumns(table)
        if logicalColumns == 0 { return result }

        // Outside a fixed layout Word widens a column to its longest word rather than breaking inside it.
        let widths: [Double]
        if TableLayout.usesAutoFit(table) {
            widths = try autoFitColumns(table, logicalColumns, availableWidth)
        } else {
            let resolved = try TableLayout.resolveColumnWidthsWithPercent(table, columnCount: logicalColumns, availablePoints: availableWidth)
            widths = table.fixedColumnWidths
                ? resolved : TableLayout.widenToMinimums(resolved, try columnContentWidths(table, logicalColumns, withMaximum: false).minimum)
        }

        let style = table.style
        let styleBorder = table.border ?? style?.border
        let tablePadY = TableLayout.cellPadding(table, nil).vertical.points
        let size = defaults.fontSize.points
        let defaultMetrics = page.fontCatalog.getFont(nil, false, false).metrics

        let maxBoxHeight = max(1, page.height - 2 * tablePadY - 1)

        var rowIndex = 0
        var remaining = [Int](repeating: 0, count: logicalColumns)
        var coveredCell = [TableCell?](repeating: nil, count: logicalColumns)
        var coveredBackground = [Color?](repeating: nil, count: logicalColumns)
        var coveredAtStart = [Bool](repeating: false, count: logicalColumns)
        var coveredAtEnd = [Bool](repeating: false, count: logicalColumns)

        for row in table.rows {
            var conditional: Color? = row.isHeader
                ? style?.headerBackground
                : (TableConditionalStyle.isBanded(table, rowIndex: rowIndex) ? style?.bandBackground : nil)
            if rowIndex == table.rows.count - 1, !row.isHeader, let lastRowBackground = style?.lastRowBackground {
                conditional = lastRowBackground
            }

            var cells: [PdfCellLayout] = []
            var cellIndex = 0
            var columnIndex = 0
            while columnIndex < logicalColumns {
                if remaining[columnIndex] > 0 {
                    remaining[columnIndex] -= 1
                    let spanCell = coveredCell[columnIndex]!
                    let continuationPadding = TableLayout.cellPadding(table, spanCell)
                    let continuationPadX = continuationPadding.horizontal.points
                    let continuationPadY = continuationPadding.vertical.points
                    cells.append(PdfCellLayout(
                        cell: spanCell, width: widths[min(columnIndex, widths.count - 1)],
                        padX: continuationPadX, padY: continuationPadY, lines: [],
                        background: coveredBackground[columnIndex], continuation: true, merged: false,
                        lastContinuation: remaining[columnIndex] == 0,
                        atSpanStart: coveredAtStart[columnIndex], atSpanEnd: coveredAtEnd[columnIndex], area: nil))
                    columnIndex += 1
                    continue
                }

                if cellIndex >= row.cells.count {
                    columnIndex += 1
                    continue
                }

                let cell = row.cells[cellIndex]
                cellIndex += 1
                let span = min(max(cell.columnSpan, 1), max(1, logicalColumns - columnIndex))
                var cellWidth = 0.0
                var offset = 0
                while offset < span, columnIndex + offset < widths.count {
                    cellWidth += widths[columnIndex + offset]
                    offset += 1
                }

                let padding = TableLayout.cellPadding(table, cell)
                let padX = padding.horizontal.points
                let padY = padding.vertical.points
                let available = max(1, cellWidth - 2 * padX)
                let area = TableConditionalStyle.areaOf(table, style: style, row: row, rowIndex: rowIndex,
                                                        columnIndex: columnIndex, columnCount: logicalColumns)
                let lines = try buildCellLines(cell, available, maxBoxHeight, depth, area)
                var styleBackground = conditional
                if !row.isHeader, columnIndex == 0, let firstColumn = style?.firstColumnBackground {
                    styleBackground = firstColumn
                } else if !row.isHeader, columnIndex + span - 1 == logicalColumns - 1,
                          let lastColumn = style?.lastColumnBackground {
                    styleBackground = lastColumn
                }

                let background = cell.background ?? styleBackground
                let merged = cell.rowSpan > 1
                if merged {
                    var offset = 0
                    while offset < span, columnIndex + offset < logicalColumns {
                        remaining[columnIndex + offset] = cell.rowSpan - 1
                        coveredCell[columnIndex + offset] = cell
                        coveredBackground[columnIndex + offset] = background
                        coveredAtStart[columnIndex + offset] = offset == 0
                        coveredAtEnd[columnIndex + offset] = offset == span - 1
                        offset += 1
                    }
                }

                cells.append(PdfCellLayout(
                    cell: cell, width: cellWidth, padX: padX, padY: padY, lines: lines,
                    background: background, continuation: false, merged: merged,
                    lastContinuation: false, atSpanStart: true, atSpanEnd: true, area: area))
                columnIndex += span
            }

            // The line height comes from the text of the row's cells (an empty line from its paragraph's
            // font); the document's size only for a row without any text line.
            var lineHeight = 0.0
            var ascent = 0.0
            for line in cells.flatMap(\.lines) {
                guard let atoms = line.atoms else { continue }
                let measured = Self.measured(atoms)
                if measured.isEmpty {
                    lineHeight = max(lineHeight, line.empty.height)
                    ascent = max(ascent, line.empty.ascent)
                }
                // An inline image raises only its own line (imageRise), not every line of the row.
                for atom in measured where atom.image == nil {
                    lineHeight = max(lineHeight, atom.font.metrics.lineHeightEm * atom.fontSize)
                    ascent = max(ascent, atom.font.metrics.ascentEm * atom.fontSize)
                }
            }
            if lineHeight == 0 {
                lineHeight = defaultMetrics.lineHeightEm * size
                ascent = defaultMetrics.ascentEm * size
            }

            if lineHeight + 2 * tablePadY > page.height {
                throw RegletError.unsupported("PDF: a table row is taller than the available page content.")
            }

            // Row height: as in Word, a minimum is for the content: the cells' top and bottom padding and the table's
            // grid above the row come on top of it; an exact height includes both.
            let requestedHeight = row.height?.points ?? 0
            let minimumPadding = requestedHeight > 0 ? 2 * (cells.map(\.padY).max() ?? tablePadY) : 0
            result.append(PdfRowLayout(
                isHeader: row.isHeader, cells: cells, lineHeight: lineHeight, ascent: ascent,
                minHeight: row.heightRule != .exactly ? requestedHeight + minimumPadding : 0,
                exactHeight: row.heightRule == .exactly ? requestedHeight : 0,
                padY: tablePadY, border: styleBorder))
            rowIndex += 1
        }

        // As Word does, a horizontal border takes its width in the row below it: the text starts below the border.
        var previousBottom = 0.0
        for index in result.indices {
            let row = result[index]
            let top = max(previousBottom, row.cells.filter { !$0.continuation }.map { Self.borderWidth($0, row.border, top: true) }.max() ?? 0)
            previousBottom = row.cells.filter { !$0.merged }.map { Self.borderWidth($0, row.border, top: false) }.max() ?? 0
            // Only the table's grid takes its room in the row; Word draws a cell's own border inside the row, whatever its height rule.
            let grid = row.cells.filter { !$0.continuation }
                .map { Self.gridWidth($0.area?.border ?? row.border ?? Self.defaultTableBorder) }.max() ?? 0
            if row.exactHeight == 0 {
                result[index].borderTop = min(grid, top)
            }
        }

        spreadRowSpans(&result)
        for index in result.indices where table.rows[index].keepTogether && result[index].naturalHeight <= page.height {
            // A row kept together moves whole to the next page, if a page can hold it.
            result[index].keepHeight = max(result[index].keepHeight, result[index].naturalHeight)
        }
        // As in Word, a row with a paragraph that keeps with the next (keepNext, or a heading) moves to the next page
        // together with the start of the next row; from the end, so a chain of such rows moves as one.
        for index in stride(from: result.count - 2, through: 0, by: -1) {
            let keeps = table.rows[index].cells.contains { cell in
                cell.blocks.contains { block in
                    block is Heading || ((block as? Paragraph).map { styleOf($0).keepWithNext == true } ?? false)
                }
            }
            guard keeps else { continue }
            let next = result[index + 1]
            let total = result[index].naturalHeight + (next.keepHeight > 0 ? next.keepHeight : min(next.naturalHeight, next.firstPieceHeight))
            if total <= page.height { result[index].keepHeight = max(result[index].keepHeight, total) }
        }
        return result
    }

    /// The width of a table's grid line (none is 0).
    private static func gridWidth(_ border: ParagraphBorder) -> Double { border.style == .none ? 0 : border.width.points }

    /// The width of a cell's top or bottom border, resolved as `drawCellBorders` draws it.
    private static func borderWidth(_ cell: PdfCellLayout, _ tableBorder: ParagraphBorder?, top: Bool) -> Double {
        let border = (top ? cell.cell.borders?.top : cell.cell.borders?.bottom) ?? cell.area?.border ?? tableBorder ?? defaultTableBorder
        return border.style == .none ? 0 : border.width.points
    }

    /// The bottom border below the last row of a table, which Word adds to the table's height.
    static func tableBottomBand(_ rows: [PdfRowLayout]) -> Double {
        guard let last = rows.last, last.exactHeight <= 0 else { return 0 }
        return last.cells.filter { !$0.merged }.map { borderWidth($0, last.border, top: false) }.max() ?? 0
    }

    /// A row-spanning cell shares its height among its rows: only what they lack together goes to
    /// the last one. The rows then stay on one page, because the text is drawn from the first row;
    /// a span that cannot fit on a page keeps the cell in its first row, where it can be split.
    private func spreadRowSpans(_ rows: inout [PdfRowLayout]) {
        for rowIndex in rows.indices {
            for index in rows[rowIndex].cells.indices {
                let cell = rows[rowIndex].cells[index]
                let last = min(rowIndex + cell.cell.rowSpan - 1, rows.count - 1)
                if !cell.merged || last == rowIndex { continue }

                rows[rowIndex].cells[index].spanned = true
                let height = rows[rowIndex...last].reduce(0) { $0 + $1.naturalHeight }
                let content = rows[rowIndex].borderTop + cell.lines.reduce(0) { $0 + rows[rowIndex].heightOf($1) } + 2 * cell.padY
                let total = max(height, content)
                if total > page.height || (content > height && rows[last].exactHeight > 0) {
                    rows[rowIndex].cells[index].spanned = false
                    continue
                }
                if content > height {
                    rows[last].minHeight = rows[last].naturalHeight - rows[last].borderTop + content - height
                }
                rows[rowIndex].keepHeight = max(rows[rowIndex].keepHeight, total)
            }
        }
    }

    /// The lines of a cell: wrapped text, images scaled to the cell width and
    /// nested tables as one box each.
    func buildCellLines(
        _ cell: TableCell, _ available: Double, _ maxBoxHeight: Double, _ depth: Int,
        _ area: TableStyleArea? = nil
    ) throws -> [PdfCellLine] {
        var lines: [PdfCellLine] = []
        var textBlocks: [Block] = []

        func flushText() throws {
            if textBlocks.isEmpty { return }
            // Per paragraph: its left, right and first-line indent apply inside the cell as in
            // Word and LibreOffice (kept within the cell, a hanging line does not enter the padding).
            for block in textBlocks {
                let style = (block as? Heading)?.style ?? styleOf(block as! Paragraph)
                let title = (block as? Heading).map { Self.inlineText($0.inlines) } ?? ""
                let cellHeadingIndex = headingIndex
                if !band && !title.isEmpty { headingIndex += 1 }
                let left = max(0, style.leftIndent?.points ?? 0)
                let width = max(1, available - left - max(0, style.rightIndent?.points ?? 0))
                let firstIndent = max(-left, style.firstLineIndent?.points ?? 0)
                let atoms = try extractAtoms([block], cell, area)
                let emptyFormat = markFormat(
                    (block as? Heading).map { Typography.headingSize($0.level).points }, TableLayout.cellParagraphStyle(style, cell: cell))
                let empty = (emptyFormat.font.metrics.lineHeightEm * emptyFormat.size, emptyFormat.font.metrics.ascentEm * emptyFormat.size)
                var segmentStart = 0
                var firstSegment = true
                let paragraphStart = lines.count
                for index in 0...atoms.count where index == atoms.count || atoms[index].isHardBreak {
                    let firstWidth = firstSegment ? max(1, width - firstIndent) : width
                    let wrapped = wrapAtoms(
                        Array(atoms[segmentStart..<index]), width, style.tabStops, firstLineWidth: firstWidth,
                        tabOffset: left, firstTabOffset: left + (firstSegment ? firstIndent : 0))
                    for (line, lineAtoms) in wrapped.enumerated() {
                        let first = firstSegment && line == 0
                        var cellLine = PdfCellLine.text(
                            lineAtoms, lastOfParagraph: line == wrapped.count - 1,
                            indent: left + (first ? firstIndent : 0), available: first ? firstWidth : width,
                            tabStops: style.tabStops)
                        if first, let heading = block as? Heading, !title.isEmpty, !band {
                            cellLine.heading = (heading.level.rawValue, title, cellHeadingIndex)
                        }
                        cellLine.before = first ? style.spaceBefore?.points ?? 0 : 0
                        cellLine.after = index == atoms.count && line == wrapped.count - 1
                            ? ParagraphSpacing.spaceAfter(style, compact: true) : 0
                        cellLine.spacing = style.lineSpacing
                        cellLine.empty = empty
                        lines.append(cellLine)
                    }
                    segmentStart = index + 1
                    firstSegment = false
                }
                // Widow and orphan control: the lines of the paragraph know it, so a page break keeps two on each side.
                if style.widowControl != false, lines.count - paragraphStart > 1 {
                    for line in paragraphStart..<lines.count { lines[line].keptParagraph = (paragraphStart, lines.count) }
                }
            }
            textBlocks.removeAll()
        }

        for cellBlock in try flattenCellLists(cell.blocks, parentLevel: 0) {
            // An embedded object is its preview picture (ADR-0029).
            let block: Block
            if let embedded = cellBlock as? EmbeddedObject {
                guard let image = try previewImage(embedded) else { continue }
                block = image
            } else {
                block = cellBlock
            }
            switch block {
            case is Paragraph, is Heading:
                textBlocks.append(block)
            case let image as ImageBlock where image.mediaType == .svg:
                try flushText()
                guard let drawing = try convertSvg(image) else { break }
                let size = try ImageLayout.resolve(image)
                guard size.width.points > 0, size.height.points > 0 else { break }
                let scale = min(1, min(available / size.width.points, maxBoxHeight / size.height.points))
                let width = size.width.points * scale
                let height = size.height.points * scale
                lines.append(PdfCellLine(atoms: nil, width: width, height: height, draw: { [page] x, top in
                    let y = top - height
                    if let crop = image.crop, !crop.isEmpty {
                        let scaledWidth = width / (1 - crop.left - crop.right)
                        let scaledHeight = height / (1 - crop.top - crop.bottom)
                        page.beginClip(x, y, width, height)
                        page.drawVector(drawing, scaledWidth, scaledHeight, x - crop.left * scaledWidth, y - crop.bottom * scaledHeight)
                        page.endClip()
                    } else {
                        page.drawVector(drawing, width, height, x, y)
                    }
                }, figure: true, altText: image.altText))
            case let image as ImageBlock:
                try flushText()
                let handle = try images.getImage(image)
                let scale = min(1, min(available / handle.width, maxBoxHeight / handle.height))
                let width = handle.width * scale
                let height = handle.height * scale
                lines.append(PdfCellLine(atoms: nil, width: width, height: height, draw: { [page] x, top in
                    let y = top - height
                    if let crop = image.crop, !crop.isEmpty {
                        let scaledWidth = width / (1 - crop.left - crop.right)
                        let scaledHeight = height / (1 - crop.top - crop.bottom)
                        page.beginClip(x, y, width, height)
                        page.drawImage(handle.resourceName, scaledWidth, scaledHeight,
                                       x - crop.left * scaledWidth, y - crop.bottom * scaledHeight)
                        page.endClip()
                    } else {
                        page.drawImage(handle.resourceName, width, height, x, y)
                    }
                }, figure: true, altText: image.altText))
            case let equation as Equation:
                // A formula in a cell: laid out like a display equation, scaled down to the cell, left-aligned
                // unless it asks for centre or right (the cell is the measure).
                try flushText()
                let mathBox = page.mathLayout().layout(equation.root, defaults.fontSize.points)
                try reportMissingMathGlyphs(mathBox)
                let mathScale = min(1, min(available / max(1, mathBox.width), maxBoxHeight / max(1, mathBox.height)))
                let mathWidth = mathBox.width * mathScale
                let mathHeight = mathBox.height * mathScale
                let shift: Double
                switch equation.alignment {
                case .center?: shift = (available - mathWidth) / 2
                case .right?: shift = available - mathWidth
                default: shift = 0
                }
                lines.append(PdfCellLine(atoms: nil, width: mathWidth, height: mathHeight, draw: { [page] x, top in
                    page.beginStructure("Formula", equation.altText)
                    page.drawMath(mathBox, x + shift, top - mathBox.ascent * mathScale, mathScale)
                    page.endStructure()
                }))
            case let shape as DrawingShape:
                // In a cell a shape stands in the line, also a floating one, as a picture does.
                try flushText()
                let shapeScale = min(1, min(available / max(1, shape.width.points), maxBoxHeight / max(1, shape.height.points)))
                let shapeWidth = shape.width.points * shapeScale
                let shapeHeight = shape.height.points * shapeScale
                var line = PdfCellLine(atoms: nil, width: shapeWidth, height: max(1, shapeHeight), draw: { [self] x, top in
                    try drawTurnedShape(shape, shapeWidth, shapeHeight, x, top - shapeHeight)
                })
                line.figure = shape.kind != .textBox
                line.altText = shape.altText
                lines.append(line)
            case let group as ShapeGroup:
                try flushText()
                let groupScale = min(1, min(available / group.width.points, maxBoxHeight / group.height.points))
                let groupWidth = group.width.points * groupScale
                let groupHeight = group.height.points * groupScale
                var line = PdfCellLine(atoms: nil, width: groupWidth, height: groupHeight, draw: { [self] x, top in
                    try drawShapeGroup(group, groupScale, x, top)
                })
                line.figure = group.isFigure
                line.altText = group.altText
                lines.append(line)
            case let field as FormField:
                try flushText()
                let fieldWidth = min(field.width.points, available)
                let fieldHeight = min(field.height.points, maxBoxHeight)
                lines.append(PdfCellLine(atoms: nil, width: fieldWidth, height: fieldHeight, draw: { [page] x, top in
                    page.addFormWidget(field, x, top - fieldHeight, fieldWidth, fieldHeight)
                }))
            case let chart as Chart:
                try flushText()
                let scale = min(1, min(available / chart.width.points, maxBoxHeight / chart.height.points))
                let chartWidth = chart.width.points * scale
                let chartHeight = chart.height.points * scale
                var line = PdfCellLine(atoms: nil, width: chartWidth, height: chartHeight, draw: { [self] x, top in
                    try drawChart(chart, chartWidth, chartHeight, x, top - chartHeight)
                })
                line.figure = true
                line.altText = chart.altText ?? chart.title
                lines.append(line)
            case let nested as TableBlock:
                try flushText()
                let previousHeadingIndex = headingIndex
                let previousFootnoteNumber = footnoteNumber
                let previousEndnoteNumber = endnoteNumber
                let previousEndnoteCount = endnotes.count
                if depth < Self.maxNestedTableDepth,
                   let box = try layoutNestedTable(nested, available, maxBoxHeight, depth + 1) {
                    if box.height > 0 { lines.append(box) }
                } else {
                    headingIndex = previousHeadingIndex
                    footnoteNumber = previousFootnoteNumber
                    endnoteNumber = previousEndnoteNumber
                    endnotes.removeSubrange(previousEndnoteCount...)
                    try handler.report("PDF: a nested table that is too deep or taller than a page is drawn as text.")
                    textBlocks.append(contentsOf: try flattenNestedTable(nested))
                }
            default:
                try handler.report("PDF: \(type(of: block)) in table cells is not rendered.")
            }
        }

        try flushText()
        if lines.isEmpty {
            // A cell without blocks holds an empty paragraph in the document's font, as in Word.
            let emptyFormat = markFormat(nil, nil)
            var line = PdfCellLine.text([], lastOfParagraph: true)
            line.empty = (emptyFormat.font.metrics.lineHeightEm * emptyFormat.size, emptyFormat.font.metrics.ascentEm * emptyFormat.size)
            lines.append(line)
        }
        return lines
    }

    private func flattenNestedTable(_ table: TableBlock) throws -> [Block] {
        var blocks: [Block] = []
        for row in table.rows {
            for cell in row.cells {
                for block in try flattenCellLists(cell.blocks, parentLevel: 0) {
                    if block is Paragraph || block is Heading {
                        blocks.append(block)
                    } else if let nested = block as? TableBlock {
                        blocks.append(contentsOf: try flattenNestedTable(nested))
                    }
                }
            }
        }
        return blocks
    }

    /// A nested table as one box; nil if it does not fit on a page.
    func layoutNestedTable(
        _ table: TableBlock, _ width: Double, _ maxHeight: Double, _ depth: Int
    ) throws -> PdfCellLine? {
        let rows = try layoutTable(table, width, depth: depth)
        if rows.isEmpty {
            return PdfCellLine(atoms: nil, width: 0, height: 0, draw: { _, _ in })
        }

        let height = rows.reduce(0) { $0 + $1.naturalHeight } + Self.tableBottomBand(rows)
        if height > maxHeight { return nil }

        let tableWidth = rows.map { $0.cells.reduce(0) { $0 + $1.width } }.max()!
        let indent = table.leftIndent?.points ?? 0
        return PdfCellLine(atoms: nil, width: tableWidth, height: height, draw: { [weak self] left, top in
            guard let self else { return }
            let x = left + indent
            var y = top
            for row in rows {
                let from = [Int](repeating: 0, count: row.cells.count)
                let to = row.cells.map(\.lines.count)
                try self.drawRowSlice(row, x, y, row.naturalHeight, from, to, atPageTop: false, tagged: false, borderBand: row.borderTop)
                y -= row.naturalHeight
            }
        }, notes: rows.flatMap(\.cells).flatMap(\.lines).flatMap(\.cellNotes))
    }

    /// Renders one row; it is split across pages between cell lines.
    func renderTableRow(_ row: PdfRowLayout, _ header: [PdfRowLayout]?,
                        topRadius: Double = 0, bottomRadius: Double = 0) throws {
        var offsets = [Int](repeating: 0, count: row.cells.count)
        var first = true
        var freshPage = false
        var reservedNoteHeight = 0.0
        let role = row.isHeader ? "TH" : "TD"
        page.beginContainer("TR")
        defer { page.endContainer() }

        while true {
            let rowBand = first ? row.borderTop : 0
            let room = page.cursor - page.bottom - reservedNoteHeight - rowBand
            var targets = [Int](repeating: 0, count: row.cells.count)
            var consumed = 0.0
            var sliceHeight: Double

            if first, row.exactHeight > 0 {
                // A row with a fixed height is not split; its content is clipped to the height.
                for index in 0..<row.cells.count { targets[index] = row.cells[index].lines.count }
                sliceHeight = row.exactHeight
            } else {
                var blocked = false
                for index in 0..<row.cells.count {
                    let cell = row.cells[index]
                    if cell.spanned {
                        targets[index] = cell.lines.count
                        continue
                    }
                    let available = room - 2 * cell.padY
                    var height = 0.0
                    var target = offsets[index]
                    while target < cell.lines.count, height + row.heightOf(cell.lines[target]) <= available + 1e-6 {
                        height += row.heightOf(cell.lines[target])
                        target += 1
                    }
                    // Widow and orphan control, as in the text: a paragraph split here keeps two lines on each page, a
                    // short one moves on whole (and the row with it, if nothing else of it stays).
                    if target < cell.lines.count, target > offsets[index], !freshPage, !page.isAtPageTop,
                       let kept = cell.lines[target].keptParagraph, kept.start < target {
                        let start = max(kept.start, offsets[index])
                        let fit = target - start
                        let remaining = kept.end - start
                        var split = remaining - fit < 2 ? remaining - 2 : fit
                        if start == kept.start, split < 2 { split = 0 }
                        if split > 0 || start == kept.start {
                            let newTarget = start + max(0, split)
                            for moved in newTarget..<target { height -= row.heightOf(cell.lines[moved]) }
                            target = newTarget
                        }
                    }
                    if target == offsets[index], target < cell.lines.count {
                        if freshPage || page.isAtPageTop {
                            height = row.heightOf(cell.lines[target])
                            target += 1
                        } else {
                            blocked = true
                        }
                    }
                    targets[index] = target
                    if height > 0 { consumed = max(consumed, height + 2 * cell.padY) }
                }

                // The start of a row stays together: if a cell cannot place its first line, the
                // whole row moves to the next page.
                if blocked, first || targets == offsets {
                    try newTablePage(header)
                    freshPage = true
                    reservedNoteHeight = 0
                    continue
                }

                if consumed == 0 { consumed = row.lineHeight + 2 * row.padY }
                consumed += rowBand
                sliceHeight = first ? max(consumed, row.minHeight + row.borderTop) : consumed
            }

            // A required height counts when the row is placed; only an empty page can cut it down. As in Word, a row
            // that ends here also needs room for its bottom border, which is drawn below it.
            let pageRoom = page.cursor - page.bottom
            let endsHere = row.exactHeight > 0 || row.cells.indices.allSatisfy { targets[$0] >= row.cells[$0].lines.count }
            let bottomBorder = endsHere
                ? row.cells.filter { !$0.merged }.map { Self.borderWidth($0, row.border, top: false) }.max() ?? 0 : 0
            if first && sliceHeight + bottomBorder > pageRoom + 1e-6 {
                if !freshPage && !page.isAtPageTop {
                    try newTablePage(header)
                    freshPage = true
                    reservedNoteHeight = 0
                    continue
                }
                if row.exactHeight > pageRoom {
                    try handler.report("PDF: a table row with an exact height taller than the page is cut off at the page end.")
                }
                sliceHeight = max(consumed, min(sliceHeight, pageRoom))
            }
            let notes = row.cells.indices.flatMap { index in
                row.cells[index].lines[offsets[index]..<targets[index]].flatMap(\.cellNotes)
            }
            let noteHeight = notes.reduce(0) { $0 + page.heightOfFootnote($1.number, $1.text, notes.count) }
            if noteHeight > 0 && page.hasPendingFootnotes {
                try newTablePage(header)
                freshPage = true
                reservedNoteHeight = 0
                continue
            }
            if reservedNoteHeight == 0 && noteHeight > 0 && sliceHeight + noteHeight > page.cursor - page.bottom {
                if !freshPage && !page.isAtPageTop {
                    try newTablePage(header)
                    freshPage = true
                } else {
                    reservedNoteHeight = noteHeight
                }
                continue
            }
            for note in notes {
                page.addFootnote(note.number, note.text, notes.count, noteBookmarks[note.number] ?? [])
            }

            let done = row.exactHeight > 0 || row.cells.indices.allSatisfy { targets[$0] >= row.cells[$0].lines.count }
            try drawRowSlice(
                row, page.left + tableIndent, page.cursor, sliceHeight, offsets, targets, atPageTop: page.isAtPageTop,
                tagged: true, role: role, topRadius: first ? topRadius : 0, bottomRadius: done ? bottomRadius : 0, borderBand: rowBand)
            page.advance(sliceHeight)
            offsets = targets
            first = false
            reservedNoteHeight = 0

            if done { break }
            try newTablePage(header)
            freshPage = true
        }
    }

    /// Starts a new page within a table and repeats the header rows on it.
    /// Sets `ClosingParagraph`: it needs its room as Word's paragraph does, so a table that fills the page to its end
    /// leaves it on the next page (in Word an empty last page).
    func renderClosingParagraph() throws {
        try page.ensureSpace(ClosingParagraph.height)
        page.advance(ClosingParagraph.height)
    }

    func newTablePage(_ header: [PdfRowLayout]?) throws {
        try page.newPage()
        guard let header else { return }
        page.beginArtifact()
        repeatingTableHeader = true
        defer { repeatingTableHeader = false }
        for row in header {
            let from = [Int](repeating: 0, count: row.cells.count)
            let to = row.cells.map(\.lines.count)
            try drawRowSlice(
                row, page.left + tableIndent, page.cursor, row.naturalHeight, from, to, atPageTop: page.isAtPageTop,
                tagged: false, borderBand: row.borderTop)
            page.advance(row.naturalHeight)
        }
        page.endArtifact()
    }

    /// Draws the backgrounds, borders and the lines [from, to) of every cell.
    func drawRowSlice(
        _ row: PdfRowLayout, _ left: Double, _ top: Double, _ sliceHeight: Double,
        _ from: [Int], _ to: [Int], atPageTop: Bool, tagged: Bool, role: String = "TD",
        topRadius: Double = 0, bottomRadius: Double = 0, borderBand: Double = 0
    ) throws {
        // The border band lies above the text; the cell outline runs through the middle of it, and the
        // bottom edge through the middle of the band below (the next row's, or the table's bottom border).
        let outlineTop = top - borderBand / 2
        var cellX = left
        for (index, cell) in row.cells.enumerated() {
            let limit = max(0, min(cell.width, sliceHeight) / 2)
            let radii = (index == 0 ? min(limit, topRadius) : 0,
                         index == row.cells.count - 1 ? min(limit, topRadius) : 0,
                         index == row.cells.count - 1 ? min(limit, bottomRadius) : 0,
                         index == 0 ? min(limit, bottomRadius) : 0)
            if let background = cell.background {
                page.fillRoundedRectangle(cellX, outlineTop - sliceHeight, cell.width, sliceHeight, radii, background)
            }
            drawCellBorders(cell, row.border, cellX, outlineTop - sliceHeight, cell.width, sliceHeight, atPageTop, radii)
            cellX += cell.width
        }

        var needed = 0.0
        for index in 0..<row.cells.count where !row.cells[index].spanned {
            let slice = row.cells[index].lines[from[index]..<to[index]]
            needed = max(needed, borderBand + slice.reduce(0) { $0 + row.heightOf($1) } + 2 * row.cells[index].padY)
        }

        let rowWidth = row.cells.reduce(0) { $0 + $1.width }
        let clip = row.exactHeight > 0 && sliceHeight < needed
        if clip { page.beginClip(left, top - sliceHeight, rowWidth, sliceHeight) }

        cellX = left
        for index in 0..<row.cells.count {
            let cell = row.cells[index]
            if tagged {
                page.beginContainer(role)
                page.beginStructure("P", nil)
            }

            let contentHeight = cell.lines.isEmpty
                ? row.lineHeight : cell.lines.reduce(0) { $0 + row.heightOf($1) }
            let slack = max(0, (cell.spanned ? max(sliceHeight, row.keepHeight) : sliceHeight) - borderBand - 2 * cell.padY - contentHeight)
            let verticalOffset: Double
            switch cell.cell.verticalAlignment {
            case .center: verticalOffset = slack / 2
            case .bottom: verticalOffset = slack
            default: verticalOffset = 0
            }

            var y = top - borderBand - cell.padY - verticalOffset
            let innerWidth = cell.width - 2 * cell.padX
            for lineIndex in from[index]..<to[index] {
                // Lines below a band's clip are not drawn: they would be written on every page for nothing.
                if y < page.bandBottom { break }
                let line = cell.lines[lineIndex]
                if !repeatingTableHeader, !band, let heading = line.heading {
                    recordHeading(heading.index, heading.level, heading.title, y)
                    if tocPages != nil || collectedPages != nil {
                        outline.addBookmark(tocAnchor(heading.index), page.currentPageObject, y)
                    }
                }
                if let atoms = line.atoms {
                    let alignment = atoms.first?.alignment ?? .left
                    let width = lineWidth(atoms)
                    let lineAvailable = line.available ?? innerWidth
                    let lineX = cellX + cell.padX + line.indent + max(0, Self.alignmentOffset(alignment, lineAvailable, width))
                    var justifyExtra = 0.0
                    if alignment == .justify, !line.lastOfParagraph {
                        justifyExtra = justification(atoms, lineX, lineX + lineAvailable, line.tabStops, cellX + cell.padX)
                    }
                    let cellMirror: Double? = atoms.first?.rightToLeft == true
                        ? 2 * (cellX + cell.padX) + innerWidth : nil
                    try writeAtoms(atoms, lineX, y - line.before - (line.spacing.flatMap(Self.exactLineAscent) ?? row.ascentOf(line) + Self.atLeastExtra(line.spacing, row.textHeightOf(line))) - row.imageRise(line), justifyExtra, line.tabStops,
                                   mirrorAxis: cellMirror, tabOrigin: cellX + cell.padX)
                    y -= row.heightOf(line)
                } else {
                    let boxX = cellX + cell.padX + max(0, Self.alignmentOffset(cell.cell.alignment, innerWidth, line.width))
                    if tagged && line.figure {
                        page.endStructure()
                        page.beginStructure("Figure", line.altText)
                        try line.draw?(boxX, y)
                        page.endStructure()
                        page.beginStructure("P", nil)
                    } else {
                        try line.draw?(boxX, y)
                    }
                    y -= line.height
                }
            }

            if tagged {
                page.endStructure()
                page.endContainer()
            }
            cellX += cell.width
        }

        if clip { page.endClip() }
    }

    /// Draws the cell borders; a plain cell uses one rectangle.
    func drawCellBorders(
        _ cell: PdfCellLayout, _ tableBorder: ParagraphBorder?, _ x: Double, _ y: Double,
        _ width: Double, _ height: Double, _ atPageTop: Bool,
        _ radii: (Double, Double, Double, Double)
    ) {
        let borders = cell.cell.borders
        if borders == nil, tableBorder == nil, cell.area?.border == nil, !cell.merged, !cell.continuation,
           radii.0 == 0, radii.1 == 0, radii.2 == 0, radii.3 == 0 {
            page.strokeRectangle(x, y, width, height, Typography.tableBorderWidth.points, .black)
            return
        }

        let top = borders?.top ?? cell.area?.border ?? tableBorder ?? Self.defaultTableBorder
        let bottom = borders?.bottom ?? cell.area?.border ?? tableBorder ?? Self.defaultTableBorder
        let left = borders?.left ?? cell.area?.border ?? tableBorder ?? Self.defaultTableBorder
        let right = borders?.right ?? cell.area?.border ?? tableBorder ?? Self.defaultTableBorder

        if !cell.continuation || atPageTop {
            drawCellBorderSide(top, x + radii.0, y + height, x + width - radii.1, y + height)
        }
        if !cell.merged, (!cell.continuation || cell.lastContinuation) {
            drawCellBorderSide(bottom, x + radii.3, y, x + width - radii.2, y)
        }
        if !cell.continuation || cell.atSpanStart {
            drawCellBorderSide(left, x, y + height - radii.0, x, y + radii.3)
        }
        if !cell.continuation || cell.atSpanEnd {
            drawCellBorderSide(right, x + width, y + height - radii.1, x + width, y + radii.2)
        }
        for (border, cx, cy, radius, sx, sy) in [
            (top, x + radii.0, y + height, radii.0, -1.0, -1.0),
            (top, x + width - radii.1, y + height, radii.1, 1.0, -1.0),
            (bottom, x + width - radii.2, y, radii.2, 1.0, 1.0),
            (bottom, x + radii.3, y, radii.3, -1.0, 1.0)
        ] {
            guard border.style != .none, radius > 0 else { continue }
            let k = radius * 0.5522847498307933
            page.strokeCurve(cx, cy + sy * radius, cx, cy + sy * (radius - k),
                             cx + sx * (radius - k), cy, cx + sx * radius, cy, border)
        }
    }

    func drawCellBorderSide(
        _ border: ParagraphBorder?, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double
    ) {
        guard let border, border.style != .none else { return }
        guard abs(x2 - x1) >= 1e-6 || abs(y2 - y1) >= 1e-6 else { return }
        let style: TextUnderlineStyle
        switch border.style {
        case .dotted: style = .dotted
        case .dashed: style = .dashed
        default: style = .single
        }
        page.drawLine(x1, y1, x2, y2, border.color, border.width.points, style)
        if border.style == .double {
            let dx = x2 - x1, dy = y2 - y1
            let length = hypot(dx, dy)
            let offset = border.width.points * 2.5
            let nx = -dy / length * offset, ny = dx / length * offset
            page.drawLine(x1 + nx, y1 + ny, x2 + nx, y2 + ny, border.color, border.width.points, .single)
        }
    }

    /// The column widths of an AutoFit table from its cells' text: the longest word and the unbroken text of every
    /// cell that spans one column, plus the cell padding (`TableLayout.autoFitWidths`).
    func autoFitColumns(_ table: TableBlock, _ columns: Int, _ availableWidth: Double) throws -> [Double] {
        let (minimum, maximum) = try columnContentWidths(table, columns, withMaximum: true)
        let target = availableWidth * (table.widthPercent ?? 100) / 100
        return TableLayout.autoFitWidths(minimum, maximum, available: target, fill: table.widthPercent != nil)
    }

    /// Per column, the longest word and (with `withMaximum`) the unbroken text of its single-column cells, each plus
    /// the padding.
    func columnContentWidths(_ table: TableBlock, _ columns: Int, withMaximum: Bool) throws -> (minimum: [Double], maximum: [Double]) {
        var minimum = [Double](repeating: 0, count: columns)
        var maximum = [Double](repeating: 0, count: columns)
        var covered = [Int](repeating: 0, count: columns)
        var spanned: [(column: Int, span: Int, maximum: Double)] = []
        for row in table.rows {
            var column = 0
            for cell in row.cells {
                while column < columns && covered[column] > 0 {
                    covered[column] -= 1
                    column += 1
                }
                if column >= columns { break }
                let span = min(max(cell.columnSpan, 1), columns - column)
                if cell.rowSpan > 1 {
                    for offset in 0..<span { covered[column + offset] = cell.rowSpan - 1 }
                }
                if span > 1 && !withMaximum {
                    column += span
                    continue
                }
                // shortcut: images and nested tables do not size the columns; measure them when a table needs it.
                let padding = 2 * TableLayout.cellPadding(table, cell).horizontal.points
                let atoms = try extractAtoms(cell.blocks.filter { $0 is Paragraph || $0 is Heading }, cell).filter { !$0.isMark }
                let longestWord = atoms.filter { !$0.isTab && !$0.isHardBreak }.flatMap(splitAtSpaces).map(measureAtom).max() ?? 0
                let longestLine = withMaximum ? wrapAtoms(atoms, .greatestFiniteMagnitude, nil).map(lineWidth).max() ?? 0 : 0
                // 0.01 pt of slack: a column exactly as wide as its longest word lost it to rounding and split it ("Pos" | ".").
                let cellMaximum = max(longestWord, longestLine) + padding + 0.01
                if span == 1 {
                    minimum[column] = max(minimum[column], longestWord + padding + 0.01)
                    maximum[column] = max(maximum[column], cellMaximum)
                } else {
                    spanned.append((column, span, cellMaximum))
                }
                column += span
            }
            while column < columns {
                if covered[column] > 0 { covered[column] -= 1 }
                column += 1
            }
        }
        // What a cell over several columns would like beyond them (its unbroken text) is shared by those columns, after the
        // single-column cells (narrow spans first, so a wide one sees the columns they widened).
        // shortcut: its longest word does not widen the minimums, so a word longer than the columns breaks inside (as
        // before); a long unbroken value would otherwise squeeze every other column to a letter. Share the minimum too
        // with a cap at the table's width when a table needs it.
        for cell in spanned.enumerated().sorted(by: { ($0.element.span, $0.offset) < ($1.element.span, $1.offset) }).map(\.element) {
            Self.widen(&maximum, cell.column, cell.span, cell.maximum)
        }
        return (minimum, maximum)
    }

    /// Widens the columns `first` to first + span − 1 to `needed` together, in proportion to their widths (evenly when they have none).
    static func widen(_ widths: inout [Double], _ first: Int, _ span: Int, _ needed: Double) {
        let have = widths[first..<(first + span)].reduce(0, +)
        if needed <= have { return }
        for column in first..<(first + span) {
            widths[column] += (needed - have) * (have > 0 ? widths[column] / have : 1.0 / Double(span))
        }
    }

    func extractAtoms(_ blocks: [Block], _ cell: TableCell, _ area: TableStyleArea? = nil) throws -> [TextAtom] {
        var atoms: [TextAtom] = []
        var firstBlock = true
        for block in blocks {
            let inlines: [Inline]
            let headingSizeValue: Double?
            let blockStyle: ParagraphStyle
            if let heading = block as? Heading {
                inlines = heading.inlines
                headingSizeValue = Typography.headingSize(heading.level).points
                blockStyle = heading.style
            } else if let paragraph = block as? Paragraph {
                inlines = paragraph.inlines
                headingSizeValue = nil
                blockStyle = styleOf(paragraph)
            } else {
                continue
            }

            if !firstBlock {
                atoms.append(TextAtom(
                    text: "", font: page.fontCatalog.getFont(nil, false, false),
                    fontSize: defaults.fontSize.points, color: defaults.textColor, isHardBreak: true))
            }

            let cellStyle = TableLayout.cellParagraphStyle(blockStyle, cell: cell)
            let formatted = try inlines.map { inline -> Inline in
                guard let area, let run = inline as? TextRun else { return inline }
                return try TextRun(text: run.text, bold: run.bold ?? (area.bold == true ? true : nil),
                    italic: run.italic ?? (area.italic == true ? true : nil), underline: run.underline,
                    underlineStyle: run.underlineStyle, underlineColor: run.underlineColor,
                    strikethrough: run.strikethrough, baseline: run.baseline, allCaps: run.allCaps,
                    smallCaps: run.smallCaps, effects: run.effects, background: run.background, highlight: run.highlight,
                    kerning: run.kerning, characterSpacing: run.characterSpacing,
                    horizontalScaling: run.horizontalScaling, position: run.position, fontFamily: run.fontFamily,
                    eastAsianFontFamily: run.eastAsianFontFamily, fontSize: run.fontSize, hidden: run.hidden, border: run.border,
                    color: run.color ?? area.textColor, characterStyleName: run.characterStyleName)
            }
            for var atom in try buildAtoms(formatted, headingSizeValue, cellStyle) {
                atom.alignment = cellStyle.alignment ?? .left
                atom.rightToLeft = cellStyle.rightToLeft == true
                atoms.append(atom)
            }
            firstBlock = false
        }
        return atoms
    }

    /// Lists in a table cell become paragraphs with a hanging indent, laid out as `renderList` lays out a list in the
    /// body: the text at the level's indent and the item's own (`ListIndents`), the marker at its first-line indent,
    /// the label with the numbers of the levels above (counted through the cell), the level's suffix (a tab to the
    /// text, a space or nothing) and the mark's bold; an item that only holds nested lists has no marker of its own.
    /// Further paragraphs of an item line up with its text.
    func flattenCellLists(_ blocks: [Block], parentLevel: Int) throws -> [Block] {
        var counters: [String: Int] = [:]
        return try flattenCellLists(blocks, parentLevel, parentIndent: 0, &counters)
    }

    private func flattenCellLists(
        _ blocks: [Block], _ parentLevel: Int, parentIndent: Double, _ counters: inout [String: Int]
    ) throws -> [Block] {
        func hanging(_ paragraph: Paragraph, _ marker: TextRun, _ firstLine: Double) throws -> Paragraph {
            let style = styleOf(paragraph)
            let stop = try TabStop(position: style.leftIndent ?? .zero)
            let hang = try Length(points: firstLine)
            return Paragraph(inlines: [marker] + paragraph.inlines, style: style.copy {
                $0.firstLineIndent = hang
                $0.tabStops = [stop] + (style.tabStops ?? [])
            })
        }

        var result: [Block] = []
        for block in blocks {
            guard let list = block as? ListBlock else {
                // Further content of a list item is indented to the item's text.
                if parentLevel > 0, let paragraph = block as? Paragraph {
                    let style = styleOf(paragraph)
                    result.append(Paragraph(inlines: paragraph.inlines, style: style.with(leftIndent:
                        try Length(points: (style.leftIndent?.points ?? 0) + parentIndent))))
                } else {
                    result.append(block)
                }
                continue
            }
            // The level follows the actual nesting; NestingLevel can increase it (as in renderList).
            let level = max(list.nestingLevel, parentLevel + 1)
            let spec = try numbering.level(list, level)
            let definition = try numbering.definition(list)
            let levelIndex = min(max(level, 1), NumberingDefinition.maxLevels) - 1
            let contentIndent = ListIndents.left(spec, levelIndex)
            func counter(_ level: Int) -> String { "\(level)\u{0}\(list.numberingName)" }
            var number = counters[counter(level)] ?? spec.start - 1
            for item in list.items {
                if !item.blocks.isEmpty, item.blocks.allSatisfy({ $0 is ListBlock }) {
                    result.append(contentsOf: try flattenCellLists(item.blocks, level, parentIndent: contentIndent, &counters))
                    continue
                }

                number += 1
                for deeper in stride(from: level + 1, through: NumberingDefinition.maxLevels, by: 1) {
                    counters[counter(deeper)] = nil
                }
                if spec.kind == .number { counters[counter(level)] = number }

                let current = number, above = counters
                let firstStyle = (item.blocks.first as? Paragraph).map(styleOf) ?? ParagraphStyle.default
                let label = spec.kind == .number
                    ? ListNumbers.label(definition, levelIndex) { at in
                        at == levelIndex ? current : above[counter(at + 1)] ?? definition.levels[at].start
                    }
                    : spec.label == nil ? bullet(level) : bulletOf(spec, level)
                let suffix: String
                switch spec.suffix {
                case .tab: suffix = "\t"
                case .space: suffix = " "
                default: suffix = ""
                }
                let marker = try TextRun(
                    text: label + suffix,
                    bold: spec.numberBold || (firstStyle.markBold ?? firstStyle.bold) == true ? true : nil,
                    color: spec.numberColor)

                // The marker goes onto the item's first paragraph; an item starting with something
                // else (a nested list, an image) gets the marker on a line of its own.
                var inner = try flattenCellLists(item.blocks, level, parentIndent: contentIndent, &counters)
                if item.blocks.first is Paragraph, let first = inner.first as? Paragraph {
                    inner[0] = try hanging(first, marker, ListIndents.itemFirstLine(spec, firstStyle))
                } else {
                    let itemStyle = try ParagraphStyle(leftIndent: Length(points: contentIndent))
                    inner.insert(try hanging(Paragraph(inlines: [], style: itemStyle), marker, ListIndents.firstLine(spec)), at: 0)
                }
                result.append(contentsOf: inner)
            }

            // A later list of the same definition in the cell continues the count.
            if spec.kind == .number { counters[counter(level)] = number }
        }
        return result
    }
}

import Foundation
import RegletCore

/// Shapes and text boxes in the PDF (ADR-0022), inline in the text flow or placed like a floating
/// image. The text of a text box is laid out like a table cell of the box's size and clipped to it.
extension PdfBlockRenderer {
    /// A diagram (ADR-0030) or a positioned area (ADR-0048) in the text flow: its shapes at their positions in a
    /// reserved area, scaled down to fit the page, text included. A diagram is a figure followed by a small space; an
    /// area takes exactly its height.
    func renderShapeGroup(_ group: ShapeGroup) throws {
        if group.wrap != .none {
            try renderFloatingShape(
                wrap: group.wrap, placement: group.placement, altText: group.altText,
                nominalWidth: group.width.points, nominalHeight: group.height.points, group.isFigure ? "Figure" : "Div") { width, height, x, y in
                try self.drawShapeGroup(group, min(1, width / group.width.points), x, y + height)
            }
            return
        }

        let spacing = group.isFigure ? min(6, page.height / 10) : 0
        let scale = min(1, min(max(1, page.width) / group.width.points,
                               max(1, page.height - spacing) / group.height.points))
        let height = group.height.points * scale
        try page.ensureSpace(height + spacing)
        let left = page.left
        let top = page.cursor
        page.beginStructure(group.isFigure ? "Figure" : "Div", group.altText)
        try drawShapeGroup(group, scale, left, top)
        page.endStructure()
        page.advance(height + spacing)
    }

    /// The shapes of a diagram or area at their positions below the top-left corner, scaled (text included).
    func drawShapeGroup(_ group: ShapeGroup, _ scale: Double, _ left: Double, _ top: Double) throws {
        let inset = group.isFigure ? 4 * scale : 0
        for placed in try DiagramLayout.scale(group.shapes, scale) {
            let width = placed.shape.width.points
            let shapeHeight = placed.shape.height.points
            let x = left + placed.x.points
            let y = top - placed.y.points - shapeHeight
            page.drawShape(placed.shape, width, shapeHeight, x, y)
            if let content = placed.shape.content {
                try drawTextBoxContent(content, width, shapeHeight, x, y, padding: inset)
            }
        }
    }

    func reportMissingMathGlyphs(_ box: MathBox) throws {
        for case let .glyphs(text, italic, _, _, _) in box.items where !page.canEncodeMath(text, italic: italic) {
            try handler.report("PDF: the equation text '\(text)' has characters the document font does not have; embed a font that has them (PdfWriteOptions.Fonts).")
        }
    }

    /// A display equation (ADR-0031): laid out with the document font, scaled down to fit, aligned (centred by default).
    func renderEquation(_ equation: Equation) throws {
        let spacing = min(6, page.height / 10)
        let box = page.mathLayout().layout(equation.root, defaults.fontSize.points)
        let available = max(1, page.width)
        let scale = min(1, min(available / max(1, box.width), max(1, page.height - spacing) / max(1, box.height)))
        let width = box.width * scale
        let offset: Double
        switch equation.alignment {
        case .left?: offset = 0
        case .right?: offset = available - width
        default: offset = (available - width) / 2
        }
        try reportMissingMathGlyphs(box)
        try page.ensureSpace(box.height * scale + spacing)
        page.beginStructure("Formula", equation.altText)
        page.drawMath(box, page.left + offset, page.cursor - box.ascent * scale, scale)
        page.endStructure()
        page.advance(box.height * scale + spacing)
    }

    func renderShape(_ shape: DrawingShape) throws {
        let tag = shape.kind == .textBox ? "Div" : "Figure"
        let draw: (Double, Double, Double, Double) throws -> Void = { width, height, x, y in
            if shape.rotation != 0 {
                self.page.beginRotation(x + width / 2, y + height / 2, shape.rotation)
            }
            self.page.drawShape(shape, width, height, x, y)
            if let content = shape.content {
                try self.drawTextBoxContent(content, width, height, x, y)
            }
            if shape.rotation != 0 {
                self.page.endRotation()
            }
        }

        if shape.wrap != .none {
            try renderFloatingShape(
                wrap: shape.wrap, placement: FloatPlacement(shape), altText: shape.altText,
                nominalWidth: shape.width.points, nominalHeight: max(shape.height.points, 1), tag, draw)
            return
        }

        let spacing = min(6, page.height / 10)
        let scale = min(1, min(max(1, page.width) / max(1, shape.width.points),
                               max(1, page.height - spacing) / max(1, shape.height.points)))
        let boxWidth = shape.width.points * scale
        let boxHeight = shape.height.points * scale
        try page.ensureSpace(boxHeight + spacing)
        let y = page.cursor - boxHeight
        page.beginStructure(tag, shape.altText)
        try draw(boxWidth, boxHeight, page.left, y)
        page.endStructure()
        page.advance(boxHeight + spacing)
    }

    private func renderFloatingShape(
        wrap: ImageWrap, placement: FloatPlacement, altText: String?, nominalWidth: Double, nominalHeight: Double,
        _ tag: String, _ draw: @escaping (Double, Double, Double, Double) throws -> Void
    ) throws {
        let spacing = 6.0
        let scale = min(1, min(page.width / nominalWidth, max(1, page.height - spacing) / nominalHeight))
        let width = nominalWidth * scale
        let height = nominalHeight * scale
        let (x, top) = try floatingPosition(placement, width, height)
        let leftSide = x - page.left <= page.left + page.width - x - width
        let y = top - height

        let page = self.page
        let drawing = {
            page.beginStructure(tag, altText)
            try draw(width, height, x, y)
            page.endStructure()
        }
        if wrap == .inFront {
            page.drawDeferred { try? drawing() }
        } else {
            try drawing()
        }
        switch wrap {
        case .square, .through:
            floatZones.append(FloatZone(
                left: x, right: x + width, top: top, bottom: y, leftSide: leftSide,
                pageNumber: page.currentPageNumber, contour: nil))
        // A page-relative object moves the text only when it covers the cursor.
        case .topAndBottom where !placement.isPageRelative || (page.cursor <= top && page.cursor > y):
            page.advance(max(0, page.cursor - y))
        default:
            break
        }
    }

    /// Lays out the blocks of a text box as a one-cell table of the box's width and draws it with the
    /// frame's top left corner at x/y + height. Headings keep their look but are not part of the
    /// outline or the table of contents.
    private func drawTextBoxContent(
        _ content: [Block], _ width: Double, _ height: Double, _ x: Double, _ y: Double, padding: Double = 4
    ) throws {
        let cell = try TableCell(blocks: content, padding: try Length(points: padding))
        let row = try TableRow(
            cells: [cell], height: try Length(points: max(1, height)), heightRule: .exactly)
        let table = try TableBlock(rows: [row], columnWidths: [try Length(points: width)], border: ParagraphBorder(style: .none))
        let savedHeadingIndex = headingIndex
        var rows = try layoutTable(table, width, depth: 0)
        headingIndex = savedHeadingIndex
        guard !rows.isEmpty, !rows[0].cells.isEmpty else { return }
        for index in rows[0].cells[0].lines.indices {
            rows[0].cells[0].lines[index].heading = nil
        }

        page.beginContainer("Div")
        page.beginClip(x, y, width, height)
        try drawRowSlice(
            rows[0], x, y + height, height, [0], [rows[0].cells[0].lines.count],
            atPageTop: false, tagged: true, role: "Div")
        page.endClip()
        page.endContainer()
    }
}

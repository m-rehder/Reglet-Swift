import Foundation
import RegletCore

/// Shapes and text boxes in ODT (ADR-0022): the graphic styles (one per distinct look, named from
/// the look itself so content.xml and styles.xml agree), the dash definitions and the geometry
/// attributes of the draw elements.
enum OdtShapes {
    private static let dashName = "PDDash"
    private static let dotName = "PDDot"

    /// All shapes of the document (body and bands, also in lists, tables and other text boxes).
    static func enumerate(_ document: PortableDocument) -> [(shape: DrawingShape, centered: Bool)] {
        var shapes: [(shape: DrawingShape, centered: Bool)] = []
        for section in document.sections {
            let bands = [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap { $0?.blocks }
            for blocks in [section.blocks] + bands {
                collect(blocks, &shapes)
            }
        }
        return shapes
    }

    private static func collect(_ blocks: [Block], _ shapes: inout [(shape: DrawingShape, centered: Bool)]) {
        for block in blocks {
            switch block {
            case let shape as DrawingShape:
                shapes.append((shape, false))
            case let diagram as ShapeGroup:
                // The text of a diagram node is centred vertically (LibreOffice ignores the space above it); the
                // text of a positioned area starts at the top of its box.
                shapes.append(contentsOf: OdtDiagrams.shapes(diagram).map {
                    ($0.shape, diagram.isFigure && $0.shape.kind == .textBox)
                })
            case let list as ListBlock:
                for item in list.items { collect(item.blocks, &shapes) }
            case let table as TableBlock:
                for row in table.rows { for cell in row.cells { collect(cell.blocks, &shapes) } }
            default:
                break
            }
        }
    }

    private static func wrapIndex(_ wrap: ImageWrap) -> Int {
        switch wrap {
        case .none: return 0
        case .square: return 1
        case .topAndBottom: return 2
        case .through: return 3
        case .behind: return 4
        case .inFront: return 5
        }
    }

    private static func hex(_ color: Color) -> String { String(color.description.dropFirst()) }

    /// The graphic style name of a shape; it encodes everything the style contains.
    static func styleName(_ shape: DrawingShape, centered: Bool = false) -> String {
        let fill = shape.fill.map(hex) ?? "N"
        let outline = shape.outline.map { hex($0) + String(Int32(saturating: (shape.outlineWidth.points * 10).rounded(.toNearestOrEven))) } ?? "N"
        let dash: String
        switch shape.dash {
        case .dash: dash = "D"
        case .dot: dash = "T"
        case .solid: dash = "S"
        }
        let kind = shape.kind == .textBox ? "B" : "G"
        // Arrowheads only add to the name, so a shape without them keeps the name it always had.
        var arrows = hasArrows(shape) ? "_A\(shape.startArrow.rawValue)\(shape.endArrow.rawValue)" : ""
        // Sizes only add to the name too; ODT writes the width of a marker, the length follows it.
        if hasArrows(shape), shape.startArrowWidth != .medium || shape.endArrowWidth != .medium {
            arrows += "_W\(shape.startArrowWidth.rawValue)\(shape.endArrowWidth.rawValue)"
        }
        var label = ""
        if hasLabelPlacement(shape) {
            let across = [HorizontalFloatAlignment.left, .center, .right].firstIndex(of: shape.labelHorizontalAlignment) ?? 1
            let down = [VerticalFloatAlignment.top, .center, .bottom].firstIndex(of: shape.labelVerticalAlignment) ?? 1
            let dx = Int((shape.labelOffsetX.points * 100).rounded(.toNearestOrEven))
            let dy = Int((shape.labelOffsetY.points * 100).rounded(.toNearestOrEven))
            label = "_L\(across)\(down)_\(dx)_\(dy)"
        }
        // Insets only add to the name, in hundredths of a point (top, right, bottom, left).
        var insets = ""
        if shape.kind == .textBox, let i = shape.textInsets {
            func h(_ length: Length) -> Int { Int((length.points * 100).rounded(.toNearestOrEven)) }
            insets = "_I\(h(i.top))_\(h(i.right))_\(h(i.bottom))_\(h(i.left))"
        }
        let grows = shape.kind == .textBox && shape.growsWithText ? "_G" : ""
        let frame = isTextFrame(shape) ? "_F" : ""
        return "PDShape_\(kind)_\(fill)_\(outline)_\(dash)_\(wrapName(shape.wrap, FloatPlacement(shape)))" + arrows + label + insets + grows + frame + (centered ? "_M" : "")
    }

    /// A text box holding a table or a list is a Writer text frame (its style has the parent "Frame"): LibreOffice reads any
    /// other frame as a drawing shape with text, which drops a table and shows a list without its labels. Its outline is
    /// then the frame's fo:border.
    static func isTextFrame(_ shape: DrawingShape) -> Bool {
        shape.kind == .textBox && (shape.content ?? []).contains { $0 is TableBlock || $0 is ListBlock }
    }

    /// The parent of the text frames' styles (styles.xml), when there is such a frame.
    static func writeFrameStyle(_ writer: XmlWriter, _ document: PortableDocument) {
        guard enumerate(document).contains(where: { isTextFrame($0.shape) }) else { return }
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, "Frame")
        writer.attribute("style", "family", OdtNamespaces.style, "graphic")
        writer.endElement()
    }

    private static func hasLabelPlacement(_ shape: DrawingShape) -> Bool {
        shape.kind != .textBox && shape.content != nil && shape.hasLabelPlacement
    }

    /// The graphic style name of a floating group; it holds only the wrapping and the position.
    static func groupStyleName(_ group: ShapeGroup) -> String { "PDGroup_" + wrapName(group.wrap, group.placement) }

    /// The wrapping and, when it is not the default, what the position counts from and the alignment (as numbers, like .NET).
    private static func wrapName(_ wrap: ImageWrap, _ at: FloatPlacement) -> String {
        let horizontal = [HorizontalAnchor.column, .page, .margin, .character].firstIndex(of: at.horizontalRelativeTo) ?? 0
        let vertical = [VerticalAnchor.paragraph, .page, .margin, .line].firstIndex(of: at.verticalRelativeTo) ?? 0
        let across = at.horizontalAlignment.flatMap { [.left, .center, .right].firstIndex(of: $0) } ?? 9
        let down = at.verticalAlignment.flatMap { [.top, .center, .bottom].firstIndex(of: $0) } ?? 9
        let place = "\(horizontal)\(vertical)\(across)\(down)"
        return wrap == .none || place == "0099" ? String(wrapIndex(wrap)) : "\(wrapIndex(wrap))_\(place)"
    }

    /// Writes one graphic style per distinct look into the automatic styles.
    static func writeStyles(_ writer: XmlWriter, _ document: PortableDocument) {
        var written = Set<String>()
        for (shape, centered) in enumerate(document) {
            let name = styleName(shape, centered: centered)
            guard written.insert(name).inserted else { continue }
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, name)
            writer.attribute("style", "family", OdtNamespaces.style, "graphic")
            if isTextFrame(shape) {
                writer.attribute("style", "parent-style-name", OdtNamespaces.style, "Frame")
            }
            writer.startElement("style", "graphic-properties", OdtNamespaces.style)
            writer.attribute("draw", "fill", OdtNamespaces.draw, shape.fill == nil ? "none" : "solid")
            if let fill = shape.fill {
                writer.attribute("draw", "fill-color", OdtNamespaces.draw, fill.description)
            }
            if let outline = shape.outline {
                writer.attribute("draw", "stroke", OdtNamespaces.draw, shape.dash == .solid ? "solid" : "dash")
                if shape.dash != .solid {
                    writer.attribute("draw", "stroke-dash", OdtNamespaces.draw, shape.dash == .dash ? dashName : dotName)
                }
                writer.attribute("svg", "stroke-color", OdtNamespaces.svg, outline.description)
                writer.attribute("svg", "stroke-width", OdtNamespaces.svg, OdtFormat.centimeters(shape.outlineWidth))
                if hasArrows(shape) {
                    writeArrow(writer, "start", shape.startArrow, shape.startArrowWidth, shape.outlineWidth.points)
                    writeArrow(writer, "end", shape.endArrow, shape.endArrowWidth, shape.outlineWidth.points)
                }
            } else {
                writer.attribute("draw", "stroke", OdtNamespaces.draw, "none")
            }
            writer.attribute("draw", "shadow", OdtNamespaces.draw, "hidden")
            if hasLabelPlacement(shape) {
                // The text area is the box less the padding, so an offset is padding on the aligned side (half on each side when centred).
                let across = shape.labelHorizontalAlignment
                let down = shape.labelVerticalAlignment
                writer.attribute("draw", "textarea-horizontal-align", OdtNamespaces.draw, across == .left ? "left" : across == .right ? "right" : "center")
                writer.attribute("draw", "textarea-vertical-align", OdtNamespaces.draw, down == .top ? "top" : down == .bottom ? "bottom" : "middle")
                let (dx, dy) = (shape.labelOffsetX.points, shape.labelOffsetY.points)
                let (left, right) = across == .left ? (dx, 0.0) : across == .right ? (0.0, -dx) : (dx, -dx)
                let (top, bottom) = down == .top ? (dy, 0.0) : down == .bottom ? (0.0, -dy) : (dy, -dy)
                for (side, value) in [("left", left), ("right", right), ("top", top), ("bottom", bottom)] {
                    writer.attribute("fo", "padding-" + side, OdtNamespaces.fo, OdtFormat.centimeters(value))
                }
            }
            if shape.kind == .textBox {
                writer.attribute("draw", "auto-grow-height", OdtNamespaces.draw, shape.growsWithText ? "true" : "false")
                if let insets = shape.textInsets {
                    for (side, value) in [("left", insets.left), ("right", insets.right), ("top", insets.top), ("bottom", insets.bottom)] {
                        writer.attribute("fo", "padding-" + side, OdtNamespaces.fo, OdtFormat.centimeters(value.points))
                    }
                } else {
                    // Each side on its own: LibreOffice ignores the fo:padding shorthand on a frame it reads as a drawing
                    // shape, and its text then touched the outline.
                    for side in ["left", "right", "top", "bottom"] {
                        writer.attribute("fo", "padding-" + side, OdtNamespaces.fo, "0.14cm")
                    }
                }
                let style = switch shape.dash { case .dash: "dashed"; case .dot: "dotted"; case .solid: "solid" }
                writer.attribute("fo", "border", OdtNamespaces.fo, isTextFrame(shape) && shape.outline != nil
                    ? "\(OdtFormat.centimeters(shape.outlineWidth)) \(style) \(shape.outline!.description)" : "none")
                if centered {
                    writer.attribute("draw", "textarea-vertical-align", OdtNamespaces.draw, "middle")
                }
            }
            writeWrap(writer, shape.wrap, FloatPlacement(shape))
            writer.endElement()
            writer.endElement()
        }

        for section in document.sections {
            let bands = [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap { $0?.blocks }
            let areas: [PositionedArea] = BlockScan.enumerate(bands.flatMap { $0 } + section.blocks)
            for area in areas where area.wrap != .none && written.insert(groupStyleName(area)).inserted {
                writer.startElement("style", "style", OdtNamespaces.style)
                writer.attribute("style", "name", OdtNamespaces.style, groupStyleName(area))
                writer.attribute("style", "family", OdtNamespaces.style, "graphic")
                writer.startElement("style", "graphic-properties", OdtNamespaces.style)
                writeWrap(writer, area.wrap, area.placement)
                writer.endElement()
                writer.endElement()
            }
        }
    }

    private static func writeWrap(_ writer: XmlWriter, _ wrap: ImageWrap, _ placement: FloatPlacement) {
        if wrap != .none {
            // As for images (OF-B06): ODF has no top-and-bottom wrap, so no wrap does that.
            let name: String
            switch wrap {
            case .square: name = "parallel"
            case .through, .behind, .inFront: name = "run-through"
            default: name = "none"
            }
            writer.attribute("style", "wrap", OdtNamespaces.style, name)
            if wrap == .through || wrap == .behind || wrap == .inFront {
                writer.attribute("style", "run-through", OdtNamespaces.style, wrap == .inFront ? "foreground" : "background")
            }
            OdtContentWriter.writeFramePosition(writer, placement)
        }
    }

    /// Whether a shape draws arrowheads: a line or an open path with an outline.
    private static func hasArrows(_ shape: DrawingShape) -> Bool {
        (shape.kind == .line || shape.kind == .freeform) && shape.outline != nil
            && (shape.startArrow != .none || shape.endArrow != .none)
    }

    /// The markers, named as LibreOffice names its own (so it shows them as its arrows), each pointing up with its tip at the
    /// top of the view box.
    private static let markers: [(arrow: ShapeArrow, name: String, viewBox: String, data: String)] = [
        (.triangle, "Arrow", "0 0 20 30", "M10 0l-10 30h20z"),
        (.stealth, "Arrow_20_concave", "0 0 20 30", "M10 0l10 30-10-8-10 8z"),
        (.diamond, "Square_20_45", "0 0 20 20", "M10 0l10 10-10 10-10-10z"),
        (.oval, "Circle", "0 0 20 20", "M10 0c5.5 0 10 4.5 10 10s-4.5 10-10 10-10-4.5-10-10 4.5-10 10-10z"),
        (.open, "Line_20_Arrow", "0 0 20 30", "M10 0l10 28-3 2-7-20-7 20-3-2z"),
    ]

    private static func writeArrow(_ writer: XmlWriter, _ end: String, _ arrow: ShapeArrow, _ size: ShapeArrowSize, _ lineWidth: Double) {
        guard arrow != .none, let marker = markers.first(where: { $0.arrow == arrow }) else { return }
        writer.attribute("draw", "marker-" + end, OdtNamespaces.draw, marker.name)
        // Two, three or five times the line, as Word draws a small, medium or large arrowhead, and a medium one no smaller
        // than LibreOffice's default.
        let factor = arrowFactor(size)
        writer.attribute("draw", "marker-" + end + "-width", OdtNamespaces.draw,
                         OdtFormat.centimeters(max(factor * lineWidth, 0.2 * 72 / 2.54 * factor / 3)))
    }

    private static func arrowFactor(_ size: ShapeArrowSize) -> Double { size == .small ? 2 : size == .large ? 5 : 3 }

    /// The size of an arrowhead from the width of its marker: the nearest of Word's two, three and five times the line, with
    /// the least width the writer gives a medium one. Medium without a width.
    static func arrowSize(markerWidth: Double?, lineWidth: Double) -> ShapeArrowSize {
        guard let markerWidth, markerWidth > 0 else { return .medium }
        let factor = markerWidth / max(lineWidth, 0.2 * 72 / 2.54 / 3)
        return factor < 2.5 ? .small : factor >= 4 ? .large : .medium
    }

    /// The markers the shapes of a document use, in `office:styles`; none when no shape has an arrowhead.
    static func writeMarkerStyles(_ writer: XmlWriter, _ document: PortableDocument) {
        let used = Set(enumerate(document).map(\.0).filter(hasArrows).flatMap { [$0.startArrow, $0.endArrow] })
        for marker in markers where used.contains(marker.arrow) {
            writer.startElement("draw", "marker", OdtNamespaces.draw)
            writer.attribute("draw", "name", OdtNamespaces.draw, marker.name)
            writer.attribute("svg", "viewBox", OdtNamespaces.svg, marker.viewBox)
            writer.attribute("svg", "d", OdtNamespaces.svg, marker.data)
            writer.endElement()
        }
    }

    /// The arrowhead a LibreOffice marker stands for, by its name; an unknown marker is a triangle.
    static func arrow(of marker: String?) -> ShapeArrow {
        guard let marker, !marker.isEmpty else { return .none }
        let name = marker.replacingOccurrences(of: "_20_", with: " ").lowercased()
        if name.contains("circle") || name.contains("oval") { return .oval }
        if name.contains("diamond") || name.contains("square 45") { return .diamond }
        if name.contains("line arrow") || name.contains("open") { return .open }
        if name.contains("concave") || name.contains("stealth") { return .stealth }
        return .triangle
    }

    /// The dash patterns the outline styles refer to (relative lengths), in `office:styles`.
    static func writeDashStyles(_ writer: XmlWriter) {
        for (name, length, distance) in [(dashName, "400%", "300%"), (dotName, "100%", "200%")] {
            writer.startElement("draw", "stroke-dash", OdtNamespaces.draw)
            writer.attribute("draw", "name", OdtNamespaces.draw, name)
            writer.attribute("draw", "style", OdtNamespaces.draw, "rect")
            writer.attribute("draw", "dots1", OdtNamespaces.draw, "1")
            writer.attribute("draw", "dots1-length", OdtNamespaces.draw, length)
            writer.attribute("draw", "distance", OdtNamespaces.draw, distance)
            writer.endElement()
        }
    }

    /// The position attributes of a shape: the offset of an anchored one, and for a rotated one the
    /// transform that turns it clockwise around its center. Lines carry rotated end points instead.
    static func writePlacement(_ writer: XmlWriter, _ shape: DrawingShape, atX: Length? = nil, atY: Length? = nil) {
        // atX/atY place a child of a diagram group (ADR-0030) like an anchored shape.
        let anchored = shape.wrap != .none || atX != nil
        let x = atX?.points ?? (anchored ? shape.offsetX?.points ?? 0 : 0)
        let y = atY?.points ?? (anchored ? shape.offsetY?.points ?? 0 : 0)
        if shape.kind == .line {
            let cx = x + shape.width.points / 2, cy = y + shape.height.points / 2
            let first = rotate(x, y, cx, cy, shape.rotation)
            let second = rotate(x + shape.width.points, y + shape.height.points, cx, cy, shape.rotation)
            writer.attribute("svg", "x1", OdtNamespaces.svg, OdtFormat.centimeters(first.x))
            writer.attribute("svg", "y1", OdtNamespaces.svg, OdtFormat.centimeters(first.y))
            writer.attribute("svg", "x2", OdtNamespaces.svg, OdtFormat.centimeters(second.x))
            writer.attribute("svg", "y2", OdtNamespaces.svg, OdtFormat.centimeters(second.y))
            return
        }

        writer.attribute("svg", "width", OdtNamespaces.svg, OdtFormat.centimeters(shape.width))
        if !(shape.kind == .textBox && shape.growsWithText) {
            // A box that grows with its text states its least height on its text box instead (as LibreOffice does).
            writer.attribute("svg", "height", OdtNamespaces.svg, OdtFormat.centimeters(shape.height))
        }
        if shape.rotation == 0 {
            if anchored {
                writer.attribute("svg", "x", OdtNamespaces.svg, OdtFormat.centimeters(x))
                writer.attribute("svg", "y", OdtNamespaces.svg, OdtFormat.centimeters(y))
            }
            return
        }

        // draw:transform "rotate(a) translate(t)" turns the shape about its own top left corner and
        // then moves it by t (measured with LibreOffice). To turn about the center c the new center
        // t + R(c) has to be the wanted one: t = position + c - R(c).
        let angle = -shape.rotation * Double.pi / 180.0
        let halfWidth = shape.width.points / 2, halfHeight = shape.height.points / 2
        let turned = rotate(halfWidth, halfHeight, 0, 0, shape.rotation)
        writer.attribute(
            "draw", "transform", OdtNamespaces.draw,
            "rotate (\(trimmed(angle, decimals: 5))) translate ("
            + "\(OdtFormat.centimeters(x + halfWidth - turned.x)) \(OdtFormat.centimeters(y + halfHeight - turned.y)))")
    }

    /// Rotates a point clockwise (page coordinates, y downwards) around a center.
    static func rotate(_ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ degrees: Double) -> (x: Double, y: Double) {
        let radians = degrees * Double.pi / 180.0
        let cosine = cos(radians), sine = sin(radians), dx = x - cx, dy = y - cy
        return (cx + dx * cosine - dy * sine, cy + dx * sine + dy * cosine)
    }

    /// A number with at most `decimals` decimals and no trailing zeros ("0.#####").
    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// The `svg:d` data and the view box of a freeform, in tenths of a point.
    static func path(_ shape: DrawingShape) -> (viewBox: String, data: String) {
        func n(_ length: Length) -> String { String(Int64(saturating: (length.points * 10).rounded(.toNearestOrEven))) }
        var data: [String] = []
        for step in shape.path ?? [] {
            switch step.command {
            case .moveTo: data.append("M \(n(step.x)) \(n(step.y))")
            case .lineTo: data.append("L \(n(step.x)) \(n(step.y))")
            case .cubicTo:
                data.append("C \(n(step.x1)) \(n(step.y1)) \(n(step.x2)) \(n(step.y2)) \(n(step.x)) \(n(step.y))")
            case .close: data.append("Z")
            }
        }
        return ("0 0 \(n(shape.width)) \(n(shape.height))", data.joined(separator: " "))
    }
}

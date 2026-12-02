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
        // The placement lives in the style too; only a non-default one is named, so the default names
        // stay those of .NET (which shares one style between shapes of different placement).
        let placement = FloatPlacement(shape)
        var anchor = ""
        if placement.horizontalRelativeTo != .column || placement.verticalRelativeTo != .paragraph
            || placement.horizontalAlignment != nil || placement.verticalAlignment != nil {
            anchor = "_A\(placement.horizontalRelativeTo)\(placement.verticalRelativeTo)"
                + "\(placement.horizontalAlignment.map { "\($0)" } ?? "o")\(placement.verticalAlignment.map { "\($0)" } ?? "o")"
        }
        return "PDShape_\(kind)_\(fill)_\(outline)_\(dash)_\(wrapIndex(shape.wrap))" + (centered ? "_M" : "") + anchor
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
            } else {
                writer.attribute("draw", "stroke", OdtNamespaces.draw, "none")
            }
            writer.attribute("draw", "shadow", OdtNamespaces.draw, "hidden")
            if shape.kind == .textBox {
                writer.attribute("draw", "auto-grow-height", OdtNamespaces.draw, "false")
                writer.attribute("fo", "padding", OdtNamespaces.fo, "0.14cm")
                writer.attribute("fo", "border", OdtNamespaces.fo, "none")
                if centered {
                    writer.attribute("draw", "textarea-vertical-align", OdtNamespaces.draw, "middle")
                }
            }
            if shape.wrap != .none {
                // As for images (OF-B06): ODF has no top-and-bottom wrap, so no wrap does that.
                let wrap: String
                switch shape.wrap {
                case .square: wrap = "parallel"
                case .through, .behind, .inFront: wrap = "run-through"
                default: wrap = "none"
                }
                writer.attribute("style", "wrap", OdtNamespaces.style, wrap)
                if shape.wrap == .through || shape.wrap == .behind || shape.wrap == .inFront {
                    writer.attribute("style", "run-through", OdtNamespaces.style, shape.wrap == .inFront ? "foreground" : "background")
                }
                OdtContentWriter.writeFramePosition(writer, FloatPlacement(shape))
            }
            writer.endElement()
            writer.endElement()
        }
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
        writer.attribute("svg", "height", OdtNamespaces.svg, OdtFormat.centimeters(shape.height))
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

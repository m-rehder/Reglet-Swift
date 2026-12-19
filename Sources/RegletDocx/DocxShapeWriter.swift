import Foundation
import RegletCore

/// Writes a shape or text box (ADR-0022) as `wps:wsp` in an inline or anchored drawing. Word 2010
/// and newer read it directly; the text of a text box is written like a body paragraph.
enum DocxShapeWriter {
    private static let wps = DocxConstants.wordprocessingShapeNamespace
    private static let a = DocxConstants.drawingMainNamespace
    private static let wp = DocxConstants.drawingWordprocessingNamespace

    static func writeDrawingShape(
        _ writer: XmlWriter, _ shape: DrawingShape, _ context: DocxWriteContext
    ) throws {
        let drawingId = context.takeDrawingId()
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "drawing", DocxConstants.wordprocessingML)

        writeDrawingStart(writer, shape.wrap, FloatPlacement(shape), shape.width, shape.height)
        writer.startElement("wp", "docPr", wp)
        writer.attribute("", "id", "", String(drawingId))
        writer.attribute("", "name", "", "Shape \(drawingId)")
        if let altText = shape.altText, !altText.isEmpty {
            writer.attribute("", "descr", "", try XmlText.clean(altText, context.xmlBehavior))
        }
        writer.endElement()

        writer.startElement("a", "graphic", a)
        writer.startElement("a", "graphicData", a)
        writer.attribute("", "uri", "", wps)
        try writeShapeBody(writer, shape, 0, 0, context)
        for _ in 0..<6 { writer.endElement() }
    }

    /// The start of a `wp:inline`, or of a `wp:anchor` with its position and wrapping, up to its `wp:docPr`.
    private static func writeDrawingStart(
        _ writer: XmlWriter, _ wrap: ImageWrap, _ placement: FloatPlacement, _ width: Length, _ height: Length
    ) {
        let anchored = wrap != .none
        writer.startElement("wp", anchored ? "anchor" : "inline", wp)
        DocxImageWriter.writeImageDistances(writer)
        if anchored {
            writer.attribute("", "simplePos", "", "0")
            writer.attribute("", "relativeHeight", "", "251658240")
            writer.attribute("", "behindDoc", "", wrap == .behind ? "1" : "0")
            writer.attribute("", "locked", "", "0")
            writer.attribute("", "layoutInCell", "", "1")
            writer.attribute("", "allowOverlap", "", "1")
            writer.startElement("wp", "simplePos", wp)
            writer.attribute("", "x", "", "0")
            writer.attribute("", "y", "", "0")
            writer.endElement()
            DocxImageWriter.writeImagePositions(writer, placement)
        }
        DocxImageWriter.writeImageExtent(writer, width, height)
        if anchored {
            writer.startElement("wp", "effectExtent", wp)
            for side in ["l", "t", "r", "b"] { writer.attribute("", side, "", "0") }
            writer.endElement()
            DocxImageWriter.writeImageWrap(writer, wrap)
        }
    }

    /// The `wps:wsp` of a shape at an offset (EMU) in its parent: the drawing itself or a group.
    private static func writeShapeBody(
        _ writer: XmlWriter, _ shape: DrawingShape, _ offsetX: Int64, _ offsetY: Int64, _ context: DocxWriteContext,
        insetScale: Double = 1
    ) throws {
        writer.startElement("wps", "wsp", wps)
        writer.startElement("wps", "cNvSpPr", wps)
        if shape.kind == .textBox { writer.attribute("", "txBox", "", "1") }
        writer.endElement()

        writer.startElement("wps", "spPr", wps)
        writer.startElement("a", "xfrm", a)
        if shape.rotation != 0 {
            writer.attribute("", "rot", "", String(Int64(saturating: (shape.rotation * 60000.0).rounded(.toNearestOrEven))))
        }
        writePair(writer, "off", "x", "y", offsetX, offsetY)
        writePair(writer, "ext", "cx", "cy", DocxXml.emu(shape.width), DocxXml.emu(shape.height))
        writer.endElement()
        writeGeometry(writer, shape)
        if let fill = shape.fill {
            writeColor(writer, "solidFill", fill)
        } else {
            writer.startElement("a", "noFill", a)
            writer.endElement()
        }
        writer.startElement("a", "ln", a)
        if let outline = shape.outline {
            writer.attribute("", "w", "", String(DocxXml.emu(shape.outlineWidth)))
            writeColor(writer, "solidFill", outline)
            if shape.dash != .solid {
                writer.startElement("a", "prstDash", a)
                writer.attribute("", "val", "", shape.dash == .dash ? "dash" : "sysDot")
                writer.endElement()
            }
            // After the dash, as CT_LineProperties orders them.
            if shape.kind == .line || shape.kind == .freeform {
                let ends = [("headEnd", shape.startArrow, shape.startArrowWidth, shape.startArrowLength),
                            ("tailEnd", shape.endArrow, shape.endArrowWidth, shape.endArrowLength)]
                for (name, arrow, width, length) in ends where arrow != .none {
                    writer.startElement("a", name, a)
                    let types: [ShapeArrow: String] = [.triangle: "triangle", .stealth: "stealth", .diamond: "diamond", .oval: "oval", .open: "arrow"]
                    writer.attribute("", "type", "", types[arrow]!)
                    // Medium is Word's default and left out (CT_LineEndProperties: type, w, len).
                    for (attribute, size) in [("w", width), ("len", length)] where size != .medium {
                        writer.attribute("", attribute, "", size == .small ? "sm" : "lg")
                    }
                    writer.endElement()
                }
            }
        } else {
            writer.startElement("a", "noFill", a)
            writer.endElement()
        }
        writer.endElement()
        writer.endElement()

        if shape.kind != .textBox, shape.content != nil, shape.hasLabelPlacement {
            try context.handler.report("DOCX: the alignment and offset of the label of a line are not written; Word draws no text on a line.")
        }
        if let content = shape.content {
            writer.startElement("wps", "txbx", wps)
            writer.startElement("w", "txbxContent", DocxConstants.wordprocessingML)
            for block in content {
                try DocxContentWriter.writeBlock(
                    writer, block, availableWidth: max(1, DocxXml.twips(shape.width)), context)
            }
            if content.isEmpty {
                // A text box needs at least one paragraph.
                writer.startElement("w", "p", DocxConstants.wordprocessingML)
                writer.endElement()
            }
            writer.endElement()
            writer.endElement()
        }

        writer.startElement("wps", "bodyPr", wps)
        if shape.kind == .textBox, let insets = shape.textInsets {
            // The shape's own insets, shrunk with a shrunk diagram (an area's shapes keep theirs).
            let scale = insetScale > 0 && insetScale < 1 ? insetScale : 1
            for (name, inset) in [("lIns", insets.left), ("tIns", insets.top), ("rIns", insets.right), ("bIns", insets.bottom)] {
                writer.attribute("", name, "", String(DocxXml.emu(inset.points * scale)))
            }
        } else if insetScale < 1 {
            // A shrunk diagram shrinks the text margins too (Word's defaults: 0.1 in left and right, 0.05 in top and bottom).
            for (name, emu) in [("lIns", 91440.0), ("tIns", 45720.0), ("rIns", 91440.0), ("bIns", 45720.0)] {
                writer.attribute("", name, "", String(Int64((emu * insetScale).rounded(.toNearestOrAwayFromZero))))
            }
        }
        if shape.kind == .textBox && shape.growsWithText {
            // The box grows with its text; its extent is the least height.
            writer.startElement("a", "spAutoFit", a)
            writer.endElement()
        }
        writer.endElement()
        writer.endElement()
    }

    private static let wpg = DocxConstants.wordprocessingGroupNamespace

    /// A diagram (ADR-0030) or a positioned area (ADR-0048): an inline group of its shapes in a paragraph of its own,
    /// scaled down to the available width. An area's text boxes have no inset and its paragraph no spacing, so it
    /// takes its own height as in the PDF.
    static func writeShapeGroup(
        _ writer: XmlWriter, _ diagram: ShapeGroup, availableWidth: Int64, _ context: DocxWriteContext
    ) throws {
        let drawingId = context.takeDrawingId()
        let scale = diagram.wrap != .none ? 1 : min(1.0, Double(max(1, availableWidth)) / Double(DocxXml.twips(diagram.width)))
        let extentX = DocxXml.roundAway(Double(DocxXml.emu(diagram.width)) * scale)
        let extentY = DocxXml.roundAway(Double(DocxXml.emu(diagram.height)) * scale)
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        if !diagram.isFigure, diagram.wrap == .none {
            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            writer.startElement("w", "spacing", DocxConstants.wordprocessingML)
            writer.attribute("w", "before", DocxConstants.wordprocessingML, "0")
            writer.attribute("w", "after", DocxConstants.wordprocessingML, "0")
            writer.attribute("w", "line", DocxConstants.wordprocessingML, "240")
            writer.attribute("w", "lineRule", DocxConstants.wordprocessingML, "auto")
            writer.endElement()
            writer.endElement()
        }
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "drawing", DocxConstants.wordprocessingML)
        writeDrawingStart(
            writer, diagram.wrap, diagram.placement, try Length(points: Double(extentX) / 12700), try Length(points: Double(extentY) / 12700))
        writer.startElement("wp", "docPr", wp)
        writer.attribute("", "id", "", String(drawingId))
        writer.attribute("", "name", "", "\(diagram.isFigure ? "Diagram" : "Area") \(drawingId)")
        if let altText = diagram.altText, !altText.isEmpty {
            writer.attribute("", "descr", "", try XmlText.clean(altText, context.xmlBehavior))
        }
        writer.endElement()
        writer.startElement("a", "graphic", a)
        writer.startElement("a", "graphicData", a)
        writer.attribute("", "uri", "", wpg)
        writer.startElement("wpg", "wgp", wpg)
        writer.startElement("wpg", "cNvGrpSpPr", wpg)
        writer.endElement()
        writer.startElement("wpg", "grpSpPr", wpg)
        writer.startElement("a", "xfrm", a)
        writePair(writer, "off", "x", "y", 0, 0)
        writePair(writer, "ext", "cx", "cy", extentX, extentY)
        writePair(writer, "chOff", "x", "y", 0, 0)
        // The shapes themselves are scaled (text included); scaling only the group would leave the text at full size.
        writePair(writer, "chExt", "cx", "cy", extentX, extentY)
        writer.endElement()
        writer.endElement()
        for placed in try DiagramLayout.scale(diagram.shapes, scale) {
            try writeShapeBody(writer, placed.shape, DocxXml.emu(placed.x), DocxXml.emu(placed.y), context, insetScale: diagram.isFigure ? scale : 0)
        }
        for _ in 0..<7 { writer.endElement() }
    }

    private static func writePair(
        _ writer: XmlWriter, _ element: String, _ first: String, _ second: String, _ x: Int64, _ y: Int64
    ) {
        writer.startElement("a", element, a)
        writer.attribute("", first, "", String(x))
        writer.attribute("", second, "", String(y))
        writer.endElement()
    }

    private static func writeColor(_ writer: XmlWriter, _ element: String, _ color: Color) {
        writer.startElement("a", element, a)
        writer.startElement("a", "srgbClr", a)
        writer.attribute("", "val", "", String(color.description.dropFirst()))
        writer.endElement()
        writer.endElement()
    }

    private static func writeGeometry(_ writer: XmlWriter, _ shape: DrawingShape) {
        guard let path = shape.path else {
            let preset: String
            switch shape.kind {
            case .line: preset = "line"
            case .roundRectangle: preset = "roundRect"
            case .ellipse: preset = "ellipse"
            default: preset = "rect"
            }
            writer.startElement("a", "prstGeom", a)
            writer.attribute("", "prst", "", preset)
            writer.startElement("a", "avLst", a)
            writer.endElement()
            writer.endElement()
            return
        }

        writer.startElement("a", "custGeom", a)
        for empty in ["avLst", "gdLst", "ahLst", "cxnLst"] {
            writer.startElement("a", empty, a)
            writer.endElement()
        }
        writer.startElement("a", "rect", a)
        for (name, value) in [("l", "0"), ("t", "0"), ("r", "r"), ("b", "b")] {
            writer.attribute("", name, "", value)
        }
        writer.endElement()
        writer.startElement("a", "pathLst", a)
        writer.startElement("a", "path", a)
        writer.attribute("", "w", "", String(DocxXml.emu(shape.width)))
        writer.attribute("", "h", "", String(DocxXml.emu(shape.height)))
        for step in path {
            switch step.command {
            case .moveTo, .lineTo:
                writer.startElement("a", step.command == .moveTo ? "moveTo" : "lnTo", a)
                writePoint(writer, step.x, step.y)
                writer.endElement()
            case .cubicTo:
                writer.startElement("a", "cubicBezTo", a)
                writePoint(writer, step.x1, step.y1)
                writePoint(writer, step.x2, step.y2)
                writePoint(writer, step.x, step.y)
                writer.endElement()
            case .close:
                writer.startElement("a", "close", a)
                writer.endElement()
            }
        }
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    private static func writePoint(_ writer: XmlWriter, _ x: Length, _ y: Length) {
        writer.startElement("a", "pt", a)
        writer.attribute("", "x", "", String(DocxXml.emu(x)))
        writer.attribute("", "y", "", String(DocxXml.emu(y)))
        writer.endElement()
    }
}

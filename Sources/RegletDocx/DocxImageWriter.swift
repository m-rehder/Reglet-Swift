import Foundation
import RegletCore

/// Writes WordprocessingML drawings (`w:drawing`) for inline and floating
/// images, including crop and alternative text.
enum DocxImageWriter {
    static func writeImageBlock(
        _ writer: XmlWriter,
        _ image: ImageBlock,
        _ context: DocxWriteContext,
        inLine: Bool = false
    ) throws {
        // inLine: an InlineImage, written as a run of the paragraph it stands in.
        let floating = !inLine && image.wrap != .none
        let isSvg = image.mediaType == .svg
        if isSvg && image.rasterFallback == nil {
            // The SVG is embedded as a media part and referenced through the SVG extension of the
            // picture; without a raster fallback older Word versions show nothing.
            try context.handler.report(
                "DOCX: SVG images are embedded without a raster fallback; Word 2016 or newer shows them, older versions may not.")
        }
        if !image.takesAnchorLine && floating {
            try context.handler.report(
                "DOCX: a floating image without an anchor line is written in a paragraph of its own; Word shows that paragraph as an empty line.")
        }

        guard let relationshipId = context.imageRelationships[ObjectIdentifier(image)] else {
            // All images of a part are registered in advance; if one is missing,
            // that is an error in the writer and must not lead to silent data
            // loss.
            throw RegletError.write("DOCX: image without a registered relationship.")
        }
        var fallbackRelationshipId: String?
        if let fallback = image.rasterFallback {
            guard let id = context.imageRelationships[ObjectIdentifier(fallback)] else {
                throw RegletError.write("DOCX: SVG raster fallback without a registered relationship.")
            }
            fallbackRelationshipId = id
        }
        // The blip shows the raster fallback (or the SVG itself); the SVG goes into the extension.
        let blipId = fallbackRelationshipId ?? relationshipId
        let svgId = isSvg ? relationshipId : nil

        let (width, height) = try ImageLayout.resolve(image)
        let drawingId = context.takeDrawingId()

        if !inLine {
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            if context.listLevel > 0 && image.wrap == .none {
                // An image in a list item lines up with the text of the item.
                writer.startElement("w", "ind", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "left", String(min(context.listLevel, 9) * 720))
                writer.endElement()
            }
            writer.endElement()
        }
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "drawing", DocxConstants.wordprocessingML)

        if !floating {
            writer.startElement("wp", "inline", DocxConstants.drawingWordprocessingNamespace)
            writeImageDistances(writer)
            writeImageExtent(writer, width, height)
            try writeImageDocPr(writer, image, drawingId, context)
            writeImageGraphic(writer, blipId, drawingId, width, height, image.crop, svgId)
            writer.endElement()
        } else {
            writer.startElement("wp", "anchor", DocxConstants.drawingWordprocessingNamespace)
            writeImageDistances(writer)
            writer.attribute("", "simplePos", "", "0")
            writer.attribute("", "relativeHeight", "", "251658240")
            writer.attribute("", "behindDoc", "", image.wrap == .behind ? "1" : "0")
            writer.attribute("", "locked", "", "0")
            writer.attribute("", "layoutInCell", "", "1")
            writer.attribute("", "allowOverlap", "", "1")

            writer.startElement("wp", "simplePos", DocxConstants.drawingWordprocessingNamespace)
            writer.attribute("", "x", "", "0")
            writer.attribute("", "y", "", "0")
            writer.endElement()

            writeImagePositions(writer, FloatPlacement(image))
            writeImageExtent(writer, width, height)

            writer.startElement("wp", "effectExtent", DocxConstants.drawingWordprocessingNamespace)
            for side in ["l", "t", "r", "b"] {
                writer.attribute("", side, "", "0")
            }
            writer.endElement()

            writeImageWrap(writer, image.wrap)

            try writeImageDocPr(writer, image, drawingId, context)
            writeImageGraphic(writer, blipId, drawingId, width, height, image.crop, svgId)
            writer.endElement()
        }

        writer.endElement()
        writer.endElement()
        if !inLine { writer.endElement() }
    }

    /// Writes the wrap mode of an anchored drawing; behind and in front need no wrap at all.
    static func writeImageWrap(_ writer: XmlWriter, _ wrap: ImageWrap) {
        switch wrap {
        case .square:
            writer.startElement("wp", "wrapSquare", DocxConstants.drawingWordprocessingNamespace)
            writer.attribute("", "wrapText", "", "bothSides")
            writer.endElement()
        case .topAndBottom:
            writer.startElement("wp", "wrapTopAndBottom", DocxConstants.drawingWordprocessingNamespace)
            writer.endElement()
        case .through:
            writer.startElement("wp", "wrapThrough", DocxConstants.drawingWordprocessingNamespace)
            writer.attribute("", "wrapText", "", "bothSides")
            writer.startElement("wp", "wrapPolygon", DocxConstants.drawingWordprocessingNamespace)
            writer.attribute("", "edited", "", "0")
            for (index, point) in [(0, 0), (21600, 0), (21600, 21600), (0, 21600), (0, 0)].enumerated() {
                let (x, y) = point
                writer.startElement("wp", index == 0 ? "start" : "lineTo", DocxConstants.drawingWordprocessingNamespace)
                writer.attribute("", "x", "", String(x))
                writer.attribute("", "y", "", String(y))
                writer.endElement()
            }
            writer.endElement()
            writer.endElement()
        case .behind, .inFront, .none:
            writer.startElement("wp", "wrapNone", DocxConstants.drawingWordprocessingNamespace)
            writer.endElement()
        }
    }

    static func writeImageDistances(_ writer: XmlWriter) {
        for distance in ["distT", "distB", "distL", "distR"] {
            writer.attribute("", distance, "", "0")
        }
    }

    static func writeImageExtent(_ writer: XmlWriter, _ width: Length, _ height: Length) {
        writer.startElement("wp", "extent", DocxConstants.drawingWordprocessingNamespace)
        writer.attribute("", "cx", "", String(DocxXml.emu(width)))
        writer.attribute("", "cy", "", String(DocxXml.emu(height)))
        writer.endElement()
    }

    /// `wp:positionH` and `wp:positionV` of an anchored drawing (ADR-0038).
    static func writeImagePositions(_ writer: XmlWriter, _ placement: FloatPlacement) {
        let horizontalFrom: String
        switch placement.horizontalRelativeTo {
        case .page: horizontalFrom = "page"
        case .margin: horizontalFrom = "margin"
        case .character: horizontalFrom = "character"
        case .column: horizontalFrom = "column"
        }
        let horizontalAlign: String?
        switch placement.horizontalAlignment {
        case .left: horizontalAlign = "left"
        case .center: horizontalAlign = "center"
        case .right: horizontalAlign = "right"
        case nil: horizontalAlign = nil
        }
        writeImagePosition(writer, "positionH", horizontalFrom, horizontalAlign, placement.offsetX ?? .zero)
        let verticalFrom: String
        switch placement.verticalRelativeTo {
        case .page: verticalFrom = "page"
        case .margin: verticalFrom = "margin"
        case .line: verticalFrom = "line"
        case .paragraph: verticalFrom = "paragraph"
        }
        let verticalAlign: String?
        switch placement.verticalAlignment {
        case .top: verticalAlign = "top"
        case .center: verticalAlign = "center"
        case .bottom: verticalAlign = "bottom"
        case nil: verticalAlign = nil
        }
        writeImagePosition(writer, "positionV", verticalFrom, verticalAlign, placement.offsetY ?? .zero)
    }

    /// A `wp:positionH`/`wp:positionV` with an alignment (`wp:align`) or an offset (`wp:posOffset`).
    private static func writeImagePosition(
        _ writer: XmlWriter, _ element: String, _ relativeFrom: String, _ align: String?, _ offset: Length
    ) {
        writer.startElement("wp", element, DocxConstants.drawingWordprocessingNamespace)
        writer.attribute("", "relativeFrom", "", relativeFrom)
        writer.startElement("wp", align == nil ? "posOffset" : "align", DocxConstants.drawingWordprocessingNamespace)
        writer.writeString(align ?? String(DocxXml.emu(offset)))
        writer.endElement()
        writer.endElement()
    }

    private static func writeImageDocPr(
        _ writer: XmlWriter, _ image: ImageBlock, _ drawingId: Int, _ context: DocxWriteContext
    ) throws {
        writer.startElement("wp", "docPr", DocxConstants.drawingWordprocessingNamespace)
        writer.attribute("", "id", "", String(drawingId))
        writer.attribute("", "name", "", "Image \(drawingId)")
        if let altText = image.altText, !altText.isEmpty {
            writer.attribute("", "descr", "", try XmlText.clean(altText, context.xmlBehavior))
        }
        writer.endElement()
    }

    private static func writeImageGraphic(
        _ writer: XmlWriter,
        _ relationshipId: String,
        _ drawingId: Int,
        _ width: Length,
        _ height: Length,
        _ crop: ImageCrop?,
        _ svgRelationshipId: String? = nil
    ) {
        writer.startElement("a", "graphic", DocxConstants.drawingMainNamespace)
        writer.startElement("a", "graphicData", DocxConstants.drawingMainNamespace)
        writer.attribute("", "uri", "", DocxConstants.drawingPictureNamespace)

        writer.startElement("pic", "pic", DocxConstants.drawingPictureNamespace)
        writer.startElement("pic", "nvPicPr", DocxConstants.drawingPictureNamespace)
        writer.startElement("pic", "cNvPr", DocxConstants.drawingPictureNamespace)
        writer.attribute("", "id", "", String(drawingId))
        writer.attribute("", "name", "", "Image \(drawingId)")
        writer.endElement()
        writer.startElement("pic", "cNvPicPr", DocxConstants.drawingPictureNamespace)
        writer.endElement()
        writer.endElement()

        writer.startElement("pic", "blipFill", DocxConstants.drawingPictureNamespace)
        writer.startElement("a", "blip", DocxConstants.drawingMainNamespace)
        writer.attribute("r", "embed", DocxConstants.relationships, relationshipId)
        if let svgRelationshipId {
            // The SVG part is referenced a second time through the SVG extension; that is how
            // Word 2016 and newer find the vector data.
            writer.startElement("a", "extLst", DocxConstants.drawingMainNamespace)
            writer.startElement("a", "ext", DocxConstants.drawingMainNamespace)
            writer.attribute("", "uri", "", DocxConstants.svgDrawingExtensionUri)
            writer.startElement("asvg", "svgBlip", DocxConstants.svgDrawingNamespace)
            writer.attribute("r", "embed", DocxConstants.relationships, svgRelationshipId)
            writer.endElement()
            writer.endElement()
            writer.endElement()
        }
        writer.endElement()
        if let sourceRect = crop, !sourceRect.isEmpty {
            writer.startElement("a", "srcRect", DocxConstants.drawingMainNamespace)
            writer.attribute("", "l", "", DocxXml.cropValue(sourceRect.left))
            writer.attribute("", "t", "", DocxXml.cropValue(sourceRect.top))
            writer.attribute("", "r", "", DocxXml.cropValue(sourceRect.right))
            writer.attribute("", "b", "", DocxXml.cropValue(sourceRect.bottom))
            writer.endElement()
        }
        writer.startElement("a", "stretch", DocxConstants.drawingMainNamespace)
        writer.startElement("a", "fillRect", DocxConstants.drawingMainNamespace)
        writer.endElement()
        writer.endElement()
        writer.endElement()

        writer.startElement("pic", "spPr", DocxConstants.drawingPictureNamespace)
        writer.startElement("a", "xfrm", DocxConstants.drawingMainNamespace)
        writer.startElement("a", "off", DocxConstants.drawingMainNamespace)
        writer.attribute("", "x", "", "0")
        writer.attribute("", "y", "", "0")
        writer.endElement()
        writer.startElement("a", "ext", DocxConstants.drawingMainNamespace)
        writer.attribute("", "cx", "", String(DocxXml.emu(width)))
        writer.attribute("", "cy", "", String(DocxXml.emu(height)))
        writer.endElement()
        writer.endElement()
        writer.startElement("a", "prstGeom", DocxConstants.drawingMainNamespace)
        writer.attribute("", "prst", "", "rect")
        writer.startElement("a", "avLst", DocxConstants.drawingMainNamespace)
        writer.endElement()
        writer.endElement()
        writer.endElement()

        writer.endElement()
        writer.endElement()
        writer.endElement()
    }
}

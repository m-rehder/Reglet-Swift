import Foundation
import RegletCore
import RegletXml

/// `EmbeddedObject` as a Word object (ADR-0029): `w:object` with a VML shape for the preview picture and
/// `o:OLEObject` that points at the data in `word/embeddings/`.
enum DocxEmbeddedObjects {
    static let oleObjectRelationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/oleObject"
    static let packageRelationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/package"
    static let oleObjectContentType = "application/vnd.openxmlformats-officedocument.oleObject"
    static let vml = "urn:schemas-microsoft-com:vml"
    static let office = "urn:schemas-microsoft-com:office:office"
    private static let relationshipsNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The numbered parts of one object and the relationships that point at them.
    struct Parts {
        let number: Int
        let dataRelationship: String
        let previewRelationship: String
    }

    /// Writes the data and preview part of every embedded object of the body and registers them.
    static func register(
        _ package: OpcPackageWriter, _ document: PortableDocument, _ handler: UnsupportedFeatureHandler,
        _ relationshipIndex: inout Int
    ) throws -> [ObjectIdentifier: Parts] {
        var result: [ObjectIdentifier: Parts] = [:]
        var number = 0
        for object in document.sections.flatMap({ BlockScan.enumerate($0.blocks) as [EmbeddedObject] }) {
            number += 1
            let isOle = object.kind == .oleStorage
            let fileExtension = isOle ? "bin" : packageExtension(object)
            let dataPart = isOle ? "word/embeddings/oleObject\(number).bin" : "word/embeddings/Package\(number).\(fileExtension)"
            try package.addBinaryPart(dataPart, object.data)
            package.addOverride("/" + dataPart, isOle ? oleObjectContentType : packageContentType(fileExtension))
            let dataId = "rId\(relationshipIndex)"
            relationshipIndex += 1
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(dataId, isOle ? oleObjectRelationship : packageRelationship, String(dataPart.dropFirst("word/".count))))

            var preview = object.preview
            if preview?.mediaType == .svg {
                // Word shows no SVG in the VML picture of an object.
                try handler.report("DOCX: the SVG preview of an embedded object (from an EMF or WMF) is written as a placeholder.")
                preview = nil
            }
            let (previewExtension, previewType) = preview?.mediaType == .jpeg
                ? ("jpeg", DocxConstants.jpegContentType) : ("png", DocxConstants.pngContentType)
            let previewPart = "word/media/object\(number).\(previewExtension)"
            package.addDefault(previewExtension, previewType)
            try package.addBinaryPart(previewPart, preview?.data ?? EmbeddedObject.placeholderPreviewPng)
            let previewId = "rId\(relationshipIndex)"
            relationshipIndex += 1
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(previewId, DocxConstants.imageRelationship, String(previewPart.dropFirst("word/".count))))

            result[ObjectIdentifier(object)] = Parts(number: number, dataRelationship: dataId, previewRelationship: previewId)
        }
        return result
    }

    /// The file extension of an embedded package: the one given, or, when none was given ("bin"), the one its ProgID
    /// names (Word picks the program by the part's extension and content type).
    private static func packageExtension(_ object: EmbeddedObject) -> String {
        if object.fileExtension != "bin" { return object.fileExtension }
        let id = object.progId.lowercased()
        if id.hasPrefix("excel.sheet") { return "xlsx" }
        if id.hasPrefix("word.document") { return "docx" }
        if id.hasPrefix("powerpoint.") { return "pptx" }
        return "bin"
    }

    private static func packageContentType(_ fileExtension: String) -> String {
        switch fileExtension {
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default: return "application/octet-stream"
        }
    }

    /// Writes the paragraph with the object.
    static func write(
        _ writer: XmlWriter, _ object: EmbeddedObject, _ parts: Parts, availableWidth: Int64,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        // An object wider than the text area (a table cell) is scaled down with its proportions.
        let scale = min(1, Double(availableWidth) / 20.0 / object.width.points)
        let width = (object.width.points * scale * 100).rounded(.toNearestOrEven) / 100
        let height = (object.height.points * scale * 100).rounded(.toNearestOrEven) / 100
        let wml = DocxConstants.wordprocessingML
        writer.startElement("w", "p", wml)
        writer.startElement("w", "r", wml)
        writer.startElement("w", "object", wml)
        writer.attribute("w", "dxaOrig", wml, String(twips(width)))
        writer.attribute("w", "dyaOrig", wml, String(twips(height)))

        let shapeId = "_x0000_i\(1024 + parts.number)"
        writer.startElement("v", "shape", vml)
        writer.attribute("", "id", "", shapeId)
        writer.attribute("", "type", "", "#_x0000_t75")
        writer.attribute("", "style", "", "width:\(points(width))pt;height:\(points(height))pt")
        writer.attribute("o", "ole", office, "")
        writer.startElement("v", "imagedata", vml)
        writer.attribute("r", "id", relationshipsNamespace, parts.previewRelationship)
        writer.attribute("o", "title", office, "")
        writer.endElement()
        writer.endElement()

        writer.startElement("o", "OLEObject", office)
        writer.attribute("", "Type", "", "Embed")
        if !object.progId.isEmpty {
            writer.attribute("", "ProgID", "", try XmlText.clean(object.progId, xmlBehavior))
        }
        writer.attribute("", "ShapeID", "", shapeId)
        writer.attribute("", "DrawAspect", "", "Content")
        writer.attribute("", "ObjectID", "", "_" + String(1_000_000_000 + parts.number))
        writer.attribute("r", "id", relationshipsNamespace, parts.dataRelationship)
        writer.endElement()

        writer.endElement() // object
        writer.endElement() // r
        writer.endElement() // p
    }

    private static func twips(_ points: Double) -> Int64 { DocxXml.twips(points) }

    /// Points with two decimals, as integer arithmetic so every platform writes the same text.
    private static func points(_ points: Double) -> String {
        let hundredths = Int64(saturating: (points * 100).rounded(.toNearestOrEven))
        let fraction = hundredths % 100
        return "\(hundredths / 100)." + (fraction < 10 ? "0" : "") + String(fraction)
    }

    /// A length of a VML style value (`150pt`, `2in`, `4cm`, `40mm`, `200px`), or nil.
    static func parseStyleLength(_ style: String?, _ property: String) -> Length? {
        guard let style else { return nil }
        for part in style.split(separator: ";") {
            let pieces = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count == 2, pieces[0] == property else { continue }
            var number = ""
            var unit = ""
            for character in pieces[1] {
                if unit.isEmpty, character.isNumber || character == "." { number.append(character) } else { unit.append(character) }
            }
            unit = unit.trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty, let value = Double(number), value.isFinite, value > 0,
                  ["", "pt", "in", "cm", "mm", "px"].contains(unit) else { return nil }
            let result: Double
            switch unit {
            case "in": result = value * 72
            case "cm": result = value * 72 / 2.54
            case "mm": result = value * 72 / 25.4
            case "px": result = value * 0.75
            default: result = value
            }
            return result > 0 && result < 1_000_000 ? try? Length(points: result) : nil
        }
        return nil
    }
}

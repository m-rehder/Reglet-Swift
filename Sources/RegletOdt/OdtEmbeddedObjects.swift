import Foundation
import RegletCore

/// `EmbeddedObject` as an ODF OLE object (ADR-0029): a frame with `draw:object-ole` that points at the data part
/// `Object N` and a preview picture `ObjectReplacements/Object N`.
enum OdtEmbeddedObjects {
    static let oleMediaType = "application/vnd.sun.star.oleobject"
    private static let text = OdtNamespaces.text
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg

    /// The storable objects of the body in document order with their part names; numbered after the charts.
    static func collect(_ document: PortableDocument, firstNumber: Int) -> [(object: EmbeddedObject, name: String)] {
        var result: [(EmbeddedObject, String)] = []
        var number = firstNumber
        for object in document.sections.flatMap({ OdtCharts.enumerate($0.blocks) as [EmbeddedObject] })
        where object.kind == .oleStorage {
            result.append((object, "Object \(number)"))
            number += 1
        }
        return result
    }

    /// Whether the body has an object that cannot be stored (an Open XML package).
    static func hasUnstorable(_ document: PortableDocument) -> Bool {
        document.sections.flatMap({ OdtCharts.enumerate($0.blocks) as [EmbeddedObject] }).contains { $0.kind != .oleStorage }
    }

    static func has(_ blocks: [Block]) -> Bool { !(OdtCharts.enumerate(blocks) as [EmbeddedObject]).isEmpty }

    static func writeParts(_ package: OdtPackageWriter, _ objects: [(object: EmbeddedObject, name: String)]) throws {
        for (object, name) in objects {
            try package.addBinaryPart(name, mediaType: oleMediaType, content: object.data)
            let mediaType: String
            switch object.preview?.mediaType {
            case .jpeg?: mediaType = "image/jpeg"
            case .svg?: mediaType = OdtNamespaces.svgContentType
            default: mediaType = "image/png"
            }
            try package.addBinaryPart(
                "ObjectReplacements/" + name, mediaType: mediaType, content: object.preview?.data ?? EmbeddedObject.placeholderPreviewPng)
        }
    }

    /// The paragraph with the frame, the object and its preview.
    static func writePlacement(_ writer: XmlWriter, _ object: EmbeddedObject, _ objectName: String) {
        writer.startElement("text", "p", text)
        writer.startElement("draw", "frame", draw)
        writer.attribute("draw", "name", draw, objectName)
        writer.attribute("text", "anchor-type", text, "as-char")
        writer.attribute("svg", "width", svg, OdtCharts.cm(object.width))
        writer.attribute("svg", "height", svg, OdtCharts.cm(object.height))
        writeLink(writer, "object-ole", "./" + objectName)
        writeLink(writer, "image", "./ObjectReplacements/" + objectName)
        writer.endElement()
        writer.endElement()
    }

    private static func writeLink(_ writer: XmlWriter, _ element: String, _ href: String) {
        writer.startElement("draw", element, draw)
        writer.attribute("xlink", "href", OdtNamespaces.xlink, href)
        writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
        writer.attribute("xlink", "show", OdtNamespaces.xlink, "embed")
        writer.attribute("xlink", "actuate", OdtNamespaces.xlink, "onLoad")
        writer.endElement()
    }
}

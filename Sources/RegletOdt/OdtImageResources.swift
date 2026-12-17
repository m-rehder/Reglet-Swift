import Foundation
import RegletCore

/// An embedded image in the ODT package.
struct OdtImageResource {
    let partName: String
    let mediaType: String
    /// The registration order, so styles come out in the order of the reference.
    let index: Int
    /// The image the part holds (its wrap and crop go into the graphic style).
    let image: ImageBlock

    /// The graphic style of an anchored or cropped image.
    var styleName: String {
        "PDImage_" + (partName as NSString).lastPathComponent.replacingOccurrences(of: ".", with: "_")
    }
}

/// Registers images under `Pictures/` and declares them in the manifest.
enum OdtImageResources {
    static func register(
        _ package: OdtPackageWriter,
        _ document: PortableDocument,
        _ limits: ResourceLimits,
        isCancelled: () -> Bool = { false }
    ) throws -> [ObjectIdentifier: OdtImageResource] {
        var resources: [ObjectIdentifier: OdtImageResource] = [:]
        var index = 0

        for image in enumerateImages(document) {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            let key = ObjectIdentifier(image)
            if resources[key] != nil { continue }

            index += 1
            try ImageGuard.check(image, limits: limits)
            let (fileExtension, mediaType) = media(of: image.mediaType)
            let partName = "Pictures/image\(index).\(fileExtension)"

            try package.addBinaryPart(partName, mediaType: mediaType, content: image.data)
            resources[key] = OdtImageResource(partName: partName, mediaType: mediaType, index: index, image: image)
        }

        return resources
    }

    /// File extension and media type of an image (SVG is supported natively by ODT).
    static func media(of type: ImageMediaType) -> (fileExtension: String, mediaType: String) {
        switch type {
        case .svg: return ("svg", OdtNamespaces.svgContentType)
        case .png: return ("png", OdtNamespaces.pngContentType)
        case .jpeg: return ("jpeg", OdtNamespaces.jpegContentType)
        }
    }

    static func enumerateImages(_ document: PortableDocument) -> [ImageBlock] {
        var images: [ImageBlock] = []
        for section in document.sections {
            var blocks = section.blocks
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap({ $0 }) {
                blocks.append(contentsOf: band.blocks)
            }
            images.append(contentsOf: enumerateImages(blocks))
        }
        return images
    }

    static func enumerateImages(_ blocks: [Block]) -> [ImageBlock] {
        var images: [ImageBlock] = []
        for block in blocks {
            switch block {
            case let image as ImageBlock:
                images.append(image)
            case let paragraph as Paragraph:
                images.append(contentsOf: InlineImage.images(in: paragraph.inlines) + inNotes(paragraph.inlines))
            case let heading as Heading:
                images.append(contentsOf: InlineImage.images(in: heading.inlines) + inNotes(heading.inlines))
            case let list as ListBlock:
                for item in list.items {
                    images.append(contentsOf: enumerateImages(item.blocks))
                }
            case let shape as DrawingShape:
                images.append(contentsOf: enumerateImages(shape.content ?? []))
            case let group as ShapeGroup:
                images.append(contentsOf: enumerateImages(group.shapes.map(\.shape)))
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        images.append(contentsOf: enumerateImages(cell.blocks))
                    }
                }
            default:
                break
            }
        }
        return images
    }

    private static func inNotes(_ inlines: [Inline]) -> [ImageBlock] {
        inlines.flatMap { inline -> [ImageBlock] in
            switch inline {
            case let note as Footnote: return enumerateImages(note.blocks)
            case let link as Hyperlink: return inNotes(link.inlines)
            default: return []
            }
        }
    }
}

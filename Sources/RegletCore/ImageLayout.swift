import Foundation
import RegletXml

/// Computes the display size of an image from pixels, DPI and scaling mode.
/// Missing DPI values use the documented default.
package enum ImageLayout {
    /// Resolves the display width and height of an image in points.
    /// - Throws: `RegletError.image` if the image has no usable size.
    package static func resolve(_ image: ImageBlock) throws -> (width: Length, height: Length) {
        if image.mediaType == .svg {
            if let svgWidth = image.width, let svgHeight = image.height {
                return (svgWidth, svgHeight)
            }
            if let (width, height) = svgSize(image.data) {
                let aspect = height / width
                if let explicitWidth = image.width {
                    return (explicitWidth, try Length(points: explicitWidth.points * aspect))
                }
                if let explicitHeight = image.height {
                    return (try Length(points: explicitHeight.points / aspect), explicitHeight)
                }
                return (try Length(points: width), try Length(points: height))
            }
            throw RegletError.image("SVG images need an explicit width and height.")
        }

        let metadata = try ImageMetadataReader.read(data: image.data, mediaType: image.mediaType)

        let dpiX = metadata.dpiX > 0 ? metadata.dpiX : ImageMetadataReader.defaultDpi
        let dpiY = metadata.dpiY > 0 ? metadata.dpiY : ImageMetadataReader.defaultDpi

        let pixelWidth = try Length(inches: Double(metadata.pixelWidth) / dpiX)
        let pixelHeight = try Length(inches: Double(metadata.pixelHeight) / dpiY)

        if pixelWidth.points <= 0 || pixelHeight.points <= 0 {
            throw RegletError.image("Image has no valid pixel dimensions.")
        }

        let aspect = pixelHeight.points / pixelWidth.points

        switch image.scaleMode {
        case .fitWidth:
            let width = image.width ?? pixelWidth
            return (width, try Length(points: width.points * aspect))

        case .contain:
            let boxWidth = image.width ?? pixelWidth
            let boxHeight = image.height ?? pixelHeight
            let scale = min(
                boxWidth.points / pixelWidth.points, boxHeight.points / pixelHeight.points)
            return (
                try Length(points: pixelWidth.points * scale),
                try Length(points: pixelHeight.points * scale)
            )

        case .original:
            if let explicitWidth = image.width, let explicitHeight = image.height {
                return (explicitWidth, explicitHeight)
            }
            if let widthOnly = image.width {
                return (widthOnly, try Length(points: widthOnly.points * aspect))
            }
            if let heightOnly = image.height {
                return (try Length(points: heightOnly.points / aspect), heightOnly)
            }
            return (pixelWidth, pixelHeight)
        }
    }

    /// The intrinsic size of an SVG in points (as .NET `SvgMetadata.Read`); nil when the bytes are none or have none.
    package static func svgSize(_ data: [UInt8]) -> (Double, Double)? {
        guard let root = try? XmlPullParser.parse(data), root.name.localName == "svg" else { return nil }
        func length(_ value: String?) -> Double? {
            guard let value else { return nil }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Like the reference: digits and dots are one number, so "1.2.3" is invalid, not 1.2.
            guard let range = text.range(of: #"^[+-]?[0-9.]+(?:[eE][+-]?[0-9]+)?"#, options: .regularExpression),
                  let number = Double(text[range]) else { return nil }
            let unit = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let factor: Double
            switch unit {
            case "pt": factor = 1
            case "mm": factor = 72 / 25.4
            case "cm": factor = 72 / 2.54
            case "in": factor = 72
            case "pc": factor = 12
            default: factor = 0.75
            }
            return number * factor
        }
        let width = length(root.attribute("", "width"))
        let height = length(root.attribute("", "height"))
        let result: (Double, Double)
        if let width, let height {
            result = (width, height)
        } else {
            guard let value = root.attribute("", "viewBox") else { return nil }
            let parts = value.split { $0 == "," || $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }
            let numbers = parts.compactMap { Double($0) }
            guard numbers.count == parts.count, numbers.count >= 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
            let w = width ?? height.map { $0 * numbers[2] / numbers[3] } ?? numbers[2] * 0.75
            result = (w, height ?? w * numbers[3] / numbers[2])
        }
        guard result.0.isFinite, result.1.isFinite, result.0 > 0, result.1 > 0 else { return nil }
        return result
    }
}

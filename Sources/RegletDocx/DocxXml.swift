import Foundation
import RegletCore

/// Shared XML helpers for the DOCX writer (WordprocessingML attributes and
/// numeric conversions), mirroring the .NET `DocxPackageBuilder` helpers.
enum DocxXml {
    /// A `w:`-namespaced attribute.
    static func wAttribute(_ writer: XmlWriter, _ localName: String, _ value: String) {
        writer.attribute("w", localName, DocxConstants.wordprocessingML, value)
    }

    /// A `w:`-namespaced attribute with a numeric value.
    static func wAttribute(_ writer: XmlWriter, _ localName: String, _ value: Int64) {
        wAttribute(writer, localName, String(value))
    }

    /// A `<w:name w:val="value"/>` element.
    static func val(_ writer: XmlWriter, _ localName: String, _ value: String) {
        writer.startElement("w", localName, DocxConstants.wordprocessingML)
        wAttribute(writer, "val", value)
        writer.endElement()
    }

    /// An empty `w:`-namespaced element.
    static func empty(_ writer: XmlWriter, _ localName: String) {
        writer.startElement("w", localName, DocxConstants.wordprocessingML)
        writer.endElement()
    }

    /// `Math.Round(x, AwayFromZero)` as `Int64`. As .NET's `(long)` conversion,
    /// out-of-range finite values saturate to `Int64.min`/`Int64.max` instead of
    /// trapping.
    static func roundAway(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let rounded = value.rounded(.toNearestOrAwayFromZero)
        if rounded >= Double(Int64.max) { return .max }
        if rounded <= Double(Int64.min) { return .min }
        return Int64(rounded)
    }

    /// `points × factor`, rounded away from zero and clamped to ±`Int32.max`: Word reads twips, half and
    /// eighth points as Int32 (symmetric, so a hanging indent may take the magnitude).
    static func scaled(_ points: Double, _ factor: Double) -> Int64 {
        clamped(points * factor, Double(Int32.max))
    }

    /// The largest EMU coordinate (ST_Coordinate).
    private static let maxCoordinate = 27_273_042_316_900.0

    private static func clamped(_ value: Double, _ limit: Double) -> Int64 {
        guard !value.isNaN else { return 0 }
        return Int64(min(max(value.rounded(.toNearestOrAwayFromZero), -limit), limit))
    }

    /// A length in twips (1/20 point).
    static func twips(_ length: Length) -> Int64 { scaled(length.points, 20) }
    /// A raw point value in twips.
    static func twips(_ points: Double) -> Int64 { scaled(points, 20) }

    /// A length in half-points.
    static func halfPoints(_ length: Length) -> Int64 { scaled(length.points, 2) }

    /// A length in eighth points (border widths).
    static func eighthPoints(_ length: Length) -> Int64 { scaled(length.points, 8) }

    /// A length in EMU (1/914400 inch), clamped to ST_Coordinate.
    static func emu(_ length: Length) -> Int64 { emu(length.points) }
    /// A raw point value in EMU, clamped to ST_Coordinate.
    static func emu(_ points: Double) -> Int64 { clamped(points * 12700, maxCoordinate) }

    /// Crop fraction in 1/1000 percent (Office Open XML `a:srcRect`).
    static func cropValue(_ fraction: Double) -> String {
        String(roundAway(fraction * 100000.0))
    }

    /// A color as a hex string without the leading `#`.
    static func hexColor(_ color: Color) -> String {
        var text = color.description
        if text.hasPrefix("#") { text.removeFirst() }
        return text
    }
}

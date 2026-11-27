import RegletCore

/// A shaped glyph with advance and offset in 1000ths of an em. `kern` is the
/// adjustment after this glyph; `cluster` is the index of the source code point.
struct ShapedGlyph {
    var glyphId: UInt16
    var advance: Double
    var kern: Double
    var offsetX: Double
    var offsetY: Double
    var cluster: Int
}

/// Encapsulates typed PDF content operators (text, lines, rectangles, colors,
/// transformations). The content is collected in a byte buffer.
final class PdfContentWriter {
    private var buffer: [UInt8] = []

    var length: Int { buffer.count }

    @discardableResult func beginText() -> PdfContentWriter { append("BT\n") }
    @discardableResult func endText() -> PdfContentWriter { append("ET\n") }

    @discardableResult
    func setFont(_ resourceName: String, _ size: Double) -> PdfContentWriter {
        append("/" + resourceName + " " + number(size) + " Tf\n")
    }

    @discardableResult
    func setTextLeading(_ leading: Double) -> PdfContentWriter {
        append(number(leading) + " TL\n")
    }

    /// Sets the text render mode (e.g. 2 = fill + stroke for synthetic bold).
    @discardableResult
    func setTextRenderMode(_ mode: Int) -> PdfContentWriter {
        append(String(mode) + " Tr\n")
    }

    @discardableResult
    func moveText(_ x: Double, _ y: Double) -> PdfContentWriter {
        append(number(x) + " " + number(y) + " Td\n")
    }

    @discardableResult
    func nextLine(_ x: Double, _ y: Double) -> PdfContentWriter {
        append(number(x) + " " + number(y) + " TD\n")
    }

    @discardableResult
    func setFillColor(_ color: Color) -> PdfContentWriter {
        append(
            number(Double(color.red) / 255.0) + " " + number(Double(color.green) / 255.0) + " "
                + number(Double(color.blue) / 255.0) + " rg\n")
    }

    @discardableResult
    func setStrokeColor(_ color: Color) -> PdfContentWriter {
        append(
            number(Double(color.red) / 255.0) + " " + number(Double(color.green) / 255.0) + " "
                + number(Double(color.blue) / 255.0) + " RG\n")
    }

    @discardableResult
    func setLineWidth(_ width: Double) -> PdfContentWriter {
        append(number(width) + " w\n")
    }

    /// Sets the graphics state (e.g. transparency of a watermark) via `gs`.
    @discardableResult
    func setExtGState(_ resourceName: String) -> PdfContentWriter {
        append("/" + resourceName + " gs\n")
    }

    /// Sets the additional character spacing (`Tc`) in points.
    @discardableResult
    func setCharacterSpacing(_ spacing: Double) -> PdfContentWriter {
        append(number(spacing) + " Tc\n")
    }

    /// Sets the horizontal scaling (`Tz`) in percent (100 = normal).
    @discardableResult
    func setHorizontalScaling(_ percent: Double) -> PdfContentWriter {
        append(number(percent) + " Tz\n")
    }

    /// Sets a dash pattern (`d`) for dotted/dashed lines.
    @discardableResult
    func setDash(_ pattern: [Double]) -> PdfContentWriter {
        var text = "["
        for value in pattern { text += " " + number(value) }
        text += " ] 0 d\n"
        return append(text)
    }

    /// Fills a rectangle (e.g. character background) in the specified color.
    @discardableResult
    func fillRectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: Color)
        -> PdfContentWriter
    {
        saveState()
        setFillColor(color)
        rectangle(x, y, width, height)
        fill()
        return restoreState()
    }

    @discardableResult func moveTo(_ x: Double, _ y: Double) -> PdfContentWriter {
        append(number(x) + " " + number(y) + " m\n")
    }

    @discardableResult func lineTo(_ x: Double, _ y: Double) -> PdfContentWriter {
        append(number(x) + " " + number(y) + " l\n")
    }

    @discardableResult func curveTo(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double,
                                    _ x: Double, _ y: Double) -> PdfContentWriter {
        append([x1, y1, x2, y2, x, y].map(number).joined(separator: " ") + " c\n")
    }

    @discardableResult func closePath() -> PdfContentWriter { append("h\n") }

    @discardableResult
    func rectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> PdfContentWriter {
        append(number(x) + " " + number(y) + " " + number(width) + " " + number(height) + " re\n")
    }

    /// Sets the clipping path to the most recently added rectangle (`W n`).
    @discardableResult func clip() -> PdfContentWriter { append("W n\n") }

    /// Draws an outlined rectangle (table border) in the stroke color and width.
    @discardableResult
    func strokeRectangle(
        _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: Color, _ lineWidth: Double
    ) -> PdfContentWriter {
        saveState()
        setStrokeColor(color)
        setLineWidth(lineWidth)
        rectangle(x, y, width, height)
        stroke()
        return restoreState()
    }

    @discardableResult func stroke() -> PdfContentWriter { append("S\n") }
    @discardableResult func fill() -> PdfContentWriter { append("f\n") }
    /// Fills and strokes the current path.
    @discardableResult func fillAndStroke() -> PdfContentWriter { append("B\n") }
    /// Ends the path without painting it.
    @discardableResult func endPath() -> PdfContentWriter { append("n\n") }
    @discardableResult func saveState() -> PdfContentWriter { append("q\n") }
    @discardableResult func restoreState() -> PdfContentWriter { append("Q\n") }

    /// Starts marked content with alternative text for accessibility.
    @discardableResult
    func beginMarkedContentWithAlt(_ tag: String, _ alt: String) -> PdfContentWriter {
        append("/" + tag + " << /Alt " + Self.altString(alt) + " >> BDC\n")
    }

    @discardableResult
    func beginActualText(_ text: String) -> PdfContentWriter {
        append("/Span << /ActualText " + Self.altString(text) + " >> BDC\n")
    }

    /// Ends marked content (EMC).
    @discardableResult func endMarkedContent() -> PdfContentWriter { append("EMC\n") }

    /// Starts a tagged marked-content section for a structure element.
    @discardableResult
    func beginStructure(_ role: String, _ mcid: Int) -> PdfContentWriter {
        append("/" + role + " <</MCID " + String(mcid) + ">> BDC\n")
    }

    /// Starts an artifact section (e.g. header/footer): `/Artifact BMC`.
    @discardableResult func beginArtifact() -> PdfContentWriter { append("/Artifact BMC\n") }

    /// Draws a line with an optional dash pattern.
    @discardableResult
    func strokeLine(
        _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ color: Color,
        _ width: Double, _ style: TextUnderlineStyle
    ) -> PdfContentWriter {
        saveState()
        setStrokeColor(color)
        setLineWidth(width)
        if style == .dotted {
            setDash([width, width * 1.5])
        } else if style == .dashed {
            setDash([width * 3, width * 2])
        }

        moveTo(x1, y1)
        lineTo(x2, y2)
        stroke()
        if style == .double {
            moveTo(x1, y1 + width * 2.5)
            lineTo(x2, y2 + width * 2.5)
            stroke()
        }
        return restoreState()
    }

    /// Draws an underline or strikethrough line between two x positions.
    @discardableResult
    func rule(
        _ color: Color, _ x1: Double, _ x2: Double, _ y: Double, _ thickness: Double,
        _ style: TextUnderlineStyle
    ) -> PdfContentWriter {
        strokeLine(x1, y, x2, y, color, thickness, style)
    }

    /// Places an image XObject with the `Do` operator.
    @discardableResult
    func drawImage(_ resourceName: String, _ width: Double, _ height: Double, _ x: Double, _ y: Double)
        -> PdfContentWriter
    {
        saveState()
        concatMatrix(width, 0, 0, height, x, y)
        append("/" + resourceName + " Do\n")
        return restoreState()
    }

    @discardableResult
    func concatMatrix(
        _ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double
    ) -> PdfContentWriter {
        append(number(a) + " " + number(b) + " " + number(c) + " " + number(d) + " " + number(e)
            + " " + number(f) + " cm\n")
    }

    /// Writes a text string (WinAnsi bytes) and the `Tj` operator.
    @discardableResult
    func showText(_ bytes: [UInt8]) -> PdfContentWriter {
        buffer.append(UInt8(ascii: "("))
        for value in bytes {
            if value == UInt8(ascii: "(") || value == UInt8(ascii: ")") || value == UInt8(ascii: "\\") {
                buffer.append(UInt8(ascii: "\\"))
                buffer.append(value)
            } else if value < 32 || value > 126 {
                buffer.append(UInt8(ascii: "\\"))
                buffer.append(contentsOf: String(format: "%03o", value).utf8)
            } else {
                buffer.append(value)
            }
        }
        buffer.append(UInt8(ascii: ")"))
        return append(" Tj\n")
    }

    /// Writes a hex string (e.g. Identity-H glyphs) and the `Tj` operator.
    @discardableResult
    func showHexText(_ bytes: [UInt8]) -> PdfContentWriter {
        buffer.append(UInt8(ascii: "<"))
        for value in bytes { writeHexByte(value) }
        buffer.append(UInt8(ascii: ">"))
        return append(" Tj\n")
    }

    /// Writes a shaped glyph sequence as a `TJ` array (kerning between glyphs).
    @discardableResult
    func showShapedGlyphs(_ glyphs: [ShapedGlyph]) -> PdfContentWriter {
        buffer.append(UInt8(ascii: "["))
        for glyph in glyphs {
            buffer.append(UInt8(ascii: " "))
            buffer.append(UInt8(ascii: "<"))
            writeHexByte(UInt8(glyph.glyphId >> 8))
            writeHexByte(UInt8(glyph.glyphId & 0xFF))
            buffer.append(UInt8(ascii: ">"))
            if glyph.kern != 0 {
                append(" " + number(-glyph.kern))
            }
        }
        buffer.append(UInt8(ascii: " "))
        buffer.append(UInt8(ascii: "]"))
        return append(" TJ\n")
    }

    var data: [UInt8] { buffer }

    private func writeHexByte(_ value: UInt8) {
        buffer.append(contentsOf: String(format: "%02X", value).utf8)
    }

    /// Appends the bytes another content writer produced (a cached header or footer).
    @discardableResult
    func appendBytes(_ bytes: [UInt8]) -> PdfContentWriter {
        buffer.append(contentsOf: bytes)
        return self
    }

    /// Appends ready-made content operators (the SVG converter's output).
    @discardableResult
    func appendOperators(_ operators: String) -> PdfContentWriter { append(operators) }

    @discardableResult
    private func append(_ ascii: String) -> PdfContentWriter {
        buffer.append(contentsOf: ascii.utf8)
        return self
    }

    private static func altString(_ alt: String) -> String {
        var builder = "<FEFF"
        for value in PdfTextString.utf16BE(alt) {
            builder += String(format: "%02X", value)
        }
        builder += ">"
        return builder
    }

    private func number(_ value: Double) -> String {
        PdfFormat.number(value, decimals: 3)
    }
}

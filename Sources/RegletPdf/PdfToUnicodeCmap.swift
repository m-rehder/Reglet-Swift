import Foundation

/// Creates a ToUnicode CMap (CMapType 2) that maps glyph IDs to Unicode so that
/// text remains searchable and copyable in the PDF.
enum PdfToUnicodeCmap {
    /// Builds the CMap from glyph → text (a ligature glyph maps to several
    /// characters).
    static func build(_ mappings: [(glyphId: UInt16, text: String)]) -> [UInt8] {
        var byGlyph: [UInt16: String] = [:]
        for (glyphId, text) in mappings where !text.isEmpty {
            if byGlyph[glyphId] == nil { byGlyph[glyphId] = text }
        }

        var builder = ""
        builder += "/CIDInit /ProcSet findresource begin\n"
        builder += "12 dict begin\nbegincmap\n"
        builder += "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
        builder += "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n"
        builder += "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n"

        let ordered = byGlyph.sorted { $0.key < $1.key }
        for chunkStart in stride(from: 0, to: ordered.count, by: 100) {
            let chunk = Array(ordered[chunkStart..<min(chunkStart + 100, ordered.count)])
            builder += String(chunk.count) + " beginbfchar\n"
            for (glyphId, text) in chunk {
                let utf16 = PdfTextString.utf16BE(text)
                builder += "<" + String(format: "%04X", glyphId) + "> <"
                    + utf16.map { String(format: "%02X", $0) }.joined() + ">\n"
            }
            builder += "endbfchar\n"
        }

        builder += "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"
        return Array(builder.utf8)
    }
}

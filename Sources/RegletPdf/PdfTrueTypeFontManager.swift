import Foundation
import RegletCore
import RegletCrypto
import RegletFonts

/// Embeds glyf-based TrueType fonts: FontFile2 + FontDescriptor (H13) as well as
/// Type0/CIDFontType2 with Identity-H, CIDToGIDMap and widths (H14), plus the
/// ToUnicode CMap (H15). CFF/OTTO and TTC are rejected by `TrueTypeFont`.
///
/// Shaping (GSUB/GPOS, phase P) is not wired up yet; embedded text is written as
/// raw glyph IDs, exactly like text without layout tables in the .NET reference.
final class PdfTrueTypeFontManager {
    private let file: PdfFileWriter
    private let resources: PdfResourceManager

    // per family the already embedded styles (compared by instance). Like the
    // .NET reference the family is matched case-insensitively.
    private var fonts: [String: [(face: FontFace, font: PdfEmbeddedFont)]] = [:]
    private var order: [PdfEmbeddedFont] = []
    private var finished = false
    /// A damaged layout table or a missing font file surfaces as a hard error; it is remembered here and
    /// rethrown by `finish()` (which runs before the file is complete).
    private var pendingLayoutError: Error?

    private let kerning: Bool
    private let ligatures: Bool

    init(_ file: PdfFileWriter, _ resources: PdfResourceManager, kerning: Bool = true, ligatures: Bool = true) {
        self.file = file
        self.resources = resources
        self.kerning = kerning
        self.ligatures = ligatures
    }

    /// Returns the embedded style of a family (deduplicated by family and style).
    /// The objects are only reserved here; `finish()` writes them with the glyphs
    /// actually used.
    func getFont(_ family: String, _ face: FontFace) -> PdfEmbeddedFont {
        let familyKey = family.lowercased()
        if fonts[familyKey] == nil { fonts[familyKey] = [] }
        if let existing = fonts[familyKey]!.first(where: { $0.face === face }) {
            return existing.font
        }

        precondition(!finished, "The embedded fonts have already been written.")

        // The empty name stands for the default font family (no family value on the run).
        // The first style of a family keeps the previous key, further ones are numbered.
        let count = fonts[familyKey]!.count
        let key = (family.isEmpty ? "default" : family) + (count == 0 ? "" : ":" + String(count))
        // A damaged GSUB/GPOS/GDEF is a hard error (like the .NET FontException), as is an installed font whose file is
        // gone; remembering it keeps every call site non-throwing.
        var font = face.info
        var layout: OpenTypeLayout?
        do {
            font = try face.font
            layout = try OpenTypeLayout.tryCreate(font)
        } catch {
            if pendingLayoutError == nil { pendingLayoutError = error }
        }
        // Reserve in the same order as the .NET reference (Type0 first) so the
        // object numbers match.
        let type0Object = file.reserveObject()
        let cidFontObject = file.reserveObject()
        let descriptorObject = file.reserveObject()
        let fontFileObject = file.reserveObject()
        let toUnicodeObject = file.reserveObject()
        let embedded = PdfEmbeddedFont(
            face: face, font: font, layout: layout,
            shaper: TextShaper(font, layout, kerning: kerning, ligatures: ligatures),
            fontFileObject: fontFileObject,
            descriptorObject: descriptorObject,
            cidFontObject: cidFontObject,
            type0Object: type0Object,
            toUnicodeObject: toUnicodeObject,
            resourceName: resources.addFont("embedded:" + key, type0Object))

        fonts[familyKey]!.append((face, embedded))
        order.append(embedded)
        return embedded
    }

    /// Writes all embedded fonts: reduced to the drawn glyphs where the license
    /// allows it (the complete file otherwise or if the reduction is not possible).
    func finish() throws {
        if finished { return }
        finished = true
        if let pendingLayoutError { throw pendingLayoutError }

        for embedded in order {
            try Self.write(file, embedded)
        }
    }

    /// Writes the objects of one embedded font (its numbers reserved before) to a new file or to an incremental update
    /// (ADR-0052, values of filled form fields): reduced to the drawn glyphs where the license allows it.
    static func write(_ file: PdfObjectSink, _ embedded: PdfEmbeddedFont) throws {
        let font = embedded.font
        let subset = embedded.face.allowsSubsetting
            ? TrueTypeSubsetter.trySubset(font, embedded.glyphs)
            : nil

        // ISO 32000-1, 9.6.4: the name of a subset starts with a six-letter tag.
        let name = subset == nil
            ? font.postScriptName
            : subsetTag(embedded.glyphs) + "+" + font.postScriptName
        try writeFontFile(file, embedded.fontFileObject, try subset ?? embedded.face.rawData)
        writeDescriptor(file, embedded.descriptorObject, font, name, embedded.fontFileObject)
        writeCidFont(
            file, embedded.cidFontObject, font, name, embedded.descriptorObject,
            subset == nil ? nil : embedded.glyphs)
        writeToUnicode(file, embedded.toUnicodeObject, toUnicodeMappings(embedded))
        writeType0(file, embedded.type0Object, name, embedded.cidFontObject, embedded.toUnicodeObject)
    }

    /// The recorded glyph texts; glyphs without a recorded text use the font's cmap.
    private static func toUnicodeMappings(_ embedded: PdfEmbeddedFont) -> [(glyphId: UInt16, text: String)] {
        var result = embedded.texts
        var missing = Set(embedded.glyphs.filter { $0 != 0 && result[$0] == nil })

        if !missing.isEmpty {
            for (codePoint, glyph) in embedded.font.enumerateMappings() {
                if missing.remove(glyph) != nil, !(0xD800...0xDFFF).contains(codePoint) {
                    result[glyph] = String(UnicodeScalar(codePoint) ?? UnicodeScalar(0xFFFD)!)
                }
                if missing.isEmpty { break }
            }
        }

        return result.sorted { $0.key < $1.key }.map { (glyphId: $0.key, text: $0.value) }
    }

    /// A deterministic six-letter tag derived from the glyph set.
    private static func subsetTag(_ glyphs: Set<UInt16>) -> String {
        var bytes = [UInt8](repeating: 0, count: glyphs.count * 2)
        var index = 0
        for glyph in glyphs.sorted() {
            bytes[index] = UInt8(glyph >> 8); index += 1
            bytes[index] = UInt8(glyph & 0xFF); index += 1
        }

        let digest = SHA256.hash(bytes)
        var result = ""
        for i in 0..<6 {
            result.append(Character(UnicodeScalar(UInt8(ascii: "A") + digest[i] % 26)))
        }
        return result
    }

    private static func writeFontFile(_ file: PdfObjectSink, _ objectNumber: Int, _ fontData: [UInt8]) throws {
        let compressed = try PdfStreamCompressor.compress(fontData)
        file.writeStreamObject(
            objectNumber, compressed, "/Filter /FlateDecode /Length1 \(fontData.count)")
    }

    private static func writeDescriptor(
        _ file: PdfObjectSink, _ objectNumber: Int, _ font: TrueTypeFont, _ name: String, _ fontFileObject: Int
    ) {
        let scale = 1000.0 / Double(font.unitsPerEm)

        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { descriptor in
                descriptor.writeName("Type"); descriptor.writeName("FontDescriptor")
                descriptor.writeName("FontName"); descriptor.writeName(name)
                descriptor.writeName("Flags"); descriptor.writeInteger(32)
                descriptor.writeName("FontBBox")
                descriptor.writeArray { box in
                    box.writeInteger(Self.scaled(font.xMin, scale))
                    box.writeInteger(Self.scaled(font.yMin, scale))
                    box.writeInteger(Self.scaled(font.xMax, scale))
                    box.writeInteger(Self.scaled(font.yMax, scale))
                }
                descriptor.writeName("ItalicAngle"); descriptor.writeInteger(0)
                descriptor.writeName("Ascent"); descriptor.writeInteger(Self.scaled(font.ascender, scale))
                descriptor.writeName("Descent"); descriptor.writeInteger(Self.scaled(font.descender, scale))
                descriptor.writeName("CapHeight"); descriptor.writeInteger(Self.scaled(font.ascender, scale))
                descriptor.writeName("StemV"); descriptor.writeInteger(80)
                descriptor.writeName("FontFile2"); descriptor.writeReference(fontFileObject)
            }
        }
    }

    private static func writeCidFont(
        _ file: PdfObjectSink, _ objectNumber: Int, _ font: TrueTypeFont, _ name: String, _ descriptorObject: Int,
        _ usedGlyphs: Set<UInt16>?
    ) {
        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { cidFont in
                cidFont.writeName("Type"); cidFont.writeName("Font")
                cidFont.writeName("Subtype"); cidFont.writeName("CIDFontType2")
                cidFont.writeName("BaseFont"); cidFont.writeName(name)
                cidFont.writeName("CIDSystemInfo")
                cidFont.writeDictionary { systemInfo in
                    systemInfo.writeName("Registry"); systemInfo.writeLiteralString("Adobe")
                    systemInfo.writeName("Ordering"); systemInfo.writeLiteralString("Identity")
                    systemInfo.writeName("Supplement"); systemInfo.writeInteger(0)
                }
                cidFont.writeName("FontDescriptor"); cidFont.writeReference(descriptorObject)
                Self.writeWidths(cidFont, font, usedGlyphs)
                cidFont.writeName("CIDToGIDMap"); cidFont.writeName("Identity")
            }
        }
    }

    private static func writeToUnicode(
        _ file: PdfObjectSink, _ objectNumber: Int, _ mappings: [(glyphId: UInt16, text: String)]
    ) {
        file.writeStreamObject(objectNumber, PdfToUnicodeCmap.build(mappings), nil)
    }

    private static func writeType0(
        _ file: PdfObjectSink, _ objectNumber: Int, _ name: String, _ cidFontObject: Int, _ toUnicodeObject: Int
    ) {
        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { type0 in
                type0.writeName("Type"); type0.writeName("Font")
                type0.writeName("Subtype"); type0.writeName("Type0")
                type0.writeName("BaseFont"); type0.writeName(name)
                type0.writeName("Encoding"); type0.writeName("Identity-H")
                type0.writeName("DescendantFonts")
                type0.writeArray { descendants in descendants.writeReference(cidFontObject) }
                type0.writeName("ToUnicode"); type0.writeReference(toUnicodeObject)
            }
        }
    }

    /// The /W array: for a subset only the used glyphs, else all glyphs. Runs of
    /// equal widths are written as `first last width`, other runs as `first [w1 w2 …]`.
    private static func writeWidths(
        _ tokens: PdfTokenWriter, _ font: TrueTypeFont, _ usedGlyphs: Set<UInt16>?
    ) {
        let scale = 1000.0 / Double(font.unitsPerEm)
        let glyphs: [Int] = usedGlyphs == nil
            ? Array(0..<font.numGlyphs)
            : usedGlyphs!.filter { Int($0) < font.numGlyphs }.map(Int.init).sorted()

        tokens.writeName("DW"); tokens.writeInteger(1000)
        tokens.writeName("W")
        tokens.writeArray { widths in
            var index = 0
            while index < glyphs.count {
                // A run of consecutive glyph IDs.
                let start = index
                while index + 1 < glyphs.count && glyphs[index + 1] == glyphs[index] + 1 {
                    index += 1
                }

                let values = (start...index).map { width(font, glyphs[$0], scale) }
                widths.writeInteger(Int64(glyphs[start]))
                if values.count > 1 && values.allSatisfy({ $0 == values[0] }) {
                    widths.writeInteger(Int64(glyphs[index]))
                    widths.writeInteger(values[0])
                } else {
                    widths.writeArray { group in
                        for value in values { group.writeInteger(value) }
                    }
                }

                index += 1
            }
        }
    }

    private static func width(_ font: TrueTypeFont, _ glyph: Int, _ scale: Double) -> Int64 {
        Int64((Double(font.advanceWidth(UInt16(glyph))) * scale).rounded(.toNearestOrAwayFromZero))
    }

    private static func scaled(_ value: Int, _ scale: Double) -> Int64 {
        Int64((Double(value) * scale).rounded(.toNearestOrAwayFromZero))
    }
}

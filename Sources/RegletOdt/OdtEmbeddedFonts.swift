import RegletCore
import RegletFonts

/// Fonts embedded in an ODT: the files go to `Fonts/` and the font declarations point to them
/// (`svg:font-face-uri`), keyed by the font name the declaration uses.
final class OdtEmbeddedFonts {
    private var paths: [String: [String]] = [:]

    func paths(of fontName: String) -> [String] { paths[fontName] ?? [] }

    /// Writes the font files into the package; nil when there is nothing to embed.
    static func embed(
        _ package: OdtPackageWriter, _ document: PortableDocument, _ fonts: FontCollection?,
        _ xmlBehavior: InvalidXmlCharacterBehavior, _ handler: UnsupportedFeatureHandler
    ) throws -> OdtEmbeddedFonts? {
        guard let fonts else { return nil }
        let faces = try FontEmbedding.select(fonts, FontUsage.families(document)) { try handler.report("ODT: " + $0) }
        if faces.isEmpty { return nil }
        let result = OdtEmbeddedFonts()
        for (index, entry) in faces.enumerated() {
            let name = try OdtFontFaces.name(entry.family, xmlBehavior)
            let path = "Fonts/font\(index + 1).ttf"
            try package.addBinaryPart(path, mediaType: "application/x-font-ttf", content: entry.face.rawData)
            result.paths[name, default: []].append(path)
        }
        return result
    }
}

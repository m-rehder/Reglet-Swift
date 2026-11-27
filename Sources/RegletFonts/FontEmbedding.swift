import RegletCore

/// Chooses the font files that DOCX and ODT embed.
package enum FontEmbedding {
    /// Every style of the used families that the collection holds and that may be embedded. The
    /// callback names the faces that are skipped because their licence forbids embedding.
    package static func select(
        _ fonts: FontCollection, _ families: [String], report: (String) throws -> Void
    ) rethrows -> [(family: String, face: FontFace)] {
        var result: [(family: String, face: FontFace)] = []
        for family in families.sorted(by: { $0.lowercased() < $1.lowercased() }) {
            for face in fonts.faces(family) {
                if face.canEmbed { result.append((family, face)) }
                else { try report("Font '\(family)' (\(face.styleName)) is not embedded: its licence does not allow it.") }
            }
        }
        return result
    }
}

import RegletCore
import RegletCrypto
import RegletFonts

/// Embeds fonts in a DOCX: `word/fontTable.xml` names them, the files are obfuscated (`.odttf`,
/// ECMA-376 Part 2, 17.8.1) with the GUID of their `w:fontKey`.
enum DocxFontEmbedding {
    static let fontTablePart = "word/fontTable.xml"
    private static let fontTableContentType = "application/vnd.openxmlformats-officedocument.wordprocessingml.fontTable+xml"
    private static let fontTableRelationship = DocxConstants.relationships + "/fontTable"
    private static let fontRelationship = DocxConstants.relationships + "/font"
    private static let obfuscatedContentType = "application/vnd.openxmlformats-officedocument.obfuscatedFont"

    /// Writes the font parts; returns false when nothing was embedded.
    static func embed(
        _ package: OpcPackageWriter, _ document: PortableDocument, _ fonts: FontCollection,
        _ nextRelationshipIndex: inout Int, _ handler: UnsupportedFeatureHandler
    ) throws -> Bool {
        if let source = document.sourcePackage, !source.isEmpty {
            // shortcut: the font table of a source package stays as it is; embedding applies to documents built in memory.
            try handler.report("DOCX: fonts are not embedded in a document that adopts a source package.")
            return false
        }
        let faces = try FontEmbedding.select(fonts, FontUsage.families(document)) { try handler.report("DOCX: " + $0) }
        if faces.isEmpty { return false }

        package.addDefault("odttf", obfuscatedContentType)
        package.addOverride("/" + fontTablePart, fontTableContentType)
        try package.addRelationship(
            DocxConstants.documentPart,
            OpcRelationship("rId\(nextRelationshipIndex)", fontTableRelationship, "fontTable.xml"))
        nextRelationshipIndex += 1

        var entries: [(family: String, face: FontFace, id: String, key: [UInt8])] = []
        for (index, entry) in faces.enumerated() {
            // Deterministic key: the same document gives the same bytes.
            let key = MD5.hash(Array("\(entry.family)|\(entry.face.postScriptName)|\(index)".utf8))
            let id = "rId\(index + 1)"
            let name = "fonts/font\(index + 1).odttf"
            try package.addBinaryPart("word/" + name, obfuscate(try entry.face.rawData, key))
            try package.addRelationship(fontTablePart, OpcRelationship(id, fontRelationship, name))
            entries.append((entry.family, entry.face, id, key))
        }

        try package.writeXmlPart(fontTablePart) { writer in
            writer.startElement("w", "fonts", DocxConstants.wordprocessingML)
            writer.namespaceDeclaration("r", DocxConstants.relationships)
            var done = Set<String>()
            for entry in entries where done.insert(entry.family.lowercased()).inserted {
                let group = entries.filter { $0.family.lowercased() == entry.family.lowercased() }
                writer.startElement("w", "font", DocxConstants.wordprocessingML)
                writer.attribute("w", "name", DocxConstants.wordprocessingML, FontFamilies.resolve(entry.family).name)
                // CT_Font: embedRegular, embedBold, embedItalic, embedBoldItalic in this order.
                for (bold, italic, element) in [
                    (false, false, "embedRegular"), (true, false, "embedBold"),
                    (false, true, "embedItalic"), (true, true, "embedBoldItalic"),
                ] {
                    guard let face = group.first(where: { $0.face.isBold == bold && $0.face.isItalic == italic }) else { continue }
                    writer.startElement("w", element, DocxConstants.wordprocessingML)
                    writer.attribute("r", "id", DocxConstants.relationships, face.id)
                    writer.attribute("w", "fontKey", DocxConstants.wordprocessingML, guidBraced(face.key))
                    writer.endElement()
                }
                writer.endElement()
            }
            writer.endElement()
        }
        return true
    }

    /// .NET `Guid(byte[]).ToString("N")`: the first three groups are little endian.
    private static func guidDigits(_ b: [UInt8]) -> String {
        let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]
        return order.map { String(format: "%02x", b[$0]) }.joined()
    }

    /// .NET `Guid.ToString("B").ToUpperInvariant()`.
    private static func guidBraced(_ b: [UInt8]) -> String {
        let d = Array(guidDigits(b).uppercased())
        func part(_ r: Range<Int>) -> String { String(d[r]) }
        return "{\(part(0..<8))-\(part(8..<12))-\(part(12..<16))-\(part(16..<20))-\(part(20..<32))}"
    }

    /// XORs the first 32 bytes with the GUID bytes in reverse order of its string form.
    static func obfuscate(_ data: [UInt8], _ key: [UInt8]) -> [UInt8] {
        let hex = Array(guidDigits(key))
        var keyBytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 {
            keyBytes[15 - index] = UInt8(String(hex[index * 2..<index * 2 + 2]), radix: 16)!
        }
        var result = data
        for index in 0..<min(32, result.count) { result[index] ^= keyBytes[index % 16] }
        return result
    }
}

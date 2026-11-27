/// The font families a document names (for embedding fonts in DOCX and ODT).
package enum FontUsage {
    /// The families of the defaults, the styles and the text runs of the body, headers and footers.
    /// shortcut: runs inside notes and text boxes are not scanned; their font is not embedded.
    package static func families(_ document: PortableDocument) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ family: String?) {
            guard let family, !family.trimmingCharacters(in: .whitespaces).isEmpty,
                  seen.insert(family.lowercased()).inserted else { return }
            result.append(family)
        }
        add(document.defaults.fontFamily)
        for style in document.styles { add(style.fontFamily) }
        for style in document.characterStyles { add(style.fontFamily) }
        for section in document.sections {
            for block in ModelRewriter.blocks(of: section) {
                let inlines = (block as? Paragraph)?.inlines ?? (block as? Heading)?.inlines ?? []
                for inline in inlines {
                    if let run = inline as? TextRun { add(run.fontFamily) }
                    else if let link = inline as? Hyperlink {
                        for case let run as TextRun in link.inlines { add(run.fontFamily) }
                    }
                }
            }
        }
        return result
    }
}

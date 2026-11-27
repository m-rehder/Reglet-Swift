import RegletCore

/// Applies a `PdfRevisionMode` to the document before it is laid out (ADR-0027).
enum PdfRevisions {
    private static let palette: [Color] = ["#C00000", "#0070C0", "#00A050", "#7030A0", "#ED7D31", "#008B8B"]
        .map { try! Color(hex: $0) }

    static func apply(_ document: PortableDocument, _ mode: PdfRevisionMode, _ limits: ResourceLimits) throws -> PortableDocument {
        // The scan recurses: the nesting limit comes first (the builder checks it again later).
        try DocumentLimits.enforce(document, limits: limits)
        if RevisionScan.collect(document).body.isEmpty { return document }
        switch mode {
        case .original:
            return try DocumentRevisions.rejectAll(document)
        case .markup:
            var colors: [String: Color] = [:]
            return try DocumentRevisions.markup(document) { run, change in
                let color: Color
                if let known = colors[change.author] {
                    color = known
                } else {
                    color = palette[colors.count % palette.count]
                    colors[change.author] = color
                }
                return change.kind == .insertion
                    ? try DocumentSearch.copy(run, run.text, underlineStyle: .single, strikethrough: run.strikethrough, color: color)
                    : try DocumentSearch.copy(run, run.text, underlineStyle: run.underlineStyle, strikethrough: .single, color: color)
            }
        case .final:
            return try DocumentRevisions.acceptAll(document)
        }
    }
}

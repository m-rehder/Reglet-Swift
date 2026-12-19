import RegletCore

/// Builds the ODT package from a `PortableDocument`.
enum OdtPackageBuilder {
    static func build(
        _ document: PortableDocument,
        _ options: OdtWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        progress: ((WriteProgress) -> Void)?,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        try DocumentLimits.enforce(document, limits: options.limits)
        try reportUnsupported(document, handler)

        let package = try OdtPackageWriter(encryption: options.encryption, invalidCharacters: options.invalidXmlCharacters)

        let images = try OdtImageResources.register(
            package, document, options.limits, isCancelled: isCancelled)
        if images.values.contains(where: { !$0.image.takesAnchorLine && $0.image.wrap != .none }) {
            try handler.report("ODT: a floating image without an anchor line is written in a paragraph of its own; LibreOffice shows that paragraph as an empty line.")
        }
        if document.sections.contains(where: { !$0.headerPushesBody }) {
            try handler.report("ODT: a header that does not push the body is not supported; LibreOffice starts the body below a header taller than the top margin.")
        }

        // AF12/AF13: re-emit unmodified, self-contained source blocks verbatim
        // and offset the generated automatic-style names above the source ones.
        let preserved = OdtPreservation.computePreservedBody(document)

        let embeddedFonts = try OdtEmbeddedFonts.embed(
            package, document, options.embeddedFonts, options.invalidXmlCharacters, handler)
        try OdtContentWriter.write(
            package, document, images, options.invalidXmlCharacters, progress: progress,
            isCancelled: isCancelled,
            preservedBlocks: preserved?.blocks,
            paragraphNameStart: preserved?.paragraphStart ?? 0,
            textNameStart: preserved?.textStart ?? 0,
            tableNameStart: preserved?.tableNameStart ?? 0,
            cellStyleStart: preserved?.cellStyleStart ?? 0,
            rowStyleStart: preserved?.rowStyleStart ?? 0,
            tableStyleStart: preserved?.tableStyleStart ?? 0,
            tableBreakStart: preserved?.tableBreakStart ?? 0,
            preservedStyles: preserved?.styleElements,
            embeddedFonts: embeddedFonts)

        // AF13: styles.xml is adopted when the model adds no named styles, the
        // defaults and the section layout/bands are unchanged; otherwise it is
        // regenerated.
        var stylesPreserved = false
        if OdtPreservation.sourceStylesPreserved(document) {
            stylesPreserved = try OdtPreservation.tryPreserveSourcePart(
                package, document, "styles.xml", autoHyphenation: options.autoHyphenation)
        }
        if !stylesPreserved {
            try OdtStylesWriter.write(package, document, images, options.invalidXmlCharacters,
                autoHyphenation: options.autoHyphenation, embeddedFonts: embeddedFonts)
        }

        try OdtMetaWriter.write(package, document, options.invalidXmlCharacters)

        // AF13: settings.xml is independent of the model, so a source one is
        // kept verbatim.
        if !(try OdtPreservation.tryPreserveSourcePart(package, document, "settings.xml")) {
            try OdtSettingsWriter.write(package, document)
        }

        // AF11: carry over source package parts the builder does not generate
        // (unknown custom parts, …) byte-identically and list them in the
        // regenerated manifest. Pictures and objects only while source XML written
        // again points to them (ADR-0036).
        let sourceXml = Array((preserved?.blocks ?? [:]).values) + (preserved?.styleElements ?? [])
        try OdtPreservation.preserveSourceParts(
            package, document, sourceXml: sourceXml, stylesFromSource: stylesPreserved, handler)

        return try package.finalize()
    }

    private static func reportUnsupported(
        _ document: PortableDocument, _ handler: UnsupportedFeatureHandler
    ) throws {
        let fieldMessages = Set(BookmarkScan.collect(document).fields.filter { OdtFields.map($0.instruction) == nil }
            .map { "ODT: the field '\($0.instruction)' is written as text; ODF has no element for it." })
        for message in fieldMessages.sorted() { try handler.report(message) }
        // A marker has one width and keeps its proportions: an arrowhead longer or shorter than wide loses that.
        if OdtShapes.enumerate(document).contains(where: { item in
            let shape = item.0
            return shape.outline != nil && (shape.kind == .line || shape.kind == .freeform)
                && ((shape.startArrow != .none && shape.startArrowLength != shape.startArrowWidth)
                    || (shape.endArrow != .none && shape.endArrowLength != shape.endArrowWidth))
        }) {
            try handler.report("ODT: the length of an arrowhead is written as its width; a LibreOffice marker keeps its proportions.")
        }
        if TableScan.enumerate(document).contains(where: { ($0.cornerRadius?.points ?? 0) > 0 }) {
            try handler.report("ODT: rounded table corners are not supported; the table is written with square corners.")
        }
        try TableScan.reportEmptyTables(document, handler, "ODT")
        if OdtForms.collect(document).contains(where: { $0.field.placeholder != nil }) {
            try handler.report("ODT: the placeholder of a form field is not written; ODF form fields have none.")
        }
        if TableScan.enumerate(document).contains(where: TableLayout.usesAutoFit) {
            try handler.report("ODT: column widths by content (AutoFit) are not supported; the columns are written equally wide.")
        }
        for (field, _) in OdtForms.collect(document) where field.required || field.fontSize != nil {
            try handler.report("ODT: 'Required' and 'FontSize' of the form field '\(field.name)' are not written (a form control has neither).")
        }
        if CommentScan.collect(document).elsewhere > 0 {
            try handler.report("ODT: a comment in a header, footer or note is not written.")
        }
        if OdtEmbeddedObjects.hasUnstorable(document) {
            try handler.report("ODT: an embedded Open XML package object cannot be stored and is not written.")
        }
        var reportedRevisions = Set<String>()
        for message in OdtRevisions.makePlan(document).messages where reportedRevisions.insert(message).inserted {
            try handler.report(message)
        }
        var sectionMessages = Set<String>()
        for section in document.sections {
            for (band, label) in [(section.header, "header"), (section.footer, "footer"),
                                  (section.firstHeader, "header"), (section.firstFooter, "footer"),
                                  (section.evenHeader, "header"), (section.evenFooter, "footer")] {
                if let band, OdtContentWriter.containsPageBreak(band.blocks) {
                    try handler.report("ODT: page breaks in the \(label) are omitted.")
                }
                if let band, OdtCharts.hasChart(band.blocks) {
                    try handler.report("ODT: a chart in the \(label) is not written.")
                }
                if let band, OdtEmbeddedObjects.has(band.blocks) {
                    try handler.report("ODT: an embedded object in the \(label) is not written.")
                }
                if let band, OdtMath.has(band.blocks) {
                    try handler.report("ODT: an equation in the \(label) is not written.")
                }
                if let band, OdtForms.hasFormField(band.blocks) {
                    try handler.report("ODT: form fields in the \(label) are not written.")
                }
            }
        }

        // A page-number start in the first section needs a block that can carry the master page (a paragraph or table
        // style). Later sections carry it on their section break.
        if document.sections.first?.pageNumberStart != nil, !OdtBreakPlan.create(document).isPageNumberStartApplied(1) {
            sectionMessages.insert("ODT: the starting page number of the first section is not rendered because it has no block that can carry it.")
        }

        for message in sectionMessages.sorted() {
            try handler.report(message)
        }

        var noteMessages = Set<String>()
        for note in NoteScan.collect(document) {
            for block in note.blocks where !(block is Paragraph) && !(block is Heading) {
                noteMessages.insert("ODT: \(type(of: block)) in a note is not rendered.")
            }
        }
        for message in noteMessages.sorted() {
            try handler.report(message)
        }

        // OF-C03: a link or a page reference whose bookmark is missing or sits in a band is written, but the jump leads
        // nowhere; Word and LibreOffice show an error for it.
        for reference in ReferenceScan.find(document) {
            try handler.report("ODT: \(reference.message)")
        }
    }
}

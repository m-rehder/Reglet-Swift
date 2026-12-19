import Foundation
import RegletCore
import RegletXml

/// Builds the DOCX OPC package from a `PortableDocument`.
enum DocxPackageBuilder {
    /// Header/footer variant in WordprocessingML.
    enum Band: Int, CaseIterable {
        case header
        case footer
        case headerFirst
        case footerFirst
        case headerEven
        case footerEven

        var isHeader: Bool {
            self == .header || self == .headerFirst || self == .headerEven
        }
        var elementName: String { isHeader ? "header" : "footer" }
        var referenceName: String { isHeader ? "headerReference" : "footerReference" }
        var type: String {
            switch self {
            case .headerFirst, .footerFirst: return "first"
            case .headerEven, .footerEven: return "even"
            default: return "default"
            }
        }
    }

    struct HeaderFooterResource {
        let partName: String
        let relationshipId: String
        let content: HeaderFooter
        let imageRelationships: [ObjectIdentifier: String]
        let hyperlinkRelationships: [String: String]
    }

    static func build(
        _ document: PortableDocument,
        _ options: DocxWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        progress: ((WriteProgress) -> Void)?,
        isCancelled: @escaping () -> Bool
    ) throws -> [UInt8] {
        try DocumentLimits.enforce(document, limits: options.limits)
        // OF-C03: an internal link or a page reference whose bookmark is missing, or that points into a header or footer,
        // is written as it is but leads nowhere. Word shows an error for it when the field is updated; the library says so
        // in the write warnings instead.
        for reference in ReferenceScan.find(document) {
            try handler.report("DOCX: \(reference.message)")
        }
        return try DocxStyleNames.with(document) {
            try buildCore(document, options, handler, progress: progress, isCancelled: isCancelled)
        }
    }

    private static func buildCore(
        _ document: PortableDocument,
        _ options: DocxWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        progress: ((WriteProgress) -> Void)?,
        isCancelled: @escaping () -> Bool
    ) throws -> [UInt8] {
        let package = OpcPackageWriter(invalidCharacters: options.invalidXmlCharacters)
        registerParts(package, macroEnabled: document.metadata.macroProject != nil)
        try registerRelationships(package)

        let customProperties = document.metadata.customProperties
        if let customProperties, !customProperties.isEmpty {
            package.addOverride(DocxConstants.customPropertiesPart, DocxConstants.customPropertiesContentType)
            try package.addRelationship(
                "", OpcRelationship(
                    "rId4", DocxConstants.customPropertiesRelationship, DocxConstants.customPropertiesPart))
        }

        let media = MediaRegistry(package, options.limits, isCancelled)
        let (bodyImages, relationshipIndexAfterImages) = try registerImages(package, document, media)
        var nextRelationshipIndex = relationshipIndexAfterImages
        let hyperlinks = try registerHyperlinks(package, document, &nextRelationshipIndex)
        let headerFooterOrder = try registerHeadersFooters(
            package, document, media, &nextRelationshipIndex)
        let headerFooters = Dictionary(
            headerFooterOrder.map { ($0.key, $0.resource) }, uniquingKeysWith: { first, _ in first })
        let charts = try registerCharts(package, document, options.invalidXmlCharacters, &nextRelationshipIndex)
        let embeddedObjects = try DocxEmbeddedObjects.register(package, document, handler, &nextRelationshipIndex)

        let xmlBehavior = options.invalidXmlCharacters
        let evenAndOddHeaders = document.sections.contains {
            $0.evenHeader != nil || $0.evenFooter != nil
        }

        // AF08: keep the source numbering definitions. The generated lists are
        // placed above the source maxima so they never collide with a preserved
        // numId/abstractNumId.
        let sourceNumbering = DocxPreservation.readSourceNumbering(document.sourcePackage)
        let firstNumId = sourceNumbering.map { $0.maxNumId + 1 } ?? 1
        let firstAbstractNumId = sourceNumbering.map { $0.maxAbstractNumId + 1 } ?? 0

        // AF06: generated drawing ids start above the source maxima, so a
        // preserved source drawing never collides with a generated one.
        let firstDrawingId = DocxPreservation.readSourceMaxDrawingId(document.sourcePackage) + 1
        let maxBookmarkId = DocxPreservation.readSourceMaxBookmarkId(document.sourcePackage)
        guard maxBookmarkId < Int(Int32.max) else {
            throw RegletError.validation("DOCX: no bookmark IDs are available.")
        }
        let context = DocxWriteContext(
            imageRelationships: bodyImages, xmlBehavior: xmlBehavior, handler: handler,
            firstNumId: firstNumId, firstDrawingId: firstDrawingId, firstBookmarkId: maxBookmarkId + 1,
            hyperlinkRelationships: hyperlinks)
        context.chartRelationships = charts
        context.objectParts = embeddedObjects
        context.characterStyles = document.characterStyles
        context.numbering = NumberingLookup(document.numbering)
        context.styles = document.styles
        context.sourceStyles = document.sourceStyles ?? []
        let bookmarks = BookmarkScan.collect(document)
        context.bookmarkRanges = bookmarks.rangeNames
        context.editableRanges = Set(options.editableRanges)
        for name in options.editableRanges.sorted() where !bookmarks.rangeNames.contains(name) {
            try handler.report("DOCX: there is no bookmark range '\(name)' to leave editable.")
        }
        context.fields = FieldContext.fromMetadata(document.metadata)
        context.fields?.bookmarks = bookmarks.texts
        context.prepareNotes(NoteScan.collect(document))
        context.prepareHeadings(document)

        if context.hasFootnotes {
            package.addOverride(DocxConstants.footnotesPart, DocxConstants.footnotesContentType)
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(
                    "rId\(nextRelationshipIndex)", DocxConstants.footnotesRelationship, "footnotes.xml"))
            nextRelationshipIndex += 1
        }
        if context.hasEndnotes {
            package.addOverride(DocxConstants.endnotesPart, DocxConstants.endnotesContentType)
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(
                    "rId\(nextRelationshipIndex)", DocxConstants.endnotesRelationship, "endnotes.xml"))
            nextRelationshipIndex += 1
        }

        let footnoteTargets = try registerNoteTargets(package, DocxConstants.footnotesPart, context.footnoteList, media)
        let endnoteTargets = try registerNoteTargets(package, DocxConstants.endnotesPart, context.endnoteList, media)

        let revisionInfo = RevisionScan.collect(document)
        DocxRevisions.prepare(context, revisionInfo)
        if revisionInfo.elsewhere > 0 {
            try handler.report("DOCX: a tracked change in a header, footer or note is not written.")
        }

        let commentInfo = CommentScan.collect(document)
        DocxComments.prepare(context, commentInfo)
        if commentInfo.elsewhere > 0 {
            try handler.report("DOCX: a comment in a header, footer or note is not written; Word has no comments there.")
        }
        try TableScan.reportEmptyTables(document, handler, "DOCX")
        let needsExtendedComments = !commentInfo.body.isEmpty && DocxComments.needsExtended(commentInfo.body)
        if !commentInfo.body.isEmpty {
            package.addOverride(DocxConstants.commentsPart, DocxConstants.commentsContentType)
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(
                    "rId\(nextRelationshipIndex)", DocxConstants.commentsRelationship, "comments.xml"))
            nextRelationshipIndex += 1
            if needsExtendedComments {
                package.addOverride(DocxConstants.commentsExtendedPart, DocxConstants.commentsExtendedContentType)
                try package.addRelationship(
                    DocxConstants.documentPart,
                    OpcRelationship(
                        "rId\(nextRelationshipIndex)", DocxConstants.commentsExtendedRelationship, "commentsExtended.xml"))
                nextRelationshipIndex += 1
            }
        }

        // AF06: compute the source blocks that may be re-emitted verbatim before
        // the body is written; relationship preservation consumes rIds, so it
        // must run before any later part registers relationships.
        let preservedBlocks = DocxPreservation.computePreservedBlocks(
            document, package, &nextRelationshipIndex,
            numberingPreserved: sourceNumbering != nil,
            stylesPreserved: DocxPreservation.sourceStylesPreserved(document),
            preservedNoteIds: context.preservedNoteIds)
        for element in preservedBlocks?.values ?? Dictionary<ObjectIdentifier, XmlElement>().values {
            for bookmark in element.descendantsAndSelf() where bookmark.name.namespace == DocxConstants.wordprocessingML
                && bookmark.name.localName == "bookmarkStart" {
                if let name = bookmark.attribute(DocxConstants.wordprocessingML, "name") {
                    context.preserveBookmarkName(name)
                }
            }
        }
        try package.writeXmlPart(DocxConstants.documentPart) { writer in
            try writeDocument(
                writer, document, context, headerFooters, preservedBlocks,
                progress: progress, isCancelled: isCancelled)
        }

        for entry in headerFooterOrder {
            let section = document.sections[entry.key.sectionIndex]
            try package.writeXmlPart(entry.resource.partName) { writer in
                try writeHeaderFooter(
                    writer, entry.resource.content, isHeader: entry.key.band.isHeader,
                    availableWidth: contentWidthTwips(section),
                    imageRelationships: entry.resource.imageRelationships,
                    hyperlinkRelationships: entry.resource.hyperlinkRelationships, context)
            }
        }

        if context.hasFootnotes {
            try package.writeXmlPart(DocxConstants.footnotesPart) { writer in
                (context.hyperlinkRelationships, context.imageRelationships) = footnoteTargets
                defer { (context.hyperlinkRelationships, context.imageRelationships) = (hyperlinks, bodyImages) }
                try DocxContentWriter.writeNotes(
                    writer, context.footnoteList, isEndnote: false, context)
            }
        }
        if context.hasEndnotes {
            try package.writeXmlPart(DocxConstants.endnotesPart) { writer in
                (context.hyperlinkRelationships, context.imageRelationships) = endnoteTargets
                defer { (context.hyperlinkRelationships, context.imageRelationships) = (hyperlinks, bodyImages) }
                try DocxContentWriter.writeNotes(
                    writer, context.endnoteList, isEndnote: true, context)
            }
        }

        if !commentInfo.body.isEmpty {
            try package.writeXmlPart(DocxConstants.commentsPart) { writer in
                try DocxComments.writeCommentsPart(writer, context, commentInfo.body)
            }
            if needsExtendedComments {
                try package.writeXmlPart(DocxConstants.commentsExtendedPart) { writer in
                    DocxComments.writeExtendedPart(writer, context, commentInfo.body)
                }
            }
        }

        // AF08: adopt the source styles when the model neither adds named styles
        // nor changes the defaults; only generated styles the source lacks by
        // w:styleId are merged in.
        if let sourceStyles = DocxPreservation.readSourceStyles(document.sourcePackage),
           document.styles.isEmpty,
           document.defaults == DocumentDefaults.default {
            try DocxPreservation.writePreservedStyles(package, document, sourceStyles, xmlBehavior)
        } else {
            try package.writeXmlPart(DocxConstants.stylesPart) { writer in
                try DocxStylesWriter.writeStyles(
                    writer, document.defaults, document.metadata.language, xmlBehavior,
                    TableScan.collectStyles(document), document.styles, document.characterStyles)
            }
        }
        // AF08: keep the source numbering and append generated definitions with
        // ids above the source maxima.
        try DocxPreservation.writeNumberingPart(
            package, context, firstAbstractNumId, sourceNumbering?.root)
        try package.writeXmlPart(DocxConstants.corePropertiesPart) { writer in
            try DocxPropertiesWriter.writeCoreProperties(writer, document.metadata, xmlBehavior)
        }
        try package.writeXmlPart(DocxConstants.appPropertiesPart) { writer in
            DocxPropertiesWriter.writeAppProperties(writer)
        }
        if let customProperties, !customProperties.isEmpty {
            try package.writeXmlPart(DocxConstants.customPropertiesPart) { writer in
                try DocxPropertiesWriter.writeCustomProperties(
                    writer, customProperties, xmlBehavior)
            }
        }
        if let customXmlParts = document.metadata.customXmlParts, !customXmlParts.isEmpty {
            try writeCustomXmlParts(package, customXmlParts, &nextRelationshipIndex)
        }
        if let macroProject = document.metadata.macroProject {
            try package.addBinaryPart(DocxConstants.vbaProjectPart, macroProject.data)
            package.addOverride("/" + DocxConstants.vbaProjectPart, DocxConstants.vbaProjectContentType)
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship("rId\(nextRelationshipIndex)", DocxConstants.vbaProjectRelationship, "vbaProject.bin"))
            nextRelationshipIndex += 1
        }
        let fontsEmbedded = try options.embeddedFonts.map {
            try DocxFontEmbedding.embed(package, document, $0, &nextRelationshipIndex, handler)
        } ?? false
        // AF08: adopt the source settings (compatibility flags, rsids, …) and
        // merge in only the elements this writer manages.
        if let sourceSettings = DocxPreservation.readSourceSettings(document.sourcePackage) {
            try DocxPreservation.mergeSettings(
                sourceSettings, evenAndOddHeaders: evenAndOddHeaders, protection: options.protection,
                variables: document.metadata.variables, xmlBehavior,
                autoHyphenation: options.autoHyphenation, hyphenationZone: options.hyphenationZone,
                addParagraphSpacing: document.defaults.addParagraphSpacing)
            try package.addBinaryPart(
                DocxConstants.settingsPart, try TemplatePackage.saveXml(sourceSettings))
        } else {
            try package.writeXmlPart(DocxConstants.settingsPart) { writer in
                try DocxSettingsWriter.writeSettings(
                    writer, evenAndOddHeaders: evenAndOddHeaders, protection: options.protection,
                    variables: document.metadata.variables, xmlBehavior,
                    autoHyphenation: options.autoHyphenation, hyphenationZone: options.hyphenationZone,
                    embedFonts: fontsEmbedded, addParagraphSpacing: document.defaults.addParagraphSpacing)
            }
        }

        // AF05: carry over source package parts the builder does not generate
        // (comments, theme, glossary, embeddings, unknown custom parts, …) so
        // they survive a read→write round trip.
        try DocxPreservation.preserveSourceParts(package, document, handler)

        return try package.finalize()
    }

    private static func registerParts(_ package: OpcPackageWriter, macroEnabled: Bool) {
        package.addOverride(
            DocxConstants.documentPart,
            macroEnabled ? DocxConstants.macroEnabledDocumentContentType : DocxConstants.documentContentType)
        package.addOverride(DocxConstants.stylesPart, DocxConstants.stylesContentType)
        package.addOverride(DocxConstants.numberingPart, DocxConstants.numberingContentType)
        package.addOverride(DocxConstants.settingsPart, DocxConstants.settingsContentType)
        package.addOverride(DocxConstants.corePropertiesPart, DocxConstants.corePropertiesContentType)
        package.addOverride(DocxConstants.appPropertiesPart, DocxConstants.appPropertiesContentType)
    }

    private static func registerRelationships(_ package: OpcPackageWriter) throws {
        try package.addRelationship(
            "", OpcRelationship(
                "rId1", DocxConstants.officeDocumentRelationship, DocxConstants.documentPart))
        try package.addRelationship(
            "", OpcRelationship(
                "rId2", DocxConstants.corePropertiesRelationship, DocxConstants.corePropertiesPart))
        try package.addRelationship(
            "", OpcRelationship(
                "rId3", DocxConstants.appPropertiesRelationship, DocxConstants.appPropertiesPart))

        try package.addRelationship(
            DocxConstants.documentPart,
            OpcRelationship("rId1", DocxConstants.stylesRelationship, "styles.xml"))
        try package.addRelationship(
            DocxConstants.documentPart,
            OpcRelationship("rId2", DocxConstants.numberingRelationship, "numbering.xml"))
        try package.addRelationship(
            DocxConstants.documentPart,
            OpcRelationship("rId3", DocxConstants.settingsRelationship, "settings.xml"))
    }

    static func contentWidthTwips(_ section: Section) -> Int64 {
        let landscape = section.orientation == .landscape
        let width = landscape ? section.pageSize.height : section.pageSize.width
        return DocxXml.twips(width) - DocxXml.twips(section.margins.left) - DocxXml.twips(section.margins.right)
    }

    private static func writeDocument(
        _ writer: XmlWriter,
        _ document: PortableDocument,
        _ context: DocxWriteContext,
        _ headerFooters: [BandKey: HeaderFooterResource],
        _ preservedBlocks: [ObjectIdentifier: XmlElement]?,
        progress: ((WriteProgress) -> Void)?,
        isCancelled: () -> Bool
    ) throws {
        writer.startElement("w", "document", DocxConstants.wordprocessingML)
        DocxConstants.writeCompatibilityNamespaces(writer)
        writer.startElement("w", "body", DocxConstants.wordprocessingML)

        for sectionIndex in 0..<document.sections.count {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            let section = document.sections[sectionIndex]
            let availableWidth = contentWidthTwips(section)
            if !section.headerPushesBody {
                try context.handler.report(
                    "DOCX: a header that does not push the body is not supported; Word starts the body below a header taller than the top margin.")
            }
            for block in section.blocks {
                // AF06: re-emit an unmodified, self-contained source block
                // verbatim (keeps unmodelled XML); everything else is generated.
                if let sourceElement = preservedBlocks?[ObjectIdentifier(block)] {
                    sourceElement.writeXml(writer)
                } else {
                    try DocxContentWriter.writeBlock(
                        writer, block, availableWidth: availableWidth, context)
                }
            }

            progress?(WriteProgress(step: "section", completed: sectionIndex + 1, total: document.sections.count))

            if sectionIndex < document.sections.count - 1 {
                // The paragraph that carries the section end is as small as Word allows; the PDF sets the same height.
                writer.startElement("w", "p", DocxConstants.wordprocessingML)
                writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
                writeClosingSpacing(writer)
                writeSectionProperties(writer, section, sectionIndex, headerFooters)
                writer.endElement()
                writer.endElement()
            }
        }

        // A body that ends with a table gets its closing paragraph here; Word would add one in the default formatting.
        let lastBlocks = document.sections[document.sections.count - 1].blocks
        if !lastBlocks.isEmpty, !ClosingParagraph.endsWithParagraph(lastBlocks, inBand: false) {
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            writeClosingSpacing(writer)
            writer.endElement()
            writer.endElement()
        }

        writeSectionProperties(
            writer, document.sections[document.sections.count - 1],
            document.sections.count - 1, headerFooters)

        writer.endElement()
        writer.endElement()
    }

    /// The spacing of `ClosingParagraph`: no space before or after, a line of one twip.
    static func writeClosingSpacing(_ writer: XmlWriter) {
        writer.startElement("w", "spacing", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "before", "0")
        DocxXml.wAttribute(writer, "after", "0")
        DocxXml.wAttribute(writer, "line", String(ClosingParagraph.lineTwips))
        DocxXml.wAttribute(writer, "lineRule", "exact")
        writer.endElement()
    }

    static func writeSectionProperties(
        _ writer: XmlWriter,
        _ section: Section,
        _ sectionIndex: Int,
        _ headerFooters: [BandKey: HeaderFooterResource]
    ) {
        let landscape = section.orientation == .landscape
        let width = landscape ? section.pageSize.height : section.pageSize.width
        let height = landscape ? section.pageSize.width : section.pageSize.height

        writer.startElement("w", "sectPr", DocxConstants.wordprocessingML)

        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .header)
        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .headerFirst)
        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .headerEven)
        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .footer)
        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .footerFirst)
        writeHeaderFooterReference(writer, headerFooters, sectionIndex, .footerEven)

        if section.startType != .nextPage {
            writer.startElement("w", "type", DocxConstants.wordprocessingML)
            let value: String
            switch section.startType {
            case .continuous: value = "continuous"
            case .oddPage: value = "oddPage"
            case .evenPage: value = "evenPage"
            case .nextPage: value = "nextPage"
            }
            DocxXml.wAttribute(writer, "val", value)
            writer.endElement()
        }

        writer.startElement("w", "pgSz", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "w", DocxXml.twips(width))
        DocxXml.wAttribute(writer, "h", DocxXml.twips(height))
        if landscape {
            DocxXml.wAttribute(writer, "orient", "landscape")
        }
        writer.endElement()

        writer.startElement("w", "pgMar", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "top", DocxXml.twips(section.margins.top))
        DocxXml.wAttribute(writer, "right", DocxXml.twips(section.margins.right))
        DocxXml.wAttribute(writer, "bottom", DocxXml.twips(section.margins.bottom))
        DocxXml.wAttribute(writer, "left", DocxXml.twips(section.margins.left))
        DocxXml.wAttribute(writer, "header", DocxXml.twips(section.headerDistance ?? Typography.headerFooterDistance))
        DocxXml.wAttribute(writer, "footer", DocxXml.twips(section.footerDistance ?? Typography.headerFooterDistance))
        DocxXml.wAttribute(writer, "gutter", Int64(0))
        writer.endElement()

        if let borders = section.pageBorders, !borders.isEmpty {
            writer.startElement("w", "pgBorders", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "offsetFrom", "text")
            let space = Int64(min(31, max(0, (borders.offset?.points ?? 24).rounded())))
            for (side, border) in [("top", borders.top), ("left", borders.left),
                                   ("bottom", borders.bottom), ("right", borders.right)] {
                writer.startElement("w", side, DocxConstants.wordprocessingML)
                if let border, border.style != .none {
                    DocxXml.wAttribute(writer, "val", DocxContentWriter.borderValue(border.style))
                    DocxXml.wAttribute(writer, "sz", DocxXml.eighthPoints(border.width))
                    DocxXml.wAttribute(writer, "space", space)
                    DocxXml.wAttribute(writer, "color", DocxXml.hexColor(border.color))
                } else {
                    DocxXml.wAttribute(writer, "val", "nil")
                }
                writer.endElement()
            }
            writer.endElement()
        }

        if let numbering = section.lineNumbering {
            writer.startElement("w", "lnNumType", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "countBy", String(numbering.countBy))
            DocxXml.wAttribute(writer, "start", String(numbering.start))
            DocxXml.wAttribute(writer, "distance", DocxXml.twips(numbering.distance))
            let restart: String
            switch numbering.restart {
            case .continuous: restart = "continuous"
            case .newPage: restart = "newPage"
            case .newSection: restart = "newSection"
            }
            DocxXml.wAttribute(writer, "restart", restart)
            writer.endElement()
        }

        if section.pageNumberStart != nil || section.pageNumberFormat != nil {
            writer.startElement("w", "pgNumType", DocxConstants.wordprocessingML)
            if let format = section.pageNumberFormat {
                DocxXml.wAttribute(writer, "fmt", DocxNumberingWriter.numberFormatName(format))
            }
            if let pageNumberStart = section.pageNumberStart {
                DocxXml.wAttribute(writer, "start", String(pageNumberStart))
            }
            writer.endElement()
        }

        if let columns = section.textColumns, columns > 1 {
            writer.startElement("w", "cols", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "num", Int64(columns))
            writer.endElement()
        }

        if section.firstHeader != nil || section.firstFooter != nil {
            DocxXml.empty(writer, "titlePg")
        }

        writer.endElement()
    }

    private static func writeHeaderFooterReference(
        _ writer: XmlWriter,
        _ headerFooters: [BandKey: HeaderFooterResource],
        _ sectionIndex: Int,
        _ band: Band
    ) {
        guard let resource = headerFooters[BandKey(sectionIndex: sectionIndex, band: band)] else { return }
        writer.startElement("w", band.referenceName, DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", band.type)
        writer.attribute("r", "id", DocxConstants.relationships, resource.relationshipId)
        writer.endElement()
    }

    private static func writeHeaderFooter(
        _ writer: XmlWriter,
        _ content: HeaderFooter,
        isHeader: Bool,
        availableWidth: Int64,
        imageRelationships: [ObjectIdentifier: String],
        hyperlinkRelationships: [String: String],
        _ context: DocxWriteContext
    ) throws {
        writer.startElement("w", isHeader ? "hdr" : "ftr", DocxConstants.wordprocessingML)
        DocxConstants.writeCompatibilityNamespaces(writer)

        // Images reference the media via the relationships of their own part;
        // page breaks cannot be represented in the header/footer and are
        // reported.
        let bodyImages = context.imageRelationships
        let bodyHyperlinks = context.hyperlinkRelationships
        context.bandName = isHeader ? "header" : "footer"
        context.imageRelationships = imageRelationships
        context.hyperlinkRelationships = hyperlinkRelationships
        let scope = context.spacing.enterCompact()
        for block in content.blocks {
            try DocxContentWriter.writeBlock(
                writer, block, availableWidth: availableWidth, context)
        }
        _ = scope

        context.bandName = nil
        context.imageRelationships = bodyImages
        context.hyperlinkRelationships = bodyHyperlinks

        // ECMA-376 requires that a header/footer ends with a paragraph (even if
        // it is empty or ends with a table); otherwise Word reports a repair.
        if !ClosingParagraph.endsWithParagraph(content.blocks, inBand: true) {
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            if !content.blocks.isEmpty {
                // The paragraph exists only for the schema: without height it adds nothing under a table, as in the PDF.
                writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
                writeClosingSpacing(writer)
                writer.endElement()
            }
            writer.endElement()
        }

        writer.endElement()
    }

    // MARK: - Images and hyperlinks

    struct BandKey: Hashable, Comparable {
        let sectionIndex: Int
        let band: Band

        static func < (lhs: BandKey, rhs: BandKey) -> Bool {
            lhs.sectionIndex == rhs.sectionIndex
                ? lhs.band.rawValue < rhs.band.rawValue
                : lhs.sectionIndex < rhs.sectionIndex
        }
    }

    /// An image under `word/media`; `target` is relative to `word/`.
    struct MediaPart {
        let partName: String
        let target: String
    }

    /// Stores each image exactly once under `word/media`, even if it appears in
    /// the body and occurs in several headers/footers.
    final class MediaRegistry {
        private let package: OpcPackageWriter
        private let limits: ResourceLimits
        private let isCancelled: () -> Bool
        private var parts: [ObjectIdentifier: MediaPart] = [:]

        init(_ package: OpcPackageWriter, _ limits: ResourceLimits, _ isCancelled: @escaping () -> Bool) {
            self.package = package
            self.limits = limits
            self.isCancelled = isCancelled
        }

        func getOrAdd(_ image: ImageBlock) throws -> MediaPart {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            if let existing = parts[ObjectIdentifier(image)] {
                return existing
            }

            try ImageGuard.check(image, limits: limits)
            let index = parts.count + 1
            let (fileExtension, contentType): (String, String)
            switch image.mediaType {
            case .svg: (fileExtension, contentType) = ("svg", DocxConstants.svgContentType)
            case .png: (fileExtension, contentType) = ("png", DocxConstants.pngContentType)
            case .jpeg: (fileExtension, contentType) = ("jpeg", DocxConstants.jpegContentType)
            }
            let part = MediaPart(
                partName: "word/media/image\(index).\(fileExtension)",
                target: "media/image\(index).\(fileExtension)")

            package.addDefault(fileExtension, contentType)
            try package.addBinaryPart(part.partName, image.data)
            parts[ObjectIdentifier(image)] = part
            return part
        }
    }

    /// A chart part and a relationship for every chart of the body (ADR-0025).
    private static func registerCharts(
        _ package: OpcPackageWriter, _ document: PortableDocument, _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ relationshipIndex: inout Int
    ) throws -> [ObjectIdentifier: String] {
        var relationships: [ObjectIdentifier: String] = [:]
        var number = 0
        for chart in document.sections.flatMap({ BlockScan.enumerate($0.blocks) as [Chart] }) {
            number += 1
            let partName = "word/charts/chart\(number).xml"
            package.addOverride("/" + partName, DocxCharts.chartContentType)
            let relationshipId = "rId\(relationshipIndex)"
            relationshipIndex += 1
            try package.addRelationship(
                DocxConstants.documentPart,
                OpcRelationship(relationshipId, DocxCharts.chartRelationship, "charts/chart\(number).xml"))
            relationships[ObjectIdentifier(chart)] = relationshipId
            try package.writeXmlPart(partName) { try DocxCharts.writePart($0, chart, xmlBehavior) }
        }
        return relationships
    }

    private static func registerImages(
        _ package: OpcPackageWriter, _ document: PortableDocument, _ media: MediaRegistry
    ) throws -> ([ObjectIdentifier: String], Int) {
        var relationshipIndex = 4 // rId1 = styles, rId2 = numbering, rId3 = settings
        let relationships = try registerImageRelationships(
            package, DocxConstants.documentPart,
            document.sections.flatMap { DocxContentWriter.enumerateImages($0.blocks) },
            media, &relationshipIndex)
        return (relationships, relationshipIndex)
    }

    /// Creates exactly one relationship to its media part for each image of a part.
    private static func registerImageRelationships(
        _ package: OpcPackageWriter,
        _ sourcePart: String,
        _ images: [ImageBlock],
        _ media: MediaRegistry,
        _ relationshipIndex: inout Int
    ) throws -> [ObjectIdentifier: String] {
        var relationships: [ObjectIdentifier: String] = [:]
        // An SVG's raster fallback is a media part of its own.
        for image in images.flatMap({ [$0] + ($0.rasterFallback.map { [$0] } ?? []) }) {
            let key = ObjectIdentifier(image)
            if relationships[key] != nil { continue }
            let part = try media.getOrAdd(image)
            let relationshipId = "rId\(relationshipIndex)"
            relationshipIndex += 1
            try package.addRelationship(
                sourcePart, OpcRelationship(relationshipId, DocxConstants.imageRelationship, part.target))
            relationships[key] = relationshipId
        }
        return relationships
    }

    private static func registerHeadersFooters(
        _ package: OpcPackageWriter,
        _ document: PortableDocument,
        _ media: MediaRegistry,
        _ relationshipIndex: inout Int
    ) throws -> [(key: BandKey, resource: HeaderFooterResource)] {
        var resources: [(key: BandKey, resource: HeaderFooterResource)] = []
        var headerIndex = 0
        var footerIndex = 0
        var defaultHeaderSeen = false
        var defaultFooterSeen = false
        let emptyBand = HeaderFooter(blocks: [])
        // Word's even-page setting is document-wide: a section without an even band would show
        // nothing on its even pages instead of its default band.
        let evenAndOdd = document.sections.contains { $0.evenHeader != nil || $0.evenFooter != nil }

        for sectionIndex in 0..<document.sections.count {
            let section = document.sections[sectionIndex]

            // A section without a headerReference inherits the previous
            // section's header in Word. If an earlier section has one, this one
            // gets an empty one.
            let header = section.header ?? (defaultHeaderSeen ? emptyBand : nil)
            defaultHeaderSeen = defaultHeaderSeen || section.header != nil
            try registerBand(
                package, &resources, media, sectionIndex, .header, header, &headerIndex, &relationshipIndex)
            try registerBand(
                package, &resources, media, sectionIndex, .headerFirst, section.firstHeader,
                &headerIndex, &relationshipIndex)
            try registerBand(
                package, &resources, media, sectionIndex, .headerEven, section.evenHeader ?? (evenAndOdd ? header : nil),
                &headerIndex, &relationshipIndex)

            let footer = section.footer ?? (defaultFooterSeen ? emptyBand : nil)
            defaultFooterSeen = defaultFooterSeen || section.footer != nil
            try registerBand(
                package, &resources, media, sectionIndex, .footer, footer, &footerIndex, &relationshipIndex)
            try registerBand(
                package, &resources, media, sectionIndex, .footerFirst, section.firstFooter,
                &footerIndex, &relationshipIndex)
            try registerBand(
                package, &resources, media, sectionIndex, .footerEven, section.evenFooter ?? (evenAndOdd ? footer : nil),
                &footerIndex, &relationshipIndex)
        }

        return resources
    }

    private static func registerBand(
        _ package: OpcPackageWriter,
        _ resources: inout [(key: BandKey, resource: HeaderFooterResource)],
        _ media: MediaRegistry,
        _ sectionIndex: Int,
        _ band: Band,
        _ content: HeaderFooter?,
        _ index: inout Int,
        _ relationshipIndex: inout Int
    ) throws {
        guard let content else { return }

        index += 1
        let elementName = band.elementName
        let partName = "word/\(elementName)\(index).xml"
        package.addOverride(
            partName, elementName == "header"
                ? DocxConstants.headerContentType : DocxConstants.footerContentType)
        let relationshipId = "rId\(relationshipIndex)"
        relationshipIndex += 1
        try package.addRelationship(
            DocxConstants.documentPart,
            OpcRelationship(
                relationshipId,
                elementName == "header"
                    ? DocxConstants.headerRelationship : DocxConstants.footerRelationship,
                "\(elementName)\(index).xml"))
        // The part has relationships of its own, with IDs from rId1.
        var bandRelationshipIndex = 1
        let images = try registerImageRelationships(
            package, partName, DocxContentWriter.enumerateImages(content.blocks), media, &bandRelationshipIndex)
        let hyperlinks = try registerHyperlinkRelationships(
            package, partName, DocxContentWriter.enumerateHyperlinks(content.blocks), &bandRelationshipIndex)
        resources.append((
            key: BandKey(sectionIndex: sectionIndex, band: band),
            resource: HeaderFooterResource(
                partName: partName, relationshipId: relationshipId, content: content,
                imageRelationships: images, hyperlinkRelationships: hyperlinks)))
    }

    private static func registerHyperlinks(
        _ package: OpcPackageWriter,
        _ document: PortableDocument,
        _ relationshipIndex: inout Int
    ) throws -> [String: String] {
        try registerHyperlinkRelationships(
            package, DocxConstants.documentPart,
            document.sections.flatMap { DocxContentWriter.enumerateHyperlinks($0.blocks) }, &relationshipIndex)
    }

    private static func registerHyperlinkRelationships(
        _ package: OpcPackageWriter, _ sourcePart: String, _ targets: [String], _ relationshipIndex: inout Int
    ) throws -> [String: String] {
        var relationships: [String: String] = [:]
        for target in targets {
            // "#name" jumps to a bookmark (w:anchor) and needs no relationship.
            if relationships[target] != nil || DocxContentWriter.isInternalTarget(target) { continue }
            let relationshipId = "rId\(relationshipIndex)"
            relationshipIndex += 1
            try package.addRelationship(
                sourcePart, OpcRelationship(relationshipId, DocxConstants.hyperlinkRelationship, target, "External"))
            relationships[target] = relationshipId
        }
        return relationships
    }

    /// The links and images of the notes; a notes part has relationships of its own.
    private static func registerNoteTargets(
        _ package: OpcPackageWriter, _ partName: String, _ notes: [(id: Int, note: Footnote)], _ media: MediaRegistry
    ) throws -> (hyperlinks: [String: String], images: [ObjectIdentifier: String]) {
        var relationshipIndex = 1
        let blocks = notes.flatMap(\.note.blocks)
        let links = try registerHyperlinkRelationships(
            package, partName, DocxContentWriter.enumerateHyperlinks(blocks), &relationshipIndex)
        // Only the images in the text: an image block in a note is not written (writeNoteBlocks reports it).
        let images = DocxContentWriter.enumerateImages(blocks.filter { $0 is Paragraph || $0 is Heading })
        return (links, try registerImageRelationships(package, partName, images, media, &relationshipIndex))
    }
}

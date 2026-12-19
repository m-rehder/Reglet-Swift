import Foundation
import RegletCore
import RegletCrypto
import RegletFonts

/// Builds a PDF 1.7 from a `PortableDocument`: page tree, resources, fonts and
/// the block layout.
enum PdfDocumentBuilder {
    /// Page numbers a previous layout pass determined (table of contents, total
    /// page count, bookmark pages) and the collectors the current pass fills.
    struct LayoutPass {
        var tocPages: [Int]?
        var totalPages: Int?
        var bookmarkPages: [String: Int]?
        /// Whether the current pass records TOC heading pages (needs a TOC).
        var collectToc = false
        /// Whether the current pass records bookmark pages (needs PAGEREF).
        var collectBookmarks = false

        static let none = LayoutPass()
    }

    /// The outcome of one layout pass: page count plus the collected TOC and
    /// bookmark pages.
    struct PassResult {
        var count: Int
        var collectedTocPages: [Int]
        var collectedBookmarks: [String: Int]
    }

    static func build(
        _ document: PortableDocument, _ output: PdfFileWriter, _ options: PdfWriteOptions,
        _ handler: UnsupportedFeatureHandler, isCancelled: () -> Bool
    ) throws -> Int {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        try DocumentLimits.enforce(document, limits: options.limits)

        if options.pdfA == .pdfA2b, let attachments = options.attachments, !attachments.isEmpty {
            throw RegletError.invalidArgument(
                "Attachments are not allowed in PDF/A-2; use PDF/A-3 instead.")
        }

        if options.pdfA != .none, options.encryption != nil {
            throw RegletError.invalidArgument(
                "PDF/A requires an unencrypted document; encryption and PDF/A cannot be combined.")
        }

        if options.signature != nil, options.encryption != nil {
            throw RegletError.invalidArgument(
                "A signed document cannot be encrypted; the signature covers the plain bytes.")
        }
        try options.signature?.validate()

        // OF-C03: an internal link whose bookmark is absent or sits in a header/footer is drawn without a working
        // destination; the reader of the PDF cannot jump, so say so. A page reference is reported by the layout, which knows
        // the pages of the bookmarks.
        for reference in ReferenceScan.find(document, bandBookmarksAreTargets: true)
        where reference.kind == .link || reference.kind == .fieldReference {
            try handler.report("PDF: \(reference.message)")
        }

        // The table of contents, the total page count (NUMPAGES) and page
        // references (PAGEREF) need numbers that only a layout pass knows; the
        // iteration stabilises the layout.
        let bands = bands(document, options)
        let needsToc = TableOfContentsScan.contains(document)
        let generalFields = BookmarkScan.collect(document.sections.map(\.blocks) + bands.map(\.blocks)).fields
        let needsGeneralPageCount = generalFields.contains {
            $0.result == nil && $0.instruction.range(of: "NUMPAGES", options: .caseInsensitive) != nil
        }
        let needsPageCount = bands.contains { containsInline($0.blocks, PageCountField.self) }
            || document.sections.contains { containsInline($0.blocks, PageCountField.self) }
            || needsGeneralPageCount
        let needsPageRefs = bands.contains { containsInline($0.blocks, PageRefField.self) }
            || document.sections.contains { containsInline($0.blocks, PageRefField.self) }
            || FigureIndexScan.hasListBlock(document)

        if needsToc || needsPageCount || needsPageRefs {
            var pages: [Int]?
            var totalPages: Int?
            var bookmarkPages: [String: Int]?
            var lastCount = 0
            for pass in 0..<3 {
                // The first pass only counts, its output is never read. A later pass works with the numbers the final
                // pass would get, so once they turn out stable its output is the document: it is kept in memory, and
                // the document is laid out twice instead of three times (a signature needs the final pass of its own).
                let speculative = pass > 0 && options.signature == nil
                let file = PdfFileWriter(counting: !speculative)
                let passHandler = handler.fork()
                let result = try buildCore(
                    document, file, options,
                    passHandler,
                    isCancelled,
                    LayoutPass(
                        tocPages: needsToc ? pages : nil,
                        totalPages: needsPageCount ? (totalPages ?? 0) : nil,
                        bookmarkPages: needsPageRefs ? bookmarkPages : nil,
                        collectToc: needsToc,
                        collectBookmarks: needsPageRefs),
                    final: false, expectedPages: lastCount)

                let stable = (!needsToc || (pages != nil && pages! == result.collectedTocPages))
                    && (!needsPageCount || totalPages == result.count)
                    && (!needsPageRefs || (bookmarkPages != nil && sameBookmarkPages(bookmarkPages!, result.collectedBookmarks)))
                if stable && speculative {
                    handler.adopt(passHandler)
                    output.adopt(file)
                    return result.count
                }
                lastCount = result.count
                if needsToc { pages = result.collectedTocPages }
                if needsPageCount { totalPages = result.count }
                if needsPageRefs { bookmarkPages = result.collectedBookmarks }
                if stable { break }
            }

            return try buildCore(
                document, output, options, handler, isCancelled,
                LayoutPass(
                    tocPages: pages, totalPages: totalPages, bookmarkPages: bookmarkPages),
                final: true, expectedPages: lastCount).count
        }

        return try buildCore(document, output, options, handler, isCancelled, .none, final: true).count
    }

    private static func sameBookmarkPages(_ previous: [String: Int], _ current: [String: Int]) -> Bool {
        previous.count == current.count
            && current.allSatisfy { previous[$0.key] == $0.value }
    }

    /// All headers and footers of the sections and the page template.
    private static func bands(_ document: PortableDocument, _ options: PdfWriteOptions) -> [HeaderFooter] {
        var result: [HeaderFooter] = []
        if let header = options.pageTemplate?.header { result.append(header) }
        if let footer = options.pageTemplate?.footer { result.append(footer) }
        for section in document.sections {
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter] {
                if let band { result.append(band) }
            }
        }
        return result
    }

    /// Whether an inline of type `T` occurs in the blocks (recursively).
    private static func containsInline<T: Inline>(_ blocks: [Block], _ type: T.Type) -> Bool {
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                if containsInline(paragraph.inlines, type) { return true }
            case let heading as Heading:
                if containsInline(heading.inlines, type) { return true }
            case let list as ListBlock:
                if list.items.contains(where: { containsInline($0.blocks, type) }) { return true }
            case let table as TableBlock:
                if table.rows.contains(where: { $0.cells.contains { containsInline($0.blocks, type) } }) {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    private static func containsInline<T: Inline>(_ inlines: [Inline], _ type: T.Type) -> Bool {
        inlines.contains { inline in
            if inline is T { return true }
            if let hyperlink = inline as? Hyperlink { return containsInline(hyperlink.inlines, type) }
            return false
        }
    }

    private static func buildCore(
        _ document: PortableDocument, _ file: PdfFileWriter, _ options: PdfWriteOptions,
        _ handler: UnsupportedFeatureHandler, _ isCancelled: () -> Bool, _ pass: LayoutPass, final: Bool,
        expectedPages: Int = 0
    ) throws -> PassResult {
        // BJ02: the signature field and the signature dictionary (with the placeholders).
        let signature = try final ? options.signature.map { try PdfSignatureWriter(file, $0) } : nil
        let catalogObject = file.reserveObject()
        let pagesObject = file.reserveObject()
        let infoObject = file.reserveObject()
        let resourcesObject = file.reserveObject()
        let metadataObject = file.reserveObject()

        // Phase AD (AD02): encryption with AES-256 (revision 6). The document ID takes
        // part in the key derivation and is written into the trailer; the /Encrypt
        // dictionary itself stays unencrypted.
        var security: PdfStandardSecurity?
        var encryptObject = -1
        var idOriginal: [UInt8]?
        var idChanging: [UInt8]?
        if let encryption = options.encryption {
            idOriginal = SecureRandom.bytes(16)
            idChanging = SecureRandom.bytes(16)
            encryptObject = file.reserveObject()
            let created = try PdfStandardSecurity.create(
                encryption.userPassword, encryption.ownerPassword, encryption.permissions)
            security = created
            file.enableEncryption(created, encryptObjectNumber: encryptObject)
        }

        let resources = PdfResourceManager()

        // Watermark transparency (S04) as a graphics state (ca/CA).
        var watermarkExtGState: String?
        if let watermark = options.pageTemplate?.watermark {
            let extGStateObject = file.reserveObject()
            file.writeObject(extGStateObject) { tokens in
                tokens.writeDictionary { state in
                    state.writeName("Type"); state.writeName("ExtGState")
                    state.writeName("ca"); state.writeNumber(watermark.opacity)
                    state.writeName("CA"); state.writeNumber(watermark.opacity)
                }
            }
            watermarkExtGState = resources.addExtGState("Watermark", extGStateObject)
        }

        let standardFonts = PdfStandardFontManager(file, resources)
        let allFonts = try mergeFonts(options)
        let embeddedFonts = PdfTrueTypeFontManager(file, resources, kerning: options.kerning, ligatures: options.ligatures)
        let fontCatalog = PdfFontCatalog(
            standardFonts, embeddedFonts: embeddedFonts, embeddedSources: allFonts?.filtered { $0.canEmbed },
            requireEmbeddedFonts: options.pdfA != .none,
            defaultFamily: document.defaults.fontFamily,
            restrictedFonts: allFonts?.filtered { !$0.canEmbed },
            handler: handler,
            requireGlyphs: options.pdfUA)

        // Headers, footers and page decoration are drawn on every page; their
        // warnings are collected here and reported once each.
        let pageHandler = UnsupportedFeatureHandler(handler.behavior)

        let images = PdfImageManager(file, resources, options.limits, handler: handler, pdfA: options.pdfA != .none)
        var pictureExtGState: String?
        var pictureImage: ImageBlock?
        var pictureHandle: PdfImageHandle?
        if let picture = options.pageTemplate?.pictureWatermark {
            let stateObject = file.reserveObject()
            file.writeObject(stateObject) { tokens in
                tokens.writeDictionary { state in
                    state.writeName("Type"); state.writeName("ExtGState")
                    state.writeName("ca"); state.writeNumber(picture.opacity)
                    state.writeName("CA"); state.writeNumber(picture.opacity)
                }
            }
            pictureExtGState = resources.addExtGState("PictureWatermark", stateObject)
            if picture.mediaType == .svg {
                try handler.report("PDF: an SVG picture watermark is not supported; use PNG or JPEG.")
            } else {
                let image = try ImageBlock(picture.data, mediaType: picture.mediaType)
                pictureImage = image
                pictureHandle = try images.getImage(image)
            }
        }

        let structure = PdfStructureTree(file)
        let outline = PdfOutline(file)
        let renderer = PdfPageRenderer(
            file, resources, fontCatalog, structure, pagesObject, resourcesObject,
            PdfPageDecoration(
                template: options.pageTemplate, watermarkExtGState: watermarkExtGState,
                pictureExtGState: pictureExtGState, picture: pictureHandle, pictureImage: pictureImage,
                handler: pageHandler))
        renderer.totalPages = pass.totalPages
        renderer.signatureWidget = signature?.fieldObject
        renderer.pdfAnnotations = options.annotations ?? []
        renderer.writeAnnotationAppearances = options.pdfA != .none
        renderer.writeComments = options.comments == .annotations
        let forms = PdfFormWriter(file, fontCatalog, resourcesObject, pageHandler, pdfA: options.pdfA != .none)
        renderer.forms = forms

        let fields = PdfFieldContext(
            document.metadata, pass.bookmarkPages, pass.collectBookmarks ? [:] : nil,
            bandBookmarks: ReferenceScan.bandOnlyBookmarks(document))
        fields.context.bookmarks = BookmarkScan.collect(document).texts
        fields.lists = FigureIndexScan.hasListBlock(document) ? PdfListMarks.collect(document) : nil
        let headings = HeadingScan.collect(document, maxLevel: 6)
        let blocks = PdfBlockRenderer(
            renderer, images, handler, outline, headings, pass.tocPages,
            pass.collectToc ? [] : nil, fields: fields, hyphenation: options.hyphenation,
            applyDefaults: document.sourcePackage == nil)
        let bandBlocks = PdfBlockRenderer(
            renderer, images, pageHandler, outline, [], fields: fields, hyphenation: options.hyphenation, band: true,
            applyDefaults: document.sourcePackage == nil)
        blocks.numbering = NumberingLookup(document.numbering)
        bandBlocks.numbering = blocks.numbering
        let sourceStyles = document.sourceStyles ?? []
        if let progress = options.progress {
            // Total is the page count of the previous layout pass, 0 while it is unknown.
            renderer.pageStartedHandler = { progress(WriteProgress(step: "page", completed: $0, total: expectedPages)) }
        }
        renderer.bandRenderer = {
            try bandBlocks.renderBand($0, document.defaults, document.styles, sourceStyles)
        }

        renderer.maxPages = options.limits.maxPages
        let pageObjects = try withoutActuallyEscaping(isCancelled) { isCancelled in
            renderer.isCancelled = isCancelled
            defer { renderer.isCancelled = { false } }
            for (index, section) in document.sections.enumerated() {
                if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
                try renderer.beginSection(section)
                var sectionBlocks = section.blocks
                if index + 1 < document.sections.count, sectionBlocks.last is PageBreak,
                   renderer.startsNewPage(document.sections[index + 1]) {
                    sectionBlocks.removeLast()
                }
                try blocks.render(
                    sectionBlocks, document.defaults, document.characterStyles, document.styles, sourceStyles,
                    isCancelled: isCancelled)
                // The paragraph the DOCX writer puts at a section end and after a table that ends the body, set as Word does.
                if index + 1 < document.sections.count
                    || (!section.blocks.isEmpty && !ClosingParagraph.endsWithParagraph(section.blocks, inBand: false)) {
                    try blocks.renderClosingParagraph()
                }
                options.progress?(WriteProgress(
                    step: "section", completed: index + 1, total: document.sections.count))
            }

            try blocks.renderEndnotes()
            blocks.writeOutlineEntries()
            return try renderer.finish()
        }
        forms.complete()
        // PDF/A: the standard 14 fonts are forbidden. The error is remembered
        // during layout (the font resolution does not throw) and rethrown here.
        try fontCatalog.finish()
        for message in Set(pageHandler.collectedWarnings.map(\.message)).sorted() {
            try handler.report(message)
        }
        // PDF/UA wants every font embedded; the standard fonts cannot be (phase 11d): such a file does not claim it.
        let claimsUA = options.pdfUA && !standardFonts.used
        if options.pdfUA && standardFonts.used {
            try handler.report("PDF/UA: text is drawn with a standard font (Helvetica, Times or Courier), which is not embedded, so the file does not claim PDF/UA; provide the fonts in PdfWriteOptions.fontCollection or PdfWriteOptions.fonts.")
        }
        if options.pdfUA {
            if (document.metadata.title ?? "").isEmpty {
                try handler.report("PDF/UA: the document has no title; set DocumentMetadata.title.")
            }
            if (document.metadata.language ?? "").isEmpty {
                try handler.report("PDF/UA: the document has no language; set DocumentMetadata.language.")
            }
            if structure.hasFigureWithoutAlt {
                try handler.report("PDF/UA: an image has no alternative text.")
            }
        }

        structure.write()
        outline.write()
        let destinationNamesObject = outline.hasNamedDestinations ? outline.writeNames() : nil

        // Phase R: PDF/A adds an OutputIntent (with an ICC profile) and, for
        // attachments, /EmbeddedFile objects plus a name tree (R03).
        var outputIntentObject: Int?
        var attachmentFiles: [Int] = []
        var attachmentNamesObject: Int?
        if options.pdfA != .none {
            outputIntentObject = try PdfAWriter.writeOutputIntent(file, options)
        }
        if let attachments = options.attachments, !attachments.isEmpty {
            let written = PdfAWriter.writeAttachments(file, attachments)
            attachmentFiles = written.files
            attachmentNamesObject = written.namesTree
        }

        file.writeObject(pagesObject) { tokens in
            tokens.writeDictionary { pages in
                pages.writeName("Type"); pages.writeName("Pages")
                pages.writeName("Kids")
                pages.writeArray { kids in
                    for pageObject in pageObjects { kids.writeReference(pageObject) }
                }
                pages.writeName("Count"); pages.writeInteger(Int64(pageObjects.count))
            }
        }

        file.writeObject(catalogObject) { tokens in
            tokens.writeDictionary { catalog in
                catalog.writeName("Type"); catalog.writeName("Catalog")
                catalog.writeName("Pages"); catalog.writeReference(pagesObject)
                if security != nil {
                    // AES-256 (AESV3) in a PDF 1.7 file: Adobe extension level 8.
                    catalog.writeName("Extensions")
                    catalog.writeDictionary { extensions in
                        extensions.writeName("ADBE")
                        extensions.writeDictionary { adbe in
                            adbe.writeName("BaseVersion"); adbe.writeName("1.7")
                            adbe.writeName("ExtensionLevel"); adbe.writeInteger(8)
                        }
                    }
                }
                catalog.writeName("StructTreeRoot"); catalog.writeReference(structure.structureRootObject)
                catalog.writeName("MarkInfo")
                catalog.writeDictionary { markInfo in
                    markInfo.writeName("Marked"); markInfo.writeBoolean(true)
                }
                catalog.writeName("ViewerPreferences")
                catalog.writeDictionary { preferences in
                    preferences.writeName("DisplayDocTitle"); preferences.writeBoolean(true)
                }
                catalog.writeName("Metadata"); catalog.writeReference(metadataObject)
                if signature != nil || forms.hasFields {
                    // BJ02: the signature field of the document; ADR-0024: the form fields.
                    catalog.writeName("AcroForm")
                    catalog.writeDictionary { acroForm in
                        acroForm.writeName("Fields")
                        acroForm.writeArray { fieldObjects in
                            if let signature { fieldObjects.writeReference(signature.fieldObject) }
                            for field in forms.fields { fieldObjects.writeReference(field) }
                        }
                        if forms.hasFields {
                            // PDF/A needs an embedded font here, so the font of the document is used;
                            // otherwise a viewer that edits a value falls back to Helvetica.
                            acroForm.writeName("DA")
                            acroForm.writeLiteralString("/\(forms.defaultFontResource) 0 Tf 0 g")
                            acroForm.writeName("DR")
                            if options.pdfA != .none {
                                acroForm.writeReference(resourcesObject)
                            } else {
                                acroForm.writeDictionary { resources in
                                    resources.writeName("Font")
                                    resources.writeDictionary { fontResources in
                                        fontResources.writeName("Helv")
                                        fontResources.writeDictionary { helvetica in
                                            helvetica.writeName("Type"); helvetica.writeName("Font")
                                            helvetica.writeName("Subtype"); helvetica.writeName("Type1")
                                            helvetica.writeName("BaseFont"); helvetica.writeName("Helvetica")
                                            helvetica.writeName("Encoding"); helvetica.writeName("WinAnsiEncoding")
                                        }
                                    }
                                }
                            }
                        }
                        if signature != nil {
                            // SignaturesExist | AppendOnly (ISO 32000-1, 12.7.2).
                            acroForm.writeName("SigFlags"); acroForm.writeInteger(3)
                        }
                    }
                    if let signature, let dss = signature.dssObjectNumber {
                        catalog.writeName("DSS"); catalog.writeReference(dss)
                    }
                }
                if let outputIntentObject {
                    catalog.writeName("OutputIntents")
                    catalog.writeArray { intents in intents.writeReference(outputIntentObject) }
                }
                if !attachmentFiles.isEmpty {
                    catalog.writeName("AF")
                    catalog.writeArray { files in
                        for filespec in attachmentFiles { files.writeReference(filespec) }
                    }
                }
                if outline.hasOutline {
                    catalog.writeName("Outlines"); catalog.writeReference(outline.outlineRootObject)
                }
                if attachmentNamesObject != nil || destinationNamesObject != nil {
                    catalog.writeName("Names")
                    catalog.writeDictionary { names in
                        if let destinationNamesObject {
                            names.writeName("Dests"); names.writeReference(destinationNamesObject)
                        }
                        if let attachmentNamesObject {
                            names.writeName("EmbeddedFiles")
                            names.writeReference(attachmentNamesObject)
                        }
                    }
                }
                if let language = document.metadata.language, !language.isEmpty {
                    catalog.writeName("Lang"); catalog.writeLiteralString(language)
                }
            }
        }

        file.writeObject(infoObject) { tokens in Self.writeInfo(tokens, document.metadata) }
        writeXmpMetadata(file, metadataObject, document.metadata, options.pdfA, claimsUA)

        // The embedded fonts are written last: only now the drawn glyphs are known.
        try embeddedFonts.finish()
        file.writeObject(resourcesObject) { resources.write($0) }

        if let security {
            file.writeObject(encryptObject) { tokens in
                Self.writeEncryptDictionary(tokens, security)
            }
        }

        // Phase R: PDF/A gets a stable document ID derived from the metadata (a
        // plain PDF gets a random one only when encrypted).
        if options.pdfA != .none {
            (idOriginal, idChanging) = PdfAWriter.documentId(document.metadata)
        }

        // The collected TOC/bookmark pages of this pass. The TOC pages live on
        // the block renderer; the bookmark pages live on the field context
        // (both are mutated during layout).
        let collectedToc = blocks.collectedPages ?? []
        let collectedBookmarks = fields.collectedBookmarkPages ?? [:]

        if options.comments == .annotations, CommentScan.collect(document).elsewhere > 0 {
            try handler.report("PDF: a comment in a header, footer or note is not written.")
        }
        try TableScan.reportEmptyTables(document, handler, "PDF")

        // OF-F01: an annotation without a page would be written nowhere, so say so.
        for annotation in options.annotations ?? [] where annotation.page > pageObjects.count || annotation.page < 1 {
            try handler.report("PDF: the annotation on page \(annotation.page) is skipped; the document has \(pageObjects.count) page(s).")
        }

        // BJ02: the signature objects belong to the cross-reference table, so they are written before it.
        signature?.writeObjects(pageObject: pageObjects.first)

        file.complete(
            rootObjectNumber: catalogObject, infoObjectNumber: infoObject,
            idOriginal: idOriginal, idChanging: idChanging,
            encryptObjectNumber: security == nil ? nil : encryptObject)

        // The signature covers the finished file (without the signature value itself).
        try signature?.sign()
        return PassResult(
            count: pageObjects.count, collectedTocPages: collectedToc,
            collectedBookmarks: collectedBookmarks)
    }

    /// Writes the `/Encrypt` dictionary (ISO 32000-2, Table 20/21): R6 with AESV3.
    static func writeEncryptDictionary(_ tokens: PdfTokenWriter, _ security: PdfStandardSecurity) {
        tokens.writeDictionary { encrypt in
            encrypt.writeName("Filter"); encrypt.writeName("Standard")
            encrypt.writeName("V"); encrypt.writeInteger(5)
            encrypt.writeName("R"); encrypt.writeInteger(6)
            encrypt.writeName("Length"); encrypt.writeInteger(256)
            encrypt.writeName("CF")
            encrypt.writeDictionary { cf in
                cf.writeName("StdCF")
                cf.writeDictionary { standard in
                    standard.writeName("CFM"); standard.writeName("AESV3")
                    standard.writeName("Length"); standard.writeInteger(32)
                    standard.writeName("AuthEvent"); standard.writeName("DocOpen")
                }
            }
            encrypt.writeName("StmF"); encrypt.writeName("StdCF")
            encrypt.writeName("StrF"); encrypt.writeName("StdCF")
            encrypt.writeName("O"); encrypt.writeHexString(security.o)
            encrypt.writeName("U"); encrypt.writeHexString(security.u)
            encrypt.writeName("OE"); encrypt.writeHexString(security.oe)
            encrypt.writeName("UE"); encrypt.writeHexString(security.ue)
            encrypt.writeName("Perms"); encrypt.writeHexString(security.perms)
            encrypt.writeName("P"); encrypt.writeInteger(Int64(security.permissions))
        }
    }

    /// The fonts of `PdfWriteOptions.fontCollection` and `PdfWriteOptions.fonts` that may be embedded. A font whose
    /// license (OS/2 fsType) forbids embedding is left out; its text falls back to the standard fonts (or, for PDF/A,
    /// is rejected). The writer reports such a font only when text asks for it (`PdfFontCatalog`).
    static func resolveFonts(_ options: PdfWriteOptions) throws -> FontCollection? {
        try mergeFonts(options)?.filtered { $0.canEmbed }
    }

    /// Merges `PdfWriteOptions.fontCollection` and `PdfWriteOptions.fonts`.
    static func mergeFonts(_ options: PdfWriteOptions) throws -> FontCollection? {
        var fonts = options.fontCollection
        if let legacy = options.fonts, !legacy.isEmpty {
            var collection = fonts ?? FontCollection.empty
            for (family, data) in legacy.sorted(by: { $0.key < $1.key }) {
                if collection.contains(family) {
                    throw RegletError.validation(
                        "The font family '\(family)' is specified in both fonts and fontCollection.")
                }

                // One file per family serves all styles (bold/italic synthetic).
                collection = try collection.add(family, FontFace.load(data), bold: false, italic: false)
            }
            fonts = collection
        }

        return fonts
    }

    static func writeInfo(_ tokens: PdfTokenWriter, _ metadata: DocumentMetadata) {
        tokens.writeDictionary { info in
            // Same text as the XMP copy, which PDF/A requires to match.
            writeStringIfPresent(info, "Title", xmpText(metadata.title))
            writeStringIfPresent(info, "Author", xmpText(metadata.author))
            writeStringIfPresent(info, "Subject", metadata.subject)
            writeStringIfPresent(info, "Creator", xmpText(metadata.creator))
            if let keywords = metadata.keywords, !keywords.isEmpty {
                info.writeName("Keywords"); info.writeLiteralString(keywords.joined(separator: ", "))
            }
            info.writeName("Producer"); info.writeLiteralString("Reglet")
            if let created = metadata.created {
                info.writeName("CreationDate"); info.writeLiteralString(formatPdfDate(created))
            }
        }
    }

    /// PDF date format per ISO 32000-1, 7.9.4. A Swift date carries no offset; like a read (UTC)
    /// .NET date it is written in UTC: D:YYYYMMDDHHmmSSZ.
    static func formatPdfDate(_ value: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")!
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "D:" + formatter.string(from: value) + "Z"
    }

    private static func writeStringIfPresent(_ tokens: PdfTokenWriter, _ name: String, _ value: String?) {
        if let value, !value.isEmpty {
            tokens.writeName(name)
            tokens.writeLiteralString(value)
        }
    }

    private static func writeXmpMetadata(
        _ file: PdfFileWriter, _ objectNumber: Int,
        _ metadata: DocumentMetadata, _ pdfA: PdfAConformance, _ pdfUA: Bool
    ) {
        file.writeStreamObject(
            objectNumber, buildXmp(metadata, pdfA, pdfUA), "/Type /Metadata /Subtype /XML")
    }

    /// The PDF/A extension schema that describes the `pdfuaid` namespace (ISO 14289-1, 5).
    private static let pdfUaExtensionSchema =
        "<rdf:Description rdf:about=\"\" xmlns:pdfaExtension=\"http://www.aiim.org/pdfa/ns/extension/\" xmlns:pdfaSchema=\"http://www.aiim.org/pdfa/ns/schema#\" xmlns:pdfaProperty=\"http://www.aiim.org/pdfa/ns/property#\">\n"
        + "<pdfaExtension:schemas><rdf:Bag><rdf:li rdf:parseType=\"Resource\">\n"
        + "<pdfaSchema:schema>PDF/UA Universal Accessibility Schema</pdfaSchema:schema>\n"
        + "<pdfaSchema:namespaceURI>http://www.aiim.org/pdfua/ns/id/</pdfaSchema:namespaceURI>\n"
        + "<pdfaSchema:prefix>pdfuaid</pdfaSchema:prefix>\n"
        + "<pdfaSchema:property><rdf:Seq><rdf:li rdf:parseType=\"Resource\">\n"
        + "<pdfaProperty:name>part</pdfaProperty:name>\n"
        + "<pdfaProperty:valueType>Integer</pdfaProperty:valueType>\n"
        + "<pdfaProperty:category>internal</pdfaProperty:category>\n"
        + "<pdfaProperty:description>Indicates, which part of ISO 14289 standard is followed</pdfaProperty:description>\n"
        + "</rdf:li></rdf:Seq></pdfaSchema:property>\n"
        + "</rdf:li></rdf:Bag></pdfaExtension:schemas>\n"
        + "</rdf:Description>\n"

    static func buildXmp(_ metadata: DocumentMetadata, _ pdfA: PdfAConformance = .none, _ pdfUA: Bool = false) -> [UInt8] {
        var builder = ""
        builder += "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
        builder += "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n"
        builder += "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n"
        builder += "<rdf:Description rdf:about=\"\" xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""
        if pdfA != .none {
            builder += " xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\""
        }
        if pdfUA {
            builder += " xmlns:pdfuaid=\"http://www.aiim.org/pdfua/ns/id/\""
        }
        builder += ">\n"
        builder += "<pdf:Producer>Reglet</pdf:Producer>\n"
        if pdfA != .none {
            builder += "<pdfaid:part>\(pdfA == .pdfA3b ? "3" : "2")</pdfaid:part>\n"
            builder += "<pdfaid:conformance>B</pdfaid:conformance>\n"
        }
        if pdfUA {
            builder += "<pdfuaid:part>1</pdfuaid:part>\n"
        }
        if let title = metadata.title, !title.isEmpty {
            builder += "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escapeXml(title))</rdf:li></rdf:Alt></dc:title>\n"
        }
        if let author = metadata.author, !author.isEmpty {
            builder += "<dc:creator><rdf:Seq><rdf:li>\(escapeXml(author))</rdf:li></rdf:Seq></dc:creator>\n"
        }
        if let creator = metadata.creator, !creator.isEmpty {
            builder += "<xmp:CreatorTool>\(escapeXml(creator))</xmp:CreatorTool>\n"
        }
        if let language = metadata.language, !language.isEmpty {
            builder += "<dc:language><rdf:Bag><rdf:li>\(escapeXml(language))</rdf:li></rdf:Bag></dc:language>\n"
        }
        builder += "</rdf:Description>\n"
        if pdfUA && pdfA != .none {
            // PDF/A-2 and -3 accept only predefined XMP schemas or described ones; pdfuaid is not predefined.
            builder += pdfUaExtensionSchema
        }
        builder += "</rdf:RDF>\n</x:xmpmeta>\n"
        builder += "<?xpacket end=\"w\"?>"
        return Array(builder.utf8)
    }

    /// XMP is XML 1.0, which cannot carry control characters even as references, so they
    /// become U+FFFD; the Info entries mirroring XMP get the same text.
    private static func xmpText(_ value: String?) -> String? {
        // `.replace` never throws.
        value.map { (try? XmlText.sanitize($0, behavior: .replace)) ?? $0 }
    }

    private static func escapeXml(_ value: String) -> String {
        XmlText.escapeAttribute(xmpText(value)!)
    }
}

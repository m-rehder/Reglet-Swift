import RegletCore
import RegletXml

/// AF05–AF09: the preserving-read paths of the DOCX writer. Everything here
/// works on the opaque source package the reader stored on the model: carry
/// over unmodelled parts byte-identically, adopt the source styles/settings/
/// numbering when the model did not change them, and re-emit unchanged body
/// blocks verbatim so their unmodelled XML survives a partial edit.
enum DocxPreservation {
    // MARK: - Source access

    /// A source relationship (`word/_rels/document.xml.rels`).
    struct SourceRelationship {
        let type: String
        let target: String
        let targetMode: String?
    }

    /// The parsed source `numbering.xml` with the maxima the generated
    /// definitions must stay above.
    struct SourceNumbering {
        let root: XmlElement
        let maxNumId: Int
        let maxAbstractNumId: Int
    }

    private static let w = DocxConstants.wordprocessingML

    /// A `w:`-qualified name for nodes the writer constructs (the serializer
    /// uses the stored prefix, so merge nodes must carry `w` to match the
    /// adopted source root's binding).
    private static func wName(_ localName: String) -> XmlName {
        XmlName(namespace: w, localName: localName, prefix: "w")
    }

    private static func wElement(_ localName: String) -> XmlElement {
        XmlElement(name: wName(localName))
    }

    private static func openSource(_ sourcePackage: [UInt8]) throws -> ZipReader? {
        guard !sourcePackage.isEmpty else { return nil }
        return try ZipReader(sourcePackage)
    }

    private static func readPart(_ zip: ZipReader, _ name: String) throws -> [UInt8]? {
        guard let entry = zip.allEntries.first(where: { $0.name == name }) else { return nil }
        return try TemplatePackage.readEntry(zip, entry)
    }

    // MARK: - AF08: styles

    /// Whether the source styles part may be adopted: the model adds no named
    /// styles and the defaults are unchanged.
    static func sourceStylesPreserved(_ document: PortableDocument) -> Bool {
        document.styles.isEmpty
            && document.defaults == DocumentDefaults.default
            && readSourceStyles(document.sourcePackage) != nil
    }

    static func readSourceStyles(_ sourcePackage: [UInt8]?) -> XmlElement? {
        guard let sourcePackage, let zip = try? openSource(sourcePackage) else { return nil }
        guard let bytes = try? readPart(zip, DocxConstants.stylesPart) else { return nil }
        return try? TemplatePackage.loadXml(bytes)
    }

    /// Writes the source styles, merging in the generated styles the source
    /// lacks by `w:styleId`.
    static func writePreservedStyles(
        _ package: OpcPackageWriter, _ document: PortableDocument,
        _ sourceStyles: XmlElement, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        let generated = try renderStyles(document, xmlBehavior)
        mergeStyles(sourceStyles, generated)
        try package.addBinaryPart(DocxConstants.stylesPart, try TemplatePackage.saveXml(sourceStyles))
    }

    /// Renders the generated `w:styles` root as a DOM element.
    static func renderStyles(
        _ document: PortableDocument, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws -> XmlElement {
        let writer = XmlWriter(includeDeclaration: false)
        try DocxStylesWriter.writeStyles(
            writer, document.defaults, document.metadata.language, xmlBehavior,
            TableScan.collectStyles(document), document.styles, document.characterStyles)
        return try TemplatePackage.loadXml(try writer.bytes())
    }

    private static func mergeStyles(_ target: XmlElement, _ generated: XmlElement) {
        var existing = Set<String>()
        for style in target.elements(w, "style") {
            if let id = style.attribute(w, "styleId") { existing.insert(id) }
        }
        for style in generated.elements(w, "style") {
            if let id = style.attribute(w, "styleId"), existing.insert(id).inserted {
                target.appendChild(style)
            }
        }
    }

    // MARK: - AF08: settings

    static func readSourceSettings(_ sourcePackage: [UInt8]?) -> XmlElement? {
        guard let sourcePackage, let zip = try? openSource(sourcePackage) else { return nil }
        guard let bytes = try? readPart(zip, DocxConstants.settingsPart) else { return nil }
        return try? TemplatePackage.loadXml(bytes)
    }

    /// Merges the elements this writer manages into an adopted settings part
    /// without clobbering the rest (compatibility flags, rsids, …).
    static func mergeSettings(
        _ settings: XmlElement,
        evenAndOddHeaders: Bool,
        protection: DocxProtection,
        variables: [String: String]?,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        autoHyphenation: Bool = false,
        hyphenationZone: Length? = nil,
        addParagraphSpacing: Bool? = nil
    ) throws {
        for element in settings.elements(w, "documentProtection") {
            removeChild(settings, element)
        }

        if protection != .none {
            let element = wElement("documentProtection")
            element.setAttribute(wName("edit"), DocxSettingsWriter.protectionValue(protection))
            element.setAttribute(wName("enforcement"), "1")
            insertSetting(settings, element)
        }

        if autoHyphenation {
            // BJ01: the automatic hyphenation of Word.
            for name in ["autoHyphenation", "hyphenationZone"] {
                for element in settings.elements(w, name) { removeChild(settings, element) }
            }
            insertSetting(settings, wElement("autoHyphenation"))
            let zone = wElement("hyphenationZone")
            zone.setAttribute(wName("val"), String(DocxXml.twips(hyphenationZone?.points ?? 18) /* 0.25 inch, the Word default */))
            insertSetting(settings, zone)
        }

        if evenAndOddHeaders, settings.elements(w, "evenAndOddHeaders").isEmpty {
            insertSetting(settings, wElement("evenAndOddHeaders"))
        }

        if settings.elements(w, "compat").isEmpty {
            let compat = wElement("compat")
            let setting = wElement("compatSetting")
            setting.setAttribute(wName("name"), "compatibilityMode")
            setting.setAttribute(wName("uri"), DocxConstants.wordCompatibilityUri)
            setting.setAttribute(wName("val"), DocxConstants.compatibilityMode)
            compat.appendChild(setting)
            insertSetting(settings, compat)
        }

        if let addParagraphSpacing, let compat = settings.elements(w, "compat").first {
            setParagraphSpacing(compat, addParagraphSpacing)
        }

        // The model's variables replace the source's (the reader maps them into
        // the model); without variables in the model the source's stay.
        if let variables {
            for element in settings.elements(w, "docVars") {
                removeChild(settings, element)
            }
            if let docVars = try documentVariables(variables, xmlBehavior) {
                if let compat = settings.elements(w, "compat").last,
                   let index = childIndex(settings, compat) {
                    settings.insertChild(docVars, at: index + 1)
                } else {
                    settings.appendChild(docVars)
                }
            }
        }
    }

    /// The CT_Compat elements that come after `w:doNotUseHTMLParagraphAutoSpacing` (ISO/IEC 29500-1, 17.15.3): it
    /// goes before the first of them.
    private static let afterParagraphSpacing: Set<String> = [
        "layoutRawTableWidth", "layoutTableRowsApart", "useWord97LineBreakRules", "doNotBreakWrappedTables",
        "doNotSnapToGridInCell", "selectFldWithFirstOrLastChar", "applyBreakingRules", "doNotWrapTextWithPunct",
        "doNotUseEastAsianBreakRules", "useWord2002TableStyleRules", "growAutofit", "useFELayout", "useNormalStyleForList",
        "doNotUseIndentAsNumberingTabStop", "useAltKinsokuLineBreakRules", "allowSpaceOfSameStyleInTable",
        "doNotSuppressIndentation", "doNotAutofitConstrainedTables", "autofitToFirstFixedWidthCell", "underlineTabInNumList",
        "displayHangulFixedWidth", "splitPgBreakAndParaMark", "doNotVertAlignCellWithSp", "doNotBreakConstrainedForcedTable",
        "doNotVertAlignInTxbx", "useAnsiKerningPairs", "cachedColBalance", "compatSetting",
    ]

    /// States in `w:compat` whether the spaces between paragraphs add up (`w:doNotUseHTMLParagraphAutoSpacing`),
    /// leaving a setting that already says so as it is.
    private static func setParagraphSpacing(_ compat: XmlElement, _ add: Bool) {
        let settings = compat.elements(w, "doNotUseHTMLParagraphAutoSpacing")
        let adds = settings.first.map { ["1", "true", "on", nil].contains($0.attribute(w, "val")) } ?? false
        if adds == add { return }

        for setting in settings { removeChild(compat, setting) }
        if add {
            let element = wElement("doNotUseHTMLParagraphAutoSpacing")
            if let following = compat.elements.first(where: { afterParagraphSpacing.contains($0.name.localName) }),
               let index = childIndex(compat, following) {
                compat.insertChild(element, at: index)
            } else {
                compat.appendChild(element)
            }
        }
    }

    /// CT_Settings up to `w:compat`, in schema order; anything else comes later.
    private static let settingsOrder = [
        "writeProtection", "view", "zoom", "removePersonalInformation", "removeDateAndTime",
        "doNotDisplayPageBoundaries", "displayBackgroundShape", "printPostScriptOverText",
        "printFractionalCharacterWidth", "printFormsData", "embedTrueTypeFonts", "embedSystemFonts",
        "saveSubsetFonts", "saveFormsData", "mirrorMargins", "alignBordersAndEdges",
        "bordersDoNotSurroundHeader", "bordersDoNotSurroundFooter", "gutterAtTop",
        "hideSpellingErrors", "hideGrammaticalErrors", "activeWritingStyle", "proofState",
        "formsDesign", "attachedTemplate", "linkStyles", "stylePaneFormatFilter",
        "stylePaneSortMethod", "documentType", "mailMerge", "revisionView", "trackRevisions",
        "doNotTrackMoves", "doNotTrackFormatting", "documentProtection", "autoFormatOverride",
        "styleLockTheme", "styleLockQFSet", "defaultTabStop", "autoHyphenation",
        "consecutiveHyphenLimit", "hyphenationZone", "doNotHyphenateCaps", "showEnvelope",
        "summaryLength", "clickAndTypeStyle", "defaultTableStyle", "evenAndOddHeaders",
        "bookFoldRevPrinting", "bookFoldPrinting", "bookFoldPrintingSheets",
        "drawingGridHorizontalSpacing", "drawingGridVerticalSpacing",
        "displayHorizontalDrawingGridEvery", "displayVerticalDrawingGridEvery",
        "doNotUseMarginsForDrawingGridOrigin", "drawingGridHorizontalOrigin",
        "drawingGridVerticalOrigin", "doNotShadeFormData", "noPunctuationKerning",
        "characterSpacingControl", "printTwoOnOne", "strictFirstAndLastChars",
        "noLineBreaksAfter", "noLineBreaksBefore", "savePreviewPicture",
        "doNotValidateAgainstSchema", "saveInvalidXml", "ignoreMixedContent",
        "alwaysShowPlaceholderText", "doNotDemarcateInvalidXml", "saveXmlDataOnly",
        "useXSLTWhenSaving", "saveThroughXslt", "showXMLTags", "alwaysMergeEmptyNamespace",
        "updateFields", "hdrShapeDefaults", "footnotePr", "endnotePr", "compat",
    ]

    /// Inserts an element into the settings part at the position CT_Settings requires (the
    /// element order of the schema is a sequence); appending put it behind `w:compat`.
    private static func insertSetting(_ settings: XmlElement, _ element: XmlElement) {
        let position = settingsOrder.firstIndex(of: element.name.localName) ?? settingsOrder.count
        let following = settings.children.firstIndex { child in
            guard case let .element(candidate) = child else { return false }
            guard let index = settingsOrder.firstIndex(of: candidate.name.localName) else { return true }
            return index > position
        }
        settings.insertChild(element, at: following ?? settings.children.count)
    }

    private static func documentVariables(
        _ variables: [String: String], _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws -> XmlElement? {
        guard !variables.isEmpty else { return nil }
        let docVars = wElement("docVars")
        for (name, value) in variables.sorted(by: { DocxOrdinal.less($0.key, $1.key) }) {
            let docVar = wElement("docVar")
            docVar.setAttribute(wName("name"), try XmlText.clean(name, xmlBehavior))
            docVar.setAttribute(wName("val"), try XmlText.clean(value, xmlBehavior))
            docVars.appendChild(docVar)
        }
        return docVars
    }

    // MARK: - AF08: numbering

    static func readSourceNumbering(_ sourcePackage: [UInt8]?) -> SourceNumbering? {
        guard let sourcePackage, let zip = try? openSource(sourcePackage) else { return nil }
        guard zip.contains(DocxConstants.documentPart) else { return nil }
        guard let bytes = try? readPart(zip, DocxConstants.numberingPart),
              let root = try? TemplatePackage.loadXml(bytes) else { return nil }

        let maxNumId = root.elements(w, "num")
            .compactMap { parseInteger($0.attribute(w, "numId")) }.max() ?? 0
        let maxAbstractNumId = root.elements(w, "abstractNum")
            .compactMap { parseInteger($0.attribute(w, "abstractNumId")) }.max() ?? 0
        return SourceNumbering(root: root, maxNumId: maxNumId, maxAbstractNumId: maxAbstractNumId)
    }

    /// Writes `numbering.xml`: adopts the source root and appends the generated
    /// definitions with ids above the source maxima, keeping the schema order
    /// (all `w:abstractNum` before all `w:num`).
    static func writeNumberingPart(
        _ package: OpcPackageWriter,
        _ context: DocxWriteContext,
        _ firstAbstractNumId: Int,
        _ source: XmlElement?
    ) throws {
        guard let source else {
            try package.writeXmlPart(DocxConstants.numberingPart) { writer in
                DocxNumberingWriter.writeNumbering(
                    writer, context.usedNumbering, abstractNumBase: firstAbstractNumId)
            }
            return
        }

        let generated = try renderNumbering(
            context.usedNumbering, abstractNumBase: firstAbstractNumId)
        let merged = source
        var anchorIndex = merged.elements(w, "abstractNum").last.flatMap { childIndex(merged, $0) }
        for abstractNum in generated.elements(w, "abstractNum") {
            if let index = anchorIndex {
                merged.insertChild(abstractNum, at: index + 1)
                anchorIndex = index + 1
            } else {
                merged.insertChild(abstractNum, at: 0)
                anchorIndex = 0
            }
        }
        // After the last w:num (or the abstract definitions): Word's w:numIdMacAtCleanup must stay the last child.
        var numIndex = merged.elements(w, "num").last.flatMap { childIndex(merged, $0) } ?? anchorIndex
        for num in generated.elements(w, "num") {
            let index = (numIndex ?? -1) + 1
            merged.insertChild(num, at: index)
            numIndex = index
        }

        try package.addBinaryPart(DocxConstants.numberingPart, try TemplatePackage.saveXml(merged))
    }

    private static func renderNumbering(
        _ definitions: DocxNumberingWriter.Used, abstractNumBase: Int
    ) throws -> XmlElement {
        let writer = XmlWriter(includeDeclaration: false)
        DocxNumberingWriter.writeNumbering(
            writer, definitions, abstractNumBase: abstractNumBase)
        return try TemplatePackage.loadXml(try writer.bytes())
    }

    // MARK: - AF06: max drawing id

    /// The largest `wp:docPr` id in the source body (0 when there is none), so
    /// generated drawing ids never collide with a preserved one.
    static func readSourceMaxDrawingId(_ sourcePackage: [UInt8]?) -> Int {
        guard let sourcePackage, let zip = try? openSource(sourcePackage) else { return 0 }
        guard let bytes = try? readPart(zip, DocxConstants.documentPart),
              let root = try? TemplatePackage.loadXml(bytes) else { return 0 }
        let wp = DocxConstants.drawingWordprocessingNamespace
        return root.descendants()
            .filter { $0.name.namespace == wp && $0.name.localName == "docPr" }
            .compactMap { parseInteger($0.attribute("", "id")) }.max() ?? 0
    }

    static func readSourceMaxBookmarkId(_ sourcePackage: [UInt8]?) -> Int {
        guard let sourcePackage, let zip = try? openSource(sourcePackage) else { return 0 }
        var maximum = 0
        for entry in zip.allEntries where entry.name.hasPrefix("word/") && entry.name.hasSuffix(".xml") {
            guard let bytes = try? readPart(zip, entry.name), let root = try? TemplatePackage.loadXml(bytes) else { continue }
            for element in root.descendants() where element.name.namespace == DocxConstants.wordprocessingML
                && (element.name.localName == "bookmarkStart" || element.name.localName == "bookmarkEnd") {
                if let value = parseInteger(element.attribute(DocxConstants.wordprocessingML, "id")), value >= 0 {
                    maximum = max(maximum, value)
                }
            }
        }
        return maximum
    }

    // MARK: - AF05: source parts

    /// Carries over source package parts the builder does not generate
    /// (comments, theme, glossary, embeddings, unknown custom parts, …) so they
    /// survive a read→write round trip. Their content types are re-registered.
    static func preserveSourceParts(
        _ package: OpcPackageWriter, _ document: PortableDocument, _ handler: UnsupportedFeatureHandler
    ) throws {
        guard let sourcePackage = document.sourcePackage, !sourcePackage.isEmpty,
              let source = try? ZipReader(sourcePackage),
              // Only a DOCX source may be reused: the parts of an ODT would carry its whole original text along.
              source.contains(DocxConstants.documentPart) else { return }
        let contentTypes = SourceContentTypes.read(source)
        let reachable = reachableModelParts(package, source)
        var signatureReported = false
        let commentsModelled = !modelledCommentIds(source).isEmpty
        var embeddingTargets = Set<String>()
        if let relsBytes = try? readPart(source, OpcPackageWriter.relsPartName(DocxConstants.documentPart)),
           let rels = try? TemplatePackage.loadXml(relsBytes) {
            for relationship in readRelationships(rels).values
            where relationship.type == DocxEmbeddedObjects.oleObjectRelationship
                || relationship.type == DocxEmbeddedObjects.packageRelationship {
                embeddingTargets.insert("word/" + relationship.target.lowercased())
            }
        }

        for entry in source.allEntries {
            let name = entry.name
            if name.isEmpty || name.hasSuffix("/") || package.hasWritten(name) || package.isReserved(name) {
                continue
            }
            // Word's [trash] folder holds the leftovers of deleted parts: no content type, nothing points to them, and
            // they may hold removed content.
            if name.lowercased().hasPrefix("[trash]/") { continue }
            // Headers, notes, media and charts come from the model; a source copy nothing points to any more
            // would keep removed content in the package (ADR-0036).
            if let owner = modelPartOwner(name), !reachable.contains(owner.lowercased()) { continue }
            // A signature does not cover a changed document.
            if name.lowercased().hasPrefix(DocxSignatureWriter.folder) {
                if !signatureReported {
                    try handler.report("DOCX: the signature of the source document is removed; it does not cover the changed document.")
                    signatureReported = true
                }
                continue
            }
            // The comments part is generated from the model (ADR-0026); a stale copy would keep deleted comments.
            if commentsModelled, name.lowercased().hasPrefix("word/comments"), name.lowercased().hasSuffix(".xml") {
                continue
            }
            // The embedding parts of the document part are written from the model (ADR-0029); a stale copy would dangle.
            if embeddingTargets.contains(name.lowercased()) { continue }
            // The VBA project is written from the model (ADR-0028); a stale copy would bring it back unasked.
            if name.lowercased() == DocxConstants.vbaProjectPart.lowercased() || name.lowercased() == "word/vbadata.xml" {
                continue
            }
            // A source part must not be lost silently.
            let bytes = try TemplatePackage.readEntry(source, entry)
            try package.addBinaryPart(name, bytes)
            contentTypes.register(package, name)
        }
    }

    /// The part a source part belongs to when the model generates parts of its kind (header, footer,
    /// notes, media, chart, or the relationships part of one), else nil.
    private static func modelPartOwner(_ name: String) -> String? {
        var owner = name
        if name.hasSuffix(".rels"), let rels = name.range(of: "_rels/", options: .backwards) {
            owner = String(name[..<rels.lowerBound]) + String(name[rels.upperBound...].dropLast(".rels".count))
        }
        let pattern = #"^word/(?:(?:header|footer)\d*\.xml|footnotes\.xml|endnotes\.xml|media/.+|charts/.+)$"#
        return owner.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil ? owner : nil
    }

    /// The source parts of the model kinds (lowercased) that the written package still points to:
    /// directly through its relationships (a block kept verbatim) or through the source relationships
    /// of such a part.
    private static func reachableModelParts(_ package: OpcPackageWriter, _ source: ZipReader) -> Set<String> {
        var reachable = Set<String>()
        var pending = package.internalTargets()
        while let part = pending.popLast() {
            // A part the writer generated has its own new relationships; only a copied source part keeps the source ones.
            guard reachable.insert(part.lowercased()).inserted, !package.hasWritten(part) else { continue }
            guard let bytes = try? readPart(source, OpcPackageWriter.relsPartName(part)),
                  let rels = try? TemplatePackage.loadXml(bytes) else { continue }
            for relationship in readRelationships(rels).values where relationship.targetMode != "External" {
                pending.append(OpcPackageWriter.resolveTarget(part, relationship.target))
            }
        }
        return reachable
    }

    /// The ids of the source comments the reader maps into the model (ADR-0026); their anchors and their part
    /// are written from the model, not carried over.
    static func modelledCommentIds(_ source: ZipReader) -> Set<String> {
        var ids = Set<String>()
        guard let entry = source.allEntries.first(where: { $0.name == DocxConstants.commentsPart }),
              let bytes = try? TemplatePackage.readEntry(source, entry),
              let xml = try? TemplatePackage.loadXml(bytes) else { return ids }
        for comment in xml.descendants(w, "comment") {
            if let id = comment.attribute(w, "id"), let value = Int(id), value >= 0 { ids.insert(id) }
        }
        return ids
    }

    /// The content types of the source package, re-registered for preserved parts.
    private struct SourceContentTypes {
        private var overrides: [String: String] = [:]
        private var defaults: [String: String] = [:]

        static func read(_ source: ZipReader) -> SourceContentTypes {
            var result = SourceContentTypes()
            guard let entry = source.allEntries.first(where: { $0.name == "[Content_Types].xml" }),
                  let bytes = try? TemplatePackage.readEntry(source, entry),
                  let xml = try? TemplatePackage.loadXml(bytes) else {
                return result
            }

            for element in xml.elements {
                let partName = element.attribute("", "PartName")
                let fileExtension = element.attribute("", "Extension")
                guard let contentType = element.attribute("", "ContentType") else { continue }
                switch element.name.localName {
                case "Override" where partName != nil:
                    result.overrides[partName!.hasPrefix("/") ? String(partName!.dropFirst()) : partName!] = contentType
                case "Default" where fileExtension != nil:
                    result.defaults[fileExtension!] = contentType
                default:
                    break
                }
            }
            return result
        }

        func register(_ package: OpcPackageWriter, _ partName: String) {
            if let contentType = overrides[partName] {
                package.addOverride("/" + partName, contentType)
                return
            }
            let ext = pathExtension(partName)
            if !ext.isEmpty, let defaultContentType = defaults[ext] {
                package.addDefault(ext, defaultContentType)
            }
        }

        /// The extension without the leading dot, as .NET's `Path.GetExtension`.
        private func pathExtension(_ name: String) -> String {
            let lastDot = name.lastIndex(of: ".")
            let lastSlash = name.lastIndex(of: "/")
            if let lastDot, lastSlash == nil || lastSlash! < lastDot {
                return String(name[name.index(after: lastDot)...])
            }
            return ""
        }
    }

    // MARK: - AF06: preserved body blocks

    /// Computes the source body elements that may be re-emitted verbatim for a
    /// changed body — top-level blocks that are still the exact instances the
    /// reader produced (reference equality) and whose XML references nothing
    /// the writer regenerates. Returns nil when the block/element mapping is
    /// not 1:1.
    static func computePreservedBlocks(
        _ document: PortableDocument,
        _ package: OpcPackageWriter,
        _ nextRelationshipIndex: inout Int,
        numberingPreserved: Bool,
        stylesPreserved: Bool,
        preservedNoteIds: Set<DocxWriteContext.NoteIdKey> = []
    ) -> [ObjectIdentifier: XmlElement]? {
        guard let sourcePackage = document.sourcePackage, !sourcePackage.isEmpty,
              let sourceSections = document.sourceSections else { return nil }

        // Flatten across sections; section-break paragraphs and the body-level
        // sectPr are structural and regenerate from the model's sections.
        let sourceBlocks = sourceSections.flatMap { $0.blocks }
        let currentBlocks = document.sections.flatMap { $0.blocks }
        guard !sourceBlocks.isEmpty, sourceBlocks.count == currentBlocks.count else { return nil }

        guard let source = try? ZipReader(sourcePackage),
              let documentBytes = try? readPart(source, DocxConstants.documentPart),
              let root = try? TemplatePackage.loadXml(documentBytes),
              let body = root.firstElement(w, "body") else { return nil }

        var sourceRelationships: [String: SourceRelationship] = [:]
        if let relsBytes = try? readPart(source, OpcPackageWriter.relsPartName(DocxConstants.documentPart)),
           let rels = try? TemplatePackage.loadXml(relsBytes) {
            sourceRelationships = readRelationships(rels)
        }

        let modelledComments = document.sourcePackage.flatMap { try? ZipReader($0) }.map(modelledCommentIds) ?? []
        let elements = body.elements.filter { element in
            let isBlock = element.name == XmlName(namespace: w, localName: "p")
                || element.name == XmlName(namespace: w, localName: "tbl")
            let hasSectionBreak = element.firstElement(w, "pPr")?.firstElement(w, "sectPr") != nil
            return isBlock && !hasSectionBreak
        }
        guard elements.count == sourceBlocks.count else { return nil }

        var result: [ObjectIdentifier: XmlElement] = [:]
        for index in 0..<sourceBlocks.count {
            if currentBlocks[index] === sourceBlocks[index],
               isSelfContained(
                   elements[index], numberingPreserved: numberingPreserved, stylesPreserved: stylesPreserved,
                   modelledComments: modelledComments, preservedNoteIds: preservedNoteIds),
               tryPreserveRelationships(
                   elements[index], package, sourceRelationships, &nextRelationshipIndex) {
                result[ObjectIdentifier(currentBlocks[index])] = elements[index]
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func readRelationships(_ rels: XmlElement) -> [String: SourceRelationship] {
        var result: [String: SourceRelationship] = [:]
        for relationship in rels.elements {
            guard let id = relationship.attribute("", "Id"),
                  let type = relationship.attribute("", "Type"),
                  let target = relationship.attribute("", "Target") else { continue }
            result[id] = SourceRelationship(
                type: type, target: target, targetMode: relationship.attribute("", "TargetMode"))
        }
        return result
    }

    /// Whether a source block references only things that survive the rewrite:
    /// style references are safe when the source styles are adopted, numbering
    /// references when the source numbering is preserved.
    private static func isSelfContained(
        _ element: XmlElement, numberingPreserved: Bool, stylesPreserved: Bool,
        modelledComments: Set<String>, preservedNoteIds: Set<DocxWriteContext.NoteIdKey>
    ) -> Bool {
        let bookmarkNodes = element.descendantsAndSelf().filter {
            $0.name.namespace == w && ($0.name.localName == "bookmarkStart" || $0.name.localName == "bookmarkEnd")
        }
        let starts = Set(bookmarkNodes.filter { $0.name.localName == "bookmarkStart" }.compactMap { $0.attribute(w, "id") })
        let ends = Set(bookmarkNodes.filter { $0.name.localName == "bookmarkEnd" }.compactMap { $0.attribute(w, "id") })
        if starts != ends { return false }
        let markRevisions = Set(
            element.descendantsAndSelf().filter { $0.name == XmlName(namespace: w, localName: "rPr") }
                .flatMap { $0.descendants() }.map { ObjectIdentifier($0) })
        for node in element.descendantsAndSelf() {
            if node.name == XmlName(namespace: w, localName: "pStyle")
                || node.name == XmlName(namespace: w, localName: "rStyle")
                || node.name == XmlName(namespace: w, localName: "tblStyle") {
                if !stylesPreserved { return false }
            }
            if !numberingPreserved && node.name == XmlName(namespace: w, localName: "numPr") {
                return false
            }
            // An anchor whose comment the reader could not map stays preserved XML.
            if node.name.namespace == w,
               ["commentRangeStart", "commentRangeEnd", "commentReference"].contains(node.name.localName),
               let id = node.attribute(w, "id"), modelledComments.contains(id) {
                return false
            }
            // Tracked changes of the text are modelled (ADR-0027) and written from the model; a change of the
            // paragraph mark (w:ins in w:rPr) is not modelled and stays preserved.
            if node.name.namespace == w, ["ins", "del", "moveFrom", "moveTo"].contains(node.name.localName),
               !markRevisions.contains(ObjectIdentifier(node)) {
                return false
            }
            // A note reference keeps its source id only when the writer could keep that id.
            if node.name == XmlName(namespace: w, localName: "footnoteReference")
                || node.name == XmlName(namespace: w, localName: "endnoteReference") {
                let endnote = node.name.localName == "endnoteReference"
                guard let id = parseInteger(node.attribute(w, "id")),
                      preservedNoteIds.contains(DocxWriteContext.NoteIdKey(endnote: endnote, id: id)) else { return false }
            }
        }
        return true
    }

    /// Copies the source relationships a kept block references as fresh
    /// relationships and rewrites the `r:*` ids. Returns false when a
    /// referenced relationship is missing, so the block is regenerated.
    private static func tryPreserveRelationships(
        _ element: XmlElement,
        _ package: OpcPackageWriter,
        _ sourceRelationships: [String: SourceRelationship],
        _ nextRelationshipIndex: inout Int
    ) -> Bool {
        for node in element.descendantsAndSelf() {
            for attribute in node.attributes {
                guard attribute.name.namespace == DocxConstants.relationships else { continue }
                guard let relationship = sourceRelationships[attribute.value] else { return false }
                let relationshipId = "rId\(nextRelationshipIndex)"
                nextRelationshipIndex += 1
                try? package.addRelationship(
                    DocxConstants.documentPart,
                    OpcRelationship(
                        relationshipId, relationship.type, relationship.target, relationship.targetMode))
                node.setAttribute(attribute.name, relationshipId)
            }
        }
        return true
    }

    // MARK: - DOM helpers

    private static func childIndex(_ parent: XmlElement, _ child: XmlElement) -> Int? {
        for (index, node) in parent.children.enumerated() {
            if case let .element(element) = node, element === child { return index }
        }
        return nil
    }

    private static func removeChild(_ parent: XmlElement, _ child: XmlElement) {
        parent.removeChild(child)
    }

    /// Parses an integer like .NET's `int.TryParse` with `NumberStyles.Integer`
    /// (optional sign, decimal digits; no exponent, NaN or infinity). A foreign
    /// value that overflows `Int` yields nil rather than trapping.
    private static func parseInteger(_ value: String?) -> Int? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var index = trimmed.startIndex
        var negative = false
        if trimmed[index] == "+" { index = trimmed.index(after: index) }
        else if trimmed[index] == "-" { negative = true; index = trimmed.index(after: index) }
        guard index < trimmed.endIndex else { return nil }
        var result = 0
        for character in trimmed[index...] {
            guard character.isASCII, let digit = character.wholeNumberValue, (0...9).contains(digit) else {
                return nil
            }
            let (multiplied, overflowMul) = result.multipliedReportingOverflow(by: 10)
            guard !overflowMul else { return nil }
            let (added, overflowAdd) = multiplied.addingReportingOverflow(digit)
            guard !overflowAdd else { return nil }
            result = added
        }
        return negative ? -result : result
    }
}

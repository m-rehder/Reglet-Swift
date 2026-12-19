import Foundation
import RegletCore
import RegletXml

/// Reads a DOCX package (subset) into the content model: paragraphs,
/// headings, text with formatting, (simple) lists, tables, page breaks, page
/// number fields, sections (page size/margins/orientation) and metadata from
/// core/settings. Text in hyperlinks, content controls and tracked insertions
/// is read along, tabs and line breaks as `\t`/`\n`. Layout is not preserved;
/// unmappable content (e.g. images, footnotes/endnotes, header/footer content,
/// nested lists) is reported instead of being swallowed.
public enum DocxDocumentReader {
    private static let w = DocxConstants.wordprocessingML
    private static let dc = DocxConstants.dublinCoreNamespace
    private static let cp = DocxConstants.corePropertiesNamespace
    private static let dcterms = DocxConstants.dublinCoreTermsNamespace
    private static let r = DocxConstants.relationships
    private static let a = DocxConstants.drawingMainNamespace
    private static let wp = DocxConstants.drawingWordprocessingNamespace

    private static func name(_ namespace: String, _ localName: String) -> XmlName {
        XmlName(namespace: namespace, localName: localName)
    }

    private static let wP = name(DocxConstants.wordprocessingML, "p")
    private static let wTbl = name(DocxConstants.wordprocessingML, "tbl")
    private static let wSdt = name(DocxConstants.wordprocessingML, "sdt")
    private static let wCustomXml = name(DocxConstants.wordprocessingML, "customXml")
    private static let wSectPr = name(DocxConstants.wordprocessingML, "sectPr")
    private static let wR = name(DocxConstants.wordprocessingML, "r")
    private static let wHyperlink = name(DocxConstants.wordprocessingML, "hyperlink")
    private static let wFldSimple = name(DocxConstants.wordprocessingML, "fldSimple")
    private static let wFldChar = name(DocxConstants.wordprocessingML, "fldChar")
    private static let wInstrText = name(DocxConstants.wordprocessingML, "instrText")
    private static let wText = name(DocxConstants.wordprocessingML, "t")
    private static let wDelText = name(DocxConstants.wordprocessingML, "delText")
    private static let wDelInstrText = name(DocxConstants.wordprocessingML, "delInstrText")
    private static let wTab = name(DocxConstants.wordprocessingML, "tab")
    private static let wCr = name(DocxConstants.wordprocessingML, "cr")
    private static let wBr = name(DocxConstants.wordprocessingML, "br")
    private static let wNoBreakHyphen = name(DocxConstants.wordprocessingML, "noBreakHyphen")
    private static let wSoftHyphen = name(DocxConstants.wordprocessingML, "softHyphen")
    private static let wDrawing = name(DocxConstants.wordprocessingML, "drawing")
    private static let wPict = name(DocxConstants.wordprocessingML, "pict")
    private static let wObject = name(DocxConstants.wordprocessingML, "object")
    private static let wFootnoteReference = name(DocxConstants.wordprocessingML, "footnoteReference")
    private static let wEndnoteReference = name(DocxConstants.wordprocessingML, "endnoteReference")
    private static let wRPr = name(DocxConstants.wordprocessingML, "rPr")

    /// Elements whose children are read like runs of the surrounding paragraph.
    private static let runContainers: Set<String> = [
        "hyperlink", "smartTag", "customXml", "dir", "bdo",
    ]

    /// Reads a DOCX from the bytes into the content model. `password` opens an encrypted DOCX.
    /// - Throws: `RegletError.validation` if the package is malformed.
    public static func read(
        _ input: [UInt8], password: String? = nil, keepMacros: Bool = false, isCancelled: () -> Bool = { false }
    ) throws -> ReadResult {
        try ReaderGuard.run("DOCX") {
            var input = input
            // A Flat OPC file (one XML file, ADR-0053) is read as the package it describes, which is also the source.
            if DocxFlatOpc.isXml(input) { input = try DocxFlatOpc.toPackage(input) }
            // OF-E01: an encrypted DOCX is a compound file; the package inside it is the source.
            if DocxAgileEncryption.isEncrypted(input) {
                guard let password, !password.isEmpty else {
                    throw RegletError.validation("The DOCX is encrypted; a password is required.")
                }
                input = try DocxAgileEncryption.decrypt(input, password: password)
            }
            let zip = try ZipReader(input)
            let warnings = Warnings()
            let document = try parse(
                zip, warnings, sourcePackage: input, keepMacros: keepMacros, isCancelled: isCancelled)
            SourcePreservation.markPristine(document)
            return ReadResult(document: document, warnings: warnings.items)
        }
    }

    private static func parse(
        _ zip: ZipReader,
        _ warnings: Warnings,
        sourcePackage: [UInt8],
        keepMacros: Bool,
        isCancelled: () -> Bool
    ) throws -> PortableDocument {
        guard let documentXml = try readXml(zip, DocxConstants.documentPart) else {
            throw RegletError.validation(
                "The DOCX package contains no word/document.xml.")
        }
        if documentXml.name.namespace == DocxStrict.wordNamespace {
            let transitional = try DocxStrict.toTransitional(zip)
            return try parse(
                try ZipReader(transitional), warnings, sourcePackage: transitional, keepMacros: keepMacros, isCancelled: isCancelled)
        }
        let metadata = try readMetadata(zip, keepMacros, warnings)
        if isCancelled() { throw RegletError.write("The read operation was cancelled.") }

        let (numbering, numberingOrder) = try readNumbering(zip)
        let stylesPart = try readXml(zip, DocxConstants.stylesPart)
        let paragraphLinks = DocxStyleReading.readStyleLinks(stylesPart, "paragraph")
        let characterLinks = DocxStyleReading.readStyleLinks(stylesPart, "character")
        let paragraphFormats = DocxStyleReading.resolveStyleFormats(paragraphLinks) { $0.paragraph }
        let paragraphRunFormats = DocxStyleReading.resolveStyleFormats(paragraphLinks) { $0.run }
        let characterFormats = DocxStyleReading.resolveStyleFormats(characterLinks) { $0.run }
        let paragraphDefaults = DocxStyleReading.readParagraphDefaults(stylesPart)
        var namedStyles = try DocxStyleReading.readNamedStyles(stylesPart, paragraphFormats, paragraphRunFormats)
        var resources = DocxResources(
            zip: zip,
            relationships: try readRelationships(zip),
            externalRelationships: try readExternalRelationships(zip))
        resources.headingStyles = try readHeadingStyles(zip)
        resources.numbering = numbering
        resources.evenAndOddHeaders = try readXml(zip, DocxConstants.settingsPart)?.firstElement(w, "evenAndOddHeaders")
            .map(DocxStyleReading.isOn) ?? false
        resources.defaultFontSize = try DocxStyleReading.readDocumentDefaults(stylesPart).fontSize
        resources.tableStyles = readTableStyles(stylesPart)
        resources.paragraphDefaults = paragraphDefaults
        resources.defaultParagraphStyleId = defaultStyleId(stylesPart, "paragraph", paragraphLinks)
        resources.paragraphStyleFormatsWithDefaults =
            DocxStyleReading.withParagraphDefaults(paragraphDefaults, paragraphFormats)
        resources.paragraphRunFormats = paragraphRunFormats
        resources.namedStyleIds = Set(namedStyles.compactMap(\.styleName))
        resources.notes = try readNotes(zip, numbering, resources, warnings)
        resources.comments = DocxComments.read(
            try readXml(zip, DocxConstants.commentsPart),
            try readXml(zip, DocxConstants.commentsExtendedPart),
            warn: { warnings.warn($0) })
        let sections = try readSections(
            documentXml, numbering, resources, warnings, isCancelled)
        let characterStyles = try DocxStyleReading.readCharacterStyles(stylesPart, characterFormats)
        // A link is only kept when its target is in the model or a style the writer generates,
        // so a rewritten package never references a style it does not contain.
        let characterNames = Set(characterStyles.map(\.name))
        namedStyles = namedStyles.map { style in
            guard let link = style.linkedStyleName, !characterNames.contains(link),
                  !DocxStyleReading.builtInStyleIds.contains(link) else { return style }
            return style.copy { $0.linkedStyleName = nil }
        }
        return try PortableDocument(
            metadata, sections: sections,
            defaults: try DocxStyleReading.readDocumentDefaults(stylesPart)
                .with(addParagraphSpacing: addsParagraphSpacing(try readXml(zip, DocxConstants.settingsPart))),
            styles: namedStyles,
            characterStyles: characterStyles,
            // Level indents that are both the defaults are left unset in the model (nil means the default; our writer
            // always states them). The items were read against the levels as written (itemStyle).
            numbering: try numberingOrder.map(withoutDefaultIndents),
            sourcePackage: sourcePackage,
            sourceHasUnmodelledContent: !warnings.items.isEmpty,
            sourceUnmodelledWarnings: warnings.items.map(\.message))
            .with(sourceStyles: namedStyles)
    }

    private struct DocxResources {
        let bookmarks = BookmarkState()
        /// The comments of `word/comments.xml` by their `w:id` (ADR-0026).
        var comments: [String: DocxComments.Entry] = [:]
        /// The ids of the comments already placed in the text; a reference without a range start places a point comment.
        let commentsPlaced = CommentPlacement()
        /// The next model id for a tracked change (ADR-0027); every `w:ins`/`w:del` element is a change of its own.
        let revisionIds = RevisionCounter()
        /// The media budget of this read (a reference type, so copies of the resources share it).
        let media = ReaderGuard.MediaBudget()
        /// The chart point budget of this read.
        let charts = ReaderGuard.ChartBudget()
        let zip: ZipReader
        var relationships: [String: String]
        var notes: [NoteKey: Footnote]?
        var externalRelationships: [String: String]?
        /// Paragraph style id → heading level 1–6 (from styles.xml).
        var headingStyles: [String: Int] = [:]
        /// The numbering definitions (numbering.xml), for the lists inside text boxes.
        var numbering: [String: NumberingDefinition] = [:]
        var tableStyles: [String: TableStyle] = [:]
        var defaultFontSize = DocumentDefaults.default.fontSize
        /// Whether the content being read stands in a table cell.
        var inTableCell = false
        /// `w:pPrDefault/w:pPr` without the writer's own defaults.
        var paragraphDefaults: XmlElement?
        /// The id of the default paragraph style (`w:default="1"`, usually Normal): a paragraph without `w:pStyle` has
        /// its formatting, as in Word.
        var defaultParagraphStyleId: String?
        /// Paragraph style id → `w:pPr` resolved over `w:basedOn`, on top of the defaults.
        var paragraphStyleFormatsWithDefaults: [String: XmlElement?] = [:]
        /// Paragraph style id → `w:rPr` resolved over `w:basedOn`.
        var paragraphRunFormats: [String: XmlElement?] = [:]
        /// The ids of the named styles kept in the model.
        var namedStyleIds: Set<String> = []
        /// Whether the settings turn on different bands for even pages (`w:evenAndOddHeaders`); Word ignores the even
        /// bands otherwise.
        var evenAndOddHeaders = false

        /// The non-empty run formatting of a paragraph style.
        func runFormat(_ styleName: String?) throws -> RunFormat? {
            guard let styleName, let rPr = paragraphRunFormats[styleName] ?? nil else { return nil }
            let format = RunFormat.of(try DocxStyleReading.readTextRun("", rPr))
            return format.isEmpty ? nil : format
        }

        /// What a paragraph of the style inherits: the style over the defaults.
        func inherited(_ styleName: String?) -> XmlElement? {
            guard let styleName else { return paragraphDefaults }
            return (paragraphStyleFormatsWithDefaults[styleName] ?? nil) ?? paragraphDefaults
        }
    }

    private final class RevisionCounter {
        var next = 0
    }

    private final class CommentPlacement {
        var ids = Set<String>()
    }

    private final class BookmarkState {
        var open: [String: Bookmark] = [:]
    }

    private struct NoteKey: Hashable {
        let endnote: Bool
        let id: String
    }

    /// Collects read warnings as unique messages (a document reports each
    /// unmappable feature once).
    private final class Warnings {
        private(set) var items: [ReadWarning] = []
        // Beside the list: searching it for each of many different warnings was quadratic.
        private var seen = Set<String>()

        func warn(_ message: String) {
            if seen.insert(message).inserted {
                items.append(ReadWarning(message))
            }
        }
    }

    // MARK: - Styles / relationships / metadata

    /// Whether the document's settings say the spaces between paragraphs add up (`w:doNotUseHTMLParagraphAutoSpacing`
    /// in `w:compat`); without it Word uses the larger of the two.
    private static func addsParagraphSpacing(_ settings: XmlElement?) -> Bool {
        guard let setting = settings?.firstElement(w, "compat")?.firstElement(w, "doNotUseHTMLParagraphAutoSpacing") else {
            return false
        }
        return ["1", "true", "on", nil].contains(setting.attribute(w, "val"))
    }

    /// The id of the default style of one kind (`w:default="1"`, ISO/IEC 29500-1 17.7.4.17), or nil when the document
    /// marks none or the marked style is not among `links`. Several marked: the first one.
    private static func defaultStyleId(
        _ styles: XmlElement?, _ type: String, _ links: [String: DocxStyleReading.StyleLink]
    ) -> String? {
        for style in styles?.elements(w, "style") ?? [] {
            if style.attribute(w, "type") == type, ["1", "true", "on"].contains(style.attribute(w, "default") ?? ""),
               let id = style.attribute(w, "styleId"), !id.isEmpty, links[id] != nil {
                return id
            }
        }
        return nil
    }

    /// Heading levels of the paragraph styles. Localized Word documents use
    /// style ids like "berschrift1" or "Titre1"; the level therefore comes from
    /// the style's `w:outlineLvl` or its built-in name ("heading 1"), following
    /// `w:basedOn`.
    private static func readHeadingStyles(_ zip: ZipReader) throws -> [String: Int] {
        var result: [String: Int] = [:]
        guard let styles = try readXml(zip, DocxConstants.stylesPart) else {
            return result
        }

        var byId: [String: XmlElement] = [:]
        for style in styles.elements(w, "style") {
            if style.attribute(w, "type") == "paragraph",
               let id = style.attribute(w, "styleId") {
                if byId[id] == nil { byId[id] = style }
            }
        }

        // The level comes from the first style along the w:basedOn chain that has one; each style is
        // resolved once (StyleChain), so a crafted long chain costs linear time.
        let levels = StyleChain.resolveAll(
            Array(byId.keys),
            parent: { byId[$0]?.firstElement(w, "basedOn")?.attribute(w, "val") },
            has: { byId[$0] != nil },
            base: Int?.none
        ) { inherited, id in byId[id].flatMap(headingLevelOf) ?? inherited }
        for (id, level) in levels {
            if let level, level > 0 { result[id] = level }
        }

        return result

        func headingLevelOf(_ style: XmlElement) -> Int? {
            if let styleName = style.firstElement(w, "name")?.attribute(w, "val"),
               styleName.count >= 8,
               styleName.lowercased().hasPrefix("heading "),
               let named = parseNoneInteger(styleName.dropFirst(8)) {
                // A leading "heading N" wins; an out-of-range N yields nil
                // rather than falling through to outlineLvl (like .NET).
                return (1...6).contains(named) ? named : nil
            }

            // 0 marks a style that states body text (Word's "TOC Heading" is based on "heading 1" with level 9): it does not
            // take the level of its base.
            return outlineLevel(style.firstElement(w, "pPr"))
        }
    }

    /// The heading level of a w:outlineLvl: 1 to 6, 0 for body text and levels Reglet has no heading for, nil without one.
    private static func outlineLevel(_ pPr: XmlElement?) -> Int? {
        guard let outline = pPr?.firstElement(w, "outlineLvl")?.attribute(w, "val"),
              let value = parseNoneInteger(Substring(outline)) else { return nil }
        return (0...5).contains(value) ? value + 1 : 0
    }

    /// Parses a non-negative integer with .NET's `NumberStyles.None`: digits
    /// only, no sign and no surrounding whitespace.
    private static func parseNoneInteger(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return Int(text)
    }

    /// The relationships part of a part: `word/_rels/document.xml.rels` for `word/document.xml`.
    private static func relationshipsPart(_ part: String) -> String {
        let slash = part.lastIndex(of: "/")
        let directory = slash.map { String(part[...$0]) } ?? ""
        let name = slash.map { String(part[part.index(after: $0)...]) } ?? part
        return directory + "_rels/" + name + ".rels"
    }

    /// Reads the internal relationships of a part (media targets etc.), resolved against that part as .NET does.
    private static func readRelationships(_ zip: ZipReader, part: String = "word/document.xml") throws -> [String: String] {
        var result: [String: String] = [:]
        guard let relationships = try readXml(zip, relationshipsPart(part)) else {
            return result
        }

        for relationship in relationships.elements {
            guard let id = relationship.attribute("", "Id"),
                  let target = relationship.attribute("", "Target"),
                  relationship.attribute("", "TargetMode") != "External",
                  !target.contains("?"), !target.contains("#"),
                  let resolved = resolveTarget(target, from: part) else {
                continue
            }
            result[id] = resolved.removingPercentEncoding ?? resolved
        }

        return result
    }

    /// Resolves a relationship target against the part that owns the relationships.
    private static func resolveTarget(_ target: String, from part: String) -> String? {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var components = part.split(separator: "/").dropLast().map(String.init)
        for piece in target.split(separator: "/") {
            if piece == ".." {
                guard !components.isEmpty else { return nil }
                components.removeLast()
            } else if piece != "." {
                components.append(String(piece))
            }
        }
        return components.joined(separator: "/")
    }

    /// The custom XML parts the document part points to (`customXml` relationships).
    private static func readCustomXmlParts(_ zip: ZipReader) throws -> [CustomXmlPart]? {
        guard let relationships = try readXml(zip, "word/_rels/document.xml.rels") else { return nil }
        var result: [CustomXmlPart] = []
        for relationship in relationships.elements
        where relationship.attribute("", "Type") == DocxConstants.customXmlRelationship
            && relationship.attribute("", "TargetMode") != "External" {
            guard let target = relationship.attribute("", "Target"),
                  let part = resolveTarget(target, from: DocxConstants.documentPart),
                  let entry = zip.allEntries.first(where: { $0.name == part }),
                  entry.uncompressedSize <= 16 * 1024 * 1024 else { continue }
            let bytes = try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes)

            var itemId: String?
            if let props = try readXml(zip, relsPartName(part))?.elements
                .first(where: { $0.attribute("", "Type") == DocxConstants.customXmlPropertiesRelationship }),
               let propsTarget = props.attribute("", "Target"),
               let propsPart = resolveTarget(propsTarget, from: part),
               let propsXml = try readXml(zip, propsPart),
               let raw = propsXml.attributes.first(where: { $0.name.localName == "itemID" })?.value,
               let guid = UUID(uuidString: raw.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))) {
                itemId = "{" + guid.uuidString + "}"
            }
            // Not well-formed or empty parts are skipped; the rest of the document stays readable.
            if let item = try? CustomXmlPart(xml: String(decoding: bytes, as: UTF8.self), itemId: itemId) {
                result.append(item)
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func relsPartName(_ part: String) -> String {
        guard let slash = part.lastIndex(of: "/") else { return "_rels/\(part).rels" }
        return part[..<slash] + "/_rels/" + part[part.index(after: slash)...] + ".rels"
    }

    /// The VBA project the document part points to (ADR-0028): kept only on request, otherwise reported and dropped.
    private static func readMacroProject(_ zip: ZipReader, _ keep: Bool, _ warnings: Warnings) throws -> MacroProject? {
        guard let relationships = try readXml(zip, "word/_rels/document.xml.rels"),
              let relationship = relationships.elements.first(where: {
                  $0.attribute("", "Type") == DocxConstants.vbaProjectRelationship
                      && $0.attribute("", "TargetMode") != "External"
              }),
              let target = relationship.attribute("", "Target"),
              let part = resolveTarget(target, from: DocxConstants.documentPart),
              let entry = zip.allEntries.first(where: { $0.name == part }),
              entry.uncompressedSize > 0 else { return nil }
        if !keep {
            warnings.warn("DOCX: the macro project is not read; set KeepMacros to keep it.")
            return nil
        }
        let bytes = try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes)
        return try MacroProject(data: bytes)
    }

    private static func readMetadata(_ zip: ZipReader, _ keepMacros: Bool, _ warnings: Warnings) throws -> DocumentMetadata {
        let core = try readXml(zip, DocxConstants.corePropertiesPart)
        var language: String?

        if let core {
            // Our writer stores the language as dc:language in core.xml; that
            // is the preferred source (readable property).
            language = core.descendants().first {
                $0.name == name(dc, "language")
            }?.allText
        }

        // Word itself usually stores the language in settings.xml as w:lang;
        // as a fallback.
        let settings = try readXml(zip, DocxConstants.settingsPart)
        if (language ?? "").isEmpty, let settings {
            language = settings.descendants().first {
                $0.name == name(w, "lang")
            }?.attribute(w, "val")
        }

        // Document variables (w:docVars) are the values of DOCVARIABLE fields.
        var variables: [String: String]?
        if let settings {
            for container in settings.elements(w, "docVars") {
                for docVar in container.elements(w, "docVar") {
                    if let variableName = docVar.attribute(w, "name"), !variableName.isEmpty {
                        if variables == nil { variables = [:] }
                        if variables![variableName] == nil {
                            variables![variableName] = docVar.attribute(w, "val") ?? ""
                        }
                    }
                }
            }
        }

        let customXmlParts = try readCustomXmlParts(zip)
        let macroProject = try readMacroProject(zip, keepMacros, warnings)
        guard let core else {
            return DocumentMetadata(
                language: language, variables: variables, customXmlParts: customXmlParts, macroProject: macroProject)
        }

        func readFirst(_ namespace: String, _ localName: String) -> String? {
            core.descendants().first {
                $0.name == name(namespace, localName)
            }?.allText
        }

        var created: Date?
        if let raw = readFirst(dcterms, "created"), let parsed = parseDate(raw, local: true) {
            created = parsed
        }

        var keywords: [String]?
        if let keywordText = readFirst(cp, "keywords"),
           !keywordText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keywords = keywordText
                .components(separatedBy: CharacterSet(charactersIn: ",;"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        return DocumentMetadata(
            title: readFirst(dc, "title"),
            author: readFirst(dc, "creator"),
            subject: readFirst(dc, "subject"),
            keywords: keywords,
            language: language,
            created: created,
            variables: variables,
            customXmlParts: customXmlParts,
            macroProject: macroProject)
    }

    /// Parses an ISO-8601 / W3CDTF timestamp the way .NET's
    /// `DateTimeOffset.TryParse(..., RoundtripKind)` does. Handles the
    /// timezone-qualified form Word writes first; falls back to a local
    /// timestamp and a date-only value.
    static func parseDate(_ text: String) -> Date? { parseDate(text, local: false) }

    /// `local`: a timestamp without an offset is local time (as .NET's RoundtripKind for the core properties), else UTC.
    static func parseDate(_ text: String, local: Bool) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }

        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.timeZone = local ? TimeZone.current : TimeZone(identifier: "UTC")
        for format in [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
        ] {
            fallback.dateFormat = format
            if let date = fallback.date(from: text) { return date }
        }
        return nil
    }

    /// Reads the external relationships (hyperlink targets) of
    /// word/document.xml.
    private static func readExternalRelationships(_ zip: ZipReader, part: String = "word/document.xml") throws -> [String: String] {
        var result: [String: String] = [:]
        guard let relationships = try readXml(zip, relationshipsPart(part)) else {
            return result
        }

        for relationship in relationships.elements {
            guard relationship.attribute("", "TargetMode") == "External",
                  let id = relationship.attribute("", "Id"),
                  let target = relationship.attribute("", "Target") else {
                continue
            }
            result[id] = target
        }

        return result
    }

    // MARK: - Notes

    /// Reads footnotes and endnotes into the model.
    private static func readNotes(
        _ zip: ZipReader,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws -> [NoteKey: Footnote] {
        var notes: [NoteKey: Footnote] = [:]
        try readNoteFile(
            zip, "word/footnotes.xml", "footnote", endnote: false,
            numbering, resources, warnings, &notes)
        try readNoteFile(
            zip, "word/endnotes.xml", "endnote", endnote: true,
            numbering, resources, warnings, &notes)
        return notes
    }

    private static func readNoteFile(
        _ zip: ZipReader,
        _ path: String,
        _ elementName: String,
        endnote: Bool,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings,
        _ notes: inout [NoteKey: Footnote]
    ) throws {
        guard let root = try readXml(zip, path) else { return }

        for note in root.elements(w, elementName) {
            let type = note.attribute(w, "type")
            if type == "separator" || type == "continuationSeparator"
                || type == "continuationNotice" {
                continue
            }
            guard let id = note.attribute(w, "id") else { continue }

            let blocks = BlockCollector()
            for child in note.elements {
                try parseBodyElement(child, blocks, numbering, resources, warnings)
            }

            let footnote = Footnote(blocks: blocks.toList(), kind: endnote ? .endnote : .footnote)
            footnote.sourceId = Int(id)
            notes[NoteKey(endnote: endnote, id: id)] = footnote
        }
    }

    // MARK: - Sections

    private static func readSections(
        _ documentXml: XmlElement,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings,
        _ isCancelled: () -> Bool
    ) throws -> [Section] {
        guard let body = documentXml.firstElement(w, "body") else {
            throw RegletError.validation("word/document.xml contains no w:body.")
        }

        var sections: [Section] = []
        let currentBlocks = BlockCollector()
        var pendingSectionProps: SectionProps?
        var previousProps: SectionProps?

        let bodyElements = body.elements
        // Only the last element before the body's sectPr can be the closing paragraph.
        let closing = bodyElements.lastIndex { $0.name != wSectPr }
            .flatMap { isBodyClosingParagraph(bodyElements, $0) ? bodyElements[$0] : nil }
        for child in withTablesOfContents(bodyElements) {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            if child === closing { continue }

            if child.name == wSectPr {
                pendingSectionProps = parseSectionProperties(child)
                break // Das body-level sectPr steht am Ende.
            }

            if child.name == wP,
               let boundarySectPr = child.firstElement(w, "pPr")?.firstElement(w, "sectPr") {
                // The paragraph with the section end may itself carry text.
                try parseParagraph(child, currentBlocks, numbering, resources, warnings)
                previousProps = inherit(parseSectionProperties(boundarySectPr), previousProps)
                sections.append(try buildSection(currentBlocks.take(), previousProps, numbering, resources, warnings))
                continue
            }

            try parseBodyElement(child, currentBlocks, numbering, resources, warnings)
        }

        sections.append(try buildSection(
            currentBlocks.take(), inherit(pendingSectionProps, previousProps), numbering, resources, warnings))
        return sections
    }

    /// A section without a band reference of a kind shows the band of the section before it (Word); an explicit reference,
    /// even to an empty band, stays its own.
    private static func inherit(_ props: SectionProps?, _ previous: SectionProps?) -> SectionProps? {
        guard var props, let previous else { return props }
        props.headerReference = props.headerReference ?? previous.headerReference
        props.footerReference = props.footerReference ?? previous.footerReference
        props.evenHeaderReference = props.evenHeaderReference ?? previous.evenHeaderReference
        props.evenFooterReference = props.evenFooterReference ?? previous.evenFooterReference
        return props
    }

    private static func buildSection(
        _ blocks: [Block],
        _ props: SectionProps?,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws -> Section {
        guard let p = props else {
            return try Section(blocks: blocks)
        }
        return try Section(
            blocks: blocks,
            pageSize: p.pageSize,
            orientation: p.orientation,
            margins: p.margins,
            header: try readBand(p.headerReference, numbering, resources, warnings),
            footer: try readBand(p.footerReference, numbering, resources, warnings),
            firstHeader: try readBand(p.firstHeaderReference, numbering, resources, warnings, keepEmpty: true),
            firstFooter: try readBand(p.firstFooterReference, numbering, resources, warnings, keepEmpty: true),
            // Without w:evenAndOddHeaders Word shows the default bands on even pages too.
            evenHeader: resources.evenAndOddHeaders ? try readBand(p.evenHeaderReference, numbering, resources, warnings) : nil,
            evenFooter: resources.evenAndOddHeaders ? try readBand(p.evenFooterReference, numbering, resources, warnings) : nil,
            pageNumberStart: p.pageNumberStart,
            textColumns: p.textColumns,
            startType: p.startType,
            pageBorders: p.pageBorders,
            headerDistance: p.headerDistance, footerDistance: p.footerDistance,
            pageNumberFormat: p.pageNumberFormat)
    }

    /// Reads a header/footer part referenced by a sectPr relationship.
    private static func readBand(
        _ relationshipId: String?,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings,
        keepEmpty: Bool = false
    ) throws -> HeaderFooter? {
        guard let relationshipId,
              let path = resources.relationships[relationshipId] else {
            return nil
        }

        guard let xml = try readXml(resources.zip, path) else {
            warnings.warn("DOCX: the header/footer part '\(path)' is missing.")
            return nil
        }

        // Pictures and links of a header or footer point into its own relationships part.
        var bandResources = resources
        bandResources.relationships = try readRelationships(resources.zip, part: path)
        bandResources.externalRelationships = try readExternalRelationships(resources.zip, part: path)
        let blocks = BlockCollector()
        for child in xml.elements where !isClosingParagraph(child, in: xml) {
            try parseBodyElement(child, blocks, numbering, bandResources, warnings)
        }

        let result = blocks.toList()
        // An empty first-page band is kept: with w:titlePg it means "no band on page 1", while nil would fall back to the
        // default band.
        return result.isEmpty && !keepEmpty ? nil : HeaderFooter(blocks: result)
    }

    // MARK: - Block parsing

    /// Reads an element of the body (or a cell): paragraph, table or content
    /// control.
    private static func parseBodyElement(
        _ element: XmlElement,
        _ blocks: BlockCollector,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws {
        ReaderGuard.ensureStack()
        if element.name == wP {
            try parseParagraph(element, blocks, numbering, resources, warnings)
        } else if element.name == wTbl {
            try blocks.add(readTable(element, numbering, resources, warnings))
        } else if element.name == wSdt,
                  let content = element.firstElement(w, "sdtContent") {
            for child in withTablesOfContents(content.elements) {
                try parseBodyElement(child, blocks, numbering, resources, warnings)
            }
        } else if element.name == tocGroup {
            try readTableOfContents(element, blocks, numbering, resources, warnings)
        } else if element.name == wCustomXml {
            for child in element.elements {
                try parseBodyElement(child, blocks, numbering, resources, warnings)
            }
        }
    }

    /// The element that holds the paragraphs of a table of contents field (`withTablesOfContents`).
    private static let tocGroup = XmlName(namespace: "urn:reglet:docx-reader", localName: "table-of-contents")

    /// The elements with the paragraphs of a `TOC` field that runs over several paragraphs (as Word writes one: it
    /// begins in the first entry and ends in the last) held together in one `tocGroup` element, so they become one
    /// `TableOfContents` with its entries. A field that ends in its own paragraph, or one with a section break or
    /// something other than paragraphs inside, stays as it is.
    private static func withTablesOfContents(_ list: [XmlElement]) -> [XmlElement] {
        let closes = tocCloses(list)
        var result: [XmlElement] = []
        var index = 0
        while index < list.count {
            let end = closes[index]
            if end > 0 {
                let group = XmlElement(name: tocGroup)
                for element in list[index...end] { group.appendChild(element) }
                result.append(group)
                index = end + 1
                continue
            }
            result.append(list[index])
            index += 1
        }
        return result
    }

    /// For each paragraph that opens a `TOC` field, the index of the paragraph that closes it (the first after it
    /// where the fields begun since are all ended and one more), when that comes before a section break or anything
    /// other than a paragraph; otherwise -1. One pass: each paragraph's field count is taken once, and the open TOC
    /// fields wait in a heap by the depth that closes them (a file can hold many that never close).
    private static func tocCloses(_ list: [XmlElement]) -> [Int] {
        var closes = [Int](repeating: -1, count: list.count)
        var open = TocHeap() // index, by the depth that closes it (deepest first)
        var depth = 0 // fields begun less ended, over the paragraphs so far
        for (index, element) in list.enumerated() {
            if element.name != wP || element.firstElement(w, "pPr")?.firstElement(w, "sectPr") != nil {
                open = TocHeap()
                depth = 0
                continue
            }

            depth += fieldDepthChange(element)
            while let top = open.top, depth <= top.close {
                open.pop()
                closes[top.index] = index
            }

            if openTocBegin(element) != nil {
                // Closed where the depth after this paragraph falls by one.
                open.push(index: index, close: depth - 1)
            }
        }
        return closes
    }

    /// A max-heap of open TOC fields by the depth that closes them.
    private struct TocHeap {
        private var items: [(index: Int, close: Int)] = []

        var top: (index: Int, close: Int)? { items.first }

        mutating func push(index: Int, close: Int) {
            items.append((index, close))
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard items[child].close > items[parent].close else { break }
                items.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() {
            items.swapAt(0, items.count - 1)
            items.removeLast()
            var parent = 0
            while true {
                let left = 2 * parent + 1, right = left + 1
                var largest = parent
                if left < items.count, items[left].close > items[largest].close { largest = left }
                if right < items.count, items[right].close > items[largest].close { largest = right }
                if largest == parent { break }
                items.swapAt(parent, largest)
                parent = largest
            }
        }
    }

    /// The fldChar elements of a paragraph in document order, each with the element that holds it.
    private static func fieldChars(_ element: XmlElement, _ result: inout [(char: XmlElement, parent: XmlElement)]) {
        for child in element.elements {
            if child.name == wFldChar { result.append((child, element)) } else { fieldChars(child, &result) }
        }
    }

    /// The run (a child of the paragraph) that begins a `TOC` field the paragraph leaves open, when that is the only
    /// field it leaves open; otherwise nil.
    private static func openTocBegin(_ paragraph: XmlElement) -> XmlElement? {
        var open: [(run: XmlElement, code: String)] = []
        func walk(_ element: XmlElement) {
            for child in element.elements {
                if child.name == wFldChar {
                    switch child.attribute(w, "fldCharType") {
                    case "begin": open.append((element, ""))
                    case "end" where !open.isEmpty: open.removeLast()
                    default: break
                    }
                } else if child.name == wInstrText, !open.isEmpty {
                    open[open.count - 1].code += child.text
                }
                walk(child)
            }
        }
        walk(paragraph)
        guard open.count == 1, open[0].run.name == wR,
              paragraph.elements.contains(where: { $0 === open[0].run }),
              open[0].code.drop(while: \.isWhitespace).uppercased().hasPrefix("TOC") else { return nil }
        return open[0].run
    }

    /// The fields a paragraph begins less the fields it ends.
    private static func fieldDepthChange(_ paragraph: XmlElement) -> Int {
        var chars: [(char: XmlElement, parent: XmlElement)] = []
        fieldChars(paragraph, &chars)
        return chars.reduce(0) { total, entry in
            switch entry.char.attribute(w, "fldCharType") {
            case "begin": return total + 1
            case "end": return total - 1
            default: return total
            }
        }
    }

    /// A `TOC` field over several paragraphs: its entries as the document shows them, without the field's begin, code
    /// and separator (first paragraph) and its end (last paragraph), each read as a paragraph.
    private static func readTableOfContents(
        _ group: XmlElement,
        _ blocks: BlockCollector,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws {
        let paragraphs = group.elements.map { $0.copy() }
        let first = paragraphs[0]
        let runs = first.elements(w, "r")
        let beginRun = openTocBegin(first)
        let begin = runs.firstIndex { $0 === beginRun } ?? 0
        let separate = runs[begin...].firstIndex { $0.firstElement(w, "fldChar")?.attribute(w, "fldCharType") == "separate" }
        let fieldRuns = runs[begin..<(separate.map { $0 + 1 } ?? runs.count)]
        let code = fieldRuns.prefix(separate.map { $0 - begin } ?? fieldRuns.count)
            .map { $0.elements(w, "instrText").map(\.text).joined() }.joined()
        for run in fieldRuns { first.removeChild(run) }

        // The field's end: the last end in the last paragraph.
        var chars: [(char: XmlElement, parent: XmlElement)] = []
        fieldChars(paragraphs[paragraphs.count - 1], &chars)
        if let end = chars.last(where: { $0.char.attribute(w, "fldCharType") == "end" }) {
            removeDescendant(end.parent, from: paragraphs[paragraphs.count - 1])
        }

        let collected = BlockCollector()
        for paragraph in paragraphs {
            try parseParagraph(paragraph, collected, numbering, resources, warnings)
        }

        let read = collected.toList()
        if separate == nil || read.contains(where: { !($0 is Paragraph) }) {
            // Not entries a table of contents can hold (no result, or a list or heading inside): the paragraphs as
            // they are, without the field.
            for block in read { try blocks.add(block) }
            return
        }

        let entries = read.compactMap { $0 as? Paragraph }.filter { !$0.inlines.isEmpty }
        try blocks.add(TableOfContents(maxLevel: tocLevels(code), entries: entries.isEmpty ? nil : entries))
    }

    /// Removes `target` from the tree under `root` (from the element that holds it).
    private static func removeDescendant(_ target: XmlElement, from root: XmlElement) {
        for child in root.elements {
            if child === target {
                root.removeChild(child)
                return
            }
            removeDescendant(target, from: child)
        }
    }

    /// The deepest level of a TOC field code's `\o "1-3"` switch (1–6), or 3.
    private static func tocLevels(_ code: String) -> Int {
        guard let expression = try? NSRegularExpression(pattern: #"\\o\s*"?\s*\d+\s*-\s*(\d+)"#),
              let match = expression.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
              let range = Range(match.range(at: 1), in: code),
              code[range].allSatisfy({ $0.isASCII && $0.isNumber }), let level = Int(code[range]) else { return 3 }
        return min(max(level, 1), 6)
    }

    /// Parses a paragraph and appends it to `blocks`: list paragraphs become
    /// list items of the currently open list (or a new one), all others to
    /// paragraph/heading/page-break blocks. Hard page breaks split a normal
    /// paragraph into several paragraphs with a page break between them.
    private static func parseParagraph(
        _ p: XmlElement,
        _ blocks: BlockCollector,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws {
        let pPr = p.firstElement(w, "pPr")
        // A paragraph without w:pStyle has the default paragraph style (usually Normal), as one that names it.
        let styleName = pPr?.firstElement(w, "pStyle")?.attribute(w, "val") ?? resources.defaultParagraphStyleId
        // The formatting of the referenced style counts for the paragraph; its own properties win.
        let effective = DocxStyleReading.effectiveParagraphProperties(pPr, resources.inherited(styleName))
        // ADR-0010: the run formatting of the paragraph style stays on the style, the runs carry
        // their own formatting only.
        let runFormat = try resources.runFormat(styleName)
        let reader = InlineReader(resources, warnings, inlineImages: true)
        var segments = try reader.read(p)

        // A picture in the line of text stays there (InlineImage); a paragraph of pictures alone becomes image blocks,
        // unless the paragraph centres them or sets them right: an image block has no alignment of its own.
        let aligned = ["center", "right"].contains(effective?.firstElement(w, "jc")?.attribute(w, "val") ?? "")
        let hasText = aligned || segments.joined().contains { inline in
            if let run = inline as? TextRun { return !run.text.allSatisfy(\.isWhitespace) }
            return !(inline is InlineImage || inline is Bookmark || inline is BookmarkEnd || inline is Comment
                || inline is CommentEnd || inline is TrackedChange || inline is TrackedChangeEnd)
        }
        if !hasText && !reader.inLine.isEmpty {
            segments = segments.map { $0.filter { !($0 is InlineImage) } }
        }
        for image in reader.images where !hasText || !reader.inLine.contains(ObjectIdentifier(image)) {
            try blocks.add(image)
        }

        if let numPr = effective?.firstElement(w, "numPr"),
           let list = readListKind(numPr, numbering, warnings) {
            let inlines = merge(segments, warnings)
            // A list item keeps the formatting of its paragraph (style and own) with the run formatting of its style;
            // its indent is the one Word lays it out with, stated against the level's (itemStyle).
            let index = min(list.level, NumberingDefinition.maxLevels - 1)
            var itemStyle = try self.itemStyle(pPr, styleName, effective, list.definition.levels[index], index, resources)
            itemStyle = runFormat?.applyTo(itemStyle) ?? itemStyle
            blocks.addListItem(
                list.definition, list.level,
                // Word numbers an empty list paragraph too.
                inlines.isEmpty && !isEmptyParagraph(p)
                    ? ListItem(blocks: [])
                    : ListItem(Paragraph(inlines: inlines, style: itemStyle)))
            blocks.continuationLeft = ListIndents.itemLeft(list.definition.levels[index], index, itemStyle)
            return
        }

        if let level = headingLevel(styleName, pPr, resources) {
            let read = try DocxStyleReading.readParagraphStyle(effective)
            var style = runFormat?.applyTo(read) ?? read
            if let styleName, resources.headingStyles[styleName] != nil {
                // The document defines its heading style: what it leaves unset is off or zero, as in Word, not the
                // writers' heading defaults (bold, space before, kept with the next paragraph).
                style = style.copy {
                    $0.bold = $0.bold ?? false
                    $0.spaceBefore = $0.spaceBefore ?? .zero
                    $0.keepWithNext = $0.keepWithNext ?? false
                }
            }
            try blocks.add(Heading(
                HeadingLevel(rawValue: level)!, inlines: merge(segments, warnings),
                style: style.with(styleName: styleName)))
            return
        }

        var paragraphStyle = try DocxStyleReading.readParagraphStyle(effective)
        if let runFormat { paragraphStyle = runFormat.applyTo(paragraphStyle) }

        // ADR-0011: keep the formatting that came from the named style separately, so an edit of
        // the style definition after reading reaches the paragraph and the writer states only the
        // direct formatting.
        var sourceBase: ParagraphStyle?
        if let styleName {
            var base = try DocxStyleReading.readParagraphStyle(resources.inherited(styleName))
            if let runFormat { base = runFormat.applyTo(base) }
            sourceBase = base
            if resources.namedStyleIds.contains(styleName) {
                paragraphStyle = paragraphStyle.with(styleName: styleName)
            }
        }

        paragraphStyle = try liftMarkFont(paragraphStyle, &segments, p)

        // A further paragraph of a list item, as Word and Reglet write it: no number, the item's text indent and no
        // first-line indent of its own. It joins the item instead of following the list.
        if blocks.inList, let itemLeft = blocks.continuationLeft, segments.count == 1, !segments[0].isEmpty || isEmptyParagraph(p) {
            let inheritedFormat = styleName.flatMap { resources.paragraphStyleFormatsWithDefaults[$0] ?? nil } ?? resources.paragraphDefaults
            let own = indentOf(pPr?.firstElement(w, "ind"))
            let style = indentOf(inheritedFormat?.firstElement(w, "ind"))
            if let left = own.left ?? style.left, abs(left - itemLeft) < 0.01, abs(own.firstLine ?? style.firstLine ?? 0) < 0.01 {
                blocks.addToLastItem(Paragraph(
                    inlines: segments[0], style: paragraphStyle.copy { $0.leftIndent = nil; $0.firstLineIndent = nil },
                    sourceStyleBase: sourceBase))
                return
            }
        }

        // An empty paragraph is a line of its own (its mark gives it height), unless it only carries a section boundary.
        // Only a paragraph empty in the file counts: one whose drawing, picture or object was not mapped stays away.
        let keepsEmpty = segments.count == 1 && segments[0].isEmpty && pPr?.firstElement(w, "sectPr") == nil && isEmptyParagraph(p)
        for index in 0..<segments.count {
            // Empty pieces (e.g. a pure section boundary) are not adopted.
            if !segments[index].isEmpty || keepsEmpty {
                try blocks.add(Paragraph(
                    inlines: segments[index], style: paragraphStyle, sourceStyleBase: sourceBase))
            }

            if index < segments.count - 1 {
                try blocks.add(PageBreak())
            }
        }
    }

    /// The paragraph formatting of a list item. Its indent is the one Word lays the paragraph out with: the
    /// paragraph's own `w:ind` over the numbering level's over the paragraph style's, attribute by attribute (ISO/IEC
    /// 29500-1, 17.9.23). The model states it against the level's indent (`ListIndents`): the left indent as what the
    /// item adds to the level's, the first-line indent only when it differs from the level's. Spacing that the style's
    /// `w:contextualSpacing` takes away between list paragraphs is left to the writers' list spacing; a zero stays.
    private static func itemStyle(
        _ pPr: XmlElement?, _ styleName: String?, _ effective: XmlElement?, _ level: NumberingLevel, _ index: Int,
        _ resources: DocxResources
    ) throws -> ParagraphStyle {
        var style = try DocxStyleReading.readParagraphStyle(effective)
        let (styleLeft, styleFirst) = indentOf(resources.inherited(styleName)?.firstElement(w, "ind"))
        let (ownLeft, ownFirst) = indentOf(pPr?.firstElement(w, "ind"))
        let left = ownLeft ?? level.leftIndent?.points ?? styleLeft ?? 0
        let first = ownFirst ?? level.firstLineIndent?.points ?? styleFirst ?? 0
        let added = left - ListIndents.left(level, index)
        style = style.copy {
            $0.leftIndent = abs(added) < 0.01 ? nil : .unchecked(added)
            $0.firstLineIndent = abs(first - ListIndents.firstLine(level)) < 0.01 ? nil : .unchecked(first)
        }

        if let contextual = effective?.firstElement(w, "contextualSpacing"), DocxStyleReading.isOn(contextual) {
            // A zero stays: there is nothing for the contextual spacing to take away, and unset would let a writer put
            // its default spacing there.
            style = style.copy {
                $0.spaceBefore = $0.spaceBefore?.points == 0 ? $0.spaceBefore : nil
                $0.spaceAfter = $0.spaceAfter?.points == 0 ? $0.spaceAfter : nil
            }
        }
        return style
    }

    /// The left indent and the first-line indent (negative: hanging) a `w:ind` sets, in points; nil for one it does
    /// not set. A hanging indent wins over a first-line one (ISO/IEC 29500-1, 17.3.1.12).
    private static func indentOf(_ ind: XmlElement?) -> (left: Double?, firstLine: Double?) {
        guard let ind else { return (nil, nil) }
        let left = DocxStyleReading.tryPoints(ind.attribute(w, "left") ?? ind.attribute(w, "start"))
        let firstLine = DocxStyleReading.tryPoints(ind.attribute(w, "hanging")).map { -$0 }
            ?? DocxStyleReading.tryPoints(ind.attribute(w, "firstLine"))
        return (left, firstLine)
    }

    /// A paragraph font Word stores on the mark and on every run (as Reglet writes `ParagraphStyle.fontFamily` and
    /// `fontSize`, also on every field run since 1.7.2): when all text runs share the mark's font or size, or the
    /// paragraph has fields whose runs all carry it, it becomes the paragraph's again. Runs that carry exactly that value
    /// leave it to the paragraph, runs with their own keep theirs; a mark equal to the paragraph's font is dropped.
    private static func liftMarkFont(_ style: ParagraphStyle, _ segments: inout [[Inline]], _ paragraph: XmlElement) throws -> ParagraphStyle {
        // shortcut: runs inside hyperlinks keep the mark as it is; lift them too when such paragraphs need it.
        let inlines = segments.joined()
        guard !inlines.contains(where: { $0 is Hyperlink }), style.markFontFamily != nil || style.markFontSize != nil else { return style }
        let runs = inlines.compactMap { $0 as? TextRun }
        // The runs of the fields (fldChar/instrText and simple fields) show the formatting the fields have in the file.
        var fieldRuns: [TextRun] = []
        func collect(_ element: XmlElement, inSimpleField: Bool) throws {
            for child in element.elements {
                if child.name == XmlName(namespace: w, localName: "r") {
                    if inSimpleField || child.firstElement(w, "fldChar") != nil || child.firstElement(w, "instrText") != nil {
                        fieldRuns.append(try DocxStyleReading.readTextRun("", child.firstElement(w, "rPr")))
                    }
                } else {
                    try collect(child, inSimpleField: inSimpleField || child.name == XmlName(namespace: w, localName: "fldSimple"))
                }
            }
        }
        try collect(paragraph, inSimpleField: false)
        let family = style.markFontFamily, size = style.markFontSize
        let liftFamily = family != nil
            && (runs.allSatisfy { $0.fontFamily == family } || (!fieldRuns.isEmpty && fieldRuns.allSatisfy { $0.fontFamily == family }))
        let liftSize = size != nil
            && (runs.allSatisfy { $0.fontSize == size } || (!fieldRuns.isEmpty && fieldRuns.allSatisfy { $0.fontSize == size }))
        if liftFamily || liftSize {
            segments = segments.map { segment in
                segment.map { inline in
                    guard let run = inline as? TextRun,
                          (liftFamily && run.fontFamily == family) || (liftSize && run.fontSize == size) else { return inline }
                    var format = RunFormat.of(run)
                    if liftFamily && run.fontFamily == family { format.fontFamily = nil }
                    if liftSize && run.fontSize == size { format.fontSize = nil }
                    return format.toRun(run.text, characterStyleName: run.characterStyleName)
                }
            }
        }
        return style.copy {
            if liftFamily { $0.fontFamily = family }
            if liftSize { $0.fontSize = size }
            $0.markFontFamily = liftFamily || family == style.fontFamily ? nil : family
            $0.markFontSize = liftSize || size == style.fontSize ? nil : size
        }
    }

    /// Whether a paragraph holds nothing but its properties, empty runs and marks without content.
    private static func isEmptyParagraph(_ p: XmlElement) -> Bool {
        p.elements.allSatisfy { child in
            switch child.name.localName {
            case "pPr", "bookmarkStart", "bookmarkEnd", "proofErr", "permStart", "permEnd": return true
            case "r":
                return child.elements.allSatisfy { part in
                    part.name == XmlName(namespace: w, localName: "rPr") || part.name == XmlName(namespace: w, localName: "lastRenderedPageBreak")
                        || (part.name == XmlName(namespace: w, localName: "t") && part.allText.isEmpty)
                }
            default: return false
            }
        }
    }

    /// Whether a paragraph is the one Reglet writes where the body does not end with a paragraph (after a table or an
    /// index, `ClosingParagraph`): empty, not after a paragraph, only the body's sectPr after it, and nothing but that
    /// spacing. An empty paragraph Word wrote there in its own formatting stays a paragraph.
    private static func isBodyClosingParagraph(_ elements: [XmlElement], _ position: Int) -> Bool {
        let element = elements[position]
        guard element.name == wP, position > 0, elements[position - 1].name != wP,
              elements[(position + 1)...].allSatisfy({ $0.name == wSectPr }),
              element.elements.allSatisfy({ $0.name == XmlName(namespace: w, localName: "pPr") }),
              let properties = element.firstElement(w, "pPr")?.elements, properties.count == 1,
              properties[0].name == XmlName(namespace: w, localName: "spacing") else { return false }
        let spacing = properties[0]
        return spacing.attribute(w, "before") == "0" && spacing.attribute(w, "after") == "0"
            && spacing.attribute(w, "line") == String(ClosingParagraph.lineTwips) && spacing.attribute(w, "lineRule") == "exact"
    }

    /// Whether a paragraph only closes a cell or a header/footer as the schema demands: the last element, empty, and
    /// either right after a table (also Reglet's paragraph without height) or the bare `w:p` of an empty cell or band.
    private static func isClosingParagraph(_ element: XmlElement, in parent: XmlElement) -> Bool {
        let siblings = parent.elements
        guard element.name == wP, siblings.last === element,
              element.elements.allSatisfy({ $0.name == XmlName(namespace: w, localName: "pPr") }) else { return false }
        let previous = siblings.dropLast().last { $0.name != XmlName(namespace: w, localName: "tcPr") }
        return previous?.name == wTbl || (previous == nil && element.firstElement(w, "pPr") == nil)
    }

    /// Heading level from the paragraph style (styles.xml, or the "HeadingN"
    /// id) or a direct outline level.
    private static func headingLevel(
        _ styleName: String?, _ pPr: XmlElement?, _ resources: DocxResources
    ) -> Int? {
        // The paragraph's own outline level comes before its style's, as in Word.
        if let direct = outlineLevel(pPr) { return direct > 0 ? direct : nil }
        if let styleName {
            if let fromStyles = resources.headingStyles[styleName] {
                return fromStyles
            }
            if styleName.hasPrefix("Heading"),
               let level = parseNoneInteger(styleName.dropFirst("Heading".count)),
               (1...6).contains(level) {
                return level
            }
        }

        return nil
    }

    /// Joins the pieces of a paragraph that cannot carry a page break.
    private static func merge(_ segments: [[Inline]], _ warnings: Warnings) -> [Inline] {
        if segments.count > 1 {
            warnings.warn("DOCX: page breaks in headings and list items are not mapped when reading.")
        }
        return segments.flatMap { $0 }
    }

    // MARK: - Inline reading

    /// Reads the inline content of a paragraph (text, formatting, page number
    /// field, tab, line break). Runs in hyperlinks, insertions, content
    /// controls and simple fields are read along; deleted text is not. The
    /// result is the pieces between hard page breaks.
    private final class InlineReader {
        private let resources: DocxResources
        private let warnings: Warnings

        private var segments: [[Inline]] = [[]]

        /// Images found while reading (block level; hoisted by the caller).
        private(set) var images: [Block] = []

        /// The `wp:inline` pictures, also kept at their place in the text as `InlineImage`; the caller
        /// keeps them there when the paragraph has text, otherwise it hoists them as blocks.
        private(set) var inLine: Set<ObjectIdentifier> = []
        private let inlineImages: Bool

        /// Open complex fields (fldChar begin … separate … end). Per field it is
        /// noted whether it is a mapped field and whether the cached result is
        /// currently being read.
        private var fields: [FieldState] = []

        init(_ resources: DocxResources, _ warnings: Warnings, inlineImages: Bool = false) {
            self.resources = resources
            self.warnings = warnings
            self.inlineImages = inlineImages
        }

        func read(_ paragraph: XmlElement) throws -> [[Inline]] {
            try readContainer(paragraph)
            return segments
        }

        private var inMappedFieldResult: Bool {
            fields.contains { $0.mapped && $0.inResult }
        }

        private func readHyperlink(_ hyperlink: XmlElement) throws {
            let id = hyperlink.attribute(r, "id")
            var target: String?
            if let id, let external = resources.externalRelationships,
               let externalTarget = external[id], !externalTarget.isEmpty {
                target = externalTarget
            } else if let anchor = hyperlink.attribute(w, "anchor"), !anchor.isEmpty {
                // A jump to a bookmark in this document.
                target = "#" + anchor
            }

            if let candidate = target, !ReaderGuard.isAllowedLinkTarget(candidate) {
                warnings.warn("DOCX: a hyperlink with a disallowed target is read as text.")
                target = nil
            }

            guard let target else {
                // A missing relationship: read the text only.
                try readContainer(hyperlink)
                return
            }

            let inner = InlineReader(resources, warnings)
            try inner.readContainer(hyperlink)
            images.append(contentsOf: inner.images)
            let inlines = inner.segments.flatMap { $0 }
            if !inlines.isEmpty {
                segments[segments.count - 1].append(try Hyperlink(target: target, inlines: inlines))
            }
        }

        /// Reads a tracked insertion or deletion (ADR-0027) as a marker pair around its content. A move is read as
        /// a deletion at the old place and an insertion at the new one, and reported.
        private func readTrackedChange(_ change: XmlElement) throws {
            if inMappedFieldResult {
                try readContainer(change)
                return
            }
            let localName = change.name.localName
            if localName == "moveFrom" || localName == "moveTo" {
                warnings.warn("DOCX: a moved text is read as a deletion and an insertion.")
            }
            let kind: TrackedChangeKind = localName == "ins" || localName == "moveTo" ? .insertion : .deletion
            let author = change.attribute(w, "author")
            let id = resources.revisionIds.next
            resources.revisionIds.next += 1
            let blank = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            segments[segments.count - 1].append(try TrackedChange(
                id: id, kind: kind, author: blank ? "Unknown" : author!,
                date: change.attribute(w, "date").flatMap(DocxDocumentReader.parseDate)))
            try readContainer(change)
            segments[segments.count - 1].append(try TrackedChangeEnd(id: id))
        }

        /// Reads the start or end of a commented range (ADR-0026). The comment is added at its start, a reply
        /// shares the anchor of its parent, and an end that follows its start directly leaves a point comment.
        private func readCommentAnchor(_ anchor: XmlElement) {
            if inMappedFieldResult { return }
            guard let id = anchor.attribute(w, "id"), let entry = resources.comments[id] else {
                warnings.warn("DOCX: a comment is not mapped when reading; its anchor is lost when the body changes.")
                return
            }
            if entry.isReply { return }
            if anchor.name.localName == "commentRangeStart" {
                resources.commentsPlaced.ids.insert(id)
                segments[segments.count - 1].append(entry.comment)
            } else if !(segments.last?.last === entry.comment),
                      let end = try? CommentEnd(id: entry.comment.id) {
                segments[segments.count - 1].append(end)
            }
        }

        private func readContainer(_ container: XmlElement) throws {
            ReaderGuard.ensureStack()
            for child in container.elements {
                let childName = child.name
                if childName == wR {
                    try readRun(child)
                } else if childName == wHyperlink {
                    if inMappedFieldResult { try readContainer(child) }
                    else { try readHyperlink(child) }
                } else if childName.namespace == w,
                          childName.localName == "commentRangeStart" || childName.localName == "commentRangeEnd" {
                    readCommentAnchor(child)
                } else if childName.namespace == w, ["ins", "del", "moveFrom", "moveTo"].contains(childName.localName) {
                    try readTrackedChange(child)
                } else if childName.namespace == w,
                          ["moveFromRangeStart", "moveFromRangeEnd", "moveToRangeStart", "moveToRangeEnd"].contains(childName.localName) {
                    // The range markers of a move are not needed: the text sits in moveFrom/moveTo.
                } else if childName.namespace == w,
                          DocxDocumentReader.runContainers.contains(childName.localName) {
                    try readContainer(child)
                } else if childName == wSdt,
                          let content = child.firstElement(w, "sdtContent") {
                    // ADR-0024: a text, drop-down or check box control becomes a form field (a block,
                    // hoisted before the paragraph like an image); another control is read as its text.
                    if let formField = DocxFormControls.tryRead(child) {
                        images.append(formField)
                    } else {
                        try readContainer(content)
                    }
                } else if childName.namespace == DocxMath.mathNamespace,
                          childName.localName == "oMathPara" || childName.localName == "oMath" {
                    // ADR-0031: a display equation is a block, hoisted after the paragraph like an image. An equation
                    // inside a line of text is read as a display equation too (reported once).
                    if let equation = try DocxMath.read(child, warn: { [warnings] in warnings.warn($0) }) {
                        images.append(equation)
                        if childName.localName == "oMath" {
                            warnings.warn("DOCX: an equation inside a line of text is read as a display equation.")
                        }
                    }
                } else if childName == wFldSimple {
                    if let field = fieldFor(child.attribute(w, "instr")) as? Field, !inMappedFieldResult {
                        let result = child.allText
                        guard result.count <= ReaderGuard.maxTextLength else {
                            throw RegletError.validation("DOCX: the cached field result exceeds the text limit.")
                        }
                        if let value = try? Field(instruction: field.instruction, result: result) {
                            segments[segments.count - 1].append(value)
                        }
                    } else if let pageRef = fieldFor(child.attribute(w, "instr")) as? PageRefField, !inMappedFieldResult,
                              !child.allText.isEmpty {
                        // A page reference keeps its cached page number.
                        let result = child.allText
                        guard result.count <= ReaderGuard.maxTextLength else {
                            throw RegletError.validation("DOCX: the cached field result exceeds the text limit.")
                        }
                        segments[segments.count - 1].append(try PageRefField(bookmarkName: pageRef.bookmarkName, result: result))
                    } else if let inline = fieldFor(child.attribute(w, "instr")), !inMappedFieldResult {
                        segments[segments.count - 1].append(inline)
                    } else {
                        try readContainer(child) // cached field result
                    }
                } else if childName.namespace == w && childName.localName == "bookmarkStart",
                          let id = child.attribute(w, "id"), let name = child.attribute(w, "name"),
                          let bookmark = try? Bookmark(name: name), !inMappedFieldResult {
                    resources.bookmarks.open[id] = bookmark
                    segments[segments.count - 1].append(bookmark)
                } else if childName.namespace == w && childName.localName == "bookmarkEnd",
                          let id = child.attribute(w, "id"),
                          let bookmark = resources.bookmarks.open.removeValue(forKey: id), !inMappedFieldResult {
                    if segments.last?.last !== bookmark, let end = try? BookmarkEnd(name: bookmark.name) {
                        segments[segments.count - 1].append(end)
                    }
                }
            }
        }

        private func readRun(_ run: XmlElement) throws {
            let rPr = run.firstElement(w, "rPr")
            var text = ""

            func flush() throws {
                if !text.isEmpty {
                    segments[segments.count - 1].append(try DocxStyleReading.readTextRun(text, rPr))
                    text = ""
                }
            }

            for child in run.elements {
                let childName = child.name
                if childName == wFldChar {
                    try flush()
                    handleFieldChar(child.attribute(w, "fldCharType"), locked: ["1", "true", "on"].contains(child.attribute(w, "fldLock") ?? ""))
                    continue
                }

                if childName == wInstrText || childName == wDelInstrText {
                    if let field = fields.last, !field.inResult {
                        field.instruction += child.text
                    }
                    continue
                }

                if inMappedFieldResult {
                    let value: String
                    if childName == wText || childName == wDelText { value = child.text }
                    else if childName == wTab { value = "\t" }
                    else if childName == wCr || childName == wBr { value = "\n" }
                    else { value = "" }
                    for field in fields where field.general && field.inResult {
                        guard field.result.count <= ReaderGuard.maxTextLength - value.count else {
                            throw RegletError.validation("DOCX: the cached field result exceeds the text limit.")
                        }
                        field.result += value
                    }
                    continue // result of a mapped field: already represented by the field inline
                }

                if childName == wText || childName == wDelText {
                    text += child.text
                } else if childName == wTab {
                    text += "\t"
                } else if childName == name(DocxConstants.wordprocessingML, "ptab") {
                    let alignment: TabStopAlignment?
                    switch child.attribute(w, "alignment") {
                    case "left": alignment = .left
                    case "center": alignment = .center
                    case "right": alignment = .right
                    default: alignment = nil
                    }
                    if let alignment {
                        try flush()
                        let leader: TabStopLeader
                        switch child.attribute(w, "leader") {
                        case "dot", "middleDot": leader = .dot
                        case "hyphen": leader = .hyphen
                        case "underscore": leader = .underscore
                        default: leader = .none
                        }
                        segments[segments.count - 1].append(try AlignmentTab(
                            alignment: alignment, leader: leader,
                            relativeTo: child.attribute(w, "relativeTo") == "indent" ? .indent : .margin))
                    } else {
                        warnings.warn("DOCX: an alignment tab without a valid alignment is read as a tab.")
                        text += "\t"
                    }
                } else if childName == wCr {
                    text += "\n"
                } else if childName == wBr {
                    if child.attribute(w, "type") == "page" {
                        try flush()
                        segments.append([])
                    } else {
                        text += "\n"
                    }
                } else if childName == wNoBreakHyphen {
                    text += "\u{2011}"
                } else if childName == wSoftHyphen {
                    text += "\u{00AD}"
                } else if childName == wDrawing {
                    try readDrawing(child)
                } else if childName == DocxDocumentReader.name(InlineReader.mc, "AlternateContent") {
                    // Word writes shapes as a choice with a fallback; the choice is the real content.
                    for drawing in child.firstElement(InlineReader.mc, "Choice")?.elements(w, "drawing") ?? [] {
                        try readDrawing(drawing)
                    }
                } else if childName == wPict || childName == wObject {
                    let handled = childName == wObject ? try readEmbeddedObject(child) : try readVmlTextBox(child)
                    if !handled { warnings.warn(InlineReader.embeddedObjectMessage(child)) }
                } else if childName.namespace == w, childName.localName == "commentReference",
                          inMappedFieldResult || child.attribute(w, "id").map({ resources.comments[$0] != nil }) == true {
                    // The marker after a commented range; the comment itself is read at its start. LibreOffice
                    // writes a comment without a range as a reference alone: that is a point comment.
                    if !inMappedFieldResult, let id = child.attribute(w, "id"), let entry = resources.comments[id],
                       !entry.isReply, resources.commentsPlaced.ids.insert(id).inserted {
                        try flush()
                        segments[segments.count - 1].append(entry.comment)
                    }
                } else if childName.namespace == w, childName.localName == "commentReference" {
                    warnings.warn("DOCX: a comment is not mapped when reading; its anchor is lost when the body changes.")
                } else if childName == wFootnoteReference || childName == wEndnoteReference {
                    let endnote = childName == wEndnoteReference
                    if let id = child.attribute(w, "id"),
                       let notes = resources.notes,
                       let footnote = notes[NoteKey(endnote: endnote, id: id)] {
                        segments[segments.count - 1].append(footnote)
                    } else {
                        warnings.warn(
                            "DOCX: a footnote/endnote reference without content is not mapped when reading.")
                    }
                }
            }

            try flush()

            // A formatted but empty run is preserved (like an empty w:t).
            if rPr != nil,
               run.elements.allSatisfy({ $0.name == wRPr || $0.name == wText }),
               !run.elements(w, "t").contains(where: { !$0.text.isEmpty }),
               !inMappedFieldResult {
                segments[segments.count - 1].append(try DocxStyleReading.readTextRun("", rPr))
            }
        }

        private func handleFieldChar(_ type: String?, locked: Bool) {
            switch type {
            case "begin":
                let field = FieldState()
                field.locked = locked
                fields.append(field)
            case "separate":
                if let field = fields.last {
                    finishInstruction(field)
                    field.inResult = true
                }
            case "end":
                if let field = fields.popLast() {
                    if !field.inResult { finishInstruction(field) }
                    if field.general, let location = field.location,
                       location.0 < segments.count, location.1 < segments[location.0].count {
                        let result = field.inResult ? field.result : nil
                        if let pageRef = segments[location.0][location.1] as? PageRefField {
                            if let replacement = try? PageRefField(bookmarkName: pageRef.bookmarkName, result: result?.isEmpty == false ? result : nil) {
                                segments[location.0][location.1] = replacement
                            }
                        } else if segments[location.0][location.1] is DateField,
                                  result?.isEmpty ?? true || !(field.locked || Self.keepsDate(field.instruction)) {
                            // DATE is today's date when Word opens the document; a locked one, and the creation and save
                            // dates, keep the date they show (a date field has no stored value of its own).
                        } else if let replacement = try? Field(instruction: field.instruction.trimmingCharacters(in: .whitespacesAndNewlines), result: result) {
                            segments[location.0][location.1] = replacement
                        }
                    }
                }
            default:
                break
            }
        }

        private func finishInstruction(_ field: FieldState) {
            if field.instructionDone { return }
            field.instructionDone = true
            if let inline = fieldFor(field.instruction) {
                field.mapped = true
                // (a page reference keeps its cached page number as well, a date field the date it shows)
                field.general = inline is Field || inline is PageRefField || inline is DateField
                // When called, the field itself is not yet in the result part
                // (or already removed); inMappedFieldResult therefore only
                // affects enclosing fields.
                if !inMappedFieldResult {
                    field.location = (segments.count - 1, segments[segments.count - 1].count)
                    segments[segments.count - 1].append(inline)
                }
            }
        }

        /// A creation or save date shows a date of the document, not today's.
        private static func keepsDate(_ instruction: String) -> Bool {
            let trimmed = instruction.drop(while: { $0.isWhitespace }).uppercased()
            return trimmed.hasPrefix("CREATEDATE") || trimmed.hasPrefix("SAVEDATE")
        }

        private func fieldFor(_ instruction: String?) -> Inline? {
            guard let instruction else { return nil }
            let parts = instruction.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let first = parts.first else { return nil }

            func argument(_ index: Int) -> String? {
                guard parts.count > index else { return nil }
                return parts[index].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }

            /// The first argument; in quotation marks it may hold spaces and escaped characters.
            func firstArgument() -> String? {
                guard parts.count > 1, parts[1].hasPrefix("\""), let quote = instruction.firstIndex(of: "\"") else { return argument(1) }
                var result = ""
                var escaped = false
                for character in instruction[instruction.index(after: quote)...] {
                    if !escaped, character == "\"" { break }
                    if !escaped, character == "\\" { escaped = true; continue }
                    result.append(character)
                    escaped = false
                }
                return result
            }

            switch first.uppercased() {
            case "PAGE": return PageNumberField()
            case "NUMPAGES": return PageCountField()
            case "DATE", "CREATEDATE", "SAVEDATE": return DateField(format: InlineReader.datePicture(instruction))
            case "DOCPROPERTY":
                if let property = firstArgument() { return try? DocPropertyField(name: property) }
                return nil
            case "DOCVARIABLE":
                if let variable = firstArgument() { return try? DocVariableField(name: variable) }
                return nil
            case "PAGEREF":
                if let bookmark = argument(1) { return try? PageRefField(bookmarkName: bookmark) }
                return nil
            default:
                return try? Field(instruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        /// The date picture of a date field code (`\\@ "M/d/yy"`), or nil.
        static func datePicture(_ instruction: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: #"\\@\s*(?:"([^"]*)"|(\S+))"#),
                  let match = expression.firstMatch(in: instruction, range: NSRange(instruction.startIndex..., in: instruction))
            else { return nil }
            let group = match.range(at: 1).location != NSNotFound ? 1 : 2
            guard let range = Range(match.range(at: group), in: instruction) else { return nil }
            let picture = String(instruction[range])
            return !picture.isEmpty && picture.utf16.count <= DatePicture.maxLength ? picture : nil
        }

        /// Reads a `w:object` with an `o:OLEObject` into an `EmbeddedObject` block (ADR-0029). Returns false when the
        /// element holds no OLE object (the caller reports it); a problem with the object itself is reported here and
        /// the object is left out.
        private func readEmbeddedObject(_ element: XmlElement) throws -> Bool {
            guard let ole = element.descendants().first(where: { $0.name.localName == "OLEObject" }) else { return false }
            let progId = ole.attributes.first { $0.name.localName == "ProgID" }?.value ?? ""
            let label = progId.isEmpty ? "w:object" : progId
            guard let dataPath = resources.relationships[ole.attribute(r, "id") ?? ""],
                  let dataEntry = resources.zip.allEntries.first(where: { $0.name == dataPath }),
                  dataEntry.uncompressedSize > 0 else {
                warnings.warn("DOCX: the embedded object '\(label)' has no data part (a linked object?) and is not mapped when reading.")
                return true
            }

            let shape = element.descendants().first { $0.name.localName == "shape" }
            let style = shape?.attribute("", "style")
            let width = DocxEmbeddedObjects.parseStyleLength(style, "width") ?? InlineReader.twipsLength(element.attribute(w, "dxaOrig"))
            let height = DocxEmbeddedObjects.parseStyleLength(style, "height") ?? InlineReader.twipsLength(element.attribute(w, "dyaOrig"))
            guard let width, let height else {
                warnings.warn("DOCX: the embedded object '\(label)' has no size and is not mapped when reading.")
                return true
            }

            // Charged to the media budget: every reference becomes its own copy of the data.
            let data: [UInt8]
            do {
                data = try resources.media.read(resources.zip, dataEntry, limit: ReaderGuard.maxDecodedBytes)
            } catch is DecodedSizeLimitExceeded {
                warnings.warn("DOCX: the embedded object '\(label)' exceeds the size limit and is not mapped.")
                return true
            }

            var preview: ImageBlock?
            if let imageData = element.descendants().first(where: { $0.name.localName == "imagedata" }),
               let previewId = imageData.attribute(r, "id") {
                if let previewPath = resources.relationships[previewId],
                   let previewType = InlineReader.mediaTypeOf(previewPath), previewType == .png || previewType == .jpeg,
                   let previewEntry = resources.zip.allEntries.first(where: { $0.name == previewPath }) {
                    do {
                        let bytes = try resources.media.read(
                            resources.zip, previewEntry, limit: ResourceLimits.default.maxImageBytes)
                        // A GIF, BMP or TIFF preview becomes PNG, an EMF or WMF one SVG; the bytes decide the type.
                        if !bytes.isEmpty, let picture = ImageConversion.forReading(
                            bytes, declared: previewType, format: "DOCX", name: previewPath, media: resources.media, warn: { warnings.warn($0) }) {
                            preview = try ImageBlock(picture.data, mediaType: picture.type)
                        }
                    } catch is DecodedSizeLimitExceeded {
                        warnings.warn("DOCX: the preview of the embedded object '\(label)' exceeds the size limit and is dropped.")
                    }
                } else {
                    warnings.warn("DOCX: the preview of the embedded object '\(label)' is not a picture that can be read and is dropped.")
                }
            }

            let fileExtension = (dataPath as NSString).pathExtension
            let isOle = fileExtension.lowercased() == "bin"
            do {
                images.append(try EmbeddedObject(
                    data, kind: isOle ? .oleStorage : .package, width: width, height: height, progId: progId,
                    fileExtension: isOle || fileExtension.isEmpty ? "bin" : fileExtension, preview: preview))
            } catch {
                warnings.warn("DOCX: the embedded object '\(label)' cannot be mapped (its data part name is unusual).")
            }
            return true
        }

        private static func twipsLength(_ value: String?) -> Length? {
            guard let value, let twips = Int64(value), twips > 0 else { return nil }
            return try? Length(points: Double(twips) / 20.0)
        }

        /// Names an embedded object by its OLE program id when one is present.
        static func embeddedObjectMessage(_ element: XmlElement) -> String {
            let programId = element.descendants()
                .filter { $0.name.localName == "OLEObject" }
                .compactMap { node in node.attributes.first { $0.name.localName == "ProgID" }?.value }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return programId.map { "DOCX: the embedded object '\($0)' is not mapped when reading." }
                ?? "DOCX: the embedded object 'w:\(element.name.localName)' is not mapped when reading."
        }

        private static func mediaTypeOf(_ path: String) -> ImageMediaType? {
            switch (path as NSString).pathExtension.lowercased() {
            case "png": return .png
            case "jpg", "jpeg": return .jpeg
            case "svg": return .svg
            // Converted when read (ADR-0053): rasters to PNG, metafiles to SVG; the bytes decide.
            case "gif", "bmp", "dib", "tif", "tiff", "emf", "wmf": return .png
            default: return nil
            }
        }

        private static func emu(_ value: String?) -> Length? {
            guard let value, let emu = Int64(value), emu > 0 else { return nil }
            return try? Length(points: Double(emu) / 12700.0)
        }

        /// An image offset; only an offset from the column (horizontal) or paragraph (vertical) maps.
        /// The anchor, alignment and offsets of `wp:positionH` and `wp:positionV` (ADR-0038).
        private func imagePlacement(_ anchor: XmlElement?) -> FloatPlacement {
            let wp = DocxDocumentReader.wp
            let horizontal = anchor?.firstElement(wp, "positionH")
            let vertical = anchor?.firstElement(wp, "positionV")
            let horizontalAnchor: HorizontalAnchor?
            switch horizontal?.attribute("", "relativeFrom") {
            case nil, "column": horizontalAnchor = .column
            case "page": horizontalAnchor = .page
            case "margin": horizontalAnchor = .margin
            case "character": horizontalAnchor = .character
            default: horizontalAnchor = nil
            }
            let verticalAnchor: VerticalAnchor?
            switch vertical?.attribute("", "relativeFrom") {
            case nil, "paragraph": verticalAnchor = .paragraph
            case "page": verticalAnchor = .page
            case "margin": verticalAnchor = .margin
            case "line": verticalAnchor = .line
            default: verticalAnchor = nil
            }
            let horizontalAlign = horizontal?.firstElement(wp, "align")?.text
            let horizontalAlignment: HorizontalFloatAlignment?
            switch horizontalAlign {
            case "left": horizontalAlignment = .left
            case "center": horizontalAlignment = .center
            case "right": horizontalAlignment = .right
            default: horizontalAlignment = nil
            }
            let verticalAlign = vertical?.firstElement(wp, "align")?.text
            let verticalAlignment: VerticalFloatAlignment?
            switch verticalAlign {
            case "top": verticalAlignment = .top
            case "center": verticalAlignment = .center
            case "bottom": verticalAlignment = .bottom
            default: verticalAlignment = nil
            }
            if horizontalAnchor == nil || verticalAnchor == nil
                || (horizontalAlign != nil && horizontalAlignment == nil) || (verticalAlign != nil && verticalAlignment == nil) {
                warnings.warn("DOCX: an image position relative to an inner, outer, left or right margin, or an inside/outside alignment, is approximated when reading.")
            }
            func offset(_ position: XmlElement?) -> Length? {
                guard let text = position?.firstElement(wp, "posOffset")?.text,
                      let value = DocxStyleReading.parseInteger(text) else { return nil }
                return try? Length(points: value / 12700.0)
            }
            return FloatPlacement(
                horizontalRelativeTo: horizontalAnchor ?? .column, verticalRelativeTo: verticalAnchor ?? .paragraph,
                horizontalAlignment: horizontalAlignment, verticalAlignment: verticalAlignment,
                offsetX: offset(horizontal), offsetY: offset(vertical))
        }

        /// The crop of `a:srcRect` as fractions (thousandths of a percent or percent values).
        private func imageCrop(_ drawing: XmlElement) -> ImageCrop? {
            guard let rect = drawing.descendants().first(where: { $0.name == DocxDocumentReader.name(a, "srcRect") }) else { return nil }
            func fraction(_ name: String) -> Double? {
                guard let value = rect.attribute("", name) else { return 0 }
                if value.hasSuffix("%") {
                    return DocxStyleReading.parseFloat(String(value.dropLast())).map { $0 / 100 }
                }
                return DocxStyleReading.parseInteger(value).map { $0 / 100000.0 }
            }
            if let left = fraction("l"), let top = fraction("t"), let right = fraction("r"), let bottom = fraction("b"),
               [left, top, right, bottom].allSatisfy({ $0 >= 0 && $0 <= 0.5 }), left + right < 1, top + bottom < 1 {
                return ImageCrop(left: left, top: top, right: right, bottom: bottom)
            }
            warnings.warn("DOCX: an image crop is outside the supported range and is not mapped when reading.")
            return nil
        }

        /// The wrap of an anchored image (OF-B06); an inline image does not wrap.
        private func imageWrap(_ anchor: XmlElement?) -> ImageWrap {
            guard let anchor, !inGroup else { return .none }
            let wp = DocxDocumentReader.wp
            if let square = anchor.firstElement(wp, "wrapSquare") {
                if let sides = square.attribute("", "wrapText"), sides != "bothSides" {
                    warnings.warn("DOCX: one-sided image wrapping is approximated when reading.")
                }
                return .square
            }
            if anchor.firstElement(wp, "wrapTopAndBottom") != nil { return .topAndBottom }
            if anchor.firstElement(wp, "wrapThrough") != nil { return .through }
            if anchor.firstElement(wp, "wrapNone") != nil {
                // Behind and in front differ only in the layer.
                let behind = anchor.attribute("", "behindDoc")
                return behind == "1" || behind == "true" ? .behind : .inFront
            }
            warnings.warn("DOCX: this image wrapping mode is approximated when reading.")
            return .square
        }

        /// Reads a `w:drawing`: media part via the blip relationship, extent in EMU.
        private func readDrawing(_ drawing: XmlElement) throws {
            if let group = drawing.descendants().first(where: { $0.name == DocxDocumentReader.name(a, "graphicData") })?.elements.first(where: {
                $0.name == DocxDocumentReader.name(InlineReader.wpg, "wgp") || $0.name == DocxDocumentReader.name(InlineReader.wpc, "wpc")
            }) {
                try readGroup(drawing, group)
                return
            }

            if let graphicData = drawing.descendants().first(where: { $0.name == DocxDocumentReader.name(a, "graphicData") }),
               graphicData.attribute("", "uri") == DocxConstants.wordprocessingShapeNamespace {
                if let wsp = graphicData.firstElement(InlineReader.wps, "wsp") {
                    try readShape(drawing, wsp)
                }
                return
            }

            // ADR-0025: a DrawingML chart.
            if let graphicData = drawing.descendants().first(where: { $0.name == DocxDocumentReader.name(a, "graphicData") }),
               graphicData.attribute("", "uri") == DocxCharts.chartNamespace {
                if let chart = readChart(drawing, graphicData) { images.append(chart) }
                return
            }

            let blip = drawing.descendants().first { $0.name == DocxDocumentReader.name(a, "blip") }
            let rasterEmbed = blip?.attribute(r, "embed")
            // An SVG comes as asvg:svgBlip next to its raster fallback; the SVG is the image.
            var svgEmbed = blip?.descendants().first {
                $0.name == DocxDocumentReader.name(DocxConstants.svgDrawingNamespace, "svgBlip")
            }?.attribute(r, "embed")
            if let id = svgEmbed {
                let svgPath = resources.relationships[id]
                if svgPath.flatMap(InlineReader.mediaTypeOf) != .svg
                    || !resources.zip.allEntries.contains(where: { $0.name == svgPath }) {
                    warnings.warn("DOCX: the SVG image is missing; its raster fallback is used when available.")
                    svgEmbed = nil
                }
            }
            guard let embed = svgEmbed ?? rasterEmbed, let path = resources.relationships[embed] else {
                warnings.warn("DOCX: a drawing without a media part is not mapped when reading.")
                return
            }

            guard let entry = resources.zip.allEntries.first(where: { $0.name == path }),
                  let declaredType = InlineReader.mediaTypeOf(path) else {
                warnings.warn("DOCX: the image part '\(path)' cannot be mapped.")
                return
            }

            // Bounded while inflating: a compressed image bomb must not occupy
            // unbounded memory. An oversized image is left out instead of
            // failing the whole document; a corrupt entry propagates to the
            // guard as before.
            let stored: [UInt8]
            do {
                stored = try resources.media.read(
                    resources.zip, entry, limit: ResourceLimits.default.maxImageBytes)
            } catch is DecodedSizeLimitExceeded {
                warnings.warn(
                    "DOCX: the image part '\(path)' exceeds the size limit and is not mapped.")
                return
            }

            if stored.isEmpty {
                warnings.warn("DOCX: the image part '\(path)' is empty.")
                return
            }

            // The bytes decide the type: BMP, GIF and TIFF become PNG, a picture under another name is taken as it is.
            guard let picture = ImageConversion.forReading(
                stored, declared: declaredType, format: "DOCX", name: path, media: resources.media, warn: { warnings.warn($0) }) else { return }
            let (bytes, mediaType) = picture

            var fallback: ImageBlock?
            if mediaType == .svg, svgEmbed != nil, let rasterEmbed, rasterEmbed != svgEmbed {
                if let fallbackPath = resources.relationships[rasterEmbed],
                   let fallbackEntry = resources.zip.allEntries.first(where: { $0.name == fallbackPath }),
                   let fallbackType = InlineReader.mediaTypeOf(fallbackPath), fallbackType != .svg {
                    do {
                        let fallbackBytes = try resources.media.read(
                            resources.zip, fallbackEntry, limit: ResourceLimits.default.maxImageBytes)
                        if !fallbackBytes.isEmpty, let raster = ImageConversion.forReading(
                            fallbackBytes, declared: fallbackType, format: "DOCX", name: fallbackPath, media: resources.media, warn: { warnings.warn($0) }),
                           raster.type != .svg {
                            fallback = try ImageBlock(raster.data, mediaType: raster.type)
                        }
                    } catch is DecodedSizeLimitExceeded {
                        warnings.warn("DOCX: an SVG raster fallback exceeds the size limit and is not mapped.")
                    }
                }
                if fallback == nil { warnings.warn("DOCX: an SVG raster fallback could not be mapped when reading.") }
            }

            let extent = drawing.descendants().first {
                $0.name == DocxDocumentReader.name(wp, "extent")
            }
            let docPr = drawing.descendants().first {
                $0.name == DocxDocumentReader.name(wp, "docPr")
            }
            let anchor = drawing.firstElement(DocxDocumentReader.wp, "anchor")
            let placement = imagePlacement(anchor)
            let image = try ImageBlock(
                bytes, mediaType: mediaType,
                altText: docPr?.attribute("", "descr"),
                width: InlineReader.emu(extent?.attribute("", "cx")),
                height: InlineReader.emu(extent?.attribute("", "cy")),
                crop: imageCrop(drawing),
                wrap: imageWrap(anchor),
                offsetX: placement.offsetX, offsetY: placement.offsetY,
                horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
                rasterFallback: fallback)
            images.append(image)
            if inlineImages && anchor == nil && !inMappedFieldResult {
                inLine.insert(ObjectIdentifier(image))
                segments[segments.count - 1].append(InlineImage(image))
            }
        }

        private func readChart(_ drawing: XmlElement, _ graphicData: XmlElement) -> Chart? {
            guard let id = graphicData.firstElement(DocxCharts.chartNamespace, "chart")?.attribute(r, "id"),
                  let path = resources.relationships[id],
                  let entry = resources.zip.allEntries.first(where: { $0.name == path }) else {
                warnings.warn("DOCX: the chart part is missing and the chart is not mapped when reading.")
                return nil
            }
            let bytes: [UInt8]
            do {
                bytes = try resources.media.read(resources.zip, entry, limit: ResourceLimits.default.maxImageBytes)
            } catch is DecodedSizeLimitExceeded {
                warnings.warn("DOCX: the chart part '\(path)' exceeds the size limit and is not mapped.")
                return nil
            } catch {
                warnings.warn("DOCX: the chart part '\(path)' cannot be read and is not mapped.")
                return nil
            }
            guard let root = try? XmlPullParser.parse(bytes) else {
                warnings.warn("DOCX: the chart part '\(path)' is not well-formed and is not mapped.")
                return nil
            }
            let extent = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "extent") }
            let docPr = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "docPr") }
            let alt = docPr?.attribute("", "descr")
            return DocxChartReader.read(
                root, width: InlineReader.emu(extent?.attribute("", "cx")), height: InlineReader.emu(extent?.attribute("", "cy")),
                altText: (alt ?? "").isEmpty ? nil : alt, budget: resources.charts,
                warnings: { [warnings] in warnings.warn($0) })
        }

        private static let wps = DocxConstants.wordprocessingShapeNamespace
        private static let wpg = DocxConstants.wordprocessingGroupNamespace
        private static let wpc = DocxConstants.wordprocessingCanvasNamespace
        private static let mc = "http://schemas.openxmlformats.org/markup-compatibility/2006"

        /// The place of a group's coordinates in points, seen from the top left corner of the outermost group.
        private struct GroupScale {
            var x = 0.0, y = 0.0, scaleX = 1.0, scaleY = 1.0

            func left(_ value: Double) -> Double { x + value * scaleX }
            func top(_ value: Double) -> Double { y + value * scaleY }

            /// The scale inside a group at this place whose own coordinates start at `origin` and span `span`.
            static func inside(
                left: Double, top: Double, width: Double, height: Double, origin: (x: Double, y: Double), span: (x: Double, y: Double)
            ) -> GroupScale {
                let scaleX = span.x > 0 ? width / span.x : 1, scaleY = span.y > 0 ? height / span.y : 1
                return GroupScale(x: left - origin.x * scaleX, y: top - origin.y * scaleY, scaleX: scaleX, scaleY: scaleY)
            }
        }

        private static let maxGroupDepth = 32

        /// Whether the drawing being read is the member of a group: its offsets count from the group, and it has no wrapping.
        private var inGroup = false

        /// Reads a group (`wpg:wgp`) or canvas (`wpc:wpc`) as a `PositionedArea` that stands in the text flow or floats as
        /// the group does.
        private func readGroup(_ drawing: XmlElement, _ group: XmlElement) throws {
            let extent = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "extent") }
            guard let width = InlineReader.emu(extent?.attribute("", "cx")), let height = InlineReader.emu(extent?.attribute("", "cy")) else {
                warnings.warn("DOCX: a shape group without a size is not mapped when reading.")
                return
            }
            let anchor = drawing.firstElement(DocxDocumentReader.wp, "anchor")
            let altText = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "docPr") }?.attribute("", "descr")
            let wrap = imageWrap(anchor)
            let placement = imagePlacement(anchor)
            let first = images.count
            inGroup = true
            try readGroupMembers(group, GroupScale(scaleX: 1 / 12700, scaleY: 1 / 12700), 0, (width.points, height.points))
            inGroup = false
            try finishGroup(first, width, height, wrap, placement, altText)
        }

        private func readGroupMembers(_ parent: XmlElement, _ outer: GroupScale, _ depth: Int, _ size: (width: Double, height: Double)) throws {
            func pair(_ element: XmlElement?, _ first: String, _ second: String) -> (x: Double, y: Double) {
                func number(_ name: String) -> Double { element?.attribute("", name).flatMap { Int64($0) }.map(Double.init) ?? 0 }
                return (number(first), number(second))
            }
            var scale = outer
            if let xfrm = parent.firstElement(InlineReader.wpg, "grpSpPr")?.firstElement(a, "xfrm") {
                let offset = pair(xfrm.firstElement(a, "off"), "x", "y")
                let extent = pair(xfrm.firstElement(a, "ext"), "cx", "cy")
                let origin = pair(xfrm.firstElement(a, "chOff") ?? xfrm.firstElement(a, "off"), "x", "y")
                let span = pair(xfrm.firstElement(a, "chExt") ?? xfrm.firstElement(a, "ext"), "cx", "cy")
                // The outermost group fills the drawing, whatever its own offset says.
                scale = depth == 0
                    ? .inside(left: 0, top: 0, width: size.width, height: size.height, origin: origin, span: span)
                    : .inside(left: outer.left(offset.x), top: outer.top(offset.y), width: extent.x * outer.scaleX,
                              height: extent.y * outer.scaleY, origin: origin, span: span)
                if (xfrm.attribute("", "rot") ?? "0") != "0" || InlineReader.isFlipped(xfrm, "flipH") || InlineReader.isFlipped(xfrm, "flipV") {
                    warnings.warn("DOCX: the rotation or flip of a shape group is not mapped when reading.")
                }
            }

            for member in parent.elements {
                if member.name.namespace == InlineReader.wpg, ["grpSp", "wgp"].contains(member.name.localName) {
                    if depth < InlineReader.maxGroupDepth {
                        try readGroupMembers(member, scale, depth + 1, size)
                    } else {
                        warnings.warn("DOCX: shape groups nested too deep are not mapped when reading.")
                    }
                } else if member.name == DocxDocumentReader.name(InlineReader.wps, "wsp") || member.name.localName == "pic" {
                    // The member as a floating drawing of its own, read like any other.
                    let xfrm = member.elements.first { $0.name.localName == "spPr" }?.firstElement(a, "xfrm")
                    let offset = pair(xfrm?.firstElement(a, "off"), "x", "y")
                    let extent = pair(xfrm?.firstElement(a, "ext"), "cx", "cy")
                    try readDrawing(InlineReader.memberDrawing(
                        member, x: max(0, scale.left(offset.x)), y: max(0, scale.top(offset.y)),
                        width: extent.x * scale.scaleX, height: extent.y * scale.scaleY))
                } else if ["graphicFrame", "contentPart"].contains(member.name.localName) {
                    warnings.warn("DOCX: a chart, ink or other object in a shape group is not mapped when reading.")
                }
            }
        }

        private static func memberDrawing(_ member: XmlElement, x: Double, y: Double, width: Double, height: Double) -> XmlElement {
            func emu(_ points: Double) -> String {
                let value = (points * 12700).rounded(.toNearestOrEven)
                return value.isNaN ? "0" : String(Int64(min(max(value, -1e12), 1e12)))
            }
            func element(_ namespace: String, _ name: String, _ attributes: [(String, String)] = [], _ children: [XmlNode] = []) -> XmlElement {
                let result = XmlElement(
                    name: DocxDocumentReader.name(namespace, name),
                    attributes: attributes.map { XmlAttribute(name: DocxDocumentReader.name("", $0.0), value: $0.1) })
                result.children = children
                return result
            }
            func position(_ name: String, _ points: Double) -> XmlNode {
                .element(element(wp, name, [], [.element(element(wp, "posOffset", [], [.text(emu(points))]))]))
            }
            let graphicData = element(a, "graphicData", [("uri", member.name.namespace)], [.element(member)])
            return element(DocxConstants.wordprocessingML, "drawing", [], [.element(element(wp, "anchor", [], [
                position("positionH", x), position("positionV", y),
                .element(element(wp, "extent", [("cx", emu(width)), ("cy", emu(height))])),
                .element(element(a, "graphic", [], [.element(graphicData)])),
            ]))])
        }

        /// Makes the shapes read for a group, from `first` on, one `PositionedArea`, in which a picture is the content of a
        /// text box.
        private func finishGroup(
            _ first: Int, _ width: Length, _ height: Length, _ wrap: ImageWrap, _ placement: FloatPlacement, _ altText: String?
        ) throws {
            let items = try images[first...].compactMap { block -> DrawingShape? in
                guard let image = block as? ImageBlock else { return block as? DrawingShape }
                return try DrawingShape(
                    .textBox, width: image.width ?? width, height: image.height ?? height,
                    content: [Paragraph(inlines: [InlineImage(image)])], offsetX: image.offsetX, offsetY: image.offsetY)
            }
            images.removeSubrange(first...)
            if items.isEmpty { return }
            if items.count > PositionedArea.maxItems {
                warnings.warn("DOCX: only the first \(PositionedArea.maxItems) shapes of a shape group are mapped when reading.")
            }
            images.append(try PositionedArea(
                width: width, height: height, items: Array(items.prefix(PositionedArea.maxItems)), altText: altText, wrap: wrap,
                horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
                offsetX: placement.offsetX, offsetY: placement.offsetY))
        }

        private static func isFlipped(_ xfrm: XmlElement?, _ name: String) -> Bool {
            let value = xfrm?.attribute("", name)
            return value == "1" || value == "true"
        }

        /// Word does not break the lines of a text box with `wrap="none"`; they run over its edge. The model breaks and
        /// clips them, so an invisible box is made wide enough for its longest paragraph, to the side its alignment leaves.
        // shortcut: the width is estimated (0.75 em a character, a full em for East Asian text); measure it when a wide font loses text.
        private func fitUnwrapped(_ blocks: [Block], _ width: Length, _ placement: FloatPlacement) -> (Length, FloatPlacement) {
            var needed = 0.0
            var alignment = TextAlignment.left
            for case let paragraph as Paragraph in blocks {
                let text = paragraph.inlines.reduce(0.0) { sum, inline in
                    guard let run = inline as? TextRun else { return sum }
                    let size = (run.fontSize ?? paragraph.style.fontSize ?? resources.defaultFontSize).points
                    return sum + size * run.text.utf16.reduce(0.0) { $0 + ($1 >= 0x1100 ? 1 : 0.75) }
                }
                if text > needed { (needed, alignment) = (text, paragraph.style.alignment ?? .left) }
            }
            let left = placement.offsetX?.points ?? 0
            let extra = min(needed, 2000) - width.points
            guard extra > 0 else { return (width, placement) }
            var shift = alignment == .center ? extra / 2 : alignment == .right ? extra : 0
            // A member of a group cannot start left of it.
            if inGroup { shift = min(shift, max(0, left)) }
            let grown = alignment == .center ? 2 * shift : alignment == .right ? shift : extra
            guard let wider = try? Length(points: width.points + grown), let moved = try? Length(points: left - shift) else { return (width, placement) }
            var result = placement
            result.offsetX = moved
            return (wider, result)
        }

        private func readTextBoxContent(_ content: XmlElement) throws -> [Block] {
            let collector = BlockCollector()
            for child in content.elements {
                try DocxDocumentReader.parseBodyElement(child, collector, resources.numbering, resources, warnings)
            }
            let content = try TextBoxContent.flatten(collector.toList())
            if content.simplified {
                warnings.warn("DOCX: a box or picture inside a text box gives its blocks when read; other content in it is not mapped.")
            }
            return content.blocks
        }

        /// Reads a text box as Word 2007 and older write it (VML: a shape in `w:pict` with `v:textbox`): its size, position,
        /// wrapping, fill and outline, and the text boxes of a group. False for any other picture.
        private func readVmlTextBox(_ pict: XmlElement) throws -> Bool {
            let vml = DocxVml.namespace
            if let group = pict.firstElement(vml, "group") { return try readVmlGroup(group) }
            let vmlElements = pict.elements.filter { $0.name.namespace == vml }
            if vmlElements.count == 1, vmlElements[0].name.localName == "line" { return readVmlLine(vmlElements[0]) }
            let shapes = pict.elements.filter { $0.firstElement(vml, "textbox")?.firstElement(w, "txbxContent") != nil }
            guard shapes.count == 1 else { return false }
            return try readVmlShape(shapes[0], DocxVml.style(shapes[0]))
        }

        private func readVmlShape(_ shape: XmlElement, _ style: [String: String]) throws -> Bool {
            guard let content = shape.firstElement(DocxVml.namespace, "textbox")?.firstElement(w, "txbxContent"),
                  let width = DocxVml.length(style["width"]), width > 0, let height = DocxVml.length(style["height"]), height > 0 else {
                return false
            }
            let placement = DocxVml.placement(shape, style, inTableCell: resources.inTableCell)
            let fill = DocxVml.isOff(shape.attribute("", "filled"))
                ? (color: nil, ok: true) : DocxVml.color(shape.attribute("", "fillcolor") ?? "white")
            let outline = DocxVml.isOff(shape.attribute("", "stroked"))
                ? (color: nil, ok: true) : DocxVml.color(shape.attribute("", "strokecolor") ?? "black")
            if !fill.ok || !outline.ok {
                warnings.warn("DOCX: a shape color that is not a plain RGB value is not mapped when reading.")
            }
            let blocks = try readTextBoxContent(content)
            let weight = DocxVml.length(shape.attribute("", "strokeweight")) ?? 0
            do {
                images.append(try DrawingShape(
                    .textBox, width: Length(points: width), height: Length(points: height), content: blocks,
                    fill: fill.color, outline: outline.color, outlineWidth: Length(points: weight > 0 ? weight : 0.75),
                    wrap: inGroup ? .none : DocxVml.wrap(shape, style),
                    offsetX: placement.offsetX, offsetY: placement.offsetY,
                    horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                    horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
                    altText: shape.attribute("", "alt"),
                    textInsets: Self.vmlInsets(shape.firstElement(DocxVml.namespace, "textbox")?.attribute("", "inset")),
                    // mso-fit-shape-to-text sits in the style of v:textbox.
                    growsWithText: (shape.firstElement(DocxVml.namespace, "textbox")?.attribute("", "style") ?? "")
                        .replacingOccurrences(of: " ", with: "").split(separator: ";")
                        .contains { $0 == "mso-fit-shape-to-text:t" || $0 == "mso-fit-shape-to-text:true" }))
                return true
            } catch is RegletError {
                return false
            }
        }

        /// Reads a line as Word 2007 and older write it (`v:line` from one point to another): its outline, dash and arrowheads
        /// (`v:stroke`), placed by its ends. False without both ends.
        private func readVmlLine(_ line: XmlElement) -> Bool {
            func point(_ value: String?) -> (x: Double, y: Double)? {
                let parts = (value ?? "0,0").split(separator: ",", omittingEmptySubsequences: false)
                guard parts.count == 2, let x = DocxVml.length(parts[0].trimmingCharacters(in: .whitespaces)),
                      let y = DocxVml.length(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
                return (x, y)
            }
            guard let from = point(line.attribute("", "from")), let to = point(line.attribute("", "to")), from != to else { return false }
            let style = DocxVml.style(line)
            let outline = DocxVml.isOff(line.attribute("", "stroked"))
                ? (color: nil, ok: true) : DocxVml.color(line.attribute("", "strokecolor") ?? "black")
            if !outline.ok {
                warnings.warn("DOCX: a shape color that is not a plain RGB value is not mapped when reading.")
            }
            let stroke = line.firstElement(DocxVml.namespace, "stroke")
            func arrow(_ value: String?) -> ShapeArrow {
                switch value {
                case "block": .triangle
                case "classic": .stealth
                case "diamond": .diamond
                case "oval": .oval
                case "open": .open
                default: .none
                }
            }
            func size(_ value: String?) -> ShapeArrowSize {
                switch value {
                case "narrow", "short": .small
                case "wide", "long": .large
                default: .medium
                }
            }
            func value(_ name: String) -> String? { stroke?.attribute("", name) }
            let dash: ShapeDash = switch value("dashstyle") {
            case nil, "solid": .solid
            case "dot", "shortdot", "1 1": .dot
            default: .dash
            }
            // A line of the model falls to the right from its start; one drawn the other way swaps its ends, one that rises is a path.
            let backwards = to.x < from.x || (to.x == from.x && to.y < from.y)
            let (start, end) = backwards ? (to, from) : (from, to)
            let (width, height) = (abs(to.x - from.x), abs(to.y - from.y))
            let rises = end.y < start.y
            let (startEnd, endEnd) = backwards ? ("end", "start") : ("start", "end")
            let placement = DocxVml.placement(line, style, inTableCell: resources.inTableCell)
            let floating = style["position"] == "absolute"
            let weight = DocxVml.length(line.attribute("", "strokeweight")) ?? 0
            do {
                let steps = rises ? [ShapePathStep(.moveTo, x: .zero, y: try Length(points: height)), ShapePathStep(.lineTo, x: try Length(points: width), y: .zero)] : nil
                images.append(try DrawingShape(
                    rises ? .freeform : .line, width: Length(points: width), height: Length(points: height), path: steps,
                    outline: outline.color, outlineWidth: Length(points: weight > 0 ? weight : 0.75), dash: dash,
                    startArrow: arrow(value(startEnd + "arrow")), endArrow: arrow(value(endEnd + "arrow")),
                    startArrowWidth: size(value(startEnd + "arrowwidth")), startArrowLength: size(value(startEnd + "arrowlength")),
                    endArrowWidth: size(value(endEnd + "arrowwidth")), endArrowLength: size(value(endEnd + "arrowlength")),
                    wrap: inGroup ? .none : DocxVml.wrap(line, style),
                    // The ends place a floating line: they count from its anchor.
                    offsetX: floating ? Length(points: min(from.x, to.x) + (placement.offsetX?.points ?? 0)) : nil,
                    offsetY: floating ? Length(points: min(from.y, to.y) + (placement.offsetY?.points ?? 0)) : nil,
                    horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                    altText: line.attribute("", "alt")))
                return true
            } catch {
                return false
            }
        }

        /// Reads the text boxes of a VML group, placed as `readGroup` does; other members are reported. False without any.
        private func readVmlGroup(_ group: XmlElement) throws -> Bool {
            let style = DocxVml.style(group)
            guard let width = DocxVml.length(style["width"]), width > 0, let height = DocxVml.length(style["height"]), height > 0 else { return false }
            let first = images.count
            inGroup = true
            try readVmlMembers(group, InlineReader.vmlScale(group, 0, 0, width, height), 0)
            inGroup = false
            if images.count == first { return false }
            try finishGroup(
                first, Length(points: width), Length(points: height), DocxVml.wrap(group, style),
                DocxVml.placement(group, style, inTableCell: resources.inTableCell), group.attribute("", "alt"))
            return true
        }

        private static func vmlScale(_ element: XmlElement, _ left: Double, _ top: Double, _ width: Double, _ height: Double) -> GroupScale {
            .inside(left: left, top: top, width: width, height: height,
                    origin: DocxVml.pair(element.attribute("", "coordorigin"), missing: 0),
                    span: DocxVml.pair(element.attribute("", "coordsize"), missing: 1000))
        }

        private func readVmlMembers(_ parent: XmlElement, _ scale: GroupScale, _ depth: Int) throws {
            for member in parent.elements where member.name.namespace == DocxVml.namespace && member.name.localName != "shapetype" {
                let place = DocxVml.style(member)
                let left = scale.left(DocxVml.number(place["left"])), top = scale.top(DocxVml.number(place["top"]))
                let width = DocxVml.number(place["width"]) * scale.scaleX, height = DocxVml.number(place["height"]) * scale.scaleY
                if member.name.localName == "group", depth < InlineReader.maxGroupDepth {
                    try readVmlMembers(member, InlineReader.vmlScale(member, left, top, width, height), depth + 1)
                    continue
                }
                let style = [
                    "position": "absolute", "margin-left": "\(max(0, left))pt", "margin-top": "\(max(0, top))pt",
                    "width": "\(width)pt", "height": "\(height)pt",
                ]
                if try !readVmlShape(member, style) {
                    warnings.warn("DOCX: a shape without text in a VML group is not mapped when reading.")
                }
            }
        }

        /// Reads a shape or text box (`wps:wsp`, ADR-0022): preset geometries and custom paths with a
        /// solid fill and outline. Anything else is reported and left out.
        private func readShape(_ drawing: XmlElement, _ wsp: XmlElement) throws {
            let wps = InlineReader.wps
            let spPr = wsp.firstElement(wps, "spPr")
            let extent = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "extent") }
            let width = InlineReader.nonNegativeEmu(extent?.attribute("", "cx"))
            let height = InlineReader.nonNegativeEmu(extent?.attribute("", "cy"))
            let anchor = drawing.firstElement(DocxDocumentReader.wp, "anchor")
            let content = wsp.firstElement(wps, "txbx")?.firstElement(w, "txbxContent")
            let preset = spPr?.firstElement(a, "prstGeom")?.attribute("", "prst")
            let custom = spPr?.firstElement(a, "custGeom")?.firstElement(a, "pathLst")?.firstElement(a, "path")

            let kind: ShapeKind?
            // The text of a line or a custom path is its label.
            if content != nil, custom == nil, preset != "line", preset != "straightConnector1" { kind = .textBox }
            else if custom != nil { kind = .freeform }
            else {
                switch preset {
                case "rect": kind = .rectangle
                case "roundRect": kind = .roundRectangle
                case "ellipse": kind = .ellipse
                case "line", "straightConnector1": kind = .line
                default: kind = nil
                }
            }
            // A line of the model falls to the right; flipped in one direction it rises.
            let xfrm = spPr?.firstElement(a, "xfrm")
            let rising = kind == .line && InlineReader.isFlipped(xfrm, "flipH") != InlineReader.isFlipped(xfrm, "flipV")
                && (width?.points ?? 0) > 0 && (height?.points ?? 0) > 0
            guard let kind = rising ? .freeform : kind, var width, let height else {
                warnings.warn("DOCX: the shape geometry '\(preset ?? "custom")' is not mapped when reading.")
                return
            }

            let blocks = try content.map(readTextBoxContent)

            var steps: [ShapePathStep]?
            if kind == .freeform {
                steps = custom.map { InlineReader.readPath($0, width, height) }
                    ?? [ShapePathStep(.moveTo, x: .zero, y: height), ShapePathStep(.lineTo, x: width, y: .zero)]
                if steps == nil {
                    warnings.warn("DOCX: a custom shape path is not mapped when reading.")
                    return
                }
            }

            let style = wsp.firstElement(wps, "style")
            var (fill, fillOk) = shapeColor(spPr, none: spPr?.firstElement(a, "noFill") != nil)
            let line = spPr?.firstElement(a, "ln")
            var (outline, outlineOk) = shapeColor(line, none: line?.firstElement(a, "noFill") != nil)
            // Without its own fill or line, a shape takes the theme color of its style (a:fillRef, a:lnRef).
            let fillNames: Set<String> = ["noFill", "solidFill", "gradFill", "blipFill", "pattFill", "grpFill"]
            if fill == nil, fillOk, !(spPr?.elements.contains { fillNames.contains($0.name.localName) } ?? false) {
                (fill, fillOk) = styleColor(style?.firstElement(a, "fillRef"))
            }
            if outline == nil, outlineOk,
               !(line?.elements.contains { ["noFill", "solidFill", "gradFill", "pattFill"].contains($0.name.localName) } ?? false) {
                (outline, outlineOk) = styleColor(style?.firstElement(a, "lnRef"))
            }
            if !fillOk || !outlineOk {
                warnings.warn("DOCX: a shape color that is not a plain RGB value is not mapped when reading.")
            }

            let dash: ShapeDash
            switch line?.firstElement(a, "prstDash")?.attribute("", "val") {
            case "dash", "sysDash", "lgDash", "dashDot", "lgDashDot": dash = .dash
            case "sysDot", "dot": dash = .dot
            default: dash = .solid
            }
            // a:headEnd is the start of the path, a:tailEnd its end; a line flipped horizontally runs the other way than the model's.
            func arrow(_ end: XmlElement?) -> ShapeArrow {
                switch end?.attribute("", "type") {
                case "triangle": return .triangle
                case "stealth": return .stealth
                case "diamond": return .diamond
                case "oval": return .oval
                case "arrow": return .open
                default: return .none
                }
            }
            func size(_ end: XmlElement?, _ attribute: String) -> ShapeArrowSize {
                switch end?.attribute("", attribute) {
                case "sm": .small
                case "lg": .large
                default: .medium
                }
            }
            let (head, tail) = (line?.firstElement(a, "headEnd"), line?.firstElement(a, "tailEnd"))
            var (startArrow, endArrow) = kind == .line || kind == .freeform ? (arrow(head), arrow(tail)) : (ShapeArrow.none, ShapeArrow.none)
            var (startSize, endSize) = ((size(head, "w"), size(head, "len")), (size(tail, "w"), size(tail, "len")))
            if custom == nil, InlineReader.isFlipped(xfrm, "flipH") {
                (startArrow, endArrow) = (endArrow, startArrow)
                (startSize, endSize) = (endSize, startSize)
            }
            let outlineWidth = line?.attribute("", "w").flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
                .flatMap { try? Length(points: Double($0) / 12700.0) }
            let rotation = spPr?.firstElement(a, "xfrm")?.attribute("", "rot").flatMap { Int64($0) }.map { Double($0) / 60000.0 } ?? 0
            let docPr = drawing.descendants().first { $0.name == DocxDocumentReader.name(wp, "docPr") }
            var placement = imagePlacement(anchor)
            if kind == .textBox, let blocks, fill == nil, outline == nil, rotation == 0, placement.offsetX != nil,
               wsp.firstElement(wps, "bodyPr")?.attribute("", "wrap") == "none" {
                (width, placement) = fitUnwrapped(blocks, width, placement)
            }
            do {
                images.append(try DrawingShape(
                    kind, width: width, height: height, content: blocks, path: steps,
                    fill: fill, outline: outline, outlineWidth: outlineWidth, dash: dash,
                    startArrow: startArrow, endArrow: endArrow,
                    startArrowWidth: startSize.0, startArrowLength: startSize.1, endArrowWidth: endSize.0, endArrowLength: endSize.1,
                    rotation: rotation,
                    wrap: imageWrap(anchor),
                    offsetX: placement.offsetX, offsetY: placement.offsetY,
                    horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                    horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
                    altText: docPr?.attribute("", "descr"),
                    textInsets: kind == .textBox ? Self.bodyInsets(wsp.firstElement(wps, "bodyPr")) : nil,
                    growsWithText: kind == .textBox && wsp.firstElement(wps, "bodyPr")?.firstElement(a, "spAutoFit") != nil))
            } catch is RegletError {
                warnings.warn("DOCX: a shape with an invalid size or path is not mapped when reading.")
            }
        }

        /// The insets of a text box (a:bodyPr lIns, tIns, rIns, bIns in EMU); a missing or invalid one is Word's default
        /// (0.1 in left and right, 0.05 in top and bottom).
        private static func bodyInsets(_ bodyPr: XmlElement?) -> PageMargins? {
            func inset(_ name: String, _ fallback: Int64) -> Length {
                let emu = bodyPr?.attribute("", name).flatMap { Int64($0) }.flatMap { (0...51_206_400).contains($0) ? $0 : nil } ?? fallback
                return (try? Length(points: Double(emu) / 12700.0)) ?? .zero
            }
            return try? PageMargins(top: inset("tIns", 45720), right: inset("rIns", 91440), bottom: inset("bIns", 45720), left: inset("lIns", 91440))
        }

        /// The insets of a VML text box (v:textbox inset: left, top, right, bottom; a missing one is the default).
        private static func vmlInsets(_ inset: String?) -> PageMargins? {
            let parts = (inset ?? "").split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            func part(_ index: Int, _ fallback: Double) -> Length {
                let points = index < parts.count ? DocxVml.length(parts[index]).flatMap { (0...4032).contains($0) ? $0 : nil } : nil
                return (try? Length(points: points ?? fallback)) ?? .zero
            }
            return try? PageMargins(top: part(1, 3.6), right: part(2, 7.2), bottom: part(3, 3.6), left: part(0, 7.2))
        }

        private static func nonNegativeEmu(_ value: String?) -> Length? {
            guard let value, let emu = Int64(value), emu >= 0 else { return nil }
            return try? Length(points: Double(emu) / 12700.0)
        }

        private lazy var themeColors: [String: String] = DocxDocumentReader.readThemeColors(resources.zip)

        /// The color below `container`/`solidFill`; not ok for another kind of color.
        private func shapeColor(_ container: XmlElement?, none: Bool) -> (Color?, Bool) {
            guard !none, let fill = container?.firstElement(a, "solidFill") else { return (nil, true) }
            return colorElement(fill)
        }

        /// The color of a style reference (`a:fillRef idx="1"` with a color child); index 0 means none.
        private func styleColor(_ reference: XmlElement?) -> (Color?, Bool) {
            guard let reference, let index = reference.attribute("", "idx"), index != "0" else { return (nil, true) }
            return colorElement(reference)
        }

        /// An RGB (`srgbClr`) or theme color (`schemeClr`, `sysClr`) below `holder`, with its shade,
        /// tint and luminance changes.
        private func colorElement(_ holder: XmlElement) -> (Color?, Bool) {
            let srgb = holder.firstElement(a, "srgbClr"), scheme = holder.firstElement(a, "schemeClr")
            let system = holder.firstElement(a, "sysClr")
            guard let element = srgb ?? scheme ?? system else { return (nil, false) }
            var rgb: String?
            if let srgb {
                rgb = srgb.attribute("", "val")
            } else if let scheme {
                let aliases = ["tx1": "dk1", "bg1": "lt1", "tx2": "dk2", "bg2": "lt2"]
                let value = scheme.attribute("", "val")
                rgb = value.flatMap { themeColors[aliases[$0] ?? $0] }
            } else {
                rgb = system?.attribute("", "lastClr")
            }
            guard let rgb, rgb.count == 6, rgb.allSatisfy(\.isHexDigit), let base = Int(rgb, radix: 16) else {
                return (nil, false)
            }

            var channels = [Double((base >> 16) & 255), Double((base >> 8) & 255), Double(base & 255)]
            for change in element.elements {
                guard let thousandths = change.attribute("", "val").flatMap({ Double($0) }), thousandths.isFinite else { continue }
                let factor = min(max(thousandths / 100000.0, 0), 10)
                switch change.name.localName {
                case "shade": channels = channels.map { $0 * min(1, factor) }
                case "tint": channels = channels.map { 255 - (255 - $0) * min(1, factor) }
                case "lumMod", "lumOff":
                    var (hue, saturation, luminance) = InlineReader.toHsl(channels)
                    luminance = change.name.localName == "lumMod" ? luminance * factor : luminance + factor
                    channels = InlineReader.fromHsl(hue, saturation, min(max(luminance, 0), 1))
                default: break
                }
            }
            let hex = channels.map { String(format: "%02X", Int(min(max($0, 0), 255).rounded(.toNearestOrEven))) }.joined()
            return ((try? Color(hex: hex)), true)
        }

        private static func toHsl(_ rgb: [Double]) -> (Double, Double, Double) {
            let r = rgb[0] / 255, g = rgb[1] / 255, b = rgb[2] / 255
            let high = max(r, g, b), low = min(r, g, b), l = (high + low) / 2, d = high - low
            if d == 0 { return (0, 0, l) }
            let s = l > 0.5 ? d / (2 - high - low) : d / (high + low)
            let h = high == r ? ((g - b) / d) + (g < b ? 6 : 0) : high == g ? ((b - r) / d) + 2 : ((r - g) / d) + 4
            return (h / 6, s, l)
        }

        private static func fromHsl(_ h: Double, _ s: Double, _ l: Double) -> [Double] {
            if s == 0 { return [l * 255, l * 255, l * 255] }
            let q = l < 0.5 ? l * (1 + s) : l + s - (l * s)
            let p = (2 * l) - q
            func channel(_ value: Double) -> Double {
                let t = (value + 1).truncatingRemainder(dividingBy: 1)
                let result = t < 1.0 / 6 ? p + ((q - p) * 6 * t)
                    : t < 0.5 ? q : t < 2.0 / 3 ? p + ((q - p) * ((2.0 / 3) - t) * 6) : p
                return 255 * result
            }
            return [channel(h + (1.0 / 3)), channel(h), channel(h - (1.0 / 3))]
        }

        /// The steps of a custom path, scaled from the path's own size to the shape's size.
        private static func readPath(_ path: XmlElement, _ width: Length, _ height: Length) -> [ShapePathStep]? {
            guard let pathWidth = path.attribute("", "w").flatMap({ Int64($0) }), pathWidth > 0,
                  let pathHeight = path.attribute("", "h").flatMap({ Int64($0) }), pathHeight > 0 else { return nil }
            let scaleX = width.points / Double(pathWidth), scaleY = height.points / Double(pathHeight)
            func point(_ pt: XmlElement?) -> (Length, Length)? {
                guard let pt, let px = pt.attribute("", "x").flatMap({ Int64($0) }),
                      let py = pt.attribute("", "y").flatMap({ Int64($0) }),
                      let x = try? Length(points: Double(px) * scaleX), let y = try? Length(points: Double(py) * scaleY)
                else { return nil }
                return (x, y)
            }
            var steps: [ShapePathStep] = []
            for element in path.elements {
                let points = element.elements(a, "pt")
                switch element.name.localName {
                case "moveTo", "lnTo":
                    guard points.count == 1, let p = point(points[0]) else { return nil }
                    steps.append(ShapePathStep(element.name.localName == "moveTo" ? .moveTo : .lineTo, x: p.0, y: p.1))
                case "cubicBezTo":
                    guard points.count == 3, let c1 = point(points[0]), let c2 = point(points[1]), let p = point(points[2])
                    else { return nil }
                    steps.append(ShapePathStep(.cubicTo, x: p.0, y: p.1, x1: c1.0, y1: c1.1, x2: c2.0, y2: c2.1))
                case "close":
                    steps.append(ShapePathStep(.close, x: .zero, y: .zero))
                default:
                    return nil
                }
            }
            return steps.isEmpty ? nil : steps
        }

        private final class FieldState {
            var instruction = ""
            var instructionDone = false
            var mapped = false
            var inResult = false
            var general = false
            /// Whether the field is locked (w:fldLock): Word does not update it.
            var locked = false
            var result = ""
            var location: (Int, Int)?
        }
    }

    // MARK: - Tables

    private static func readTableStyles(_ root: XmlElement?) -> [String: TableStyle] {
        guard let root else { return [:] }
        var result: [String: TableStyle] = [:]
        for style in root.elements(w, "style") where style.attribute(w, "type") == "table" {
            guard let id = style.attribute(w, "styleId") else { continue }
            let name = style.firstElement(w, "name")?.attribute(w, "val") ?? id
            func conditional(_ type: String) -> XmlElement? {
                style.elements(w, "tblStylePr").first { $0.attribute(w, "type") == type }
            }
            func background(_ type: String) -> Color? {
                let element = conditional(type)
                let shading = element?.firstElement(w, "tcPr")?.firstElement(w, "shd") ?? element?.firstElement(w, "shd")
                return DocxStyleReading.parseHexColor(shading?.attribute(w, "fill"))
            }
            func area(_ type: String) -> TableStyleArea? {
                guard let element = conditional(type) else { return nil }
                let borders = element.firstElement(w, "tcPr")?.firstElement(w, "tcBorders") ?? element.firstElement(w, "tcBorders")
                let side = borders?.elements.first { ["top", "left", "bottom", "right"].contains($0.name.localName) }
                let border = try? DocxStyleReading.readBorder(side)
                let run = element.firstElement(w, "rPr")
                let bold = run?.firstElement(w, "b").map(DocxStyleReading.isOn)
                let italic = run?.firstElement(w, "i").map(DocxStyleReading.isOn)
                let color = DocxStyleReading.parseHexColor(run?.firstElement(w, "color")?.attribute(w, "val"))
                guard border != nil || bold != nil || italic != nil || color != nil else { return nil }
                return TableStyleArea(border: border, bold: bold, italic: italic, textColor: color)
            }
            let properties = style.firstElement(w, "tblPr")
            let border = try? readTableBorder(properties?.firstElement(w, "tblBorders"))
            let padding = readCellMargin(properties?.firstElement(w, "tblCellMar"))
            if let value = try? TableStyle(name: name, border: border, cellPadding: padding,
                headerBackground: background("firstRow"), bandBackground: background("band1Horz"),
                firstColumnBackground: background("firstCol"), lastColumnBackground: background("lastCol"),
                lastRowBackground: background("lastRow"), headerRow: area("firstRow"), bandRow: area("band1Horz"),
                firstColumn: area("firstCol"), lastColumn: area("lastCol"), lastRow: area("lastRow")) {
                result[id] = value
            }
        }
        return result
    }

    /// Reads a table's border from the first outer side; `none` or `nil` on all four outer sides (and any inner line
    /// given) is `ParagraphBorder.none` (no grid), not a missing border (which falls back to the default grid).
    private static func readTableBorder(_ borders: XmlElement?) throws -> ParagraphBorder? {
        guard let borders else { return nil }
        let sides = borders.elements.filter {
            ["top", "left", "bottom", "right", "insideH", "insideV", "start", "end"].contains($0.name.localName)
        }
        // Only all four outer sides cleared mean no border; inner lines alone cleared keep the style's outer border.
        func cleared(_ names: String...) -> Bool { sides.contains { names.contains($0.name.localName) } }
        if cleared("top"), cleared("bottom"), cleared("left", "start"), cleared("right", "end"),
           sides.allSatisfy({ ["none", "nil"].contains($0.attribute(w, "val")) }) { return ParagraphBorder.none }
        return try DocxStyleReading.readBorder(sides.first { ["top", "left", "bottom", "right"].contains($0.name.localName) })
    }

    /// Reads a table (phase AJ, AJ01): the style, the borders, the cell padding, the width in
    /// percent, the column widths, the row heights and the cell properties (spans, background,
    /// vertical alignment and borders).
    private static func readTable(
        _ tbl: XmlElement,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws -> TableBlock {
        let tblPr = tbl.firstElement(w, "tblPr")
        let styleId = tblPr?.firstElement(w, "tblStyle")?.attribute(w, "val")
        let border = try readTableBorder(tblPr?.firstElement(w, "tblBorders"))
        let (horizontalPadding, verticalPadding) = readCellMargins(tblPr?.firstElement(w, "tblCellMar"))
        let uniformPadding = horizontalPadding == verticalPadding
        var leftIndent: Length?
        if let tblInd = tblPr?.firstElement(w, "tblInd"), [nil, "dxa"].contains(tblInd.attribute(w, "type")),
           let twips = tblInd.attribute(w, "w").flatMap(DocxStyleReading.parseInteger), twips != 0 {
            leftIndent = try? Length(points: twips / 20.0)
        }

        let fixedLayout = tblPr?.firstElement(w, "tblLayout")?.attribute(w, "type") == "fixed"
        var widthPercent: Double?
        if let width = tblPr?.firstElement(w, "tblW"), width.attribute(w, "type") == "pct",
           let percent = DocxStyleReading.parseFloat(width.attribute(w, "w")) {
            widthPercent = min(max(percent / 50.0, 0.01), TableBlock.maxWidthPercent)
        }

        var columnWidths = try (tbl.firstElement(w, "tblGrid")?.elements(w, "gridCol") ?? []).compactMap { column -> Length? in
            guard let value = column.attribute(w, "w"), let twips = DocxStyleReading.parseInteger(value), twips > 0 else { return nil }
            return try Length(points: twips / 20.0)
        }

        let rowElements = tableChildren(tbl, "tr")
        // What a cell gets from the table when it has no margins of its own.
        let tableStyle = styleId.flatMap { resources.tableStyles[$0] }
        let tablePadding = (
            horizontal: horizontalPadding ?? tableStyle?.cellPadding ?? Typography.tableCellPaddingHorizontal,
            vertical: verticalPadding ?? tableStyle?.cellPadding ?? Typography.tableCellPaddingVertical)
        // Every cell width "auto" outside a fixed layout: Word sizes the columns by their content, the grid is an estimate.
        let cellWidths = rowElements.flatMap { tableChildren($0, "tc") }.map { $0.firstElement(w, "tcPr")?.firstElement(w, "tcW") }
        let autoFit = !fixedLayout && widthPercent == nil && !cellWidths.isEmpty
            && cellWidths.allSatisfy { $0?.attribute(w, "type") == "auto" }
        if autoFit { columnWidths = [] }
        let parsedRows = try rowElements.map { try readTableCells($0, numbering, resources, warnings) }
        var rows: [TableRow] = []
        var covered: [Int: Int] = [:] // grid column of a merged cell: the first row below it
        for (rowIndex, tr) in rowElements.enumerated() {
            var cells: [TableCell] = []
            for parsed in parsedRows[rowIndex] {
                // A continued cell is covered by the row span of the cell above; without one to continue it starts the
                // merge itself, as in Word.
                if parsed.verticalMerge == .continue, (covered[parsed.gridStart] ?? 0) > rowIndex { continue }
                let rowSpan = parsed.verticalMerge == .none ? 1 : min(countRowSpan(parsedRows, rowIndex, parsed.gridStart), TableCell.maxSpan)
                covered[parsed.gridStart] = rowIndex + rowSpan
                let cell = parsed.cell
                // A side equal to what the table gives is left to the table, so a table whose writer repeats its padding
                // on every cell reads back as it was; equal axes become `padding`.
                let horizontal = parsed.margins.horizontal == tablePadding.horizontal ? nil : parsed.margins.horizontal
                let vertical = parsed.margins.vertical == tablePadding.vertical ? nil : parsed.margins.vertical
                let uniform = horizontal != nil && horizontal == vertical
                cells.append(try TableCell(
                    blocks: cell.blocks, alignment: cell.alignment, verticalAlignment: cell.verticalAlignment,
                    columnSpan: cell.columnSpan, rowSpan: rowSpan, background: cell.background,
                    padding: uniform ? horizontal : cell.padding, paddingHorizontal: uniform ? nil : horizontal ?? cell.paddingHorizontal,
                    paddingVertical: uniform ? nil : vertical ?? cell.paddingVertical, borders: cell.borders))
            }
            let height = try readRowHeight(tr)
            let keep = tr.firstElement(w, "trPr")?.firstElement(w, "cantSplit").map(DocxStyleReading.isOn) ?? false
            rows.append(try TableRow(cells: cells, isHeader: height.isHeader, height: height.height, heightRule: height.rule, keepTogether: keep))
        }

        // The writers take a width for every column: grid columns no cell reaches are left out, and columns missing in the
        // grid get the average width (a partial set wider than the page could not be laid out).
        if !columnWidths.isEmpty {
            let columns = TableLayout.logicalColumns(try TableBlock(rows: rows))
            if columnWidths.count != columns {
                let average = try Length(points: columnWidths.reduce(0) { $0 + $1.points } / Double(columnWidths.count))
                columnWidths = columnWidths.prefix(columns) + Array(repeating: average, count: max(0, columns - columnWidths.count))
            }
        }

        return try TableBlock(
            rows: rows, columnWidths: columnWidths.isEmpty ? nil : columnWidths, border: border,
            cellPadding: uniformPadding ? horizontalPadding : nil, widthPercent: widthPercent,
            style: styleId.flatMap { resources.tableStyles[$0] },
            cellPaddingHorizontal: uniformPadding ? nil : horizontalPadding,
            cellPaddingVertical: uniformPadding ? nil : verticalPadding, leftIndent: leftIndent,
            fixedColumnWidths: fixedLayout && !columnWidths.isEmpty,
            columnWidthPercents: readColumnPercents(rowElements.first, columnWidths.count), autoFit: autoFit)
    }

    /// The column percents of a table whose first row gives every column a `w:tcW w:type="pct"` of its
    /// own (no spans); nil otherwise, so the grid widths apply.
    private static func readColumnPercents(_ firstRow: XmlElement?, _ columns: Int) -> [Double]? {
        guard let firstRow, columns > 0 else { return nil }
        var percents: [Double] = []
        for tc in tableChildren(firstRow, "tc") {
            let tcPr = tc.firstElement(w, "tcPr")
            guard tcPr?.firstElement(w, "gridSpan") == nil, let width = tcPr?.firstElement(w, "tcW"),
                  width.attribute(w, "type") == "pct",
                  let fiftieths = width.attribute(w, "w").flatMap(Double.init), fiftieths.isFinite, fiftieths > 0 else { return nil }
            percents.append(fiftieths / 50)
        }
        guard percents.count == columns else { return nil }
        // Rounded fiftieths can sum a little past 100; the writers stretch the shares anyway.
        let total = percents.reduce(0, +)
        let scaled = total > 100 ? percents.map { $0 * 100 / total } : percents
        // A tiny share beside a huge one can underflow to 0; then the grid widths apply.
        return scaled.allSatisfy({ $0 > 0 }) && scaled.reduce(0, +) <= 100 + 1e-9 ? scaled : nil
    }

    /// The horizontal cell margin of a table (`w:left` or `w:start`, in twips); nil when not positive.
    static func readCellMargin(_ margins: XmlElement?) -> Length? { readCellMargins(margins).horizontal }

    /// The left (horizontal) and top (vertical) cell margin; nil where it is absent or invalid.
    static func readCellMargins(_ margins: XmlElement?) -> (horizontal: Length?, vertical: Length?) {
        func side(_ element: XmlElement?, minimum: Double) -> Length? {
            guard let value = element?.attribute(w, "w"), let twips = DocxStyleReading.parseInteger(value),
                  twips >= minimum else { return nil }
            return try? Length(points: twips / 20.0)
        }
        guard let margins else { return (nil, nil) }
        return (side(margins.firstElement(w, "left") ?? margins.firstElement(w, "start"), minimum: 1),
                side(margins.firstElement(w, "top"), minimum: 0))
    }

    /// The number of rows a vertically merged cell covers.
    private static func countRowSpan(_ rows: [[ParsedCell]], _ rowIndex: Int, _ gridStart: Int) -> Int {
        var span = 1
        for row in rows.dropFirst(rowIndex + 1) {
            guard row.contains(where: { $0.gridStart == gridStart && $0.verticalMerge == .continue }) else { break }
            span += 1
        }
        return span
    }

    /// The height of a table row.
    private static func readRowHeight(_ tr: XmlElement) throws -> (height: Length?, rule: TableRowHeightRule, isHeader: Bool) {
        let trPr = tr.firstElement(w, "trPr")
        let isHeader = trPr?.firstElement(w, "tblHeader") != nil
        guard let trHeight = trPr?.firstElement(w, "trHeight") else { return (nil, .auto, isHeader) }
        var height: Length?
        if let value = trHeight.attribute(w, "val"), let twips = DocxStyleReading.parseInteger(value), twips > 0 {
            height = try Length(points: twips / 20.0)
        }
        let rule: TableRowHeightRule
        switch trHeight.attribute(w, "hRule") {
        case "exact": rule = .exactly
        case "atLeast": rule = .atLeast
        default: rule = .auto
        }
        return (height, rule, isHeader)
    }

    /// The rows of a table or the cells of a row, also those inside content controls and custom XML.
    private static func tableChildren(_ parent: XmlElement, _ localName: String) -> [XmlElement] {
        parent.elements.flatMap { child -> [XmlElement] in
            if child.name == name(w, localName) { return [child] }
            if child.name == wSdt { return child.elements(w, "sdtContent").flatMap { tableChildren($0, localName) } }
            return child.name == wCustomXml ? tableChildren(child, localName) : []
        }
    }

    /// The vertical merge of a cell (the row span).
    private enum VerticalMerge { case none, restart, `continue` }

    /// A cell of a table with its position in the grid.
    private struct ParsedCell {
        let cell: TableCell
        let gridStart: Int
        let verticalMerge: VerticalMerge
        var margins: (horizontal: Length?, vertical: Length?) = (nil, nil)
    }

    /// The left (horizontal) and top (vertical) margin of one cell (`w:tcMar`); 0 is a valid margin here.
    private static func readCellOwnMargins(_ margins: XmlElement?) -> (horizontal: Length?, vertical: Length?) {
        func side(_ element: XmlElement?) -> Length? {
            guard let element, let value = element.attribute(w, "w"), let twips = DocxStyleReading.parseInteger(value),
                  twips >= 0, twips <= 31_680, [nil, "dxa"].contains(element.attribute(w, "type")) else { return nil }
            return try? Length(points: twips / 20.0)
        }
        guard let margins else { return (nil, nil) }
        return (side(margins.firstElement(w, "left") ?? margins.firstElement(w, "start")), side(margins.firstElement(w, "top")))
    }

    private static func readTableCells(
        _ tr: XmlElement,
        _ numbering: [String: NumberingDefinition],
        _ resources: DocxResources,
        _ warnings: Warnings
    ) throws -> [ParsedCell] {
        var cells: [ParsedCell] = []
        var column = 0
        var resources = resources
        resources.inTableCell = true
        for tc in tableChildren(tr, "tc") {
            let cellBlocks = BlockCollector()
            for cellChild in tc.elements where !isClosingParagraph(cellChild, in: tc) {
                try parseBodyElement(cellChild, cellBlocks, numbering, resources, warnings)
            }
            let tcPr = tc.firstElement(w, "tcPr")
            var columnSpan = 1
            if let value = tcPr?.firstElement(w, "gridSpan")?.attribute(w, "val"), let span = Int(value), span > 1 {
                columnSpan = min(span, TableCell.maxSpan)
            }
            // In OOXML a vMerge without a value continues the merge; "restart" starts it.
            var verticalMerge = VerticalMerge.none
            if let vMerge = tcPr?.firstElement(w, "vMerge") {
                verticalMerge = (vMerge.attribute(w, "val") ?? "continue") == "restart" ? .restart : .continue
            }
            let alignment: TableCellVerticalAlignment
            switch tcPr?.firstElement(w, "vAlign")?.attribute(w, "val") {
            case "center": alignment = .center
            case "bottom": alignment = .bottom
            default: alignment = .top
            }
            let cell = try TableCell(
                blocks: cellBlocks.toList(), verticalAlignment: alignment, columnSpan: columnSpan,
                background: DocxStyleReading.readShading(tcPr?.firstElement(w, "shd")),
                borders: try readCellBorders(tcPr?.firstElement(w, "tcBorders")))
            cells.append(ParsedCell(cell: cell, gridStart: column, verticalMerge: verticalMerge,
                                    margins: readCellOwnMargins(tcPr?.firstElement(w, "tcMar"))))
            column += columnSpan
        }
        return cells
    }

    /// Reads the borders of a table cell (per side); `none` is an explicit border-off.
    private static func readCellBorders(_ borders: XmlElement?) throws -> ParagraphBorders? {
        guard let borders else { return nil }
        func side(_ element: XmlElement?) throws -> ParagraphBorder? {
            let value = element?.attribute(w, "val")
            return value == "none" || value == "nil" ? try ParagraphBorder(style: .none) : try DocxStyleReading.readBorder(element)
        }
        let top = try side(borders.firstElement(w, "top"))
        let left = try side(borders.firstElement(w, "left")) ?? side(borders.firstElement(w, "start"))
        let bottom = try side(borders.firstElement(w, "bottom"))
        let right = try side(borders.firstElement(w, "right")) ?? side(borders.firstElement(w, "end"))
        guard top != nil || left != nil || bottom != nil || right != nil else { return nil }
        return ParagraphBorders(top: top, right: right, bottom: bottom, left: left)
    }

    // MARK: - Numbering

    private static func readListKind(
        _ numPr: XmlElement, _ numbering: [String: NumberingDefinition], _ warnings: Warnings
    ) -> (definition: NumberingDefinition, level: Int)? {
        let numId = numPr.firstElement(w, "numId")?.attribute(w, "val")

        // numId 0 removes the numbering (e.g. inherited from the paragraph style).
        guard let numId, numId != "0" else { return nil }

        var level = 0
        if let ilvl = numPr.firstElement(w, "ilvl")?.attribute(w, "val"),
           let parsed = Int(ilvl), parsed >= 0 {
            level = parsed
        }

        if let definition = numbering[numId] { return (definition, level) }

        // A dangling id is not a list: the paragraph is read without a marker and reported.
        warnings.warn("DOCX: the numbering id '\(numId)' has no definition; the list is read as text.")
        return nil
    }

    /// One definition per `w:num` (named `Numbering{numId}`), keyed by numId, plus the
    /// definitions in document order.
    private static func readNumbering(
        _ zip: ZipReader
    ) throws -> ([String: NumberingDefinition], [NumberingDefinition]) {
        guard let numbering = try readXml(zip, DocxConstants.numberingPart) else {
            return ([:], [])
        }

        // abstractNumId → levels. Every level has its own format, start value and formatting of
        // the number (AJ04); the nesting depth selects the level. A `w:abstractNum` without an
        // id is stored under "" like in .NET.
        var levelsByAbstractId: [String: [NumberingLevel]] = [:]

        // A definition that only names a numbering style (w:numStyleLink, as a list of a "list style" is written) has
        // the levels of the definition that defines that style (w:styleLink).
        var styleDefinitions: [String: XmlElement] = [:]
        for entry in numbering.elements(w, "abstractNum") {
            if let styleName = entry.firstElement(w, "styleLink")?.attribute(w, "val"), !styleName.isEmpty,
               !entry.elements(w, "lvl").isEmpty, styleDefinitions[styleName] == nil {
                styleDefinitions[styleName] = entry
            }
        }

        for entry in numbering.elements(w, "abstractNum") {
            var source = entry
            if entry.elements(w, "lvl").isEmpty, let linked = entry.firstElement(w, "numStyleLink")?.attribute(w, "val"),
               !linked.isEmpty, let definition = styleDefinitions[linked] {
                source = definition
            }

            // Word uses nine levels; a malformed definition with more keeps the first nine.
            var levels = source.elements(w, "lvl").prefix(NumberingDefinition.maxLevels).map(readNumberingLevel)
            if levels.isEmpty { levels.append(try! NumberingLevel()) }
            levelsByAbstractId[entry.attribute(w, "abstractNumId") ?? ""] = levels
        }

        var usedNames = Set<String>()
        var result: [String: NumberingDefinition] = [:]
        var ordered: [NumberingDefinition] = []
        var fallback = 0
        for num in numbering.elements(w, "num") {
            let numId = num.attribute(w, "numId") ?? ""

            // Duplicate numId entries: the first wins instead of aborting the read.
            if result[numId] != nil { continue }

            let abstractId = num.firstElement(w, "abstractNumId")?.attribute(w, "val") ?? ""
            var levels = levelsByAbstractId[abstractId] ?? [try! NumberingLevel()]
            applyLevelOverrides(num, &levels)

            var name = "Numbering" + numId
            if !NumberingDefinition.isNcName(name) || !usedNames.insert(name).inserted {
                repeat {
                    fallback += 1
                    name = "Numbering\(fallback)"
                } while !usedNames.insert(name).inserted
            }

            let definition = try NumberingDefinition(name: name, levels: levels)
            result[numId] = definition
            ordered.append(definition)
        }

        return (result, ordered)
    }

    /// Reads one `w:lvl` of a numbering definition.
    private static func readNumberingLevel(_ level: XmlElement) -> NumberingLevel {
        let numberFormat = level.firstElement(w, "numFmt")?.attribute(w, "val")
        let isBullet = numberFormat == "bullet"

        // AJ04: the color and the weight of the number (the run properties of the level).
        let levelProperties = level.firstElement(w, "rPr")
        let index = level.attribute(w, "ilvl").flatMap(DocxStyleReading.parseInteger)
            .map { Int(min(max($0, 0), Double(NumberingDefinition.maxLevels - 1))) } ?? 0
        let text = level.firstElement(w, "lvlText")?.attribute(w, "val")
        let fonts = levelProperties?.firstElement(w, "rFonts")
        let (left, firstLine) = indentOf(level.firstElement(w, "pPr")?.firstElement(w, "ind"))

        // Word 6's numbering (w:legacy, kept by documents made from old ones): with a legacyIndent the text starts at
        // the paragraph's indent as after a tab; without one it follows the number after legacySpace, with no tab, as
        // Word lays it out (though its ListLevel.TrailingCharacter reports a tab). Word takes the indents from the
        // paragraph and its style, not from legacyIndent.
        var suffix = level.firstElement(w, "suff")?.attribute(w, "val").map { $0 == "space" ? ListSuffix.space : $0 == "nothing" ? .nothing : .tab } ?? .tab
        if let legacy = level.firstElement(w, "legacy"), ["1", "true", "on"].contains(legacy.attribute(w, "legacy") ?? "") {
            let legacyIndent = DocxStyleReading.tryPoints(legacy.attribute(w, "legacyIndent")) ?? 0
            let legacySpace = DocxStyleReading.tryPoints(legacy.attribute(w, "legacySpace")) ?? 0
            suffix = legacyIndent > 0 ? .tab : legacySpace > 0 ? .space : .nothing
        }

        return try! NumberingLevel(
            kind: isBullet ? .bullet : .number,
            format: isBullet ? .decimal : numberFormatOf(numberFormat),
            start: numberOf(level.firstElement(w, "start")),
            numberColor: DocxStyleReading.parseHexColor(
                levelProperties?.firstElement(w, "color")?.attribute(w, "val")),
            numberBold: levelProperties?.firstElement(w, "b").map(DocxStyleReading.isOn) ?? false,
            suffix: suffix,
            // The marker's text: Word's lvlText is the model's pattern ("%1.%2", "Section %1.%2"); a bullet becomes Unicode.
            label: isBullet
                ? ListNumbers.bulletOrNull(text, fonts?.attribute(w, "ascii") ?? fonts?.attribute(w, "hAnsi"), index)
                : ListNumbers.patternOrNull(text, index),
            legalNumbering: !isBullet && (level.firstElement(w, "isLgl").map(DocxStyleReading.isOn) ?? false),
            leftIndent: left.map(Length.unchecked),
            firstLineIndent: firstLine.map(Length.unchecked))
    }

    /// A numbering definition whose levels state the default indents (36 pt a level, hanging 18 pt) as unset.
    private static func withoutDefaultIndents(_ definition: NumberingDefinition) throws -> NumberingDefinition {
        let levels = definition.levels.enumerated().map { index, level in
            ListIndents.areDefault(level.leftIndent?.points, level.firstLineIndent?.points, index)
                ? level.copy { $0.leftIndent = nil; $0.firstLineIndent = nil }
                : level
        }
        return levels == definition.levels ? definition : try NumberingDefinition(name: definition.name, levels: levels)
    }

    /// Applies `w:lvlOverride` of a `w:num`: a restarted level (`w:startOverride`) or a fully
    /// overridden level (`w:lvl`), so a list can restart without a new definition.
    private static func applyLevelOverrides(_ num: XmlElement, _ levels: inout [NumberingLevel]) {
        for override in num.elements(w, "lvlOverride") {
            guard let ilvlText = override.attribute(w, "ilvl"), let ilvl = Int(ilvlText),
                  (0..<NumberingDefinition.maxLevels).contains(ilvl) else { continue }
            let level = override.firstElement(w, "lvl")
            let start = override.firstElement(w, "startOverride")
            if level == nil && start == nil { continue }

            while levels.count <= ilvl { levels.append(levels[levels.count - 1]) }

            if let level {
                levels[ilvl] = readNumberingLevel(level)
            } else {
                let old = levels[ilvl]
                levels[ilvl] = try! NumberingLevel(
                    kind: old.kind, format: old.format, start: numberOf(start),
                    numberColor: old.numberColor, numberBold: old.numberBold, suffix: old.suffix,
                    label: old.label, legalNumbering: old.legalNumbering,
                    leftIndent: old.leftIndent, firstLineIndent: old.firstLineIndent)
            }
        }
    }

    /// An optional integer value element (`w:start`, `w:startOverride`).
    private static func numberOf(_ element: XmlElement?) -> Int {
        guard let text = element?.attribute(w, "val"), let value = Int32(text).map(Int.init), value >= 1 else { return 1 }
        return value
    }

    /// The number format of a list level (phase AC, AC01).
    private static func numberFormatOf(_ value: String?) -> ListNumberFormat {
        switch value {
        case "upperRoman": return .upperRoman
        case "lowerRoman": return .lowerRoman
        case "upperLetter": return .upperLetter
        case "lowerLetter": return .lowerLetter
        case "decimalZero": return .decimalZero
        default: return .decimal
        }
    }

    // MARK: - Section properties

    private static func parseSectionProperties(_ sectPr: XmlElement) -> SectionProps {
        let pgSz = sectPr.firstElement(w, "pgSz")
        var width = parseTwips(pgSz?.attribute(w, "w"), fallback: PageSize.a4.width.points)
        var height = parseTwips(pgSz?.attribute(w, "h"), fallback: PageSize.a4.height.points)
        let orient = pgSz?.attribute(w, "orient")

        // Word allows negative top/bottom margins (text may overlap the header);
        // the model does not, so they are clamped. A missing or invalid page
        // size falls back to A4.
        let pgMar = sectPr.firstElement(w, "pgMar")
        let margin = try! PageMargins(
            top: Length(points: abs(parseTwips(pgMar?.attribute(w, "top"), fallback: 72))),
            right: Length(points: max(0, parseTwips(pgMar?.attribute(w, "right"), fallback: 72))),
            bottom: Length(points: abs(parseTwips(pgMar?.attribute(w, "bottom"), fallback: 72))),
            left: Length(points: max(0, parseTwips(pgMar?.attribute(w, "left"), fallback: 72))))
        if width <= 0 || height <= 0 {
            width = PageSize.a4.width.points
            height = PageSize.a4.height.points
        }

        let borderElement = sectPr.firstElement(w, "pgBorders")
        let top = try? DocxStyleReading.readBorder(borderElement?.firstElement(w, "top"))
        let left = try? DocxStyleReading.readBorder(borderElement?.firstElement(w, "left"))
        let bottom = try? DocxStyleReading.readBorder(borderElement?.firstElement(w, "bottom"))
        let right = try? DocxStyleReading.readBorder(borderElement?.firstElement(w, "right"))
        let space = borderElement?.firstElement(w, "top")?.attribute(w, "space")
            ?? borderElement?.firstElement(w, "left")?.attribute(w, "space")
        let offset = space.flatMap { Int($0) }.flatMap { try? Length(points: Double($0)) }
        let borders = [top, left, bottom, right].contains { $0 != nil }
            ? PageBorders(top: top, right: right, bottom: bottom, left: left, offset: offset) : nil
        let startType: SectionStartType
        switch sectPr.firstElement(w, "type")?.attribute(w, "val") {
        case "continuous": startType = .continuous
        case "oddPage": startType = .oddPage
        case "evenPage": startType = .evenPage
        default: startType = .nextPage
        }
        let columns = sectPr.firstElement(w, "cols")?.attribute(w, "num").flatMap { Int($0) }

        let titlePage = sectPr.firstElement(w, "titlePg").map(DocxStyleReading.isOn) ?? false
        return SectionProps(
            // Word states the page as it lies; the model turns pageSize for landscape.
            pageSize: try! orient == "landscape"
                ? PageSize(width: Length(points: height), height: Length(points: width))
                : PageSize(width: Length(points: width), height: Length(points: height)),
            margins: margin,
            orientation: orient == "landscape" ? .landscape : .portrait,
            headerReference: bandReference(sectPr, "headerReference", "default"),
            footerReference: bandReference(sectPr, "footerReference", "default"),
            // Word uses the first-page bands only with w:titlePg.
            firstHeaderReference: titlePage ? bandReference(sectPr, "headerReference", "first") : nil,
            firstFooterReference: titlePage ? bandReference(sectPr, "footerReference", "first") : nil,
            evenHeaderReference: bandReference(sectPr, "headerReference", "even"),
            evenFooterReference: bandReference(sectPr, "footerReference", "even"),
            textColumns: columns.flatMap { (2...12).contains($0) ? $0 : nil },
            startType: startType, pageBorders: borders,
            headerDistance: bandDistance(pgMar, "header"), footerDistance: bandDistance(pgMar, "footer"),
            pageNumberStart: pageNumberStartOf(sectPr), pageNumberFormat: pageNumberFormatOf(sectPr))
    }

    /// The first page number of a section (`w:pgNumType w:start`); nil continues the numbering.
    private static func pageNumberStartOf(_ sectPr: XmlElement) -> Int? {
        guard let value = sectPr.firstElement(w, "pgNumType")?.attribute(w, "start"), !value.isEmpty,
              value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        // A 32-bit number, as .NET's int.TryParse reads it: larger ones overflow the page arithmetic.
        return Int32(value).map(Int.init)
    }

    /// How a section shows its page numbers (`w:pgNumType w:fmt`); nil for Arabic numerals or a format the model lacks.
    private static func pageNumberFormatOf(_ sectPr: XmlElement) -> ListNumberFormat? {
        switch sectPr.firstElement(w, "pgNumType")?.attribute(w, "fmt") {
        case "lowerRoman": return .lowerRoman
        case "upperRoman": return .upperRoman
        case "lowerLetter": return .lowerLetter
        case "upperLetter": return .upperLetter
        case "decimalZero": return .decimalZero
        default: return nil
        }
    }

    /// The header or footer distance of `w:pgMar`; nil for a missing value or Word's default 0.5 in.
    private static func bandDistance(_ pgMar: XmlElement?, _ name: String) -> Length? {
        guard let twips = pgMar?.attribute(w, name).flatMap(DocxStyleReading.parseInteger), twips >= 0, twips != 720 else { return nil }
        return try? Length(points: twips / 20.0)
    }

    /// The relationship id of a header/footer reference of the given type.
    private static func bandReference(
        _ sectPr: XmlElement, _ elementName: String, _ type: String
    ) -> String? {
        for reference in sectPr.elements(w, elementName) {
            if (reference.attribute(w, "type") ?? "default") == type {
                return reference.attribute(r, "id")
            }
        }
        return nil
    }

    /// Twips to points; fallback if no valid value is present.
    private static func parseTwips(_ value: String?, fallback: Double) -> Double {
        guard let value, let twips = DocxStyleReading.parseInteger(value) else { return fallback }
        return twips / 20.0
    }

    // MARK: - XML

    /// The colors of the Office theme; the theme part of the file overrides them.
    private static func readThemeColors(_ zip: ZipReader) -> [String: String] {
        var colors = [
            "dk1": "000000", "lt1": "FFFFFF", "dk2": "44546A", "lt2": "E7E6E6",
            "accent1": "4472C4", "accent2": "ED7D31", "accent3": "A5A5A5", "accent4": "FFC000",
            "accent5": "5B9BD5", "accent6": "70AD47", "hlink": "0563C1", "folHlink": "954F72",
        ]
        let drawingMain = DocxConstants.drawingMainNamespace
        guard let theme = try? readXml(zip, "word/theme/theme1.xml"),
              let scheme = theme.descendants().first(where: { $0.name == name(drawingMain, "clrScheme") })
        else { return colors }
        for entry in scheme.elements {
            let rgb = entry.firstElement(drawingMain, "srgbClr")?.attribute("", "val")
                ?? entry.firstElement(drawingMain, "sysClr")?.attribute("", "lastClr")
            if let rgb, rgb.count == 6, rgb.allSatisfy(\.isHexDigit) { colors[entry.name.localName] = rgb.uppercased() }
        }
        return colors
    }

    private static func readXml(_ zip: ZipReader, _ part: String) throws -> XmlElement? {
        guard let entry = zip.allEntries.first(where: { $0.name == part }) else {
            return nil
        }
        let bytes = try ReaderGuard.readBoundedBytes(
            zip, entry, limit: ReaderGuard.maxDecodedBytes)
        return try XmlPullParser.parse(bytes)
    }

    private struct SectionProps {
        let pageSize: PageSize
        let margins: PageMargins
        let orientation: PageOrientation
        var headerReference: String?
        var footerReference: String?
        let firstHeaderReference: String?
        let firstFooterReference: String?
        var evenHeaderReference: String?
        var evenFooterReference: String?
        let textColumns: Int?
        let startType: SectionStartType
        let pageBorders: PageBorders?
        var headerDistance: Length?
        var footerDistance: Length?
        var pageNumberStart: Int?
        var pageNumberFormat: ListNumberFormat?
    }
}

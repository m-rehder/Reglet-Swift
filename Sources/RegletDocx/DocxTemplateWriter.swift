import RegletCore
import RegletXml

/// Writes a `PortableDocument` based on a DOCX template: the package of the
/// template is adopted, the `{{Name}}` placeholders in `word/document.xml` are
/// bound, and for inserted images/lists media, relationships and numbering are
/// added. Styles, headers/footers and other parts remain unchanged.
enum DocxTemplateWriter {
    private static let w = DocxConstants.wordprocessingML
    private static let wp = DocxConstants.drawingWordprocessingNamespace
    private static let contentTypesNamespace =
        "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relationshipsNamespace =
        "http://schemas.openxmlformats.org/package/2006/relationships"

    private static let contentTypesPart = "[Content_Types].xml"
    private static let documentRelsPart = "word/_rels/document.xml.rels"

    private static let fragmentNamespaces: [(prefix: String, uri: String)] = [
        ("w", DocxConstants.wordprocessingML),
        ("r", DocxConstants.relationships),
        ("wp", DocxConstants.drawingWordprocessingNamespace),
        ("a", DocxConstants.drawingMainNamespace),
        ("pic", DocxConstants.drawingPictureNamespace),
    ]

    /// Builds the bound template package.
    /// - Throws: `RegletError.validation` if the template is not a valid
    ///   OPC package or contains invalid XML.
    static func build(
        _ document: PortableDocument,
        _ template: DocumentTemplate,
        _ options: DocxWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        do {
            return try DocxStyleNames.with(document) {
                try buildCore(document, template, options, handler, isCancelled: isCancelled)
            }
        } catch let error as RegletError {
            throw error
        } catch let error as XmlError {
            throw RegletError.validation(
                "The DOCX template contains invalid XML. (\(error.message))")
        } catch {
            throw RegletError.validation("The DOCX template is not a valid OPC package.")
        }
    }

    private static func buildCore(
        _ document: PortableDocument,
        _ template: DocumentTemplate,
        _ options: DocxWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        try DocumentLimits.enforce(document, limits: options.limits)
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }
        try template.validateTypes()

        let source = try ZipReader(template.rawData)
        guard let documentBytes = try readPart(source, DocxConstants.documentPart) else {
            throw RegletError.validation("The DOCX template contains no word/document.xml.")
        }
        let documentXml = TemplateXmlElement.from(try TemplatePackage.loadXml(documentBytes))

        let bodyBlocks = document.sections.flatMap { $0.blocks }
        var bindings = template.placeholders
        var bodySections: [[TemplateXmlElement]]?
        var perSection = false
        if let bodyName = template.bodyPlaceholder {
            if document.sections.count > 1 {
                let sections = splitBodySections(try body(documentXml))
                bodySections = sections
                perSection = sections.count == document.sections.count
                    && sections.allSatisfy { containsPlaceholder($0, bodyName) }
            }

            if perSection {
                // The body placeholder occurs once per template section; each occurrence receives
                // the blocks of the model section at the same position (S02/S03).
                bindings[bodyName] = nil
            } else {
                bindings[bodyName] = TemplateContent.fromBlocks(bodyBlocks)
                if document.sections.count > 1 {
                    try handler.report("DOCX: multiple sections in the template are merged into one area.")
                }
            }
        }

        // Which blocks are actually produced? (images, lists)
        var insertedBlocks: [Block] = []
        for name in bindings.keys.sorted() { insertedBlocks.append(contentsOf: bindings[name]!.blocks) }
        if template.bodyPlaceholder == nil || perSection { insertedBlocks.append(contentsOf: bodyBlocks) }

        let contentTypes = try loadOrCreate(
            source, contentTypesPart, XmlName(namespace: contentTypesNamespace, localName: "Types"))
        let documentRels = try loadOrCreate(
            source, documentRelsPart,
            XmlName(namespace: relationshipsNamespace, localName: "Relationships"))

        // The header and footer parts that sections reference.
        let bandIds = Set(documentXml.descendants().filter {
            $0.name.namespace == w && ($0.name.localName == "headerReference" || $0.name.localName == "footerReference")
        }.compactMap { $0.attribute(DocxConstants.relationships, "id") })
        var bands: [String: TemplateXmlElement] = [:]
        var bandOrder: [String] = []
        for relationship in documentRels.elements(relationshipsNamespace, "Relationship") {
            let type = relationship.attribute("", "Type")
            guard let id = relationship.attribute("", "Id"), bandIds.contains(id),
                  type == DocxConstants.headerRelationship || type == DocxConstants.footerRelationship else { continue }
            guard relationship.attribute("", "TargetMode") != "External",
                  let relationshipTarget = relationship.attribute("", "Target"),
                  let part = resolveDocumentPart(relationshipTarget) else {
                throw RegletError.validation("DOCX: invalid header or footer relationship.")
            }
            if bands[part] == nil {
                guard let bytes = try readPart(source, part) else {
                    throw RegletError.validation("DOCX: header or footer part '\(part)' is missing.")
                }
                bands[part] = TemplateXmlElement.from(try TemplatePackage.loadXml(bytes))
                bandOrder.append(part)
            }
        }

        var nextRelationshipId = maxRelationshipId(documentRels) + 1
        var usedMediaNames = Set(source.allEntries.map { $0.name })
        var (media, imageRelationships) = try registerImages(
            source, documentRels, contentTypes, insertedBlocks, options,
            &nextRelationshipId, &usedMediaNames)
        var hyperlinkTargets = DocxContentWriter.enumerateHyperlinks(insertedBlocks)
        for name in bindings.keys.sorted() {
            hyperlinkTargets.append(contentsOf: DocxContentWriter.hyperlinkTargets(bindings[name]!.inlines))
        }
        let hyperlinkRelationships = registerHyperlinks(documentRels, hyperlinkTargets, &nextRelationshipId)

        let numbering: TemplateXmlElement?
        if let numberingBytes = try readPart(source, DocxConstants.numberingPart) {
            numbering = TemplateXmlElement.from(try TemplatePackage.loadXml(numberingBytes))
        } else {
            numbering = nil
        }
        let (firstNumId, maxAbstractNumId) = numberingIds(numbering)
        let hasLists = insertedBlocks.contains(where: anyList)

        func optionalPart(_ name: String) throws -> TemplateXmlElement? {
            try readPart(source, name).map { TemplateXmlElement.from(try TemplatePackage.loadXml($0)) }
        }
        let footnotes = try optionalPart(DocxConstants.footnotesPart)
        let endnotes = try optionalPart(DocxConstants.endnotesPart)
        let comments = try optionalPart("word/comments.xml")
        let safeFootnotes = safeNoteIds(footnotes, "footnote")
        let safeEndnotes = safeNoteIds(endnotes, "endnote")
        let safeComments = safeCommentIds(comments)

        let idParts = bandOrder.map { bands[$0]! } + [documentXml]
        func nextId(_ max: Int, _ what: String) throws -> Int {
            guard max < Int(Int32.max) else {
                throw RegletError.validation("DOCX: the source \(what) space is exhausted.")
            }
            return max + 1
        }
        let sourceBookmarkMax = DocxPreservation.readSourceMaxBookmarkId(template.rawData)
        let context = DocxWriteContext(
            imageRelationships: imageRelationships,
            xmlBehavior: options.invalidXmlCharacters,
            handler: handler,
            firstNumId: firstNumId,
            firstDrawingId: try nextId(idParts.map(maxDrawingId).max() ?? 0, "drawing ID"),
            firstBookmarkId: try nextId(max(idParts.map(maxBookmarkId).max() ?? 0, sourceBookmarkMax), "bookmark ID"),
            hyperlinkRelationships: hyperlinkRelationships,
            firstSdtId: try nextId(idParts.map(maxSdtId).max() ?? 0, "content control ID"),
            firstRevisionId: try nextId(idParts.map(maxRevisionId).max() ?? 0, "tracked change ID"),
            firstFootnoteId: try nextId(maxNoteId(footnotes, "footnote"), "footnote ID"),
            firstEndnoteId: try nextId(maxNoteId(endnotes, "endnote"), "endnote ID"),
            firstCommentId: try nextId(maxCommentId(comments), "comment ID"))
        context.styles = document.styles
        context.sourceStyles = document.sourceStyles ?? []
        context.characterStyles = document.characterStyles
        context.numbering = NumberingLookup(document.numbering)
        for bookmark in documentXml.descendants() where bookmark.name.namespace == w && bookmark.name.localName == "bookmarkStart" {
            if let name = bookmark.attribute(w, "name") { context.preserveBookmarkName(name) }
        }
        let bookmarks = BookmarkScan.collect(document)
        context.bookmarkRanges = bookmarks.rangeNames
        context.fields = FieldContext.fromMetadata(document.metadata)
        context.fields?.bookmarks = bookmarks.texts

        let binder = DocxTemplateBinder(
            context, contentWidthTwips(documentXml), handler,
            template.conditions, template.repeats,
            regions: template.regionData(), limits: options.limits,
            safeFootnoteIds: safeFootnotes, safeEndnoteIds: safeEndnotes, safeCommentIds: safeComments,
            language: document.metadata.language ?? templateLanguage(source))
        var found = Set<String>()
        if perSection, let sectionPlaceholder = template.bodyPlaceholder, let bodySections {
            // Bind each section in a temporary container: the binder treats a container's descendants
            // as its content, so a section's paragraphs are bound even when they are the direct
            // children of the section. The elements move back into the body afterwards.
            var wrappers: [TemplateXmlElement] = []
            for index in bodySections.indices {
                let wrapper = TemplateXmlElement(name: XmlName(namespace: w, localName: "body", prefix: "w"))
                for element in bodySections[index] { wrapper.appendChild(element) }
                var sectionBindings = bindings
                sectionBindings[sectionPlaceholder] = TemplateContent.fromBlocks(document.sections[index].blocks)
                found.formUnion(try binder.bind(body: wrapper, sectionBindings))
                wrappers.append(wrapper)
            }
            let documentBody = try body(documentXml)
            documentBody.replaceAllChildren([])
            for wrapper in wrappers {
                for node in wrapper.children { documentBody.appendChild(node) }
            }
        } else {
            found.formUnion(try binder.bind(documentXml, bindings))
        }

        if let placeholder = template.bodyPlaceholder, !found.contains(placeholder) {
            try handler.report(
                "DOCX: body placeholder '{{\(placeholder)}}' was not found in the template; the content is appended.")
            try binder.append(documentXml, bodyBlocks)
        } else if template.bodyPlaceholder == nil, !bodyBlocks.isEmpty {
            try binder.append(documentXml, bodyBlocks)
        }

        // Headers and footers: only the parts that hold a placeholder or a merge field are rewritten.
        let bandBindings = template.placeholders
        var bandRelationships: [String: TemplateXmlElement] = [:]
        for part in bandOrder {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            let band = bands[part]!
            let bandText = band.descendants(w, "t").map(\.value).joined()
            let instruction = band.descendants(w, "instrText").map(\.value).joined()
            let hasMergeField = band.descendants(w, "fldSimple").contains {
                $0.attribute(w, "instr")?.range(of: "MERGEFIELD", options: .caseInsensitive) != nil
            } || instruction.range(of: "MERGEFIELD", options: .caseInsensitive) != nil
            if !bandText.contains("{{") && !hasMergeField {
                bands[part] = nil
                continue
            }
            let slash = part.lastIndex(of: "/")
            let relsPart = (slash.map { String(part[...$0]) } ?? "") + "_rels/"
                + (slash.map { String(part[part.index(after: $0)...]) } ?? part) + ".rels"
            let rels = try loadOrCreate(
                source, relsPart, XmlName(namespace: relationshipsNamespace, localName: "Relationships"))
            var nextId = maxRelationshipId(rels) + 1
            let bandContents = bandBindings.keys.sorted().filter { name in
                (try? DocumentTemplate.marker(name)).map(bandText.contains) ?? false
            }.map { bandBindings[$0]! }
            let bandBlocks = bandContents.flatMap { $0.blocks }
            let (bandMedia, bandImages) = try registerImages(
                source, rels, contentTypes, bandBlocks, options, &nextId, &usedMediaNames)
            media.append(contentsOf: bandMedia)
            var bandTargets: [String] = []
            for content in bandContents {
                bandTargets.append(contentsOf: DocxContentWriter.enumerateHyperlinks(content.blocks))
                bandTargets.append(contentsOf: DocxContentWriter.hyperlinkTargets(content.inlines))
            }
            let bandHyperlinks = registerHyperlinks(rels, bandTargets, &nextId)
            let imageIds = Set(bandImages.values)
            for relationship in rels.elements(relationshipsNamespace, "Relationship")
            where imageIds.contains(relationship.attribute("", "Id") ?? "") {
                let target = relationship.attribute("", "Target") ?? ""
                relationship.setAttribute("", "Target", relativePart("word/" + target, from: part))
            }
            context.imageRelationships = bandImages
            context.hyperlinkRelationships = bandHyperlinks
            context.bandName = band.name.localName == "hdr" ? "header" : "footer"
            found.formUnion(try binder.bind(body: band, bandBindings))
            if !rels.children.isEmpty { bandRelationships[relsPart] = rels }
        }

        try reportMissingBindings(template, found, handler)

        // The notes and comments that repeated regions duplicated.
        var noteBookmarkNames = Set<String>()
        let noteParts = ([documentXml, footnotes, endnotes] + bandOrder.compactMap { bands[$0] }).compactMap { $0 }
        for part in noteParts {
            for bookmark in part.descendants(w, "bookmarkStart") {
                if let name = bookmark.attribute(w, "name") { noteBookmarkNames.insert(name) }
            }
        }
        let noteContext = NoteCloneContext(footnotes, endnotes, comments, noteBookmarkNames, handler)
        noteContext.nextFootnoteId = maxNoteId(footnotes, "footnote") + 1 + binder.noteClones.filter { !$0.endnote }.count
        noteContext.nextEndnoteId = maxNoteId(endnotes, "endnote") + 1 + binder.noteClones.filter { $0.endnote }.count
        noteContext.nextCommentId = maxCommentId(comments) + 1 + binder.commentClones.count
        noteContext.nextBookmarkId = (noteParts.map(maxBookmarkId).max() ?? 0) + 1
        for clone in binder.commentClones {
            _ = applyCommentClone(noteContext, clone.sourceId, clone.newId)
        }
        let footnotesChanged = applyNoteClones(noteContext, false, binder.noteClones.filter { !$0.endnote })
        let endnotesChanged = applyNoteClones(noteContext, true, binder.noteClones.filter { $0.endnote })

        let numberingPart = try updateNumbering(
            numbering, contentTypes, documentRels, hasLists, context.usedNumbering,
            firstNumId, maxAbstractNumId, &nextRelationshipId)

        let stylesPart = try addMissingStyles(source, document, insertedBlocks, options.invalidXmlCharacters)

        return try writePackage(
            source, documentXml, numberingPart, stylesPart, contentTypes, documentRels, media,
            bands: bands, bandRelationships: bandRelationships,
            notes: (footnotesChanged ? footnotes : nil, endnotesChanged ? endnotes : nil,
                    noteContext.commentsChanged ? comments : nil),
            handler: handler)
    }

    // MARK: - Body sections

    private static func body(_ document: TemplateXmlElement) throws -> TemplateXmlElement {
        guard let body = document.element(w, "body") else {
            throw RegletError.validation("The DOCX template contains no w:body.")
        }
        return body
    }

    /// Splits the body at the paragraphs that carry a section break.
    private static func splitBodySections(_ body: TemplateXmlElement) -> [[TemplateXmlElement]] {
        var sections: [[TemplateXmlElement]] = []
        var current: [TemplateXmlElement] = []
        for case let child as TemplateXmlElement in body.children {
            if child.name.namespace == w && child.name.localName == "sectPr" {
                if !current.isEmpty {
                    current.append(child)
                } else if !sections.isEmpty {
                    sections[sections.count - 1].append(child)
                }
                continue
            }
            current.append(child)
            if child.name.namespace == w, child.name.localName == "p",
               child.element(w, "pPr")?.element(w, "sectPr") != nil {
                sections.append(current)
                current = []
            }
        }
        if !current.isEmpty { sections.append(current) }
        return sections
    }

    /// Whether a section contains the marker of a placeholder in its text.
    private static func containsPlaceholder(_ section: [TemplateXmlElement], _ name: String) -> Bool {
        guard let marker = try? DocumentTemplate.marker(name) else { return false }
        return section.flatMap { $0.descendants(w, "t") }.map(\.value).joined().contains(marker)
    }

    /// Reports bindings whose placeholder never occurred in the body or a band. Without this the
    /// caller's content would be dropped silently.
    private static func reportMissingBindings(
        _ template: DocumentTemplate, _ found: Set<String>, _ handler: UnsupportedFeatureHandler
    ) throws {
        for name in template.placeholders.keys.sorted() where !found.contains(name) && name != template.bodyPlaceholder {
            try handler.report("DOCX: the bound placeholder '{{\(name)}}' is not present in the template; its content is not written.")
        }
    }

    // MARK: - Parts and relationships

    /// The part name a relationship of `word/document.xml` points at; nil if the target leaves the package.
    private static func resolveDocumentPart(_ target: String) -> String? {
        if target.contains("?") || target.contains("#") || target.contains("://") || target.hasPrefix("//")
            || target.contains("\\") { return nil }
        var components = target.hasPrefix("/") ? [] : ["word"]
        for piece in target.split(separator: "/", omittingEmptySubsequences: true) {
            if piece == "." { continue }
            if piece == ".." {
                guard !components.isEmpty else { return nil }
                components.removeLast()
            } else {
                components.append(String(piece))
            }
        }
        guard !components.isEmpty, let decoded = components.joined(separator: "/").removingPercentEncoding else { return nil }
        return decoded
    }

    /// `path` relative to the folder of `part`.
    private static func relativePart(_ path: String, from part: String) -> String {
        var from = part.split(separator: "/").dropLast().map(String.init)
        var to = path.split(separator: "/").map(String.init)
        while let a = from.first, let b = to.first, a == b, to.count > 1 {
            from.removeFirst()
            to.removeFirst()
        }
        return (Array(repeating: "..", count: from.count) + to).joined(separator: "/")
    }

    /// Registers the external hyperlinks of inserted content as relationships of the part (body or
    /// band). A `#bookmark` target needs no relationship.
    private static func registerHyperlinks(
        _ relationships: TemplateXmlElement, _ targets: [String], _ nextRelationshipId: inout Int
    ) -> [String: String] {
        var result: [String: String] = [:]
        for target in targets where !target.hasPrefix("#") && result[target] == nil {
            let relationshipId = "rId\(nextRelationshipId)"
            nextRelationshipId += 1
            let relationship = TemplateXmlElement(
                name: XmlName(namespace: relationshipsNamespace, localName: "Relationship"))
            relationship.setAttribute("", "Id", relationshipId)
            relationship.setAttribute("", "Type", DocxConstants.hyperlinkRelationship)
            relationship.setAttribute("", "Target", target)
            relationship.setAttribute("", "TargetMode", "External")
            relationships.appendChild(relationship)
            result[target] = relationshipId
        }
        return result
    }

    private static func templateLanguage(_ source: ZipReader) -> String? {
        guard let bytes = try? readPart(source, DocxConstants.stylesPart),
              let styles = try? TemplatePackage.loadXml(bytes) else { return nil }
        return TemplateXmlElement.from(styles).descendants(w, "lang").first?.attribute(w, "val")
    }

    // MARK: - Ids

    private static func maxId(_ values: [String?]) -> Int { values.compactMap(parseInteger).max() ?? 0 }

    private static func maxBookmarkId(_ document: TemplateXmlElement) -> Int {
        maxId(document.descendants().filter {
            $0.name.namespace == w && ($0.name.localName == "bookmarkStart" || $0.name.localName == "bookmarkEnd")
        }.map { $0.attribute(w, "id") })
    }

    private static func maxSdtId(_ document: TemplateXmlElement) -> Int {
        maxId(document.descendants(w, "sdtPr").map { $0.element(w, "id")?.attribute(w, "val") })
    }

    private static func maxRevisionId(_ document: TemplateXmlElement) -> Int {
        maxId(document.descendants().filter {
            $0.name.namespace == w
                && (["ins", "del", "moveFrom", "moveTo"].contains($0.name.localName) || $0.name.localName.hasSuffix("Change"))
        }.map { $0.attribute(w, "id") })
    }

    private static func maxNoteId(_ notes: TemplateXmlElement?, _ localName: String) -> Int {
        maxId((notes?.descendants(w, localName) ?? []).map { $0.attribute(w, "id") })
    }

    private static func maxCommentId(_ comments: TemplateXmlElement?) -> Int {
        maxId((comments?.descendants(w, "comment") ?? []).map { $0.attribute(w, "id") })
    }

    private static func safeCommentIds(_ comments: TemplateXmlElement?) -> Set<Int> {
        Set((comments?.descendants(w, "comment") ?? []).compactMap { parseInteger($0.attribute(w, "id")) })
    }

    private static let unsafeNoteNames: Set<String> = ["sectPr", "sdt", "ins", "del", "moveFrom", "moveTo"]

    private static func isSafeNote(_ note: TemplateXmlElement) -> Bool {
        !note.descendants().contains { $0.name.namespace == w && unsafeNoteNames.contains($0.name.localName) }
    }

    private static func safeNoteIds(_ notes: TemplateXmlElement?, _ localName: String) -> Set<Int> {
        var result = Set<Int>()
        for note in notes?.descendants(w, localName) ?? [] {
            if let id = parseInteger(note.attribute(w, "id")), isSafeNote(note) { result.insert(id) }
        }
        return result
    }

    // MARK: - Cloned notes and comments

    private final class NoteCloneContext {
        let footnotes: TemplateXmlElement?
        let endnotes: TemplateXmlElement?
        let comments: TemplateXmlElement?
        var bookmarkNames: Set<String>
        let handler: UnsupportedFeatureHandler
        var nextFootnoteId = 0
        var nextEndnoteId = 0
        var nextCommentId = 0
        var nextBookmarkId = 0
        var commentsChanged = false
        var path = Set<String>()

        init(
            _ footnotes: TemplateXmlElement?, _ endnotes: TemplateXmlElement?, _ comments: TemplateXmlElement?,
            _ bookmarkNames: Set<String>, _ handler: UnsupportedFeatureHandler
        ) {
            self.footnotes = footnotes
            self.endnotes = endnotes
            self.comments = comments
            self.bookmarkNames = bookmarkNames
            self.handler = handler
        }
    }

    private static func findNote(_ notes: TemplateXmlElement?, _ localName: String, _ id: Int) -> TemplateXmlElement? {
        notes?.descendants(w, localName).first { parseInteger($0.attribute(w, "id")) == id }
    }

    private static func findComment(_ comments: TemplateXmlElement?, _ id: Int) -> TemplateXmlElement? {
        comments?.descendants(w, "comment").first { parseInteger($0.attribute(w, "id")) == id }
    }

    private static func applyNoteClones(
        _ context: NoteCloneContext, _ endnote: Bool, _ clones: [(endnote: Bool, sourceId: Int, newId: Int)]
    ) -> Bool {
        let notes = endnote ? context.endnotes : context.footnotes
        let localName = endnote ? "endnote" : "footnote"
        guard notes != nil else { return false }
        var changed = false
        for clone in clones {
            guard let source = findNote(notes, localName, clone.sourceId) else {
                try? context.handler.report("DOCX: the \(localName) '\(clone.sourceId)' to clone is missing from the template.")
                continue
            }
            if !isSafeNote(source) {
                try? context.handler.report("DOCX: the \(localName) '\(clone.sourceId)' contains content that cannot be duplicated; it remains shared.")
                continue
            }
            duplicateNote(context, source, localName, clone.sourceId, clone.newId, 0)
            changed = true
        }
        return changed
    }

    private static func duplicateNote(
        _ context: NoteCloneContext, _ source: TemplateXmlElement, _ localName: String,
        _ sourceId: Int, _ newId: Int, _ depth: Int
    ) {
        if depth > 8 {
            try? context.handler.report("DOCX: the nested notes below '\(localName)' \(sourceId) are too deep to duplicate.")
            return
        }
        guard let notes = localName == "endnote" ? context.endnotes : context.footnotes else { return }

        let key = "\(localName):\(sourceId)"
        if !context.path.insert(key).inserted {
            try? context.handler.report("DOCX: the \(localName) '\(sourceId)' references itself; it is not duplicated.")
            return
        }
        defer { context.path.remove(key) }

        let clone = source.clone()
        clone.setAttribute(w, "id", String(newId))
        renameNoteBookmarks(clone, context)

        var commentIds: [Int: Int] = [:]
        for node in clone.descendants() where node.name.namespace == w
            && ["commentReference", "commentRangeStart", "commentRangeEnd"].contains(node.name.localName) {
            guard let sourceCommentId = parseInteger(node.attribute(w, "id")) else { continue }
            var newCommentId = commentIds[sourceCommentId]
            if newCommentId == nil {
                if findComment(context.comments, sourceCommentId) == nil {
                    try? context.handler.report("DOCX: the comment '\(sourceCommentId)' in a copied note is missing from the template.")
                    continue
                }
                newCommentId = context.nextCommentId
                context.nextCommentId += 1
                _ = applyCommentClone(context, sourceCommentId, newCommentId!)
                commentIds[sourceCommentId] = newCommentId
            }
            node.setAttribute(w, "id", String(newCommentId!))
        }

        for reference in clone.descendants() where reference.name.namespace == w
            && (reference.name.localName == "footnoteReference" || reference.name.localName == "endnoteReference") {
            let nestedEndnote = reference.name.localName == "endnoteReference"
            let nestedLocal = nestedEndnote ? "endnote" : "footnote"
            let nestedNotes = nestedEndnote ? context.endnotes : context.footnotes
            guard let nestedNotes, let nestedSourceId = parseInteger(reference.attribute(w, "id")) else { continue }
            guard let nestedSource = findNote(nestedNotes, nestedLocal, nestedSourceId) else {
                try? context.handler.report("DOCX: the nested \(nestedLocal) '\(nestedSourceId)' is missing from the template.")
                continue
            }
            if !isSafeNote(nestedSource) {
                try? context.handler.report("DOCX: the nested \(nestedLocal) '\(nestedSourceId)' contains content that cannot be duplicated; it remains shared.")
                continue
            }
            let nestedNewId: Int
            if nestedEndnote {
                nestedNewId = context.nextEndnoteId
                context.nextEndnoteId += 1
            } else {
                nestedNewId = context.nextFootnoteId
                context.nextFootnoteId += 1
            }
            reference.setAttribute(w, "id", String(nestedNewId))
            duplicateNote(context, nestedSource, nestedLocal, nestedSourceId, nestedNewId, depth + 1)
        }
        notes.appendChild(clone)
    }

    private static func applyCommentClone(_ context: NoteCloneContext, _ sourceId: Int, _ newId: Int) -> Bool {
        guard let comments = context.comments, let source = findComment(comments, sourceId) else {
            try? context.handler.report("DOCX: the comment '\(sourceId)' to clone is missing from the template.")
            return false
        }
        let clone = source.clone()
        clone.setAttribute(w, "id", String(newId))
        let word2010 = "http://schemas.microsoft.com/office/word/2010/wordml"
        let word2012 = "http://schemas.microsoft.com/office/word/2012/wordml"
        for paragraph in clone.descendants(w, "p") {
            paragraph.removeAttribute(word2010, "paraId")
            paragraph.removeAttribute(word2010, "textId")
            paragraph.removeAttribute(word2012, "paraId")
        }
        renameNoteBookmarks(clone, context)
        comments.appendChild(clone)
        context.commentsChanged = true
        return true
    }

    private static func renameNoteBookmarks(_ clone: TemplateXmlElement, _ context: NoteCloneContext) {
        for start in clone.descendants(w, "bookmarkStart") {
            guard let oldId = start.attribute(w, "id"), let oldName = start.attribute(w, "name"), !oldName.isEmpty else { continue }
            var newName = oldName
            var suffix = 2
            while !context.bookmarkNames.insert(newName).inserted {
                newName = oldName + "_" + String(suffix)
                suffix += 1
            }
            let newId = String(context.nextBookmarkId)
            context.nextBookmarkId += 1
            start.setAttribute(w, "id", newId)
            start.setAttribute(w, "name", newName)
            for end in clone.descendants(w, "bookmarkEnd") where end.attribute(w, "id") == oldId {
                end.setAttribute(w, "id", newId)
            }
            for link in clone.descendants(w, "hyperlink") where link.attribute(w, "anchor") == oldName {
                link.setAttribute(w, "anchor", newName)
            }
        }
    }

    /// Adds missing character and table styles; existing template styles take precedence.
    private static func addMissingStyles(
        _ source: ZipReader, _ document: PortableDocument, _ insertedBlocks: [Block],
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws -> TemplateXmlElement? {
        guard let bytes = try readPart(source, DocxConstants.stylesPart) else { return nil }
        let w = DocxConstants.wordprocessingML
        let styles = TemplateXmlElement.from(try TemplatePackage.loadXml(bytes))
        let existing = Set(styles.elements(w, "style").compactMap { $0.attribute(w, "styleId") })
        let tableStyles = TableScan.enumerate(insertedBlocks).compactMap { $0.style?.name }
        let missing = Set(document.characterStyles.map(\.name) + tableStyles).subtracting(existing)
        guard !missing.isEmpty else { return nil }

        let styleDocument = try document.with(sections: [Section(blocks: insertedBlocks)])
        for style in try DocxPreservation.renderStyles(styleDocument, xmlBehavior).elements(w, "style")
        where ["character", "table"].contains(style.attribute(w, "type") ?? "")
            && missing.contains(style.attribute(w, "styleId") ?? "") {
            styles.appendChild(TemplateXmlElement.from(style))
        }
        return styles
    }

    // MARK: - Images

    /// Registers inserted images as media parts and relationships.
    private static func registerImages(
        _ source: ZipReader,
        _ documentRels: TemplateXmlElement,
        _ contentTypes: TemplateXmlElement,
        _ blocks: [Block],
        _ options: DocxWriteOptions,
        _ nextRelationshipId: inout Int,
        _ usedMediaNames: inout Set<String>
    ) throws -> ([(partName: String, data: [UInt8])], [ObjectIdentifier: String]) {
        var result: [(String, [UInt8])] = []
        var map: [ObjectIdentifier: String] = [:]

        for image in DocxContentWriter.enumerateImages(blocks) {
            let key = ObjectIdentifier(image)
            if map[key] != nil { continue }
            try ImageGuard.check(image, limits: options.limits)

            let (fileExtension, contentType): (String, String)
            switch image.mediaType {
            case .svg: (fileExtension, contentType) = ("svg", DocxConstants.svgContentType)
            case .png: (fileExtension, contentType) = ("png", DocxConstants.pngContentType)
            case .jpeg: (fileExtension, contentType) = ("jpeg", DocxConstants.jpegContentType)
            }
            let partName = nextMediaName(&usedMediaNames, fileExtension)

            ensureContentTypeDefault(contentTypes, fileExtension, contentType)

            let relationshipId = "rId\(nextRelationshipId)"
            nextRelationshipId += 1
            let relationship = TemplateXmlElement(
                name: XmlName(namespace: relationshipsNamespace, localName: "Relationship"))
            relationship.setAttribute("", "Id", relationshipId)
            relationship.setAttribute("", "Type", DocxConstants.imageRelationship)
            relationship.setAttribute(
                "", "Target", String(partName.dropFirst("word/".count)))
            documentRels.appendChild(relationship)

            map[key] = relationshipId
            result.append((partName, image.data))
        }
        return (result, map)
    }

    private static func nextMediaName(_ used: inout Set<String>, _ fileExtension: String) -> String {
        var index = 1
        while true {
            let name = "word/media/image\(index).\(fileExtension)"
            if used.insert(name).inserted { return name }
            index += 1
        }
    }

    // MARK: - Numbering

    /// Adds the numbering definitions if needed; returns the numbering document
    /// (nil when no lists occur).
    private static func updateNumbering(
        _ numbering: TemplateXmlElement?,
        _ contentTypes: TemplateXmlElement,
        _ documentRels: TemplateXmlElement,
        _ hasLists: Bool,
        _ definitions: DocxNumberingWriter.Used,
        _ firstNumId: Int,
        _ maxAbstractNumId: Int,
        _ nextRelationshipId: inout Int
    ) throws -> TemplateXmlElement? {
        guard hasLists else { return numbering }

        let effective: TemplateXmlElement
        if let existing = numbering {
            effective = existing
        } else {
            effective = TemplateXmlElement(name: XmlName(namespace: w, localName: "numbering", prefix: "w"))
            ensureContentTypeOverride(
                contentTypes, "/word/numbering.xml", DocxConstants.numberingContentType)
            let relationshipId = "rId\(nextRelationshipId)"
            nextRelationshipId += 1
            let relationship = TemplateXmlElement(
                name: XmlName(namespace: relationshipsNamespace, localName: "Relationship"))
            relationship.setAttribute("", "Id", relationshipId)
            relationship.setAttribute("", "Type", DocxConstants.numberingRelationship)
            relationship.setAttribute("", "Target", "numbering.xml")
            documentRels.appendChild(relationship)
        }

        try appendNumberingDefinitions(
            effective, firstAbstractNumId: maxAbstractNumId + 1,
            firstNumId: firstNumId, definitions: definitions)
        return effective
    }

    /// Adds one definition per used numbering definition. The `w:abstractNum` elements stand
    /// before all `w:num` elements (ECMA-376).
    private static func appendNumberingDefinitions(
        _ numbering: TemplateXmlElement,
        firstAbstractNumId: Int,
        firstNumId: Int,
        definitions: DocxNumberingWriter.Used
    ) throws {
        var abstractElements: [TemplateXmlElement] = []
        var numElements: [TemplateXmlElement] = []
        for (index, entry) in definitions.enumerated() {
            let abstractId = firstAbstractNumId + index
            abstractElements.append(try fragmentElement { writer in
                DocxNumberingWriter.writeAbstractNum(writer, abstractId, entry.definition)
            })
            numElements.append(try fragmentElement { writer in
                DocxNumberingWriter.writeNum(writer, entry.numId, abstractId)
            })
        }

        if let firstNum = numbering.elements(w, "num").first {
            for element in abstractElements {
                firstNum.addBeforeSelf(element)
            }
        } else {
            for element in abstractElements { numbering.appendChild(element) }
        }
        for element in numElements { numbering.appendChild(element) }
    }

    private static func numberingIds(_ numbering: TemplateXmlElement?) -> (Int, Int) {
        guard let numbering else { return (1, -1) }
        let maxNumId = numbering.descendants(w, "num")
            .compactMap { parseInteger($0.attribute(w, "numId")) }.max() ?? 0
        let maxAbstractId = numbering.descendants(w, "abstractNum")
            .compactMap { parseInteger($0.attribute(w, "abstractNumId")) }.max() ?? -1
        return (maxNumId + 1, maxAbstractId)
    }

    // MARK: - Content width and drawing ids

    private static func contentWidthTwips(_ document: TemplateXmlElement) -> Int64 {
        let section = document.descendants(w, "sectPr").last
        let pageSize = section?.element(w, "pgSz")
        let margins = section?.element(w, "pgMar")
        let width = parseInteger(pageSize?.attribute(w, "w")) ?? 11906
        let left = parseInteger(margins?.attribute(w, "left")) ?? 1440
        let right = parseInteger(margins?.attribute(w, "right")) ?? 1440
        return Int64(max(1, width - left - right))
    }

    private static func maxDrawingId(_ document: TemplateXmlElement) -> Int {
        document.descendants()
            .filter { ($0.name.namespace == wp && $0.name.localName == "docPr") || $0.name.localName == "cNvPr" }
            .compactMap { parseInteger($0.attribute("", "id")) }.max() ?? 0
    }

    private static func maxRelationshipId(_ documentRels: TemplateXmlElement) -> Int {
        documentRels.elements(relationshipsNamespace, "Relationship")
            .compactMap { $0.attribute("", "Id") }
            .filter { $0.hasPrefix("rId") }
            .compactMap { Int($0.dropFirst(3)) }
            .max() ?? 0
    }

    // MARK: - Content types

    private static func ensureContentTypeDefault(
        _ contentTypes: TemplateXmlElement, _ fileExtension: String, _ contentType: String
    ) {
        let exists = contentTypes.elements(contentTypesNamespace, "Default").contains {
            $0.attribute("", "Extension")?.lowercased() == fileExtension.lowercased()
        }
        guard !exists else { return }
        let element = TemplateXmlElement(
            name: XmlName(namespace: contentTypesNamespace, localName: "Default"))
        element.setAttribute("", "Extension", fileExtension)
        element.setAttribute("", "ContentType", contentType)
        contentTypes.appendChild(element)
    }

    private static func ensureContentTypeOverride(
        _ contentTypes: TemplateXmlElement, _ partName: String, _ contentType: String
    ) {
        let exists = contentTypes.elements(contentTypesNamespace, "Override").contains {
            $0.attribute("", "PartName") == partName
        }
        guard !exists else { return }
        let element = TemplateXmlElement(
            name: XmlName(namespace: contentTypesNamespace, localName: "Override"))
        element.setAttribute("", "PartName", partName)
        element.setAttribute("", "ContentType", contentType)
        contentTypes.appendChild(element)
    }

    // MARK: - Package assembly

    private static func writePackage(
        _ source: ZipReader,
        _ documentXml: TemplateXmlElement,
        _ numberingPart: TemplateXmlElement?,
        _ stylesPart: TemplateXmlElement?,
        _ contentTypes: TemplateXmlElement,
        _ documentRels: TemplateXmlElement,
        _ media: [(partName: String, data: [UInt8])],
        bands: [String: TemplateXmlElement],
        bandRelationships: [String: TemplateXmlElement],
        notes: (footnotes: TemplateXmlElement?, endnotes: TemplateXmlElement?, comments: TemplateXmlElement?),
        handler: UnsupportedFeatureHandler
    ) throws -> [UInt8] {
        let writer = ZipWriter()
        var documentRelsWritten = false
        var remainingBandRelationships = bandRelationships
        let hasSignature = source.allEntries.contains { $0.name.lowercased().hasPrefix(DocxSignatureWriter.folder.lowercased()) }

        for entry in source.allEntries {
            if entry.name.hasSuffix("/") || entry.name.isEmpty
                || entry.name.lowercased().hasPrefix(DocxSignatureWriter.folder.lowercased()) { continue }

            let data: [UInt8]
            if let band = bands[entry.name] {
                try writer.add(entry.name, try band.serialized())
                continue
            }
            if let rels = remainingBandRelationships.removeValue(forKey: entry.name) {
                try writer.add(entry.name, try rels.serialized())
                continue
            }
            switch entry.name {
            case DocxConstants.documentPart:
                data = try documentXml.serialized()
            case DocxConstants.numberingPart where numberingPart != nil:
                data = try numberingPart!.serialized()
            case DocxConstants.stylesPart where stylesPart != nil:
                data = try stylesPart!.serialized()
            case contentTypesPart:
                for override in contentTypes.elements(contentTypesNamespace, "Override")
                where (override.attribute("", "PartName") ?? "").lowercased().hasPrefix("/" + DocxSignatureWriter.folder.lowercased()) {
                    override.removeFromParent()
                }
                data = try contentTypes.serialized()
            case "_rels/.rels" where hasSignature:
                let packageRelationships = TemplateXmlElement.from(
                    try TemplatePackage.loadXml(try TemplatePackage.readEntry(source, entry)))
                for relationship in packageRelationships.children.compactMap({ $0 as? TemplateXmlElement })
                where relationship.attribute("", "Type") == DocxSignatureWriter.originRelationship {
                    relationship.removeFromParent()
                }
                data = try packageRelationships.serialized()
                try handler.report("DOCX: the signature of the template is removed; it does not cover the filled document.")
            case documentRelsPart:
                data = try documentRels.serialized()
                documentRelsWritten = true
            case DocxConstants.footnotesPart where notes.footnotes != nil:
                data = try notes.footnotes!.serialized()
            case DocxConstants.endnotesPart where notes.endnotes != nil:
                data = try notes.endnotes!.serialized()
            case "word/comments.xml" where notes.comments != nil:
                data = try notes.comments!.serialized()
            default:
                data = try TemplatePackage.readEntry(source, entry)
            }
            try writer.add(entry.name, data)
        }

        if let numberingPart, !source.contains(DocxConstants.numberingPart) {
            try writer.add(DocxConstants.numberingPart, try numberingPart.serialized())
        }
        if !documentRelsWritten, !documentRels.children.isEmpty {
            try writer.add(documentRelsPart, try documentRels.serialized())
        }
        for part in media {
            try writer.add(part.partName, part.data)
        }
        for name in remainingBandRelationships.keys.sorted() {
            try writer.add(name, try remainingBandRelationships[name]!.serialized())
        }

        return writer.finalize()
    }

    // MARK: - Helpers

    private static func loadOrCreate(
        _ source: ZipReader, _ partName: String, _ rootName: XmlName
    ) throws -> TemplateXmlElement {
        guard let bytes = try readPart(source, partName) else {
            return TemplateXmlElement(name: rootName)
        }
        return TemplateXmlElement.from(try TemplatePackage.loadXml(bytes))
    }

    private static func readPart(_ source: ZipReader, _ name: String) throws -> [UInt8]? {
        guard let entry = source.allEntries.first(where: { $0.name == name }) else { return nil }
        return try TemplatePackage.readEntry(source, entry)
    }

    private static func fragmentElement(
        _ write: (XmlWriter) throws -> Void
    ) throws -> TemplateXmlElement {
        let nodes = try XmlFragment.write(write, namespaces: fragmentNamespaces)
        guard let element = nodes.compactMap({ $0.element }).first else {
            throw RegletError.write("DOCX: the generated fragment had no element.")
        }
        return TemplateXmlElement.from(element)
    }

    private static func anyList(_ block: Block) -> Bool {
        switch block {
        case is ListBlock: return true
        case let table as TableBlock:
            return table.rows.contains { $0.cells.contains { $0.blocks.contains(where: anyList) } }
        default: return false
        }
    }

    /// Parses an integer like .NET's `int.TryParse(NumberStyles.Integer)`;
    /// overflow yields nil rather than trapping.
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

import RegletCore

/// Mutable state during writing of WordprocessingML content (fresh document or
/// template): image relationships, list state, drawing IDs and header/footer
/// context.
final class DocxWriteContext {
    private var nextDrawingId: Int
    private let firstNumId: Int
    private var numIds: [String: Int] = [:]
    private var nextBookmarkId: Int
    private var nextSdtId: Int
    private var nextRevisionId: Int
    private var nextFootnoteId: Int
    private var nextEndnoteId: Int
    private var nextCommentId: Int
    /// The tracked changes of the body (ADR-0027); the ones elsewhere are reported, not written.
    var revisionBody: Set<ObjectIdentifier> = []
    /// The model ids of the tracked changes that have an explicit `TrackedChangeEnd`.
    var revisionEnded: Set<Int> = []
    /// The tracked changes whose range is open, outermost first.
    var openChanges: [TrackedChange] = []
    /// Whether the `w:ins`/`w:del` elements of the open changes are currently written (not at a paragraph or hyperlink border).
    var revisionElementsOpen = true
    /// The comments of the body (ADR-0026) with the ids they get in the comments part, replies after their parent.
    var commentWordIds: [ObjectIdentifier: Int] = [:]
    /// The model ids of the comments that have an explicit `CommentEnd`; the others are points.
    var commentEnded: Set<Int> = []
    /// The comments whose range is open: model id → comment.
    var openComments: [Int: Comment] = [:]
    var bookmarkRanges: Set<String> = []
    var openBookmarks: [String: Int] = [:]
    /// The bookmark ranges the protection leaves editable (`w:permStart`).
    var editableRanges: Set<String> = []
    var openPermissions: [String: String] = [:]
    private(set) var permissionCount = 0

    func openPermission(_ bookmark: String) -> String {
        permissionCount += 1
        let id = "perm\(permissionCount)"
        openPermissions[bookmark] = id
        return id
    }
    private var bookmarkNames: [String: String] = [:]
    private var usedBookmarkNames: Set<String> = []
    var fields: FieldContext?
    /// The definitions a list uses, in order of first use, with their numId.
    private(set) var usedNumbering: [(definition: NumberingDefinition, numId: Int)] = []
    private var headings: [(level: Int, text: String)] = []
    private var footnotes: [(id: Int, note: Footnote)] = []
    private var endnotes: [(id: Int, note: Footnote)] = []
    private var noteIds: [ObjectIdentifier: (id: Int, kind: NoteKind)] = [:]

    /// Relationship IDs of the images in the part currently being written.
    var imageRelationships: [ObjectIdentifier: String]
    /// The relationship ids of the body's charts (ADR-0025).
    var chartRelationships: [ObjectIdentifier: String] = [:]
    /// The parts and relationships of the body's embedded objects (ADR-0029).
    var objectParts: [ObjectIdentifier: DocxEmbeddedObjects.Parts] = [:]
    /// Relationship IDs of the hyperlinks (target → rId) in the part currently
    /// being written.
    var hyperlinkRelationships: [String: String]
    let xmlBehavior: InvalidXmlCharacterBehavior
    let handler: UnsupportedFeatureHandler

    /// "header" or "footer" while one is being written.
    var bandName: String?
    /// Current list level (0 = outside a list).
    var listLevel = 0
    /// Rule for the spacing after paragraphs (lists, cells, headers/footers).
    let spacing = ParagraphSpacing()
    /// The numbering definitions of the document (level lookup).
    var numbering = NumberingLookup([])
    /// The named character styles (ADR-0010); a run resolves the style it references.
    var characterStyles: [CharacterStyle] = []
    /// The named paragraph styles (ADR-0011); a paragraph that references one keeps the
    /// reference and states only its direct formatting.
    var styles: [ParagraphStyle] = []
    /// The named paragraph styles as they were read.
    var sourceStyles: [ParagraphStyle] = []
    /// The style of the paragraph being written; its run formatting is the base of its runs.
    var paragraph: ParagraphStyle?

    init(
        imageRelationships: [ObjectIdentifier: String],
        xmlBehavior: InvalidXmlCharacterBehavior,
        handler: UnsupportedFeatureHandler,
        firstNumId: Int = 1,
        firstDrawingId: Int = 1,
        firstBookmarkId: Int = 1,
        hyperlinkRelationships: [String: String]? = nil,
        firstSdtId: Int = 1,
        firstRevisionId: Int = 1,
        firstFootnoteId: Int = 1,
        firstEndnoteId: Int = 1,
        firstCommentId: Int = 0
    ) {
        self.nextSdtId = firstSdtId
        self.nextRevisionId = firstRevisionId
        self.nextFootnoteId = firstFootnoteId
        self.nextEndnoteId = firstEndnoteId
        self.nextCommentId = firstCommentId
        self.imageRelationships = imageRelationships
        self.xmlBehavior = xmlBehavior
        self.handler = handler
        self.firstNumId = firstNumId
        self.nextDrawingId = firstDrawingId
        self.nextBookmarkId = firstBookmarkId
        self.hyperlinkRelationships = hyperlinkRelationships ?? [:]
    }

    /// The numId of the numbering definition of the list. Lists with the same definition share
    /// it, so Word continues their numbering.
    func numId(_ list: ListBlock) throws -> Int {
        let definition = try numbering.definition(list)
        if let existing = numIds[definition.name] { return existing }
        let numId = firstNumId + usedNumbering.count
        numIds[definition.name] = numId
        usedNumbering.append((definition, numId))
        return numId
    }

    /// A unique docPr ID per drawing. The same image can occur multiple times;
    /// the IDs must be unique in the document including the headers/footers.
    func takeDrawingId() -> Int {
        defer { nextDrawingId += 1 }
        return nextDrawingId
    }

    /// Unique content control (`w:sdt`) ID for a cloned region.
    func takeSdtId() throws -> Int { try take(&nextSdtId, "content control") }
    /// Unique ID for a cloned tracked change (`w:ins`, `w:del`, ...).
    func takeRevisionId() throws -> Int { try take(&nextRevisionId, "tracked change") }
    /// Unique footnote ID for a cloned note.
    func takeFootnoteId() throws -> Int { try take(&nextFootnoteId, "footnote") }
    /// Unique endnote ID for a cloned note.
    func takeEndnoteId() throws -> Int { try take(&nextEndnoteId, "endnote") }
    /// Unique comment ID for a cloned comment.
    func takeCommentId() throws -> Int { try take(&nextCommentId, "comment") }

    private func take(_ counter: inout Int, _ what: String) throws -> Int {
        guard counter <= Int(Int32.max) else {
            throw RegletError.validation("DOCX: no \(what) ID is available.")
        }
        defer { counter += 1 }
        return counter
    }

    /// Returns the next unique bookmark ID.
    func takeBookmarkId() throws -> Int {
        guard nextBookmarkId <= Int(Int32.max) else {
            throw RegletError.validation("DOCX: no bookmark IDs are available.")
        }
        defer { nextBookmarkId += 1 }
        return nextBookmarkId
    }

    func bookmarkName(_ name: String) -> String {
        if let existing = bookmarkNames[name] { return existing }
        let base = DocxContentWriter.docxBookmarkName(name)
        var unique = base
        var suffix = 2
        while !usedBookmarkNames.insert(unique.lowercased()).inserted {
            unique = "\(base)_\(suffix)"
            suffix += 1
        }
        bookmarkNames[name] = unique
        return unique
    }

    func preserveBookmarkName(_ name: String) {
        bookmarkNames[name] = name
        usedBookmarkNames.insert(name.lowercased())
    }

    /// Whether the document contains footnotes.
    var hasFootnotes: Bool { !footnotes.isEmpty }
    /// Whether the document contains endnotes.
    var hasEndnotes: Bool { !endnotes.isEmpty }
    /// The footnotes with their assigned IDs in document order.
    var footnoteList: [(id: Int, note: Footnote)] { footnotes }
    /// The endnotes with their assigned IDs in document order.
    var endnoteList: [(id: Int, note: Footnote)] { endnotes }

    /// The source note ids that could be kept: a preserved block may keep a note reference only
    /// when the referenced note is in this set.
    private(set) var preservedNoteIds: Set<NoteIdKey> = []

    struct NoteIdKey: Hashable {
        let endnote: Bool
        let id: Int
    }

    /// Assigns IDs to the notes (per kind). A note read from a DOCX keeps its source id when it is
    /// unique; the others get the next free id above the kept ones.
    func prepareNotes(_ notes: [Footnote]) {
        var ids: [ObjectIdentifier: Int] = [:]
        var used: [Bool: Set<Int>] = [false: [], true: []]
        // First pass: keep source ids, before new notes can take them.
        for note in notes {
            let endnote = note.kind == .endnote
            if let sourceId = note.sourceId, sourceId >= 1, used[endnote]!.insert(sourceId).inserted {
                ids[ObjectIdentifier(note)] = sourceId
                preservedNoteIds.insert(NoteIdKey(endnote: endnote, id: sourceId))
            }
        }
        // Second pass: a free id above the kept maximum.
        var next: [Bool: Int] = [false: (used[false]!.max() ?? 0) + 1, true: (used[true]!.max() ?? 0) + 1]
        for note in notes where ids[ObjectIdentifier(note)] == nil {
            let endnote = note.kind == .endnote
            while used[endnote]!.contains(next[endnote]!) { next[endnote]! += 1 }
            ids[ObjectIdentifier(note)] = next[endnote]!
            next[endnote]! += 1
        }
        // Third pass: document order in the notes part.
        for note in notes {
            let id = ids[ObjectIdentifier(note)]!
            if note.kind == .endnote {
                endnotes.append((id, note))
                noteIds[ObjectIdentifier(note)] = (id, .endnote)
            } else {
                footnotes.append((id, note))
                noteIds[ObjectIdentifier(note)] = (id, .footnote)
            }
        }
    }

    /// Returns the assigned ID and kind for a note, or nil if unknown.
    func noteReference(_ note: Footnote) -> (id: Int, kind: NoteKind)? {
        guard let entry = noteIds[ObjectIdentifier(note)] else { return nil }
        return (entry.id, entry.kind)
    }

    /// The document that is written, for the captions and index entries of a list block.
    private(set) var document: PortableDocument?

    /// The headings of the document (for a table of contents).
    var headingList: [(level: Int, text: String)] { headings }

    /// Collects the headings for a table of contents.
    func prepareHeadings(_ document: PortableDocument) {
        self.document = document
        headings.append(contentsOf: HeadingScan.collect(document, maxLevel: 6))
    }
}

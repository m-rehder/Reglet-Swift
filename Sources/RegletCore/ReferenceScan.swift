import Foundation

/// What an internal reference of a document refers to.
package enum ReferenceKind: Hashable {
    /// A `Hyperlink` with a `#name` target.
    case link
    /// A `PageRefField` that names the page of a bookmark.
    case pageReference
    /// A general `Field` whose code is `REF name`.
    case fieldReference
}

/// Why an internal reference does not reach a bookmark.
package enum ReferenceProblem {
    /// No bookmark of this name is in the document.
    case missing
    /// The bookmark is only in a header or a footer. Word and LibreOffice do not jump into a band, so DOCX and ODT report
    /// such a reference; the PDF records a destination on the first page where the band is drawn and passes
    /// `bandBookmarksAreTargets`.
    case bandOnly
}

/// An internal reference whose target is missing or unreachable. `message` is the sentence a writer reports; every writer
/// prepends its own format name, so the message starts with a lower-case letter and ends with the full stop.
package struct UnresolvedReference {
    package let kind: ReferenceKind
    package let name: String
    package let problem: ReferenceProblem

    package var message: String {
        switch (kind, problem) {
        case (.link, .missing):
            "the link to the bookmark '\(name)' has no target in this document; the text is written, the link leads nowhere."
        case (.link, .bandOnly):
            "the link to the bookmark '\(name)' points into a header or footer, which no link can jump to; the text is written, the link leads nowhere."
        case (.pageReference, .missing):
            "the page reference to the bookmark '\(name)' has no target in this document; the number is not resolved."
        case (.fieldReference, _):
            "the REF field to the bookmark '\(name)' has no target in this document; the result is not resolved."
        case (.pageReference, .bandOnly):
            "the page reference to the bookmark '\(name)' points into a header or footer, which has no page of its own; the number is not resolved."
        }
    }
}

/// Compares the internal references of a document (a `Hyperlink` to `#name`, a `PageRefField` and a `REF` field) with the
/// bookmarks the document declares (port of the .NET `ReferenceScan`, OF-C03). A bookmark in a header or footer is not a
/// target for DOCX and ODT (Word and LibreOffice do not jump into a band); the PDF records a destination for it. A bookmark in
/// a note is a target in all three formats. The writers report a reference that leads nowhere instead of writing it silently.
package enum ReferenceScan {
    /// The unresolved references of the document (body, notes, headers and footers) in document order, without repetitions:
    /// a name is reported once per kind of reference.
    package static func find(_ document: PortableDocument, bandBookmarksAreTargets: Bool = false) -> [UnresolvedReference] {
        var names = BookmarkNames()
        var references: [(ReferenceKind, String)] = []
        collect(document, &names, &references, collectReferences: true)

        var unresolved: [UnresolvedReference] = []
        var reported = Set<String>()
        for (kind, name) in references where !names.isTarget(name, kind, bandBookmarksAreTargets) {
            if reported.insert("\(kind)\u{0}\(name)").inserted {
                unresolved.append(UnresolvedReference(kind: kind, name: name, problem: names.onlyInBand(name) ? .bandOnly : .missing))
            }
        }
        return unresolved
    }

    /// The bookmarks that only a header or a footer declares, in name order. DOCX and ODT do not jump into a band; the PDF
    /// records a destination on the first page instead.
    package static func bandOnlyBookmarks(_ document: PortableDocument) -> [String] {
        var names = BookmarkNames()
        var references: [(ReferenceKind, String)] = []
        collect(document, &names, &references, collectReferences: false)
        return names.onlyInBands()
    }

    /// The bookmark a `REF` field code names, or nil for another field code. The name is the second token of
    /// `REF name [switches]`; it may be quoted.
    package static func refTarget(_ instruction: String) -> String? {
        let tokens = tokens(instruction)
        guard tokens.count >= 2, tokens[0].uppercased() == "REF" else { return nil }
        let name = tokens[1]
        return name.isEmpty || name.hasPrefix("\\") ? nil : name
    }

    /// Where a bookmark sits, which decides whether a reference reaches it.
    private enum Place { case body, note, band }

    private static func collect(
        _ document: PortableDocument, _ names: inout BookmarkNames, _ references: inout [(ReferenceKind, String)],
        collectReferences: Bool
    ) {
        for section in document.sections {
            blocks(section.blocks, &names, .body, &references, collectReferences)
            // The six bands of a section, in the order the writers use them.
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter, section.evenHeader, section.evenFooter] {
                if let band { blocks(band.blocks, &names, .band, &references, collectReferences) }
            }
        }
    }

    private static func blocks(
        _ blocks: [Block], _ names: inout BookmarkNames, _ place: Place, _ references: inout [(ReferenceKind, String)],
        _ collectReferences: Bool
    ) {
        for block in blocks {
            switch block {
            case let paragraph as Paragraph: inlines(paragraph.inlines, &names, place, &references, collectReferences)
            case let heading as Heading: inlines(heading.inlines, &names, place, &references, collectReferences)
            case let list as ListBlock:
                for item in list.items { self.blocks(item.blocks, &names, place, &references, collectReferences) }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells { self.blocks(cell.blocks, &names, place, &references, collectReferences) }
                }
            default: break
            }
        }
    }

    private static func inlines(
        _ inlines: [Inline], _ names: inout BookmarkNames, _ place: Place, _ references: inout [(ReferenceKind, String)],
        _ collectReferences: Bool
    ) {
        for inline in inlines {
            switch inline {
            case let bookmark as Bookmark:
                names.add(bookmark.name, place)
            case let note as Footnote:
                // A note of a header or footer stays a band note: the formats carry no notes in a band, so the writers turn
                // it into text there.
                blocks(note.blocks, &names, place == .band ? .band : .note, &references, collectReferences)
            case let link as Hyperlink:
                if collectReferences, link.target.count > 1, link.target.hasPrefix("#") {
                    references.append((.link, String(link.target.dropFirst())))
                }
                self.inlines(link.inlines, &names, place, &references, collectReferences)
            case let pageRef as PageRefField:
                if collectReferences { references.append((.pageReference, pageRef.bookmarkName)) }
            case let field as Field:
                if collectReferences, let name = refTarget(field.instruction) { references.append((.fieldReference, name)) }
            default: break
            }
        }
    }

    /// The tokens of a field code, with quoted names as one token.
    private static func tokens(_ instruction: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for character in instruction {
            if character == "\"" {
                quoted.toggle()
                continue
            }
            if !quoted, character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// The bookmarks of a document, kept apart by the place that declares them.
    private struct BookmarkNames {
        var body = Set<String>()
        var notes = Set<String>()
        var bands = Set<String>()

        mutating func add(_ name: String, _ place: Place) {
            switch place {
            case .band: bands.insert(name)
            case .note: notes.insert(name)
            case .body: body.insert(name)
            }
        }

        /// Whether a reference may point at a bookmark of that name. A `REF` field shows the text of the bookmark, so a
        /// bookmark in a band is a target for it as well; the PDF can also jump to a band bookmark (the first page).
        func isTarget(_ name: String, _ kind: ReferenceKind, _ bandBookmarksAreTargets: Bool) -> Bool {
            body.contains(name) || notes.contains(name)
                || (bands.contains(name) && (bandBookmarksAreTargets || kind == .fieldReference))
        }

        /// Whether the bookmark exists, but only in a header or a footer.
        func onlyInBand(_ name: String) -> Bool { bands.contains(name) && !body.contains(name) && !notes.contains(name) }

        /// The bookmarks that only a header or a footer declares, in name order (ordinal, as .NET).
        func onlyInBands() -> [String] {
            bands.subtracting(body).subtracting(notes).sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
        }
    }
}

import Foundation
import RegletCore

/// Result of a font selection: the matching style and the attributes still to
/// be simulated.
public struct FontMatch: Sendable {
    /// The chosen style.
    public let face: FontFace
    /// Bold is requested, but the style is not bold (is simulated).
    public let syntheticBold: Bool
    /// Italic is requested, but the style is not italic (is simulated).
    public let syntheticItalic: Bool

    public init(face: FontFace, syntheticBold: Bool, syntheticItalic: Bool) {
        self.face = face
        self.syntheticBold = syntheticBold
        self.syntheticItalic = syntheticItalic
    }
}

/// An immutable collection of caller-provided fonts, grouped by family and
/// style (normal, bold, italic, bold-italic). Family names are compared
/// case-insensitively; the empty name stands for the default font of text
/// without its own family. Every change yields a new collection.
public struct FontCollection: @unchecked Sendable {
    private let families: [String: [Style: FontFace]]
    private let displayNames: [String: String]
    private let fallbacks: [String]

    /// Family and style key.
    struct Style: Hashable {
        let bold: Bool
        let italic: Bool
    }

    private init(families: [String: [Style: FontFace]], displayNames: [String: String], fallbacks: [String] = []) {
        self.families = families
        self.displayNames = displayNames
        self.fallbacks = fallbacks
    }

    /// The fallback families in the order they were added (`addFallback(_:)`): for a character the requested font does
    /// not have, the PDF takes the first of them that has it, as Word falls back to a font of the character's script.
    public var fallbackFamilies: [String] { fallbacks }

    /// An empty collection.
    public static let empty = FontCollection(families: [:], displayNames: [:])

    /// The family names of the collection (the empty name stands for the
    /// default font).
    public var familyNames: [String] { families.keys.map { displayNames[$0] ?? $0 } }

    /// Number of styles across all families.
    public var count: Int { families.values.reduce(0) { $0 + $1.count } }

    /// Loads all `.ttf` files and every font of the `.ttc` collections of a directory (non-recursive) under their
    /// family name. When several fonts claim the same family and style (Light, Condensed and Regular of one family are
    /// all "normal"), the one whose weight is closest to 400 (700 for bold) wins, then the one with a plain style name
    /// (Regular, Bold, Italic, …), then the first in file order. Fonts that cannot be used are skipped; only a
    /// directory that cannot be read throws.
    public static func fromDirectory(_ directory: String) throws -> FontCollection {
        let url = URL(fileURLWithPath: directory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            throw RegletError.font("The font directory could not be read.")
        }
        let files = entries
            .filter { ["ttf", "ttc"].contains($0.pathExtension.lowercased()) }
            .map(\.path)
            .sorted()
        // Fonts that cannot be used (CFF outlines, corrupted or unreadable files) are skipped; a font directory in the
        // wild usually holds some. One unusable font of a collection does not drop the others.
        var faces: [FontFace] = []
        var readError = false
        for file in files {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else {
                readError = true
                continue
            }
            guard let members = try? TrueTypeFont.collectionMembers([UInt8](data)) else { continue }
            faces.append(contentsOf: members.compactMap { try? FontFace.load($0) })
        }
        // Not one font file could be read (no permission, an I/O error): that is no empty directory.
        if faces.isEmpty && readError { throw RegletError.font("The font files could not be read.") }
        return try choose(faces)
    }

    /// Loads the installed TrueType fonts from the standard font directories of the platform (with their
    /// subdirectories). Files that are not TrueType outlines or are corrupted are skipped; directories that cannot be
    /// read are ignored. When several fonts claim the same family and style, the one whose weight is closest to 400 (700
    /// for bold) wins, then the one with a plain style name (Regular, Bold, Italic, …), then the first in file order.
    public static func fromSystem() -> FontCollection {
        (try? fromDirectories(systemFontDirectories())) ?? .empty
    }

    /// Ordinal order (UTF-16 code units), as .NET sorts the files, so that both ports choose the same fonts.
    private static func ordinal(_ left: String, _ right: String) -> Bool { left.utf16.lexicographicallyPrecedes(right.utf16) }

    static func fromDirectories(_ directories: [String]) throws -> FontCollection {
        var faces: [FontFace] = []
        var seen = Set<String>()
        for directory in directories.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).sorted(by: ordinal)
        where seen.insert(directory.lowercased()).inserted {
            guard let enumerator = FileManager.default.enumerator(atPath: directory) else { continue }
            var files: [String] = []
            for case let relative as String in enumerator where relative.hasSuffix(".ttf") || relative.hasSuffix(".ttc") {
                files.append(directory + "/" + relative)
            }
            for file in files.sorted(by: ordinal) {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                      let members = try? TrueTypeFont.collectionMembers([UInt8](data)) else { continue }
                faces.append(contentsOf: members.compactMap { try? FontFace.load($0) })
            }
        }
        return try choose(faces)
    }

    private static func systemFontDirectories() -> [String] {
        let home = NSHomeDirectory()
        #if os(Linux)
        return ["/usr/share/fonts", "/usr/local/share/fonts", home + "/.fonts", home + "/.local/share/fonts"]
        #else
        return ["/System/Library/Fonts", "/Library/Fonts", home + "/Library/Fonts"]
        #endif
    }

    private static let plainStyles: Set<String> = [
        "REGULAR", "NORMAL", "PLAIN", "ROMAN", "BOOK", "BOLD", "ITALIC", "OBLIQUE", "BOLD ITALIC", "BOLD OBLIQUE",
    ]

    /// One font per family and style from fonts in file order: the weight closest to 400 (700 for bold), then a plain
    /// style name, then the first. A family's Light, Condensed and Regular all claim "normal".
    private static func choose(_ faces: [FontFace]) throws -> FontCollection {
        struct Slot: Hashable { let family: String; let bold: Bool; let italic: Bool }
        func rank(_ entry: (offset: Int, element: FontFace)) -> (Int, Int, Int) {
            let face = entry.element
            let plain = plainStyles.contains(face.styleName.trimmingCharacters(in: .whitespaces).uppercased()) ? 0 : 1
            return (abs(face.weight - (face.isBold ? 700 : 400)), plain, entry.offset)
        }
        let groups = Dictionary(grouping: faces.enumerated()) {
            Slot(family: $0.element.familyName.uppercased(), bold: $0.element.isBold, italic: $0.element.isItalic)
        }
        let chosen = groups.values
            .map { group in group.min { rank($0) < rank($1) }! }
            .sorted { $0.offset < $1.offset }
        var collection = FontCollection.empty
        for entry in chosen { collection = try collection.add(entry.element) }
        return collection
    }

    /// Adds a style under its own family name.
    public func add(_ face: FontFace) throws -> FontCollection {
        try add(face.familyName, face)
    }

    /// Adds a style under a freely chosen family name (e.g. the name used in the
    /// document).
    public func add(_ family: String, _ face: FontFace) throws -> FontCollection {
        try add(family, face, bold: face.isBold, italic: face.isItalic)
    }

    /// Adds a style with an explicitly specified style, for example when the
    /// information in the font file does not match.
    public func add(
        _ family: String, _ face: FontFace, bold: Bool, italic: Bool
    ) throws -> FontCollection {
        var families = self.families
        let key = family.lowercased()
        var updated = families[key] ?? [:]
        let slot = Style(bold: bold, italic: italic)
        guard updated[slot] == nil else {
            throw RegletError.validation(
                "The family '\(family)' already has a \(Self.styleText(bold, italic)) style.")
        }
        updated[slot] = face
        families[key] = updated
        var names = displayNames
        if names[key] == nil { names[key] = family }
        return FontCollection(families: families, displayNames: names, fallbacks: fallbacks)
    }

    /// Adds a style under its own family name and makes the family a fallback (`fallbackFamilies`), for example a
    /// Japanese or Chinese font for text whose font has no East Asian characters. Adding a further style of a family
    /// that is a fallback already keeps its place.
    public func addFallback(_ face: FontFace) throws -> FontCollection {
        let added = try add(face)
        if fallbacks.contains(where: { $0.lowercased() == face.familyName.lowercased() }) { return added }
        return FontCollection(families: added.families, displayNames: added.displayNames, fallbacks: fallbacks + [face.familyName])
    }

    /// Sets the default font for text without its own family (family name "").
    public func addDefault(_ face: FontFace) throws -> FontCollection {
        try add("", face)
    }

    /// A collection with only the faces that satisfy `predicate`.
    package func filtered(_ predicate: (FontFace) -> Bool) -> FontCollection {
        var families = [String: [Style: FontFace]]()
        for (name, faces) in self.families {
            let kept = faces.filter { predicate($0.value) }
            if !kept.isEmpty { families[name] = kept }
        }
        return FontCollection(families: families, displayNames: displayNames,
                              fallbacks: fallbacks.filter { families[$0.lowercased()] != nil })
    }

    /// Whether the family is contained in the collection.
    public func contains(_ family: String) -> Bool {
        families[family.lowercased()] != nil
    }

    /// Every face of the collection, family by family in name order.
    package var allFaces: [FontFace] { families.keys.sorted().flatMap { faces($0) } }

    /// The styles of a family (empty if the family is missing).
    public func faces(_ family: String) -> [FontFace] {
        guard let faces = families[family.lowercased()] else { return [] }
        return faces
            .sorted { lhs, rhs in
                lhs.key.bold == rhs.key.bold
                    ? (!lhs.key.italic && rhs.key.italic)
                    : (!lhs.key.bold && rhs.key.bold)
            }
            .map(\.value)
    }

    /// Chooses the best style of a family. Order: exact style; for bold-italic
    /// first bold, then italic; then normal; finally any style of the family.
    /// Missing attributes are marked as synthetic in the result.
    public func match(_ family: String?, bold: Bool, italic: Bool) -> FontMatch? {
        guard let faces = families[(family ?? "").lowercased()] else { return nil }

        let preferences: [Style] = [
            Style(bold: bold, italic: italic),
            Style(bold: bold, italic: false),
            Style(bold: false, italic: italic),
            Style(bold: false, italic: false),
            Style(bold: true, italic: false),
            Style(bold: false, italic: true),
            Style(bold: true, italic: true),
        ]

        for slot in preferences {
            if let face = faces[slot] {
                return FontMatch(
                    face: face,
                    syntheticBold: bold && !slot.bold,
                    syntheticItalic: italic && !slot.italic)
            }
        }
        return nil
    }

    private static func styleText(_ bold: Bool, _ italic: Bool) -> String {
        switch (bold, italic) {
        case (true, true): return "bold-italic"
        case (true, false): return "bold"
        case (false, true): return "italic"
        default: return "normal"
        }
    }
}

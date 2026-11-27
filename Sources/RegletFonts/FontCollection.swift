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
    /// family name.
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
        var collection = FontCollection.empty
        for file in files {
            for face in try FontFace.loadCollectionFile(file) { collection = try collection.add(face) }
        }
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

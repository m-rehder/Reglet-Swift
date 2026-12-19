import Foundation
import RegletCore

/// Embedding right of a font per OS/2 `fsType` (bits 0–3). If several bits are
/// set, the least restrictive right applies.
public enum FontEmbeddingPermission: CaseIterable, Sendable {
    /// Installable: embedding without restriction allowed.
    case installable
    /// Editable: embedding allowed; the document may be edited.
    case editable
    /// Preview and print: embedding allowed; the document may only be viewed and
    /// printed.
    case previewAndPrint
    /// Restricted license: the font must not be embedded.
    case restricted
}

/// A validated, caller-provided TrueType font file (one style, e.g.
/// "Noto Sans Bold"). Only glyf-based TrueType fonts are supported; CFF-based
/// OpenType fonts (OTTO) and collections (TTC) are rejected. The instance is
/// immutable and can be used in parallel.
public final class FontFace: @unchecked Sendable {
    /// What the font says about itself; of an installed font without its data (see `font`).
    package let info: TrueTypeFont
    /// Where an installed font is read from when it is first needed; nil for a font whose data is here.
    private let installed: (path: String, index: Int)?
    private let lock = NSLock()
    // shortcut: an installed font stays in memory once used, give it back when a process that uses many of them needs that.
    private var read: TrueTypeFont?

    private init(_ font: TrueTypeFont, installed: (path: String, index: Int)? = nil) {
        info = font
        self.installed = installed

        switch font.embeddingFlags & 0xF {
        case 0:
            embedding = .installable
        case let usage where (usage & 0x8) != 0:
            embedding = .editable
        case let usage where (usage & 0x4) != 0:
            embedding = .previewAndPrint
        case let usage where (usage & 0x2) != 0:
            embedding = .restricted
        default:
            embedding = .installable
        }
    }

    /// Family name per font file (typographic family, otherwise name ID 1).
    public var familyName: String { info.familyName }
    /// Style name per font file, e.g. "Bold Italic".
    public var styleName: String { info.subfamilyName }
    /// PostScript name per font file.
    public var postScriptName: String { info.postScriptName }
    /// Weight (100–900; 400 = normal, 700 = bold).
    public var weight: Int { info.weightClass }
    /// Whether the file contains a bold style.
    public var isBold: Bool { info.isBold }
    /// Whether the file contains an italic or oblique style.
    public var isItalic: Bool { info.isItalic }
    /// Number of glyphs.
    public var glyphCount: Int { info.numGlyphs }
    /// Font design units per em (`head.unitsPerEm`).
    public var unitsPerEm: Int { info.unitsPerEm }
    /// Ascender above the baseline in font units (`hhea.ascender`), as the PDF writer uses it.
    public var ascent: Int { info.ascender }
    /// Descender below the baseline in font units, as a positive value (`-hhea.descender`).
    public var descent: Int { -info.descender }
    /// Extra gap between lines in font units (`hhea.lineGap`).
    public var lineGap: Int { info.lineGap }
    /// Embedding right per OS/2 `fsType`.
    public let embedding: FontEmbeddingPermission

    /// Whether the outlines may be embedded: not for a restricted license and
    /// not if the font only allows bitmap embedding (fsType bit 9).
    public var canEmbed: Bool {
        embedding != .restricted && (info.embeddingFlags & 0x200) == 0
    }

    /// Whether the font may be reduced to the used glyphs when embedding
    /// (fsType bit 8 not set).
    public var allowsSubsetting: Bool { (info.embeddingFlags & 0x100) == 0 }

    /// The parsed font for the writers; an installed one is read when it is first needed.
    /// - Throws: `RegletError.font` when the file of an installed font is gone.
    package var font: TrueTypeFont {
        get throws {
            guard let installed else { return info }
            lock.lock()
            defer { lock.unlock() }
            if let read { return read }
            let font = try Self.readInstalled(installed.path, installed.index)
            read = font
            return font
        }
    }

    /// The unchanged bytes of the font file.
    package var rawData: [UInt8] { get throws { try font.rawData } }

    /// Loads and validates a font from bytes; of a collection (`.ttc`) its first font. The bytes are copied.
    /// - Throws: `RegletError.font` if the file is corrupted; `RegletError.unsupported` for CFF or an unsupported
    ///   cmap format.
    public static func load(_ data: [UInt8]) throws -> FontFace {
        try parse {
            guard let offsets = try TrueTypeFont.collectionOffsets(data) else { return try of(data) }
            return try of(try TrueTypeFont.extractMember(data, offsets[0]))
        }
    }

    /// Loads the font of a family from bytes: of a collection (`.ttc`) the font whose `familyName` is `familyName`
    /// (case-insensitive), such as "Microsoft YaHei" beside "Microsoft YaHei UI".
    /// - Throws: `RegletError.font` if the file is corrupted or no font of it has the family (the message names those
    ///   it has); `RegletError.unsupported` for CFF or an unsupported cmap format.
    public static func load(_ data: [UInt8], familyName: String) throws -> FontFace {
        try pick(data, familyName, "the data")
    }

    /// All fonts of a collection (`.ttc`) in their order there; a single font file gives one.
    public static func loadCollection(_ data: [UInt8]) throws -> [FontFace] {
        try members(data).map(of)
    }

    /// Loads and validates a font from a file (`.ttf`; of a `.ttc` its first font).
    public static func loadFile(_ path: String) throws -> FontFace {
        try load(try readFile(path))
    }

    /// Loads the font of a family from a file, for example `loadFile("C:\\Windows\\Fonts\\msyh.ttc", familyName: "Microsoft YaHei")`.
    public static func loadFile(_ path: String, familyName: String) throws -> FontFace {
        try pick(try readFile(path), familyName, URL(fileURLWithPath: path).lastPathComponent)
    }

    /// All fonts of a collection file (`.ttc`); a single font file gives one.
    public static func loadCollectionFile(_ path: String) throws -> [FontFace] {
        try loadCollection(try readFile(path))
    }

    private static func members(_ data: [UInt8]) throws -> [[UInt8]] {
        try parse { try TrueTypeFont.collectionMembers(data) }
    }

    /// Maps the parser's errors to `RegletError`.
    private static func parse<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as FontParseError { throw map(error) }
    }

    private static func of(_ data: [UInt8]) throws -> FontFace {
        do {
            // `[UInt8]` is a value type, so the initializer already holds a copy.
            return FontFace(try TrueTypeFont.load(data))
        } catch let error as FontParseError {
            throw map(error)
        }
    }

    /// The fonts of a file that can be used, without their data, which is read again when a font is needed: the installed
    /// fonts are hundreds of megabytes, of which a document takes a few. One broken directory skips the whole file.
    package static func scan(_ path: String) -> [FontFace] {
        guard let data = try? readFile(path), let offsets = try? TrueTypeFont.collectionOffsets(data) ?? [0] else { return [] }
        if offsets != [0] {
            guard offsets.allSatisfy({ (try? TrueTypeFont.memberTables(data, $0)) != nil }) else { return [] }
        }
        return offsets.enumerated().compactMap { index, start in
            guard let font = try? TrueTypeFont.load(data, start: start) else { return nil }
            font.dropData()
            return FontFace(font, installed: (path, index))
        }
    }

    private static func readInstalled(_ path: String, _ index: Int) throws -> TrueTypeFont {
        let data = try readFile(path)
        return try parse {
            guard let offsets = try TrueTypeFont.collectionOffsets(data) else { return try TrueTypeFont.load(data) }
            guard index < offsets.count else {
                throw FontParseError.malformed("The font file '\(URL(fileURLWithPath: path).lastPathComponent)' has changed since the fonts were listed.")
            }
            return try TrueTypeFont.load(try TrueTypeFont.extractMember(data, offsets[index]))
        }
    }

    /// The font of a family: the fonts of a collection are read where they are, and only the chosen one is copied
    /// out. A font that cannot be read is no candidate.
    private static func pick(_ data: [UInt8], _ familyName: String, _ source: String) throws -> FontFace {
        guard !familyName.isEmpty else { throw RegletError.invalidArgument("The family name must not be empty.") }
        let offsets = try parse { try TrueTypeFont.collectionOffsets(data) }
        var names: [String] = []
        for start in offsets ?? [0] {
            guard let family = try? TrueTypeFont.load(data, start: start).familyName else { continue }
            if family.lowercased() == familyName.lowercased() {
                return try parse { try of(offsets == nil ? data : try TrueTypeFont.extractMember(data, start)) }
            }
            if !names.contains(family) { names.append(family) }
        }
        throw RegletError.font("\(source) has no font of the family '\(familyName)' (it has: \(names.joined(separator: ", "))).")
    }

    private static func readFile(_ path: String) throws -> [UInt8] {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url) else {
            throw RegletError.font("The font file '\(url.lastPathComponent)' could not be read.")
        }
        return [UInt8](data)
    }

    /// Whether the font contains a glyph for the code point (an installed font whose file is gone has none).
    public func supports(_ codePoint: Int) -> Bool { ((try? font) ?? info).glyphId(codePoint) != 0 }

    /// Whether the font can render all characters of the text.
    public func canRender(_ text: String) -> Bool { missingCodePoints(text).isEmpty }

    /// The code points of the text without a glyph (deduplicated, in text order).
    public func missingCodePoints(_ text: String) -> [Int] {
        var missing: [Int] = []
        var seen = Set<Int>()
        for scalar in text.unicodeScalars {
            let value = Int(scalar.value)
            if !supports(value) && seen.insert(value).inserted {
                missing.append(value)
            }
        }
        return missing
    }

    private static func map(_ error: FontParseError) -> RegletError {
        switch error {
        case let .malformed(message): return .font(message)
        case let .unsupported(message): return .unsupported(message)
        case let .outOfRange(message): return .font(message)
        }
    }
}

extension FontFace: CustomStringConvertible {
    public var description: String { "\(familyName) \(styleName)" }
}

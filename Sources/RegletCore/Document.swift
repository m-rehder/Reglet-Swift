import Foundation

/// Optional document metadata.
public struct DocumentMetadata: Hashable, Sendable {
    /// Title of the document.
    public let title: String?
    /// Author or creator.
    public let author: String?
    /// The application that created the document. Written to PDF as Info `/Creator` and XMP
    /// `xmp:CreatorTool`; DOCX and ODT do not store it.
    public let creator: String?
    /// Subject.
    public let subject: String?
    /// Keywords.
    public let keywords: [String]?
    /// Language (e.g. `de-DE`).
    public let language: String?
    /// Creation time.
    public let created: Date?
    /// Custom properties (name → value). Written in DOCX as
    /// `docProps/custom.xml` and in ODT as `meta:user-defined`.
    public let customProperties: [String: String]?
    /// Document variables (name → value) that fields refer to.
    public let variables: [String: String]?
    /// Custom XML parts; DOCX stores them as `customXml/itemN.xml`, ODT and PDF ignore them.
    public let customXmlParts: [CustomXmlPart]?
    /// The VBA project (DOCX only, ADR-0028): opaque bytes, never executed. The DOCX reader fills it only with
    /// `keepMacros`; setting it makes the DOCX writer produce a macro-enabled package.
    public let macroProject: MacroProject?

    /// Creates empty metadata.
    public init() {
        self.title = nil
        self.author = nil
        self.creator = nil
        self.subject = nil
        self.keywords = nil
        self.language = nil
        self.created = nil
        self.customProperties = nil
        self.variables = nil
        self.customXmlParts = nil
        self.macroProject = nil
    }

    /// Creates metadata with explicit values.
    public init(
        title: String? = nil,
        author: String? = nil,
        creator: String? = nil,
        subject: String? = nil,
        keywords: [String]? = nil,
        language: String? = nil,
        created: Date? = nil,
        customProperties: [String: String]? = nil,
        variables: [String: String]? = nil,
        customXmlParts: [CustomXmlPart]? = nil,
        macroProject: MacroProject? = nil
    ) {
        self.title = title
        self.author = author
        self.creator = creator
        self.subject = subject
        self.keywords = keywords
        self.language = language
        self.created = created
        self.customProperties = customProperties
        self.variables = variables
        self.customXmlParts = customXmlParts
        self.macroProject = macroProject
    }
}

/// Document-wide default values (default style).
public struct DocumentDefaults: Hashable, Sendable {
    /// Documented initial values.
    public static let `default` = DocumentDefaults()

    /// Default font family.
    public let fontFamily: String
    /// The default font for East Asian characters (`TextRun.eastAsianFontFamily`); nil means `fontFamily`. DOCX
    /// writes it to `w:docDefaults`, ODT to the default style.
    public let eastAsianFontFamily: String?
    /// Default font size.
    public let fontSize: Length
    /// Whether the space after a paragraph and the space before the next add up, as Word lays out a document whose
    /// settings say so (`w:doNotUseHTMLParagraphAutoSpacing`, which documents Word makes carry). False, the default,
    /// means the larger of the two is the gap: Word's layout of a document without that setting, and the PDF layout's.
    /// The DOCX reader and writer keep the setting; the RTF writer writes `\htmautsp` when this is false and the RTF
    /// reader reads it. The PDF layout always uses the larger of the two.
    public package(set) var addParagraphSpacing = false
    /// Default text color.
    public let textColor: Color
    /// Default paragraph style.
    public let paragraphStyle: ParagraphStyle

    /// Creates the default defaults: Calibri 11 pt, black, default paragraph style.
    public init() {
        self.fontFamily = "Calibri"
        self.eastAsianFontFamily = nil
        self.fontSize = try! Length(points: 11)
        self.textColor = .black
        self.paragraphStyle = .default
    }

    /// Creates document defaults with explicit values.
    /// - Throws: if the font family is empty or the font size is not positive.
    public init(
        fontFamily: String,
        fontSize: Length,
        textColor: Color = .black,
        paragraphStyle: ParagraphStyle = .default,
        eastAsianFontFamily: String? = nil
    ) throws {
        guard !fontFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              eastAsianFontFamily.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true else {
            throw RegletError.invalidArgument("Font family must not be empty.")
        }
        guard fontSize.points > 0 else {
            throw RegletError.invalidArgument("Font size must be positive.")
        }
        self.fontFamily = fontFamily
        self.eastAsianFontFamily = eastAsianFontFamily
        self.fontSize = fontSize
        self.textColor = textColor
        self.paragraphStyle = paragraphStyle
    }

    /// Returns a copy with a different paragraph spacing rule (`addParagraphSpacing`).
    public func with(addParagraphSpacing: Bool) -> DocumentDefaults {
        var result = self
        result.addParagraphSpacing = addParagraphSpacing
        return result
    }
}

/// Immutable root object of a document: metadata, defaults and at least one
/// section. A built document can be written to several formats.
public final class PortableDocument {
    /// The document metadata.
    public let metadata: DocumentMetadata
    /// The sections of the document (at least one).
    public let sections: [Section]
    /// The document-wide default values (default style).
    public let defaults: DocumentDefaults
    /// Named paragraph styles defined by the document (each with
    /// `styleName` set); empty means none.
    public let styles: [ParagraphStyle]
    /// Named character styles defined by the document; empty means none.
    public let characterStyles: [CharacterStyle]
    /// The numbering definitions of the document (empty means none). A list references one by
    /// `ListBlock.numberingName`; the writers reject a name that does not resolve.
    public let numbering: [NumberingDefinition]
    /// The named paragraph styles as the reader found them. The writers compare them with
    /// `styles` to tell an untouched style (whose source definition stays) from an edited one.
    package let sourceStyles: [ParagraphStyle]?
    /// Opaque bytes of the source package the model was read from, used by the
    /// writers to carry over package parts they do not generate. Nil for a
    /// model created from scratch.
    public let sourcePackage: [UInt8]?
    /// The metadata as it was when the document was created or read.
    package let sourceMetadata: DocumentMetadata?
    /// The sections list as first set (reference equality means untouched).
    package let sourceSections: [Section]?
    /// Whether the source package contained content the reader does not model.
    package let sourceHasUnmodelledContent: Bool
    /// The reader warnings of the source (what is not modelled), for an actionable loss report.
    package let sourceUnmodelledWarnings: [String]
    /// Whether the style names are those of an ODT file (set by the ODT reader): LibreOffice's names for Word's
    /// built-in styles ("Quotations", "Footnote") then become Word's ids in DOCX; in any other document they are names
    /// of their own.
    package let odfStyleNames: Bool

    /// Creates a document with exactly one section.
    public convenience init(_ metadata: DocumentMetadata, _ section: Section) throws {
        try self.init(metadata, sections: [section])
    }

    /// Creates a document with several sections.
    /// - Throws: `RegletError.invalidArgument` if there is no section.
    public convenience init(
        _ metadata: DocumentMetadata,
        sections: [Section],
        defaults: DocumentDefaults = .default,
        styles: [ParagraphStyle] = [],
        characterStyles: [CharacterStyle] = [],
        numbering: [NumberingDefinition] = [],
        sourcePackage: [UInt8]? = nil,
        sourceHasUnmodelledContent: Bool = false,
        sourceUnmodelledWarnings: [String] = []
    ) throws {
        guard !sections.isEmpty else {
            throw RegletError.invalidArgument("A document needs at least one section.")
        }
        try Self.checkNumbering(numbering)
        self.init(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: nil,
            sourcePackage: sourcePackage, sourceMetadata: metadata, sourceSections: sections,
            sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings)
    }

    /// The one designated initializer; the change-detection fields are carried
    /// over unchanged by the `with…` copies, exactly like the private fields of
    /// the .NET record survive a `with` expression.
    private init(
        metadata: DocumentMetadata,
        sections: [Section],
        defaults: DocumentDefaults,
        styles: [ParagraphStyle],
        characterStyles: [CharacterStyle],
        numbering: [NumberingDefinition],
        sourceStyles: [ParagraphStyle]?,
        sourcePackage: [UInt8]?,
        sourceMetadata: DocumentMetadata?,
        sourceSections: [Section]?,
        sourceHasUnmodelledContent: Bool,
        sourceUnmodelledWarnings: [String],
        odfStyleNames: Bool = false
    ) {
        self.metadata = metadata
        self.sections = sections
        self.defaults = defaults
        self.styles = styles
        self.characterStyles = characterStyles
        self.numbering = numbering
        self.sourceStyles = sourceStyles
        self.sourcePackage = sourcePackage
        self.sourceMetadata = sourceMetadata
        self.sourceSections = sourceSections
        self.sourceHasUnmodelledContent = sourceHasUnmodelledContent
        self.sourceUnmodelledWarnings = sourceUnmodelledWarnings
        self.odfStyleNames = odfStyleNames
    }

    /// Returns a copy with different metadata. The source snapshot used for
    /// change detection (package, sections, metadata) is carried over, so the
    /// writers can tell that only metadata changed.
    public func with(metadata: DocumentMetadata) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Returns a copy with a different section list. Reference-equal sections
    /// keep the body detectable as unchanged; new `Section` instances mark it as
    /// changed.
    /// - Throws: `RegletError.invalidArgument` if there is no section.
    public func with(sections: [Section]) throws -> PortableDocument {
        guard !sections.isEmpty else {
            throw RegletError.invalidArgument("A document needs at least one section.")
        }
        return PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Returns a copy with different document-wide defaults.
    public func with(defaults: DocumentDefaults) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Returns a copy with different named paragraph styles.
    public func with(styles: [ParagraphStyle]) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Returns a copy with different named character styles.
    public func with(characterStyles: [CharacterStyle]) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Returns a copy with different numbering definitions.
    /// - Throws: `RegletError.validation` if two definitions share a name.
    public func with(numbering: [NumberingDefinition]) throws -> PortableDocument {
        try Self.checkNumbering(numbering)
        return PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    private static func checkNumbering(_ numbering: [NumberingDefinition]) throws {
        var names = Set<String>()
        for definition in numbering where !names.insert(definition.name).inserted {
            throw RegletError.validation("Duplicate numbering definition '\(definition.name)'.")
        }
    }

    /// A copy that remembers the named styles as read (used by the readers).
    package func with(sourceStyles: [ParagraphStyle]?) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// A copy that marks the style names as those of an ODT file (used by the ODT reader).
    package func with(odfStyleNames: Bool) -> PortableDocument {
        PortableDocument(
            metadata: metadata, sections: sections, defaults: defaults, styles: styles,
            characterStyles: characterStyles, numbering: numbering, sourceStyles: sourceStyles,
            sourcePackage: sourcePackage, sourceMetadata: sourceMetadata,
            sourceSections: sourceSections, sourceHasUnmodelledContent: sourceHasUnmodelledContent,
            sourceUnmodelledWarnings: sourceUnmodelledWarnings, odfStyleNames: odfStyleNames)
    }

    /// Computes the content statistics of the document.
    public func statistics() -> DocumentStatistics {
        DocumentMetrics.collect(self)
    }
}

extension PortableDocument {
    /// A short summary of the reader warnings for an actionable loss report (at most five, as in .NET).
    package var unmodelledContentDetails: String? {
        guard sourceHasUnmodelledContent, !sourceUnmodelledWarnings.isEmpty else { return nil }
        let summary = sourceUnmodelledWarnings.prefix(5).joined(separator: "; ")
        return sourceUnmodelledWarnings.count > 5 ? summary + "; …" : summary
    }
}

import RegletCore
import RegletFonts

/// Options for the DOCX writer. Deliberately kept small and optional.
public struct DocxWriteOptions {
    /// Default options.
    public static let `default` = DocxWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions
    /// Optional DOCX template. If set, the template's package is adopted,
    /// `word/document.xml` is patched and the placeholders are bound; styles of
    /// the template are preserved.
    public var template: DocumentTemplate?
    /// Editing protection written as `w:documentProtection` (phase AD, AD03).
    public var protection: DocxProtection
    /// Enables the automatic hyphenation of Word (phase AJ, BJ01): the document is written with
    /// `w:autoHyphenation`, so Word hyphenates with its own dictionary. The library itself does
    /// not hyphenate the text of a DOCX.
    public var autoHyphenation: Bool
    /// The distance between the word and the hyphen; the default is Word's 0.25 inch. Only used
    /// with `autoHyphenation`.
    public var hyphenationZone: Length?
    /// Names of bookmark ranges (a `Bookmark` with its `BookmarkEnd`) that stay editable for everyone
    /// while `protection` is on: they are wrapped in `w:permStart` and `w:permEnd`. A name without a
    /// bookmark range is reported and ignored.
    public var editableRanges: [String]
    /// Fonts to embed in the file: every style of the families the document uses that this collection
    /// holds is written obfuscated (`.odttf`) with `w:embedTrueTypeFonts`. Fonts whose licence forbids
    /// embedding are skipped and reported. Not applied to a document that adopts a source package.
    public var embeddedFonts: FontCollection?
    /// Optional digital signature (OF-E02): the finished package is signed with RSA and SHA-256.
    public var signature: DocxSignatureOptions?
    /// Optional encryption (OF-E01): the package becomes an agile-encrypted compound file (AES-256, SHA-512).
    public var encryption: DocxEncryptionOptions?
    /// Writes the package as one XML file (Flat OPC, Word's "Word XML Document", `.xml`; ADR-0053) instead of a ZIP
    /// package. Cannot be combined with `encryption` or `signature`.
    public var flatOpc: Bool

    public init(
        options: WriteOptions = WriteOptions(),
        template: DocumentTemplate? = nil,
        protection: DocxProtection = .none,
        autoHyphenation: Bool = false,
        hyphenationZone: Length? = nil,
        editableRanges: [String] = [],
        embeddedFonts: FontCollection? = nil,
        signature: DocxSignatureOptions? = nil,
        encryption: DocxEncryptionOptions? = nil,
        flatOpc: Bool = false
    ) {
        self.options = options
        self.template = template
        self.protection = protection
        self.autoHyphenation = autoHyphenation
        self.hyphenationZone = hyphenationZone
        self.editableRanges = editableRanges
        self.embeddedFonts = embeddedFonts
        self.signature = signature
        self.encryption = encryption
        self.flatOpc = flatOpc
    }

    /// Whether the options need the settings part patched, so a read document cannot be adopted unchanged.
    var requiresSettingsPatch: Bool { protection != .none || autoHyphenation }

    /// Behavior for unsupported features. Default is `.warn`.
    public var unsupportedContent: UnsupportedContentBehavior {
        get { options.unsupportedContent }
        set { options.unsupportedContent = newValue }
    }

    /// Behavior for characters that XML 1.0 does not allow. Default is `.replace`.
    public var invalidXmlCharacters: InvalidXmlCharacterBehavior {
        get { options.invalidXmlCharacters }
        set { options.invalidXmlCharacters = newValue }
    }

    /// Configurable resource and document limits.
    public var limits: ResourceLimits {
        get { options.limits }
        set { options.limits = newValue }
    }

    /// Whether `WriteResult.metrics` is collected.
    public var collectMetrics: Bool {
        get { options.collectMetrics }
        set { options.collectMetrics = newValue }
    }

    /// Whether a non-seekable target is written directly.
    public var streamNonSeekableOutput: Bool {
        get { options.streamNonSeekableOutput }
        set { options.streamNonSeekableOutput = newValue }
    }

    /// Optional progress receiver; the writer reports the completed sections.
    public var progress: ((WriteProgress) -> Void)? {
        get { options.progress }
        set { options.progress = newValue }
    }
}

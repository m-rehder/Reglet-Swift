import RegletCore
import RegletFonts

/// Options for the ODT writer. Deliberately kept small and optional.
public struct OdtWriteOptions {
    /// Standard options.
    public static let `default` = OdtWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions
    /// Optional ODT template. If set, the template's package is adopted,
    /// `content.xml` is patched and the placeholders are bound; named styles and
    /// page design of the template are preserved.
    public var template: DocumentTemplate?
    /// Fonts to embed in the file: every style of the families the document uses that this
    /// collection holds is written to `Fonts/` and declared with `svg:font-face-uri`. Fonts whose
    /// licence forbids embedding are skipped and reported.
    public var embeddedFonts: FontCollection?
    /// Optional digital signature (OF-E02): the finished package is signed with RSA and SHA-256.
    public var signature: OdtSignatureOptions?
    /// Optional encryption (OF-E05): every entry but `mimetype` and the manifest is encrypted. Not
    /// deterministic (random salt and IV); cannot be combined with a template.
    public var encryption: OdtEncryptionOptions?
    /// Writes `fo:hyphenate="true"` into the default paragraph style, so the reader's office suite
    /// hyphenates with its own dictionary. The library itself does not hyphenate the text of an ODT.
    public var autoHyphenation: Bool

    public init(
        options: WriteOptions = WriteOptions(),
        template: DocumentTemplate? = nil,
        embeddedFonts: FontCollection? = nil,
        signature: OdtSignatureOptions? = nil,
        encryption: OdtEncryptionOptions? = nil,
        autoHyphenation: Bool = false
    ) {
        self.autoHyphenation = autoHyphenation
        self.options = options
        self.template = template
        self.embeddedFonts = embeddedFonts
        self.signature = signature
        self.encryption = encryption
    }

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

import RegletCore
import RegletFonts

/// An embedded attachment for PDF/A-3 (phase R, R03).
public struct PdfAttachment: Hashable, Sendable {
    /// File name in the PDF (also as a Unicode name).
    public var name: String
    /// Attachment data.
    public var data: [UInt8]
    /// MIME type (e.g. `text/plain`).
    public var mimeType: String
    /// Optional description.
    public var description: String?
    /// Relationship to the document (`AFRelationship`, e.g. `Data`, `Source`).
    public var relationship: String

    public init(
        name: String,
        data: [UInt8],
        mimeType: String = "application/octet-stream",
        description: String? = nil,
        relationship: String = "Data"
    ) {
        self.name = name
        self.data = data
        self.mimeType = mimeType
        self.description = description
        self.relationship = relationship
    }
}

/// Base for the PDF writer options. Deliberately kept small and optional.
public struct PdfWriteOptions {
    /// Default options.
    public static let `default` = PdfWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions
    /// Optional caller-provided TrueType fonts (font family → bytes), one file per
    /// family. If a text run's family is contained, the font is embedded (Unicode);
    /// bold and italic are produced synthetically. For real bold/italic files use
    /// `fontCollection`. Without a matching font a default font with WinAnsi is used.
    public var fonts: [String: [UInt8]]?
    /// Optional font collection with styles per family (normal, bold, italic,
    /// bold-italic). For a text run the matching style is embedded; only missing
    /// attributes are simulated synthetically. Is merged with `fonts`; a family may
    /// appear in only one of the two specifications.
    public var fontCollection: FontCollection?
    /// Optional page template: headers/footers, watermark and page frame.
    public var pageTemplate: PageTemplate?
    /// Desired PDF/A conformance (phase R). Default: `.none`.
    public var pdfA: PdfAConformance
    /// Claims PDF/UA-1 (ISO 14289-1) in the XMP metadata, which needs every font embedded: give the fonts in
    /// `fontCollection` or `fonts`. Text in a standard font (Helvetica, Times, Courier), which cannot be embedded,
    /// leaves the claim out with a warning. Warns about a missing title or language and images without alternative
    /// text. Default: `false`.
    public var pdfUA: Bool
    /// Optional attachments (phase R, R03). Require PDF/A-3 (or no PDF/A); with
    /// PDF/A-2 the writer raises an `invalidArgument` error.
    public var attachments: [PdfAttachment]?
    /// Optional ICC output profile for PDF/A. If missing, a minimal bundled sRGB
    /// profile is used.
    public var iccProfile: [UInt8]?
    /// Optional encryption (phase AD, AD02): standard security handler with
    /// AES-256-CBC (R6). The output is then not deterministic (random IVs).
    /// Encryption cannot be combined with PDF/A.
    public var encryption: PdfEncryptionOptions?
    /// Optional hyphenation patterns (phase AJ, BJ01). With patterns the writer breaks the words
    /// at the allowed positions and draws the hyphen; without them only the soft hyphens (U+00AD)
    /// in the text are break opportunities. The library ships no dictionary.
    public var hyphenation: HyphenationPatterns?
    /// Optional digital signature (phase BJ, BJ02): the document is signed with RSA and SHA-256.
    /// A signed document cannot be encrypted.
    public var signature: PdfSignatureOptions?
    /// Optional non-link annotations (OF-F01): sticky notes, highlights, stamps and free text
    /// boxes. An annotation whose page does not exist is reported and skipped.
    public var annotations: [PdfAnnotation]?
    /// How the comments of the document are written (ADR-0026); `.none` by default.
    public var comments: PdfCommentMode
    /// Which state of the tracked changes the PDF shows (ADR-0027); `.final` by default.
    public var revisions: PdfRevisionMode
    /// Applies the embedded fonts' kerning (the OpenType `kern` feature); true by default. False sets
    /// every glyph at its advance width, as PDFsharp and MigraDoc do. A run's `TextRun.kerning`
    /// threshold still turns it off below that size.
    public var kerning = true
    /// Applies the embedded fonts' standard ligatures (the OpenType `liga` feature, such as "fi"); true
    /// by default. The forms Arabic requires stay.
    public var ligatures = true

    public init(
        options: WriteOptions = WriteOptions(),
        fonts: [String: [UInt8]]? = nil,
        fontCollection: FontCollection? = nil,
        pageTemplate: PageTemplate? = nil,
        pdfA: PdfAConformance = .none,
        pdfUA: Bool = false,
        attachments: [PdfAttachment]? = nil,
        iccProfile: [UInt8]? = nil,
        encryption: PdfEncryptionOptions? = nil,
        hyphenation: HyphenationPatterns? = nil,
        signature: PdfSignatureOptions? = nil,
        annotations: [PdfAnnotation]? = nil,
        comments: PdfCommentMode = .none,
        revisions: PdfRevisionMode = .final
    ) {
        self.options = options
        self.fonts = fonts
        self.fontCollection = fontCollection
        self.pageTemplate = pageTemplate
        self.pdfA = pdfA
        self.pdfUA = pdfUA
        self.attachments = attachments
        self.iccProfile = iccProfile
        self.encryption = encryption
        self.hyphenation = hyphenation
        self.signature = signature
        self.annotations = annotations
        self.comments = comments
        self.revisions = revisions
    }

    /// Behavior for unsupported features. Default is `.warn`.
    public var unsupportedContent: UnsupportedContentBehavior {
        get { options.unsupportedContent }
        set { options.unsupportedContent = newValue }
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

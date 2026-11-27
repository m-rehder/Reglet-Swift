import Foundation

/// Fluent builder for a `PortableDocument`. It collects metadata, page settings
/// and blocks and produces in `build()` a validated, immutable document.
public final class PortableDocumentBuilder {
    private var blocks: [Block] = []
    private var numbering: [NumberingDefinition] = []
    private var listCount = 0
    private var metadata = DocumentMetadata()
    private var defaults = DocumentDefaults.default
    private var pageSize = PageSize.a4
    private var margins = PageMargins.normal
    private var orientation: PageOrientation = .portrait
    private var lineNumbering: LineNumbering?

    public init() {}

    /// Sets document metadata; unspecified values remain.
    @discardableResult
    public func metadata(
        title: String? = nil,
        author: String? = nil,
        subject: String? = nil,
        keywords: [String]? = nil,
        language: String? = nil,
        created: Date? = nil
    ) -> PortableDocumentBuilder {
        metadata = DocumentMetadata(
            title: title ?? metadata.title,
            author: author ?? metadata.author,
            creator: metadata.creator,
            subject: subject ?? metadata.subject,
            keywords: keywords ?? metadata.keywords,
            language: language ?? metadata.language,
            created: created ?? metadata.created
        )
        return self
    }

    /// Sets the document-wide default values (default style).
    @discardableResult
    public func defaults(_ defaults: DocumentDefaults) -> PortableDocumentBuilder {
        self.defaults = defaults
        return self
    }

    /// Sets paper size, margins and orientation.
    /// - Throws: if the page margins leave no content area.
    @discardableResult
    public func page(
        size: PageSize,
        margins: PageMargins? = nil,
        orientation: PageOrientation = .portrait,
        lineNumbering: LineNumbering? = nil
    ) throws -> PortableDocumentBuilder {
        let selectedMargins = margins ?? self.margins
        let pageWidth = orientation == .landscape ? size.height.points : size.width.points
        let pageHeight = orientation == .landscape ? size.width.points : size.height.points
        guard selectedMargins.left.points + selectedMargins.right.points < pageWidth,
              selectedMargins.top.points + selectedMargins.bottom.points < pageHeight else {
            throw RegletError.invalidArgument("The page margins leave no content area.")
        }
        pageSize = size
        self.margins = selectedMargins
        self.orientation = orientation
        self.lineNumbering = lineNumbering
        return self
    }

    /// Adds a heading of level 1–6.
    /// - Throws: if the level is outside 1–6.
    @discardableResult
    public func heading(_ text: String, level: Int = 1) throws -> PortableDocumentBuilder {
        guard (1...6).contains(level), let levelEnum = HeadingLevel(rawValue: level) else {
            throw RegletError.invalidArgument(
                "Heading level must be between 1 and 6.")
        }
        blocks.append(Heading(levelEnum, inlines: [TextRun(text: text)]))
        return self
    }

    /// Adds a heading block.
    @discardableResult
    public func heading(_ heading: Heading) -> PortableDocumentBuilder {
        blocks.append(heading)
        return self
    }

    /// Adds a paragraph from plain text.
    @discardableResult
    public func paragraph(_ text: String) -> PortableDocumentBuilder {
        blocks.append(Paragraph(TextRun(text: text)))
        return self
    }

    /// Adds a paragraph via the paragraph builder.
    @discardableResult
    public func paragraph(
        _ configure: (inout ParagraphBuilder) throws -> Void
    ) throws -> PortableDocumentBuilder {
        var builder = ParagraphBuilder()
        try configure(&builder)
        blocks.append(builder.build())
        return self
    }

    /// Adds a paragraph block.
    @discardableResult
    public func paragraph(_ paragraph: Paragraph) -> PortableDocumentBuilder {
        blocks.append(paragraph)
        return self
    }

    /// Adds a bullet list.
    @discardableResult
    public func bulletList(_ items: String...) -> PortableDocumentBuilder {
        addList(.bullet, items)
    }

    /// Adds a numbered list.
    @discardableResult
    public func numberedList(_ items: String...) -> PortableDocumentBuilder {
        addList(.number, items)
    }

    /// Adds a bullet list from an array of item texts.
    @discardableResult
    public func bulletList(_ items: [String]) -> PortableDocumentBuilder {
        addList(.bullet, items)
    }

    /// Adds a numbered list from an array of item texts.
    @discardableResult
    public func numberedList(_ items: [String]) -> PortableDocumentBuilder {
        addList(.number, items)
    }

    /// Adds numbering definitions that lists can reference by name. `bulletList` and
    /// `numberedList` create one definition per call, so they restart their numbering; a
    /// definition added here lets several lists continue each other.
    @discardableResult
    public func numbering(_ definitions: NumberingDefinition...) -> PortableDocumentBuilder {
        numbering.append(contentsOf: definitions)
        return self
    }

    /// Adds a list that uses a numbering definition added via `numbering(_:)`. Several such
    /// lists continue each other.
    /// - Throws: if the name is not a valid NCName.
    @discardableResult
    public func list(_ numberingName: String, _ items: String...) throws -> PortableDocumentBuilder {
        blocks.append(try ListBlock(
            numberingName: numberingName, items: items.map { ListItem(Paragraph(TextRun(text: $0))) }))
        return self
    }

    /// Adds a list block.
    @discardableResult
    public func list(_ list: ListBlock) -> PortableDocumentBuilder {
        blocks.append(list)
        return self
    }

    /// Adds a table via the table builder.
    @discardableResult
    public func table(
        _ configure: (inout TableBuilder) throws -> Void
    ) throws -> PortableDocumentBuilder {
        var builder = TableBuilder()
        try configure(&builder)
        blocks.append(try builder.build())
        return self
    }

    /// Adds a table block.
    @discardableResult
    public func table(_ table: TableBlock) -> PortableDocumentBuilder {
        blocks.append(table)
        return self
    }

    /// Adds an image.
    /// - Throws: if the data is not a valid image of the given media type.
    @discardableResult
    public func image(
        _ data: [UInt8],
        mediaType: ImageMediaType,
        altText: String? = nil,
        width: Length? = nil,
        height: Length? = nil,
        scaleMode: ImageScaleMode = .original
    ) throws -> PortableDocumentBuilder {
        let image = try ImageBlock(
            data, mediaType: mediaType,
            altText: altText, width: width, height: height, scaleMode: scaleMode
        )
        let info = try ImageMetadataReader.read(data: data, mediaType: mediaType)
        guard info.pixelWidth > 0, info.pixelHeight > 0 else {
            throw RegletError.image("Image width and height must be positive.")
        }
        blocks.append(image)
        return self
    }

    /// Adds an image block.
    @discardableResult
    public func image(_ image: ImageBlock) -> PortableDocumentBuilder {
        blocks.append(image)
        return self
    }

    /// Adds a manual page break.
    @discardableResult
    public func pageBreak() -> PortableDocumentBuilder {
        blocks.append(PageBreak())
        return self
    }

    /// Creates the validated, immutable document.
    /// - Throws: if a section or the document is invalid.
    public func build() throws -> PortableDocument {
        let section = try Section(
            blocks: blocks,
            pageSize: pageSize,
            orientation: orientation,
            margins: margins,
            lineNumbering: lineNumbering
        )
        return try PortableDocument(metadata, sections: [section], defaults: defaults, numbering: numbering)
    }

    private func addList(_ kind: ListKind, _ items: [String]) -> PortableDocumentBuilder {
        let listItems = items.map { item in
            ListItem(Paragraph(TextRun(text: item)))
        }
        listCount += 1
        let name = "Numbering\(listCount)"
        numbering.append(try! NumberingDefinition(name: name, levels: [try! NumberingLevel(kind: kind)]))
        blocks.append(try! ListBlock(numberingName: name, items: listItems))
        return self
    }
}

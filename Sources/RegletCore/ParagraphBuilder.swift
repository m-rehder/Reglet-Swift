/// Fluent builder for a paragraph.
public final class ParagraphBuilder {
    private var inlines: [Inline] = []
    private var style: ParagraphStyle = .default

    init() {}

    /// Appends a normal text run.
    @discardableResult
    public func text(_ text: String) -> ParagraphBuilder {
        add(TextRun(text: text))
    }

    /// Appends a bold text run.
    @discardableResult
    public func bold(_ text: String) -> ParagraphBuilder {
        add(try! TextRun(text: text, bold: true))
    }

    /// Appends an italic text run.
    @discardableResult
    public func italic(_ text: String) -> ParagraphBuilder {
        add(try! TextRun(text: text, italic: true))
    }

    /// Appends an underlined text run.
    @discardableResult
    public func underline(_ text: String) -> ParagraphBuilder {
        add(try! TextRun(text: text, underline: true))
    }

    /// Appends a text run with freely choosable formatting.
    /// - Throws: `RegletError.invalidArgument` if the font size is not positive or the font family is blank.
    @discardableResult
    public func span(
        _ text: String,
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        color: Color? = nil,
        fontSize: Length? = nil,
        fontFamily: String? = nil
    ) throws -> ParagraphBuilder {
        add(try TextRun(
            text: text, bold: bold, italic: italic, underline: underline,
            fontFamily: fontFamily, fontSize: fontSize, color: color
        ))
    }

    /// Appends a finished text run with full formatting.
    @discardableResult
    public func run(_ run: TextRun) -> ParagraphBuilder {
        add(run)
    }

    /// Appends an arbitrary inline element.
    @discardableResult
    public func inline(_ inline: Inline) -> ParagraphBuilder {
        add(inline)
    }

    /// Sets the horizontal alignment.
    @discardableResult
    public func alignment(_ alignment: TextAlignment) -> ParagraphBuilder {
        style = style.with(alignment: alignment)
        return self
    }

    /// Sets the spacing before the paragraph.
    /// - Throws: if the spacing is negative.
    @discardableResult
    public func spaceBefore(_ length: Length) throws -> ParagraphBuilder {
        style = try style.with(spaceBefore: length)
        return self
    }

    /// Sets the spacing after the paragraph.
    /// - Throws: if the spacing is negative.
    @discardableResult
    public func spaceAfter(_ length: Length) throws -> ParagraphBuilder {
        style = try style.with(spaceAfter: length)
        return self
    }

    /// Sets the left indent.
    @discardableResult
    public func leftIndent(_ length: Length) -> ParagraphBuilder {
        style = style.with(leftIndent: length)
        return self
    }

    /// Sets the right indent.
    @discardableResult
    public func rightIndent(_ length: Length) -> ParagraphBuilder {
        style = style.with(rightIndent: length)
        return self
    }

    /// Sets a complete paragraph style.
    @discardableResult
    public func style(_ style: ParagraphStyle) -> ParagraphBuilder {
        self.style = style
        return self
    }

    /// Creates the paragraph.
    public func build() -> Paragraph {
        Paragraph(inlines: inlines, style: style)
    }

    private func add(_ inline: Inline) -> ParagraphBuilder {
        inlines.append(inline)
        return self
    }
}

/// Fluent builder for a table.
public final class TableBuilder {
    private var rows: [TableRow] = []
    private var columnWidths: [Length]?

    init() {}

    /// Adds a header row with the specified cell texts.
    @discardableResult
    public func header(_ cells: String...) -> TableBuilder {
        addRow(cells, isHeader: true)
    }

    /// Adds a data row with the specified cell texts.
    @discardableResult
    public func row(_ cells: String...) -> TableBuilder {
        addRow(cells, isHeader: false)
    }

    /// Adds a header row from an array of cell texts.
    @discardableResult
    public func header(_ cells: [String]) -> TableBuilder {
        addRow(cells, isHeader: true)
    }

    /// Adds a data row from an array of cell texts.
    @discardableResult
    public func row(_ cells: [String]) -> TableBuilder {
        addRow(cells, isHeader: false)
    }

    /// Adds a row with fully configured cells.
    @discardableResult
    public func row(_ cells: [TableCell], isHeader: Bool = false) throws -> TableBuilder {
        rows.append(try TableRow(cells: cells, isHeader: isHeader))
        return self
    }

    /// Sets optional column widths.
    @discardableResult
    public func columnWidths(_ widths: [Length]) -> TableBuilder {
        columnWidths = widths
        return self
    }

    /// Creates the table.
    /// - Throws: if the column widths are invalid.
    public func build() throws -> TableBlock {
        try TableBlock(rows: rows, columnWidths: columnWidths)
    }

    private func addRow(_ cells: [String], isHeader: Bool) -> TableBuilder {
        rows.append(
            try! TableRow(cells: cells.map { TableCell($0) }, isHeader: isHeader)
        )
        return self
    }
}

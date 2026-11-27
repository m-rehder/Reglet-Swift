import Foundation
import RegletCore

/// A single difference between two content models, with its path.
struct ModelDifference: CustomStringConvertible {
    let path: String
    let expected: String
    let actual: String

    var description: String { "\(path): expected \(expected), actual \(actual)" }
}

/// AF01: canonical, deep comparison of two `PortableDocument` models. Walks the
/// public model surface (every block, inline, style and metadata field) and
/// reports differences per path. Lives in the test project; the library stays
/// reflection-free.
enum DocumentComparer {
    /// Returns the differences between two models; empty means semantically equal.
    static func compare(_ expected: PortableDocument, _ actual: PortableDocument) -> [ModelDifference] {
        let left = toDictionary(expected)
        let right = toDictionary(actual)
        let paths = Set(left.keys).union(right.keys).sorted()

        var differences: [ModelDifference] = []
        for path in paths {
            let lhs = left[path] ?? "<missing>"
            let rhs = right[path] ?? "<missing>"
            if lhs != rhs {
                differences.append(ModelDifference(path: path, expected: lhs, actual: rhs))
            }
        }
        return differences
    }

    /// Canonical, culture-independent dump of a model (one `path = value` per line).
    static func describe(_ document: PortableDocument) -> String {
        flatten(document).map { "\($0.path) = \($0.value)" }.joined(separator: "\n")
    }

    // MARK: - Flattening

    private struct Entry {
        let path: String
        let value: String
    }

    private static func toDictionary(_ document: PortableDocument) -> [String: String] {
        // DOCX and ODT do not carry the numbering name; the reader derives it from the numbering
        // id or the list style. Names are therefore compared by their position in the definition
        // list, not literally.
        var index: [String: Int] = [:]
        for (position, definition) in document.numbering.enumerated() { index[definition.name] = position }
        var entries: [String: String] = [:]
        for entry in flatten(document) {
            let isName = entry.path.hasSuffix(".NumberingName")
                || (entry.path.hasPrefix("Document.Numbering[") && entry.path.hasSuffix("].Name"))
            if isName, let position = index[entry.value.trimmingCharacters(in: CharacterSet(charactersIn: "'"))] {
                entries[entry.path] = quote("#\(position)")
            } else {
                entries[entry.path] = entry.value
            }
        }
        return entries
    }

    private static func flatten(_ document: PortableDocument) -> [Entry] {
        var output: [Entry] = []
        walkMetadata(document.metadata, "Document.Metadata", &output)
        walkDefaults(document.defaults, "Document.Defaults", &output)
        for (index, style) in document.styles.enumerated() {
            walkParagraphStyle(style, "Document.Styles[\(index)]", &output)
        }
        for (index, definition) in document.numbering.enumerated() {
            let base = "Document.Numbering[\(index)]"
            add(&output, "\(base).Name", quote(definition.name))
            for (levelIndex, level) in definition.levels.enumerated() {
                let path = "\(base).Levels[\(levelIndex)]"
                add(&output, "\(path).Kind", "\(level.kind)")
                add(&output, "\(path).Format", "\(level.format)")
                add(&output, "\(path).Start", "\(level.start)")
                addOptional(&output, "\(path).NumberColor", level.numberColor?.description)
                add(&output, "\(path).NumberBold", "\(level.numberBold)")
            }
        }
        for (index, section) in document.sections.enumerated() {
            walkSection(section, "Document.Sections[\(index)]", &output)
        }
        return output
    }

    private static func add(_ output: inout [Entry], _ path: String, _ value: String) {
        output.append(Entry(path: path, value: value))
    }

    private static func addOptional(_ output: inout [Entry], _ path: String, _ value: String?) {
        output.append(Entry(path: path, value: value ?? "null"))
    }

    private static func walkMetadata(
        _ metadata: DocumentMetadata, _ path: String, _ output: inout [Entry]
    ) {
        add(&output, "\(path).Title", quote(metadata.title))
        add(&output, "\(path).Author", quote(metadata.author))
        add(&output, "\(path).Subject", quote(metadata.subject))
        add(&output, "\(path).Language", quote(metadata.language))
        addOptional(&output, "\(path).Keywords", metadata.keywords.map { $0.joined(separator: ",") })
        addOptional(&output, "\(path).Created", metadata.created.map(formatDate))
        addOptional(&output, "\(path).CustomProperties", describeMap(metadata.customProperties))
        addOptional(&output, "\(path).Variables", describeMap(metadata.variables))
    }

    private static func walkDefaults(
        _ defaults: DocumentDefaults, _ path: String, _ output: inout [Entry]
    ) {
        add(&output, "\(path).FontFamily", quote(defaults.fontFamily))
        add(&output, "\(path).FontSize", number(defaults.fontSize.points))
        add(&output, "\(path).TextColor", defaults.textColor.description)
        walkParagraphStyle(defaults.paragraphStyle, "\(path).ParagraphStyle", &output)
    }

    private static func walkSection(_ section: Section, _ path: String, _ output: inout [Entry]) {
        add(&output, "\(path).PageSize.Width", number(section.pageSize.width.points))
        add(&output, "\(path).PageSize.Height", number(section.pageSize.height.points))
        add(&output, "\(path).Orientation", "\(section.orientation)")
        add(&output, "\(path).Margins.Top", number(section.margins.top.points))
        add(&output, "\(path).Margins.Right", number(section.margins.right.points))
        add(&output, "\(path).Margins.Bottom", number(section.margins.bottom.points))
        add(&output, "\(path).Margins.Left", number(section.margins.left.points))
        addOptional(&output, "\(path).PageNumberStart", section.pageNumberStart.map { "\($0)" })
        addOptional(&output, "\(path).TextColumns", section.textColumns.map { "\($0)" })
        walkHeaderFooter(section.header, "\(path).Header", &output)
        walkHeaderFooter(section.footer, "\(path).Footer", &output)
        walkHeaderFooter(section.firstHeader, "\(path).FirstHeader", &output)
        walkHeaderFooter(section.firstFooter, "\(path).FirstFooter", &output)
        walkHeaderFooter(section.evenHeader, "\(path).EvenHeader", &output)
        walkHeaderFooter(section.evenFooter, "\(path).EvenFooter", &output)
        walkBlocks(section.blocks, "\(path).Blocks", &output)
    }

    private static func walkHeaderFooter(
        _ headerFooter: HeaderFooter?, _ path: String, _ output: inout [Entry]
    ) {
        guard let headerFooter else {
            add(&output, path, "null")
            return
        }
        walkBlocks(headerFooter.blocks, "\(path).Blocks", &output)
    }

    private static func walkBlocks(_ blocks: [Block], _ path: String, _ output: inout [Entry]) {
        for (index, block) in blocks.enumerated() {
            let base = "\(path)[\(index)](\(typeName(block)))"
            switch block {
            case let paragraph as Paragraph:
                walkParagraphStyle(paragraph.style, "\(base).Style", &output)
                walkInlines(paragraph.inlines, "\(base).Inlines", &output)
            case let heading as Heading:
                add(&output, "\(base).Level", "\(heading.level)")
                walkParagraphStyle(heading.style, "\(base).Style", &output)
                walkInlines(heading.inlines, "\(base).Inlines", &output)
            case let list as ListBlock:
                add(&output, "\(base).NumberingName", quote(list.numberingName))
                add(&output, "\(base).NestingLevel", "\(list.nestingLevel)")
                for (itemIndex, item) in list.items.enumerated() {
                    walkBlocks(item.blocks, "\(base).Items[\(itemIndex)].Blocks", &output)
                }
            case let table as TableBlock:
                walkTable(table, base, &output)
            case let image as ImageBlock:
                add(&output, "\(base).MediaType", "\(image.mediaType)")
                add(&output, "\(base).AltText", quote(image.altText))
                addOptional(&output, "\(base).Width", image.width.map { number($0.points) })
                addOptional(&output, "\(base).Height", image.height.map { number($0.points) })
                add(&output, "\(base).ScaleMode", "\(image.scaleMode)")
                add(&output, "\(base).Wrap", "\(image.wrap)")
                add(&output, "\(base).DataLength", "\(image.data.count)")
                add(&output, "\(base).DataHash", hash(image.data))
            case let toc as TableOfContents:
                add(&output, "\(base).Title", quote(toc.title))
                add(&output, "\(base).MaxLevel", "\(toc.maxLevel)")
            default:
                break
            }
        }
    }

    private static func walkTable(_ table: TableBlock, _ base: String, _ output: inout [Entry]) {
        addOptional(&output, "\(base).ColumnWidths",
            table.columnWidths.map { $0.map { number($0.points) }.joined(separator: ",") })
        add(&output, "\(base).Border", describeBorder(table.border))
        addOptional(&output, "\(base).CellPadding", table.cellPadding.map { number($0.points) })
        addOptional(&output, "\(base).WidthPercent", table.widthPercent.map { number($0) })
        if let style = table.style {
            add(&output, "\(base).Style.Name", quote(style.name))
            add(&output, "\(base).Style.Border", describeBorder(style.border))
            addOptional(&output, "\(base).Style.CellPadding", style.cellPadding.map { number($0.points) })
            addOptional(&output, "\(base).Style.HeaderBackground", style.headerBackground?.description)
            addOptional(&output, "\(base).Style.BandBackground", style.bandBackground?.description)
            addOptional(&output, "\(base).Style.FirstColumnBackground", style.firstColumnBackground?.description)
            addOptional(&output, "\(base).Style.LastColumnBackground", style.lastColumnBackground?.description)
            addOptional(&output, "\(base).Style.LastRowBackground", style.lastRowBackground?.description)
        } else {
            add(&output, "\(base).Style", "null")
        }

        for (rowIndex, row) in table.rows.enumerated() {
            let rowPath = "\(base).Rows[\(rowIndex)]"
            add(&output, "\(rowPath).IsHeader", row.isHeader ? "true" : "false")
            addOptional(&output, "\(rowPath).Height", row.height.map { number($0.points) })
            add(&output, "\(rowPath).HeightRule", "\(row.heightRule)")
            for (cellIndex, cell) in row.cells.enumerated() {
                let cellPath = "\(rowPath).Cells[\(cellIndex)]"
                add(&output, "\(cellPath).Alignment", "\(cell.alignment)")
                add(&output, "\(cellPath).VerticalAlignment", "\(cell.verticalAlignment)")
                add(&output, "\(cellPath).ColumnSpan", "\(cell.columnSpan)")
                add(&output, "\(cellPath).RowSpan", "\(cell.rowSpan)")
                addOptional(&output, "\(cellPath).Background", cell.background?.description)
                addOptional(&output, "\(cellPath).Padding", cell.padding.map { number($0.points) })
                add(&output, "\(cellPath).Borders", describeBorders(cell.borders))
                walkBlocks(cell.blocks, "\(cellPath).Blocks", &output)
            }
        }
    }

    private static func walkInlines(_ inlines: [Inline], _ path: String, _ output: inout [Entry]) {
        for (index, inline) in inlines.enumerated() {
            let base = "\(path)[\(index)](\(typeName(inline)))"
            switch inline {
            case let run as TextRun:
                add(&output, "\(base).Text", quote(run.text))
                add(&output, "\(base).Bold", String(describing: run.bold))
                add(&output, "\(base).Italic", String(describing: run.italic))
                add(&output, "\(base).Underline", String(describing: run.underline))
                add(&output, "\(base).UnderlineStyle", String(describing: run.underlineStyle))
                addOptional(&output, "\(base).UnderlineColor", run.underlineColor?.description)
                add(&output, "\(base).Strikethrough", String(describing: run.strikethrough))
                add(&output, "\(base).Baseline", String(describing: run.baseline))
                add(&output, "\(base).AllCaps", String(describing: run.allCaps))
                add(&output, "\(base).SmallCaps", String(describing: run.smallCaps))
                addOptional(&output, "\(base).Background", run.background?.description)
                addOptional(&output, "\(base).Highlight", run.highlight?.description)
                addOptional(&output, "\(base).Kerning", run.kerning.map { number($0.points) })
                addOptional(&output, "\(base).CharacterSpacing", run.characterSpacing.map { number($0.points) })
                addOptional(&output, "\(base).HorizontalScaling", run.horizontalScaling.map { number($0) })
                addOptional(&output, "\(base).Position", run.position.map { number($0.points) })
                add(&output, "\(base).FontFamily", quote(run.fontFamily))
                addOptional(&output, "\(base).FontSize", run.fontSize.map { number($0.points) })
                add(&output, "\(base).Hidden", String(describing: run.hidden))
                addOptional(&output, "\(base).Color", run.color?.description)
            case let hyperlink as Hyperlink:
                add(&output, "\(base).Target", quote(hyperlink.target))
                walkInlines(hyperlink.inlines, "\(base).Inlines", &output)
            case let bookmark as Bookmark:
                add(&output, "\(base).Name", quote(bookmark.name))
            case let note as Footnote:
                add(&output, "\(base).Kind", "\(note.kind)")
                walkBlocks(note.blocks, "\(base).Blocks", &output)
            case let field as DocPropertyField:
                add(&output, "\(base).Name", quote(field.name))
            case let field as DocVariableField:
                add(&output, "\(base).Name", quote(field.name))
            case let field as PageRefField:
                add(&output, "\(base).BookmarkName", quote(field.bookmarkName))
            case let field as DateField:
                addOptional(&output, "\(base).Value", field.value.map(formatDate))
            default:
                break
            }
        }
    }

    private static func walkParagraphStyle(
        _ style: ParagraphStyle, _ path: String, _ output: inout [Entry]
    ) {
        add(&output, "\(path).StyleName", quote(style.styleName))
        add(&output, "\(path).Alignment", String(describing: style.alignment))
        add(&output, "\(path).SpaceBefore", number((style.spaceBefore ?? .zero).points))
        add(&output, "\(path).SpaceAfter", number((style.spaceAfter ?? .zero).points))
        add(&output, "\(path).LeftIndent", number((style.leftIndent ?? .zero).points))
        add(&output, "\(path).RightIndent", number((style.rightIndent ?? .zero).points))
        add(&output, "\(path).FirstLineIndent", number((style.firstLineIndent ?? .zero).points))
        if let lineSpacing = style.lineSpacing {
            add(&output, "\(path).LineSpacing.Rule", "\(lineSpacing.rule)")
            add(&output, "\(path).LineSpacing.Factor", number(lineSpacing.factor))
            add(&output, "\(path).LineSpacing.Height", number(lineSpacing.height.points))
        } else {
            add(&output, "\(path).LineSpacing", "null")
        }
        add(&output, "\(path).Borders", describeBorders(style.borders))
        addOptional(&output, "\(path).Background", style.background?.description)
        add(&output, "\(path).KeepWithNext", String(describing: style.keepWithNext))
        add(&output, "\(path).KeepTogether", String(describing: style.keepTogether))
        add(&output, "\(path).PageBreakBefore", String(describing: style.pageBreakBefore))
        addOptional(&output, "\(path).TabStops", style.tabStops.map { stops in
            stops.map { "\($0.alignment)@\(number($0.position.points)):\($0.leader)" }
                .joined(separator: ",")
        })
        add(&output, "\(path).RightToLeft", String(describing: style.rightToLeft))
    }

    // MARK: - Value formatting

    private static func describeBorder(_ border: ParagraphBorder?) -> String {
        guard let border else { return "null" }
        return "\(border.style):\(number(border.width.points)):\(border.color.description)"
    }

    private static func describeBorders(_ borders: ParagraphBorders?) -> String {
        guard let borders else { return "null" }
        return [
            describeBorder(borders.top), describeBorder(borders.right),
            describeBorder(borders.bottom), describeBorder(borders.left),
        ].joined(separator: "|")
    }

    private static func describeMap(_ map: [String: String]?) -> String? {
        guard let map else { return nil }
        return map.keys.sorted().map { "\($0)=\(map[$0]!)" }.joined(separator: ";")
    }

    private static func typeName(_ value: Any) -> String {
        String(describing: type(of: value))
    }

    private static func quote(_ value: String?) -> String {
        guard let value else { return "null" }
        return "'" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t") + "'"
    }

    /// Formats a number like the .NET `"0.######"` (trailing zeros trimmed).
    private static func number(_ value: Double) -> String {
        guard value.isFinite else { return "\(value)" }
        if value == 0 { return "0" }
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func formatDate(_ value: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        return formatter.string(from: value)
    }

    private static func hash(_ data: [UInt8]) -> String {
        // A cheap, deterministic content marker (the tests only need equality).
        var value: UInt64 = 1469598103934665603
        for byte in data {
            value = (value ^ UInt64(byte)) &* 1099511628211
        }
        return "fnv1a:\(String(value, radix: 16))(\(data.count))"
    }
}

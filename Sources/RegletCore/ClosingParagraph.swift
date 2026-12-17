/// The empty paragraph Word needs where a body, a section or a band does not end with one (after a table, for
/// example). Without it Word adds a paragraph in the default formatting when it opens the file, which can push a full
/// page onto a new one. The DOCX writer writes it as small as Word allows; the PDF sets the same height, so both count
/// the same pages.
package enum ClosingParagraph {
    /// The line height of the paragraph in twips (`w:line="1" w:lineRule="exact"`).
    package static let lineTwips = 1

    /// The height of the paragraph in points.
    package static let height = Double(lineTwips) / 20

    /// Whether the last-written element of these blocks is a `w:p`. In the header/footer area, breaks, diagrams,
    /// equations, charts and embedded objects are not written.
    package static func endsWithParagraph(_ blocks: [Block], inBand: Bool) -> Bool {
        guard let last = blocks.last else { return false }
        switch last {
        case is Paragraph, is Heading:
            return true
        case is ImageBlock, is DrawingShape, is FormField:
            return true
        case let area as PositionedArea where area.wrap != .none:
            return true
        // Written as field paragraphs, the last one closing the field.
        case is TableOfContents, is TableOfFigures, is AlphabeticalIndex:
            return true
        // Written as a paragraph in the body only; in a band they are left out.
        case is Diagram, is PositionedArea, is Equation, is Chart, is EmbeddedObject, is PageBreak, is ColumnBreak:
            return !inBand
        case let list as ListBlock where !list.items.isEmpty:
            let lastBlocks = list.items[list.items.count - 1].blocks
            return !lastBlocks.contains { $0 is Paragraph } || endsWithParagraph(lastBlocks, inBand: inBand)
        default:
            return false
        }
    }
}

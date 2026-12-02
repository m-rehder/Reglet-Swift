import Foundation
import RegletCore

/// ADR-0030: the shapes a diagram is written with in ODT. A diagram wider than its place (the text area, a table cell)
/// is shrunk with its text (`DiagramLayout.scale`); the style collectors and the content writer ask here so that they
/// see the same runs and paragraphs. Mirrors the .NET `OdtDiagrams`.
enum OdtDiagrams {
    @TaskLocal static var current: [ObjectIdentifier: [PlacedShape]]?

    /// The shapes to write for a diagram: shrunk to its place while a write is running, else its own.
    static func shapes(_ diagram: ShapeGroup) -> [PlacedShape] {
        current?[ObjectIdentifier(diagram)] ?? diagram.shapes
    }

    /// Works out the place of every diagram of the document and runs the write with it.
    static func use<R>(_ document: PortableDocument, _ operation: () throws -> R) throws -> R {
        var map: [ObjectIdentifier: [PlacedShape]] = [:]
        for section in document.sections {
            try collect(section.blocks, section.contentWidth, &map, 0)
        }
        return try $current.withValue(map, operation: operation)
    }

    private static func collect(
        _ blocks: [Block], _ available: Double, _ map: inout [ObjectIdentifier: [PlacedShape]], _ depth: Int
    ) throws {
        if depth > 32 { return }
        for block in blocks {
            switch block {
            case let diagram as ShapeGroup where map[ObjectIdentifier(diagram)] == nil:
                map[ObjectIdentifier(diagram)] = try DiagramLayout.scale(
                    diagram.shapes, min(1, max(1, available) / diagram.width.points))
            case let list as ListBlock:
                for item in list.items { try collect(item.blocks, available, &map, depth + 1) }
            case let table as TableBlock:
                let columns = table.rows.isEmpty
                    ? 0 : table.rows.map { $0.cells.reduce(0) { $0 + max(1, $1.columnSpan) } }.max() ?? 0
                if columns == 0 { break }
                let widths = try TableLayout.resolveColumnWidthsWithPercent(
                    table, columnCount: columns, availablePoints: max(1, available))
                for row in table.rows {
                    var column = 0
                    for cell in row.cells {
                        let span = max(1, cell.columnSpan)
                        let cellWidth = widths.dropFirst(column).prefix(span).reduce(0, +)
                        let padding = cell.padding?.points ?? Typography.tableCellPaddingHorizontal.points
                        try collect(cell.blocks, cellWidth - 2 * padding, &map, depth + 1)
                        column += span
                    }
                }
            default:
                break
            }
        }
    }
}

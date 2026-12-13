import Foundation
import RegletCore

/// Rows and cells of a GFM table (the tables extension of the GitHub Flavored Markdown spec).
enum MarkdownTable {
    /// The cells of a row: split at pipes that are not escaped, without the outer pipes; `\|` stays escaped.
    static func splitCells(_ row: ArraySlice<UInt16>) -> [Utf16] {
        var text = MarkdownSyntax.trim(row, MarkdownSyntax.spaceTabNewline)
        if text.first == 124 { text = text.dropFirst() }
        if text.last == 124 && !(text.count >= 2 && text[text.endIndex - 2] == 92) { text = text.dropLast() }
        var cells: [Utf16] = []
        var cell: Utf16 = []
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == 92 && i + 1 < text.endIndex {
                cell += [text[i], text[i + 1]]
                i += 2
                continue
            }
            if text[i] == 124 {
                cells.append(cell)
                cell = []
            } else {
                cell.append(text[i])
            }
            i += 1
        }
        cells.append(cell)
        return cells
    }

    /// Turns the collected lines of a table into rows and cells; a row has as many cells as the header.
    /// `cells` counts the cells of all tables of the document so far; this table's are added.
    static func build(_ table: MarkdownNode, _ arena: MarkdownArena, _ cells: inout Int) throws {
        // The delimiter row leaves an empty line behind; a blank line would have ended the table.
        let lines = table.content.split(separator: 10, omittingEmptySubsequences: false)
            .filter { !MarkdownSyntax.trim($0, MarkdownSyntax.spaceTab).isEmpty }
        let columns = table.alignments.count

        // Short rows are filled up to the header: a wide header times many rows must stay within the cell limit. Counted
        // over the document: many tables of the allowed size would take as much memory as one far past it.
        cells += columns * lines.count
        if cells > ResourceLimits.default.maxTableCells {
            throw RegletError.validation("The Markdown tables have too many cells.")
        }
        for (index, line) in lines.enumerated() {
            let row = arena.make(.tableRow)
            row.header = index == 0
            let cells = splitCells(line)
            for column in 0..<columns {
                let cell = arena.make(.tableCell)
                cell.header = index == 0
                cell.alignment = table.alignments[column]
                if column < cells.count {
                    // An escaped pipe is a pipe in the cell, also inside code (GFM example 200).
                    let trimmed = Array(MarkdownSyntax.trim(cells[column][...], MarkdownSyntax.spaceTab))
                    var content: Utf16 = []
                    var i = 0
                    while i < trimmed.count {
                        if trimmed[i] == 92, i + 1 < trimmed.count, trimmed[i + 1] == 124 {
                            content.append(124)
                            i += 2
                        } else {
                            content.append(trimmed[i])
                            i += 1
                        }
                    }
                    cell.content = content
                }
                row.appendChild(cell)
            }
            table.appendChild(row)
        }
        table.content = []
    }
}

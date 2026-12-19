import RegletCore

/// A break before a block; with `masterPage` also a section break. `pageNumberOnly`: no page break, only the start number
/// on the master page (first section).
struct OdtBreak: Hashable {
    let masterPage: String?
    let pageNumberStart: Int?
    let pageNumberOnly: Bool
    init(_ masterPage: String?, pageNumberStart: Int? = nil, pageNumberOnly: Bool = false) {
        self.masterPage = masterPage
        self.pageNumberStart = pageNumberStart
        self.pageNumberOnly = pageNumberOnly
    }
}

/// Plans page and section breaks for ODT. A break is represented as
/// `fo:break-before` (for sections additionally `style:master-page-name`) on the
/// next block. An own empty paragraph would otherwise stand as a blank line at
/// the top of the new page. Only if no suitable block follows (end, another
/// break), the empty paragraph remains; then Word also produces an empty line or
/// page.
final class OdtBreakPlan {
    private var targets: [ObjectIdentifier: OdtBreak] = [:]
    private var absorbed: Set<ObjectIdentifier> = []
    private var mergedSections: Set<Int> = []
    private var pageNumberStarts: Set<Int> = []
    private var occurrences: [ObjectIdentifier: Int] = [:]
    private var tableStyles: [ObjectIdentifier: String] = [:]
    private let tableBreakStart: Int

    private init(tableBreakStart: Int = 0) {
        self.tableBreakStart = tableBreakStart
    }

    /// A plan without breaks (headers/footers).
    static let empty = OdtBreakPlan()

    static func create(_ document: PortableDocument, tableBreakStart: Int = 0) -> OdtBreakPlan {
        let plan = OdtBreakPlan(tableBreakStart: tableBreakStart)
        for section in document.sections {
            plan.count(section.blocks)
        }

        for index in 0..<document.sections.count {
            let blocks = document.sections[index].blocks
            let number = index + 1
            // The first section has no master-page switch. A page-number start still needs a paragraph or table style
            // that names the initial master page; the style then only carries the start number and no page break.
            if index == 0 {
                if let start = document.sections[0].pageNumberStart, !blocks.isEmpty,
                   plan.tryTarget(blocks[0], OdtBreak(OdtSectionNames.masterPage(1), pageNumberStart: start, pageNumberOnly: true)) {
                    plan.pageNumberStarts.insert(number)
                }
            } else if document.sections[index].startType != .continuous, !blocks.isEmpty,
               plan.tryTarget(blocks[0], OdtBreak(OdtSectionNames.masterPage(number), pageNumberStart: document.sections[index].pageNumberStart)) {
                plan.mergedSections.insert(number)
            }
            plan.walk(blocks)
        }

        return plan
    }

    /// The break before this block, or nil.
    func breakBefore(_ block: Block) -> OdtBreak? {
        targets[ObjectIdentifier(block)]
    }

    /// Whether this page break is taken over by the following block.
    func isAbsorbed(_ pageBreak: PageBreak) -> Bool {
        absorbed.contains(ObjectIdentifier(pageBreak))
    }

    /// Whether the section break (1-based) is taken over by the first block.
    func isSectionMerged(_ number: Int) -> Bool {
        mergedSections.contains(number)
    }

    /// Whether the start page number of the section (1-based) is attached to its first block.
    func isPageNumberStartApplied(_ number: Int) -> Bool {
        pageNumberStarts.contains(number)
    }

    /// Name of the table style that carries the break before a table, or nil.
    func tableStyleName(_ table: TableBlock) -> String? {
        tableStyles[ObjectIdentifier(table)]
    }

    private func walk(_ blocks: [Block]) {
        for index in 0..<blocks.count {
            switch blocks[index] {
            case let pageBreak as PageBreak
                where index + 1 < blocks.count && tryTarget(blocks[index + 1], OdtBreak(nil)):
                absorbed.insert(ObjectIdentifier(pageBreak))
            case let list as ListBlock:
                for item in list.items {
                    walk(item.blocks)
                }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        walk(cell.blocks)
                    }
                }
            default:
                break
            }
        }
    }

    private func count(_ blocks: [Block]) {
        for block in blocks {
            let id = ObjectIdentifier(block)
            occurrences[id, default: 0] += 1
            switch block {
            case let list as ListBlock:
                for item in list.items {
                    count(item.blocks)
                }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        count(cell.blocks)
                    }
                }
            default:
                break
            }
        }
    }

    @discardableResult
    private func tryTarget(_ block: Block, _ value: OdtBreak) -> Bool {
        let target: Block?
        switch block {
        case is Paragraph, is Heading, is ImageBlock, is TableBlock:
            target = block
        case let list as ListBlock
            where !list.items.isEmpty && list.items[0].blocks.first is Paragraph:
            target = list.items[0].blocks.first
        default:
            target = nil
        }

        // If the same block occurs multiple times or already carries a break, it
        // stays with the empty paragraph so that the break does not land in the
        // wrong place.
        guard let target else { return false }
        let id = ObjectIdentifier(target)
        guard occurrences[id, default: 0] == 1, targets[id] == nil else { return false }
        targets[id] = value

        if let table = target as? TableBlock {
            tableStyles[ObjectIdentifier(table)] = "TB" + String(tableBreakStart + tableStyles.count + 1)
        }
        return true
    }
}

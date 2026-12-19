/// Collects blocks and combines consecutive list items of the same numbering into one list;
/// the items of a deeper level become a nested list inside the last item of the level above.
/// Shared by the DOCX and the RTF reader (as .NET `BlockCollector`).
package final class BlockCollector {
    /// An open list: its items, its nesting position and its level in the numbering.
    private final class OpenList {
        let definition: NumberingDefinition
        /// The nesting position (0 = outermost open list).
        let level: Int
        /// The level from `w:ilvl`, which selects the level of the numbering definition.
        let sourceLevel: Int
        /// The blocks of the items; they grow while the nested lists are read.
        var items: [[Block]] = []

        init(_ definition: NumberingDefinition, _ level: Int, _ sourceLevel: Int) {
            self.definition = definition
            self.level = level
            self.sourceLevel = sourceLevel
        }
    }

    private var blocks: [Block] = []
    private var open: [OpenList] = []

    package init() {}

    package func add(_ block: Block) throws {
        try closeLevels(0)
        blocks.append(block)
        continuationLeft = nil
    }

    /// The text indent (points) of the last list item a reader added, which a further paragraph of the item shares; nil
    /// after a block of its own.
    package var continuationLeft: Double?

    /// Adds a list item. The level is the depth of the item inside the numbering; the items of
    /// a deeper level become a nested list inside the last item of the level above.
    package func addListItem(_ definition: NumberingDefinition, _ level: Int, _ item: ListItem) {
        // The item's place is the open list of its level (by w:ilvl, not by how many lists are open: a list may start
        // at a deeper level, and then each later level is one fewer open lists down); a level deeper than the open ones
        // becomes the next nesting position, one shallower than an open list ends that list.
        let target = open.firstIndex { $0.sourceLevel >= level } ?? open.count

        // The levels below the item end here.
        try! closeLevels(target + 1)

        if open.count > target, open[target].sourceLevel == level, open[target].definition.name == definition.name {
            open[target].items.append(item.blocks)
            return
        }

        // A different numbering at the level: the list of the level ends here.
        try! closeLevels(target)
        let list = OpenList(definition, target, level)
        list.items.append(item.blocks)
        open.append(list)
    }

    /// Adds a block to the last item of the innermost open list (a further paragraph of the item), or as a block of its own.
    package func addToLastItem(_ block: Block) {
        if let last = open.last, !last.items.isEmpty {
            last.items[last.items.count - 1].append(block)
            return
        }
        blocks.append(block)
    }

    /// Replaces the last `count` blocks with the block `make` gives for them, when they are all paragraphs of their
    /// own (no list open): a field result over several paragraphs, such as a table of contents with its entries.
    /// False, and nothing changed, otherwise.
    package func tryGroupParagraphs(_ count: Int, _ make: ([Paragraph]) throws -> Block) rethrows -> Bool {
        guard open.isEmpty, count > 0, count <= blocks.count else { return false }
        let tail = blocks.suffix(count).compactMap { $0 as? Paragraph }
        guard tail.count == count else { return false }
        let block = try make(tail)
        blocks.removeLast(count)
        blocks.append(block)
        return true
    }

    /// Whether nothing has been added.
    package var isEmpty: Bool { blocks.isEmpty && open.isEmpty }

    /// Whether a list is open.
    package var inList: Bool { !open.isEmpty }

    /// Closes an open list and returns the blocks collected so far; calling
    /// it consumes the collector (a section boundary starts a new one).
    package func take() -> [Block] {
        try! closeLevels(0)
        let result = blocks
        blocks = []
        return result
    }

    package func toList() -> [Block] {
        try! closeLevels(0)
        return blocks
    }

    /// Closes the levels from the given one on: their lists become nested lists inside the
    /// last item of the level above, the outermost one a block of its own.
    private func closeLevels(_ from: Int) throws {
        while open.count > from {
            let list = open.removeLast()
            // w:ilvl selects the level; keep it as the minimum nesting depth.
            let block = try ListBlock(
                numberingName: list.definition.name,
                items: list.items.map { ListItem(blocks: $0) },
                nestingLevel: min(max(list.sourceLevel + 1, 1), ListBlock.maxNestingLevel))

            if list.level == 0 || open.isEmpty || open[open.count - 1].items.isEmpty {
                blocks.append(block)
                continue
            }

            // The nested list belongs to the last item of the list above.
            let parent = open[open.count - 1]
            parent.items[parent.items.count - 1].append(block)
        }
    }
}

import RegletCore

/// Lists with their numbering definition: the model keeps list formatting only in
/// `PortableDocument.numbering`, so a test document carries `TestLists.all`.
enum TestLists {
    static let bullets = try! NumberingDefinition(name: "Bullets", levels: [try! NumberingLevel(kind: .bullet)])
    static let numbers = try! NumberingDefinition(name: "Numbers", levels: [try! NumberingLevel(kind: .number)])
    static let all = [bullets, numbers]

    static func bullet(_ items: [ListItem], nestingLevel: Int = 1) -> ListBlock {
        try! ListBlock(numberingName: bullets.name, items: items, nestingLevel: nestingLevel)
    }

    static func number(_ items: [ListItem], nestingLevel: Int = 1) -> ListBlock {
        try! ListBlock(numberingName: numbers.name, items: items, nestingLevel: nestingLevel)
    }

    /// The kind of the level a list of a read document uses.
    static func kind(_ document: PortableDocument, _ block: Block?) -> ListKind? {
        guard let list = block as? ListBlock,
              let definition = document.numbering.first(where: { $0.name == list.numberingName }) else { return nil }
        return definition.levels[list.nestingLevel - 1].kind
    }
}

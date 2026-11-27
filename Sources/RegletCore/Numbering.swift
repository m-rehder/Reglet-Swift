/// One level of a `NumberingDefinition`: the kind, the number format, the start value and the
/// formatting of the number or bullet.
public struct NumberingLevel: Hashable, Sendable {
    /// Bullet or numbered level.
    public let kind: ListKind
    /// Number format of a numbered level; ignored for bullet levels.
    public let format: ListNumberFormat
    /// First number of a numbered level (at least 1); ignored for bullet levels.
    public let start: Int
    /// The color of the number or bullet; nil means the color of the text.
    public let numberColor: Color?
    /// The number or bullet is written in bold.
    public let numberBold: Bool
    /// What follows the marker before the text. DOCX and ODT keep it; the PDF always starts the text at the item indent.
    public let suffix: ListSuffix

    /// Creates a level.
    /// - Throws: `RegletError.invalidArgument` if the start value is less than 1.
    public init(
        kind: ListKind = .number,
        format: ListNumberFormat = .decimal,
        start: Int = 1,
        numberColor: Color? = nil,
        numberBold: Bool = false,
        suffix: ListSuffix = .tab
    ) throws {
        guard start >= 1 else {
            throw RegletError.invalidArgument("Start value must be at least 1.")
        }
        self.kind = kind
        self.format = format
        self.start = start
        self.numberColor = numberColor
        self.numberBold = numberBold
        self.suffix = suffix
    }
}

/// A named multi-level numbering definition. Lists reference it by name
/// (`ListBlock.numberingName`), so several lists share format, start value and number
/// formatting; the level is selected by the nesting depth.
public struct NumberingDefinition: Hashable, Sendable {
    /// Maximum number of levels (Word and ODF both define nine).
    public static let maxLevels = 9

    /// Unique name of the definition; it is also the ODT list style name.
    public let name: String
    /// The nine levels, level 1 first; levels above the given ones repeat the last.
    public let levels: [NumberingLevel]

    /// Creates a definition; missing levels repeat the last one.
    /// - Throws: `RegletError.invalidArgument` if the name is not a valid NCName or
    ///   there is no level or more than nine.
    public init(name: String, levels: [NumberingLevel]) throws {
        guard Self.isNcName(name) else {
            throw RegletError.invalidArgument("The name must be a valid NCName.")
        }
        guard let last = levels.last, levels.count <= Self.maxLevels else {
            throw RegletError.invalidArgument(
                "A numbering definition needs 1 to \(Self.maxLevels) levels.")
        }
        self.name = name
        self.levels = levels + Array(repeating: last, count: Self.maxLevels - levels.count)
    }

    /// Whether the name is a valid XML name without a namespace prefix (XML 1.0, 5th edition).
    package static func isNcName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, isNameStart(first) else { return false }
        return name.unicodeScalars.dropFirst().allSatisfy { scalar in
            isNameStart(scalar) || scalar == "-" || scalar == "." || ("0"..."9").contains(scalar)
                || scalar.value == 0xB7 || (0x300...0x36F).contains(scalar.value)
                || (0x203F...0x2040).contains(scalar.value)
        }
    }

    private static func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0x5F, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2FF,
             0x370...0x37D, 0x37F...0x1FFF, 0x200C...0x200D, 0x2070...0x218F,
             0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF, 0xFDF0...0xFFFD,
             0x10000...0xEFFFF:
            return true
        default:
            return false
        }
    }
}

/// Resolves the numbering level of a list against the definitions of a document. Used by the
/// writers; a name that does not resolve is a model error and is reported instead of guessed.
package struct NumberingLookup {
    private var definitions: [String: NumberingDefinition] = [:]

    package init(_ definitions: [NumberingDefinition]) {
        for definition in definitions where self.definitions[definition.name] == nil {
            self.definitions[definition.name] = definition
        }
    }

    /// The level of the list at the given nesting depth (1 = top level); a depth deeper than
    /// the definition repeats its last level.
    package func level(_ list: ListBlock, _ depth: Int) throws -> NumberingLevel {
        try definition(list).levels[min(max(depth, 1), NumberingDefinition.maxLevels) - 1]
    }

    /// The definition a list references.
    /// - Throws: `RegletError.validation` if the name does not resolve.
    package func definition(_ list: ListBlock) throws -> NumberingDefinition {
        guard let definition = definitions[list.numberingName] else {
            throw RegletError.validation(
                "The list references the unknown numbering definition '\(list.numberingName)'.")
        }
        return definition
    }
}

/// Collects the lists of a block list (including the lists in items and table cells), in
/// document order.
package enum ListScan {
    package static func collect(_ blocks: [Block]) -> [ListBlock] {
        var lists: [ListBlock] = []
        collect(blocks, &lists)
        return lists
    }

    private static func collect(_ blocks: [Block], _ lists: inout [ListBlock]) {
        for block in blocks {
            if let list = block as? ListBlock {
                lists.append(list)
                for item in list.items { collect(item.blocks, &lists) }
            } else if let table = block as? TableBlock {
                for row in table.rows {
                    for cell in row.cells { collect(cell.blocks, &lists) }
                }
            }
        }
    }
}

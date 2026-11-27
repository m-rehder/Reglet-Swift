import Foundation

/// How the text of a `MathText` is set.
public enum MathTextStyle: Int, Sendable {
    /// Upright: numbers, operators, function names.
    case normal
    /// Slanted: variables.
    case italic
}

/// A part of a formula (ADR-0031). The kinds are fixed: text, row, fraction, script, radical, n-ary operator, delimiter.
public class MathNode {
    /// The most nodes in one formula.
    public static let maxNodes = 2000
    /// The deepest nesting of one formula.
    public static let maxDepth = 40

    /// The number of nodes in this part, itself included.
    package let nodeCount: Int
    /// The levels of this part, itself included.
    package let depth: Int

    package init(children: [MathNode?]) throws {
        var count = 1
        var levels = 1
        for case let child? in children {
            count += child.nodeCount
            levels = max(levels, child.depth + 1)
        }
        guard count <= MathNode.maxNodes, levels <= MathNode.maxDepth else {
            throw RegletError.invalidArgument("A formula has at most \(MathNode.maxNodes) nodes and \(MathNode.maxDepth) levels.")
        }
        nodeCount = count
        depth = levels
    }
}

/// A run of characters in a formula.
public final class MathText: MathNode {
    /// The characters.
    public let text: String
    /// How the text is set (the automatic choice is resolved).
    public let style: MathTextStyle

    /// Creates a run; `style` nil sets letters slanted and everything else upright.
    /// - Throws: `RegletError.invalidArgument` if the text is empty.
    public init(_ text: String, style: MathTextStyle? = nil) throws {
        guard !text.isEmpty else { throw RegletError.invalidArgument("A math text must not be empty.") }
        self.text = text
        self.style = style ?? (text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) } ? .italic : .normal)
        try super.init(children: [])
    }
}

/// A sequence of parts, set side by side.
public final class MathRow: MathNode {
    public let items: [MathNode]

    /// - Throws: `RegletError.invalidArgument` if there is no part.
    public init(_ items: [MathNode]) throws {
        guard !items.isEmpty else { throw RegletError.invalidArgument("A row needs at least one part.") }
        self.items = items
        try super.init(children: items)
    }
}

/// A fraction.
public final class MathFraction: MathNode {
    public let numerator: MathNode
    public let denominator: MathNode

    public init(_ numerator: MathNode, _ denominator: MathNode) throws {
        self.numerator = numerator
        self.denominator = denominator
        try super.init(children: [numerator, denominator])
    }
}

/// A base with a superscript, a subscript or both.
public final class MathScript: MathNode {
    public let base: MathNode
    public let superscript: MathNode?
    public let subscriptNode: MathNode?

    /// - Throws: `RegletError.invalidArgument` if neither a superscript nor a subscript is given.
    public init(_ base: MathNode, superscript: MathNode? = nil, subscript subscriptNode: MathNode? = nil) throws {
        guard superscript != nil || subscriptNode != nil else {
            throw RegletError.invalidArgument("A script needs a superscript or a subscript.")
        }
        self.base = base
        self.superscript = superscript
        self.subscriptNode = subscriptNode
        try super.init(children: [base, superscript, subscriptNode])
    }
}

/// A root: a square root, or a root with a degree.
public final class MathRadical: MathNode {
    public let radicand: MathNode
    /// The degree; nil for a square root.
    public let degree: MathNode?

    public init(_ radicand: MathNode, degree: MathNode? = nil) throws {
        self.radicand = radicand
        self.degree = degree
        try super.init(children: [radicand, degree])
    }
}

/// A big operator (sum, product, integral, union, intersection) with limits and a body.
public final class MathNary: MathNode {
    /// The operators that are allowed.
    public static let operators = "∑∏∫∬∭∮⋃⋂"

    public let op: Character
    public let body: MathNode
    public let lower: MathNode?
    public let upper: MathNode?

    /// - Throws: `RegletError.invalidArgument` if the operator is not allowed.
    public init(_ op: Character, body: MathNode, lower: MathNode? = nil, upper: MathNode? = nil) throws {
        guard MathNary.operators.contains(op) else {
            throw RegletError.invalidArgument("The operator must be one of \(MathNary.operators).")
        }
        self.op = op
        self.body = body
        self.lower = lower
        self.upper = upper
        try super.init(children: [body, lower, upper])
    }

    /// Whether the limits stand above and below (sum, product, union, intersection) and not beside (integrals).
    public var limitsAbove: Bool { "∑∏⋃⋂".contains(op) }
}

/// Brackets around one or more parts separated by commas.
public final class MathDelimiter: MathNode {
    /// The characters that are allowed as opening or closing bracket.
    public static let brackets = "()[]{}|‖⌊⌋⌈⌉⟨⟩"

    public let open: Character?
    public let close: Character?
    public let items: [MathNode]

    /// - Throws: `RegletError.invalidArgument` if a bracket is not allowed or there is no part.
    public init(open: Character?, close: Character?, _ items: [MathNode]) throws {
        for bracket in [open, close] {
            if let bracket, !MathDelimiter.brackets.contains(bracket) {
                throw RegletError.invalidArgument("The bracket must be one of \(MathDelimiter.brackets).")
            }
        }
        guard !items.isEmpty else { throw RegletError.invalidArgument("A group needs at least one part.") }
        self.open = open
        self.close = close
        self.items = items
        try super.init(children: items)
    }
}

/// A display equation (ADR-0031): a formula in a paragraph of its own. DOCX and ODT store it as an editable formula
/// (OMML, MathML); the PDF draws it.
public final class Equation: Block {
    public let root: MathNode
    /// Alignment of the formula; nil means centred.
    public let alignment: TextAlignment?
    /// Alternative text for accessibility.
    public let altText: String?

    public init(_ root: MathNode, alignment: TextAlignment? = nil, altText: String? = nil) {
        self.root = root
        self.alignment = alignment
        self.altText = altText
        super.init()
    }
}

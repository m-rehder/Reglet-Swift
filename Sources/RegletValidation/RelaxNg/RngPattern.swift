/// An expanded name: namespace and local name.
struct QualifiedName: Hashable {
    let namespace: String
    let local: String
}

/// A RELAX NG name class (ISO/IEC 19757-2, 4.16).
indirect enum NameClass {
    case single(QualifiedName)
    case any(except: NameClass?)
    case namespace(String, except: NameClass?)
    case choice(NameClass, NameClass)

    func contains(_ name: QualifiedName) -> Bool {
        switch self {
        case .single(let single): return single == name
        case .any(let except): return except.map { !$0.contains(name) } ?? true
        case .namespace(let uri, let except): return name.namespace == uri && (except.map { !$0.contains(name) } ?? true)
        case .choice(let first, let second): return first.contains(name) || second.contains(name)
        }
    }

    /// The names this class lists explicitly, for messages.
    var names: [QualifiedName] {
        switch self {
        case .single(let name): return [name]
        case .any, .namespace: return []
        case .choice(let first, let second): return first.names + second.names
        }
    }
}

/// A simplified RELAX NG pattern for James Clark's derivative algorithm ("An algorithm for RELAX NG
/// validation", 2002). Patterns are created through `RngPatterns`, which shares equal ones, so derivatives
/// can be cached by identity.
final class RngPattern {
    enum Kind {
        case empty, notAllowed, text, choice, interleave, group, oneOrMore, list, data, value, attribute, element, after
    }

    let id: Int
    let kind: Kind
    let first: RngPattern!
    let second: RngPattern!
    let name: NameClass!
    let datatype: Datatype!
    let literal: String
    let except: RngPattern?
    /// An element's content, set after creation because definitions refer to themselves through elements.
    var content: RngPattern!
    let nullable: Bool

    init(_ id: Int, _ kind: Kind, first: RngPattern? = nil, second: RngPattern? = nil, name: NameClass? = nil,
         datatype: Datatype? = nil, literal: String = "", except: RngPattern? = nil) {
        self.id = id
        self.kind = kind
        self.first = first
        self.second = second
        self.name = name
        self.datatype = datatype
        self.literal = literal
        self.except = except
        switch kind {
        case .empty, .text: nullable = true
        case .choice: nullable = first!.nullable || second!.nullable
        case .interleave, .group: nullable = first!.nullable && second!.nullable
        case .oneOrMore: nullable = first!.nullable
        default: nullable = false
        }
        if kind == .oneOrMore || kind == .list || kind == .attribute { content = first }
    }

    var isNotAllowed: Bool { kind == .notAllowed }
}

/// Creates patterns, shares equal ones and applies the simplifications of Clark's algorithm. A schema owns
/// one factory that is frozen once the schema is loaded; each validation derives its patterns in a child
/// factory that reads the schema's and keeps its own, so nothing grows across validations and validations
/// run in parallel without a lock.
final class RngPatterns {
    /// The most patterns one validation may derive; a document that needs more stops being checked.
    static let maxDerived = 400_000

    /// Thrown when one validation derives more than `maxDerived` patterns.
    struct BudgetExceeded: Error {}

    private struct Key: Hashable {
        let kind: Int
        let first: Int
        let second: Int
    }

    private let parent: RngPatterns?
    private var shared: [Key: RngPattern] = [:]
    private var leaves: [String: RngPattern] = [:]
    private let first: Int
    private var next: Int
    let empty: RngPattern
    let notAllowed: RngPattern
    let text: RngPattern

    init() {
        parent = nil
        empty = RngPattern(0, .empty)
        notAllowed = RngPattern(1, .notAllowed)
        text = RngPattern(2, .text)
        first = 3
        next = 3
    }

    /// A child factory for one validation: it shares the parent's patterns and keeps the ones it derives.
    init(parent: RngPatterns) {
        self.parent = parent
        empty = parent.empty
        notAllowed = parent.notAllowed
        text = parent.text
        first = parent.next
        next = parent.next
    }

    /// How many patterns this factory has created (with its parent's).
    var count: Int { next }

    private func nextId() throws -> Int {
        if parent != nil && next - first >= Self.maxDerived { throw BudgetExceeded() }
        defer { next += 1 }
        return next
    }

    func choice(_ first: RngPattern, _ second: RngPattern) -> RngPattern {
        if first.isNotAllowed || first === second { return second }
        if second.isNotAllowed { return first }
        // A flat, ordered set of alternatives keeps equal choices equal, so the caches stay small.
        var items: [Int: RngPattern] = [:]
        func collect(_ pattern: RngPattern) {
            if pattern.kind == .choice {
                collect(pattern.first)
                collect(pattern.second)
            } else {
                items[pattern.id] = pattern
            }
        }
        collect(first)
        collect(second)
        let list = items.keys.sorted().map { items[$0]! }
        var result = list[list.count - 1]
        for index in stride(from: list.count - 2, through: 0, by: -1) {
            result = make(1, list[index], result) { RngPattern($0, .choice, first: $1, second: $2) }
        }
        return result
    }

    func group(_ first: RngPattern, _ second: RngPattern) -> RngPattern {
        if first.isNotAllowed || second.isNotAllowed { return notAllowed }
        if first.kind == .empty { return second }
        return second.kind == .empty ? first : make(2, first, second) { RngPattern($0, .group, first: $1, second: $2) }
    }

    func interleave(_ first: RngPattern, _ second: RngPattern) -> RngPattern {
        if first.isNotAllowed || second.isNotAllowed { return notAllowed }
        if first.kind == .empty { return second }
        return second.kind == .empty ? first : make(3, first, second) { RngPattern($0, .interleave, first: $1, second: $2) }
    }

    func after(_ first: RngPattern, _ second: RngPattern) -> RngPattern {
        first.isNotAllowed || second.isNotAllowed ? notAllowed : make(4, first, second) { RngPattern($0, .after, first: $1, second: $2) }
    }

    func oneOrMore(_ content: RngPattern) -> RngPattern {
        content.isNotAllowed || content.kind == .empty ? content : make(5, content, content) { id, a, _ in RngPattern(id, .oneOrMore, first: a) }
    }

    func list(_ content: RngPattern) -> RngPattern {
        content.isNotAllowed ? notAllowed : make(6, content, content) { id, a, _ in RngPattern(id, .list, first: a) }
    }

    func attribute(_ name: NameClass, _ content: RngPattern) -> RngPattern {
        RngPattern(id(), .attribute, first: content, name: name)
    }

    func element(_ name: NameClass) -> RngPattern {
        RngPattern(id(), .element, name: name)
    }

    /// The budget error surfaces at the end of the validation (see `exceeded`); the derivation itself
    /// cannot throw without rewriting every derivative, so a spent budget yields NotAllowed from here on.
    private(set) var exceeded = false

    private func id() -> Int {
        if let value = try? nextId() { return value }
        exceeded = true
        return next
    }

    func data(_ type: Datatype, _ except: RngPattern?) -> RngPattern {
        leaf("d|\(type.key)|\(except.map { String($0.id) } ?? "")") { RngPattern($0, .data, datatype: type, except: except) }
    }

    func value(_ type: Datatype, _ value: String) -> RngPattern {
        leaf("v|\(type.key)|\(value)") { RngPattern($0, .value, datatype: type, literal: value) }
    }

    private func make(_ kind: Int, _ first: RngPattern, _ second: RngPattern, _ create: (Int, RngPattern, RngPattern) -> RngPattern) -> RngPattern {
        let key = Key(kind: kind, first: first.id, second: second.id)
        if let pattern = parent?.shared[key] ?? shared[key] { return pattern }
        if exceeded { return notAllowed }
        let pattern = create(id(), first, second)
        if exceeded { return notAllowed }
        shared[key] = pattern
        return pattern
    }

    private func leaf(_ key: String, _ create: (Int) -> RngPattern) -> RngPattern {
        if let pattern = parent?.leaves[key] ?? leaves[key] { return pattern }
        let pattern = create(id())
        leaves[key] = pattern
        return pattern
    }
}

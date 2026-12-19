import RegletCore

/// Builds the PDF outline (bookmarks panel) from headings and named destinations
/// from `Bookmark` anchors. The outline is hierarchical: a heading of a deeper
/// level becomes a child of the last heading of a shallower level. Named
/// destinations are written as a flat name tree under `/Names /Dests`.
final class PdfOutline {
    private final class Node {
        let object: Int
        let title: String
        let pageObject: Int
        let y: Double
        let parent: Int?
        var children: [Int] = []

        init(object: Int, title: String, pageObject: Int, y: Double, parent: Int?) {
            self.object = object
            self.title = title
            self.pageObject = pageObject
            self.y = y
            self.parent = parent
        }
    }

    private let file: PdfFileWriter
    private var top: [Node] = []
    private var nodes: [Int: Node] = [:]
    private var nodeOrder: [Int] = []
    private var path: [(level: Int, object: Int)] = []
    private var named: [String: (pageObject: Int, y: Double)] = [:]
    private var rootObject: Int?

    init(_ file: PdfFileWriter) { self.file = file }

    /// Whether any heading was recorded.
    var hasOutline: Bool { !top.isEmpty }
    /// Whether any bookmark was recorded.
    var hasNamedDestinations: Bool { !named.isEmpty }

    /// The outline root object; only valid when `hasOutline` is true.
    var outlineRootObject: Int {
        guard let rootObject else {
            preconditionFailure("No outline entries were recorded.")
        }
        return rootObject
    }

    /// Records a heading as an outline entry.
    func addHeading(_ title: String, _ level: Int, _ pageObject: Int, _ y: Double) {
        if rootObject == nil { rootObject = file.reserveObject() }

        while let last = path.last, last.level >= level {
            path.removeLast()
        }

        let node = Node(
            object: file.reserveObject(), title: title, pageObject: pageObject, y: y,
            parent: path.last?.object)
        nodes[node.object] = node
        nodeOrder.append(node.object)
        if let parent = node.parent {
            nodes[parent]?.children.append(node.object)
        } else {
            top.append(node)
        }
        path.append((level, node.object))
    }

    /// Records a named destination for a bookmark.
    func addBookmark(_ name: String, _ pageObject: Int, _ y: Double) {
        named[name] = (pageObject, y)
    }

    /// Whether a named destination for the bookmark was already recorded.
    func containsBookmark(_ name: String) -> Bool { named[name] != nil }

    /// Writes the outline objects.
    func write() {
        guard hasOutline else { return }
        for objectNumber in nodeOrder {
            guard let node = nodes[objectNumber] else { continue }
            file.writeObject(node.object) { tokens in self.writeNode(tokens, node) }
        }
        file.writeObject(outlineRootObject) { tokens in
            tokens.writeDictionary { root in
                root.writeName("Type"); root.writeName("Outlines")
                root.writeName("First"); root.writeReference(top[0].object)
                root.writeName("Last"); root.writeReference(top[top.count - 1].object)
                root.writeName("Count"); root.writeInteger(Int64(self.countTop()))
            }
        }
    }

    /// Writes the name tree of the bookmark destinations and returns its object.
    func writeNames() -> Int {
        let objectNumber = file.reserveObject()
        file.writeObject(objectNumber) { tokens in
            tokens.writeDictionary { names in
                names.writeName("Names")
                names.writeArray { array in
                    // Name tree keys must be sorted in lexical byte order.
                    let sorted = self.named.sorted { Self.byteLess($0.key, $1.key) }
                    for (name, destination) in sorted {
                        array.writeLiteralString(name)
                        Self.writeDestination(array, destination.pageObject, destination.y)
                    }
                }
            }
        }
        return objectNumber
    }

    private func writeNode(_ tokens: PdfTokenWriter, _ node: Node) {
        let siblings: [Int]
        if let parent = node.parent {
            siblings = nodes[parent]?.children ?? []
        } else {
            siblings = top.map(\.object)
        }
        let index = siblings.firstIndex(of: node.object) ?? -1

        tokens.writeDictionary { dict in
            dict.writeName("Title"); dict.writeLiteralString(node.title)
            dict.writeName("Parent"); dict.writeReference(node.parent ?? self.outlineRootObject)
            if index > 0 { dict.writeName("Prev"); dict.writeReference(siblings[index - 1]) }
            if index >= 0, index < siblings.count - 1 {
                dict.writeName("Next"); dict.writeReference(siblings[index + 1])
            }
            dict.writeName("Dest")
            Self.writeDestination(dict, node.pageObject, node.y)
            if !node.children.isEmpty {
                dict.writeName("First"); dict.writeReference(node.children[0])
                dict.writeName("Last"); dict.writeReference(node.children[node.children.count - 1])
                dict.writeName("Count"); dict.writeInteger(Int64(self.countOpen(node.children)))
            }
        }
    }

    private static func writeDestination(_ tokens: PdfTokenWriter, _ pageObject: Int, _ y: Double) {
        tokens.writeArray { destination in
            destination.writeReference(pageObject)
            destination.writeName("XYZ")
            destination.writeNumber(0)
            destination.writeNumber(y)
            destination.writeNumber(0)
        }
    }

    private func countTop() -> Int {
        var total = 0
        for node in top { total += 1 + countOpen(node.children) }
        return total
    }

    private func countOpen(_ objects: [Int]) -> Int {
        var total = 0
        for objectNumber in objects {
            total += 1 + countOpen(nodes[objectNumber]?.children ?? [])
        }
        return total
    }

    /// Compares strings lexically by their encoded bytes (ordinal).
    static func byteLess(_ lhs: String, _ rhs: String) -> Bool {
        let left = PdfTextString.encode(lhs)
        let right = PdfTextString.encode(rhs)
        let count = min(left.count, right.count)
        for index in 0..<count where left[index] != right[index] {
            return left[index] < right[index]
        }
        return left.count < right.count
    }
}

import Foundation

/// The box tree split before boxes that start a page of another area width (step 11c), as .NET `CssSegments`: each
/// part is laid out in the width of the page it starts on. The boxes around a split point come in both parts, as a box
/// broken over a page is (CSS Fragmentation, `box-decoration-break: slice`): the first part without its bottom edge,
/// the second without its top edge, its id, string assignments and list marker.
enum CssSegments {
    /// The roots of the parts in order, each with the name of the page it starts on (the name of the box it is split
    /// before; the first part's is not used); a box that is not in the flow below the root splits nothing.
    static func split(_ root: CssBlock, _ before: [(box: CssBlock, name: String?)]) -> [(root: CssBlock, name: String?)] {
        var parts: [(root: CssBlock, name: String?)] = [(root, nil)]
        for (box, name) in before {
            if let path = path(parts[parts.count - 1].root, box) {
                let (head, tail) = splitAt(path)
                parts[parts.count - 1].root = head
                parts.append((tail, name))
            }
        }
        return parts
    }

    /// The boxes from the root down to the box through block children, or nil when it is not among them or is the root.
    private static func path(_ root: CssBlock, _ target: CssBlock) -> [CssBlock]? {
        var parents: [ObjectIdentifier: CssBlock] = [:]
        var stack = [root]
        while let node = stack.popLast() {
            if node === target {
                if node === root { return nil }
                var path = [node]
                while path[path.count - 1] !== root { path.append(parents[ObjectIdentifier(path[path.count - 1])]!) }
                return path.reversed()
            }
            for child in node.children {
                parents[ObjectIdentifier(child)] = node
                stack.append(child)
            }
        }
        return nil
    }

    /// The two parts of the boxes on the path: the children before the split point in the first, the rest in the second.
    private static func splitAt(_ path: [CssBlock]) -> (head: CssBlock, tail: CssBlock) {
        var head: CssBlock?
        var tail: CssBlock?
        for level in stride(from: path.count - 2, through: 0, by: -1) {
            let node = path[level]
            let index = node.children.firstIndex { $0 === path[level + 1] }!
            let (first, second) = (part(node, true), part(node, false))
            first.children.append(contentsOf: node.children[..<index])
            if let head, let tail {
                first.children.append(head)
                second.children.append(tail)
                second.children.append(contentsOf: node.children[(index + 1)...])
            } else {
                second.children.append(contentsOf: node.children[index...])
            }
            (head, tail) = (first, second)
        }
        return (head!, tail!)
    }

    private static func part(_ box: CssBlock, _ first: Bool) -> CssBlock {
        let style = box.style.copy()
        let side = first ? 2 : 0
        style.margin[side] = .zero
        style.padding[side] = .zero
        style.border[side] = CssBorder()
        (style.height, style.minHeight, style.maxHeight) = (.auto, .zero, .none)
        if first { style.breakAfter = .auto } else { style.breakBefore = .auto }
        let part = CssBlock(style)
        part.id = first ? box.id : nil
        part.element = box.element
        part.image = box.image
        part.table = box.table
        part.tag = box.tag
        part.inlines = box.inlines
        part.inlineTags = box.inlineTags
        part.marker = first ? box.marker : nil
        part.strings = first ? box.strings : nil
        part.continued = !first || box.continued
        return part
    }
}

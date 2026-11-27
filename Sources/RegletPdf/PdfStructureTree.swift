import RegletCore

/// Builds the tagged PDF structure tree: `/StructTreeRoot` with a `/Document`
/// element and paragraphs, headings, tables and figures. The marked-content
/// sections of the content refer via `/MCID` and the parent tree to the
/// structure elements.
final class PdfStructureTree {
    private final class Element {
        let object: Int
        let role: String
        let alt: String?
        let parent: Int
        let page: Int
        var children: [Int] = []
        var content: (page: Int, mcid: Int)?

        init(object: Int, role: String, alt: String?, parent: Int, page: Int) {
            self.object = object
            self.role = role
            self.alt = alt
            self.parent = parent
            self.page = page
        }
    }

    private let file: PdfFileWriter
    private let rootObject: Int
    private let document: Element
    private var elements: [Int: Element] = [:]
    private var elementOrder: [Int] = []
    private var stack: [Element] = []
    private var parentTree: [Int: [Int]] = [:]
    private var nextKey = 0

    init(_ file: PdfFileWriter) {
        self.file = file
        rootObject = file.reserveObject()
        let documentObject = file.reserveObject()
        document = Element(
            object: documentObject, role: "Document", alt: nil, parent: rootObject, page: 0)
        elements[documentObject] = document
        elementOrder.append(documentObject)
        stack.append(document)
    }

    var structureRootObject: Int { rootObject }

    /// Starts a new page and returns its StructParents key.
    func beginPage() -> Int {
        let key = nextKey
        nextKey += 1
        parentTree[key] = []
        return key
    }

    /// Starts a content element and returns the MCID for the marked-content
    /// sequence.
    func beginContent(_ role: String, _ alt: String?, _ pageObject: Int, _ structParents: Int) -> Int {
        let parent = stack.last!
        let element = Element(
            object: file.reserveObject(), role: role, alt: alt, parent: parent.object, page: pageObject)
        elements[element.object] = element
        elementOrder.append(element.object)
        parent.children.append(element.object)

        let mcid = parentTree[structParents]?.count ?? 0
        parentTree[structParents, default: []].append(element.object)
        element.content = (pageObject, mcid)
        stack.append(element)
        return mcid
    }

    /// Starts a container element (table, row, cell).
    func beginContainer(_ role: String, _ pageObject: Int) {
        let parent = stack.last!
        let element = Element(
            object: file.reserveObject(), role: role, alt: nil, parent: parent.object, page: pageObject)
        elements[element.object] = element
        elementOrder.append(element.object)
        parent.children.append(element.object)
        stack.append(element)
    }

    /// Ends the most recently started element.
    func end() {
        if stack.count > 1 { stack.removeLast() }
    }

    /// Writes structure elements, parent tree and root.
    func write() {
        for objectNumber in elementOrder {
            guard let element = elements[objectNumber] else { continue }
            file.writeObject(element.object) { tokens in Self.writeElement(tokens, element) }
        }

        let parentTreeObject = file.reserveObject()
        file.writeObject(parentTreeObject) { tokens in
            tokens.writeDictionary { dict in
                dict.writeName("Nums")
                dict.writeArray { nums in
                    for (key, list) in self.parentTree.sorted(by: { $0.key < $1.key }) {
                        nums.writeInteger(Int64(key))
                        nums.writeArray { entry in
                            for element in list { entry.writeReference(element) }
                        }
                    }
                }
            }
        }

        file.writeObject(rootObject) { tokens in
            tokens.writeDictionary { root in
                root.writeName("Type"); root.writeName("StructTreeRoot")
                root.writeName("K")
                root.writeArray { kids in kids.writeReference(self.document.object) }
                root.writeName("ParentTree"); root.writeReference(parentTreeObject)
                root.writeName("ParentTreeNextKey"); root.writeInteger(Int64(self.nextKey))
            }
        }
    }

    private static func writeElement(_ tokens: PdfTokenWriter, _ element: Element) {
        tokens.writeDictionary { dict in
            dict.writeName("Type"); dict.writeName("StructElem")
            dict.writeName("S"); dict.writeName(element.role)
            dict.writeName("P"); dict.writeReference(element.parent)
            if element.page > 0 {
                dict.writeName("Pg"); dict.writeReference(element.page)
            }
            if let alt = element.alt, !alt.isEmpty {
                dict.writeName("Alt"); dict.writeLiteralString(alt)
            }
            dict.writeName("K")
            if let content = element.content {
                dict.writeDictionary { k in
                    k.writeName("Type"); k.writeName("MCR")
                    k.writeName("Pg"); k.writeReference(content.page)
                    k.writeName("MCID"); k.writeInteger(Int64(content.mcid))
                }
            } else {
                dict.writeArray { kids in
                    for child in element.children { kids.writeReference(child) }
                }
            }
        }
    }
}

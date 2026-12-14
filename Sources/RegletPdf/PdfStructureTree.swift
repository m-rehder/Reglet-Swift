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
        /// The annotation this element stands for (an object reference, OBJR), its page.
        var reference: (annotation: Int, page: Int)?
        /// The kids of an element of a `PdfTag`: elements, marked content and annotations by key, then in the order they came.
        var ordered: [(key: Int64, order: Int, write: (PdfTokenWriter) -> Void)] = []
        /// The scope of a header cell, written as `/A <</O /Table /Scope ...>>`.
        var scope: String?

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
    /// The parent tree entries of annotations: their /StructParent key and their element.
    private var annotationKeys: [Int: Int] = [:]
    private var nextKey = 0
    // The elements of the tags drawn so far, the elements of the annotations of tags not yet written, the order of kids.
    private var tagged: [ObjectIdentifier: Element] = [:]
    private var taggedAnnotations: [Int: Element] = [:]
    private var order = 0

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
    /// Adds an element for an annotation (a form field's widget, ISO 32000-1 14.7.4.3) at the current place of the
    /// reading order and returns its element and the /StructParent key the annotation takes; `setReference` names the
    /// annotation once it is written, `remove` takes the element back when it is not.
    func addAnnotation(_ role: String, _ alt: String?, _ pageObject: Int) -> (element: Int, key: Int) {
        let parent = stack.last!
        let element = Element(object: file.reserveObject(), role: role, alt: alt, parent: parent.object, page: pageObject)
        elements[element.object] = element
        elementOrder.append(element.object)
        parent.children.append(element.object)
        let key = nextKey
        nextKey += 1
        annotationKeys[key] = element.object
        return (element.object, key)
    }

    /// Names the annotation an element of `addAnnotation` stands for.
    func setReference(_ element: Int, _ annotation: Int, _ pageObject: Int) {
        elements[element]?.reference = (annotation, pageObject)
    }

    /// Takes back an element of `addAnnotation` whose annotation was not written.
    func remove(_ element: Int, _ key: Int) {
        if let removed = elements.removeValue(forKey: element) {
            elements[removed.parent]?.children.removeAll { $0 == element }
            elementOrder.removeAll { $0 == element }
        }
        annotationKeys[key] = nil
    }

    func end() {
        if stack.count > 1 { stack.removeLast() }
    }

    /// The element of a tag, made with those of its parents when content is first drawn for it.
    private func element(_ tag: PdfTag, _ pageObject: Int) -> Element {
        if let known = tagged[ObjectIdentifier(tag)] { return known }
        // The parents first, without recursion (a deep document).
        var missing: [PdfTag] = []
        var current: PdfTag? = tag
        while let next = current, tagged[ObjectIdentifier(next)] == nil {
            missing.append(next)
            current = next.parent
        }
        var made = document
        for next in missing.reversed() {
            let parent = next.parent.map { tagged[ObjectIdentifier($0)]! } ?? document
            made = Element(object: file.reserveObject(), role: next.role, alt: next.alt, parent: parent.object, page: pageObject)
            made.scope = next.scope
            elements[made.object] = made
            elementOrder.append(made.object)
            tagged[ObjectIdentifier(next)] = made
            let reference = made.object
            parent.ordered.append((next.key, order, { kids in kids.writeReference(reference) }))
            order += 1
        }
        return made
    }

    /// Starts marked content of a tag's element on a page; returns its MCID. `key` places it among the element's kids.
    func beginTagged(_ tag: PdfTag, _ key: Int64, _ pageObject: Int, _ structParents: Int) -> Int {
        let element = self.element(tag, pageObject)
        let mcid = parentTree[structParents]?.count ?? 0
        parentTree[structParents, default: []].append(element.object)
        let page = element.page
        element.ordered.append((key, order, { kids in
            if pageObject == page {
                kids.writeInteger(Int64(mcid))
                return
            }
            kids.writeDictionary { reference in
                reference.writeName("Type"); reference.writeName("MCR")
                reference.writeName("Pg"); reference.writeReference(pageObject)
                reference.writeName("MCID"); reference.writeInteger(Int64(mcid))
            }
        }))
        order += 1
        return mcid
    }

    /// The /StructParent key of an annotation of a tag's element (a link); `setTaggedAnnotation` names it once written.
    func addTaggedAnnotation(_ tag: PdfTag, _ pageObject: Int) -> Int {
        let element = self.element(tag, pageObject)
        let key = nextKey
        nextKey += 1
        annotationKeys[key] = element.object
        taggedAnnotations[key] = element
        return key
    }

    /// Adds the written annotation of `addTaggedAnnotation` to its element (an object reference, OBJR).
    func setTaggedAnnotation(_ key: Int, _ annotation: Int, _ pageObject: Int) {
        guard let element = taggedAnnotations.removeValue(forKey: key) else { return }
        element.ordered.append((Int64.max, order, { kids in
            kids.writeDictionary { reference in
                reference.writeName("Type"); reference.writeName("OBJR")
                reference.writeName("Obj"); reference.writeReference(annotation)
                reference.writeName("Pg"); reference.writeReference(pageObject)
            }
        }))
        order += 1
    }

    /// Whether an image (a `Figure`) has no alternative text, which PDF/UA forbids.
    var hasFigureWithoutAlt: Bool { elements.values.contains { $0.role == "Figure" && ($0.alt ?? "").isEmpty } }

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
                    // The keys in ascending order (a number tree): pages map to arrays, annotations to their element.
                    for key in (Array(self.parentTree.keys) + Array(self.annotationKeys.keys)).sorted() {
                        nums.writeInteger(Int64(key))
                        if let annotation = self.annotationKeys[key] {
                            nums.writeReference(annotation)
                            continue
                        }
                        nums.writeArray { entry in
                            for element in self.parentTree[key] ?? [] { entry.writeReference(element) }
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
            if let scope = element.scope {
                dict.writeName("A")
                dict.writeDictionary { attributes in
                    attributes.writeName("O"); attributes.writeName("Table")
                    attributes.writeName("Scope"); attributes.writeName(scope)
                }
            }
            dict.writeName("K")
            if !element.ordered.isEmpty {
                dict.writeArray { kids in
                    for kid in element.ordered.sorted(by: { ($0.key, $0.order) < ($1.key, $1.order) }) { kid.write(kids) }
                    for child in element.children { kids.writeReference(child) }
                }
            } else if let reference = element.reference {
                dict.writeDictionary { k in
                    k.writeName("Type"); k.writeName("OBJR")
                    k.writeName("Obj"); k.writeReference(reference.annotation)
                    k.writeName("Pg"); k.writeReference(reference.page)
                }
            } else if let content = element.content {
                let marked: (PdfTokenWriter) -> Void = { k in
                    k.writeName("Type"); k.writeName("MCR")
                    k.writeName("Pg"); k.writeReference(content.page)
                    k.writeName("MCID"); k.writeInteger(Int64(content.mcid))
                }
                if element.children.isEmpty {
                    dict.writeDictionary(marked)
                } else {
                    // Content and elements in it (a form field in a table cell or text box): both are kids, or the
                    // elements would be unreachable from the tree.
                    dict.writeArray { kids in
                        kids.writeDictionary(marked)
                        for child in element.children { kids.writeReference(child) }
                    }
                }
            } else {
                dict.writeArray { kids in
                    for child in element.children { kids.writeReference(child) }
                }
            }
        }
    }
}

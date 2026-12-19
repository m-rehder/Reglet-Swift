import Foundation
import RegletCore

/// Page-level operations on existing PDF files (phase AC): extract a page range or merge several
/// PDFs. The reachable object graph is copied and the page tree rebuilt; inherited page attributes
/// are pushed down. Forms are not carried over; the outline, named destinations, embedded files and
/// the metadata of the reference source are. Signatures do not survive: their values are left out and the signature
/// fields stay empty.
public enum PdfPageOperations {
    private static let inheritableKeys = ["Resources", "MediaBox", "CropBox", "Rotate"]

    /// Extracts the 1-based page range `fromPage...toPage`.
    /// - Throws: `RegletError.invalidArgument` for an invalid range;
    ///   `RegletError.validation` if the PDF is invalid or the range exceeds the page count.
    public static func extract(_ source: [UInt8], fromPage: Int, toPage: Int) throws -> [UInt8] {
        guard fromPage >= 1, toPage >= fromPage else {
            throw RegletError.invalidArgument("The page range \(fromPage)...\(toPage) is invalid.")
        }
        return try ReaderGuard.run("PDF") {
            let file = try load(source)
            let all = try collectPages(file)
            guard toPage <= all.count else {
                throw RegletError.validation("The PDF has only \(all.count) pages.")
            }
            return try write([Document(file: file, pages: Array(all[(fromPage - 1)..<toPage]))],
                             metadataSource: file, outlineSource: file)
        }
    }

    /// Extracts the given 1-based pages (in the given order).
    public static func extract(_ source: [UInt8], pages: [Int]) throws -> [UInt8] {
        try ReaderGuard.run("PDF") {
            let file = try load(source)
            let all = try collectPages(file)
            var selected: [PageEntry] = []
            for page in pages {
                guard page >= 1, page <= all.count else {
                    throw RegletError.validation("Page \(page) is outside 1..\(all.count).")
                }
                selected.append(all[page - 1])
            }
            return try write([Document(file: file, pages: selected)], metadataSource: file, outlineSource: file)
        }
    }

    /// Merges the pages of all sources into one PDF, in the given order.
    public static func merge(_ sources: [[UInt8]]) throws -> [UInt8] {
        try ReaderGuard.run("PDF") {
            var documents: [Document] = []
            for source in sources {
                let file = try load(source)
                documents.append(Document(file: file, pages: try collectPages(file)))
            }
            return try write(documents, metadataSource: documents.first?.file, mergeOutlineSources: documents.map(\.file))
        }
    }

    package struct PageEntry {
        package var page: Int
        package var inherited: PdfDictionary
    }

    private struct Document {
        var file: PdfFile
        var pages: [PageEntry]
    }

    private struct Key: Hashable {
        var file: ObjectIdentifier
        var number: Int
        init(_ file: PdfFile, _ number: Int) { self.file = ObjectIdentifier(file); self.number = number }
    }

    private static func load(_ data: [UInt8]) throws -> PdfFile {
        let file = try PdfFile.load(data)
        if file.isEncrypted {
            throw RegletError.unsupported(
                "Page operations do not support encrypted PDF files; decrypt the file with PdfRewriter first.")
        }
        return file
    }

    /// The page objects with their inherited attributes, top to bottom.
    package static func collectPages(_ file: PdfFile) throws -> [PageEntry] {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              case let .reference(pages)? = catalog["Pages"] else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }
        var result: [PageEntry] = []
        var visited = Set<Int>()
        try walk(file, pages, [:], &result, &visited)
        return result
    }

    private static func walk(
        _ file: PdfFile, _ node: Int, _ inherited: [String: PdfValue], _ pages: inout [PageEntry], _ visited: inout Set<Int>
    ) throws {
        ReaderGuard.ensureStack()
        guard visited.insert(node).inserted, let dictionary = try file.dictionary(.reference(node)) else { return }
        var merged = inherited
        for key in inheritableKeys { if let value = dictionary[key] { merged[key] = value } }
        if let kids = try file.array(dictionary["Kids"]) {
            for kid in kids { if case let .reference(child) = kid { try walk(file, child, merged, &pages, &visited) } }
        } else {
            pages.append(PageEntry(page: node, inherited: PdfDictionary(merged)))
        }
    }

    // MARK: - Writing

    private final class Job {
        let writer = PdfFileWriter()
        var map: [Key: Int] = [:]
        var queue: [(file: PdfFile, newNumber: Int, value: PdfValue)] = []
        var copiedAnnotations = Set<Key>()
        var sourcePages = Set<Key>()
        static let dropped = -1

        func copyReference(_ file: PdfFile, _ oldNumber: Int) throws -> Int {
            let key = Key(file, oldNumber)
            if let existing = map[key] { return existing }
            if sourcePages.contains(key) { map[key] = Self.dropped; return Self.dropped }
            let value = try file.getObject(oldNumber)
            // References to pages that are not copied and to page tree nodes are dropped; following
            // them would pull the complete source document into the result.
            if case let .dictionary(dictionary) = value, let type = try file.name(dictionary["Type"]),
               type == "Page" || type == "Pages" {
                map[key] = Self.dropped
                return Self.dropped
            }
            let newNumber = writer.reserveObject()
            map[key] = newNumber
            queue.append((file, newNumber, value))
            return newNumber
        }

        func remap(_ file: PdfFile, _ value: PdfValue) throws -> PdfValue {
            ReaderGuard.ensureStack()
            switch value {
            case let .reference(number):
                let copied = try copyReference(file, number)
                return copied == Self.dropped ? .null : .reference(copied)
            case let .array(items): return .array(try items.map { try remap(file, $0) })
            case let .dictionary(dictionary): return .dictionary(try remapDictionary(file, dictionary))
            case let .stream(stream):
                return .stream(PdfStreamValue(dictionary: try remapDictionary(file, stream.dictionary), raw: stream.raw))
            default: return value
            }
        }

        func remapDictionary(_ file: PdfFile, _ dictionary: PdfDictionary) throws -> PdfDictionary {
            var entries: [String: PdfValue] = [:]
            for key in dictionary.entries.keys.sorted() {
                let value = dictionary.entries[key]!
                if leavesCopiedAnnotations(file, dictionary, key, value) || PdfPageOperations.isBrokenSignature(file, dictionary, key, value) { continue }
                entries[key] = try remap(file, value)
            }
            return PdfDictionary(entries)
        }

        /// A form field or comment thread links annotations across pages and would carry their data along.
        private func leavesCopiedAnnotations(_ file: PdfFile, _ dictionary: PdfDictionary, _ key: String, _ value: PdfValue) -> Bool {
            guard key == "Parent" || key == "Popup" || key == "IRT", case let .reference(target) = value,
                  dictionary["Rect"] != nil, dictionary["Subtype"] != nil else { return false }
            return !copiedAnnotations.contains(Key(file, target))
        }
    }

    /// Whether an entry belongs to a signature the copy breaks: the signature value of a field (it covers the bytes of the
    /// source file), the catalog's /Perms and /DSS, and the AcroForm's /SigFlags. Left out, the field stays as an empty
    /// signature field; kept, viewers showed the document as tampered with.
    static func isBrokenSignature(_ file: PdfFile, _ dictionary: PdfDictionary, _ key: String, _ value: PdfValue) -> Bool {
        switch key {
        case "V": return ((try? file.dictionary(value)) ?? nil)?["ByteRange"] != nil
        case "Perms", "DSS":
            if case .name("Catalog")? = dictionary["Type"] { return true }
            return false
        case "SigFlags": return dictionary["Fields"] != nil
        default: return false
        }
    }

    private static func write(
        _ documents: [Document], metadataSource: PdfFile? = nil, outlineSource: PdfFile? = nil,
        mergeOutlineSources: [PdfFile]? = nil
    ) throws -> [UInt8] {
        let job = Job()
        let writer = job.writer
        let pagesObject = writer.reserveObject()
        let catalogObject = writer.reserveObject()
        var pageNumbers = Set<Int>()
        var newPages: [Int] = []
        var outlinePageMap: [Int: Int] = [:]
        var mergedPageMap: [Key: Int] = [:]

        // Every page of a source, also one without /Type: only the selected ones are copied.
        for document in documents {
            for page in try collectPages(document.file) { job.sourcePages.insert(Key(document.file, page.page)) }
        }

        for document in documents {
            let file = document.file
            for entry in document.pages {
                if case let .dictionary(pageDictionary) = try file.getObject(entry.page),
                   let annotations = try file.array(pageDictionary["Annots"]) {
                    for case let .reference(number) in annotations { job.copiedAnnotations.insert(Key(file, number)) }
                }
                let newNumber = writer.reserveObject()
                pageNumbers.insert(newNumber)
                newPages.append(newNumber)
                // References to a copied page (annotation /P, link destinations) point to its copy.
                if job.map[Key(file, entry.page)] == nil { job.map[Key(file, entry.page)] = newNumber }
                job.queue.append((file, newNumber, .dictionary(try buildPage(file, entry.page, entry.inherited))))
                mergedPageMap[Key(file, entry.page)] = newNumber
                if let outlineSource, outlineSource === file { outlinePageMap[entry.page] = newNumber }
            }
        }

        // AF17: carry the metadata (Info dictionary and catalog XMP stream) of the reference source.
        var infoObject: Int?
        var metadataObject: Int?
        var outputIntents: PdfValue?
        // The copied pages lose the structure tree, so a PDF/UA claim of the metadata goes.
        var dropsUaClaim = false
        if let source = metadataSource {
            if case let .reference(number)? = source.trailer["Info"] { infoObject = try job.copyReference(source, number) }
            if let sourceCatalog = try source.dictionary(source.trailer["Root"]),
               case let .reference(number)? = sourceCatalog["Metadata"] {
                // A PDF/A claim survives only when every page comes from the same PDF/A part; the output
                // intent goes with it. Otherwise the metadata would promise too much.
                let part = try PdfAIdentity.part(source)
                var samePart = true
                if part != nil { for document in documents where try PdfAIdentity.part(document.file) != part { samePart = false } }
                if part == nil || samePart {
                    metadataObject = try job.copyReference(source, number)
                    dropsUaClaim = try PdfAIdentity.claimsPdfUA(source)
                    if part != nil, let intents = sourceCatalog["OutputIntents"] { outputIntents = try job.remap(source, intents) }
                }
            }
        }

        // AF17: carry the reference source's embedded-file name tree (filespecs + streams).
        var embeddedFiles: [(name: String, filespec: PdfValue)] = []
        var embeddedNamesObject: Int?
        var associatedFiles: PdfValue?
        if let source = outlineSource {
            embeddedFiles = try collectEmbeddedFiles(source)
            if !embeddedFiles.isEmpty {
                // PDF/A-3 (6.8) links every embedded file through the catalog's /AF array.
                if let af = try source.dictionary(source.trailer["Root"])?["AF"] { associatedFiles = try job.remap(source, af) }
                embeddedNamesObject = writer.reserveObject()
                for index in embeddedFiles.indices {
                    embeddedFiles[index].filespec = try job.remap(source, embeddedFiles[index].filespec)
                }
            }
        }

        var index = 0
        while index < job.queue.count {
            let (file, newNumber, value) = job.queue[index]
            index += 1
            var remapped = try job.remap(file, value)
            if case let .dictionary(page) = remapped, pageNumbers.contains(newNumber) {
                var entries = page.entries
                entries["Parent"] = .reference(pagesObject)
                remapped = .dictionary(PdfDictionary(entries))
            }
            if case let .stream(stream) = remapped, dropsUaClaim, newNumber == metadataObject, case let .stream(original) = value {
                // Written decoded, so a compressed XMP loses its claim too.
                let entries = stream.dictionary.entries.filter { $0.key != "Filter" && $0.key != "DecodeParms" }
                writer.writeStreamObject(newNumber, PdfAIdentity.withoutPdfUA(try file.decodeStream(original)), serializeDictionary(PdfDictionary(entries)))
            } else if case let .stream(stream) = remapped {
                writer.writeStreamObject(newNumber, stream.raw, serializeDictionary(stream.dictionary))
            } else {
                writer.writeObject(newNumber) { writeValue($0, remapped) }
            }
        }

        writer.writeObject(pagesObject) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Type"); dictionary.writeName("Pages")
                dictionary.writeName("Count"); dictionary.writeInteger(Int64(newPages.count))
                dictionary.writeName("Kids")
                dictionary.writeArray { array in for page in newPages { array.writeReference(page) } }
            }
        }

        let outlineObject: Int?
        let destNamesObject: Int?
        if let outlineSource {
            outlineObject = writeOutline(writer, filterOutline(try readOutlineTree(outlineSource)) { outlinePageMap[$0] })
            destNamesObject = writeNamedDestinations(writer, try collectNamedDestinations(outlineSource), outlinePageMap)
        } else {
            outlineObject = try writeMergedOutline(writer, mergeOutlineSources, mergedPageMap)
            destNamesObject = nil
        }

        if !embeddedFiles.isEmpty, let embeddedObject = embeddedNamesObject {
            writer.writeObject(embeddedObject) { tokens in
                tokens.writeDictionary { dictionary in
                    dictionary.writeName("Names")
                    dictionary.writeArray { array in
                        for (name, filespec) in embeddedFiles {
                            array.writeLiteralString(name)
                            writeValue(array, filespec)
                        }
                    }
                }
            }
        }

        writer.writeObject(catalogObject) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Type"); dictionary.writeName("Catalog")
                dictionary.writeName("Pages"); dictionary.writeReference(pagesObject)
                if let metadataObject { dictionary.writeName("Metadata"); dictionary.writeReference(metadataObject) }
                if let outputIntents { dictionary.writeName("OutputIntents"); writeValue(dictionary, outputIntents) }
                if let associatedFiles { dictionary.writeName("AF"); writeValue(dictionary, associatedFiles) }
                if let outlineObject { dictionary.writeName("Outlines"); dictionary.writeReference(outlineObject) }
                if destNamesObject != nil || embeddedNamesObject != nil {
                    dictionary.writeName("Names")
                    dictionary.writeDictionary { entries in
                        if let destNamesObject { entries.writeName("Dests"); entries.writeReference(destNamesObject) }
                        if let embeddedNamesObject { entries.writeName("EmbeddedFiles"); entries.writeReference(embeddedNamesObject) }
                    }
                }
            }
        }

        let id = metadataSource.map { PdfAIdentity.fileId($0) } ?? (nil, nil)
        writer.complete(rootObjectNumber: catalogObject, infoObjectNumber: infoObject, idOriginal: id.0, idChanging: id.1)
        return writer.data
    }

    // MARK: - Outline

    package struct OutlineNode {
        package var title: String
        package var pageObject: Int
        package var y: Double
        package var children: [OutlineNode]
    }

    private final class OutlineEntry {
        let number: Int
        let node: OutlineNode
        let parent: Int
        var prev: Int?, next: Int?, first: Int?, last: Int?
        var count = 0
        init(_ number: Int, _ node: OutlineNode, _ parent: Int) { self.number = number; self.node = node; self.parent = parent }
    }

    private static func writeOutline(_ writer: PdfFileWriter, _ nodes: [OutlineNode]) -> Int? {
        guard !nodes.isEmpty else { return nil }
        let root = writer.reserveObject()
        var entries: [Int: OutlineEntry] = [:]
        let (first, last, count) = reserveOutline(nodes, root, writer, &entries)

        for entry in entries.values.sorted(by: { $0.number < $1.number }) {
            writer.writeObject(entry.number) { tokens in
                tokens.writeDictionary { dictionary in
                    dictionary.writeName("Title"); dictionary.writeLiteralString(entry.node.title)
                    dictionary.writeName("Parent"); dictionary.writeReference(entry.parent)
                    if let previous = entry.prev { dictionary.writeName("Prev"); dictionary.writeReference(previous) }
                    if let next = entry.next { dictionary.writeName("Next"); dictionary.writeReference(next) }
                    dictionary.writeName("Dest")
                    dictionary.writeArray { destination in
                        destination.writeReference(entry.node.pageObject)
                        destination.writeName("XYZ")
                        destination.writeNumber(0); destination.writeNumber(entry.node.y); destination.writeNumber(0)
                    }
                    if let childFirst = entry.first, let childLast = entry.last {
                        dictionary.writeName("First"); dictionary.writeReference(childFirst)
                        dictionary.writeName("Last"); dictionary.writeReference(childLast)
                        dictionary.writeName("Count"); dictionary.writeInteger(Int64(entry.count))
                    }
                }
            }
        }
        writer.writeObject(root) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Type"); dictionary.writeName("Outlines")
                dictionary.writeName("First"); dictionary.writeReference(first!)
                dictionary.writeName("Last"); dictionary.writeReference(last!)
                dictionary.writeName("Count"); dictionary.writeInteger(Int64(count))
            }
        }
        return root
    }

    private static func reserveOutline(
        _ nodes: [OutlineNode], _ parent: Int, _ writer: PdfFileWriter, _ entries: inout [Int: OutlineEntry]
    ) -> (first: Int?, last: Int?, count: Int) {
        ReaderGuard.ensureStack()
        var first: Int?, last: Int?, previous: Int?
        var count = 0
        for node in nodes {
            let number = writer.reserveObject()
            let entry = OutlineEntry(number, node, parent)
            entry.prev = previous
            entries[number] = entry
            if let previous { entries[previous]!.next = number }
            if first == nil { first = number }
            last = number
            count += 1
            if !node.children.isEmpty {
                let child = reserveOutline(node.children, number, writer, &entries)
                entry.first = child.first
                entry.last = child.last
                entry.count = child.count
                count += child.count
            }
            previous = number
        }
        return (first, last, count)
    }

    private static func filterOutline(_ nodes: [OutlineNode], _ pageMap: (Int) -> Int?) -> [OutlineNode] {
        ReaderGuard.ensureStack()
        var result: [OutlineNode] = []
        for node in nodes {
            let children = filterOutline(node.children, pageMap)
            if node.pageObject >= 0, let page = pageMap(node.pageObject) {
                var kept = node
                kept.pageObject = page
                kept.children = children
                result.append(kept)
            } else {
                result += children
            }
        }
        return result
    }

    package static func readOutlineTree(_ file: PdfFile) throws -> [OutlineNode] {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              case let .reference(reference)? = catalog["Outlines"],
              let outline = try file.dictionary(.reference(reference)) else { return [] }
        var visited = Set<Int>()
        return try readOutlineSiblings(file, outline["First"], &visited)
    }

    private static func readOutlineSiblings(_ file: PdfFile, _ start: PdfValue?, _ visited: inout Set<Int>) throws -> [OutlineNode] {
        ReaderGuard.ensureStack()
        var result: [OutlineNode] = []
        var value = start
        var guardCount = 0
        while case let .reference(number)? = value, visited.insert(number).inserted, guardCount < 100_000 {
            guardCount += 1
            guard let node = try file.dictionary(.reference(number)) else { break }
            let destination = try outlineDestination(file, node)
            var title = ""
            if case let .string(bytes)? = node["Title"] { title = PdfTextString.decode(bytes) }
            result.append(OutlineNode(
                title: title, pageObject: destination?.page ?? -1, y: destination?.y ?? 0,
                children: try readOutlineSiblings(file, node["First"], &visited)))
            value = node["Next"]
        }
        return result
    }

    private static func writeMergedOutline(
        _ writer: PdfFileWriter, _ sources: [PdfFile]?, _ pageMap: [Key: Int]
    ) throws -> Int? {
        guard let sources else { return nil }
        var nodes: [OutlineNode] = []
        for source in sources {
            nodes += filterOutline(try readOutlineTree(source)) { pageMap[Key(source, $0)] }
        }
        return writeOutline(writer, nodes)
    }

    private static func outlineDestination(_ file: PdfFile, _ node: PdfDictionary) throws -> (page: Int, y: Double)? {
        var destination = node["Dest"]
        if destination == nil, let action = try file.dictionary(node["A"]), try file.name(action["S"]) == "GoTo" {
            destination = action["D"]
        }
        return try pageDestination(file, destination)
    }

    private static func pageDestination(_ file: PdfFile, _ value: PdfValue?) throws -> (page: Int, y: Double)? {
        guard let array = try file.array(value), !array.isEmpty, case let .reference(page) = array[0] else { return nil }
        let y = array.count > 3 ? try file.number(array[3]) ?? 0 : 0
        return (page, y)
    }

    package static func collectNamedDestinations(_ file: PdfFile) throws -> [(name: String, page: Int, y: Double)] {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let names = try file.dictionary(catalog["Names"]) else { return [] }
        var items: [(name: String, page: Int, y: Double)] = []
        var visited = Set<Int>()
        try collectNameTree(file, names["Dests"], &visited) { name, value in
            if let destination = try pageDestination(file, value) { items.append((name, destination.page, destination.y)) }
        }
        return items
    }

    private static func collectEmbeddedFiles(_ file: PdfFile) throws -> [(name: String, filespec: PdfValue)] {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let names = try file.dictionary(catalog["Names"]) else { return [] }
        var items: [(name: String, filespec: PdfValue)] = []
        var visited = Set<Int>()
        try collectNameTree(file, names["EmbeddedFiles"], &visited) { name, value in items.append((name, value)) }
        return items
    }

    private static func collectNameTree(
        _ file: PdfFile, _ value: PdfValue?, _ visited: inout Set<Int>, _ visit: (String, PdfValue) throws -> Void
    ) throws {
        ReaderGuard.ensureStack()
        guard let tree = try file.dictionary(value) else { return }
        if let array = try file.array(tree["Names"]) {
            var index = 0
            while index + 1 < array.count {
                if case let .string(bytes) = array[index] { try visit(PdfTextString.decode(bytes), array[index + 1]) }
                index += 2
            }
        }
        if let kids = try file.array(tree["Kids"]) {
            for case let .reference(number) in kids where visited.insert(number).inserted {
                try collectNameTree(file, .reference(number), &visited, visit)
            }
        }
    }

    private static func writeNamedDestinations(
        _ writer: PdfFileWriter, _ items: [(name: String, page: Int, y: Double)], _ pageMap: [Int: Int]
    ) -> Int? {
        let kept = items.filter { pageMap[$0.page] != nil }
        guard !kept.isEmpty else { return nil }
        let number = writer.reserveObject()
        writer.writeObject(number) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Names")
                dictionary.writeArray { array in
                    for item in kept {
                        array.writeLiteralString(item.name)
                        array.writeArray { destination in
                            destination.writeReference(pageMap[item.page]!)
                            destination.writeName("XYZ")
                            destination.writeNumber(0); destination.writeNumber(item.y); destination.writeNumber(0)
                        }
                    }
                }
            }
        }
        return number
    }

    private static func buildPage(_ file: PdfFile, _ pageNumber: Int, _ inherited: PdfDictionary) throws -> PdfDictionary {
        guard let page = try file.dictionary(try file.getObject(pageNumber)) else {
            throw RegletError.validation("PDF page \(pageNumber) is not a dictionary.")
        }
        var entries = page.entries
        for key in inheritableKeys where entries[key] == nil {
            if let value = inherited[key] { entries[key] = value }
        }
        entries["Type"] = .name("Page")
        entries["Parent"] = nil
        return PdfDictionary(entries)
    }

    // MARK: - Serialising

    static func serializeDictionary(_ dictionary: PdfDictionary) -> String {
        let tokens = PdfTokenWriter()
        for key in dictionary.entries.keys.sorted() where key != "Length" {
            tokens.writeParsedName(key)
            writeValue(tokens, dictionary.entries[key]!)
        }
        return String(decoding: tokens.bytes, as: UTF8.self)
    }

    static func writeValue(_ writer: PdfTokenWriter, _ value: PdfValue) {
        switch value {
        case .null: writer.writeNull()
        case let .boolean(flag): writer.writeBoolean(flag)
        case let .integer(number): writer.writeInteger(number)
        case let .real(number): writer.writeExactNumber(number)
        case let .string(bytes): writer.writeLiteralString(bytes)
        case let .name(name): writer.writeParsedName(name)
        case let .reference(number): writer.writeReference(number)
        case let .array(items): writer.writeArray { inner in for item in items { writeValue(inner, item) } }
        case let .dictionary(dictionary):
            writer.writeDictionary { inner in
                for key in dictionary.entries.keys.sorted() {
                    inner.writeParsedName(key)
                    writeValue(inner, dictionary.entries[key]!)
                }
            }
        case let .stream(stream): writeValue(writer, .dictionary(stream.dictionary))
        }
    }
}

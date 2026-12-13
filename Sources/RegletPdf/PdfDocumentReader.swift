import Foundation
import RegletCore

/// Extracts text from a PDF (subset) into the content model. Supports classic
/// xref tables, xref streams and object streams (PDF 1.5+) as well as filtered
/// content streams (FlateDecode, LZWDecode, ASCII85Decode, ASCIIHexDecode,
/// RunLengthDecode including `/DecodeParms` predictor); text is decoded via the
/// ToUnicode CMap (Type0/Identity-H) or WinAnsi (simple fonts). Position and
/// layout are grouped into paragraphs, but not exactly preserved.
public enum PdfDocumentReader {
    private static let maxPageTreeDepth = 256

    /// Reads a PDF from the bytes into the content model.
    /// - Throws: `RegletError.validation` if the file is malformed.
    public static func read(
        _ input: [UInt8], options: PdfReadOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> ReadResult {
        try ReaderGuard.run("PDF") {
            try readCore(input, options.password, options.recoverStructure, options.recoverStructure && options.recoverFormulas, isCancelled)
        }
    }

    /// Extracts the text of each page of a PDF (phase AC, AC05).
    /// - Returns: the text of the pages in document order.
    public static func readPageTexts(
        _ input: [UInt8], options: PdfReadOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> [String] {
        try ReaderGuard.run("PDF") {
            try readPageTextsCore(input, options.password, isCancelled)
        }
    }

    /// Reads the non-link annotations of a PDF (OF-F01): sticky notes, highlights, stamps and
    /// free text boxes. A link annotation and an unknown subtype are ignored.
    /// - Throws: `RegletError.validation` if the file is malformed or the password is wrong.
    public static func readAnnotations(
        _ input: [UInt8], options: PdfReadOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> [PdfAnnotation] {
        try ReaderGuard.run("PDF") {
            let file = try PdfFile.load(input, password: options.password)
            guard let catalog = try file.dictionary(file.trailer["Root"]),
                  let pagesRoot = try file.dictionary(catalog["Pages"]) else {
                throw RegletError.validation("PDF catalog or page tree is missing.")
            }
            var pages: [PageEntry] = []
            var visited: Set<ObjectIdentifier> = []
            try collectPages(file, pagesRoot, PageEntry(page: pagesRoot, resources: nil, mediaBox: nil), &pages, &visited)
            var result: [PdfAnnotation] = []
            for (index, page) in pages.enumerated() {
                if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
                for item in try file.array(page.page["Annots"]) ?? [] {
                    if let annot = try file.dictionary(item), let annotation = try readAnnotation(file, annot, index + 1) {
                        result.append(annotation)
                    }
                }
            }
            return result
        }
    }

    /// Reads one annotation dictionary; nil for a link or an unknown subtype.
    private static func readAnnotation(_ file: PdfFile, _ annot: PdfDictionary, _ page: Int) throws -> PdfAnnotation? {
        let kind: PdfAnnotationKind
        switch try file.name(annot["Subtype"]) {
        case "Text": kind = .text
        case "Highlight": kind = .highlight
        case "Stamp": kind = .stamp
        case "FreeText": kind = .freeText
        default: return nil
        }
        guard let rect = try file.array(annot["Rect"]), rect.count == 4 else { return nil }
        var numbers: [Double] = []
        for item in rect {
            guard let number = try file.number(item) else { return nil }
            numbers.append(number)
        }
        return try PdfAnnotation(
            kind: kind, page: page, x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]),
            width: max(abs(numbers[2] - numbers[0]), 0.01), height: max(abs(numbers[3] - numbers[1]), 0.01),
            content: pdfText(file, annot["Contents"]), author: pdfText(file, annot["T"]),
            subject: pdfText(file, annot["Subj"]), color: annotationColor(file, annot["C"]),
            icon: file.name(annot["Name"]))
    }

    /// The colour array of an annotation (three components in 0–1).
    private static func annotationColor(_ file: PdfFile, _ value: PdfValue?) throws -> Color? {
        guard let components = try file.array(value), components.count == 3 else { return nil }
        var channels: [UInt8] = []
        for item in components {
            guard let number = try file.number(item) else { return nil }
            channels.append(UInt8(min(max((number * 255).rounded(), 0), 255)))
        }
        return Color(r: channels[0], g: channels[1], b: channels[2])
    }

    // MARK: - Page texts

    private static func readPageTextsCore(
        _ input: [UInt8], _ password: String?, _ isCancelled: () -> Bool
    ) throws -> [String] {
        let file = try PdfFile.load(input, password: password)
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let pagesRoot = try file.dictionary(catalog["Pages"]) else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }

        var pages: [PageEntry] = []
        var visited: Set<ObjectIdentifier> = []
        try collectPages(
            file, pagesRoot, PageEntry(page: pagesRoot, resources: nil, mediaBox: nil),
            &pages, &visited)

        let context = ExtractionContext(file)
        var texts: [String] = []
        texts.reserveCapacity(pages.count)
        for page in pages {
            if isCancelled() {
                throw RegletError.write("The read operation was cancelled.")
            }
            let extracted = try context.extract(page)
            texts.append(buildPageText(extracted.segments))
        }
        return texts
    }

    private static func buildPageText(_ segments: [PdfTextSegment]) -> String {
        if segments.isEmpty { return "" }

        // Group the segments into lines by their baseline y (tolerance from the
        // font size), top to bottom and left to right within a line.
        var lines: [[PdfTextSegment]] = []
        for segment in segments.sorted(by: { $0.y > $1.y }) {
            let tolerance = max(1, segment.size * 0.3)
            if let last = lines.last, let first = last.first,
               abs(first.y - segment.y) <= tolerance {
                lines[lines.count - 1].append(segment)
            } else {
                lines.append([segment])
            }
        }

        var builder = ""
        for line in lines {
            if !builder.isEmpty { builder.append("\n") }
            var text = ""
            var previous: PdfTextSegment?
            for segment in line.sorted(by: { $0.x < $1.x }) {
                if let previous, needsSpace(previous, segment) {
                    text.append(" ")
                }
                text.append(segment.text)
                previous = segment
            }
            builder.append(isReversibleRightToLeft(text) ? reverseTextElements(text) : text)
        }
        return builder
    }

    // MARK: - Model

    private static func readCore(
        _ input: [UInt8], _ password: String?, _ recover: Bool, _ formulas: Bool, _ isCancelled: () -> Bool
    ) throws -> ReadResult {
        let file = try PdfFile.load(input, password: password)
        var warnings = Warnings()
        let metadata = try readMetadata(file)
        var numbering: [NumberingDefinition] = []
        let sections = try readPages(file, &warnings, recover, formulas, &numbering, isCancelled)
        var result = sections
        if result.isEmpty {
            result.append(try Section(blocks: []))
        }

        let document = try PortableDocument(metadata, sections: result, numbering: numbering)
        return ReadResult(document: document, warnings: warnings.items)
    }

    private static func readMetadata(_ file: PdfFile) throws -> DocumentMetadata {
        guard let info = try file.dictionary(file.trailer["Info"]) else {
            return DocumentMetadata()
        }

        var keywords: [String]?
        if let keywordText = try pdfText(file, info["Keywords"]),
           !keywordText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keywords = keywordText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        // Keys outside the standard Info dictionary are custom properties.
        var customProperties: [String: String]?
        for (name, value) in info.entries where !standardInfoKeys.contains(name) {
            if let text = try pdfText(file, value) {
                customProperties = customProperties ?? [:]
                customProperties?[name] = text
            }
        }

        return DocumentMetadata(
            title: try pdfText(file, info["Title"]),
            author: try pdfText(file, info["Author"]),
            creator: try pdfText(file, info["Creator"]),
            subject: try pdfText(file, info["Subject"]),
            keywords: keywords,
            created: parsePdfDate(try pdfText(file, info["CreationDate"])),
            customProperties: customProperties)
    }

    /// The standard keys of the PDF Info dictionary; other keys are custom properties.
    private static let standardInfoKeys: Set<String> = [
        "Title", "Author", "Subject", "Keywords", "Creator", "Producer", "CreationDate", "ModDate", "Trapped",
    ]

    private static func readPages(
        _ file: PdfFile, _ warnings: inout Warnings, _ recover: Bool, _ formulas: Bool,
        _ numbering: inout [NumberingDefinition], _ isCancelled: () -> Bool
    ) throws -> [Section] {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let pagesRoot = try file.dictionary(catalog["Pages"]) else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }

        var pages: [PageEntry] = []
        var visited: Set<ObjectIdentifier> = []
        try collectPages(
            file, pagesRoot, PageEntry(page: pagesRoot, resources: nil, mediaBox: nil),
            &pages, &visited)

        let context = ExtractionContext(file)
        var sections: [Section] = []
        var pageLines: [[Line]] = []
        var pageSizes: [PageSize] = []
        for page in pages {
            if isCancelled() {
                throw RegletError.write("The read operation was cancelled.")
            }

            let mediaBox = try readMediaBox(file, page.mediaBox)
            if mediaBox == nil, page.mediaBox != nil, !warnings.items.contains(where: { $0.message.contains("MediaBox") }) {
                warnings.items.append(ReadWarning(
                    "PDF: a page has an invalid /MediaBox (empty or larger than \(Int(maxPageExtent)) units); A4 is used."))
            }
            let size = mediaBox ?? .a4
            if recover {
                let extracted = try context.extractWithImages(page)
                warnings.warnUnmapped(extracted.unmapped)
                if extracted.segments.contains(where: { !$0.rule && !$0.path }), extracted.segments.filter({ !$0.rule && !$0.path }).allSatisfy({ $0.image >= 0 }),
                   !warnings.items.contains(where: { $0.message.contains("OCR") }) {
                    warnings.items.append(ReadWarning("PDF: a page consists of images only (a scan?); there is no OCR, so no text is recovered."))
                }
                if extracted.segments.contains(where: { $0.rotated })
                    && !warnings.items.contains(where: { $0.message.contains("rotated") }) {
                    warnings.items.append(ReadWarning("PDF: rotated text (a margin stamp, a sideways label) was left out when recovering the structure."))
                }
                let pageSegments = formulas ? resolveOperatorShapes(extracted.segments) : extracted.segments
                var lines = buildPageLines(pageSegments.filter { $0.image < 0 && !$0.rotated && !$0.rule && !$0.path }, size.width.points, &warnings.items)
                var decoded: [Int: ImageBlock?] = [:]
                for segment in extracted.segments where segment.image >= 0 {
                    let image: ImageBlock?
                    if let known = decoded[segment.image] {
                        image = known
                    } else {
                        image = PdfImageRecovery.decode(file, extracted.images[segment.image], &warnings.items)
                        decoded[segment.image] = .some(image)
                    }
                    if let image {
                        let line = Line(y: segment.y, size: segment.size, runs: [], last: nil)
                        line.segments.append(segment)
                        line.image = try ImageBlock(
                            image.data, mediaType: image.mediaType,
                            width: Length(points: max(1, segment.endX - segment.x)),
                            height: Length(points: max(1, segment.size)))
                        lines.append(line)
                    }
                }
                // Text lines keep their order (a column page is left column, then right column); images go in by height.
                var ordered = lines.filter { $0.image == nil }
                let pictures = lines.filter { $0.image != nil }.enumerated().sorted { a, b in
                    a.element.y != b.element.y ? a.element.y > b.element.y : a.offset < b.offset
                }.map(\.element)
                for picture in pictures {
                    let at = ordered.firstIndex { $0.image == nil && $0.y < picture.y }
                    let after = ordered.lastIndex { $0.image != nil }
                    ordered.insert(picture, at: at == nil ? ordered.count : max(at!, (after ?? -1) + 1))
                }
                if formulas {
                    ordered = try recoverFormulas(
                        ordered, pageSegments.filter { $0.rule },
                        pageSegments.filter { ($0.path && ($0.text == "" || $0.text == "|")) || $0.image >= 0 }, &warnings.items)
                }
                pageLines.append(ordered)
                pageSizes.append(size)
                sections.append(try Section(blocks: [], pageSize: size, margins: .normal))
                continue
            }

            let extracted = try context.extract(page)
            warnings.warnUnmapped(extracted.unmapped)

            sections.append(try Section(
                blocks: buildBlocks(extracted.segments),
                pageSize: size,
                margins: .normal))
        }

        if recover {
            let recovered = try StructureRecovery(
                pageLines, pageSizes, &warnings.items, &numbering)
                .run(into: &warnings.items, &numbering, isCancelled)
            if Set(pageSizes).count > 1 {
                warnings.items.append(ReadWarning("PDF: the pages have different sizes; the recovered document uses the size of the first page."))
            }

            // One flowing section: the page boundaries of the PDF are not page breaks of the document.
            sections = [try Section(blocks: recovered, pageSize: pageSizes.first ?? .a4, margins: .normal)]
        }
        return sections
    }

    /// A page with its inheritable attributes (ISO 32000-1, 7.7.3.4) resolved.
    struct PageEntry {
        let page: PdfDictionary
        let resources: PdfDictionary?
        let mediaBox: PdfValue?
    }

    static func collectPages(
        _ file: PdfFile, _ node: PdfDictionary, _ inherited: PageEntry,
        _ pages: inout [PageEntry], _ visited: inout Set<ObjectIdentifier>
    ) throws {
        try collectPages(file, node, inherited, &pages, &visited, depth: 0)
    }

    static func collectPages(
        _ file: PdfFile, _ node: PdfDictionary, _ inherited: PageEntry,
        _ pages: inout [PageEntry], _ visited: inout Set<ObjectIdentifier>, depth: Int
    ) throws {
        // A page tree with a cycle or extreme depth would otherwise blow the
        // stack (a crash would terminate the whole process).
        if depth > maxPageTreeDepth {
            throw RegletError.validation("The PDF page tree is nested too deeply.")
        }
        guard visited.insert(ObjectIdentifier(node)).inserted else {
            throw RegletError.validation("The PDF page tree contains a cycle.")
        }

        let entry = PageEntry(
            page: node,
            resources: try file.dictionary(node["Resources"]) ?? inherited.resources,
            mediaBox: node["MediaBox"] ?? inherited.mediaBox)

        if try file.name(node["Type"]) == "Page" || node["Kids"] == nil {
            pages.append(entry)
            return
        }

        guard let kids = try file.array(node["Kids"]) else { return }
        for kid in kids {
            if let child = try file.dictionary(kid) {
                try collectPages(
                    file, child, entry, &pages, &visited, depth: depth + 1)
            }
        }
    }

    /// Per-document extraction state: font decoders are built once per font
    /// dictionary (a font is usually shared by all pages) and form XObjects are
    /// resolved from the resources.
    private final class ExtractionContext {
        private let file: PdfFile
        private var decoders: [ObjectIdentifier: PdfFontDecoder] = [:]

        init(_ file: PdfFile) { self.file = file }

        private var pageImages: [PdfStreamValue] = []
        private var imageIndex: [ObjectIdentifier: Int] = [:]

        /// Looks image XObjects up by name in `resources` and registers them in the page's image list.
        private func imageLookup(_ resources: PdfDictionary?) -> (String) -> Int? {
            { [self] name in
                guard let resources,
                      let xobjects = try? file.dictionary(resources["XObject"]),
                      let stream = try? file.getStream(xobjects[name]),
                      (try? file.name(stream.dictionary["Subtype"])) == "Image" else { return nil }
                let key = ObjectIdentifier(stream.dictionary)
                if let index = imageIndex[key] { return index }
                let index = pageImages.count
                pageImages.append(stream)
                imageIndex[key] = index
                return index
            }
        }

        /// Text segments and the image XObjects of the page, also those inside form XObjects (segments with image >= 0 index `images`).
        func extractWithImages(
            _ page: PageEntry
        ) throws -> (segments: [PdfTextSegment], unmapped: Bool, images: [PdfStreamValue]) {
            pageImages = []
            imageIndex = [:]
            let result = try PdfTextExtractor.extract(
                readContents(file, page.page),
                try fonts(page.resources),
                forms(page.resources, withImages: true),
                images: imageLookup(page.resources))
            return (result.segments, result.unmapped, pageImages)
        }

        func extract(_ page: PageEntry) throws -> (segments: [PdfTextSegment], unmapped: Bool) {
            try PdfTextExtractor.extract(
                readContents(file, page.page),
                try fonts(page.resources),
                forms(page.resources))
        }

        private func fonts(_ resources: PdfDictionary?) throws -> [String: PdfFontDecoder] {
            var fonts: [String: PdfFontDecoder] = [:]
            guard let resources,
                  let fontDictionary = try file.dictionary(resources["Font"]) else {
                return fonts
            }
            for (name, value) in fontDictionary.entries {
                guard let font = try file.dictionary(value) else { continue }
                let key = ObjectIdentifier(font)
                let decoder: PdfFontDecoder
                if let existing = decoders[key] {
                    decoder = existing
                } else {
                    decoder = try PdfFontDecoder.create(file, font)
                    decoders[key] = decoder
                }
                fonts[name] = decoder
            }
            return fonts
        }

        private func forms(
            _ resources: PdfDictionary?, withImages: Bool = false
        ) -> (String) throws -> PdfTextExtractor.FormXObject? {
            { [file] name in
                guard let resources,
                      let xobjects = try file.dictionary(resources["XObject"]),
                      let stream = try file.getStream(xobjects[name]),
                      try file.name(stream.dictionary["Subtype"]) == "Form" else {
                    return nil
                }
                // A form without its own resources uses those of the page
                // (PDF 1.1 behavior).
                let formResources = try file.dictionary(stream.dictionary["Resources"]) ?? resources
                let matrix = try file.array(stream.dictionary["Matrix"])?.map {
                    try file.number($0) ?? 0
                } ?? []
                return PdfTextExtractor.FormXObject(
                    content: try file.decodeStream(stream),
                    fonts: try self.fonts(formResources),
                    forms: self.forms(formResources, withImages: withImages),
                    matrix: matrix,
                    images: withImages ? self.imageLookup(formResources) : nil)
            }
        }
    }

    // The rasterizer (RegletImaging) reads pages with it too.
    package static func readContents(_ file: PdfFile, _ page: PdfDictionary) throws -> [UInt8] {
        let contents = page["Contents"]
        var output: [UInt8] = []

        switch try file.resolve(contents) {
        case let .stream(stream):
            output.append(contentsOf: try file.decodeStream(stream))
        case let .array(array):
            for item in array {
                if let stream = try file.getStream(item) {
                    output.append(contentsOf: try file.decodeStream(stream))
                    output.append(UInt8(ascii: "\n"))
                }
            }
        default:
            break
        }
        try ReaderGuard.checkDecodedLength(output.count, "PDF page content")
        return output
    }

    /// The largest page side a PDF may have (ISO 32000-1, annex C: 14,400 units). The structure
    /// recovery walks a page in steps of one point, so a huge side from a damaged file kept it busy.
    private static let maxPageExtent = 14_400.0

    static func readMediaBox(_ file: PdfFile, _ mediaBox: PdfValue?) throws -> PageSize? {
        guard let box = try file.array(mediaBox), box.count == 4 else { return nil }
        var values: [Double] = []
        for item in box {
            guard let number = try file.number(item) else { return nil }
            values.append(number)
        }
        let width = abs(values[2] - values[0])
        let height = abs(values[3] - values[1])
        guard width > 0, width <= maxPageExtent, height > 0, height <= maxPageExtent else { return nil }
        return try? PageSize(width: Length(points: width), height: Length(points: height))
    }

    // MARK: - Blocks

    /// Groups text pieces into lines and lines into paragraphs (heuristic).
    private static func buildBlocks(_ segments: [PdfTextSegment]) -> [Block] {
        buildBlocks(buildLines(segments))
    }

    static func buildLines(_ segments: [PdfTextSegment]) -> [Line] {
        // Top to bottom, left to right: a content stream may draw in any order.
        let ordered = segments.enumerated().sorted { a, b in
            a.element.y != b.element.y ? a.element.y > b.element.y
                : a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
        }.map(\.element)
        // Pieces on nearly the same height form a line; superscripts and subscripts (a little higher or lower,
        // smaller) belong to it and are put in horizontal order afterwards.
        var groups: [(y: Double, size: Double, members: [PdfTextSegment])] = []
        for segment in ordered {
            if let last = groups.last, abs(last.y - segment.y) <= max(1, max(segment.size, last.size) * 0.5) {
                groups[groups.count - 1].members.append(segment)
                // The baseline of a line is the one of its largest piece, not of a superscript.
                if segment.size > last.size {
                    groups[groups.count - 1].y = segment.y
                    groups[groups.count - 1].size = segment.size
                }
            } else {
                groups.append((segment.y, segment.size, [segment]))
            }
        }

        var lines: [Line] = []
        for group in groups {
            let members = group.members.enumerated().sorted { a, b in
                a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
            }.map(\.element)
            var main = members[0]
            for member in members where member.size > main.size { main = member }
            let first = members[0]
            let line = Line(
                y: main.y, size: main.size,
                runs: [try! TextRun(text: first.text, bold: first.bold, italic: first.italic)],
                last: first)
            line.segments.append(first)
            for segment in members.dropFirst() {
                if let previous = line.last, needsSpace(previous, segment) {
                    line.runs.append(TextRun(text: " "))
                }
                line.runs.append(try! TextRun(text: segment.text, bold: segment.bold, italic: segment.italic))
                line.last = segment
                line.segments.append(segment)
            }
            lines.append(line)
        }

        // A line that is right-to-left throughout is stored in visual order: reverse it.
        for line in lines where isReversibleRightToLeft(line.runs.map(\.text).joined()) {
            line.runs = line.runs.reversed().map { try! TextRun(text: reverseTextElements($0.text), bold: $0.bold, italic: $0.italic) }
        }

        return lines
    }

    private static func buildBlocks(_ lines: [Line]) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [Inline] = []
        var previous: Line?

        for line in lines {
            if let previous {
                let delta = previous.y - line.y
                let limit = 1.3 * max(previous.size, line.size)
                if abs(previous.size - line.size) > 0.75 || delta < 0 || delta > limit {
                    blocks.append(Paragraph(inlines: paragraph))
                    paragraph = []
                } else {
                    let previousText = previous.runs.map(\.text).joined()
                    let nextText = line.runs.map(\.text).joined()
                    if previousText.hasSuffix("-"), let first = nextText.first, first.isLetter || first.isNumber {
                        // A hyphenated word continues on the next line: join without the hyphen.
                        removeTrailingHyphen(&paragraph)
                    } else if !previousText.hasSuffix(" ") && !nextText.hasPrefix(" ") {
                        paragraph.append(TextRun(text: " "))
                    }
                }
            }
            paragraph.append(contentsOf: line.runs)
            previous = line
        }

        if !paragraph.isEmpty {
            blocks.append(Paragraph(inlines: paragraph))
        }
        return blocks
    }

    /// Removes a trailing hyphen from the last text run of a line.
    static func removeTrailingHyphen(_ inlines: inout [Inline]) {
        for index in inlines.indices.reversed() {
            guard let run = inlines[index] as? TextRun, !run.text.isEmpty else { continue }
            guard run.text.hasSuffix("-") else { return }
            var trimmed = String(run.text.dropLast())
            while trimmed.hasSuffix(" ") { trimmed.removeLast() }
            if trimmed.isEmpty {
                inlines.remove(at: index)
            } else {
                inlines[index] = try! TextRun(text: trimmed, bold: run.bold, italic: run.italic)
            }
            return
        }
    }

    /// Whether a line is strong right-to-left throughout, so its visual glyph order can be
    /// reversed into logical order. Latin letters keep the line in visual order.
    static func isReversibleRightToLeft(_ text: String) -> Bool {
        var strongRightToLeft = false
        for scalar in text.unicodeScalars {
            switch BidiData.bidiClass(Int(scalar.value)) {
            case .l: return false
            case .r, .al: strongRightToLeft = true
            default: break
            }
        }
        return strongRightToLeft
    }

    /// Reverses text by grapheme clusters; numeric tokens are reversed back afterwards, so a
    /// number stays in its logical left-to-right order.
    static func reverseTextElements(_ text: String) -> String {
        func isNumberCharacter(_ character: Character) -> Bool {
            character.unicodeScalars.count == 1 && character.unicodeScalars.first!.properties.numericType == .decimal
                || ".,-+%".contains(character)
        }
        let reversed = Array(text.reversed())
        var result = ""
        var index = 0
        while index < reversed.count {
            guard isNumberCharacter(reversed[index]) else {
                result.append(reversed[index])
                index += 1
                continue
            }
            let start = index
            while index < reversed.count && isNumberCharacter(reversed[index]) { index += 1 }
            result.append(contentsOf: reversed[start..<index].reversed())
        }
        return result
    }

    /// Whether a space separates two pieces of a line: a visible gap between the
    /// end of the previous piece and the start of the next one (or a jump
    /// backwards). Spaces already in the text are not doubled.
    static func needsSpace(_ previous: PdfTextSegment, _ next: PdfTextSegment) -> Bool {
        if previous.text.hasSuffix(" ") || next.text.hasPrefix(" ") { return false }
        let gap = next.x - previous.endX
        let size = max(1, min(previous.size, next.size))
        return gap > size * 0.15 || next.x < previous.x - size * 0.5
    }

    private static func pdfText(_ file: PdfFile, _ value: PdfValue?) throws -> String? {
        guard case let .string(string) = try file.resolve(value) else { return nil }
        return PdfTextString.decode(string)
    }

    // MARK: - Date

    /// Parses a PDF date (ISO 32000-1, 7.9.4) into an absolute instant,
    /// mirroring the .NET `TryParseExact` with `AssumeUniversal|AdjustToUniversal`.
    static func parsePdfDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }

        var text = value.hasPrefix("D:") ? String(value.dropFirst(2)) : value
        var offsetSeconds = 0
        var hasOffset = false
        if let zIndex = text.firstIndex(of: "Z") {
            text = String(text[text.startIndex..<zIndex])
        } else if let match = trailingOffset(text) {
            offsetSeconds = match.seconds
            hasOffset = true
            text = match.remaining
        }
        // A trailing apostrophe is optional: "+01'00'" → "+01:00".
        while text.hasSuffix("'") { text.removeLast() }
        text = text.replacingOccurrences(of: "'", with: ":")

        guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let digits = Array(text)
        // The .NET formats are yyyy, yyyyMM, yyyyMMdd, yyyyMMddHH,
        // yyyyMMddHHmm and yyyyMMddHHmmss — exactly these lengths.
        guard [4, 6, 8, 10, 12, 14].contains(digits.count) else { return nil }
        guard let components = dateComponents(digits) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: hasOffset ? offsetSeconds : 0)
            ?? TimeZone(secondsFromGMT: 0)!
        var dateComponents = DateComponents()
        dateComponents.year = components.year
        dateComponents.month = components.month
        dateComponents.day = components.day
        dateComponents.hour = components.hour
        dateComponents.minute = components.minute
        dateComponents.second = components.second
        return calendar.date(from: dateComponents)
    }

    /// Splits a trailing `±HH:mm` offset (from the .NET `zzz` format) off the
    /// digit string. Returns the offset in seconds and the remaining digits.
    private static func trailingOffset(
        _ text: String
    ) -> (seconds: Int, remaining: String)? {
        let characters = Array(text)
        guard let signIndex = characters.lastIndex(where: { $0 == "+" || $0 == "-" }) else {
            return nil
        }
        let suffix = Array(characters[(signIndex + 1)...])
        // Accept "HH:mm" or "HHmm" after the sign.
        let digits = suffix.filter { $0.isNumber }
        guard digits.count >= 2, digits.count <= 4, digits.allSatisfy({ $0.isASCII }) else {
            return nil
        }
        guard let hours = Int(String(digits[0..<2])) else { return nil }
        let minutes = digits.count >= 4 ? Int(String(digits[2..<4])) ?? 0 : 0
        let magnitude = hours * 3600 + minutes * 60
        let sign = characters[signIndex] == "-" ? -1 : 1
        return (sign * magnitude, String(characters[0..<signIndex]))
    }

    private static func dateComponents(
        _ digits: [Character]
    ) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int)? {
        func number(_ range: Range<Int>) -> Int? {
            guard range.upperBound <= digits.count else { return nil }
            return Int(String(digits[range]))
        }

        guard let year = number(0..<4) else { return nil }
        var month = 1, day = 1, hour = 0, minute = 0, second = 0
        if digits.count >= 6 { guard let value = number(4..<6) else { return nil }; month = value }
        if digits.count >= 8 { guard let value = number(6..<8) else { return nil }; day = value }
        if digits.count >= 10 { guard let value = number(8..<10) else { return nil }; hour = value }
        if digits.count >= 12 { guard let value = number(10..<12) else { return nil }; minute = value }
        if digits.count >= 14 { guard let value = number(12..<14) else { return nil }; second = value }
        return (year, month, day, hour, minute, second)
    }

    // MARK: - Warnings

    private struct Warnings {
        var items: [ReadWarning] = []
        private var hasUnmappedWarning = false

        mutating func warnUnmapped(_ unmapped: Bool) {
            guard unmapped, !hasUnmappedWarning else { return }
            hasUnmappedWarning = true
            items.append(ReadWarning(
                "PDF: characters without a ToUnicode mapping were replaced with U+FFFD."))
        }
    }

    final class Line {
        let y: Double
        let size: Double
        var runs: [TextRun]
        var last: PdfTextSegment?
        var segments: [PdfTextSegment] = []
        /// A block that stands for this line (an image, or a formula under ADR-0034).
        var image: Block?

        init(y: Double, size: Double, runs: [TextRun], last: PdfTextSegment?) {
            self.y = y
            self.size = size
            self.runs = runs
            self.last = last
        }
    }
}

extension PdfDocumentReader {
    static func inspect(_ input: [UInt8], _ password: String?) throws -> [PdfInspectedPage] {
        let file = try PdfFile.load(input, password: password)
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let pagesRoot = try file.dictionary(catalog["Pages"]) else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }
        var pages: [PageEntry] = []
        var visited: Set<ObjectIdentifier> = []
        try collectPages(file, pagesRoot, PageEntry(page: pagesRoot, resources: nil, mediaBox: nil), &pages, &visited)
        let context = ExtractionContext(file)
        return try pages.map { page in
            let images = try context.extractWithImages(page).images
            let size = try readMediaBox(file, page.mediaBox) ?? .a4
            return PdfInspectedPage(
                width: size.width.points, height: size.height.points, fonts: try inspectFonts(file, page.resources),
                images: try images.map {
                    PdfInspectedImage(
                        pixelWidth: Int(clamping: try file.integer($0.dictionary["Width"]) ?? 0),
                        pixelHeight: Int(clamping: try file.integer($0.dictionary["Height"]) ?? 0))
                })
        }
    }

    // shortcut: fonts used only inside form XObjects are not listed; add them when a caller needs them.
    private static func inspectFonts(_ file: PdfFile, _ resources: PdfDictionary?) throws -> [PdfInspectedFont] {
        guard let resources, let fontDictionary = try file.dictionary(resources["Font"]) else { return [] }
        var fonts: [PdfInspectedFont] = []
        for (_, value) in fontDictionary.entries.sorted(by: { $0.key < $1.key }) {
            guard let font = try file.dictionary(value) else { continue }
            let subtype = try file.name(font["Subtype"]) ?? ""
            let name = try file.name(font["BaseFont"]) ?? ""
            let scalars = Array(name.unicodeScalars)
            let subset = scalars.count > 7 && scalars[6] == "+" && scalars[..<6].allSatisfy { ("A"..."Z").contains($0) }
            var owner: PdfDictionary? = font
            if subtype == "Type0", let descendants = try file.array(font["DescendantFonts"]), let first = descendants.first {
                owner = try file.dictionary(first)
            }
            let descriptor = try file.dictionary(owner?["FontDescriptor"])
            let embedded = subtype == "Type3" || descriptor?["FontFile"] != nil
                || descriptor?["FontFile2"] != nil || descriptor?["FontFile3"] != nil
            fonts.append(PdfInspectedFont(
                baseName: subset ? String(String.UnicodeScalarView(scalars[7...])) : name, subtype: subtype,
                isEmbedded: embedded, isSubset: subset))
        }
        return fonts
    }
}

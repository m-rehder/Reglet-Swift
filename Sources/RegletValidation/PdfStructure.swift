import RegletPdf

/// Stage 3 of the PDF check (ADR-0044): every object parses and ends with `endobj`, every stream's /Length
/// lands on `endstream` and its data decodes; the page tree has the right types, /Parent links and /Count
/// and no cycle; every page has a valid /MediaBox and /Resources; content streams use known operators,
/// balance q/Q and BT/ET and name only fonts and XObjects their resources hold; fonts have their required
/// entries; annotations have /Subtype and /Rect. shortcut: form XObjects' own content and operand counts
/// are not checked; add them when needed.
enum PdfStructure {
    private static let operators: Set<String> = [
        "b", "B", "b*", "B*", "BDC", "BI", "BMC", "BT", "BX", "c", "cm", "CS", "cs", "d", "d0", "d1", "Do", "DP", "EI",
        "EMC", "ET", "EX", "f", "F", "f*", "G", "g", "gs", "h", "i", "ID", "j", "J", "K", "k", "l", "m", "M", "MP", "n",
        "q", "Q", "re", "RG", "rg", "ri", "s", "S", "SC", "sc", "SCN", "scn", "sh", "T*", "Tc", "Td", "TD", "Tf", "Tj",
        "TJ", "TL", "Tm", "Tr", "Ts", "Tw", "Tz", "v", "w", "W", "W*", "y", "'", "\"", "true", "false", "null",
    ]
    private static let standardFonts: Set<String> = [
        "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic", "Helvetica", "Helvetica-Bold", "Helvetica-Oblique",
        "Helvetica-BoldOblique", "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique", "Symbol", "ZapfDingbats",
    ]

    /// The deepest page tree that is walked; real files stay far below it, a deeper one would exhaust the stack.
    private static let maxTreeDepth = 256
    /// The bytes all decoded streams may add up to; beyond it the remaining streams are not decoded.
    private static let maxDecodedTotal = 512 * 1024 * 1024

    /// The decoding budget of one check, shared by the object and the content checks.
    private final class Budget {
        var remaining = PdfStructure.maxDecodedTotal
        var exhausted = false
    }

    /// Decodes a stream within the budget; nil when the budget is spent.
    private static func decode(_ file: PdfFile, _ stream: PdfStreamValue, _ budget: Budget) throws -> [UInt8]? {
        guard budget.remaining > 0 else {
            budget.exhausted = true
            return nil
        }
        let decoded = try file.decodeStream(stream)
        budget.remaining -= decoded.count
        return decoded
    }

    private struct Inherited {
        var mediaBox: PdfValue?
        var resources: PdfValue?
    }

    static func check(_ data: [UInt8], _ file: PdfFile, _ offsets: [Int: Int], _ trailer: PdfDictionary, _ issues: IssueList, _ isCancelled: () -> Bool) throws {
        let budget = Budget()
        for (number, offset) in offsets.sorted(by: { $0.key < $1.key }) where number > 0 {
            try DocumentValidator.checkCancelled(isCancelled)
            try checkObject(data, file, number, offset, budget, issues)
        }
        let pagesValue = try file.dictionary(trailer["Root"])?["Pages"]
        guard let pages = try file.dictionary(pagesValue) else {
            try issues.error("catalog", nil, "The catalog has no /Pages page tree.")
            return
        }
        var rootNumber = -1
        if case let .reference(number)? = pagesValue { rootNumber = number }
        var visited: Set<Int> = [rootNumber]
        var pageNumber = 0
        _ = try walk(file, pages, rootNumber, Inherited(), &visited, &pageNumber, budget, issues, isCancelled, depth: 0)
        if budget.exhausted {
            try issues.warning("[file]", nil, "The streams decode to more than \(maxDecodedTotal / (1024 * 1024)) MB; the rest were not decoded and checked.")
        }
    }

    /// Returns the number of pages below the node.
    private static func walk(
        _ file: PdfFile, _ node: PdfDictionary, _ nodeNumber: Int, _ inherited: Inherited, _ visited: inout Set<Int>,
        _ pageNumber: inout Int, _ budget: Budget, _ issues: IssueList, _ isCancelled: () -> Bool, depth: Int
    ) throws -> Int {
        let here = Inherited(mediaBox: node["MediaBox"] ?? inherited.mediaBox, resources: node["Resources"] ?? inherited.resources)
        let part = nodeNumber > 0 ? "object \(nodeNumber)" : "page tree"
        guard depth <= maxTreeDepth else {
            try issues.error(part, nil, "The page tree is nested deeper than \(maxTreeDepth) levels; it is not walked further.")
            return 0
        }
        if try file.name(node["Type"]) != "Pages" { try issues.error(part, nil, "A page tree node is not /Type /Pages.") }
        var leaves = 0
        for kid in try file.array(node["Kids"]) ?? [] {
            try DocumentValidator.checkCancelled(isCancelled)
            var kidNumber = -1
            if case let .reference(number) = kid { kidNumber = number }
            if kidNumber > 0 && !visited.insert(kidNumber).inserted {
                try issues.error(part, nil, "The page tree refers to object \(kidNumber) twice (a cycle or a shared page).")
                continue
            }
            guard let child = try file.dictionary(kid) else {
                try issues.error(part, nil, "A /Kids entry is not a dictionary.")
                continue
            }
            let kidPart = kidNumber > 0 ? "object \(kidNumber)" : part
            if nodeNumber > 0 {
                var parent = -1
                if case let .reference(number)? = child["Parent"] { parent = number }
                if parent != nodeNumber { try issues.error(kidPart, nil, "/Parent does not point back to its page tree node \(nodeNumber).") }
            }
            switch try file.name(child["Type"]) {
            case "Pages":
                leaves += try walk(file, child, kidNumber, here, &visited, &pageNumber, budget, issues, isCancelled, depth: depth + 1)
            case "Page":
                leaves += 1
                pageNumber += 1
                try checkPage(file, child, pageNumber, here, budget, issues)
            default:
                try issues.error(kidPart, nil, "A /Kids entry is neither /Type /Page nor /Type /Pages.")
            }
        }
        let count = try file.resolve(node["Count"])
        if case let .integer(value) = count, value == Int64(leaves) { return leaves }
        var shown = "missing"
        if case let .integer(value) = count { shown = String(value) }
        try issues.error(part, nil, "/Count is \(shown), but the node holds \(leaves) page(s).")
        return leaves
    }

    private static func checkPage(
        _ file: PdfFile, _ page: PdfDictionary, _ number: Int, _ inherited: Inherited, _ budget: Budget, _ issues: IssueList
    ) throws {
        let part = "page \(number)"
        let values = try (try file.array(page["MediaBox"] ?? inherited.mediaBox))?.map { numberOf(try file.resolve($0)) }
        if values == nil || values!.count != 4 || values!.contains(where: { $0 == nil }) || values![2] == values![0] || values![3] == values![1] {
            try issues.error(part, nil, "The page has no valid /MediaBox (four numbers enclosing an area), here or inherited.")
        }
        let resources = try file.dictionary(page["Resources"] ?? inherited.resources)
        if resources == nil { try issues.warning(part, nil, "The page has no /Resources, here or inherited (most readers assume none).") }
        let fonts = try file.dictionary(resources?["Font"])
        for (name, value) in (fonts?.entries ?? [:]).sorted(by: { $0.key < $1.key }) {
            try checkFont(file, name, try file.dictionary(value), part, issues)
        }
        if let contents = page["Contents"] {
            var streams: [PdfValue] = [contents]
            if case let .array(items) = try file.resolve(contents) { streams = items }
            var content: [UInt8] = []
            for item in streams {
                guard let stream = try file.getStream(item) else {
                    try issues.error(part, nil, "/Contents is not a stream or an array of streams.")
                    return
                }
                do {
                    guard let decoded = try decode(file, stream, budget) else { return }
                    content += decoded
                    content.append(0x0A)
                } catch {
                    try issues.error(part, nil, "A content stream cannot be decoded: \(PackageXml.message(error))")
                    return
                }
            }
            try checkContent(content, fonts, try file.dictionary(resources?["XObject"]), part, issues)
        }
        for annotation in try file.array(page["Annots"]) ?? [] {
            guard let dictionary = try file.dictionary(annotation) else {
                try issues.error(part, nil, "An /Annots entry is not a dictionary.")
                continue
            }
            let subtype = try file.name(dictionary["Subtype"])
            if subtype == nil { try issues.error(part, nil, "An annotation has no /Subtype.") }
            let corners = try (try file.array(dictionary["Rect"]))?.map { numberOf(try file.resolve($0)) }
            if corners == nil || corners!.count != 4 || corners!.contains(where: { $0 == nil }) {
                try issues.error(part, nil, "An annotation (\(subtype ?? "?")) has no valid /Rect.")
            }
        }
    }

    private static func checkFont(_ file: PdfFile, _ name: String, _ font: PdfDictionary?, _ part: String, _ issues: IssueList) throws {
        guard let font else {
            try issues.error(part, nil, "The font resource /\(name) is not a dictionary.")
            return
        }
        let subtype = try file.name(font["Subtype"])
        let baseFont = try file.name(font["BaseFont"])
        let shown = baseFont ?? ""
        switch subtype {
        case "Type1", "MMType1", "TrueType":
            let standard = subtype == "Type1" && baseFont.map(standardFonts.contains) == true
            if !standard {
                let first = numberOf(try file.resolve(font["FirstChar"]))
                let last = numberOf(try file.resolve(font["LastChar"]))
                let widths = try file.array(font["Widths"])
                if let first, let last, let widths {
                    let expected = (last - first + 1)
                    if Double(widths.count) != expected {
                        try issues.error(part, nil, "The font /\(name) (\(shown)) has \(widths.count) widths for the codes \(text(first))–\(text(last)).")
                    }
                } else {
                    try issues.error(part, nil, "The font /\(name) (\(shown)) lacks /FirstChar, /LastChar or /Widths.")
                }
                if try file.dictionary(font["FontDescriptor"]) == nil {
                    try issues.error(part, nil, "The font /\(name) (\(shown)) has no /FontDescriptor.")
                }
            }
        case "Type0":
            if let descendants = try file.array(font["DescendantFonts"]), descendants.count == 1,
               let descendant = try file.dictionary(descendants[0]) {
                if try file.dictionary(descendant["FontDescriptor"]) == nil {
                    try issues.error(part, nil, "The descendant font of /\(name) (\(shown)) has no /FontDescriptor.")
                }
            } else {
                try issues.error(part, nil, "The composite font /\(name) (\(shown)) has no single /DescendantFonts entry.")
            }
            if font["Encoding"] == nil { try issues.error(part, nil, "The composite font /\(name) (\(shown)) has no /Encoding.") }
        case "Type3":
            if font["CharProcs"] == nil || font["FontMatrix"] == nil {
                try issues.error(part, nil, "The Type 3 font /\(name) lacks /CharProcs or /FontMatrix.")
            }
        default:
            try issues.error(part, nil, "The font /\(name) has the unknown /Subtype \(subtype ?? "(none)").")
        }
    }

    /// Tokenises the page content: operators, q/Q and BT/ET nesting, and the names Tf and Do use.
    private static func checkContent(_ content: [UInt8], _ fonts: PdfDictionary?, _ xObjects: PdfDictionary?, _ part: String, _ issues: IssueList) throws {
        let lexer = PdfLexer(content)
        var operands: [PdfToken] = []
        var saved = 0
        var inText = false
        var compatibility = 0
        var reported: Set<String> = []
        func report(_ message: String) throws {
            if reported.insert(message).inserted { try issues.error(part, nil, message) }
        }
        while true {
            let token = lexer.next()
            if token.kind == .endOfFile { break }
            guard token.kind == .keyword, let op = token.text else {
                operands.append(token)
                continue
            }
            switch op {
            case "ID":
                // Inline image data runs to the EI that stands between white space.
                guard let end = inlineImageEnd(content, token.end) else {
                    try report("An inline image has no EI.")
                    return
                }
                lexer.reset(end)
            case "q":
                saved += 1
            case "Q":
                saved -= 1
                if saved < 0 {
                    try report("Q restores a graphics state that q never saved.")
                    saved = 0
                }
            case "BT":
                if inText { try report("BT opens a text object inside another one.") }
                inText = true
            case "ET":
                if !inText { try report("ET closes a text object that BT never opened.") }
                inText = false
            case "BX":
                compatibility += 1
            case "EX":
                compatibility = max(0, compatibility - 1)
            case "Tf" where operands.count >= 2 && operands[operands.count - 2].kind == .name:
                let font = operands[operands.count - 2].text ?? ""
                if fonts?[font] == nil { try report("Tf selects the font /\(font), which the page resources do not hold.") }
            case "Do" where operands.count >= 1 && operands[operands.count - 1].kind == .name:
                let xObject = operands[operands.count - 1].text ?? ""
                if xObjects?[xObject] == nil { try report("Do paints the XObject /\(xObject), which the page resources do not hold.") }
            default:
                if !operators.contains(op) && compatibility == 0 { try report("The content uses the unknown operator '\(op)'.") }
            }
            operands.removeAll(keepingCapacity: true)
        }
        if inText { try report("A text object (BT) is not closed with ET.") }
        if saved > 0 { try issues.warning(part, nil, "\(saved) graphics state(s) saved with q are not restored with Q.") }
    }

    private static func inlineImageEnd(_ content: [UInt8], _ start: Int) -> Int? {
        var index = max(start, 1)
        while index + 2 < content.count {
            if content[index] == 0x45, content[index + 1] == 0x49, PdfValidator.isWhite(content[index - 1]),
               index + 2 == content.count || PdfValidator.isWhite(content[index + 2]) {
                return index + 2
            }
            index += 1
        }
        return nil
    }

    /// The object's syntax: header, value, endobj, and for a stream a /Length that lands on endstream.
    private static func checkObject(_ data: [UInt8], _ file: PdfFile, _ number: Int, _ offset: Int, _ budget: Budget, _ issues: IssueList) throws {
        let part = "object \(number)"
        guard offset >= 0, offset < data.count else { return }
        do {
            let parser = PdfObjectParser(PdfLexer(data, position: offset))
            parser.advance()
            parser.advance()
            parser.advance()
            let value = try parser.parseValue()
            if case let .dictionary(dictionary) = value, parser.peek(0).kind == .keyword, parser.peek(0).text == "stream" {
                let keyword = parser.advance()
                var start = keyword.end + (keyword.end < data.count && data[keyword.end] == 0x0D ? 1 : 0)
                if start < data.count && data[start] == 0x0A {
                    start += 1
                } else {
                    try issues.warning(part, nil, "The stream keyword is not followed by a line feed.")
                }
                guard let length = numberOf(try file.resolve(dictionary["Length"])), length >= 0, length < Double(data.count) else {
                    try issues.error(part, nil, "The stream has no valid /Length.")
                    return
                }
                var after = start + Int(length)
                while after < data.count && PdfValidator.isWhite(data[after]) { after += 1 }
                guard after + 9 <= data.count, Array(data[after..<(after + 9)]) == Array("endstream".utf8) else {
                    try issues.error(part, nil, "The stream's /Length \(text(length)) does not end at 'endstream'.")
                    return
                }
                if let stream = try file.getStream(.reference(number)) {
                    do {
                        _ = try decode(file, stream, budget)
                    } catch {
                        try issues.error(part, nil, "The stream data cannot be decoded: \(PackageXml.message(error))")
                    }
                }
                return
            }
            if parser.peek(0).kind != .keyword || parser.peek(0).text != "endobj" {
                try issues.warning(part, nil, "The object does not end with 'endobj'.")
            }
        } catch let full as IssueList.Full {
            throw full
        } catch {
            try issues.error(part, nil, "The object cannot be parsed: \(PackageXml.message(error))")
        }
    }

    private static func numberOf(_ value: PdfValue?) -> Double? {
        switch value {
        case .integer(let integer)?: return Double(integer)
        case .real(let real)?: return real
        default: return nil
        }
    }

    private static func text(_ value: Double) -> String { value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value) }
}

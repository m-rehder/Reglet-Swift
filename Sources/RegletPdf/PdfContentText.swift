import RegletCore

/// A text piece from a PDF content stream (position in user coordinates).
/// `endX` is the position after the last glyph, derived from the font widths;
/// it lets callers decide whether two pieces on a line are separated by a space.
struct PdfTextSegment: Equatable {
    var x: Double
    let y: Double
    let size: Double
    var text: String
    let bold: Bool
    var italic: Bool
    let unmapped: Bool
    var endX: Double
    /// Index of an image XObject of the page (ADR-0033); -1 for text.
    var image: Int = -1
    /// The text is turned (a margin stamp); structure recovery leaves it out.
    var rotated = false
    /// A thin rule (fraction bar, ADR-0034): `x`...`endX` at height `y`, `size` is its thickness.
    var rule = false
    /// The outline of a big operator or root sign (ADR-0034): the operator in `text`, bounding box `x`...`endX`,
    /// centre in `y`, height in `size`.
    var path = false
}

/// Maps glyph/byte codes of a PDF font to Unicode and supplies the glyph
/// widths: a ToUnicode CMap wins (for simple and Type0 fonts), otherwise simple
/// fonts are decoded as WinAnsi. Type0 fonts use 2-byte codes (Identity-H).
// `package`: the rasterizer (RegletImaging) shares the width tables.
package final class PdfFontDecoder {
    private let toUnicode: PdfToUnicodeMap?
    private let differences: [Int: String]?
    private let texTable: [Int: String]?
    private let width: (Int) -> Double?
    private let standardMetrics: PdfStandardFontMetrics?

    let isType0: Bool
    let bold: Bool
    let italic: Bool

    private init(
        baseFont: String, toUnicode: PdfToUnicodeMap?, isType0: Bool, width: @escaping (Int) -> Double?,
        differences: [Int: String]? = nil
    ) {
        self.toUnicode = toUnicode
        self.differences = differences
        self.texTable = isType0 ? nil : PdfFontDecoder.texTable(baseFont)
        self.width = width
        self.isType0 = isType0
        self.bold = baseFont.range(of: "Bold", options: .caseInsensitive) != nil
            || baseFont.range(of: "Black", options: .caseInsensitive) != nil
            || baseFont.range(of: "Heavy", options: .caseInsensitive) != nil
        self.italic = baseFont.range(of: "Italic", options: .caseInsensitive) != nil
            || baseFont.range(of: "Oblique", options: .caseInsensitive) != nil
        // Without /Widths the standard metrics stand in; Helvetica-Bold needs the bold ones, not the family's regular.
        self.standardMetrics = isType0
            ? nil : PdfStandardFontMetrics(PdfStandardFonts.resolve(baseFont, bold, italic))
    }

    /// Bytes per character code.
    var codeLength: Int { isType0 ? 2 : 1 }

    static func create(_ file: PdfFile, _ font: PdfDictionary) throws -> PdfFontDecoder {
        let baseFont = try file.name(font["BaseFont"]) ?? ""
        let subtype = try file.name(font["Subtype"])
        let isType0 = subtype == "Type0"
        var toUnicode: PdfToUnicodeMap?
        if let cmapStream = try file.getStream(font["ToUnicode"]) {
            let text = String(decoding: try file.decodeStream(cmapStream), as: UTF8.self)
            toUnicode = try PdfToUnicodeMap.parse(text)
        }
        let width = isType0
            ? try cidWidths(file, font) : try simpleWidths(file, font)
        return PdfFontDecoder(
            baseFont: baseFont, toUnicode: toUnicode, isType0: isType0, width: width,
            differences: isType0 ? nil : try differences(file, font))
    }

    /// The characters of one code plus its advance width (1/1000 text space).
    func decodeCode(_ code: Int) -> (text: String, width: Double, unmapped: Bool) {
        var text: String
        var unmapped = false
        if let toUnicode, let mapped = toUnicode.get(code) {
            text = mapped
        } else if let differences, let named = differences[code] {
            text = named
        } else if let texTable, let tex = texTable[code] {
            text = tex
        } else if !isType0 {
            text = PdfWinAnsi.decode([UInt8(truncatingIfNeeded: code)])
        } else {
            text = "\u{FFFD}"
            unmapped = true
        }

        var value = width(code)
        if value == nil, let standardMetrics, let first = text.unicodeScalars.first {
            value = standardMetrics.width(Int(first.value))
        }
        return (text, value ?? 500, unmapped)
    }

    /// The big operators and radicals of the TeX extension font CMEX (its built-in encoding is not in the PDF):
    /// sums, products, integrals and root signs (ADR-0034).
    private static func texTable(_ baseFont: String) -> [Int: String]? {
        let name = baseFont.contains("+") ? String(baseFont[baseFont.index(after: baseFont.firstIndex(of: "+")!)...]) : baseFont
        guard name.hasPrefix("CMEX") else { return nil }
        return [
            0x50: "∑", 0x58: "∑", 0x51: "∏", 0x59: "∏", 0x52: "∫", 0x5A: "∫",
            0x70: "√", 0x71: "√", 0x72: "√", 0x73: "√", 0x74: "√", 0x75: "√",
        ]
    }

    /// The `/Differences` of a simple font's encoding as code to text (glyph names via the Adobe list).
    private static func differences(_ file: PdfFile, _ font: PdfDictionary) throws -> [Int: String]? {
        guard let encoding = try file.dictionary(font["Encoding"]),
              let array = try file.array(encoding["Differences"]) else { return nil }
        var map: [Int: String] = [:]
        var code = 0
        for item in array.prefix(1024) {
            if let number = try file.integer(item) {
                code = Int(min(max(number, 0), 255))
            } else if let name = try file.name(item) {
                if code <= 255, let text = PdfGlyphNames.toUnicode(name) { map[code] = text }
                code += 1
            }
        }
        return map.isEmpty ? nil : map
    }

    package static func simpleWidths(
        _ file: PdfFile, _ font: PdfDictionary
    ) throws -> (Int) -> Double? {
        let first = Int(min(max(try file.integer(font["FirstChar"]) ?? 0, 0), 255))
        let widths = try file.array(font["Widths"])?.map { try file.number($0) } ?? []
        let missing: Double?
        if let descriptor = try file.dictionary(font["FontDescriptor"]) {
            missing = try file.number(descriptor["MissingWidth"])
        } else {
            missing = nil
        }
        if widths.isEmpty {
            return { _ in nil } // standard 14 font: metrics by character
        }
        return { code in
            let index = code - first
            guard index >= 0, index < widths.count else { return missing }
            return widths[index] ?? missing
        }
    }

    package static func cidWidths(
        _ file: PdfFile, _ font: PdfDictionary
    ) throws -> (Int) -> Double? {
        let descendant: PdfDictionary?
        if let descendants = try file.array(font["DescendantFonts"]), !descendants.isEmpty {
            descendant = try file.dictionary(descendants[0])
        } else {
            descendant = nil
        }
        let defaultWidth = try descendant.flatMap { try file.number($0["DW"]) } ?? 1000
        var map: [Int: Double] = [:]
        if let descendant, let w = try file.array(descendant["W"]) {
            var index = 0
            while index < w.count, map.count <= 0x10000 {
                guard let firstCid = try file.integer(w[index]) else { break }

                if index + 1 < w.count, let list = try file.array(w[index + 1]) {
                    var offset = 0
                    while offset < list.count, firstCid + Int64(offset) <= 0xFFFF {
                        if firstCid + Int64(offset) >= 0, let value = try file.number(list[offset]) {
                            map[Int(firstCid) + offset] = value
                        }
                        offset += 1
                    }
                    index += 2
                } else if index + 2 < w.count,
                          let lastCid = try file.integer(w[index + 1]),
                          let value = try file.number(w[index + 2]) {
                    // From 0: a negative first CID from a file would fill millions of entries no code reaches.
                    var cid = max(firstCid, 0)
                    while cid <= min(lastCid, 0xFFFF) {
                        map[Int(cid)] = value
                        cid += 1
                    }
                    index += 3
                } else {
                    break
                }
            }
        }
        return { code in map[code] ?? defaultWidth }
    }
}

/// Reads the relevant mappings of a ToUnicode CMap (bfchar and bfrange).
package final class PdfToUnicodeMap {
    private static let maxCode = 0xFFFF
    private var map: [Int: String] = [:]
    // The characters bfrange entries may still write: a long target times 65,536 codes, range after range, would take
    // gigabytes; a real map writes a few characters a code.
    private var rangeCharacters = 1 << 22

    package static func parse(_ cmap: String) throws -> PdfToUnicodeMap {
        let result = PdfToUnicodeMap()
        let parser = PdfObjectParser(PdfLexer(Array(cmap.utf8)))

        while true {
            let token = parser.peek(0)
            if token.kind == .endOfFile { break }
            guard token.kind == .keyword else {
                _ = parser.advance()
                continue
            }
            if token.text == "beginbfchar" {
                _ = parser.advance()
                try result.readBfChar(parser)
            } else if token.text == "beginbfrange" {
                _ = parser.advance()
                try result.readBfRange(parser)
            } else {
                _ = parser.advance()
            }
        }
        return result
    }

    package func get(_ code: Int) -> String? { map[code] }

    private func readBfChar(_ parser: PdfObjectParser) throws {
        while parser.peek(0).kind == .string {
            // Malformed CMaps surface as a validation error (like the .NET
            // reader); errors must not be swallowed or the parser could stall.
            guard case let .string(source) = try parser.parseValue(),
                  case let .string(target) = try parser.parseValue(),
                  let code = Self.tryCode(source), code <= Self.maxCode else {
                continue
            }
            map[Int(code)] = Self.decodeTarget(target)
        }
    }

    private func readBfRange(_ parser: PdfObjectParser) throws {
        while parser.peek(0).kind == .string {
            guard case let .string(low) = try parser.parseValue(),
                  case let .string(high) = try parser.parseValue() else {
                break
            }

            // Larger codes are never reachable by the 2-byte decoder; the limit
            // also prevents a range like <0000> <FFFFFFFF> creating billions of
            // entries.
            var first: Int64 = 0
            var last: Int64 = -1
            let valid = Self.tryCode(low, &first) && Self.tryCode(high, &last)
                && first <= Int64(Self.maxCode)
            let start = valid ? Int(first) : 0
            let end = valid ? Int(min(last, Int64(Self.maxCode))) : -1

            if parser.peek(0).kind == .arrayOpen {
                _ = parser.advance()
                var code = start
                while parser.peek(0).kind == .string {
                    if case let .string(item) = try parser.parseValue(), code <= end {
                        map[code] = Self.decodeTarget(item)
                    }
                    code += 1
                }
                if parser.peek(0).kind == .arrayClose { _ = parser.advance() }
            } else if case let .string(target) = try parser.parseValue() {
                let units = Self.decodeTargetUnits(target)
                if !units.isEmpty {
                    // The target is UTF-16BE; per code the last code unit is
                    // incremented (ISO 32000-1, 9.10.3). Working on code units
                    // keeps a surrogate pair valid as a base.
                    let prefix = Array(units.dropLast())
                    let lastUnit = units[units.count - 1]
                    var code = start
                    while code <= end, Int(lastUnit) + (code - start) <= Int(UInt16.max) {
                        rangeCharacters -= units.count
                        if rangeCharacters < 0 { break }
                        var all = prefix
                        all.append(UInt16(Int(lastUnit) + (code - start)))
                        map[code] = String(decoding: all, as: UTF16.self)
                        code += 1
                    }
                }
            }
        }
    }

    private static func tryCode(_ bytes: [UInt8]) -> Int64? {
        guard !bytes.isEmpty, bytes.count <= 4 else { return nil }
        var code: Int64 = 0
        for value in bytes { code = (code << 8) | Int64(value) }
        return code
    }

    private static func tryCode(_ bytes: [UInt8], _ result: inout Int64) -> Bool {
        guard let code = tryCode(bytes) else { return false }
        result = code
        return true
    }

    private static func decodeTarget(_ bytes: [UInt8]) -> String {
        if bytes.isEmpty { return "" }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            return PdfTextString.decodeUTF16BE(Array(bytes[2...]))
        }
        let even = bytes.count - (bytes.count % 2)
        return PdfTextString.decodeUTF16BE(Array(bytes[0..<even]))
    }

    /// The UTF-16 code units of a bfrange target (BOM stripped, odd trailing
    /// byte dropped). Unlike a `String`, lone surrogate halves are preserved so
    /// a base like `<D83DDE00>` can be incremented per code.
    private static func decodeTargetUnits(_ bytes: [UInt8]) -> [UInt16] {
        var start = 0
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF { start = 2 }
        let even = bytes.count - ((bytes.count - start) % 2)
        var units: [UInt16] = []
        var index = start
        while index + 1 < even {
            units.append(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            index += 2
        }
        return units
    }
}

/// Interprets the text operators of a content stream (subset of ISO 32000-1,
/// 9.4): text and line matrices, `Tc`/`Tw`/`Tz`, `Tj`/`TJ`/`'`/`"`, the graphics
/// state (`q`/`Q`/`cm`) and form XObjects (`Do`). Glyph advances come from the
/// font widths so that pieces carry their real extent. Inline images
/// (`BI` … `ID` … `EI`) are skipped as raw data.
package enum PdfTextExtractor {
    /// Maximum nesting of form XObjects (guards against cycles and hostile depth).
    private static let maxFormDepth = 16

    /// A form XObject resolved from the resources: content, its fonts and forms,
    /// and its matrix.
    struct FormXObject {
        let content: [UInt8]
        let fonts: [String: PdfFontDecoder]
        let forms: (String) throws -> FormXObject?
        let matrix: [Double]
        var images: ((String) -> Int?)? = nil
    }

    static func extract(
        _ content: [UInt8], _ fonts: [String: PdfFontDecoder]
    ) throws -> (segments: [PdfTextSegment], unmapped: Bool) {
        try extract(content, fonts, { _ in nil })
    }

    static func extract(
        _ content: [UInt8], _ fonts: [String: PdfFontDecoder],
        _ forms: @escaping (String) throws -> FormXObject?,
        images: ((String) -> Int?)? = nil
    ) throws -> (segments: [PdfTextSegment], unmapped: Bool) {
        var segments: [PdfTextSegment] = []
        try run(content, fonts, forms, .identity, &segments, depth: 0, images)
        return (segments, segments.contains { $0.unmapped })
    }

    private static func run(
        _ content: [UInt8], _ fonts: [String: PdfFontDecoder],
        _ forms: (String) throws -> FormXObject?, _ ctm: Matrix,
        _ segments: inout [PdfTextSegment], depth: Int,
        _ images: ((String) -> Int?)? = nil
    ) throws {
        let parser = PdfObjectParser(PdfLexer(content))
        var operands: [PdfValue] = []
        var state = TextState(ctm: ctm, collectRules: images != nil)
        var stack: [TextState] = []
        var marked: [MarkedContentFrame] = []

        while true {
            let token = parser.peek(0)
            if token.kind == .endOfFile { break }

            if token.kind != .keyword {
                // Operands without an operator are bounded (a hostile stream
                // could otherwise accumulate millions of values).
                if operands.count > 4096 { operands.removeAll(keepingCapacity: true) }
                // A structural error propagates (like the .NET reader); it must
                // not be swallowed, or the parser would revisit the same token.
                operands.append(try parser.parseValue())
                continue
            }

            let operation = parser.advance().text ?? ""
            if operation == "BI" {
                // ADR-0034: TeX output (dvips) draws fraction bars and root overbars as thin image masks.
                if state.collectRules, let rule = thinImageRule(state.ctm) { segments.append(rule) }
                skipInlineImage(content, parser)
            } else if operation == "Do", depth < maxFormDepth,
                      let formName = name(operands, 0), let form = try forms(formName) {
                let formMatrix = form.matrix.count == 6
                    ? Matrix(form.matrix[0], form.matrix[1], form.matrix[2],
                             form.matrix[3], form.matrix[4], form.matrix[5])
                    : .identity
                try run(form.content, form.fonts, form.forms,
                    Matrix.multiply(formMatrix, state.ctm), &segments, depth: depth + 1, form.images)
            } else if operation == "Do", let images,
                      let imageName = name(operands, 0), let imageIndex = images(imageName) {
                // ADR-0033: an image XObject becomes a positioned pseudo segment (image >= 0, no text);
                // a thin one is also a rule (ADR-0034), used only by the formula recovery.
                if let rule = thinImageRule(state.ctm) { segments.append(rule) }
                let c = state.ctm
                segments.append(PdfTextSegment(
                    x: min(c.e, c.e + c.a), y: max(c.f, c.f + c.d), size: abs(c.d), text: "",
                    bold: false, italic: false, unmapped: false,
                    endX: max(c.e, c.e + c.a), image: imageIndex))
            } else {
                execute(operation, operands, &state, &stack, &segments, fonts, &marked)
            }

            operands.removeAll(keepingCapacity: true)
        }
    }

    /// Skips an inline image: the dictionary up to `ID` and the raw data up to
    /// `EI`. The binary data must not reach the lexer.
    package static func skipInlineImage(_ content: [UInt8], _ parser: PdfObjectParser) {
        let position = parser.pos
        let id = findOperator(content, (UInt8(ascii: "I"), UInt8(ascii: "D")), position)
        guard id >= 0 else {
            parser.resetTo(content.count)
            return
        }
        // Exactly one white-space byte follows ID before the data.
        let data = id + 3
        let end = findOperator(content, (UInt8(ascii: "E"), UInt8(ascii: "I")), data)
        parser.resetTo(end < 0 ? content.count : end + 2)
    }

    /// Finds a two-letter operator delimited by white space (or the stream end).
    private static func findOperator(
        _ content: [UInt8], _ name: (UInt8, UInt8), _ start: Int
    ) -> Int {        var index = max(start, 0)
        while index + 1 < content.count {
            if content[index] == name.0, content[index + 1] == name.1,
               index == 0 || isWhite(content[index - 1]),
               index + 2 >= content.count || isWhite(content[index + 2]) {
                return index
            }
            index += 1
        }
        return -1
    }

    private static func isWhite(_ value: UInt8) -> Bool {
        value == 0 || value == 9 || value == 10 || value == 12 || value == 13 || value == 32
    }

    private static func execute(
        _ operation: String, _ operands: [PdfValue], _ state: inout TextState,
        _ stack: inout [TextState], _ segments: inout [PdfTextSegment],
        _ fonts: [String: PdfFontDecoder], _ marked: inout [MarkedContentFrame]
    ) {
        switch operation {
        case "BT":
            state.textMatrix = .identity
            state.lineMatrix = .identity
        case "Tf":
            state.fontName = name(operands, 0)
            state.fontSize = number(operands, 1) ?? state.fontSize
        case "Tc":
            state.charSpacing = number(operands, 0) ?? 0
        case "Tw":
            state.wordSpacing = number(operands, 0) ?? 0
        case "Tz":
            state.scale = (number(operands, 0) ?? 100) / 100
        case "Td":
            moveLine(&state, number(operands, 0) ?? 0, number(operands, 1) ?? 0)
        case "TD":
            state.leading = -(number(operands, 1) ?? 0)
            moveLine(&state, number(operands, 0) ?? 0, number(operands, 1) ?? 0)
        case "Tm":
            state.textMatrix = Matrix(
                number(operands, 0) ?? 1, number(operands, 1) ?? 0,
                number(operands, 2) ?? 0, number(operands, 3) ?? 1,
                number(operands, 4) ?? 0, number(operands, 5) ?? 0)
            state.lineMatrix = state.textMatrix
        case "T*":
            moveLine(&state, 0, -state.leading)
        case "TL":
            state.leading = number(operands, 0) ?? state.leading
        case "Tj":
            show(&state, &segments, fonts, &marked, string(operands, 0))
        case "'":
            moveLine(&state, 0, -state.leading)
            show(&state, &segments, fonts, &marked, string(operands, operands.count - 1))
        case "\"":
            state.wordSpacing = number(operands, 0) ?? state.wordSpacing
            state.charSpacing = number(operands, 1) ?? state.charSpacing
            moveLine(&state, 0, -state.leading)
            show(&state, &segments, fonts, &marked, string(operands, operands.count - 1))
        case "TJ":
            if operands.count == 1, case let .array(array) = operands[0] {
                for item in array {
                    switch item {
                    case let .string(bytes):
                        show(&state, &segments, fonts, &marked, bytes)
                    case let .integer(integer):
                        // A negative adjustment moves to the right (9.4.3).
                        advance(&state, -Double(integer) / 1000 * state.fontSize * state.scale)
                    case let .real(real):
                        advance(&state, -real / 1000 * state.fontSize * state.scale)
                    default:
                        break
                    }
                }
            }
        case "BMC":
            marked.append(MarkedContentFrame(actualText: nil))
        case "BDC":
            marked.append(MarkedContentFrame(actualText: actualText(operands)))
        case "EMC":
            // The replacement text takes the place of the glyphs, at the position of the first run;
            // an inner frame inside an outer replacement adds nothing.
            if let frame = marked.popLast(), let actual = frame.actualText, let first = frame.first,
               !marked.contains(where: { $0.actualText != nil }) {
                segments.append(PdfTextSegment(
                    x: first.x, y: first.y, size: first.size, text: actual, bold: first.bold,
                    italic: first.italic, unmapped: false, endX: first.endX))
            }
        case "q":
            stack.append(state)
        case "Q":
            if let saved = stack.popLast() {
                // The graphics state is restored; the text and line matrices
                // belong to the text object and continue.
                var restored = saved
                restored.textMatrix = state.textMatrix
                restored.lineMatrix = state.lineMatrix
                state = restored
            }
        case "w":
            state.lineWidth = number(operands, 0) ?? 1
        case "re" where state.collectRules && state.rects.count < 256:
            state.rects.append((number(operands, 0) ?? 0, number(operands, 1) ?? 0, number(operands, 2) ?? 0, number(operands, 3) ?? 0))
        case "m":
            state.current = (number(operands, 0) ?? 0, number(operands, 1) ?? 0)
            if state.collectRules && state.subpaths.count < 256 { state.subpaths.append([state.current]) }
        case "c", "v", "y":
            // A curve counts by its end point: enough to recognise the outline of an operator.
            // (A `where` clause would bind to the last pattern only.)
            if state.collectRules, !state.subpaths.isEmpty, state.subpaths[state.subpaths.count - 1].count < 256, operands.count >= 2 {
                state.subpaths[state.subpaths.count - 1].append(
                    (number(operands, operands.count - 2) ?? 0, number(operands, operands.count - 1) ?? 0))
            }
        case "l" where state.collectRules:
            state.current = (number(operands, 0) ?? 0, number(operands, 1) ?? 0)
            if !state.subpaths.isEmpty && state.subpaths[state.subpaths.count - 1].count < 256 {
                state.subpaths[state.subpaths.count - 1].append(state.current)
            }
        case "f", "F", "f*", "B", "B*", "b", "b*":
            if state.collectRules {
                for rect in state.rects {
                    let c = state.ctm
                    let width = abs(rect.w * c.a)
                    let height = abs(rect.h * c.d)
                    if height <= 2 && width >= 2 && abs(c.b) < 1e-6 && abs(c.c) < 1e-6 {
                        let left = min(rect.x, rect.x + rect.w) * c.a + c.e
                        var rule = PdfTextSegment(
                            x: left, y: (rect.y + rect.h / 2) * c.d + c.f, size: max(height, 0.1), text: "", bold: false,
                            italic: false, unmapped: false, endX: left + width)
                        rule.rule = true
                        segments.append(rule)
                    } else {
                        addInk(&state, &segments, [(rect.x, rect.y), (rect.x + rect.w, rect.y + rect.h)])
                    }
                }
                for subpath in state.subpaths { addInk(&state, &segments, subpath) }
            }
            state.rects.removeAll()
            state.subpaths.removeAll()
        case "S", "s":
            if state.collectRules {
                for subpath in state.subpaths {
                    if let shape = operatorShape(subpath, state.ctm) {
                        segments.append(shape)
                    } else if subpath.count != 2 || abs(subpath[0].y - subpath[1].y) * abs(state.ctm.d) >= 0.2 {
                        addInk(&state, &segments, subpath)
                    }
                }
                // A rule is a subpath of one horizontal segment; the edges of an outline are not rules.
                for subpath in state.subpaths where subpath.count == 2 {
                    let c = state.ctm
                    let ya = subpath[0].y * c.d + c.f
                    let yb = subpath[1].y * c.d + c.f
                    let xa = subpath[0].x * c.a + c.e
                    let xb = subpath[1].x * c.a + c.e
                    if abs(ya - yb) < 0.2 && abs(xb - xa) >= 2 && abs(c.b) < 1e-6 && abs(c.c) < 1e-6 {
                        var rule = PdfTextSegment(
                            x: min(xa, xb), y: ya, size: max(0.1, state.lineWidth * abs(c.d)), text: "", bold: false,
                            italic: false, unmapped: false, endX: max(xa, xb))
                        rule.rule = true
                        segments.append(rule)
                    }
                }
            }
            state.rects.removeAll()
            state.subpaths.removeAll()
        case "n":
            state.rects.removeAll()
            state.subpaths.removeAll()
        case "cm":
            state.ctm = Matrix.multiply(
                Matrix(
                    number(operands, 0) ?? 1, number(operands, 1) ?? 0,
                    number(operands, 2) ?? 0, number(operands, 3) ?? 1,
                    number(operands, 4) ?? 0, number(operands, 5) ?? 0),
                state.ctm)
        default:
            break
        }
    }

    /// ADR-0034: the bounding box of any other painted path ("ink": axes, ticks and curves of a chart) as a `path`
    /// pseudo segment with empty text. A formula candidate surrounded by ink is a label inside a drawing.
    private static func addInk(_ state: inout TextState, _ segments: inout [PdfTextSegment], _ raw: [(x: Double, y: Double)]) {
        if raw.isEmpty || state.inkCount >= 4000 { return }
        let c = state.ctm
        let points = raw.map { (x: $0.x * c.a + $0.y * c.c + c.e, y: $0.x * c.b + $0.y * c.d + c.f) }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        state.inkCount += 1
        var ink = PdfTextSegment(
            x: minX, y: (minY + maxY) / 2, size: maxY - minY, text: "", bold: false, italic: false, unmapped: false, endX: maxX)
        ink.path = true
        segments.append(ink)
    }

    /// An image drawn into a unit square that the CTM makes at most 2 pt high and at least 2 pt wide: a rule.
    private static func thinImageRule(_ c: Matrix) -> PdfTextSegment? {
        if abs(c.b) > 1e-6 || abs(c.c) > 1e-6 || abs(c.d) > 2 || abs(c.a) < 2 { return nil }
        let left = min(c.e, c.e + c.a)
        var rule = PdfTextSegment(
            x: left, y: c.f + c.d / 2, size: max(abs(c.d), 0.1), text: "", bold: false, italic: false,
            unmapped: false, endX: left + abs(c.a))
        rule.rule = true
        return rule
    }

    /// ADR-0034: a stroked outline that has the shape of a big operator or a root sign becomes a `path` pseudo segment
    /// whose text is the operator. "|" is a vertical stroke (a leg of a product sign), "○" a closed loop.
    private static func operatorShape(_ raw: [(x: Double, y: Double)], _ c: Matrix) -> PdfTextSegment? {
        if raw.count < 2 { return nil }
        let points = raw.map { (x: $0.x * c.a + $0.y * c.c + c.e, y: $0.x * c.b + $0.y * c.d + c.f) }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        let w = maxX - minX, h = maxY - minY
        if h < 3 || h > 80 || w > 80 { return nil }

        let u = points.map { w < 1e-6 ? 0.5 : ($0.x - minX) / w }
        let v = points.map { ($0.y - minY) / h }
        let n = points.count
        func near(_ pu: Double, _ pv: Double) -> Bool { (0..<n).contains { abs(u[$0] - pu) <= 0.15 && abs(v[$0] - pv) <= 0.15 } }
        var op: String?
        if n == 2 && w < 0.3 {
            op = "|"
        } else if n >= 8 && abs(u[0] - u[n - 1]) < 0.1 && abs(v[0] - v[n - 1]) < 0.1 {
            op = "○"
        } else if n >= 3 && n <= 5 && u[n - 1] >= 0.9 && v[n - 1] >= 0.9 && u[0] <= 0.1 && v[0] > 0.15 && v[0] < 0.75
                    && (1..<(n - 1)).contains(where: { v[$0] <= 0.1 && u[$0] > 0.2 && u[$0] < 0.8 }) {
            op = "√"
        } else if n >= 6 && near(0, 1) && near(1, 1) && near(0, 0) && near(1, 0)
                    && (0..<n).contains(where: { v[$0] >= 0.3 && v[$0] <= 0.7 && u[$0] >= 0.3 && u[$0] <= 0.8 }) {
            op = "∑"
        } else if n >= 5 && v[0] >= 0.9 && v[n - 1] >= 0.9 && u[0] <= 0.1 && u[n - 1] >= 0.9
                    && (0..<n).contains(where: { v[$0] <= 0.05 && u[$0] > 0.3 && u[$0] < 0.7 }) {
            op = "⋃"
        } else if n >= 5 && v[0] <= 0.1 && v[n - 1] <= 0.1 && u[0] <= 0.1 && u[n - 1] >= 0.9
                    && (0..<n).contains(where: { v[$0] >= 0.95 && u[$0] > 0.3 && u[$0] < 0.7 }) {
            op = "⋂"
        } else if n >= 5 && w <= 0.6 * h && v[0] >= 0.7 && u[0] >= 0.6 && v[n - 1] <= 0.3 && u[n - 1] <= 0.4 {
            op = "∫"
        }
        guard let op else { return nil }
        var shape = PdfTextSegment(
            x: minX, y: (minY + maxY) / 2, size: h, text: op, bold: false, italic: false, unmapped: false, endX: maxX)
        shape.path = true
        return shape
    }

    private static func moveLine(_ state: inout TextState, _ x: Double, _ y: Double) {
        state.lineMatrix = Matrix.multiply(Matrix.translation(x, y), state.lineMatrix)
        state.textMatrix = state.lineMatrix
    }

    private static func advance(_ state: inout TextState, _ tx: Double) {
        state.textMatrix = Matrix.multiply(Matrix.translation(tx, 0), state.textMatrix)
    }

    private static func show(
        _ state: inout TextState, _ segments: inout [PdfTextSegment],
        _ fonts: [String: PdfFontDecoder], _ marked: inout [MarkedContentFrame], _ bytes: [UInt8]?
    ) {
        guard let bytes, !bytes.isEmpty, let fontName = state.fontName else { return }
        let font = fonts[fontName]
        let codeLength = font?.codeLength ?? 1

        // Trm = Tm × CTM (9.4.4); font size and rise do not change the origin.
        let start = Matrix.multiply(state.textMatrix, state.ctm)
        var text = ""
        var unmapped = false
        var index = 0
        while index + codeLength <= bytes.count {
            let code = codeLength == 2
                ? (Int(bytes[index]) << 8) | Int(bytes[index + 1])
                : Int(bytes[index])
            let glyph: (text: String, width: Double, unmapped: Bool)
            if let font {
                glyph = font.decodeCode(code)
            } else {
                glyph = (PdfWinAnsi.decode([UInt8(truncatingIfNeeded: code)]), 500, false)
            }
            text += glyph.text
            unmapped = unmapped || glyph.unmapped

            // Word spacing applies to the single-byte code 32 only (9.3.3).
            let spacing = state.charSpacing
                + (codeLength == 1 && code == 32 ? state.wordSpacing : 0)
            advance(&state, (glyph.width / 1000 * state.fontSize + spacing) * state.scale)
            index += codeLength
        }

        if text.isEmpty { return }

        let end = Matrix.multiply(state.textMatrix, state.ctm)
        let scaled = state.fontSize * max(abs(start.d), abs(start.b))
        let size = scaled > 0 ? scaled : state.fontSize
        if let index = marked.lastIndex(where: { $0.actualText != nil }) {
            // The marked content replaces the glyphs; keep the position of the first run and emit
            // the replacement text when the EMC closes the frame.
            if marked[index].first == nil {
                marked[index].first = PdfTextSegment(
                    x: start.e, y: start.f, size: size, text: "", bold: font?.bold ?? false,
                    italic: font?.italic ?? false, unmapped: false, endX: end.e)
            }
            return
        }
        segments.append(PdfTextSegment(
            x: start.e, y: start.f,
            size: size,
            text: text,
            bold: font?.bold ?? false,
            italic: font?.italic ?? false,
            unmapped: unmapped,
            endX: end.e,
            rotated: abs(start.b) + abs(start.c) > abs(start.a) + abs(start.d)))
    }

    /// The `/ActualText` of a `BDC` property dictionary, if present.
    private static func actualText(_ operands: [PdfValue]) -> String? {
        guard operands.count > 1, case let .dictionary(properties) = operands[1],
              case let .string(text)? = properties["ActualText"] else { return nil }
        return PdfTextString.decode(text)
    }

    /// A marked-content frame; a `BDC` may carry replacement text.
    struct MarkedContentFrame {
        let actualText: String?
        /// Position of the first replaced run; nil while the frame has shown no text.
        var first: PdfTextSegment?
    }

    private static func name(_ operands: [PdfValue], _ index: Int) -> String? {
        guard index < operands.count, case let .name(name) = operands[index] else { return nil }
        return name
    }

    private static func string(_ operands: [PdfValue], _ index: Int) -> [UInt8]? {
        guard index >= 0, index < operands.count, case let .string(bytes) = operands[index] else {
            return nil
        }
        return bytes
    }

    private static func number(_ operands: [PdfValue], _ index: Int) -> Double? {
        guard index < operands.count else { return nil }
        switch operands[index] {
        case let .integer(integer): return Double(integer)
        case let .real(real): return real
        default: return nil
        }
    }

    private struct TextState {
        var ctm: Matrix = .identity
        var textMatrix: Matrix = .identity
        var lineMatrix: Matrix = .identity
        var fontName: String?
        var fontSize: Double = 12
        var leading: Double = 0
        var charSpacing: Double = 0
        var wordSpacing: Double = 0
        var scale: Double = 1
        // ADR-0034: thin filled rectangles and horizontal strokes (fraction bars) become `rule` pseudo segments.
        var collectRules = false
        var lineWidth: Double = 1
        var rects: [(x: Double, y: Double, w: Double, h: Double)] = []
        var subpaths: [[(x: Double, y: Double)]] = []
        var inkCount = 0
        var current: (x: Double, y: Double) = (0, 0)
    }

    struct Matrix: Equatable {
        let a, b, c, d, e, f: Double

        init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
            self.a = a; self.b = b; self.c = c; self.d = d; self.e = e; self.f = f
        }

        static let identity = Matrix(1, 0, 0, 1, 0, 0)

        static func translation(_ x: Double, _ y: Double) -> Matrix {
            Matrix(1, 0, 0, 1, x, y)
        }

        static func multiply(_ left: Matrix, _ right: Matrix) -> Matrix {
            Matrix(
                left.a * right.a + left.b * right.c,
                left.a * right.b + left.b * right.d,
                left.c * right.a + left.d * right.c,
                left.c * right.b + left.d * right.d,
                left.e * right.a + left.f * right.c + right.e,
                left.e * right.b + left.f * right.d + right.f)
        }
    }
}

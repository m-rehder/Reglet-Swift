import RegletCore

/// Translates a DOC file into the RTF Word itself would write for it (ADR-0053 phase 9): the same properties under their
/// RTF names, so that the RTF reader maps them to the model as it maps Word's RTF. Paragraphs and runs carry their
/// properties fully resolved (style, character style and direct formatting), as Word's RTF does. Port of the .NET `DocRtf`.
final class DocRtf {
    private let file: DocFile
    private let styles: DocStyles
    private let isCancelled: () -> Bool
    private var warnings: [String] = []
    private var rtf = ""
    private var colors: [Int] = []
    private var colorIndex: [Int: Int] = [:]
    private var rowScan = (from: -1, end: -1, found: -1)
    private var notes: [Int: (kind: Int, index: Int)] = [:]
    private var noteTexts: [[(start: Int, end: Int)]] = [[], []]
    private var comments: [Int: Int] = [:]
    private var commentTexts: [(start: Int, end: Int, initials: String, author: String, range: String?)] = []
    private var marksBefore: [Int: [String]] = [:]
    private var paragraphs: [Int: (pap: Pap, chp: Chp, grpprl: [UInt8])] = [:]
    private var sectionEnds: Set<Int> = []
    private var fields: [Bool] = []
    private var pictures: DocPictures!
    private var groupOpen = false
    private var groupProperties: String?
    private var rowIndex = -1
    private var inRow = false
    private var inStory = false

    private init(_ file: DocFile, _ isCancelled: @escaping () -> Bool) throws {
        self.file = file
        styles = try DocStyles(file)
        self.isCancelled = isCancelled
        pictures = DocPictures(file) { [unowned self] message in self.warn(message) }
    }

    /// The RTF of a DOC file, and the warnings about what it leaves out.
    static func translate(_ file: DocFile, _ isCancelled: @escaping () -> Bool) throws -> (rtf: [UInt8], warnings: [String]) {
        let translator = try DocRtf(file, isCancelled)
        let rtf = try translator.write()
        return (rtf, translator.warnings)
    }

    private func warn(_ message: String) {
        if !warnings.contains(message) { warnings.append(message) }
    }

    private func write() throws -> [UInt8] {
        try readNotes()
        try readComments()
        try readBookmarks()
        let sections = try readSections()
        let headers = try readHeaders()

        var start = 0
        for (index, section) in sections.enumerated() {
            if index > 0 { rtf += "\\sect" }
            rtf += "\\sectd" + Self.sectionRtf(section.sep)
            try writeHeaders(headers, index, section.sep)
            rtf += "\n"
            try writeRange(start, min(section.end, file.ccp[0]))
            start = section.end
        }
        closeFields(0)

        var head = "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc0"
        if file.facingPages { head += "\\facingp" }
        head += try fonts() + "{\\colortbl;"
        for color in colors { head += "\\red\(color >> 16)\\green\((color >> 8) & 0xFF)\\blue\(color & 0xFF);" }
        head += "}" + styleSheet() + (try DocLists.writeRtf(file)) + (try revisionTable()) + (try DocMetadata.infoRtf(file)) + "\n"
        // The RTF is ASCII: its parts go straight into the bytes, without a string of the whole.
        var bytes = Array(head.utf8)
        bytes.reserveCapacity(bytes.count + rtf.utf8.count + 1)
        bytes += rtf.utf8
        bytes.append(0x7D)
        return bytes
    }

    /// Writes the paragraphs of a CP range: a section of the main text, a note, a comment or a header.
    private func writeRange(_ start: Int, _ limit: Int) throws {
        let text = file.text
        // The FIB's counts may claim more text than the piece table holds.
        let end = min(limit, text.count)
        var cp = max(start, 0)
        while cp < end {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            try checkSize()
            var mark = cp
            while mark < end, !isMark(mark) { mark += 1 }
            let (pap, chp, _) = mark < end ? try paragraphAt(mark) : (Pap(), styles.paragraph(0).chp, [])
            let depth = pap.inTable ? max(pap.depth, 1) : 0
            if depth >= 1, !inRow {
                try startRow(mark, end)
            } else if depth == 0 {
                (rowIndex, inRow) = (-1, false)
            }

            // As the DOCX reader does: an empty paragraph that only ends a section is no paragraph, and one that only
            // holds a page break is the break.
            if depth == 0, mark < end, marksBefore[mark] == nil, marksBefore[cp] == nil,
               (mark == cp && text[mark] == 0x0C) || (mark == cp + 1 && text[cp] == 0x0C && text[mark] == 0x0D) {
                if mark != cp { rtf += "\\pard\\plain\\page\n" }
                cp = mark + 1
                continue
            }

            rtf += "\\pard\\plain" + paragraphRtf(pap, depth)
            try writeRuns(cp, min(mark, end), chp)
            closeGroup()
            if mark >= end {
                rtf += "\\par\n"
                break
            }
            writeMarks(at: mark)
            closeGroup()
            let character = text[mark]
            if character == 0x07, depth <= 1 {
                if pap.rowEnd {
                    rtf += "\\row"
                    inRow = false
                } else {
                    rtf += "\\cell"
                }
            } else if depth >= 2, pap.innerRowEnd {
                rtf += "{\\*\\nesttableprops " + Tap.read(try paragraphAt(mark).grpprl).writeRtf(firstRow: false, lastRow: false, color: color) + "\\nestrow}{\\nonesttables\\par}"
            } else if depth >= 2, pap.innerCell || character == 0x07 {
                rtf += "\\nestcell"
            } else {
                rtf += "\\par"
            }
            rtf += "\n"
            cp = mark + 1
        }
    }

    /// A row of the outermost table starts: its definition comes from the row's end mark further on.
    private func startRow(_ from: Int, _ end: Int) throws {
        let rowEnd = try self.rowEnd(from, end)
        if rowEnd < end {
            // The last row of a table takes the table's bottom border: no row of the same table follows its end.
            var next = rowEnd + 1
            while next < end, !isMark(next) { next += 1 }
            var last = true
            if next < end {
                let following = try paragraphAt(next).pap
                last = !following.inTable || max(following.depth, 1) != 1
            }
            rowIndex += 1
            rtf += Tap.read(try paragraphAt(rowEnd).grpprl).writeRtf(firstRow: rowIndex == 0, lastRow: last, color: color) + "\n"
            inRow = true
            return
        }

        // A row without its end mark: its cells are read as paragraphs.
        rowIndex = 0
        inRow = true
    }

    /// The mark that ends the outermost table row at or after `from`, or `end`. The last scan is kept: table paragraphs
    /// without a row end would otherwise each scan to the end again.
    private func rowEnd(_ from: Int, _ end: Int) throws -> Int {
        if rowScan.end == end, from >= rowScan.from, from <= rowScan.found { return rowScan.found }
        var found = end
        var mark = from
        while mark < end {
            if isMark(mark) {
                let pap = try paragraphAt(mark).pap
                if pap.inTable, pap.rowEnd, max(pap.depth, 1) == 1 {
                    found = mark
                    break
                }
            }
            mark += 1
        }
        rowScan = (from, end, found)
        return found
    }

    private func checkSize() throws {
        guard rtf.utf8.count <= ReaderGuard.maxDecodedBytes else {
            throw RegletError.validation("DOC: the document is too large to read.")
        }
    }

    /// Closes the fields still open above `depth`: a story's fields end with the story.
    private func closeFields(_ depth: Int) {
        while fields.count > depth {
            closeGroup()
            rtf += fields.removeLast() ? "}{\\fldrslt }}" : "}}"
        }
    }

    private func isMark(_ cp: Int) -> Bool {
        let character = file.text[cp]
        return character == 0x0D || character == 0x07 || (character == 0x0C && sectionEnds.contains(cp + 1))
    }

    private func paragraphAt(_ mark: Int) throws -> (pap: Pap, chp: Chp, grpprl: [UInt8]) {
        if let known = paragraphs[mark] { return known }
        let (istd, grpprl) = try file.paragraph(mark)
        let (stylePap, styleChp) = styles.paragraph(istd)
        var pap = stylePap
        pap.apply(grpprl)
        pap.style = styles.isParagraph(istd) ? istd : 0
        let paragraph = (pap, styleChp, grpprl)
        paragraphs[mark] = paragraph
        return paragraph
    }

    private func writeRuns(_ start: Int, _ end: Int, _ paragraph: Chp) throws {
        guard start < end else {
            writeMarks(at: start)
            return
        }
        for run in try file.characterRuns(start, end) {
            var chp = paragraph
            chp.apply(run.chpx, paragraph) { self.styles.character($0, paragraph) }
            if !run.piece.isEmpty { chp.apply(run.piece, paragraph) { self.styles.character($0, paragraph) } }
            let properties = characterRtf(chp)
            for cp in max(run.start, start)..<max(min(run.end, end), max(run.start, start)) {
                writeMarks(at: cp)
                try writeCharacter(cp, chp, properties)
            }
        }
    }

    private func writeCharacter(_ cp: Int, _ chp: Chp, _ properties: String) throws {
        let character = file.text[cp]
        let inInstruction = fields.last ?? false
        switch character {
        case 0x13:
            closeGroup()
            rtf += "{\\field{\\*\\fldinst "
            fields.append(true)
            return
        case 0x14 where inInstruction:
            closeGroup()
            rtf += "}{\\fldrslt "
            fields[fields.count - 1] = false
            return
        case 0x15 where !fields.isEmpty:
            closeGroup()
            rtf += fields.removeLast() ? "}{\\fldrslt }}" : "}}"
            return
        case 0x14, 0x15:
            return
        default:
            break
        }

        // A note or comment holds no other: a damaged file whose story reaches its own reference would repeat it forever.
        if !inStory, let note = notes[cp] {
            closeGroup()
            if character == 0x02 || !chp.special {
                rtf += "{" + properties + (character == 0x02 ? "\\chftn" : "")
                if character != 0x02 { Self.escape(character, &rtf) }
                rtf += "}"
            }
            let (noteStart, noteEnd) = noteTexts[note.kind][note.index]
            rtf += "{\\footnote" + (note.kind == 1 ? "\\ftnalt" : "") + " "
            try writeStory(noteStart, noteEnd)
            rtf += "}"
            return
        }

        if !inStory, character == 0x05, chp.special, let comment = comments[cp] {
            closeGroup()
            let (start, end, initials, author, range) = commentTexts[comment]
            if !initials.isEmpty { rtf += "{\\*\\atnid " + Self.escaped(initials) + "}" }
            rtf += "{\\*\\atnauthor " + Self.escaped(author) + "}\\chatn{\\*\\annotation"
            if let range { rtf += "{\\*\\atnref " + range + "}" }
            try writeStory(start, end)
            rtf += "}"
            return
        }

        if chp.special, character == 0x01 || character == 0x08 {
            closeGroup()
            if !inInstruction, !chp.fieldData {
                rtf += character == 0x01 ? try pictures.inline(chp.pictureFc) : try pictures.floating(cp)
                try checkSize()
            }
            return
        }

        let control: String?
        switch character {
        case 0x09: control = "\\tab "
        case 0x0B: control = "\\line "
        case 0x0C: control = "\\page "
        case 0x0E: control = "\\column "
        case 0x1E: control = "\\_"
        case 0x1F: control = "\\-"
        case 0xA0: control = "\\~"
        default: control = nil
        }
        if control == nil, character < 0x20 || (chp.special && character != 0x28) { return }
        if control == nil, let symbol = chp.symbol, chp.special {
            // A symbol (Insert > Symbol) is shown in its own font, not the run's.
            closeGroup()
            rtf += "{" + properties + "\\f\(symbol.font) "
            Self.escape(symbol.character, &rtf)
            rtf += "}"
            return
        }

        if !groupOpen {
            rtf += "{" + properties + " "
            groupOpen = true
            groupProperties = properties
        } else if groupProperties != properties {
            rtf += "}{" + properties + " "
            groupProperties = properties
        }
        if let control {
            rtf += control
        } else {
            Self.escape(character, &rtf)
        }
    }

    /// A note's or comment's text, outside the table the reference stands in.
    private func writeStory(_ start: Int, _ end: Int) throws {
        let saved = (rowIndex, inRow)
        let depth = fields.count
        (rowIndex, inRow, inStory) = (-1, false, true)
        defer { (rowIndex, inRow, inStory) = (saved.0, saved.1, false) }
        try writeRange(start, end)
        closeFields(depth)
    }

    private func closeGroup() {
        if groupOpen {
            rtf += "}"
            groupOpen = false
            groupProperties = nil
        }
    }

    private func writeMarks(at cp: Int) {
        guard let marks = marksBefore.removeValue(forKey: cp) else { return }
        closeGroup()
        for mark in marks { rtf += mark }
    }

    private func characterRtf(_ chp: Chp) -> String {
        var rtf = "\\f\(chp.font)\\fs\(chp.halfPoints)"
        if chp.bold { rtf += "\\b" }
        if chp.italic { rtf += "\\i" }
        if chp.strike { rtf += "\\strike" }
        if chp.doubleStrike { rtf += "\\striked1" }
        if chp.outline { rtf += "\\outl" }
        if chp.shadow { rtf += "\\shad" }
        if chp.smallCaps { rtf += "\\scaps" }
        if chp.caps { rtf += "\\caps" }
        if chp.hidden { rtf += "\\v" }
        if chp.emboss { rtf += "\\embo" }
        if chp.imprint { rtf += "\\impr" }
        switch chp.underline {
        case 0: break
        case 2: rtf += "\\ulw"
        case 3: rtf += "\\uldb"
        case 4: rtf += "\\uld"
        case 7, 39, 23, 55: rtf += "\\uldash"
        case 11, 27, 43: rtf += "\\ulwave"
        default: rtf += "\\ul"
        }
        rtf += chp.superscript == 1 ? "\\super" : chp.superscript == 2 ? "\\sub" : ""
        if chp.position != 0 { rtf += (chp.position > 0 ? "\\up" : "\\dn") + "\(abs(chp.position))" }
        if chp.spacing != 0 { rtf += "\\expndtw\(chp.spacing)" }
        if chp.scale != 100 { rtf += "\\charscalex\(chp.scale)" }
        if let color = chp.color { rtf += "\\cf\(self.color(color))" }
        if let background = chp.background { rtf += "\\chcbpat\(color(background))" }
        if let highlight = DocColors.fromIco(chp.highlight) { rtf += "\\highlight\(color(highlight))" }
        if chp.inserted { rtf += "\\revised\\revauth\(chp.insertAuthor)\\revdttm\(chp.insertDate)" }
        if chp.deleted { rtf += "\\deleted\\revauthdel\(chp.deleteAuthor)\\revdttmdel\(chp.deleteDate)" }
        return rtf
    }

    private func paragraphRtf(_ pap: Pap, _ depth: Int) -> String {
        var rtf = "\\s\(pap.style)"
        switch pap.alignment {
        case 1: rtf += "\\qc"
        case 2: rtf += "\\qr"
        case 3, 4, 5: rtf += "\\qj"
        default: rtf += "\\ql"
        }
        rtf += "\\li\(pap.left)\\ri\(pap.right)\\fi\(pap.firstLine)\\sb\(pap.before)\\sa\(pap.after)"
        if pap.line != 240 || !pap.multipleLines { rtf += "\\sl\(pap.line)\\slmult\(pap.multipleLines ? 1 : 0)" }
        if pap.keep { rtf += "\\keep" }
        if pap.keepNext { rtf += "\\keepn" }
        if pap.pageBreakBefore { rtf += "\\pagebb" }
        rtf += pap.widowControl ? "\\widctlpar" : "\\nowidctlpar"
        if pap.outline < 9 { rtf += "\\outlinelevel\(pap.outline)" }
        if pap.rightToLeft { rtf += "\\rtlpar" }
        for (border, word) in [(pap.top, "\\brdrt"), (pap.leftBorder, "\\brdrl"), (pap.bottom, "\\brdrb"), (pap.rightBorder, "\\brdrr")] {
            if let border, border.isVisible { rtf += word + Self.border(border, color) }
        }
        if let background = pap.background { rtf += "\\cbpat\(color(background))" }
        for tab in pap.tabs {
            switch tab.leader {
            case 1: rtf += "\\tldot"
            case 2: rtf += "\\tlhyph"
            case 3, 4: rtf += "\\tlul"
            default: break
            }
            switch tab.kind {
            case 1: rtf += "\\tqc"
            case 2: rtf += "\\tqr"
            case 3: rtf += "\\tqdec"
            default: break
            }
            rtf += "\\tx\(tab.position)"
        }
        if pap.list > 0 { rtf += "\\ls\(pap.list)\\ilvl\(pap.level)" }
        if depth > 0 { rtf += "\\intbl\\itap\(depth)" }
        return rtf + " "
    }

    private static func sectionRtf(_ sep: Sep) -> String {
        var rtf: String
        switch sep.breakKind {
        case 0: rtf = "\\sbknone"
        case 1: rtf = "\\sbkcol"
        case 3: rtf = "\\sbkeven"
        case 4: rtf = "\\sbkodd"
        default: rtf = "\\sbkpage"
        }
        rtf += "\\pgwsxn\(sep.width)\\pghsxn\(sep.height)"
        if sep.landscape { rtf += "\\lndscpsxn" }
        rtf += "\\marglsxn\(sep.left)\\margrsxn\(sep.right)\\margtsxn\(sep.top)\\margbsxn\(sep.bottom)"
        rtf += "\\headery\(sep.header)\\footery\(sep.footer)"
        if sep.columns > 1 { rtf += "\\cols\(sep.columns)\\colsx\(sep.columnSpace)" }
        if sep.titlePage { rtf += "\\titlepg" }
        if sep.restartPages { rtf += "\\pgnrestart\\pgnstarts\(sep.pageStart)" }
        if sep.lineModulus > 0 {
            rtf += "\\linemod\(sep.lineModulus)\\linex\(sep.lineDistance)\\linestarts\(sep.lineStart)"
            rtf += sep.lineRestart == 0 ? "\\lineppage" : sep.lineRestart == 1 ? "\\linerestart" : "\\linecont"
        }
        return rtf
    }

    /// A border's line, width (eighths of a point as twips) and colour after a border word.
    static func border(_ border: DocBorder, _ color: (Int?) -> Int) -> String {
        var rtf: String
        switch border.type {
        case 3: rtf = "\\brdrdb"
        case 6: rtf = "\\brdrdot"
        case 7, 8, 9, 22: rtf = "\\brdrdash"
        default: rtf = "\\brdrs"
        }
        rtf += "\\brdrw\(max(border.eighths * 5 / 2, 1))"
        if let value = border.color { rtf += "\\brdrcf\(color(value))" }
        return rtf
    }

    private func color(_ color: Int?) -> Int {
        guard let value = color else { return 0 }
        if let index = colorIndex[value] { return index }
        colors.append(value)
        colorIndex[value] = colors.count
        return colors.count
    }

    /// A UTF-16 unit as RTF: plain ASCII as itself, the rest as \u with no substitute (\uc0).
    static func escape(_ character: UInt16, _ rtf: inout String) {
        switch character {
        case 0x5C, 0x7B, 0x7D:
            rtf += "\\" + String(UnicodeScalar(UInt8(character)))
        case 0x20..<0x7F:
            rtf += String(UnicodeScalar(UInt8(character)))
        default:
            rtf += "\\u\(Int16(bitPattern: character)) "
        }
    }

    static func escaped(_ text: String) -> String {
        var rtf = ""
        for unit in text.utf16 where unit >= 0x20 { escape(unit, &rtf) }
        return rtf
    }

    private func fonts() throws -> String {
        var rtf = "{\\fonttbl"
        let table = try file.tableSlice(DocFile.sttbfFfn)
        if table.count >= 4 {
            let count = try DocFile.u16(table, 0)
            var at = 4
            var index = 0
            while index < count, at < table.count {
                let size = Int(table[at]) + 1
                if at + size > table.count { break }
                let ffn = Array(table[(at + 1)..<(at + size)])
                var name = ""
                if ffn.count > 39 {
                    var length = 0
                    while 39 + length * 2 + 1 < ffn.count, ffn[39 + length * 2] | ffn[39 + length * 2 + 1] != 0 { length += 1 }
                    name = DocFile.utf16(ffn, 39, length)
                }
                rtf += "{\\f\(index)\\fnil\\fcharset\(ffn.count > 3 ? Int(ffn[3]) : 0) " + Self.escaped(name.replacingOccurrences(of: ";", with: ",")) + ";}"
                at += size
                index += 1
            }
        }
        return rtf + "}"
    }

    private func styleSheet() -> String {
        var rtf = "{\\stylesheet"
        for istd in 0..<styles.count where styles.isParagraph(istd) {
            guard let name = styles.name(istd), !name.isEmpty else { continue }
            let pap = styles.paragraph(istd).pap
            rtf += "{\\s\(istd)"
            if pap.outline < 9 { rtf += "\\outlinelevel\(pap.outline)" }
            rtf += " " + Self.escaped(name.replacingOccurrences(of: ";", with: ",")) + ";}"
        }
        return rtf + "}"
    }

    private func revisionTable() throws -> String {
        let authors = try DocStrings.read(try file.tableSlice(DocFile.sttbfRMark))
        guard !authors.isEmpty else { return "" }
        var rtf = "{\\*\\revtbl"
        for author in authors { rtf += "{" + Self.escaped(author.text.replacingOccurrences(of: ";", with: ",")) + ";}" }
        return rtf + "}"
    }

    private func readSections() throws -> [(end: Int, sep: Sep)] {
        var sections: [(end: Int, sep: Sep)] = []
        let plc = try file.tableSlice(DocFile.plcfSed)
        let count = plc.count >= 4 ? (plc.count - 4) / 16 : 0
        for index in 0..<count {
            let end = try DocFile.i32(plc, (index + 1) * 4)
            let fcSepx = try DocFile.i32(plc, (count + 1) * 4 + index * 12 + 2)
            var sep = Sep()
            if fcSepx >= 0, fcSepx + 2 <= file.word.count {
                let size = Sprms.short(file.word, fcSepx)
                if size > 0, fcSepx + 2 + size <= file.word.count { sep.apply(Array(file.word[(fcSepx + 2)..<(fcSepx + 2 + size)])) }
            }
            sections.append((end, sep))
            sectionEnds.insert(end)
        }
        if sections.isEmpty || sections[sections.count - 1].end < file.ccp[0] {
            sections.append((file.ccp[0], sections.last?.sep ?? Sep()))
        }
        return sections
    }

    private func readHeaders() throws -> [(start: Int, end: Int)] {
        var stories: [(start: Int, end: Int)] = []
        let plc = try file.tableSlice(DocFile.plcfHdd)
        let start = file.storyStart(2)
        var index = 0
        while index + 1 < plc.count / 4 {
            stories.append((start + (try DocFile.i32(plc, index * 4)), start + (try DocFile.i32(plc, (index + 1) * 4))))
            index += 1
        }
        return stories
    }

    private func writeHeaders(_ stories: [(start: Int, end: Int)], _ section: Int, _ sep: Sep) throws {
        let words = ["\\headerl", "\\header", "\\footerl", "\\footer", "\\headerf", "\\footerf"]
        for kind in 0..<6 {
            let index = 6 + section * 6 + kind
            if index >= stories.count || (kind < 4 && kind % 2 == 0 && !file.facingPages) || (kind >= 4 && !sep.titlePage) { continue }
            let (start, end) = stories[index]
            if end <= start || start < 0 || end > file.text.count { continue }

            // Each story ends with an extra guard paragraph mark (LibreOffice reads it the same way); a story of
            // the guard alone is an empty header, while one of length zero inherits the previous section's.
            rtf += "{" + words[kind] + " "
            (rowIndex, inRow) = (-1, false)
            let depth = fields.count
            try writeRange(start, end - 1)
            closeFields(depth)
            rtf += "}"
        }
        (rowIndex, inRow) = (-1, false)
    }

    private func readNotes() throws {
        let kinds = [(DocFile.plcffndRef, DocFile.plcffndTxt, 1), (DocFile.plcfendRef, DocFile.plcfendTxt, 5)]
        for (kind, (reference, textEntry, story)) in kinds.enumerated() {
            let references = try file.tableSlice(reference)
            let texts = try file.tableSlice(textEntry)
            let count = references.count >= 4 ? (references.count - 4) / 6 : 0
            let start = file.storyStart(story)
            var index = 0
            while index < count, (index + 2) * 4 <= texts.count {
                let cp = try DocFile.i32(references, index * 4)
                if notes[cp] == nil { notes[cp] = (kind, index) }
                noteTexts[kind].append(try storyRange(start, texts, index))
                index += 1
            }
        }
    }

    /// A story's text range from its PLC, kept inside the text.
    private func storyRange(_ start: Int, _ plc: [UInt8], _ index: Int) throws -> (start: Int, end: Int) {
        let from = min(max(start + (try DocFile.i32(plc, index * 4)), 0), file.text.count)
        return (from, min(max(start + (try DocFile.i32(plc, (index + 1) * 4)), from), file.text.count))
    }

    private func readComments() throws {
        let references = try file.tableSlice(DocFile.plcfandRef)
        let texts = try file.tableSlice(DocFile.plcfandTxt)
        let count = references.count >= 4 ? (references.count - 4) / 34 : 0
        let start = file.storyStart(4)
        var authors: [String] = []
        let owners = try file.tableSlice(DocFile.grpXstAtnOwners)
        var at = 0
        while at + 2 <= owners.count {
            let length = try DocFile.u16(owners, at)
            authors.append(DocFile.utf16(owners, at + 2, length))
            at += 2 + length * 2
        }

        // The ranges comments mark: annotation bookmarks, each with the tag its comment names.
        var ranges: [Int: (start: Int, end: Int)] = [:]
        let tags = try DocStrings.read(try file.tableSlice(DocFile.sttbfAtnBkmk))
        let starts = try file.tableSlice(DocFile.plcfAtnBkf)
        let ends = try file.tableSlice(DocFile.plcfAtnBkl)
        let startCount = starts.count >= 4 ? (starts.count - 4) / 8 : 0
        let endCount = ends.count >= 4 ? (ends.count - 4) / 4 : 0
        for index in 0..<min(startCount, tags.count) {
            let end = Sprms.short(starts, (startCount + 1) * 4 + index * 4)
            if end >= 0, end < endCount, tags[index].extra.count >= 6 {
                ranges[try DocFile.i32(tags[index].extra, 2)] = (try DocFile.i32(starts, index * 4), try DocFile.i32(ends, end * 4))
            }
        }

        var index = 0
        while index < count, (index + 2) * 4 <= texts.count {
            let atrd = (count + 1) * 4 + index * 30
            let initialsLength = min(try DocFile.u16(references, atrd), 9)
            let initials = DocFile.utf16(references, atrd + 2, initialsLength)
            let owner = Sprms.short(references, atrd + 20)
            let tag = try DocFile.i32(references, atrd + 26)
            var range: String?
            if tag != -1, let marked = ranges[tag] {
                range = String(tag)
                addMark(marked.start, "{\\*\\atrfstart \(tag)}")
                addMark(marked.end, "{\\*\\atrfend \(tag)}")
            }

            // shortcut: no comment dates (ATRDPost10 is not parsed); read them when a user misses them.
            let cp = try DocFile.i32(references, index * 4)
            if comments[cp] == nil { comments[cp] = commentTexts.count }
            let (from, to) = try storyRange(start, texts, index)
            commentTexts.append((from, to, initials, owner >= 0 && owner < authors.count ? authors[owner] : "", range))
            index += 1
        }
    }

    private func readBookmarks() throws {
        let names = try DocStrings.read(try file.tableSlice(DocFile.sttbfBkmk))
        let starts = try file.tableSlice(DocFile.plcfBkf)
        let ends = try file.tableSlice(DocFile.plcfBkl)
        let startCount = starts.count >= 4 ? (starts.count - 4) / 8 : 0
        let endCount = ends.count >= 4 ? (ends.count - 4) / 4 : 0
        for index in 0..<min(startCount, names.count) {
            let name = Self.escaped(names[index].text)
            let end = Sprms.short(starts, (startCount + 1) * 4 + index * 4)
            addMark(try DocFile.i32(starts, index * 4), "{\\*\\bkmkstart " + name + "}")
            if end >= 0, end < endCount { addMark(try DocFile.i32(ends, end * 4), "{\\*\\bkmkend " + name + "}") }
        }
    }

    private func addMark(_ cp: Int, _ rtf: String) { marksBefore[cp, default: []].append(rtf) }
}

/// String tables (STTB): Unicode (marked by 0xFFFF) or single-byte strings, each with its extra data.
enum DocStrings {
    static func read(_ sttb: [UInt8]) throws -> [(text: String, extra: [UInt8])] {
        var strings: [(text: String, extra: [UInt8])] = []
        guard sttb.count >= 4 else { return strings }
        let wide = try DocFile.u16(sttb, 0) == 0xFFFF
        var at = wide ? 2 : 0
        let count = try DocFile.u16(sttb, at)
        let extra = try DocFile.u16(sttb, at + 2)
        at += 4
        var index = 0
        while index < count, at < sttb.count {
            let text: String
            if wide {
                if at + 2 > sttb.count { break }
                let length = try DocFile.u16(sttb, at)
                if at + 2 + length * 2 > sttb.count { break }
                text = DocFile.utf16(sttb, at + 2, length)
                at += 2 + length * 2
            } else {
                let length = Int(sttb[at])
                if at + 1 + length > sttb.count { break }
                text = String(decoding: Windows1252.decode(sttb[(at + 1)..<(at + 1 + length)]), as: UTF16.self)
                at += 1 + length
            }
            let data = at + extra <= sttb.count ? Array(sttb[at..<(at + extra)]) : []
            at += extra
            strings.append((text, data))
            index += 1
        }
        return strings
    }
}

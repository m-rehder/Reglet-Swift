import Foundation
import RegletCore

/// The RTF reader: a tokenizer over the bytes and an interpreter with a stack of group states, as the specification
/// describes it. Text flows into the current context (body, note, header or footer) and becomes runs, paragraphs, list
/// items and table cells; the header tables (fonts, colours, styles, lists, revision authors) are read on the way.
///
/// Text is kept as UTF-16 units like .NET, so `\u` can give one half of a surrogate pair; parameters are `Int` (64 bit),
/// so no arithmetic on a parsed value can overflow.
final class RtfReader {
    private static let maxGroupDepth = 1024
    private static let maxTableDepth = 64
    private static let maxTabStops = 64
    private static let maxCellsPerRow = 1000
    private static let rtfDefaultSize = 24

    private let data: [UInt8]
    private let isCancelled: () -> Bool
    private let collecting: Bool
    private var annotations: [String: AnnotationBuilder]
    private var warnings: [ReadWarning] = []
    private var warned: Set<String> = []
    private var stack: [State] = []
    private var state: State
    private var pos = 0
    private var skip = 0

    // Undecoded bytes of the text and the code page they are in.
    private var pending: [UInt8] = []
    private var pendingCodePage = 0
    private var decoders: [Int: CodePageDecoder] = [:]

    // Header tables.
    private var fonts: [Int: (name: String, codePage: Int)] = [:]
    private var fontId = 0
    private var fontCodePage = 0
    private var colors: [Color?] = []
    private var red = 0
    private var green = 0
    private var blue = 0
    private var colorSet = false
    private var styles: [Int: (name: String, outline: Int)] = [:]
    // The formatting a paragraph style of the style sheet gives (Word writes each style's whole formatting there).
    private var styleFormats: [Int: (para: ParaFormat, char: CharFormat)] = [:]
    private var styleNumber = 0
    private var styleIsParagraph = false
    private var lists: [Int: ListEntry] = [:]
    private var overrides: [Int: Int] = [:]
    private var list: ListEntry?
    private var level: LevelEntry?
    private var overrideList = 0
    private var overrideNumber = 0
    // In the order they were made, as .NET's dictionary gives its values.
    private var definitions: [String: NumberingDefinition] = [:]
    private var definitionOrder: [String] = []
    private var authors: [String] = []
    private var codePage = 1252
    private var defaultFont = -1
    private var defaultSize = RtfReader.rtfDefaultSize
    private var language = 0
    private var facing = false
    private var htmlAutoSpacing = false

    // Document properties.
    private var info: [String: String] = [:]
    private var properties: [String: String] = [:]
    private var variables: [String: String] = [:]
    private var propertyName: String?
    private var time = [0, 0, 0, 0, 0]
    private var created: Date?

    // Sections.
    private var documentSetup = PageSetup.standard
    private var section = PageSetup.standard
    private var sections: [Section] = []
    private var bands: [String: HeaderFooter?] = [:]
    private var inherited: [String: HeaderFooter?] = [:]
    private var body: Context

    // A table of contents whose field closed inside its last entry: the entry's paragraph ends it (context, paragraphs
    // including that one, field code).
    private var openContents: (context: Context, paragraphs: Int, instruction: String)?

    // Tables: the row being defined and the last definition of each depth.
    private var row: RowDefinition?
    private var cell = CellDefinition()
    private var border: (target: BorderTarget, border: Border)?
    private var tabAlignment = TabStopAlignment.left
    private var tabLeader = TabStopLeader.none

    // Older lists (\pn), for the paragraph until the next \pard.
    private var oldList = OldList()

    // Comments, tracked changes and counters.
    private var annotationInitials: String?
    private var annotationAuthor: String?
    private var commentIds: [String: Int] = [:]
    private var rangeStarts: Set<String> = []
    private var nextComment = 1
    private var nextRevision = 1
    private var textLength = 0
    private var blockCount = 0
    private var cellCount = 0
    private var mediaBytes = 0
    private let media = ReaderGuard.MediaBudget()

    private init(_ data: [UInt8], _ isCancelled: @escaping () -> Bool, _ annotations: [String: AnnotationBuilder]?) {
        self.data = data
        self.isCancelled = isCancelled
        collecting = annotations == nil
        self.annotations = annotations ?? [:]
        let body = Context(.body)
        self.body = body
        state = State(body)
        pending.reserveCapacity(256)
    }

    static func read(_ data: [UInt8], _ isCancelled: @escaping () -> Bool) throws -> ReadResult {
        var start = 0
        while start < data.count, data[start] == 0x20 || data[start] == 0x0D || data[start] == 0x0A || data[start] == 0x09 {
            start += 1
        }
        guard data.count - start >= 5, Array(data[start..<start + 5]) == Array("{\\rtf".utf8) else {
            throw RegletError.validation("RTF: the file does not start with {\\rtf.")
        }

        // A comment's author and text follow the range it marks: a first pass collects them when there are ranges.
        var annotations: [String: AnnotationBuilder] = [:]
        if contains(data, Array("atrfstart".utf8)) {
            let first = RtfReader(data, isCancelled, nil)
            _ = try first.parse()
            annotations = first.annotations
        }
        return try RtfReader(data, isCancelled, annotations).parse()
    }

    private static func contains(_ data: [UInt8], _ needle: [UInt8]) -> Bool {
        guard let head = needle.first, data.count >= needle.count else { return false }
        var i = 0
        let last = data.count - needle.count
        while i <= last {
            if data[i] == head {
                var j = 1
                while j < needle.count, data[i + j] == needle[j] { j += 1 }
                if j == needle.count { return true }
            }
            i += 1
        }
        return false
    }

    // MARK: - tokenizer

    private func parse() throws -> ReadResult {
        var steps = 0
        while pos < data.count {
            steps += 1
            if steps & 4095 == 0, isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            switch data[pos] {
            case 0x7B:
                pos += 1
                try groupStart()
            case 0x7D:
                pos += 1
                try groupEnd()
            case 0x5C:
                try control()
            case 0x0D, 0x0A:
                pos += 1
            default:
                let start = pos
                while pos < data.count {
                    let byte = data[pos]
                    if byte == 0x7B || byte == 0x7D || byte == 0x5C || byte == 0x0D || byte == 0x0A { break }
                    pos += 1
                }
                try plainBytes(start, pos)
            }
        }

        try flushBytes()
        while !stack.isEmpty {
            try groupEnd()
        }
        return try finish()
    }

    private func control() throws {
        pos += 1
        guard pos < data.count else { return }

        let first = data[pos]
        if !Self.isLetter(first) {
            pos += 1
            try symbol(first)
            return
        }

        let start = pos
        while pos < data.count, Self.isLetter(data[pos]), pos - start < 32 {
            pos += 1
        }
        let word = String(decoding: data[start..<pos], as: UTF8.self)
        while pos < data.count, Self.isLetter(data[pos]) {
            pos += 1
        }

        var parameter: Int?
        let negative = pos < data.count && data[pos] == 0x2D && pos + 1 < data.count && Self.isDigit(data[pos + 1])
        if negative { pos += 1 }
        if pos < data.count, Self.isDigit(data[pos]) {
            var value = 0
            while pos < data.count, Self.isDigit(data[pos]) {
                value = min(value * 10 + Int(data[pos] - 0x30), Int(Int32.max))
                pos += 1
            }
            parameter = negative ? -value : value
        }
        if pos < data.count, data[pos] == 0x20 { pos += 1 }

        if word == "bin" {
            // Binary data: the parameter counts the bytes that follow.
            let length = min(max(parameter ?? 0, 0), data.count - pos)
            if skip == 0, state.destination == .picture, let picture = state.picture {
                picture.data.append(contentsOf: data[pos..<pos + length])
            }
            pos += length
            return
        }

        if skip > 0 {
            skip -= 1
            return
        }

        try flushBytes()
        try self.word(word, parameter)
    }

    private func symbol(_ symbol: UInt8) throws {
        if symbol == 0x27 {
            var value = -1
            if pos + 1 < data.count {
                let high = Self.hex(data[pos])
                let low = Self.hex(data[pos + 1])
                if high >= 0, low >= 0 { value = high << 4 | low }
            }
            if value >= 0 { pos += 2 }
            if skip > 0 {
                skip -= 1
                return
            }
            if value >= 0 { try addBytes([UInt8(value)]) }
            return
        }

        if skip > 0 {
            skip -= 1
            return
        }

        switch symbol {
        case 0x5C, 0x7B, 0x7D:
            try addBytes([symbol])
        case 0x2A:
            state.starred = true
        case 0x7E:
            try text("\u{00A0}")
        case 0x2D:
            try text("\u{00AD}")
        case 0x5F:
            try text("\u{2011}")
        case 0x0D, 0x0A:
            try flushBytes()
            try word("par", nil)
        case 0x09:
            try text("\t")
        default:
            break
        }
    }

    private func plainBytes(_ start: Int, _ end: Int) throws {
        var start = start
        if skip > 0 {
            let skipped = min(skip, end - start)
            skip -= skipped
            start += skipped
        }

        if state.destination == .picture {
            state.picture?.addHex(data[start..<end])
            return
        }
        try addBytes(data[start..<end])
    }

    /// Adds undecoded text bytes (as .NET's `AddByte` for each of them; the state does not change in between).
    private func addBytes<Bytes: Collection>(_ bytes: Bytes) throws where Bytes.Element == UInt8 {
        guard !bytes.isEmpty, state.destination != .skip, !state.ignoreText else { return }
        if state.destination == .picture {
            state.picture?.addHex(bytes)
            return
        }

        let codePage = currentCodePage()
        if !pending.isEmpty, codePage != pendingCodePage {
            try flushBytes()
        }
        pendingCodePage = codePage
        pending.append(contentsOf: bytes)
    }

    private func flushBytes() throws {
        guard !pending.isEmpty else { return }
        let units = decode(pending, pendingCodePage)
        pending.removeAll(keepingCapacity: true)
        try text(units)
    }

    private func currentCodePage() -> Int {
        if state.destination == .fontTable {
            return fontCodePage == 0 ? codePage : fontCodePage
        }
        let font = state.char.font < 0 ? defaultFont : state.char.font
        if let entry = fonts[font], entry.codePage != 0 { return entry.codePage }
        return codePage
    }

    // MARK: - code pages

    private func decode(_ bytes: [UInt8], _ codePage: Int) -> [UInt16] {
        decoder(codePage).decode(bytes)
    }

    private func decoder(_ codePage: Int) -> CodePageDecoder {
        if let decoder = decoders[codePage] { return decoder }
        let decoder: CodePageDecoder
        if let known = CodePageDecoder.make(codePage) {
            decoder = known
        } else {
            warn("RTF: code page \(codePage) is not known; its text is read as Windows-1252.")
            decoder = .windows1252
        }
        decoders[codePage] = decoder
        return decoder
    }

    private static func isLetter(_ value: UInt8) -> Bool {
        (value >= 0x61 && value <= 0x7A) || (value >= 0x41 && value <= 0x5A)
    }

    private static func isDigit(_ value: UInt8) -> Bool { value >= 0x30 && value <= 0x39 }

    fileprivate static func hex(_ value: UInt8) -> Int {
        switch value {
        case 0x30...0x39: return Int(value) - 0x30
        case 0x61...0x66: return Int(value) - 0x61 + 10
        case 0x41...0x46: return Int(value) - 0x41 + 10
        default: return -1
        }
    }

    // MARK: - groups

    private func groupStart() throws {
        try flushBytes()
        skip = 0
        if stack.count >= Self.maxGroupDepth {
            throw RegletError.validation("RTF: the groups are nested too deeply.")
        }

        let parent = state
        stack.append(parent)
        state = parent.clone()

        // An entry of a table in the header is a group of its own.
        switch parent.destination {
        case .fontTable where parent.entry, .styleSheet where parent.entry:
            // A group inside an entry (\panose, \falt, \keycode) is not an entry of its own.
            break
        case .fontTable:
            state.text = TextBuffer()
            state.opened = true
            state.entry = true
            fontCodePage = 0
        case .styleSheet:
            state.text = TextBuffer()
            state.opened = true
            state.entry = true
            styleNumber = 0
            styleIsParagraph = true
        case .parts:
            state.destination = .part
            state.text = TextBuffer()
            state.opened = true
        default:
            break
        }
    }

    private func groupEnd() throws {
        try flushBytes()
        skip = 0
        guard let parent = stack.popLast() else { return }

        let closing = state
        if let context = closing.openedContext, !context.run.isEmpty || !context.inlines.isEmpty {
            // The last paragraph of a note or band often has no \par.
            try endParagraph()
        }

        state = parent
        if closing.opened {
            try close(closing)
        }
    }

    private func close(_ closing: State) throws {
        if let context = closing.openedContext {
            try closeContext(closing, context)
            return
        }

        if closing.shapeOwner, let shape = closing.shape {
            try finishShape(shape)
            return
        }

        if let field = closing.field, closing.destination == .fieldGroup {
            try finishField(field)
            return
        }

        let units = closing.text?.units ?? []
        let text = Self.string(units)
        switch closing.destination {
        case .fontTable where !Self.trim(text).isEmpty:
            addFont(units)
        case .styleSheet where closing.text != nil:
            let name = Self.trim(Self.string(Self.firstPart(units, 0x3B)))
            if styleIsParagraph && !name.isEmpty {
                styles[styleNumber] = (name, closing.para.outline)
                styleFormats[styleNumber] = (closing.para, closing.char)
            }
        case .infoText:
            info[closing.key ?? ""] = Self.trim(text)
        case .creationTime:
            created = Self.date(time[0], time[1], time[2], time[3], time[4])
        case .propertyName:
            propertyName = Self.trim(text)
        case .propertyValue:
            if let propertyName, !propertyName.isEmpty {
                properties[propertyName] = text
            }
        case .part:
            state.parts?.items.append(text)
        case .parts where closing.key == "docvar" && (closing.parts?.items.count ?? 0) >= 2:
            if let parts = closing.parts?.items { variables[Self.trim(parts[0])] = parts[1] }
        case .parts where closing.key == "revtbl":
            for author in closing.parts?.items ?? [] {
                var units = Array(author.utf16)
                while units.last == 0x3B { units.removeLast() }
                authors.append(Self.trim(Self.string(units)))
            }
        case .listLevel where list != nil && level != nil:
            if let list, let level {
                level.bold = closing.char.bold
                level.color = closing.char.color
                level.font = closing.char.font
                list.levels.append(level)
            }
            level = nil
        case .levelText where level != nil:
            level?.text = units
        case .list where list != nil:
            if let list { lists[list.id] = list }
            list = nil
        case .listOverride:
            overrides[overrideNumber] = overrideList
        case .defaultCharacter:
            if closing.char.size > 0 { defaultSize = closing.char.size }
            if closing.char.font >= 0 { defaultFont = closing.char.font }
        case .picture where closing.picture != nil:
            if let picture = closing.picture { try addPicture(picture) }
        case .bookmarkStart:
            try addBookmark(Self.trim(text), end: false)
        case .bookmarkEnd:
            try addBookmark(Self.trim(text), end: true)
        case .indexEntry where !Self.trim(text).isEmpty:
            let colon = units.firstIndex(of: 0x3A)
            let entry: IndexEntry
            do {
                entry = try IndexEntry(
                    text: Self.string(units[..<(colon ?? units.count)]),
                    subText: colon.map { Self.string(units[($0 + 1)...]) })
            } catch {
                warn("RTF: an index entry the model cannot hold is left out.")
                break
            }
            try inline(entry)
        case .shapeName:
            closing.shape?.name = Self.trim(text)
        case .shapeValue:
            if let shape = closing.shape, let name = shape.name { shape.properties[name] = Self.trim(text) }
        case .annotationId:
            annotationInitials = Self.trim(text)
        case .annotationAuthor:
            annotationAuthor = Self.trim(text)
        case .annotationReference where closing.annotation != nil:
            closing.annotation?.reference = Self.trim(text)
        case .annotationDate where closing.annotation != nil:
            closing.annotation?.date = Int64(Self.trim(text)).flatMap { Self.dttm($0) }
        case .annotation where closing.annotation != nil:
            if let annotation = closing.annotation { try finishAnnotation(annotation) }
        case .rangeStart:
            try commentStart(Self.trim(text))
        case .rangeEnd:
            if let id = commentIds[Self.trim(text)] {
                try inline(try CommentEnd(id: id))
            }
        default:
            break
        }
    }

    // MARK: - control words

    private func word(_ name: String, _ parameter: Int?) throws {
        let key = Self.keywords[name]
        var value = parameter ?? 0
        let on = parameter != 0
        if state.starred {
            state.starred = false
            if key.map({ !Self.starredDestinations.contains($0) }) ?? true {
                state.destination = .skip
                return
            }
        }

        guard state.destination != .skip, let key else { return }

        if try destinations(key) { return }

        if state.destination == .creationTime {
            switch key {
            case .yr: time[0] = value; return
            case .mo: time[1] = value; return
            case .dy: time[2] = value; return
            case .hr: time[3] = value; return
            case .min: time[4] = value; return
            default: break
            }
        }

        if state.destination == .listOverride && key == .ls {
            overrideNumber = value
            return
        }

        // A list level's indents and Word 6's numbering (\levelold: with a \levelindent the text starts at the
        // paragraph's indent as after a tab, with none it follows the number after \levelspace).
        if state.destination == .listLevel, let level {
            switch key {
            case .li, .lin: level.left = value; return
            case .fi: level.first = value; return
            case .levelold: level.old = on; return
            case .levelindent: level.oldIndent = value; return
            case .levelspace: level.oldSpace = value; return
            default: break
            }
        }

        if (key == .up || key == .dn) && parameter == nil {
            value = 6
        }

        if shapeWord(key, value) || picture(key, value) || headerWord(key, value) || characterWord(key, value, on) { return }
        if try paragraphWord(key, value) { return }
        if tableWord(key, value) || sectionWord(key, value) { return }

        switch key {
        case .par:
            if state.destination == .annotation {
                state.annotation?.paragraphs.append([])
            } else if state.destination == .body {
                try endParagraph()
            }
        case .sect:
            if state.destination == .body && state.context === body {
                try endSection()
            }
        case .page:
            try breakBlock(PageBreak())
        case .column:
            try breakBlock(ColumnBreak())
        case .cell:
            try endCell(nested: false)
        case .nestcell:
            try endCell(nested: true)
        case .row:
            try endRow(nested: false)
        case .nestrow:
            try endRow(nested: true)
        case .u:
            try text([UInt16(truncatingIfNeeded: min(max(value, -32768), 65535))])
            skip = state.uc
        case .uc:
            state.uc = min(max(value, 0), 16)
        case .tab:
            try text("\t")
        case .line:
            // In a field code a line break is the line separator the writer turned into \line.
            try text(state.destination == .fieldInstruction ? "\u{2028}" : "\n")
        case .emdash: try text("\u{2014}")
        case .endash: try text("\u{2013}")
        case .bullet: try text("\u{2022}")
        case .lquote: try text("\u{2018}")
        case .rquote: try text("\u{2019}")
        case .ldblquote: try text("\u{201C}")
        case .rdblquote: try text("\u{201D}")
        case .emspace: try text("\u{2003}")
        case .enspace: try text("\u{2002}")
        case .qmspace: try text("\u{2005}")
        case .zwj: try text("\u{200D}")
        case .zwnj: try text("\u{200C}")
        case .ltrmark: try text("\u{200E}")
        case .rtlmark: try text("\u{200F}")
        case .chpgn:
            try inline(PageNumberField())
        case .chdate:
            try inline(DateField())
        case .ftnalt:
            state.endnote = true
        case .red: red = value; colorSet = true
        case .green: green = value; colorSet = true
        case .blue: blue = value; colorSet = true
        case .listid:
            if state.destination == .list, let list {
                list.id = value
            } else if state.destination == .listOverride {
                overrideList = value
            }
        case .levelnfc, .levelnfcn:
            level?.format = value
        case .levelstartat:
            level?.start = value
        case .levelfollow:
            level?.follow = value
        case .levellegal:
            level?.legal = value != 0
        case .pnlvlblt: oldList.active = true; oldList.bullet = true
        case .pnlvlbody: oldList.active = true; oldList.bullet = false
        case .pnlvlcont: oldList.active = true; oldList.continues = true
        case .pnlvl: oldList.active = true; oldList.level = min(max(value - 1, 0), 8)
        case .pndec: oldList.format = .decimal
        case .pnucrm: oldList.format = .upperRoman
        case .pnlcrm: oldList.format = .lowerRoman
        case .pnucltr: oldList.format = .upperLetter
        case .pnlcltr: oldList.format = .lowerLetter
        case .pnstart: oldList.start = max(1, value)
        default:
            break
        }
    }

    /// The words that open a destination; true when the word was one.
    private func destinations(_ key: Keyword) throws -> Bool {
        switch key {
        case .fonttbl: open(.fontTable); fontCodePage = 0; return true
        case .colortbl: open(.colorTable); return true
        case .stylesheet: open(.styleSheet); return true
        case .info: open(.info); return true
        case .title, .subject, .author, .keywords:
            guard state.destination == .info else { return false }
            open(.infoText)
            state.key = key.rawValue
            return true
        case .creatim:
            guard state.destination == .info else { return false }
            time = [0, 0, 0, 0, 0]
            open(.creationTime)
            return true
        case .userprops: open(.userProperties); return true
        case .propname: open(.propertyName); return true
        case .staticval: open(.propertyValue); return true
        case .docvar, .revtbl:
            open(.parts)
            state.key = key.rawValue
            state.parts = PartList()
            return true
        case .listtable: open(.listTable); return true
        case .list:
            guard state.destination == .listTable else { return false }
            list = ListEntry()
            open(.list)
            return true
        case .listlevel:
            guard list != nil else { return false }
            level = LevelEntry()
            open(.listLevel)
            return true
        case .leveltext:
            guard level != nil else { return false }
            open(.levelText)
            return true
        case .listoverridetable: open(.listOverrideTable); return true
        case .listoverride:
            overrideList = 0
            overrideNumber = 0
            open(.listOverride)
            return true
        case .defchp: open(.defaultCharacter); return true
        case .field:
            if state.destination == .body {
                let context = state.context
                try flushRun(context)
                open(.fieldGroup)
                state.field = FieldBuilder(context, context.inlines.count, context.paragraphs)
            }
            return true
        case .fldinst:
            if let field = state.field, state.destination == .fieldGroup {
                state.destination = .fieldInstruction
                state.text = field.instruction
            } else if state.destination != .fieldInstruction {
                state.destination = .skip
            }
            return true
        case .fldrslt:
            if state.destination == .fieldGroup {
                state.destination = .body
            } else if state.destination != .fieldInstruction {
                state.destination = .skip
            }
            return true
        case .pict:
            if state.destination == .body || state.destination == .shapeInstance {
                open(.picture)
                state.picture = PictureBuilder()
            } else {
                state.destination = .skip
            }
            return true
        case .shppict, .result, .ud:
            state.ignoreText = false
            return true
        case .upr:
            state.ignoreText = true
            return true
        case .object:
            warn("RTF: an embedded object is read as its picture.")
            return true
        case .shp:
            // Finished in finishShape: a text box becomes a DrawingShape, a picture stays in line.
            state.shape = ShapeBuilder()
            state.shapeOwner = true
            state.opened = true
            return true
        case .sn:
            guard state.shape != nil else { return false }
            open(.shapeName)
            return true
        case .sv:
            guard state.shape != nil else { return false }
            open(.shapeValue)
            return true
        case .shpinst:
            state.destination = .shapeInstance
            return true
        case .nesttableprops:
            state.destination = .nestTableProperties
            return true
        case .bkmkstart: open(.bookmarkStart); return true
        case .bkmkend: open(.bookmarkEnd); return true
        case .xe:
            guard state.destination == .body else { return false }
            open(.indexEntry)
            return true
        case .atnid: open(.annotationId); return true
        case .atnauthor: open(.annotationAuthor); return true
        case .atrfstart: open(.rangeStart); return true
        case .atrfend: open(.rangeEnd); return true
        case .annotation:
            if state.destination == .body {
                open(.annotation)
                state.annotation = AnnotationBuilder(annotationInitials, annotationAuthor)
                (annotationInitials, annotationAuthor) = (nil, nil)
            } else {
                state.destination = .skip
            }
            return true
        case .atnref:
            guard state.annotation != nil else { return false }
            open(.annotationReference)
            return true
        case .atndate:
            guard state.annotation != nil else { return false }
            open(.annotationDate)
            return true
        case .footnote:
            try openContext(.note, nil)
            return true
        case .header, .headerr, .headerl, .headerf, .footer, .footerr, .footerl, .footerf:
            try openContext(.band, key.rawValue)
            return true
        case .pn:
            state.destination = .oldList
            oldList.active = true
            return true
        case .pntext, .listtext, .pntxta, .pntxtb, .nonshppict, .shprslt, .nonesttables, .tc, .txe, .rxe, .template, .filetbl,
             .ftnsep, .ftnsepc, .ftncn, .aftnsep, .aftnsepc, .aftncn, .objdata, .objclass, .objname, .datafield, .defpap,
             .levelnumbers, .listname, .operator, .comment, .doccomm, .company, .manager, .category, .hlinkbase, .revtim,
             .printim, .buptim, .private, .atnparent, .atntime, .atnicn, .mmathPr, .generator:
            state.destination = .skip
            return true
        case .shptxt:
            if let shape = state.shape, shape.content == nil, state.destination == .shapeInstance {
                try openTextBox()
                return true
            }
            warn("RTF: a text box is left out.")
            state.destination = .skip
            return true
        default:
            return false
        }
    }

    private static let starredDestinations: Set<Keyword> = [
        .userprops, .propname, .staticval, .docvar, .revtbl, .listtable, .list, .listlevel, .leveltext,
        .listoverridetable, .listoverride, .defchp, .fldinst, .shppict, .ud, .upr, .shpinst, .nesttableprops,
        .bkmkstart, .bkmkend, .atnid, .atnauthor, .atrfstart, .atrfend, .annotation, .atnref, .atndate, .pn,
        .xe, .footnote, .field, .fldrslt, .pict, .shp, .object, .result,
    ]

    private func open(_ destination: Destination) {
        state.destination = destination
        state.opened = true
        state.text = TextBuffer()
    }

    private func headerWord(_ key: Keyword, _ value: Int) -> Bool {
        switch key {
        case .f where state.destination == .fontTable:
            fontId = value
        case .fcharset where state.destination == .fontTable:
            fontCodePage = Charsets.codePage(value)
        case .cpg where state.destination == .fontTable:
            fontCodePage = value
        case .s where state.destination == .styleSheet:
            styleNumber = value
            styleIsParagraph = true
        case .cs where state.destination == .styleSheet, .ds where state.destination == .styleSheet,
             .ts where state.destination == .styleSheet:
            styleIsParagraph = false
        case .ansicpg:
            codePage = value > 0 ? value : 1252
        case .mac:
            codePage = 10000
        case .pc:
            codePage = 437
        case .pca:
            codePage = 850
        case .deff:
            defaultFont = value
        case .deflang:
            language = value
        case .facingp:
            facing = true
        case .htmautsp:
            htmlAutoSpacing = true
        case .paperw: documentSetup.width = value; section.width = value
        case .paperh: documentSetup.height = value; section.height = value
        case .margl: documentSetup.left = value; section.left = value
        case .margr: documentSetup.right = value; section.right = value
        case .margt: documentSetup.top = value; section.top = value
        case .margb: documentSetup.bottom = value; section.bottom = value
        case .landscape: documentSetup.landscape = true; section.landscape = true
        default:
            return false
        }
        return true
    }

    private func characterWord(_ key: Keyword, _ value: Int, _ on: Bool) -> Bool {
        var format = state.char
        switch key {
        case .plain: format = .plain
        case .b: format.bold = on
        case .i: format.italic = on
        case .ul, .ulw, .ulth, .ulhair: format.underline = on ? .single : .none
        case .uldb: format.underline = .double
        case .uld, .ulthd: format.underline = .dotted
        case .uldash, .ulthdash, .uldashd, .uldashdd, .ulldash: format.underline = .dashed
        case .ulwave, .ululdbwave, .ulhwave: format.underline = .wave
        case .ulnone: format.underline = .none
        case .ulc: format.underlineColor = value
        case .strike: format.strike = on ? .single : .none
        case .striked: format.strike = on ? .double : .none
        case .super: format.baseline = on ? .superscript : .normal
        case .sub: format.baseline = on ? .subscript : .normal
        case .nosupersub: format.baseline = .normal
        case .up: format.position = value
        case .dn: format.position = -value
        case .caps: format.caps = on
        case .scaps: format.smallCaps = on
        case .v: format.hidden = on
        case .outl: format.effects = Self.flag(format.effects, .outline, on)
        case .shad: format.effects = Self.flag(format.effects, .shadow, on)
        case .embo: format.effects = Self.flag(format.effects, .emboss, on)
        case .impr: format.effects = Self.flag(format.effects, .engrave, on)
        case .cf: format.color = value
        case .cb, .chcbpat: format.background = value
        case .highlight: format.highlight = value
        case .f where state.destination != .fontTable: format.font = value
        case .fs: format.size = min(max(value, 0), 3276)
        case .expndtw: format.spacing = value
        case .expnd: format.spacing = value * 5
        case .charscalex: format.scale = value == 100 ? 0 : min(max(value, 1), 600)
        case .kerning: format.kerning = value
        case .chbrdr:
            let start = Border(style: .single, width: 0, color: 0)
            border = (.character, start)
            format.border = start
        case .revised: format.revised = on
        case .deleted: format.deleted = on
        case .revauth: format.revisionAuthor = value
        case .revauthdel: format.deletionAuthor = value
        case .revdttm: format.revisionDate = value
        case .revdttmdel: format.deletionDate = value
        default:
            return false
        }
        state.char = format
        return true
    }

    private func paragraphWord(_ key: Keyword, _ value: Int) throws -> Bool {
        var format = state.para
        switch key {
        case .pard:
            format = ParaFormat()
            oldList = OldList()
            tabAlignment = .left
            tabLeader = .none
        case .ql: format.alignment = .left
        case .qc: format.alignment = .center
        case .qr: format.alignment = .right
        case .qj, .qd: format.alignment = .justify
        case .li, .lin: format.left = value
        case .ri, .rin: format.right = value
        case .fi: format.first = value
        case .sb: format.before = value
        case .sa: format.after = value
        case .sl: format.line = value
        case .slmult: format.lineMultiple = value != 0
        case .keepn: format.keepNext = true
        case .keep: format.keep = true
        case .pagebb: format.pageBreakBefore = true
        case .widctlpar: format.widows = true
        case .nowidctlpar: format.widows = false
        case .rtlpar: format.rightToLeft = true
        case .ltrpar: format.rightToLeft = false
        case .intbl: format.inTable = true
        case .itap:
            format.depth = min(max(value, 0), Self.maxTableDepth)
            format.inTable = value > 0 || format.inTable
        case .ls: format.list = value
        case .ilvl: format.level = min(max(value, 0), 8)
        case .outlinelevel: format.outline = min(max(value, 0), 9) + 1
        case .s: format.style = value
        case .cbpat: format.background = value
        case .tqc: tabAlignment = .center; return true
        case .tqr: tabAlignment = .right; return true
        case .tqdec: tabAlignment = .decimal; return true
        case .tldot: tabLeader = .dot; return true
        case .tlhyph: tabLeader = .hyphen; return true
        case .tlul, .tlth: tabLeader = .underscore; return true
        case .tx:
            // Word keeps at most 64 tab stops a paragraph; more would make every \tx copy a long list.
            if value > 0 && (format.tabs?.count ?? 0) < Self.maxTabStops {
                format.tabs = (format.tabs ?? []) + [try TabStop(position: Self.twips(value), alignment: tabAlignment, leader: tabLeader)]
            }
            tabAlignment = .left
            tabLeader = .none
        case .brdrt: border = (.top, Border()); return true
        case .brdrl: border = (.left, Border()); return true
        case .brdrb: border = (.bottom, Border()); return true
        case .brdrr: border = (.right, Border()); return true
        case .box: border = (.box, Border()); return true
        case .brdrs, .brdrth, .brdrsh, .brdrhair, .brdrthtnsg, .brdrtnthsg, .brdrengrave, .brdremboss, .brdrtriple:
            return setBorder { $0.style = .single }
        case .brdrdb: return setBorder { $0.style = .double }
        case .brdrdot: return setBorder { $0.style = .dotted }
        case .brdrdash, .brdrdashsm, .brdrdashd, .brdrdashdd: return setBorder { $0.style = .dashed }
        case .brdrnone, .brdrnil, .brdrtbl: return setBorder { $0.style = .none }
        case .brdrw: return setBorder { $0.width = value }
        case .brdrcf: return setBorder { $0.color = value }
        default:
            return false
        }
        state.para = format
        return true
    }

    /// The place and wrapping of a shape (`\shpinst`), in twips.
    private func shapeWord(_ key: Keyword, _ value: Int) -> Bool {
        guard state.destination == .shapeInstance, let shape = state.shape else { return false }
        switch key {
        case .shpleft: shape.left = value
        case .shptop: shape.top = value
        case .shpright: shape.right = value
        case .shpbottom: shape.bottom = value
        case .shpwr: shape.wrap = value
        case .shpfblwtxt: shape.behind = value != 0
        case .shpbxpage: shape.horizontal = .page
        case .shpbxmargin: shape.horizontal = .margin
        case .shpbxcolumn: shape.horizontal = .column
        case .shpbypage: shape.vertical = .page
        case .shpbymargin: shape.vertical = .margin
        case .shpbypara: shape.vertical = .paragraph
        default: return false
        }
        return true
    }

    private func picture(_ key: Keyword, _ value: Int) -> Bool {
        guard state.destination == .picture, let picture = state.picture else { return false }
        switch key {
        case .pngblip: (picture.kind, picture.metafile) = (.png, false)
        case .jpegblip: (picture.kind, picture.metafile) = (.jpeg, false)
        case .emfblip, .wmetafile: (picture.kind, picture.metafile) = (nil, true)
        case .macpict, .pmmetafile, .dibitmap, .wbitmap: (picture.kind, picture.metafile) = (nil, false)
        case .picwgoal: picture.width = value
        case .pichgoal: picture.height = value
        case .picscalex: picture.scaleX = value
        case .picscaley: picture.scaleY = value
        default: return false
        }
        return true
    }

    private func setBorder(_ change: (inout Border) -> Void) -> Bool {
        guard let current = border else { return true }
        var changed = current.border
        change(&changed)
        border = (current.target, changed)
        switch current.target {
        case .top: state.para.top = changed
        case .left: state.para.leftBorder = changed
        case .bottom: state.para.bottom = changed
        case .right: state.para.rightBorder = changed
        case .box:
            state.para.top = changed
            state.para.leftBorder = changed
            state.para.bottom = changed
            state.para.rightBorder = changed
        case .character: state.char.border = changed
        case .cellTop: cell.top = changed
        case .cellLeft: cell.left = changed
        case .cellBottom: cell.bottom = changed
        case .cellRight: cell.right = changed
        }
        return true
    }

    private func tableWord(_ key: Keyword, _ value: Int) -> Bool {
        switch key {
        case .trowd:
            let definition = RowDefinition()
            row = definition
            state.context.rows[state.destination == .nestTableProperties ? max(2, state.para.depth) : 1] = definition
            cell = CellDefinition()
        case .cellx:
            let definition = currentRow()
            if definition.cells.count >= Self.maxCellsPerRow { return true }
            cell.edge = value
            definition.cells.append(cell)
            cell = CellDefinition()
        case .trleft: currentRow().left = value
        case .trgaph: currentRow().gap = value
        case .trhdr: currentRow().header = true
        case .trkeep: currentRow().keep = true
        case .trrh: currentRow().height = value
        case .clvmgf: cell.verticalFirst = true
        case .clvmrg: cell.verticalContinue = true
        case .clmgf: cell.horizontalFirst = true
        case .clmrg: cell.horizontalContinue = true
        case .clcbpat: cell.background = value
        case .clvertalt: cell.alignment = .top
        case .clvertalc: cell.alignment = .center
        case .clvertalb: cell.alignment = .bottom
        case .clbrdrt: border = (.cellTop, Border()); cell.hasBorders = true
        case .clbrdrl: border = (.cellLeft, Border()); cell.hasBorders = true
        case .clbrdrb: border = (.cellBottom, Border()); cell.hasBorders = true
        case .clbrdrr: border = (.cellRight, Border()); cell.hasBorders = true
        default:
            return false
        }
        return true
    }

    private func currentRow() -> RowDefinition {
        if let row { return row }
        let definition = RowDefinition()
        state.context.rows[1] = definition
        row = definition
        return definition
    }

    private func sectionWord(_ key: Keyword, _ value: Int) -> Bool {
        switch key {
        case .sectd: section = documentSetup
        case .sbknone: section.start = .continuous
        case .sbkpage, .sbkcol: section.start = .nextPage
        case .sbkodd: section.start = .oddPage
        case .sbkeven: section.start = .evenPage
        case .pgwsxn: section.width = value
        case .pghsxn: section.height = value
        case .marglsxn: section.left = value
        case .margrsxn: section.right = value
        case .margtsxn: section.top = value
        case .margbsxn: section.bottom = value
        case .headery: section.headerDistance = value
        case .footery: section.footerDistance = value
        case .lndscpsxn: section.landscape = true
        case .pgnrestart: section.pageRestart = true
        case .pgnstarts: section.pageStart = value
        case .pgndec: section.pageFormat = nil
        case .pgnlcrm: section.pageFormat = .lowerRoman
        case .pgnucrm: section.pageFormat = .upperRoman
        case .pgnlcltr: section.pageFormat = .lowerLetter
        case .pgnucltr: section.pageFormat = .upperLetter
        case .cols: section.columns = value
        case .linemod: section.lineCountBy = value
        case .linex: section.lineDistance = value
        case .linestarts: section.lineStart = value
        case .linerestart: section.lineRestart = .newSection
        case .lineppage: section.lineRestart = .newPage
        case .linecont: section.lineRestart = .continuous
        case .titlepg: section.titlePage = true
        default:
            return false
        }
        return true
    }

    // MARK: - text

    private func text(_ text: String) throws {
        try self.text(Array(text.utf16))
    }

    private func text(_ text: [UInt16]) throws {
        // Bytes still waiting to be decoded come first (flushBytes empties the buffer before it calls back).
        try flushBytes()
        if state.ignoreText { return }

        switch state.destination {
        case .body:
            try bodyText(text)
        case .fontTable:
            guard let collected = state.text else { return }
            for unit in text {
                if unit == 0x3B {
                    addFont(collected.units)
                    collected.units.removeAll()
                } else {
                    collected.units.append(unit)
                }
            }
        case .colorTable:
            for unit in text where unit == 0x3B {
                colors.append(colorSet ? Color(r: Self.byte(red), g: Self.byte(green), b: Self.byte(blue)) : nil)
                (red, green, blue, colorSet) = (0, 0, 0, false)
            }
        case .annotation:
            if let annotation = state.annotation {
                annotation.paragraphs[annotation.paragraphs.count - 1].append(contentsOf: text)
            }
        case .picture:
            state.picture?.addHex(text.map { $0 < 0x80 ? UInt8($0) : 0x3F })
        case .styleSheet, .infoText, .propertyName, .propertyValue, .part, .levelText, .fieldInstruction, .bookmarkStart,
             .bookmarkEnd, .indexEntry, .annotationId, .annotationAuthor, .annotationReference, .annotationDate, .rangeStart,
             .rangeEnd, .shapeName, .shapeValue:
            if let collected = state.text, collected.units.count < ReaderGuard.maxTextLength {
                collected.units.append(contentsOf: text)
            }
        default:
            break
        }
    }

    private static func byte(_ value: Int) -> UInt8 { UInt8(min(max(value, 0), 255)) }

    private func bodyText(_ text: [UInt16]) throws {
        let context = state.context
        textLength += text.count
        if textLength > ReaderGuard.maxTextLength {
            throw RegletError.validation("RTF: the text is too long.")
        }

        let format = state.char
        if !context.run.isEmpty && format != context.runFormat {
            try flushRun(context)
        }
        context.runFormat = format
        context.run.append(contentsOf: text)
    }

    private func flushRun(_ context: Context) throws {
        try flushBytes()
        if context.run.isEmpty { return }

        let format = context.runFormat
        let revision = format.deleted
            ? RevisionKey(kind: 2, author: format.deletionAuthor, date: format.deletionDate)
            : format.revised ? RevisionKey(kind: 1, author: format.revisionAuthor, date: format.revisionDate) : RevisionKey(kind: 0, author: 0, date: 0)
        if context.revision?.key != revision {
            try closeRevision(context)
            if revision.kind != 0 {
                let author = revision.author >= 0 && revision.author < authors.count && !authors[revision.author].isEmpty
                    ? authors[revision.author] : "Unknown"
                let id = nextRevision
                nextRevision += 1
                context.inlines.append(try TrackedChange(
                    id: id, kind: revision.kind == 2 ? .deletion : .insertion, author: author,
                    date: revision.date != 0 ? Self.dttm(Int64(revision.date)) : nil))
                context.revision = (revision, id)
            }
        }

        let text = Self.clean(context.run)
        context.run.removeAll(keepingCapacity: true)
        if !text.isEmpty {
            context.inlines.append(try makeRun(text, format))
        }
    }

    private func closeRevision(_ context: Context) throws {
        if let open = context.revision {
            context.inlines.append(try TrackedChangeEnd(id: open.id))
            context.revision = nil
        }
    }

    /// The text without control characters (a tab and a line break stay) and with lone surrogates replaced.
    private static func clean(_ text: [UInt16]) -> String {
        var output: [UInt16] = []
        output.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            let unit = text[i]
            if UTF16.isLeadSurrogate(unit) && i + 1 < text.count && UTF16.isTrailSurrogate(text[i + 1]) {
                output.append(unit)
                output.append(text[i + 1])
                i += 1
            } else if UTF16.isLeadSurrogate(unit) || UTF16.isTrailSurrogate(unit) {
                output.append(0xFFFD)
            } else if unit >= 0x20 || unit == 0x09 || unit == 0x0A {
                output.append(unit)
            }
            i += 1
        }
        return string(output)
    }

    private func makeRun(_ text: String, _ format: CharFormat, relative: Bool = true) throws -> TextRun {
        let font = format.font < 0 ? defaultFont : format.font
        let family = fonts[font]?.name
        let defaultFamily = fonts[defaultFont]?.name
        let size = format.size == 0 ? defaultSize : format.size
        let color = colorAt(format.color)
        let underlined = format.underline != .none

        // In a paragraph of a named style, the run carries only what differs from the style's own run formatting, and
        // that even where it is the default (not bold in a bold heading), so the text is not given the style's.
        if relative && state.destination != .styleSheet, let basis = styleFormatOf(state.para.style)?.char {
            let basisFont = basis.font < 0 ? defaultFont : basis.font
            let basisSize = basis.size == 0 ? defaultSize : basis.size
            return try TextRun(
                text: text,
                bold: format.bold == basis.bold ? nil : format.bold,
                italic: format.italic == basis.italic ? nil : format.italic,
                underlineStyle: format.underline == basis.underline ? nil : format.underline,
                underlineColor: underlined ? colorAt(format.underlineColor) : nil,
                strikethrough: format.strike == basis.strike ? nil : format.strike,
                baseline: format.baseline == basis.baseline ? nil : format.baseline,
                allCaps: format.caps == basis.caps ? nil : format.caps,
                smallCaps: format.smallCaps == basis.smallCaps ? nil : format.smallCaps,
                effects: format.effects == basis.effects ? nil : format.effects,
                // shortcut: the model has no "no background" or "no highlight", so a run without the style's keeps it.
                background: format.background == basis.background ? nil : colorAt(format.background),
                highlight: format.highlight == basis.highlight ? nil : colorAt(format.highlight),
                kerning: format.kerning == basis.kerning ? nil : Length.unchecked(Double(max(0, format.kerning)) / 2),
                characterSpacing: format.spacing == basis.spacing ? nil : Self.twips(format.spacing),
                horizontalScaling: format.scale == basis.scale ? nil : format.scale != 0 ? Double(format.scale) : 100,
                position: format.position == basis.position ? nil : Length.unchecked(Double(format.position) / 2),
                fontFamily: font == basisFont ? nil : family,
                fontSize: size == basisSize ? nil : Length.unchecked(Double(size) / 2),
                hidden: format.hidden == basis.hidden ? nil : format.hidden,
                border: format.border == basis.border ? nil : format.border.flatMap { $0.style != .none ? borderOf($0) : nil } ?? ParagraphBorder.none,
                color: format.color == basis.color ? nil : color ?? .black)
        }

        return try TextRun(
            text: text,
            bold: format.bold ? true : nil,
            italic: format.italic ? true : nil,
            underlineStyle: underlined ? format.underline : nil,
            underlineColor: underlined ? colorAt(format.underlineColor) : nil,
            strikethrough: format.strike != .none ? format.strike : nil,
            baseline: format.baseline != .normal ? format.baseline : nil,
            allCaps: format.caps ? true : nil,
            smallCaps: format.smallCaps ? true : nil,
            effects: format.effects.isEmpty ? nil : format.effects,
            background: colorAt(format.background),
            highlight: colorAt(format.highlight),
            kerning: format.kerning > 0 ? Length.unchecked(Double(format.kerning) / 2) : nil,
            characterSpacing: format.spacing != 0 ? Self.twips(format.spacing) : nil,
            horizontalScaling: format.scale != 0 ? Double(format.scale) : nil,
            position: format.position != 0 ? Length.unchecked(Double(format.position) / 2) : nil,
            fontFamily: family.map { !$0.isEmpty && $0 != defaultFamily } ?? false ? family : nil,
            fontSize: size != defaultSize ? Length.unchecked(Double(size) / 2) : nil,
            hidden: format.hidden ? true : nil,
            border: format.border.flatMap { $0.style != .none ? borderOf($0) : nil },
            color: color.flatMap { $0 != .black ? $0 : nil })
    }

    private func colorAt(_ index: Int) -> Color? {
        index > 0 && index < colors.count ? colors[index] : nil
    }

    private static func flag(_ effects: TextEffects, _ flag: TextEffects, _ on: Bool) -> TextEffects {
        on ? effects.union(flag) : effects.subtracting(flag)
    }

    private func inline(_ inline: Inline) throws {
        let context = state.context
        try flushRun(context)
        context.inlines.append(inline)
    }

    private func addFont(_ text: [UInt16]) {
        let name = Self.trim(Self.string(Self.firstPart(text, 0x3B)))
        if !name.isEmpty {
            fonts[fontId] = (name, fontCodePage)
        }
        fontCodePage = 0
    }

    // MARK: - paragraphs

    private func endParagraph(_ depth: Int? = nil) throws {
        try endParagraphCore(depth)
        if let contents = openContents, contents.context === state.context {
            openContents = nil
            try groupContents(contents.context, contents.paragraphs, contents.instruction)
        }
    }

    /// The last paragraphs, a TOC field's result, become a table of contents with them as its entries.
    private func groupContents(_ context: Context, _ paragraphs: Int, _ instruction: String) throws {
        let grouped = try context.tables.isEmpty && context.blocks.tryGroupParagraphs(paragraphs) { entries in
            let kept = entries.filter { !$0.inlines.isEmpty }
            return try TableOfContents(maxLevel: Self.tocLevels(instruction), entries: kept.isEmpty ? nil : kept)
        }
        if !grouped {
            warn("RTF: a table of contents is read as the text of its entries.")
        }
    }

    private func endParagraphCore(_ depth: Int? = nil) throws {
        let context = state.context
        try flushRun(context)
        try closeRevision(context)
        let inlines = context.inlines
        context.inlines = []
        context.paragraphs += 1
        try countBlock()

        let format = state.para
        let level = depth ?? (format.inTable ? min(max(format.depth == 0 ? 1 : format.depth, 1), Self.maxTableDepth) : 0)
        let target = try align(context, level)
        let style = try namedStyle(format)
        if format.list > 0, let definition = definition(format.list) {
            let index = min(max(format.level, 0), NumberingDefinition.maxLevels - 1)
            target.addListItem(definition, format.level, ListItem(Paragraph(
                inlines: inlines, style: Self.itemStyle(style, format, definition.levels[index], index))))
            context.listIndent = (format.left, level)
            return
        }

        if format.list == 0 && oldList.active && !oldList.continues {
            target.addListItem(try oldListDefinition(), oldList.level, ListItem(Paragraph(inlines: inlines, style: Self.itemStyle(style))))
            context.listIndent = (format.left, level)
            return
        }

        if !inlines.isEmpty, let heading = headingOf(format), let headingLevel = HeadingLevel(rawValue: heading) {
            // The paragraph keeps the style it names, as the DOCX reader does: its runs state only what differs from that
            // style, so a custom heading style (an outline level on "Chapter Title") keeps its formatting.
            try target.add(Heading(headingLevel, inlines: inlines, style: style))
            context.listIndent = nil
            return
        }

        if let contents = try Self.tableOfContentsOf(inlines) {
            try target.add(contents)
            context.listIndent = nil
            return
        }

        // A further paragraph of a list item lines up with the item's text, without a number of its own.
        if target.inList && ((oldList.active && oldList.continues) || context.listIndent.map({ $0 == (format.left, level) }) == true)
            && format.left != 0 {
            target.addToLastItem(Paragraph(inlines: inlines, style: Self.itemStyle(style)))
            return
        }

        context.listIndent = nil
        try target.add(Paragraph(inlines: inlines, style: style))
    }

    private static func itemStyle(_ style: ParagraphStyle) -> ParagraphStyle {
        style.copy {
            $0.leftIndent = nil
            $0.firstLineIndent = nil
        }
    }

    /// A numbered paragraph's style: its indent (RTF states the whole of it on the paragraph, \li and \fi) as the model
    /// keeps it, the left indent as what it adds to the level's and the first-line indent where it differs from the
    /// level's (`ListIndents`).
    private static func itemStyle(_ style: ParagraphStyle, _ format: ParaFormat, _ level: NumberingLevel, _ index: Int) -> ParagraphStyle {
        let added = Double(format.left) / 20 - ListIndents.left(level, index)
        let first = Double(format.first) / 20
        return style.copy {
            $0.leftIndent = abs(added) < 0.01 ? nil : .unchecked(added)
            $0.firstLineIndent = abs(first - ListIndents.firstLine(level)) < 0.01 ? nil : .unchecked(first)
        }
    }

    /// The style id a paragraph style of the style sheet takes in the model, as Word gives one: "heading 1" to "heading 6"
    /// are the heading styles; any other name keeps its letters and digits ("Body Text 2" is BodyText2). Nil for Normal
    /// (\s0, or a style named so), for a number the style sheet does not have, and for a name with no letter or digit.
    private func styleIdOf(_ number: Int) -> String? {
        guard number != 0, let entry = styles[number] else { return nil }
        if let level = Self.headingNumber(entry.name), let heading = HeadingLevel(rawValue: level) {
            return Heading.styleName(for: heading)
        }
        // As .NET's char.IsLetterOrDigit on UTF-16 units: letters and decimal digits of the Basic Multilingual Plane.
        var id = String.UnicodeScalarView()
        for scalar in entry.name.unicodeScalars where scalar.value <= 0xFFFF {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber:
                id.append(scalar)
            default:
                break
            }
        }
        let result = String(id)
        return result.isEmpty || result == "Normal" ? nil : result
    }

    /// The level of a style named "heading N" (any case, N an unsigned number from 1 to 6), else nil.
    private static func headingNumber(_ styleName: String) -> Int? {
        let name = Array(styleName.utf16)
        let prefix = Array("heading ".utf16)
        guard name.count >= prefix.count,
              zip(name, prefix).allSatisfy({ (unit: UInt16, expected: UInt16) -> Bool in
                  // Explicit types: Swift 6.0 cannot type-check the closure in reasonable time otherwise.
                  let lower: UInt16 = unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit
                  return lower == expected
              }) else { return nil }
        // As .NET's int.TryParse with NumberStyles.None: ASCII digits only, within Int32.
        let digits = name[prefix.count...]
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let number = Int32(string(digits)),
              number >= 1 && number <= 6 else { return nil }
        return Int(number)
    }

    /// The formatting of the paragraph style `number` names, when it is one the model names (see styleIdOf).
    private func styleFormatOf(_ number: Int) -> (para: ParaFormat, char: CharFormat)? {
        styleIdOf(number) != nil ? styleFormats[number] : nil
    }

    /// A paragraph's style: the paragraph style of the style sheet it names, and as its own formatting only what differs
    /// from that style. A value that differs is written even where it is the default (left alignment, no indent), so it
    /// is not taken from the style.
    private func namedStyle(_ format: ParaFormat) throws -> ParagraphStyle {
        let style = try self.style(format)
        guard let basis = styleFormatOf(format.style)?.para else { return style }
        let lineSpacing = format.line == basis.line && format.lineMultiple == basis.lineMultiple
            ? nil : try style.lineSpacing ?? .multiple(1)
        return style.copy {
            $0.styleName = styleIdOf(format.style)
            $0.alignment = format.alignment == basis.alignment ? nil : format.alignment
            $0.leftIndent = format.left == basis.left ? nil : Self.twips(format.left)
            $0.rightIndent = format.right == basis.right ? nil : Self.twips(format.right)
            $0.firstLineIndent = format.first == basis.first ? nil : Self.twips(format.first)
            $0.spaceBefore = format.before == basis.before ? nil : Self.twips(max(0, format.before))
            $0.spaceAfter = format.after == basis.after ? nil : Self.twips(max(0, format.after))
            $0.lineSpacing = lineSpacing
            $0.keepWithNext = format.keepNext == basis.keepNext ? nil : format.keepNext
            $0.keepTogether = format.keep == basis.keep ? nil : format.keep
            $0.pageBreakBefore = format.pageBreakBefore == basis.pageBreakBefore ? nil : format.pageBreakBefore
            $0.widowControl = format.widows == basis.widows ? nil : format.widows != false
            $0.tabStops = Self.sameTabs(format.tabs, basis.tabs) ? nil : format.tabs ?? []
            $0.borders = format.top == basis.top && format.leftBorder == basis.leftBorder && format.bottom == basis.bottom
                && format.rightBorder == basis.rightBorder ? nil : style.borders ?? ParagraphBorders.none
            // shortcut: the model has no "no background", so a paragraph without the style's background keeps it.
            $0.background = format.background == basis.background ? nil : colorAt(format.background)
            $0.rightToLeft = format.rightToLeft == basis.rightToLeft ? nil : format.rightToLeft
        }
    }

    private static func sameTabs(_ a: [TabStop]?, _ b: [TabStop]?) -> Bool {
        (a ?? []).isEmpty ? (b ?? []).isEmpty : a == b
    }

    /// The paragraph styles of the style sheet the model names, each with its whole formatting (Normal stays the default).
    private func styleSheetStyles() throws -> [ParagraphStyle] {
        var result: [ParagraphStyle] = []
        var ids = Set<String>()
        for number in styles.keys.sorted() {
            guard let id = styleIdOf(number), ids.insert(id).inserted, let formats = styleFormats[number] else { continue }
            let run = try makeRun("", formats.char, relative: false)
            var para = formats.para
            para.style = 0
            result.append(try style(para).copy {
                $0.styleName = id
                $0.bold = run.bold
                $0.italic = run.italic
                $0.underlineStyle = run.underlineStyle
                $0.strikethrough = run.strikethrough
                $0.allCaps = run.allCaps
                $0.smallCaps = run.smallCaps
                $0.hidden = run.hidden
                $0.textColor = run.color
                $0.fontFamily = run.fontFamily
                $0.fontSize = run.fontSize
                $0.characterSpacing = run.characterSpacing
            })
        }
        return result
    }

    private func headingOf(_ format: ParaFormat) -> Int? {
        var outline = format.outline
        if outline == 0, let style = styles[format.style] {
            outline = style.outline
            let name = Array(style.name.utf16)
            let prefix = Array("heading ".utf16)
            if outline == 0, name.count >= prefix.count,
               zip(name, prefix).allSatisfy({ (unit: UInt16, expected: UInt16) -> Bool in
                   // Explicit types: Swift 6.0 cannot type-check the closure in reasonable time otherwise.
                   let lower: UInt16 = unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit
                   return lower == expected
               }) {
                // As .NET's int.TryParse with NumberStyles.None: ASCII digits only, within Int32.
                let digits = name[prefix.count...]
                if !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let number = Int32(Self.string(digits)) {
                    outline = Int(number)
                }
            }
        }
        return outline >= 1 && outline <= 6 ? outline : nil
    }

    private func style(_ format: ParaFormat) throws -> ParagraphStyle {
        func points(_ twips: Int) -> Length? { twips != 0 ? Self.twips(twips) : nil }
        var borders: ParagraphBorders?
        if [format.top, format.leftBorder, format.bottom, format.rightBorder].contains(where: { $0.map { $0.style != .none } ?? false }) {
            borders = ParagraphBorders(
                top: format.top.flatMap { borderOf($0) },
                right: format.rightBorder.flatMap { borderOf($0) },
                bottom: format.bottom.flatMap { borderOf($0) },
                left: format.leftBorder.flatMap { borderOf($0) })
        }

        let lineSpacing: LineSpacing?
        if format.line == 0 {
            lineSpacing = nil
        } else if format.line > 0 && format.lineMultiple {
            lineSpacing = try .multiple(Double(format.line) / 240)
        } else if format.line > 0 {
            lineSpacing = try .atLeast(Self.twips(format.line))
        } else {
            lineSpacing = try .exactly(Self.twips(-format.line))
        }

        return try ParagraphStyle(
            alignment: format.alignment == .left ? nil : format.alignment,
            spaceBefore: points(max(0, format.before)),
            spaceAfter: Self.twips(max(0, format.after)),
            leftIndent: points(format.left),
            rightIndent: points(format.right),
            firstLineIndent: points(format.first),
            lineSpacing: lineSpacing,
            borders: borders,
            background: colorAt(format.background),
            keepWithNext: format.keepNext ? true : nil,
            keepTogether: format.keep ? true : nil,
            pageBreakBefore: format.pageBreakBefore ? true : nil,
            widowControl: format.widows == false ? false : nil,
            tabStops: format.tabs,
            rightToLeft: format.rightToLeft ? true : nil)
    }

    private func borderOf(_ border: Border) -> ParagraphBorder? {
        border.style == .none
            ? nil
            : try? ParagraphBorder(style: border.style, width: Length.unchecked(Double(max(border.width, 1)) / 20), color: colorAt(border.color) ?? .black)
    }

    private static func tableOfContentsOf(_ inlines: [Inline]) throws -> TableOfContents? {
        let content = inlines.filter { inline in
            if let run = inline as? TextRun, run.text.isEmpty { return false }
            return !(inline is Bookmark) && !(inline is BookmarkEnd)
        }
        guard content.count == 1, let field = content[0] as? Field,
              field.instruction.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("TOC") else {
            return nil
        }

        return try TableOfContents(maxLevel: tocLevels(field.instruction))
    }

    /// The deepest level of a TOC field code's `\o "1-3"` switch (1–6), or 3.
    private static func tocLevels(_ instruction: String) -> Int {
        let words = fieldWords(instruction)
        if let index = words.firstIndex(of: "\\o"), index + 1 < words.count {
            let parts = words[index + 1].split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 2, !parts[1].isEmpty, parts[1].utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let parsed = Int32(parts[1]) {
                return min(max(Int(parsed), 1), 6)
            }
        }
        return 3
    }

    private func breakBlock(_ block: Block) throws {
        guard state.destination == .body, state.context.kind == .body, !state.para.inTable else { return }

        let context = state.context
        try flushRun(context)
        if !context.inlines.isEmpty {
            // The text before the break is a paragraph of its own; the rest keeps its formatting.
            try endParagraph()
        }

        try countBlock()
        try align(context, 0).add(block)
        context.listIndent = nil
    }

    private func countBlock() throws {
        blockCount += 1
        if blockCount > ResourceLimits.default.maxBlocks {
            throw RegletError.validation("RTF: the document has too many paragraphs.")
        }
    }

    private func countCells(_ count: Int) throws {
        cellCount += count
        if cellCount > ResourceLimits.default.maxTableCells {
            throw RegletError.validation("RTF: the tables have too many cells.")
        }
    }

    // MARK: - lists

    private func definition(_ number: Int) -> NumberingDefinition? {
        let id = overrides[number] ?? number
        guard let entry = lists[id] else {
            warn("RTF: a list paragraph refers to a list that is not defined; it is read as a paragraph.")
            return nil
        }

        let name = "list" + (id < 0 ? "m" + String(-id) : String(id))
        if let definition = definitions[name] { return definition }

        var levels = entry.levels.prefix(NumberingDefinition.maxLevels).enumerated().compactMap { index, level -> NumberingLevel? in
            let bullet = level.format == 23 || level.format == 255 || !level.text.contains { $0 < 0x09 }
            let text = Self.levelText(level.text)
            let format: ListNumberFormat
            switch level.format {
            case 1: format = .upperRoman
            case 2: format = .lowerRoman
            case 3: format = .upperLetter
            case 4: format = .lowerLetter
            case 22: format = .decimalZero
            default: format = .decimal
            }
            let suffix: ListSuffix
            if level.old {
                suffix = level.oldIndent > 0 ? .tab : level.oldSpace > 0 ? .space : .nothing
            } else {
                switch level.follow {
                case 1: suffix = .space
                case 2: suffix = .nothing
                default: suffix = .tab
                }
            }
            // \leveltext: the marker's text, its numbers as \'00 to \'08 (the model's %1 to %9); a bullet in its font.
            let label = bullet
                ? ListNumbers.bulletOrNull(text, fonts[level.font < 0 ? defaultFont : level.font]?.name, index)
                : ListNumbers.patternOrNull(text, index)
            return try? NumberingLevel(
                kind: bullet ? .bullet : .number, format: format, start: max(1, level.start),
                numberColor: colorAt(level.color), numberBold: level.bold, suffix: suffix,
                label: label, legalNumbering: !bullet && level.legal,
                leftIndent: level.left.map { Self.twips($0) }, firstLineIndent: level.first.map { Self.twips($0) })
        }
        if levels.isEmpty, let bullet = try? NumberingLevel(kind: .bullet) {
            levels.append(bullet)
        }
        guard let definition = try? NumberingDefinition(name: name, levels: levels) else { return nil }
        remember(definition)
        return definition
    }

    /// The marker text of a \leveltext as the model writes it: the first character is the length, then the text in
    /// which the characters 0 to 8 stand for the numbers of levels 1 to 9 (%1 to %9); the closing ; is not part of it.
    private static func levelText(_ text: [UInt16]) -> String {
        if text.count < 2 { return "" }
        let length = min(Int(text[0]), text.count - 1)
        var pattern: [UInt16] = []
        pattern.reserveCapacity(length + 4)
        for unit in text[1..<(1 + length)] {
            if unit < 0x09 {
                pattern.append(0x25)
                pattern.append(0x31 + unit)
            } else {
                pattern.append(unit)
            }
        }
        return string(pattern)
    }

    private func remember(_ definition: NumberingDefinition) {
        if definitions.updateValue(definition, forKey: definition.name) == nil {
            definitionOrder.append(definition.name)
        }
    }

    private func oldListDefinition() throws -> NumberingDefinition {
        let format: String
        switch oldList.format {
        case .decimal: format = "decimal"
        case .lowerRoman: format = "lowerroman"
        case .upperRoman: format = "upperroman"
        case .lowerLetter: format = "lowerletter"
        case .upperLetter: format = "upperletter"
        case .decimalZero: format = "decimalzero"
        @unknown default: format = "decimal"
        }
        let name = oldList.bullet ? "pnbullet" : "pn" + format + String(oldList.start)
        if let definition = definitions[name] { return definition }
        let level = oldList.bullet
            ? try NumberingLevel(kind: .bullet)
            : try NumberingLevel(kind: .number, format: oldList.format, start: max(1, oldList.start))
        let definition = try NumberingDefinition(name: name, levels: [level])
        remember(definition)
        return definition
    }

    // MARK: - tables

    /// Opens or closes tables until the context is at the depth; returns where a block at that depth goes.
    private func align(_ context: Context, _ depth: Int) throws -> BlockCollector {
        while context.tables.count > depth {
            try closeTable(context)
        }
        while context.tables.count < depth {
            try countCells(1)
            context.tables.append(TableBuilder())
        }
        return depth == 0 ? context.blocks : context.tables[depth - 1].cell
    }

    private func closeTable(_ context: Context) throws {
        guard let builder = context.tables.popLast() else { return }
        if let table = try buildTable(builder) {
            try (context.tables.last?.cell ?? context.blocks).add(table)
        }
    }

    private func endCell(nested: Bool) throws {
        guard state.destination == .body else { return }

        let context = state.context
        try flushRun(context)
        let depth = nested ? min(max(max(2, state.para.depth), 2), Self.maxTableDepth) : 1
        if !context.inlines.isEmpty || context.tables.count < depth || context.tables[depth - 1].cell.isEmpty {
            try endParagraph(depth)
        } else {
            _ = try align(context, depth)
        }

        context.tables[depth - 1].endCell()
        try countCells(1)
    }

    private func endRow(nested: Bool) throws {
        guard state.destination == .body || state.destination == .nestTableProperties else { return }

        let context = state.context
        try flushRun(context)
        let depth = nested ? min(max(max(2, state.para.depth), 2), Self.maxTableDepth) : 1
        if !context.inlines.isEmpty {
            try endCell(nested: nested)
        }

        if context.tables.count < depth { return }

        _ = try align(context, depth)
        context.tables[depth - 1].endRow(context.rows[depth])
    }

    private struct BorderSpec: Hashable {
        var top: Border?
        var left: Border?
        var bottom: Border?
        var right: Border?
    }

    private func buildTable(_ builder: TableBuilder) throws -> TableBlock? {
        builder.endRow(builder.rows.last?.definition)
        if builder.rows.isEmpty { return nil }

        // The grid: every cell edge of every row.
        var rows: [(cells: [[Block]], definition: RowDefinition?, left: Int, edges: [Int])] = []
        var grid: Set<Int> = []
        for (cells, definition) in builder.rows {
            let gap = definition?.gap ?? 0
            let left = definition.map { $0.left == -gap ? 0 : $0.left } ?? 0
            var edges: [Int] = []
            var previous = left
            let count = max(cells.count, definition?.cells.count ?? 0)
            // The cells \cellx defines beyond the row's own are made empty: they count too.
            try countCells(count - cells.count)
            for i in 0..<count {
                let edge: Int
                if let definition, i < definition.cells.count {
                    edge = definition.cells[i].edge - (definition.left == -gap ? definition.left : 0)
                } else {
                    edge = previous + 1440
                }
                previous = max(edge, previous + 1)
                edges.append(previous)
            }
            grid.insert(left)
            grid.formUnion(edges)
            rows.append((cells, definition, left, edges))
        }

        let columns = grid.sorted()
        var index: [Int: Int] = [:]
        for (i, column) in columns.enumerated() { index[column] = i }

        var built: [[CellBuilder]] = []
        var open: [Int: CellBuilder] = [:]
        var cellDefinitions: [CellDefinition?] = []
        for (cells, definition, left, edges) in rows {
            var row: [CellBuilder] = []
            var column = index[left] ?? 0
            for i in 0..<edges.count {
                let cell = definition.flatMap { i < $0.cells.count ? $0.cells[i] : nil }
                let right = index[edges[i]] ?? column
                let span = max(1, right - column)
                let blocks = i < cells.count ? cells[i] : []
                if cell?.horizontalContinue == true, let last = row.last {
                    last.columnSpan += span
                } else if cell?.verticalContinue == true, let above = open[column] {
                    above.rowSpan += 1
                } else {
                    let builderCell = CellBuilder(blocks, span, cell)
                    row.append(builderCell)
                    cellDefinitions.append(cell)
                    if cell?.verticalFirst == true {
                        open[column] = builderCell
                    } else {
                        open.removeValue(forKey: column)
                    }
                }
                column = right
            }
            built.append(row)
        }

        // One border for the table when every cell has the same (or none), else each cell its own.
        let specs = Set(cellDefinitions.map { cell in
            cell.map { $0.hasBorders ? BorderSpec(top: $0.top, left: $0.left, bottom: $0.bottom, right: $0.right) : BorderSpec() } ?? BorderSpec()
        })
        let only = specs.count == 1 ? specs.first : nil
        let uniform = only.map { $0.top == $0.left && $0.top == $0.bottom && $0.top == $0.right } ?? false
        let tableBorder = uniform ? borderOf(only?.top ?? Border()) ?? ParagraphBorder.none : ParagraphBorder.none

        var tableRows: [TableRow] = []
        for (i, cells) in built.enumerated() {
            let definition = rows[i].definition
            let height = definition?.height ?? 0
            tableRows.append(try TableRow(
                cells: cells.map { try $0.build(self, uniform) },
                isHeader: definition?.header ?? false,
                height: height != 0 ? Self.twips(abs(height)) : nil,
                heightRule: height < 0 ? .exactly : height > 0 ? .atLeast : .auto,
                keepTogether: definition?.keep ?? false))
        }

        let widths = zip(columns, columns.dropFirst()).map { Self.twips($1 - $0) }
        let probe = try TableBlock(rows: tableRows)
        let indent = columns[0]
        return try TableBlock(
            rows: tableRows,
            columnWidths: !widths.isEmpty && TableLayout.logicalColumns(probe) == widths.count ? widths : nil,
            border: tableBorder,
            leftIndent: indent != 0 ? Self.twips(indent) : nil)
    }

    // MARK: - fields

    private func finishField(_ field: FieldBuilder) throws {
        let context = field.context
        try flushRun(context)
        let instruction = Self.trim(Self.string(field.instruction.units))
        if context.paragraphs != field.paragraphs || field.start > context.inlines.count {
            // A result over several paragraphs: a table of contents holds them as its entries (as Word writes one, the
            // field closes in the last entry, which its paragraph mark ends); any other field stays as its text.
            if instruction.uppercased().hasPrefix("TOC") {
                let ended = context.paragraphs - field.paragraphs
                if context.kind != .body || !context.tables.isEmpty {
                    warn("RTF: a table of contents is read as the text of its entries.")
                } else if !context.inlines.isEmpty {
                    openContents = (context, ended + 1, instruction)
                } else {
                    try groupContents(context, ended, instruction)
                }
            }
            return
        }

        let result = Array(context.inlines[field.start...])
        context.inlines.removeSubrange(field.start...)
        let (inlines, isResult) = fieldInlines(instruction, result)
        context.inlines.append(contentsOf: inlines)
        if !isResult && !(inlines.count == 1 && inlines[0] is Hyperlink) {
            // A tracked change that starts or ends in the result still starts or ends here.
            context.inlines.append(contentsOf: result.filter { $0 is TrackedChange || $0 is TrackedChangeEnd })
        }
    }

    /// The inlines of a field, and whether they are the result itself (.NET compares the list it returns).
    private func fieldInlines(_ instruction: String, _ result: [Inline]) -> ([Inline], Bool) {
        let words = Self.fieldWords(instruction)
        guard let first = words.first else { return (result, true) }

        let text = result.compactMap { ($0 as? TextRun)?.text }.joined()
        do {
            switch first.uppercased() {
            case "HYPERLINK":
                var url: String?
                var anchor: String?
                var i = 1
                while i < words.count {
                    if words[i] == "\\l" && i + 1 < words.count {
                        i += 1
                        anchor = words[i]
                    } else if (words[i] == "\\o" || words[i] == "\\t") && i + 1 < words.count {
                        i += 1
                    } else if !words[i].hasPrefix("\\") {
                        url = url ?? words[i]
                    }
                    i += 1
                }

                let target = anchor.map { (url ?? "") + "#" + $0 } ?? url
                guard let target, !target.isEmpty, ReaderGuard.isAllowedLinkTarget(target) else {
                    if let target, !target.isEmpty {
                        warn("RTF: a link with a disallowed target is read as its text.")
                    }
                    return (result, true)
                }
                return ([try Hyperlink(target: target, inlines: result)], false)
            case "PAGE":
                return ([PageNumberField()], false)
            case "NUMPAGES":
                return ([PageCountField()], false)
            case "DATE" where words.count == 1, "CREATEDATE" where words.count == 1, "SAVEDATE" where words.count == 1:
                // As the DOCX reader: the date of the reading; a picture switch keeps the field with its result.
                return ([DateField()], false)
            case "PAGEREF" where words.count > 1:
                return ([try PageRefField(bookmarkName: words[1], result: text.isEmpty ? nil : text)], false)
            case "DOCPROPERTY" where words.count > 1:
                return ([try DocPropertyField(name: words[1])], false)
            case "DOCVARIABLE" where words.count > 1:
                return ([try DocVariableField(name: words[1])], false)
            case "XE" where words.count > 1:
                let units = Array(words[1].utf16)
                let colon = units.firstIndex(of: 0x3A)
                return ([try IndexEntry(
                    text: Self.string(units[..<(colon ?? units.count)]),
                    subText: colon.map { Self.string(units[($0 + 1)...]) })], false)
            default:
                // A picture in the result (INCLUDEPICTURE) is what the field shows: it stays.
                return result.contains { $0 is InlineImage } ? (result, true) : ([try Field(instruction: instruction, result: text)], false)
            }
        } catch {
            return (result, true)
        }
    }

    /// The words of a field instruction: quoted arguments without their quotes, switches as written.
    static func fieldWords(_ instruction: String) -> [String] {
        let units = Array(instruction.utf16)
        var words: [String] = []
        var i = 0
        while i < units.count {
            if isWhiteSpace(units[i]) {
                i += 1
                continue
            }

            var word: [UInt16] = []
            if units[i] == 0x22 {
                i += 1
                while i < units.count && units[i] != 0x22 {
                    if units[i] == 0x5C && i + 1 < units.count && (units[i + 1] == 0x22 || units[i + 1] == 0x5C) {
                        i += 1
                    }
                    word.append(units[i])
                    i += 1
                }
                i += 1
            } else {
                while i < units.count && !isWhiteSpace(units[i]) {
                    word.append(units[i])
                    i += 1
                }
            }
            words.append(string(word))
        }
        return words
    }

    /// As .NET's `char.IsWhiteSpace` for one UTF-16 unit.
    private static func isWhiteSpace(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace
    }

    // MARK: - bookmarks, pictures, notes, bands, comments

    private func addBookmark(_ name: String, end: Bool) throws {
        guard !name.isEmpty, state.destination == .body else { return }

        let context = state.context
        try flushRun(context)
        if end, let start = context.inlines.last as? Bookmark, start.name == name {
            // Start and end together: a point.
            return
        }

        do {
            context.inlines.append(end ? try BookmarkEnd(name: name) : try Bookmark(name: name))
        } catch {
            warn("RTF: a bookmark with an invalid name is left out.")
        }
    }

    private func addPicture(_ picture: PictureBuilder) throws {
        guard picture.kind == .png || picture.kind == .jpeg || picture.metafile,
              state.destination == .body || state.destination == .shapeInstance else {
            warn("RTF: a picture other than PNG, JPEG, EMF or WMF (a bitmap, PICT) is left out.")
            return
        }

        var data = picture.data
        mediaBytes += data.count
        if mediaBytes > ReaderGuard.maxMediaBytesPerDocument || data.count > ResourceLimits.default.maxImageBytes {
            throw RegletError.validation("RTF: the pictures are too large.")
        }

        var kind = picture.kind ?? .png
        if picture.metafile {
            // ADR-0053 phase 6: an EMF or WMF becomes SVG, sized as the picture says.
            guard ImageConversion.isMetafile(data) else {
                warn("RTF: a damaged picture is left out.")
                return
            }
            guard let svg = ImageConversion.forReading(data, declared: .png, format: "RTF", name: "picture", media: media, warn: { warn($0) }),
                  svg.type == .svg else { return }
            (data, kind) = (svg.data, .svg)
        }

        func size(_ goal: Int, _ scale: Int) -> Length? {
            goal > 0 ? Length.unchecked(Double(goal) * Double(scale > 0 ? scale : 100) / 100 / 20) : nil
        }
        let image: InlineImage
        do {
            if kind != .svg { _ = try ImageMetadataReader.read(data: data, mediaType: kind) }
            image = try InlineImage(data, mediaType: kind, width: size(picture.width, picture.scaleX), height: size(picture.height, picture.scaleY))
        } catch {
            warn("RTF: a damaged picture is left out.")
            return
        }
        try inline(image)
    }

    private func openContext(_ kind: ContextKind, _ band: String?) throws {
        if state.destination != .body || state.context.kind != .body {
            // A note in a note or a header in a note is not something Word writes.
            if state.context.kind != .body {
                warn("RTF: a footnote or header inside a footnote or header is left out.")
            }
            state.destination = .skip
            return
        }

        try flushRun(state.context)
        let context = Context(kind)
        row = nil
        state.context = context
        state.openedContext = context
        state.opened = true
        state.key = band
        state.para = ParaFormat()
    }

    /// The text of a text box (`\shptxt`): a context of its own, like a note.
    private func openTextBox() throws {
        try flushRun(state.context)
        let context = Context(.textBox)
        row = nil
        state.context = context
        state.openedContext = context
        state.opened = true
        state.destination = .body
        state.para = ParaFormat()
    }

    /// A text box becomes a floating `DrawingShape` before the paragraph it is anchored in, as in DOCX; a shape without text
    /// (a picture, a line) stays as before.
    private func finishShape(_ shape: ShapeBuilder) throws {
        guard let content = shape.content else {
            warn("RTF: a floating picture is read in line; shapes and text boxes are left out.")
            return
        }
        let width = Double(shape.right - shape.left) / 20
        let height = Double(shape.bottom - shape.top) / 20
        let (blocks, simplified) = try TextBoxContent.flatten(content)
        if simplified {
            warn("RTF: a box or picture inside a text box gives its blocks when read; other content in it is not mapped.")
        }
        guard width > 0, height > 0 else {
            warn("RTF: a text box without a size is left out.")
            return
        }
        func number(_ name: String) -> Int? { shape.properties[name].flatMap { Int($0) } }
        // Colours are 0x00BBGGRR; a shape is filled white and outlined black unless fFilled or fLine say 0 (Word's defaults).
        func bgr(_ value: Int) -> Color {
            Color(r: UInt8(value & 0xFF), g: UInt8((value >> 8) & 0xFF), b: UInt8((value >> 16) & 0xFF))
        }
        let wrap: ImageWrap
        switch shape.wrap {
        case 1: wrap = .topAndBottom
        case 3: wrap = shape.behind ? .behind : .inFront
        case 4, 5: wrap = .through
        default: wrap = .square
        }
        let format = state.para
        let level = format.inTable ? min(max(format.depth == 0 ? 1 : format.depth, 1), Self.maxTableDepth) : 0
        let lineWidth = number("lineWidth").flatMap { $0 > 0 ? Double($0) / 12700 : nil } ?? 0.75
        // The text insets in EMU; a missing one is Word's default (0.1 in left and right, 0.05 in top and bottom).
        func inset(_ name: String, _ fallback: Int) throws -> Length {
            try Length(points: Double(number(name).flatMap { (0...51_206_400).contains($0) ? $0 : nil } ?? fallback) / 12700)
        }
        let insets = try PageMargins(top: inset("dyTextTop", 45720), right: inset("dxTextRight", 91440),
                                     bottom: inset("dyTextBottom", 45720), left: inset("dxTextLeft", 91440))
        try align(state.context, level).add(try DrawingShape(
            .textBox, width: try Length(points: width), height: try Length(points: height),
            content: blocks.isEmpty ? [Paragraph(inlines: [])] : blocks,
            fill: number("fFilled") == 0 ? nil : bgr(number("fillColor") ?? 0xFFFFFF),
            outline: number("fLine") == 0 ? nil : bgr(number("lineColor") ?? 0),
            outlineWidth: try Length(points: lineWidth), wrap: wrap,
            offsetX: try Length(points: Double(shape.left) / 20), offsetY: try Length(points: Double(shape.top) / 20),
            horizontalRelativeTo: shape.horizontal, verticalRelativeTo: shape.vertical, textInsets: insets,
            growsWithText: number("fFitShapeToText") == 1))
    }

    private func closeContext(_ closing: State, _ context: Context) throws {
        row = nil
        _ = try align(context, 0)
        let blocks = context.blocks.toList()
        if context.kind == .textBox {
            closing.shape?.content = blocks
            return
        }
        if context.kind == .note {
            try inline(Footnote(blocks: blocks.isEmpty ? [Paragraph(inlines: [])] : blocks, kind: closing.endnote ? .endnote : .footnote))
            return
        }

        let empty = blocks.isEmpty || (blocks.count == 1 && (blocks[0] as? Paragraph)?.inlines.isEmpty == true)
        let key: String
        switch closing.key {
        case "headerr": key = "header"
        case "footerr": key = "footer"
        default: key = closing.key ?? ""
        }
        bands.updateValue(empty ? nil : HeaderFooter(blocks: blocks), forKey: key)
    }

    private func finishAnnotation(_ annotation: AnnotationBuilder) throws {
        if collecting {
            if let reference = annotation.reference {
                annotations[reference] = annotation
            }
            return
        }

        if let started = annotation.reference, rangeStarts.contains(started) {
            return
        }

        let id = nextComment
        nextComment += 1
        try inline(try Self.makeComment(id, annotation))
    }

    private func commentStart(_ reference: String) throws {
        rangeStarts.insert(reference)
        guard !collecting, let annotation = annotations[reference] else { return }

        let id = nextComment
        nextComment += 1
        commentIds[reference] = id
        try inline(try Self.makeComment(id, annotation))
    }

    private static func makeComment(_ id: Int, _ annotation: AnnotationBuilder) throws -> Comment {
        var paragraphs = annotation.paragraphs.map { clean($0) }
        while paragraphs.count > 1, paragraphs.last?.isEmpty == true {
            paragraphs.removeLast()
        }
        return try Comment(
            id: id, author: annotation.author.map { $0.isEmpty ? "Unknown" : $0 } ?? "Unknown", paragraphs: paragraphs,
            initials: annotation.initials.flatMap { $0.isEmpty ? nil : $0 }, date: annotation.date)
    }

    // MARK: - sections and the document

    private func endSection() throws {
        try countBlock()
        let context = body
        try flushRun(context)
        if !context.inlines.isEmpty {
            try endParagraph()
        }

        _ = try align(context, 0)
        sections.append(try buildSection(context.blocks.toList()))
        body = Context(.body)
        state.context = body
        for state in stack where state.context.kind == .body {
            state.context = body
        }
        bands.removeAll()
    }

    private func buildSection(_ blocks: [Block]) throws -> Section {
        for key in ["header", "footer", "headerl", "footerl", "headerf", "footerf"] {
            let value: HeaderFooter?
            if let own = bands[key] { value = own } else { value = inherited[key] ?? nil }
            inherited.updateValue(value, forKey: key)
        }

        let setup = section
        let width = setup.width > 0 ? setup.width : PageSetup.standard.width
        let height = setup.height > 0 ? setup.height : PageSetup.standard.height
        let landscape = setup.landscape || width > height
        func band(_ key: String) -> HeaderFooter? { inherited[key] ?? nil }
        return try Section(
            blocks: blocks.isEmpty ? [Paragraph(inlines: [])] : blocks,
            pageSize: PageSize(width: Self.twips(min(width, height)), height: Self.twips(max(width, height))),
            orientation: landscape ? .landscape : .portrait,
            margins: PageMargins(
                top: Self.twips(max(0, setup.top)), right: Self.twips(max(0, setup.right)),
                bottom: Self.twips(max(0, setup.bottom)), left: Self.twips(max(0, setup.left))),
            header: band("header"),
            footer: band("footer"),
            firstHeader: setup.titlePage ? band("headerf") : nil,
            firstFooter: setup.titlePage ? band("footerf") : nil,
            evenHeader: facing ? band("headerl") : nil,
            evenFooter: facing ? band("footerl") : nil,
            pageNumberStart: setup.pageRestart ? max(1, setup.pageStart) : nil,
            textColumns: setup.columns > 1 ? min(setup.columns, 12) : nil,
            lineNumbering: setup.lineCountBy > 0
                ? try LineNumbering(
                    countBy: setup.lineCountBy, start: max(1, setup.lineStart),
                    distance: setup.lineDistance > 0 ? Self.twips(setup.lineDistance) : Length.unchecked(12),
                    restart: setup.lineRestart)
                : nil,
            startType: setup.start,
            headerDistance: setup.headerDistance > 0 ? Self.twips(setup.headerDistance) : nil,
            footerDistance: setup.footerDistance > 0 ? Self.twips(setup.footerDistance) : nil,
            pageNumberFormat: setup.pageFormat)
    }

    private func finish() throws -> ReadResult {
        let context = body
        try flushRun(context)
        if !context.inlines.isEmpty {
            try endParagraph()
        }

        _ = try align(context, 0)
        let blocks = context.blocks.toList()
        if !blocks.isEmpty || sections.isEmpty {
            sections.append(try buildSection(blocks))
        }

        func value(_ key: String) -> String? { info[key].flatMap { $0.isEmpty ? nil : $0 } }
        var keywords: [String]?
        if let text = value("keywords") {
            let lists = text.contains(",") || text.contains(";")
            keywords = text.split(omittingEmptySubsequences: false) { lists ? $0 == "," || $0 == ";" : $0 == " " }
                .map { Self.trim(String($0)) }
                .filter { !$0.isEmpty }
        }
        let metadata = DocumentMetadata(
            title: value("title"),
            author: value("author"),
            subject: value("subject"),
            keywords: keywords,
            language: Self.language(language),
            created: created,
            customProperties: properties.isEmpty ? nil : properties,
            variables: variables.isEmpty ? nil : variables)

        let family = fonts[defaultFont].flatMap { $0.name.isEmpty ? nil : $0.name }
        // Without \htmautsp Word adds the space after a paragraph and the space before the next.
        let defaults = try DocumentDefaults(
            fontFamily: family ?? DocumentDefaults.default.fontFamily, fontSize: Length.unchecked(Double(defaultSize) / 2))
            .with(addParagraphSpacing: !htmlAutoSpacing)
        let document = try PortableDocument(
            metadata, sections: sections, defaults: defaults, styles: try styleSheetStyles(),
            numbering: definitionOrder.compactMap { definitions[$0] })
        return ReadResult(document: document, warnings: warnings)
    }

    private static func language(_ lcid: Int) -> String? {
        if lcid <= 0 || lcid == 1024 || lcid > Int(UInt32.max) { return nil }
        #if canImport(Darwin)
        // Apple's table of Windows language numbers gives "de_DE" for 1031; .NET's culture name is "de-DE".
        guard let identifier = NSLocale.localeIdentifier(fromWindowsLocaleCode: UInt32(lcid)), !identifier.isEmpty else {
            return nil
        }
        return identifier.replacingOccurrences(of: "_", with: "-")
        #else
        // shortcut: without Apple's table of Windows language numbers the document language is not read; add a table of
        // our own when \deflang is needed on Linux.
        return nil
        #endif
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date? {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1, day <= daysInMonth(year, month),
              (0...23).contains(hour), (0...59).contains(minute) else {
            return nil
        }
        // Days since 1970-01-01 in the proleptic Gregorian calendar (as DateTimeOffset), in UTC.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: TimeInterval(days * 86_400 + hour * 3_600 + minute * 60))
    }

    private static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// The packed date and time of Word's binary format (DTTM), as revisions and comments carry it.
    private static func dttm(_ value: Int64) -> Date? {
        date(Int((value >> 20) & 511) + 1900, Int((value >> 16) & 15), Int((value >> 11) & 31), Int((value >> 6) & 31), Int(value & 63))
    }

    fileprivate static func twips(_ twips: Int) -> Length { Length.unchecked(Double(twips) / 20) }

    private static func string<Units: Collection>(_ units: Units) -> String where Units.Element == UInt16 {
        String(decoding: units, as: UTF16.self)
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The units before the first separator (all of them without one), as .NET's `Split(separator)[0]`.
    private static func firstPart(_ units: [UInt16], _ separator: UInt16) -> ArraySlice<UInt16> {
        units[..<(units.firstIndex(of: separator) ?? units.count)]
    }

    private func warn(_ message: String) {
        if !collecting && warned.insert(message).inserted {
            warnings.append(ReadWarning(message))
        }
    }

    // MARK: - state

    private enum Destination {
        case body, skip, fontTable, colorTable, styleSheet, info, infoText, creationTime, userProperties, propertyName,
             propertyValue, parts, part, listTable, list, listLevel, levelText, listOverrideTable, listOverride,
             defaultCharacter, fieldGroup, fieldInstruction, picture, shapeInstance, nestTableProperties, bookmarkStart,
             bookmarkEnd, indexEntry, annotationId, annotationAuthor, annotation, annotationReference, annotationDate,
             rangeStart, rangeEnd, oldList, shapeName, shapeValue
    }

    private enum ContextKind {
        case body, note, band, textBox
    }

    private enum BorderTarget {
        case top, left, bottom, right, box, character, cellTop, cellLeft, cellBottom, cellRight
    }

    /// A growable UTF-16 buffer; group states share it as .NET's states share their StringBuilder.
    private final class TextBuffer {
        var units: [UInt16] = []
    }

    /// The parts of a `\docvar` or `\revtbl`, shared by the group and its entries.
    private final class PartList {
        var items: [String] = []
    }

    private final class State {
        var destination = Destination.body
        var opened = false
        // The group is an entry of the font table or style sheet.
        var entry = false
        var starred = false
        var ignoreText = false
        var endnote = false
        var uc = 1
        var char = CharFormat.plain
        var para = ParaFormat()
        var text: TextBuffer?
        var key: String?
        var parts: PartList?
        var context: Context
        var openedContext: Context?
        var field: FieldBuilder?
        var picture: PictureBuilder?
        var annotation: AnnotationBuilder?
        // The shape a \shp group builds; shapeOwner marks the group that finishes it.
        var shape: ShapeBuilder?
        var shapeOwner = false

        init(_ context: Context) {
            self.context = context
        }

        func clone() -> State {
            let clone = State(context)
            clone.destination = destination
            clone.ignoreText = ignoreText
            clone.endnote = endnote
            clone.uc = uc
            clone.char = char
            clone.para = para
            clone.text = text
            clone.key = key
            clone.parts = parts
            clone.field = field
            clone.picture = picture
            clone.annotation = annotation
            clone.shape = shape
            return clone
        }
    }

    private struct Border: Hashable {
        var style = BorderStyle.none
        var width = 0
        var color = 0
    }

    private struct CharFormat: Equatable {
        var font = 0
        var size = 0
        var bold = false
        var italic = false
        var underline = TextUnderlineStyle.none
        var underlineColor = 0
        var strike = TextStrikethrough.none
        var baseline = TextBaseline.normal
        var caps = false
        var smallCaps = false
        var hidden = false
        var effects = TextEffects()
        var color = 0
        var background = 0
        var highlight = 0
        var spacing = 0
        var scale = 0
        var position = 0
        var kerning = 0
        var border: Border?
        var revised = false
        var deleted = false
        var revisionAuthor = 0
        var revisionDate = 0
        var deletionAuthor = 0
        var deletionDate = 0

        static let plain: CharFormat = {
            var format = CharFormat()
            format.font = -1
            return format
        }()
    }

    private struct ParaFormat {
        var alignment = TextAlignment.left
        var left = 0
        var right = 0
        var first = 0
        var before = 0
        var after = 0
        var line = 0
        var lineMultiple = false
        var keepNext = false
        var keep = false
        var pageBreakBefore = false
        var widows: Bool?
        var tabs: [TabStop]?
        var top: Border?
        var leftBorder: Border?
        var bottom: Border?
        var rightBorder: Border?
        var background = 0
        var inTable = false
        var depth = 0
        var list = 0
        var level = 0
        var outline = 0
        var style = 0
        var rightToLeft = false
    }

    private struct PageSetup {
        var width = 0
        var height = 0
        var left = 0
        var right = 0
        var top = 0
        var bottom = 0
        var landscape = false
        var start = SectionStartType.nextPage
        var headerDistance = 0
        var footerDistance = 0
        var pageRestart = false
        var pageStart = 0
        var columns = 0
        var lineCountBy = 0
        var lineDistance = 0
        var lineStart = 0
        var lineRestart = LineNumberRestart.continuous
        var titlePage = false
        /// How the page numbers are shown (`\pgnlcrm` …); nil for Arabic numerals.
        var pageFormat: ListNumberFormat?

        /// The page RTF assumes when the file names none: Letter with Word's margins.
        static let standard: PageSetup = {
            var setup = PageSetup()
            (setup.width, setup.height, setup.left, setup.right, setup.top, setup.bottom) = (12240, 15840, 1800, 1800, 1440, 1440)
            setup.lineRestart = .newPage
            return setup
        }()
    }

    private struct OldList {
        var active = false
        var bullet = false
        var continues = false
        var level = 0
        var format = ListNumberFormat.decimal
        var start = 0
    }

    private struct RevisionKey: Equatable {
        var kind: Int
        var author: Int
        var date: Int
    }

    private final class Context {
        let kind: ContextKind
        let blocks = BlockCollector()
        var inlines: [Inline] = []
        var run: [UInt16] = []
        var runFormat = CharFormat()
        var tables: [TableBuilder] = []
        // Per context: a table in a footnote must not take the definition of the row around it.
        var rows: [Int: RowDefinition] = [:]
        var revision: (key: RevisionKey, id: Int)?
        var paragraphs = 0
        var listIndent: (left: Int, depth: Int)?

        init(_ kind: ContextKind) {
            self.kind = kind
        }
    }

    private final class FieldBuilder {
        let context: Context
        let start: Int
        let paragraphs: Int
        let instruction = TextBuffer()

        init(_ context: Context, _ start: Int, _ paragraphs: Int) {
            self.context = context
            self.start = start
            self.paragraphs = paragraphs
        }
    }

    /// A shape (`\shp`): its place in twips, wrapping, properties (`\sp`) and the text of a text box.
    private final class ShapeBuilder {
        var left = 0, top = 0, right = 0, bottom = 0
        var wrap = 2
        var behind = false
        var horizontal = HorizontalAnchor.column
        var vertical = VerticalAnchor.paragraph
        var name: String?
        var properties: [String: String] = [:]
        var content: [Block]?
    }

    private final class PictureBuilder {
        private var high = -1
        var data: [UInt8] = []
        var kind: ImageMediaType?
        /// An EMF (`\emfblip`) or WMF (`\wmetafile`), translated to SVG.
        var metafile = false
        var width = 0
        var height = 0
        var scaleX = 0
        var scaleY = 0

        func addHex<Bytes: Sequence>(_ text: Bytes) where Bytes.Element == UInt8 {
            for character in text {
                let nibble = RtfReader.hex(character)
                if nibble < 0 { continue }
                if high < 0 {
                    high = nibble
                } else {
                    data.append(UInt8(high << 4 | nibble))
                    high = -1
                }
            }
        }
    }

    fileprivate final class AnnotationBuilder {
        let initials: String?
        let author: String?
        var reference: String?
        var date: Date?
        var paragraphs: [[UInt16]] = [[]]

        init(_ initials: String?, _ author: String?) {
            self.initials = initials
            self.author = author
        }
    }

    private final class ListEntry {
        var id = 0
        var levels: [LevelEntry] = []
    }

    private final class LevelEntry {
        var format = 0
        var start = 1
        var follow = 0
        var text: [UInt16] = []
        var bold = false
        var color = 0
        var font = -1
        var legal = false
        /// \li of the level in twips; nil when it has none.
        var left: Int?
        /// \fi of the level in twips; nil when it has none.
        var first: Int?
        /// \levelold: Word 6's numbering, laid out by `oldIndent` and `oldSpace`.
        var old = false
        var oldIndent = 0
        var oldSpace = 0
    }

    private final class RowDefinition {
        var left = 0
        var gap = 0
        var header = false
        var keep = false
        var height = 0
        var cells: [CellDefinition] = []
    }

    private final class CellDefinition {
        var edge = 0
        var verticalFirst = false
        var verticalContinue = false
        var horizontalFirst = false
        var horizontalContinue = false
        var background = 0
        var alignment = TableCellVerticalAlignment.top
        var hasBorders = false
        var top: Border?
        var left: Border?
        var bottom: Border?
        var right: Border?
    }

    private final class CellBuilder {
        let blocks: [Block]
        let definition: CellDefinition?
        var columnSpan: Int
        var rowSpan = 1

        init(_ blocks: [Block], _ span: Int, _ definition: CellDefinition?) {
            self.blocks = blocks
            self.columnSpan = span
            self.definition = definition
        }

        func build(_ reader: RtfReader, _ uniformBorders: Bool) throws -> TableCell {
            var borders: ParagraphBorders?
            if !uniformBorders, let definition, definition.hasBorders {
                borders = ParagraphBorders(
                    top: definition.top.flatMap { reader.borderOf($0) },
                    right: definition.right.flatMap { reader.borderOf($0) },
                    bottom: definition.bottom.flatMap { reader.borderOf($0) },
                    left: definition.left.flatMap { reader.borderOf($0) })
            }
            return try TableCell(
                blocks: blocks.isEmpty ? [Paragraph(TextRun(text: ""))] : blocks,
                verticalAlignment: definition?.alignment ?? .top,
                columnSpan: columnSpan,
                rowSpan: rowSpan,
                background: definition.flatMap { reader.colorAt($0.background) },
                borders: borders)
        }
    }

    private final class TableBuilder {
        private(set) var cell = BlockCollector()
        private(set) var cells: [[Block]] = []
        private(set) var rows: [(cells: [[Block]], definition: RowDefinition?)] = []

        func endCell() {
            cells.append(cell.toList())
            cell = BlockCollector()
        }

        func endRow(_ definition: RowDefinition?) {
            if !cell.isEmpty {
                endCell()
            }
            if !cells.isEmpty {
                rows.append((cells, definition))
            }
            cells = []
        }
    }

    // MARK: - control words

    /// The control words the reader knows; one lookup per word instead of a chain of string comparisons.
    private enum Keyword: String, CaseIterable {
        // Destinations.
        case fonttbl, colortbl, stylesheet, info, title, subject, author, keywords, creatim, userprops, propname, staticval,
             docvar, revtbl, listtable, list, listlevel, leveltext, listoverridetable, listoverride, defchp, field, fldinst,
             fldrslt, pict, shppict, result, ud, upr, object, shp, shpinst, nesttableprops, bkmkstart, bkmkend, xe, atnid,
             atnauthor, atrfstart, atrfend, annotation, atnref, atndate, footnote, header, headerr, headerl, headerf, footer,
             footerr, footerl, footerf, pn, pntext, listtext, pntxta, pntxtb, nonshppict, shprslt, nonesttables, tc, txe, rxe,
             template, filetbl, ftnsep, ftnsepc, ftncn, aftnsep, aftnsepc, aftncn, objdata, objclass, objname, datafield,
             defpap, levelnumbers, listname, `operator`, comment, doccomm, company, manager, category, hlinkbase, revtim,
             printim, buptim, `private`, atnparent, atntime, atnicn, mmathPr, generator, shptxt, sn, sv
        // Shapes.
        case shpleft, shptop, shpright, shpbottom, shpwr, shpfblwtxt, shpbxpage, shpbxmargin, shpbxcolumn, shpbypage,
             shpbymargin, shpbypara
        // Creation time, list override and other words of the main switch.
        case yr, mo, dy, hr, min, ls, up, dn, par, sect, page, column, cell, nestcell, row, nestrow, u, uc, tab, line, emdash,
             endash, bullet, lquote, rquote, ldblquote, rdblquote, emspace, enspace, qmspace, zwj, zwnj, ltrmark, rtlmark,
             chpgn, chdate, ftnalt, red, green, blue, listid, levelnfc, levelnfcn, levelstartat, levelfollow, pnlvlblt,
             pnlvlbody, pnlvlcont, pnlvl, pndec, pnucrm, pnlcrm, pnucltr, pnlcltr, pnstart, levellegal, levelold,
             levelindent, levelspace
        // Header.
        case f, fcharset, cpg, s, cs, ds, ts, ansicpg, mac, pc, pca, deff, deflang, facingp, htmautsp, paperw, paperh, margl, margr,
             margt, margb, landscape
        // Characters.
        case plain, b, i, ul, ulw, ulth, ulhair, uldb, uld, ulthd, uldash, ulthdash, uldashd, uldashdd, ulldash, ulwave,
             ululdbwave, ulhwave, ulnone, ulc, strike, striked, `super`, sub, nosupersub, caps, scaps, v, outl, shad, embo,
             impr, cf, cb, chcbpat, highlight, fs, expndtw, expnd, charscalex, kerning, chbrdr, revised, deleted, revauth,
             revauthdel, revdttm, revdttmdel
        // Paragraphs.
        case pard, ql, qc, qr, qj, qd, li, lin, ri, rin, fi, sb, sa, sl, slmult, keepn, keep, pagebb, widctlpar, nowidctlpar,
             rtlpar, ltrpar, intbl, itap, ilvl, outlinelevel, cbpat, tqc, tqr, tqdec, tldot, tlhyph, tlul, tlth, tx, brdrt,
             brdrl, brdrb, brdrr, box, brdrs, brdrth, brdrsh, brdrhair, brdrthtnsg, brdrtnthsg, brdrengrave, brdremboss,
             brdrtriple, brdrdb, brdrdot, brdrdash, brdrdashsm, brdrdashd, brdrdashdd, brdrnone, brdrnil, brdrtbl, brdrw,
             brdrcf
        // Pictures.
        case pngblip, jpegblip, emfblip, wmetafile, macpict, pmmetafile, dibitmap, wbitmap, picwgoal, pichgoal, picscalex,
             picscaley
        // Tables.
        case trowd, cellx, trleft, trgaph, trhdr, trkeep, trrh, clvmgf, clvmrg, clmgf, clmrg, clcbpat, clvertalt, clvertalc,
             clvertalb, clbrdrt, clbrdrl, clbrdrb, clbrdrr
        // Sections.
        case sectd, sbknone, sbkpage, sbkcol, sbkodd, sbkeven, pgwsxn, pghsxn, marglsxn, margrsxn, margtsxn, margbsxn,
             headery, footery, lndscpsxn, pgnrestart, pgnstarts, pgndec, pgnlcrm, pgnucrm, pgnlcltr, pgnucltr, cols, linemod, linex, linestarts, linerestart, lineppage,
             linecont, titlepg
    }

    private static let keywords: [String: Keyword] = Dictionary(uniqueKeysWithValues: Keyword.allCases.map { ($0.rawValue, $0) })
}

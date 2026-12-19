import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletRtf

/// RTF read (ADR-0053 phase 5): Reglet's own files, the constructs Word, WordPad and LibreOffice write, damaged input.
final class RtfReadChecks: XCTestCase {
    private func read(_ rtf: String) throws -> ReadResult { try read(Array(rtf.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })) }

    private func read(_ rtf: [UInt8]) throws -> ReadResult { try RtfDocumentReader.read(rtf) }

    private func blocks(_ rtf: String) throws -> [Block] { try read(rtf).document.sections[0].blocks }

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try RtfDocumentWriter.write(document, to: &output)
        return output
    }

    private func text(_ inlines: [Inline]) -> String { RtfChecks.text(inlines) }

    private func text(_ block: Block) -> String {
        switch block {
        case let paragraph as Paragraph: return text(paragraph.inlines)
        case let heading as Heading: return text(heading.inlines)
        default: return ""
        }
    }

    private func paragraph(_ block: Block?) throws -> Paragraph { try XCTUnwrap(block as? Paragraph) }

    private static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    /// A PNG header the metadata reader accepts (as .NET's TestImages.RgbPng, without pixels: they are not read).
    private static func png(_ width: Int, _ height: Int, _ seed: UInt8) -> [UInt8] {
        func chunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
            let length = data.count
            target += [UInt8(length >> 24 & 0xFF), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
            target += Array(type.utf8) + data + [0, 0, 0, seed]
        }
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        chunk(&bytes, "IHDR", [0, 0, 0, UInt8(width), 0, 0, 0, UInt8(height), 8, 2, 0, 0, 0])
        chunk(&bytes, "IEND", [])
        return bytes
    }

    func testReadsItsOwnSample() throws {
        let read = try self.read(write(RtfChecks.sample()))
        try RtfChecks.checkSample(read.document, "Reglet")
        XCTAssertTrue(read.warnings.isEmpty, "no warnings: " + read.warnings.map(\.message).joined(separator: " | "))
        XCTAssertEqual(read.document.defaults.fontSize.points, 11, "the default size from \\defchp")
        XCTAssertEqual(read.document.defaults.fontFamily, "Calibri", "the default font from \\deff")
        let plain = try paragraph(read.document.sections[0].blocks[1])
        XCTAssertNil(plain.inlines.compactMap { $0 as? TextRun }.first?.fontSize, "a run in the default size states no size")
        let review = try XCTUnwrap(read.document.sections[0].blocks.compactMap { $0 as? Paragraph }.first { text($0.inlines).hasPrefix("Reviewed") })
        XCTAssertEqual(review.inlines.compactMap { $0 as? TrackedChange }.first?.date, Date(timeIntervalSince1970: 1_796_553_000), "the date of the insertion")
        XCTAssertTrue(review.inlines.contains { $0 is CommentEnd }, "the end of the comment's range")
        let withField = try XCTUnwrap(read.document.sections[0].blocks.compactMap { $0 as? Paragraph }.first { $0.inlines.contains { $0 is PageRefField } })
        XCTAssertTrue(withField.inlines.contains { ($0 as? BookmarkEnd)?.name == "target" }, "a bookmark range")
    }

    /// Whether this platform decodes Shift-JIS (Apple platforms do; Swift 6.0's Foundation on Linux does not).
    private static let shiftJIS: Bool = {
        #if canImport(Darwin)
        return true
        #else
        return String(bytes: [0x82, 0xA0], encoding: .shiftJIS) == "\u{3042}"
        #endif
    }()

    func testReadsTextInEveryEncoding() throws {
        var text = self.text(try blocks(#"{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0 Arial;}{\f1\fcharset204 Arial Cyr;}{\f2\fcharset128 MS Mincho;}}\f0 Gr\'fc\'dfe {\f1 \'cf\'f0\'e8} {\f2 \'93\'fa}\par}"#)[0])
        // Swift 6.0's Foundation on Linux has no Shift-JIS: the reader then reads it as Windows-1252, with a warning.
        XCTAssertEqual(text, Self.shiftJIS ? "Grüße При 日" : "Grüße При \u{201C}ú", "Windows-1252, -1251 and Shift-JIS by the font's character set")
        text = self.text(try blocks(#"{\rtf1\uc1 a\u252?b\uc0\u8364 c{\uc2\u955 xy}d{\uc1\u-10179?\u-8704?}\par}"#)[0])
        XCTAssertEqual(text, "aüb€cλd😀", "\\u with its fallback skipped by \\uc, a surrogate pair")
        text = self.text(try blocks(#"{\rtf1 a\~b\-c\_d\emdash e\tab f\line g\{\}\\\par}"#)[0])
        XCTAssertEqual(text, "a\u{00A0}b\u{00AD}c\u{2011}d\u{2014}e\tf\ng{}\\", "special characters")
        text = self.text(try blocks(#"{\rtf1{\upr{ansi}{\*\ud{\u955?}}} {\v hidden}\par}"#)[0])
        XCTAssertEqual(text, "λ hidden", "\\upr takes the Unicode part")
        let hidden = try paragraph(try blocks(#"{\rtf1{\v hidden}\par}"#)[0]).inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(hidden.count, 1)
        XCTAssertEqual(hidden.first?.hidden, true, "hidden text")
        XCTAssertEqual(self.text(try blocks(#"{\rtf1\mac \'8a\par}"#)[0]), "ä", "the Mac character set")
    }

    func testReadsParagraphFormatting() throws {
        let blocks = try self.blocks(#"{\rtf1{\colortbl;\red0\green0\blue255;\red255\green255\blue0;}\pard\qc\li720\ri360\fi-360\sb120\sa240\sl360\slmult1\keepn\tqr\tldot\tx5000\brdrb\brdrs\brdrw15\brdrcf1\cbpat2 centred\par\pard\sl-300\slmult0 exact\par}"#)
        let style = try paragraph(blocks[0]).style
        XCTAssertTrue(style.alignment == .center && style.leftIndent?.points == 36 && style.rightIndent?.points == 18 && style.firstLineIndent?.points == -18, "alignment and indents")
        XCTAssertTrue(style.spaceBefore?.points == 6 && style.spaceAfter?.points == 12 && style.keepWithNext == true, "spacing and keep with next")
        XCTAssertTrue(style.lineSpacing?.rule == .multiple && style.lineSpacing?.factor == 1.5, "1.5 lines")
        XCTAssertEqual(style.tabStops?.count, 1)
        XCTAssertTrue(style.tabStops?.first.map { $0.alignment == .right && $0.leader == .dot && $0.position.points == 250 } ?? false, "a right tab with dots")
        let bottom = try XCTUnwrap(style.borders?.bottom)
        XCTAssertTrue(try bottom.style == .single && bottom.color == Color(hex: "#0000FF") && abs(bottom.width.points - 0.75) < 0.01, "the bottom border")
        XCTAssertEqual(style.background, try Color(hex: "#FFFF00"), "the shading")
        let exact = try XCTUnwrap(try paragraph(blocks[1]).style.lineSpacing)
        XCTAssertTrue(exact.rule == .exactly && exact.height.points == 15, "exact line spacing")
        let heading = try self.blocks(#"{\rtf1{\stylesheet{\s0 Normal;}{\s2 heading 2;}}\pard\s2 Named\par}"#)[0]
        XCTAssertEqual((heading as? Heading)?.level, .level2, "a heading by its style name")
    }

    func testReadsWordTables() throws {
        // Word's layout: the row's definition before its cells, the first edge left of the margin by the gap.
        let row = #"\trowd\trgaph108\trleft-108\trhdr\clbrdrt\brdrs\brdrw4\clbrdrl\brdrs\brdrw4\clbrdrb\brdrs\brdrw4\clbrdrr\brdrs\brdrw4\cellx3000\clbrdrt\brdrs\brdrw4\clbrdrl\brdrs\brdrw4\clbrdrb\brdrs\brdrw4\clbrdrr\brdrs\brdrw4\cellx6000"#
        let merged = #"\trowd\trgaph108\trleft-108\clmgf\clbrdrt\brdrs\brdrw4\clbrdrl\brdrs\brdrw4\clbrdrb\brdrs\brdrw4\clbrdrr\brdrs\brdrw4\cellx3000\clmrg\clbrdrt\brdrs\brdrw4\clbrdrl\brdrs\brdrw4\clbrdrb\brdrs\brdrw4\clbrdrr\brdrs\brdrw4\cellx6000"#
        let blocks = try self.blocks(#"{\rtf1 "# + row + #"\pard\intbl A\cell B\cell\row"# + merged + #"\pard\intbl AB\cell\cell\row\pard after\par}"#)
        XCTAssertTrue(blocks.count == 2 && blocks[0] is TableBlock && blocks[1] is Paragraph, "a table and the paragraph after it: \(blocks.count)")
        let table = try XCTUnwrap(blocks[0] as? TableBlock)
        XCTAssertTrue(table.rows.count == 2 && table.rows[0].isHeader && table.rows[0].cells.count == 2, "two rows, the first a header")
        XCTAssertTrue(table.rows[1].cells.count == 1 && table.rows[1].cells[0].columnSpan == 2, "a horizontal merge")
        XCTAssertNil(table.leftIndent, "Word's default position is no indent")
        XCTAssertTrue(table.border?.style == .single && table.rows[0].cells[0].borders == nil, "one border for the table")
        XCTAssertEqual(table.columnWidths?.count, 2)
        XCTAssertEqual(table.columnWidths?.first?.points ?? 0, 155.4, accuracy: 0.1, "column widths from the edges")
        let bare = try XCTUnwrap(try self.blocks(#"{\rtf1\trowd\cellx2000\pard\intbl x\cell\row}"#)[0] as? TableBlock)
        XCTAssertEqual(bare.border?.style, BorderStyle.none, "a table without borders keeps none")
    }

    func testReadsOlderLists() throws {
        // WordPad's lists: \pn in the first item, the marker text in \pntext.
        let blocks = try self.blocks(#"{\rtf1{\fonttbl{\f0 Arial;}{\f1\fcharset2 Symbol;}}\pard{\pntext\f1\'b7\tab}{\*\pn\pnlvlblt\pnf1\pnindent0{\pntxtb\'b7}}\fi-360\li720 one\par{\pntext\f1\'b7\tab}two\par\pard{\pntext 1.\tab}{\*\pn\pnlvlbody\pndec\pnstart1\pnindent0{\pntxta.}}\fi-360\li720 first\par\pard plain\par}"#)
        XCTAssertEqual(blocks.count, 3, "two lists and a paragraph")
        XCTAssertEqual((blocks[0] as? ListBlock)?.items.count, 2)
        XCTAssertEqual((blocks.count > 1 ? blocks[1] as? ListBlock : nil)?.items.count, 1)
        XCTAssertTrue(blocks.last is Paragraph)
        let document = try read(#"{\rtf1{\*\listtable{\list{\listlevel\levelnfc0\levelstartat3{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid7}}{\*\listoverridetable{\listoverride\listid7\ls1}}\pard\ls1\li720\fi-360 item\par\pard\li720 more\par\pard after\par}"#).document
        let list = try XCTUnwrap(document.sections[0].blocks[0] as? ListBlock)
        let level = try XCTUnwrap(document.numbering.first { $0.name == list.numberingName }?.levels[0])
        XCTAssertTrue(level.kind == .number && level.start == 3, "the level's format and start")
        XCTAssertTrue(list.items[0].blocks.count == 2 && document.sections[0].blocks[1] is Paragraph, "a further paragraph of the item lines up with its text")
    }

    func testReadsFields() throws {
        let read = try self.read(#"{\rtf1 {\field{\*\fldinst PAGE}{\fldrslt 3}} {\field{\*\fldinst NUMPAGES}{\fldrslt 9}} {\field{\*\fldinst HYPERLINK \\l "intro"}{\fldrslt go}} {\field{\*\fldinst {\b DATE \\@ "d.M.yyyy"}}{\fldrslt 1.2.2026}} {\field{\*\fldinst HYPERLINK "javascript:alert(1)"}{\fldrslt bad}}\par}"#)
        let inlines = try paragraph(read.document.sections[0].blocks[0]).inlines
        XCTAssertTrue(inlines.contains { $0 is PageNumberField } && inlines.contains { $0 is PageCountField }, "page fields")
        let links = inlines.compactMap { $0 as? Hyperlink }
        XCTAssertTrue(links.count == 1 && links[0].target == "#intro" && text(links[0].inlines) == "go", "an internal link")
        let fields = inlines.compactMap { $0 as? Field }
        XCTAssertTrue(fields.count == 1 && fields[0].instruction == "DATE \\@ \"d.M.yyyy\"" && fields[0].result == "1.2.2026", "another field with its result")
        let plainDate = try paragraph(try self.read(#"{\rtf1{\field{\*\fldinst DATE}{\fldrslt 1.2.2026}} {\field{\*\fldinst SEQ x}{\fldrslt {\revised\revauth1 2}}} y\par}"#).document.sections[0].blocks[0]).inlines
        XCTAssertTrue(plainDate.count == 6 && plainDate[0] is DateField && plainDate[1] is TextRun && plainDate[2] is Field
                      && plainDate[3] is TrackedChange && plainDate[4] is TrackedChangeEnd && plainDate[5] is TextRun,
                      "a plain date; a change in a result ends after the field: \(plainDate)")
        XCTAssertTrue(text(inlines).hasSuffix("bad") && read.warnings.contains { $0.message.contains("disallowed") }, "a script link is its text")
        let contents = try self.read(#"{\rtf1\pard{\field{\*\fldinst TOC \\o "1-2" \\h}{\fldrslt }}\par}"#).document.sections[0].blocks[0]
        XCTAssertEqual((contents as? TableOfContents)?.maxLevel, 2, "an empty table of contents")
        let entries = try self.read(#"{\rtf1\pard{\field{\*\fldinst TOC \\o "1-3"}{\fldrslt entry one\par entry two}}\par}"#)
        let blocks = entries.document.sections[0].blocks
        let toc = blocks.count == 1 ? blocks[0] as? TableOfContents : nil
        let tocEntries = toc?.entries ?? []
        XCTAssertTrue(toc?.maxLevel == 3 && tocEntries.count == 2
                      && text(tocEntries[0].inlines).trimmingCharacters(in: .whitespacesAndNewlines) == "entry one"
                      && text(tocEntries[1].inlines).trimmingCharacters(in: .whitespacesAndNewlines) == "entry two"
                      && !entries.warnings.contains { $0.message.contains("table of contents") },
                      "a table of contents holds its entries: \(blocks)")
    }

    func testReadsCommentsAtAPoint() throws {
        let inlines = try paragraph(try blocks(#"{\rtf1 here{\*\atnid AE}{\*\atnauthor Ann Example}\chatn{\*\annotation\pard first\par second}after\par}"#)[0]).inlines
        let comments = inlines.compactMap { $0 as? Comment }
        XCTAssertTrue(comments.count == 1 && comments[0].author == "Ann Example" && comments[0].initials == "AE" && comments[0].paragraphs == ["first", "second"],
                      "a comment without a range")
        XCTAssertEqual(text(inlines), "hereafter", "the text around it")
    }

    func testReadsSectionsAndBands() throws {
        let sections = try read(#"{\rtf1\sectd\titlepg{\header Main\par}{\headerf First\par}\pard one\par\sect\sectd\pard two\par\sect\sectd\lndscpsxn\pgwsxn16838\pghsxn11906{\header \par}\pard three\par}"#).document.sections
        XCTAssertEqual(sections.count, 3, "three sections")
        guard sections.count == 3 else { return }
        XCTAssertTrue(try text(XCTUnwrap(sections[0].header?.blocks.first)) == "Main" && text(XCTUnwrap(sections[0].firstHeader?.blocks.first)) == "First",
                      "the first section's header and first-page header")
        XCTAssertTrue(try text(XCTUnwrap(sections[1].header?.blocks.first)) == "Main" && sections[1].firstHeader == nil,
                      "a section without a header has the previous one; no title page, no first header")
        XCTAssertTrue(sections[2].header == nil && sections[2].orientation == .landscape && abs(sections[2].pageSize.width.points - 595.3) < 0.1,
                      "an empty header ends it; landscape A4")
    }

    func testReadsPictures() throws {
        let png = Self.png(2, 2, 10)
        let image = try XCTUnwrap(try paragraph(try blocks(#"{\rtf1{\*\shppict{\pict\pngblip\picw2\pich2\picwgoal400\pichgoal200\picscalex50 "# + Self.hex(png) + #"}}{\nonshppict{\pict\wmetafile8 0102}}\par}"#)[0]).inlines.compactMap { $0 as? InlineImage }.first)
        XCTAssertTrue(image.image.mediaType == .png && image.image.data == png, "the PNG from \\shppict, the fallback skipped")
        XCTAssertTrue(image.image.width?.points == 10 && image.image.height?.points == 10, "the size from the goal and the scale")
        let binary = try read(Array(#"{\rtf1{\pict\pngblip\bin\#(png.count) "#.utf8) + png + Array(#"}\par}"#.utf8))
        XCTAssertTrue(try paragraph(binary.document.sections[0].blocks[0]).inlines.contains { $0 is InlineImage }, "a picture in \\bin")
        let metafile = try read(#"{\rtf1{\pict\wmetafile8 0102}\par}"#)
        XCTAssertTrue(metafile.warnings.contains { $0.message.contains("damaged picture") }, "a damaged metafile is reported")
    }

    /// A text box (\shp with \shptxt, as Word writes it): a floating DrawingShape before its paragraph (.NET f6154d6).
    func testReadsTextBoxes() throws {
        let boxed = try read(#"{\rtf1\ansi\pard Before{\shp{\*\shpinst\shpleft1440\shptop720\shpright4320\shpbottom2160\shpbxpage\shpbypara\shpwr1"#
            + #"{\sp{\sn shapeType}{\sv 202}}{\sp{\sn fillColor}{\sv 255}}{\sp{\sn lineWidth}{\sv 25400}}{\sp{\sn fLine}{\sv 1}}"#
            + #"{\shptxt \pard In the {\b box}\par Second}}{\shprslt fallback text}} After\par}"#)
        let blocks = boxed.document.sections[0].blocks
        let box = try XCTUnwrap(blocks.compactMap { $0 as? DrawingShape }.first)
        XCTAssertTrue(box.kind == .textBox && box.width.points == 144 && box.height.points == 72, "the text box and its size")
        XCTAssertTrue(box.offsetX?.points == 72 && box.offsetY?.points == 36 && box.horizontalRelativeTo == .page
            && box.verticalRelativeTo == .paragraph && box.wrap == .topAndBottom, "its place and wrapping")
        XCTAssertTrue(box.fill == Color(r: 255, g: 0, b: 0) && box.outline == Color(r: 0, g: 0, b: 0) && box.outlineWidth.points == 2, "fill and outline")
        let text = (box.content ?? []).compactMap { $0 as? Paragraph }.map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }
        XCTAssertEqual(text, ["In the box", "Second"])
        let anchor = try XCTUnwrap(blocks.compactMap { $0 as? Paragraph }.first)
        XCTAssertEqual(anchor.inlines.compactMap { ($0 as? TextRun)?.text }.joined(), "Before After", "without the fallback")
        XCTAssertTrue(blocks.first is DrawingShape && boxed.warnings.isEmpty, "the box before its paragraph, nothing reported")
    }

    /// The writer writes a text box the same way; it was left out and reported (.NET 6164c66).
    func testWritesTextBoxes() throws {
        let box = try DrawingShape(
            .textBox, width: Length(points: 144), height: Length(points: 72),
            content: [Paragraph(TextRun(text: "Boxed")), Paragraph(TextRun(text: "Twice"))],
            fill: Color(r: 255, g: 0, b: 0), outline: Color(r: 0, g: 0, b: 255), outlineWidth: Length(points: 2),
            wrap: .topAndBottom, offsetX: Length(points: 72), offsetY: Length(points: 36), horizontalRelativeTo: .page)
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [box, Paragraph(TextRun(text: "Anchor"))])])
        var output: [UInt8] = []
        let written = try RtfDocumentWriter.write(document, to: &output)
        XCTAssertTrue(written.warnings.isEmpty, "a text box is written without a report: \(written.warnings.map(\.message))")
        let blocks = try read(output).document.sections[0].blocks
        let again = try XCTUnwrap(blocks.first as? DrawingShape)
        XCTAssertTrue(again.width.points == 144 && again.height.points == 72 && again.offsetX?.points == 72 && again.offsetY?.points == 36
            && again.horizontalRelativeTo == .page && again.wrap == .topAndBottom, "a written text box keeps its place")
        XCTAssertTrue(again.fill == Color(r: 255, g: 0, b: 0) && again.outline == Color(r: 0, g: 0, b: 255) && again.outlineWidth.points == 2, "and its colours")
        let text = (again.content ?? []).compactMap { $0 as? Paragraph }.map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }
        XCTAssertEqual(text, ["Boxed", "Twice"])
        XCTAssertEqual(blocks.count, 2, "the anchor paragraph gets no empty paragraph")
        XCTAssertEqual((blocks.last as? Paragraph)?.inlines.compactMap { ($0 as? TextRun)?.text }.joined(), "Anchor")

        // A positioned area (a shape group) has no RTF form: its text boxes are written one by one at their place in it (.NET cc12610).
        let area = try PositionedArea(width: Length(points: 200), height: Length(points: 100), items: [
            DrawingShape(.textBox, width: Length(points: 80), height: Length(points: 40), content: [Paragraph(TextRun(text: "Left"))],
                         offsetX: Length(points: 0), offsetY: Length(points: 10)),
            DrawingShape(.textBox, width: Length(points: 80), height: Length(points: 40), content: [Paragraph(TextRun(text: "Right"))],
                         offsetX: Length(points: 100), offsetY: Length(points: 10)),
        ], wrap: .square, offsetX: Length(points: 20))
        var grouped: [UInt8] = []
        _ = try RtfDocumentWriter.write(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [area, Paragraph(TextRun(text: "Below"))])]), to: &grouped)
        let boxes = try read(grouped).document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(boxes.map { ($0.content ?? []).compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { ($0 as? TextRun)?.text }.joined() }, ["Left", "Right"])
        XCTAssertTrue(boxes.count == 2 && boxes[1].offsetX?.points == 120 && boxes[1].offsetY?.points == 10, "the text boxes of a positioned area, at their place")
    }

    /// RTF form fields are not written; the value of a text field stays as text, it was dropped (.NET 75c87c9).
    func testWritesTheValueOfATextFormField() throws {
        var output: [UInt8] = []
        _ = try RtfDocumentWriter.write(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            FormField(.text, name: "name", value: "Filled in"), FormField(.checkBox, name: "agree"),
        ])]), to: &output)
        let text = try read(output).document.sections[0].blocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }
        XCTAssertTrue(text.contains("Filled in"), "the value of a text form field: \(text)")
    }

    func testRefusesWhatIsNotRtf() throws {
        for bad in ["hello", "", "{\\rt", "{{"] {
            XCTAssertThrowsError(try read(bad), "not RTF: \(bad)") { error in
                guard case RegletError.validation = error else { return XCTFail("\(error)") }
            }
        }
        XCTAssertThrowsError(try read("{\\rtf1" + String(repeating: "{", count: 5000)), "groups nested too deeply") { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try read(#"{\rtf1}"#).document.sections[0].blocks.count, 1, "an empty document has one empty paragraph")
        XCTAssertEqual(text(try blocks(#"{\rtf1 cut off"#)[0]), "cut off", "a file cut off keeps its text")
    }

    /// Damaged copies of a real file: read, or refused with `RegletError.validation`. Set `RTF_MUTATION_SEEDS` for more
    /// seeds than the 1,500 of the regular run.
    func testSurvivesDamagedFiles() throws {
        let source = try write(RtfChecks.sample())
        let pieces = ["{", "}", "\\", "\\bin999999 ", "\\u-1", "\\'", "\\par", "\\cell", "\\row", "\\nestrow", "\\itap9 ", "\\sect", "{\\*\\", "\\field", "\\pict",
                      "{\\footnote ", "\\ls99 ", "\\trowd", "\\cellx-5"].map { Array($0.utf8) }
        let seeds = Int(ProcessInfo.processInfo.environment["RTF_MUTATION_SEEDS"] ?? "") ?? 1500
        var slowest = 0.0
        for seed in 0..<seeds {
            var random = SeededRandom(seed: UInt64(seed))
            var bytes = source
            for _ in 0..<Int.random(in: 1..<8, using: &random) {
                let at = Int.random(in: 0..<bytes.count, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: bytes[at] = UInt8.random(in: 0...255, using: &random)
                case 1: bytes.removeSubrange(at..<min(at + Int.random(in: 1..<200, using: &random), bytes.count))
                case 2: bytes.insert(contentsOf: pieces[Int.random(in: 0..<pieces.count, using: &random)], at: at)
                default: bytes.removeSubrange(at...)
                }
                if bytes.isEmpty { break }
            }

            let start = Date()
            do {
                _ = try read(bytes)
            } catch RegletError.validation {
            } catch {
                XCTFail("damaged file, seed \(seed): \(error)")
            }
            let elapsed = Date().timeIntervalSince(start)
            slowest = max(slowest, elapsed)
            // 2 s in .NET; the Debug build is several times slower.
            XCTAssertLessThan(elapsed, 6, "damaged file, seed \(seed)")
        }
        print("RTF read: \(seeds) damaged files, the slowest in \(Int(slowest * 1000)) ms.")
    }

    func testReadsLibreOfficeRtf() throws {
        guard FileManager.default.fileExists(atPath: RtfChecks.soffice) else {
            throw XCTSkip("LibreOffice is not installed; its RTF is not checked.")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-rtf-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("sample.docx")
        try DocumentWriter.write(try RtfChecks.sample(), toFile: source.path)
        try run(RtfChecks.soffice, ["--headless", "-env:UserInstallation=file://\(work.path)/profile", "--convert-to", "rtf", "--outdir", work.path, source.path])

        // LibreOffice's RTF export leaves out \trhdr (its DOCX keeps the header row).
        try RtfChecks.checkSample(try DocumentReader.read(work.appendingPathComponent("sample.rtf").path).document, "LibreOffice's RTF", headerRow: false)
    }

    func testReadsTextEditRtf() throws {
        let textutil = "/usr/bin/textutil"
        guard FileManager.default.fileExists(atPath: textutil) else { throw XCTSkip("textutil is not available; macOS's RTF is not checked.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-rtf-mac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("sample.docx")
        try DocumentWriter.write(try RtfChecks.sample(), toFile: source.path)
        let target = work.appendingPathComponent("sample.rtf")
        try run(textutil, ["-convert", "rtf", "-output", target.path, source.path])

        let document = try DocumentReader.read(target.path).document
        let blocks = document.sections.flatMap(\.blocks)
        XCTAssertTrue(blocks.contains { text($0) == "Report title" }, "macOS: the heading's text")
        let runs = blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { $0 as? TextRun }
        XCTAssertTrue(runs.contains { $0.text == "bold" && $0.bold == true } && runs.contains { $0.text.contains(RtfChecks.unicode) }, "macOS: bold and Unicode")
        XCTAssertTrue(blocks.contains { ($0 as? TableBlock).map { $0.rows.count >= 3 } ?? false }, "macOS: the table")
        XCTAssertTrue(blocks.contains { $0 is ListBlock }, "macOS: the list")
    }

    func testReadsLargeDocuments() throws {
        let paragraphs: [Block] = (0..<200_000).map { Paragraph(TextRun(text: "Paragraph \($0)")) }
        let rows = try (0..<20_000).map { try TableRow(cells: [TableCell("a\($0)"), TableCell("b\($0)")]) }
        for (name, document, count) in [
            ("200,000 paragraphs", try PortableDocument(DocumentMetadata(), Section(blocks: paragraphs)), 200_000),
            ("20,000 rows", try PortableDocument(DocumentMetadata(), Section(try TableBlock(rows: rows))), 1),
        ] {
            let bytes = try write(document)
            let start = Date()
            let read = try self.read(bytes).document
            let elapsed = Date().timeIntervalSince(start)
            print("RTF read: \(name) in \(Int(elapsed * 1000)) ms.")
            // 20 s in .NET; the Debug build is several times slower.
            XCTAssertLessThan(elapsed, 60, name + " read in time")
            XCTAssertEqual(read.sections[0].blocks.count, count, name + ": every block")
        }
    }

    /// The findings of the phase audit, each with its case.
    func testKeepsAuditCases() throws {
        func refused(_ rtf: String, _ what: String) {
            let start = Date()
            var refused = false
            do {
                _ = try read(rtf)
            } catch RegletError.validation {
                refused = true
            } catch {
                XCTFail("\(what): \(error)")
            }
            let elapsed = Date().timeIntervalSince(start)
            // 10 s in .NET. The Debug build is several times slower, and the Linux CI runner about five times slower than a
            // Mac: "deep nested cells" (a million tables up to the cell limit, linear) took 6 s here and 30.1 s there.
            XCTAssertTrue(refused && elapsed < 60, "\(what): refused in \(Int(elapsed * 1000)) ms")
        }

        // Row definitions with thousands of edges made every row that wide, unbounded by the cell limit.
        refused(#"{\rtf1\trowd"# + String(repeating: #"\cellx1"#, count: 8000) + String(repeating: #"\pard\intbl a\cell\row"#, count: 1100) + "}", "wide row definitions")
        refused(#"{\rtf1"# + String(repeating: #"\pard\intbl\itap64 a\nestcell\nestrow\pard\par"#, count: 20000) + "}", "deep nested cells")
        refused(#"{\rtf1"# + String(repeating: #"\page"#, count: 1_100_000) + "}", "page breaks beyond the block limit")

        // Every \tx copied the tab stops before it.
        let start = Date()
        let tabs = try paragraph(try blocks(#"{\rtf1\pard"# + String(repeating: #"\tx1"#, count: 40000) + #" x\par}"#)[0]).style.tabStops
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(tabs?.count == 64 && elapsed < 6, "tab stops: \(tabs?.count ?? 0) in \(Int(elapsed * 1000)) ms")

        // A group inside a style or font entry (Word's \keycode, \panose) started a new entry.
        let styled = try blocks(#"{\rtf1{\stylesheet{\ql Normal;}{\s1\outlinelevel0\sbasedon0{\*\keycode \shift\ctrl 1}heading 1;}}\pard\plain\ql Normal body text\par\pard\s1 Title\par}"#)
        XCTAssertTrue(styled.count == 2 && styled[0] is Paragraph && (styled[1] as? Heading)?.level == .level1, "a style with a keyboard shortcut: \(styled)")
        let font = try read(#"{\rtf1{\fonttbl{\f0 Arial;}{\f35\fnil\fcharset128{\*\panose 02020609040205080304}\'82\'6c\'82\'72 \'96\'be\'92\'a9;}}\pard\f35 \'82\'a0\par}"#).document
        let runs = try paragraph(font.sections[0].blocks[0]).inlines.compactMap { $0 as? TextRun }
        if Self.shiftJIS {
            XCTAssertTrue(runs.count == 1 && runs[0].text == "あ" && runs[0].fontFamily == "ＭＳ 明朝", "a font entry with a panose group: \(runs.map { "\($0.text) \($0.fontFamily ?? "")" })")
        }
        // The same with a single-byte code page, which every platform reads.
        let cyrillic = try read(#"{\rtf1{\fonttbl{\f0 Arial;}{\f1\fnil\fcharset204{\*\panose 020b0604020202020204}Arial \'ca\'e8\'f0;}}\pard\f1 \'cf\'f0\'e8\par}"#).document
        let cyrillicRuns = try paragraph(cyrillic.sections[0].blocks[0]).inlines.compactMap { $0 as? TextRun }
        XCTAssertTrue(cyrillicRuns.count == 1 && cyrillicRuns[0].text == "При" && cyrillicRuns[0].fontFamily == "Arial Кир", "a Cyrillic font entry with a panose group: \(cyrillicRuns.map { "\($0.text) \($0.fontFamily ?? "")" })")

        // One value the model refuses rejected the whole document.
        let odd = try read(#"{\rtf1\sectd\cols16 {\xe {\v :sub}}{\xe a\tab b}\pard\sb-120 x\par}"#).document
        XCTAssertTrue(try odd.sections[0].textColumns == 12 && paragraph(odd.sections[0].blocks[0]).style.spaceBefore == nil,
                      "16 columns, negative space before, odd index entries")

        // A picture in a field result (INCLUDEPICTURE) was replaced by the field's text.
        let included = try paragraph(try blocks(#"{\rtf1{\field{\*\fldinst INCLUDEPICTURE "x.png" \\* MERGEFORMAT}{\fldrslt {\pict\pngblip "# + Self.hex(Self.png(2, 2, 1)) + #"}}}\par}"#)[0]).inlines
        XCTAssertTrue(included.contains { $0 is InlineImage }, "the picture of INCLUDEPICTURE")
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
}

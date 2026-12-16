import RegletCore

/// The Word style id and display name of a model style name. Most names come from Word (ids such as "BodyText" or
/// "a6") and are kept as they are. Names read from ODT are ODF-encoded ("Text_20_body": _20_ is a space) and
/// LibreOffice gives some of Word's built-in styles names of its own ("Text body", "Quotations", "Contents 1"): those
/// become Word's built-in style, so Word and other editors treat them as theirs, and any other encoded name becomes an
/// id of its letters and digits with the decoded name as its display name. A name that could be a Word id (one word,
/// nothing encoded: "Quotations", "Footnote") is taken as LibreOffice's only while a document read from ODT is written
/// (`with(_:_:)`); in any other document it is a style of its own and keeps its id.
enum DocxStyleNames {
    // Whether the document being written in this task has ODT style names (the writers set it for one write; .NET
    // keeps it in a thread-static field).
    @TaskLocal private static var odf = false

    // LibreOffice's names (decoded) for styles Word has built in: Word's id and name.
    private static let libreOffice: [String: (id: String, name: String)] = [
        "Text body": ("BodyText", "Body Text"),
        "Body Text": ("BodyText", "Body Text"),
        "Quotations": ("Quote", "Quote"),
        "Contents Heading": ("TOCHeading", "TOC Heading"),
        "List Paragraph": ("ListParagraph", "List Paragraph"),
        "Header": ("Header", "header"),
        "Footer": ("Footer", "footer"),
        "Footnote": ("FootnoteText", "footnote text"),
        "Endnote": ("EndnoteText", "endnote text"),
        "Caption": ("Caption", "caption"),
        "Title": ("Title", "Title"),
        "Subtitle": ("Subtitle", "Subtitle"),
        "Strong Emphasis": ("Strong", "Strong"),
        "Emphasis": ("Emphasis", "Emphasis"),
        "Internet link": ("Hyperlink", "Hyperlink"),
    ]

    // Word's built-in ids whose display name is not the id ("toc 1" and "heading 1" are lower case in Word).
    private static let wordNames: [String: String] = [
        "BodyText": "Body Text",
        "BodyText2": "Body Text 2",
        "BodyText3": "Body Text 3",
        "BodyTextIndent": "Body Text Indent",
        "BlockText": "Block Text",
        "PlainText": "Plain Text",
        "ListParagraph": "List Paragraph",
        "NoSpacing": "No Spacing",
        "IntenseQuote": "Intense Quote",
        "TOCHeading": "TOC Heading",
        "FootnoteText": "footnote text",
        "EndnoteText": "endnote text",
        "Header": "header",
        "Footer": "footer",
        "Caption": "caption",
    ]

    /// Runs `body` with the style names of `document` taken as ODT's or Word's: the DOCX writers call it once per
    /// write.
    static func with<T>(_ document: PortableDocument, _ body: () throws -> T) rethrows -> T {
        try $odf.withValue(document.odfStyleNames, operation: body)
    }

    /// The Word style id of a model style name.
    static func id(_ name: String) -> String {
        let decoded = decode(name)
        if let known = known(name, decoded) { return known.id }
        if let level = contentsLevel(decoded) { return "TOC" + level }
        if decoded == name, !name.contains(" ") { return name }
        let id = String(String.UnicodeScalarView(decoded.unicodeScalars.filter(isLetterOrDigit)))
        return id.isEmpty ? name : id
    }

    /// The display name (w:name) of a model style name.
    static func name(_ name: String) -> String {
        let decoded = decode(name)
        if let known = known(name, decoded) { return known.name }
        if let level = contentsLevel(decoded) { return "toc " + level }
        if name.count == 4, name.hasPrefix("TOC"), let last = name.last, ("1"..."9").contains(last) { return "toc " + String(last) }
        return wordNames[name] ?? decoded
    }

    /// Word's id and name for LibreOffice's name of a built-in style: for a name that cannot be a Word id (encoded, or
    /// with a space) always, for any other only in a document read from ODT.
    private static func known(_ name: String, _ decoded: String) -> (id: String, name: String)? {
        guard odf || decoded != name || name.contains(" ") else { return nil }
        return libreOffice[decoded]
    }

    /// The level of a name "Contents 1" … "Contents 9", or nil.
    private static func contentsLevel(_ name: String) -> String? {
        guard name.count == 10, name.hasPrefix("Contents "), let last = name.last, ("1"..."9").contains(last) else { return nil }
        return String(last)
    }

    /// Letters and decimal digits, as .NET's `char.IsLetterOrDigit`.
    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }

    /// An ODF-encoded name decoded: _20_ is a space, _xx_ the character with that hexadecimal code (2 to 4 digits; a lone
    /// surrogate, no character, stays encoded).
    static func decode(_ name: String) -> String {
        guard name.contains("_") else { return name }
        let units = Array(name.utf16)
        func hex(_ unit: UInt16) -> UInt16? {
            switch unit {
            case 0x30...0x39: return unit - 0x30
            case 0x41...0x46: return unit - 0x41 + 10
            case 0x61...0x66: return unit - 0x61 + 10
            default: return nil
            }
        }
        var result: [UInt16] = []
        var index = 0
        while index < units.count {
            if units[index] == 0x5F {
                var digits = 0
                while digits < 4, index + 1 + digits < units.count, hex(units[index + 1 + digits]) != nil { digits += 1 }
                // (as the regular expression _([0-9A-Fa-f]{2,4})_: the most digits that a closing _ follows)
                if let count = stride(from: digits, through: 2, by: -1).first(where: { index + 1 + $0 < units.count && units[index + 1 + $0] == 0x5F }) {
                    // A lone surrogate is no character: it stays encoded (.NET likewise).
                    let decoded = units[(index + 1)...(index + count)].reduce(0) { $0 * 16 + hex($1)! }
                    if (0xD800...0xDFFF).contains(decoded) { result += units[index...(index + count + 1)] } else { result.append(decoded) }
                    index += count + 2
                    continue
                }
            }
            result.append(units[index])
            index += 1
        }
        return String(decoding: result, as: UTF16.self)
    }
}

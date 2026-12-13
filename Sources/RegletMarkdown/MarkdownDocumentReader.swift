import Foundation
import RegletCore
import RegletHtml

/// Reads Markdown into the content model (ADR-0053): CommonMark 0.31.2 with the GFM tables, strikethrough, task list and
/// autolink extensions. The Markdown is turned into HTML and read by the HTML reader, so both map alike: a thematic break
/// is a page break, a task list item starts with ☐ or ☑, images are read from `data:` URIs only (nothing is fetched), raw
/// HTML is read as the HTML reader reads it.
public enum MarkdownDocumentReader {
    /// Reads the Markdown bytes.
    public static func read(_ input: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ReadResult {
        try ReaderGuard.run("Markdown") {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            var warnings: [ReadWarning] = []
            let markdown = PlainText.decode(input, "Markdown", &warnings)
            let html = try toHtml(Array(markdown.utf16), forReading: true, isCancelled: isCancelled)
            let root = try HtmlParser.parse("<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>" + html + "</body></html>")
            let htmlWarnings = HtmlWarnings()
            try HtmlStylesheet.apply(root, warn: { htmlWarnings.add($0) }, isCancelled: isCancelled)
            let result = try HtmlConverter(htmlWarnings, isCancelled).convert(root)

            // The HTML reader's findings are about the Markdown the user wrote.
            warnings += result.warnings.map { warning in
                warning.message.hasPrefix("HTML: ") ? ReadWarning("Markdown: " + warning.message.dropFirst(6)) : warning
            }
            return ReadResult(document: result.document, warnings: warnings)
        }
    }

    /// Markdown as HTML, as the CommonMark reference renderer writes it, without GFM's extended autolinks (for the spec
    /// tests).
    static func toHtml(_ markdown: String) throws -> String {
        try toHtml(Array(markdown.utf16), forReading: false, isCancelled: { false })
    }

    static func toHtml(_ markdown: Utf16, forReading: Bool, isCancelled: @escaping () -> Bool) throws -> String {
        if markdown.count > ReaderGuard.maxTextLength {
            throw RegletError.validation("The Markdown document is too long.")
        }
        let tree = try MarkdownBlockParser.parse(markdown, autolinks: forReading, isCancelled: isCancelled)
        return withExtendedLifetime(tree.owner) { MarkdownHtml.render(tree.root, forReading: forReading) }
    }
}

/// The character set of a text file: a byte order mark, else UTF-8, else Windows-1252.
enum PlainText {
    static func decode(_ bytes: [UInt8], _ format: String, _ warnings: inout [ReadWarning]) -> String {
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            return String(decoding: bytes[3...], as: UTF8.self)
        }
        if bytes.count >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF)) {
            let bigEndian = bytes[0] == 0xFE
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var i = 2
            while i + 1 < bytes.count {
                units.append(bigEndian ? UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]) : UInt16(bytes[i + 1]) << 8 | UInt16(bytes[i]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        if let text = String(validatingUTF8CString: bytes) { return text }
        warnings.append(ReadWarning("\(format): the file is not UTF-8; it is read as Windows-1252."))
        return HtmlEncoding.windows1252(bytes)
    }
}

private extension String {
    /// The bytes as UTF-8 when they are valid UTF-8 (a NUL is a character, not an end).
    init?(validatingUTF8CString bytes: [UInt8]) {
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        var scalars = String.UnicodeScalarView()
        loop: while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar): scalars.append(scalar)
            case .emptyInput: break loop
            case .error: return nil
            }
        }
        self = String(scalars)
    }
}

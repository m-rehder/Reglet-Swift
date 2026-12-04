import Foundation
import RegletCore

extension HtmlDocumentReader {
    /// Writes HTML as XHTML, so an XML parser reads it (ADR-0050): the tree as a browser builds it (implied end tags,
    /// void elements such as `<meta>` or `<br>`, unquoted attributes, any case) in XML syntax with lowercase names,
    /// under `<!DOCTYPE html>`, with one `html` root. Comments, scripts and processing instructions are left out, and so
    /// are tags and attributes whose names XML cannot take (their content stays). The text and the style sheets are kept.
    /// - Throws: `RegletError` when the HTML has too many elements.
    public static func toXhtml(_ html: String) throws -> String {
        try HtmlXhtml.write(html)
    }

    /// Writes HTML bytes as XHTML (see `toXhtml(_:)` for a string), read in their character set as the reader reads
    /// them: a byte order mark, else the `charset` of a meta tag (Windows-1252, ISO-8859-1, UTF-16), else UTF-8. The
    /// XHTML is text, so its meta tags name UTF-8, the encoding it is saved in.
    public static func toXhtml(_ html: [UInt8]) throws -> String {
        try HtmlXhtml.write(HtmlEncoding.decode(html) { _ in }, utf8: true)
    }
}

/// Writes the tree of the tolerant parser in XML syntax (ADR-0050).
enum HtmlXhtml {
    static func write(_ html: String, utf8: Bool = false) throws -> String {
        let root = try HtmlParser.parse(html)
        if utf8 { markUtf8(root) }
        var output = "<!DOCTYPE html>\n"
        // XML has one root: what stands beside the html element (text after </html>, a fragment) goes into the body, as
        // a browser puts it there.
        let document = root.children.first { $0.name == "html" }
        let stray = root.children.filter { $0 !== document && !($0.isText && HtmlStyles.trim($0.text).isEmpty) }
        guard let document else {
            output += "<html><body>"
            for child in stray { write(child, &output, raw: false) }
            return output + "</body></html>"
        }
        let target = document.children.first { $0.name == "body" } ?? document
        for child in stray { target.append(child) }
        write(document, &output, raw: false)
        return output
    }

    /// The meta tags name UTF-8 (`charset`, or the `charset` in a content type), as the text is saved.
    private static func markUtf8(_ root: HtmlNode) {
        var stack = [root]
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children)
            guard node.name == "meta" else { continue }
            if node.attribute("charset") != nil { node.attributes["charset"] = "utf-8" }
            if let content = node.attribute("content"), content.range(of: "charset", options: .caseInsensitive) != nil,
               let regex = try? NSRegularExpression(pattern: "charset\\s*=\\s*[^;\\s\"']+", options: .caseInsensitive) {
                node.attributes["content"] = regex.stringByReplacingMatches(
                    in: content, range: NSRange(content.startIndex..., in: content), withTemplate: "charset=utf-8")
            }
        }
    }

    // Recursion is bounded by the parser's depth limit (256).
    private static func write(_ node: HtmlNode, _ output: inout String, raw: Bool) {
        guard let name = node.name else {
            escape(node.text, &output, attribute: false, raw: raw)
            return
        }
        if name == "script" { return } // a template runs no script, and its content is not kept by the parser

        // A name XML cannot take (o:p from Word, a prefix without a namespace) keeps its content and loses the tag.
        let valid = isName(name)
        if valid {
            output += "<" + name
            for attribute in node.attributeOrder where isName(attribute) && attribute != "xmlns" { // no namespace, as templates are written
                output += " " + attribute + "=\""
                escape(node.attributes[attribute] ?? "", &output, attribute: true, raw: false)
                output += "\""
            }
            if HtmlParser.void.contains(name) {
                output += " />"
                return
            }
            output += ">"
        }
        for child in node.children { write(child, &output, raw: raw || name == "style") }
        if valid { output += "</" + name + ">" }
    }

    /// An XML name without a colon (`XmlConvert.VerifyNCName`).
    private static func isName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || first.properties.isAlphabetic else { return false }
        return name.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || "-_.".unicodeScalars.contains($0) }
    }

    /// Escapes for XML and leaves out characters XML does not allow. In a style sheet `>` stays as it is: it is the
    /// child combinator, and XML needs only `<` and `&` escaped.
    private static func escape(_ text: String, _ output: inout String, attribute: Bool, raw: Bool) {
        var previous: (Unicode.Scalar?, Unicode.Scalar?) = (nil, nil)
        for scalar in text.unicodeScalars {
            defer { previous = (previous.1, scalar) }
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            // In a style sheet > stays raw (the child combinator), but "]]>" may not stand in XML text.
            case ">" where !raw || (previous.0 == "]" && previous.1 == "]"): output += "&gt;"
            case "\"" where attribute: output += "&quot;"
            case "\t" where attribute, "\n" where attribute, "\r" where attribute: output += "&#\(scalar.value);"
            default:
                let v = scalar.value
                if v == 0x9 || v == 0xA || v == 0xD || (v >= 0x20 && v <= 0xD7FF) || (v >= 0xE000 && v <= 0xFFFD) || v >= 0x10000 {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
    }
}

import Foundation
import RegletCore
import RegletXml

/// Comments in ODT (ADR-0026): `office:annotation` at the start of the range and `office:annotation-end` at its
/// end; a reply is an annotation that names its parent in `loext:parent-name`, the done flag is
/// `loext:resolved` (LibreOffice 7.x writes and reads both).
enum OdtComments {
    private static let loext = "urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0"
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let dc = OdtNamespaces.dublinCore
    private static let meta = OdtNamespaces.meta

    /// A comment read from ODT; a reply shares the anchor of its parent and adds none.
    struct Entry {
        let comment: Comment
        let isReply: Bool
    }

    /// The comments of a document by their `office:annotation` element and by their name.
    struct Comments {
        var byElement: [ObjectIdentifier: Entry] = [:]
        var byName: [String: Entry] = [:]
        static let empty = Comments()
    }

    /// Gives every comment of the body its annotation name (a comment first, then its replies).
    static func prepare(_ styles: OdtParagraphStyles, _ info: CommentScan.Info) {
        // Not the "__Annotation__N_hash" names of LibreOffice, so they cannot clash with preserved source annotations.
        var next = 0
        for comment in info.body {
            styles.commentNames[ObjectIdentifier(comment)] = "__Annotation__pd\(next)"
            next += 1
            for reply in comment.replies {
                styles.commentNames[ObjectIdentifier(reply)] = "__Annotation__pd\(next)"
                next += 1
            }
        }
        styles.commentEnded = info.endedIds
    }

    /// Writes the start of a commented range (a point comment has no end).
    static func writeStart(
        _ writer: XmlWriter, _ comment: Comment, _ styles: OdtParagraphStyles, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        guard let name = styles.commentNames[ObjectIdentifier(comment)] else { return }
        // The order LibreOffice writes: the replies, then the comment they belong to.
        for reply in comment.replies {
            try writeAnnotation(writer, reply, styles.commentNames[ObjectIdentifier(reply)]!, parentName: name, xmlBehavior)
        }
        try writeAnnotation(writer, comment, name, parentName: nil, xmlBehavior)
        if styles.commentEnded.contains(comment.id) {
            styles.openComments[comment.id] = comment
        }
    }

    /// Writes the end of a commented range.
    static func writeEnd(
        _ writer: XmlWriter, _ end: CommentEnd, _ styles: OdtParagraphStyles, _ handler: UnsupportedFeatureHandler?
    ) throws {
        guard let comment = styles.openComments.removeValue(forKey: end.id) else {
            try handler?.report("ODT: the end of the comment \(end.id) has no start; it is omitted.")
            return
        }
        for each in [comment] + comment.replies {
            writer.startElement("office", "annotation-end", office)
            writer.attribute("office", "name", office, styles.commentNames[ObjectIdentifier(each)]!)
            writer.endElement()
        }
    }

    private static func writeAnnotation(
        _ writer: XmlWriter, _ comment: Comment, _ name: String, parentName: String?,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("office", "annotation", office)
        writer.attribute("office", "name", office, name)
        if let parentName {
            writer.attribute("loext", "parent-name", loext, parentName)
        }
        if comment.resolved {
            writer.attribute("loext", "resolved", loext, "true")
        }
        writer.element("dc", "creator", dc, try XmlText.clean(comment.author, xmlBehavior))
        if let date = comment.date {
            writer.element("dc", "date", dc, timestamp(date))
        }
        if let initials = comment.initials, !initials.isEmpty {
            writer.element("meta", "creator-initials", meta, try XmlText.clean(initials, xmlBehavior))
        }
        for paragraph in comment.paragraphs {
            writer.startElement("text", "p", text)
            try OdtContentWriter.writeText(writer, paragraph, xmlBehavior)
            writer.endElement()
        }
        writer.endElement()
    }

    static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d",
            parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
    }

    /// Reads every `office:annotation` of `content.xml` (ids by position), so a reply written before its parent
    /// (LibreOffice does) still finds it.
    static func read(_ content: XmlElement, warn: (String) -> Void) -> Comments {
        let annotations = content.descendants(office, "annotation")
        if annotations.isEmpty { return .empty }

        func nameOf(_ element: XmlElement) -> String? { element.attribute(office, "name") }
        func parentOf(_ element: XmlElement) -> String? { element.attribute(loext, "parent-name") }

        var names: [String: XmlElement] = [:]
        for element in annotations where parentOf(element) == nil {
            if let name = nameOf(element), names[name] == nil { names[name] = element }
        }
        var ids: [ObjectIdentifier: Int] = [:]
        for (index, element) in annotations.enumerated() { ids[ObjectIdentifier(element)] = index }

        func build(_ element: XmlElement, replies: [Comment]) -> Comment? {
            let author = element.firstElement(dc, "creator")?.allText.trimmingCharacters(in: .whitespacesAndNewlines)
            var paragraphs = element.elements(text, "p").map(readText)
            if paragraphs.isEmpty { paragraphs.append("") }
            let known: [(String, String)] = [(dc, "creator"), (dc, "date"), (meta, "creator-initials"),
                                             (meta, "date-string"), (loext, "sender-initials"), (text, "p")]
            if element.elements.contains(where: { child in
                !known.contains { $0.0 == child.name.namespace && $0.1 == child.name.localName }
            }) {
                warn("ODT: a list, table or other content in the comment by '\(author ?? "")' is not mapped.")
            }
            let initials = element.firstElement(meta, "creator-initials")?.allText
                ?? element.firstElement(loext, "sender-initials")?.allText
            return try? Comment(
                id: ids[ObjectIdentifier(element)]!,
                author: (author ?? "").isEmpty ? "Unknown" : author!,
                paragraphs: paragraphs,
                initials: (initials ?? "").isEmpty ? nil : initials,
                // LibreOffice writes 0000-00-00T00:00:00 for an unknown date; that does not parse and stays nil.
                date: element.firstElement(dc, "date").flatMap { parseDate($0.allText) },
                resolved: element.attribute(loext, "resolved") == "true",
                replies: replies)
        }

        var result = Comments()
        var replyLists: [ObjectIdentifier: [Comment]] = [:]
        for element in annotations {
            guard let parent = parentOf(element), let parentElement = names[parent],
                  let reply = build(element, replies: []) else { continue }
            replyLists[ObjectIdentifier(parentElement), default: []].append(reply)
            let entry = Entry(comment: reply, isReply: true)
            result.byElement[ObjectIdentifier(element)] = entry
            if let name = nameOf(element) { result.byName[name] = entry }
        }
        for element in annotations where result.byElement[ObjectIdentifier(element)] == nil {
            guard let comment = build(element, replies: replyLists[ObjectIdentifier(element)] ?? []) else { continue }
            let entry = Entry(comment: comment, isReply: false)
            result.byElement[ObjectIdentifier(element)] = entry
            if let name = nameOf(element) { result.byName[name] = entry }
        }
        return result
    }

    static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: trimmed) { return date }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd"] {
            local.dateFormat = format
            if let date = local.date(from: trimmed), !trimmed.hasPrefix("0000") { return date }
        }
        return nil
    }

    private static func readText(_ paragraph: XmlElement) -> String {
        var result = ""
        func append(_ nodes: [XmlNode]) {
            for node in nodes {
                switch node {
                case let .text(value): result += value
                case let .element(element):
                    if element.name.namespace == text {
                        switch element.name.localName {
                        case "tab": result += "\t"
                        case "line-break": result += "\n"
                        case "s":
                            let count = Int(element.attribute(text, "c") ?? "") ?? 1
                            result += String(repeating: " ", count: max(1, count))
                        default: append(element.children)
                        }
                    } else {
                        append(element.children)
                    }
                }
            }
        }
        append(paragraph.children)
        return result
    }
}

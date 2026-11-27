import Foundation
import RegletCore
import RegletXml

/// Comments in DOCX (ADR-0026): the anchors in the body, `word/comments.xml` and, for replies and the "done"
/// flag, `word/commentsExtended.xml`.
enum DocxComments {
    private static let word2012Namespace = "http://schemas.microsoft.com/office/word/2012/wordml"
    private static let wml = DocxConstants.wordprocessingML

    /// A comment read from DOCX; a reply shares the anchor of its parent and adds none.
    struct Entry {
        let comment: Comment
        let isReply: Bool
    }

    /// Gives every comment of the body its id in the comments part (a parent first, then its replies).
    static func prepare(_ context: DocxWriteContext, _ info: CommentScan.Info) {
        var next = 0
        for comment in info.body {
            context.commentWordIds[ObjectIdentifier(comment)] = next
            next += 1
            for reply in comment.replies {
                context.commentWordIds[ObjectIdentifier(reply)] = next
                next += 1
            }
        }
        context.commentEnded = info.endedIds
    }

    private static func thread(_ comment: Comment) -> [Comment] { [comment] + comment.replies }

    /// Writes the start of a commented range (a point comment is closed right away).
    static func writeStart(_ writer: XmlWriter, _ comment: Comment, _ context: DocxWriteContext) {
        guard context.commentWordIds[ObjectIdentifier(comment)] != nil else { return }
        for each in thread(comment) {
            writer.startElement("w", "commentRangeStart", wml)
            writeId(writer, context.commentWordIds[ObjectIdentifier(each)]!)
            writer.endElement()
        }
        if context.commentEnded.contains(comment.id) {
            context.openComments[comment.id] = comment
        } else {
            writeClose(writer, comment, context)
        }
    }

    /// Writes the end of a commented range.
    static func writeEnd(_ writer: XmlWriter, _ end: CommentEnd, _ context: DocxWriteContext) throws {
        guard let comment = context.openComments.removeValue(forKey: end.id) else {
            try context.handler.report("DOCX: the end of the comment \(end.id) has no start; it is omitted.")
            return
        }
        writeClose(writer, comment, context)
    }

    private static func writeClose(_ writer: XmlWriter, _ comment: Comment, _ context: DocxWriteContext) {
        for each in thread(comment) {
            let id = context.commentWordIds[ObjectIdentifier(each)]!
            writer.startElement("w", "commentRangeEnd", wml)
            writeId(writer, id)
            writer.endElement()
            writer.startElement("w", "r", wml)
            writer.startElement("w", "commentReference", wml)
            writeId(writer, id)
            writer.endElement()
            writer.endElement()
        }
    }

    private static func writeId(_ writer: XmlWriter, _ id: Int) {
        writer.attribute("w", "id", wml, String(id))
    }

    private static func paraId(_ index: Int) -> String {
        String(format: "%08X", 0x1000_0000 + index * 0x101)
    }

    /// Writes `word/comments.xml`.
    static func writeCommentsPart(_ writer: XmlWriter, _ context: DocxWriteContext, _ comments: [Comment]) throws {
        writer.startElement("w", "comments", wml)
        DocxConstants.writeCompatibilityNamespaces(writer)
        for comment in comments.flatMap(thread) {
            let id = context.commentWordIds[ObjectIdentifier(comment)]!
            writer.startElement("w", "comment", wml)
            writeId(writer, id)
            writer.attribute("w", "author", wml, try XmlText.clean(comment.author, context.xmlBehavior))
            if let date = comment.date {
                writer.attribute("w", "date", wml, DocxDates.utcTimestamp(date))
            }
            if let initials = comment.initials, !initials.isEmpty {
                writer.attribute("w", "initials", wml, try XmlText.clean(initials, context.xmlBehavior))
            }
            for (index, paragraph) in comment.paragraphs.enumerated() {
                writer.startElement("w", "p", wml)
                if index == comment.paragraphs.count - 1 {
                    // commentsExtended.xml points at the last paragraph of a comment.
                    writer.attribute("w14", "paraId", DocxFormControls.word2010Namespace, paraId(id))
                }
                if index == 0 {
                    writer.startElement("w", "r", wml)
                    writer.startElement("w", "annotationRef", wml)
                    writer.endElement()
                    writer.endElement()
                }
                try writeText(writer, try XmlText.clean(paragraph, context.xmlBehavior))
                writer.endElement()
            }
            writer.endElement()
        }
        writer.endElement()
    }

    private static func writeText(_ writer: XmlWriter, _ text: String) throws {
        var current = ""
        func flush() {
            guard !current.isEmpty else { return }
            writer.startElement("w", "r", wml)
            writer.startElement("w", "t", wml)
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(current)
            writer.endElement()
            writer.endElement()
            current = ""
        }
        for character in text {
            if character == "\n" || character == "\t" {
                flush()
                writer.startElement("w", "r", wml)
                writer.startElement("w", character == "\n" ? "br" : "tab", wml)
                writer.endElement()
                writer.endElement()
            } else {
                current.append(character)
            }
        }
        flush()
    }

    /// Whether replies or "done" flags need `word/commentsExtended.xml`.
    static func needsExtended(_ comments: [Comment]) -> Bool {
        comments.contains { $0.resolved || !$0.replies.isEmpty }
    }

    /// Writes `word/commentsExtended.xml`.
    static func writeExtendedPart(_ writer: XmlWriter, _ context: DocxWriteContext, _ comments: [Comment]) {
        writer.startElement("w15", "commentsEx", word2012Namespace)
        for parent in comments {
            for comment in thread(parent) {
                writer.startElement("w15", "commentEx", word2012Namespace)
                writer.attribute("w15", "paraId", word2012Namespace, paraId(context.commentWordIds[ObjectIdentifier(comment)]!))
                if comment !== parent {
                    writer.attribute("w15", "paraIdParent", word2012Namespace, paraId(context.commentWordIds[ObjectIdentifier(parent)]!))
                }
                writer.attribute("w15", "done", word2012Namespace, comment.resolved ? "1" : "0")
                writer.endElement()
            }
        }
        writer.endElement()
    }

    /// Reads `word/comments.xml` (and the replies and "done" flags of `word/commentsExtended.xml`).
    /// - Returns: The comments by their id in the file.
    static func read(_ comments: XmlElement?, _ extended: XmlElement?, warn: (String) -> Void) -> [String: Entry] {
        var result: [String: Entry] = [:]
        guard let comments else { return result }
        let w14 = DocxFormControls.word2010Namespace

        var links: [String: XmlElement] = [:]
        for element in extended?.elements(word2012Namespace, "commentEx") ?? [] {
            if let id = element.attribute(word2012Namespace, "paraId")?.lowercased(), links[id] == nil { links[id] = element }
        }

        struct Raw {
            let key: String
            let id: Int
            let element: XmlElement
            let parentParaId: String?
            let done: Bool
        }
        var raw: [Raw] = []
        for element in comments.elements(wml, "comment") {
            guard let key = element.attribute(wml, "id"), let id = Int(key), id >= 0 else { continue }
            let lastPara = element.elements(wml, "p").last?.attribute(w14, "paraId")
            let link = lastPara.flatMap { links[$0.lowercased()] }
            let done = ["1", "true"].contains(link?.attribute(word2012Namespace, "done") ?? "")
            raw.append(Raw(key: key, id: id, element: element, parentParaId: link?.attribute(word2012Namespace, "paraIdParent"), done: done))
        }

        func build(_ item: Raw, replies: [Comment]) -> Comment? {
            let element = item.element
            let author = element.attribute(wml, "author")
            var paragraphs = element.elements(wml, "p").map(readText)
            if paragraphs.isEmpty { paragraphs.append("") }
            let descendants = element.descendants()
            if descendants.contains(where: { $0.name.namespace == wml && ["drawing", "tbl", "pict"].contains($0.name.localName) }) {
                warn("DOCX: a picture or table in the comment by '\(author ?? "")' is not mapped.")
            } else if descendants.contains(where: { $0.name.namespace == wml && ["b", "i", "u"].contains($0.name.localName) }) {
                warn("DOCX: the character formatting in the comment by '\(author ?? "")' is not mapped.")
            }
            let initials = element.attribute(wml, "initials")
            return try? Comment(
                id: item.id,
                author: (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Unknown" : author!,
                paragraphs: paragraphs,
                initials: (initials ?? "").isEmpty ? nil : initials,
                date: element.attribute(wml, "date").flatMap(DocxDocumentReader.parseDate),
                resolved: item.done,
                replies: replies)
        }

        // A parent is addressed by the paraId of its last paragraph; a reply points at it.
        func paraIdOf(_ element: XmlElement) -> String? { element.elements(wml, "p").last?.attribute(w14, "paraId") }
        var parents: [String: String] = [:]
        for item in raw where item.parentParaId == nil {
            if let id = paraIdOf(item.element)?.lowercased(), parents[id] == nil { parents[id] = item.key }
        }

        var repliesByParent: [String: [Comment]] = [:]
        var replyKeys = Set<String>()
        for item in raw where item.parentParaId != nil {
            guard let parentKey = parents[item.parentParaId!.lowercased()], parentKey != item.key,
                  let reply = build(item, replies: []) else { continue }
            repliesByParent[parentKey, default: []].append(reply)
            result[item.key] = Entry(comment: reply, isReply: true)
            replyKeys.insert(item.key)
        }
        for item in raw where !replyKeys.contains(item.key) {
            if let comment = build(item, replies: repliesByParent[item.key] ?? []) {
                result[item.key] = Entry(comment: comment, isReply: false)
            }
        }
        return result
    }

    private static func readText(_ paragraph: XmlElement) -> String {
        var text = ""
        for item in paragraph.descendants() where item.name.namespace == wml {
            switch item.name.localName {
            case "t": text += item.text
            case "tab": text += "\t"
            case "br", "cr": text += "\n"
            default: break
            }
        }
        return text
    }
}

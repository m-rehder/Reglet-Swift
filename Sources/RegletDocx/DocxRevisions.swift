import Foundation
import RegletCore
import RegletXml

/// Tracked changes in DOCX (ADR-0027): `w:ins` and `w:del` around the runs. Word has no element across paragraphs
/// or across a hyperlink, so the writer closes the open changes at such a border and opens them again (with a
/// fresh `w:id`) on the other side.
enum DocxRevisions {
    private static let wml = DocxConstants.wordprocessingML

    /// Remembers which changes of the body have an end.
    static func prepare(_ context: DocxWriteContext, _ info: RevisionScan.Info) {
        for change in info.body { context.revisionBody.insert(ObjectIdentifier(change)) }
        context.revisionEnded = info.endedIds
    }

    /// Writes the start of a tracked change.
    static func writeStart(_ writer: XmlWriter, _ change: TrackedChange, _ context: DocxWriteContext) throws {
        guard context.revisionBody.contains(ObjectIdentifier(change)) else { return }
        guard context.revisionEnded.contains(change.id) else {
            try context.handler.report("DOCX: the tracked change \(change.id) has no end; it is omitted.")
            return
        }
        context.openChanges.append(change)
        if context.revisionElementsOpen { try writeOpen(writer, change, context) }
    }

    /// Writes the end of a tracked change.
    static func writeEnd(_ writer: XmlWriter, _ end: TrackedChangeEnd, _ context: DocxWriteContext) throws {
        guard let index = context.openChanges.firstIndex(where: { $0.id == end.id }) else {
            try context.handler.report("DOCX: the end of the tracked change \(end.id) has no start; it is omitted.")
            return
        }
        guard context.revisionElementsOpen else {
            context.openChanges.remove(at: index)
            return
        }
        // The elements above the one that ends are closed and opened again around the rest.
        for _ in 0..<(context.openChanges.count - index) { writer.endElement() }
        context.openChanges.remove(at: index)
        for change in context.openChanges[index...] { try writeOpen(writer, change, context) }
    }

    /// Closes the open elements at a border (paragraph end, hyperlink); the changes stay open.
    static func suspend(_ writer: XmlWriter, _ context: DocxWriteContext) {
        guard context.revisionElementsOpen else { return }
        for _ in context.openChanges { writer.endElement() }
        context.revisionElementsOpen = false
    }

    /// Opens the elements of the changes that are still open, after a border.
    static func resume(_ writer: XmlWriter, _ context: DocxWriteContext) throws {
        guard !context.revisionElementsOpen else { return }
        for change in context.openChanges { try writeOpen(writer, change, context) }
        context.revisionElementsOpen = true
    }

    /// Whether the text being written is deleted (it uses `w:delText`).
    static func inDeletion(_ context: DocxWriteContext) -> Bool {
        context.openChanges.contains { $0.kind == .deletion }
    }

    private static func writeOpen(_ writer: XmlWriter, _ change: TrackedChange, _ context: DocxWriteContext) throws {
        writer.startElement("w", change.kind == .insertion ? "ins" : "del", wml)
        writer.attribute("w", "id", wml, String(try context.takeRevisionId()))
        writer.attribute("w", "author", wml, try XmlText.clean(change.author, context.xmlBehavior))
        if let date = change.date {
            writer.attribute("w", "date", wml, DocxDates.utcTimestamp(date))
        }
    }
}

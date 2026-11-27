import Foundation
import RegletCore
import RegletXml

/// Tracked changes in ODT (ADR-0027). ODF keeps the changes in `text:tracked-changes` at the start of the text and
/// marks them in the text: an insertion by `text:change-start`/`text:change-end`, a deletion by a `text:change`
/// point (the deleted text lives in the region). The regions come first in the file, so a plan over the body is
/// made before anything is written; the writer then follows the plan for each paragraph.
enum OdtRevisions {
    private static let text = OdtNamespaces.text
    private static let office = OdtNamespaces.office
    private static let dc = OdtNamespaces.dublinCore

    /// One step in a paragraph: an inline, or the start, end or point of a changed region.
    enum Op {
        case content(Inline)
        case start(String)
        case end(String)
        case point(String)
    }

    /// A changed region; a deletion carries the deleted inlines of its paragraph.
    final class Region {
        let name: String
        let change: TrackedChange
        var deleted: [Inline] = []
        init(name: String, change: TrackedChange) {
            self.name = name
            self.change = change
        }
    }

    /// What the writer does with the paragraphs of the body, and the reports of the planning.
    final class Plan {
        var regions: [Region] = []
        /// The steps of every paragraph that contains a change or lies inside a deletion, by the identity of its inlines.
        var paragraphs: [[ObjectIdentifier]: [Op]] = [:]
        var messages: [String] = []

        static func key(_ inlines: [Inline]) -> [ObjectIdentifier] { inlines.map { ObjectIdentifier($0) } }
    }

    private final class Open {
        let change: TrackedChange
        var region: Region
        init(_ change: TrackedChange, _ region: Region) {
            self.change = change
            self.region = region
        }
    }

    /// Plans the tracked changes of the body.
    static func makePlan(_ document: PortableDocument) -> Plan {
        let info = RevisionScan.collect(document)
        let plan = Plan()
        if info.elsewhere > 0 {
            plan.messages.append("ODT: a tracked change in a header, footer or note is not written.")
        }
        if info.body.isEmpty { return plan }

        let body = Set(info.body.map { ObjectIdentifier($0) })
        var open: [Open] = []
        var dropped = Set<Int>()
        var next = 0

        func newRegion(_ change: TrackedChange) -> Region {
            next += 1
            let region = Region(name: "ct\(next)", change: change)
            plan.regions.append(region)
            return region
        }
        func touches(_ inlines: [Inline]) -> Bool {
            inlines.contains { inline in
                if inline is TrackedChange || inline is TrackedChangeEnd { return true }
                if let link = inline as? Hyperlink { return touches(link.inlines) }
                return false
            }
        }
        /// A hyperlink that holds a change, or lies inside a deletion, is replaced by its content (the link is dropped).
        func flatten(_ inlines: [Inline], _ deleting: Bool) -> [Inline] {
            var result: [Inline] = []
            for inline in inlines {
                if let link = inline as? Hyperlink, deleting || touches(link.inlines) {
                    plan.messages.append("ODT: a hyperlink inside or across a tracked change is written as text.")
                    result.append(contentsOf: flatten(link.inlines, deleting))
                } else {
                    result.append(inline)
                }
            }
            return result
        }
        func paragraph(_ inlines: [Inline]) {
            let deleting = open.contains { $0.change.kind == .deletion }
            if !deleting && !touches(inlines) { return }

            let flat = flatten(inlines, deleting)
            var ops: [Op] = []

            // A deletion that goes on from the previous paragraph is a region of its own here.
            for item in open where item.change.kind == .deletion {
                item.region = newRegion(item.change)
                ops.append(.point(item.region.name))
            }

            for inline in flat {
                if let change = inline as? TrackedChange {
                    let isBody = body.contains(ObjectIdentifier(change))
                    if !isBody || !info.endedIds.contains(change.id) {
                        if isBody {
                            plan.messages.append("ODT: the tracked change \(change.id) has no end; it is omitted.")
                            dropped.insert(change.id)
                        }
                    } else if open.contains(where: { $0.change.kind == .deletion }) {
                        plan.messages.append("ODT: a tracked change inside a deleted text is not written.")
                        dropped.insert(change.id)
                    } else {
                        let region = newRegion(change)
                        ops.append(change.kind == .insertion ? .start(region.name) : .point(region.name))
                        open.append(Open(change, region))
                    }
                } else if let end = inline as? TrackedChangeEnd {
                    if let index = open.firstIndex(where: { $0.change.id == end.id }) {
                        if open[index].change.kind == .insertion { ops.append(.end(open[index].region.name)) }
                        open.remove(at: index)
                    } else if dropped.remove(end.id) == nil {
                        plan.messages.append("ODT: the end of the tracked change \(end.id) has no start; it is omitted.")
                    }
                } else if let deletion = open.last(where: { $0.change.kind == .deletion }) {
                    deletion.region.deleted.append(inline)
                } else {
                    ops.append(.content(inline))
                }
            }
            plan.paragraphs[Plan.key(inlines)] = ops
        }
        func blocks(_ items: [Block]) {
            for block in items {
                switch block {
                case let p as Paragraph: paragraph(p.inlines)
                case let h as Heading: paragraph(h.inlines)
                case let list as ListBlock:
                    for item in list.items { blocks(item.blocks) }
                case let table as TableBlock:
                    for row in table.rows { for cell in row.cells { blocks(cell.blocks) } }
                default: break
                }
            }
        }
        for section in document.sections { blocks(section.blocks) }
        return plan
    }

    /// Writes `text:tracked-changes`, if the body has changes.
    static func writeRegions(
        _ writer: XmlWriter, _ plan: Plan, _ writeInlines: (XmlWriter, [Inline]) throws -> Void,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        if plan.regions.isEmpty { return }
        writer.startElement("text", "tracked-changes", text)
        for region in plan.regions {
            writer.startElement("text", "changed-region", text)
            // ODF 1.2+ identifies the region by xml:id; text:id stays for older consumers (LibreOffice writes both).
            writer.attribute("xml", "id", "http://www.w3.org/XML/1998/namespace", region.name)
            writer.attribute("text", "id", text, region.name)
            let insertion = region.change.kind == .insertion
            writer.startElement("text", insertion ? "insertion" : "deletion", text)
            writer.startElement("office", "change-info", office)
            writer.startElement("dc", "creator", dc)
            writer.writeString(try XmlText.clean(region.change.author, xmlBehavior))
            writer.endElement()
            writer.startElement("dc", "date", dc)
            writer.writeString(timestamp(region.change.date))
            writer.endElement()
            writer.endElement()
            if !insertion {
                writer.startElement("text", "p", text)
                try writeInlines(writer, region.deleted)
                writer.endElement()
            }
            writer.endElement()
            writer.endElement()
        }
        writer.endElement()
    }

    /// The date as LibreOffice writes it; an unknown date is zeros.
    static func timestamp(_ date: Date?) -> String {
        guard let date else { return "0000-00-00T00:00:00" }
        return OdtComments.timestamp(date)
    }

    /// Writes one step of a paragraph that is not an inline.
    static func writeMarker(_ writer: XmlWriter, _ op: Op) {
        let (name, id): (String, String)
        switch op {
        case let .start(value): (name, id) = ("change-start", value)
        case let .end(value): (name, id) = ("change-end", value)
        case let .point(value): (name, id) = ("change", value)
        case .content: return
        }
        writer.startElement("text", name, text)
        writer.attribute("text", "change-id", text, id)
        writer.endElement()
    }

    // MARK: - Reading

    /// A changed region read from `text:tracked-changes`.
    struct SourceRegion {
        let kind: TrackedChangeKind?
        let author: String
        let date: Date?
        let element: XmlElement
    }

    /// The regions of `text:tracked-changes` by their id, and the model ids given to them while reading.
    final class Source {
        var regions: [String: SourceRegion] = [:]
        /// The model id of an insertion region whose start was read, so its end finds it.
        var started: [String: Int] = [:]
        var next = 0
        static var empty: Source { Source() }
    }

    /// Reads the regions of `text:tracked-changes`.
    static func read(_ content: XmlElement) -> Source {
        let source = Source()
        for container in content.descendants(text, "tracked-changes") {
            for region in container.elements(text, "changed-region") {
                let id = region.attribute(text, "id")
                guard let id, !id.isEmpty, let kindElement = region.elements.first else { continue }
                let kind: TrackedChangeKind? = kindElement.name.namespace == text && kindElement.name.localName == "insertion" ? .insertion
                    : kindElement.name.namespace == text && kindElement.name.localName == "deletion" ? .deletion : nil
                let info = kindElement.firstElement(office, "change-info")
                let author = info?.firstElement(dc, "creator")?.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if source.regions[id] == nil {
                    source.regions[id] = SourceRegion(
                        kind: kind, author: (author ?? "").isEmpty ? "Unknown" : author!,
                        date: info?.firstElement(dc, "date").flatMap { OdtComments.parseDate($0.text) },
                        element: kindElement)
                }
            }
        }
        return source
    }
}

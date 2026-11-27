import RegletCore

/// The anchors of the captions and index marks of a document, for the tables of figures and the
/// index of the PDF: each caption (its `SEQ` field) and each index mark gets a stable number, a
/// layout pass puts a bookmark with that number at its place and the next pass reads the pages.
final class PdfListMarks {
    private var captionIds: [ObjectIdentifier: Int] = [:]
    private var markIds: [ObjectIdentifier: Int] = [:]
    private(set) var captions: [(id: Int, label: String, text: String)] = []
    private(set) var marks: [(id: Int, entry: IndexEntry)] = []

    private init() {}

    /// Collects the captions and marks of a document.
    static func collect(_ document: PortableDocument) -> PdfListMarks {
        let result = PdfListMarks()
        var labels: [String] = []
        for section in document.sections {
            for label in FigureIndexScan.captionLabels(section.blocks)
            where !labels.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) {
                labels.append(label)
            }
        }
        for label in labels {
            for caption in FigureIndexScan.captions(document, label: label)
            where result.captionIds[ObjectIdentifier(caption.sequence)] == nil {
                result.captionIds[ObjectIdentifier(caption.sequence)] = result.captions.count
                result.captions.append((result.captions.count, caption.label, caption.text))
            }
        }
        for entry in FigureIndexScan.marks(document) where result.markIds[ObjectIdentifier(entry)] == nil {
            result.markIds[ObjectIdentifier(entry)] = result.marks.count
            result.marks.append((result.marks.count, entry))
        }
        return result
    }

    /// The anchor of a caption (the bookmark at its sequence field), or nil.
    func captionAnchor(_ field: Field) -> String? {
        captionIds[ObjectIdentifier(field)].map(Self.captionAnchor)
    }

    /// The anchor of an index mark, or nil.
    func markAnchor(_ entry: IndexEntry) -> String? {
        markIds[ObjectIdentifier(entry)].map(Self.markAnchor)
    }

    /// The bookmark name of a caption.
    static func captionAnchor(_ id: Int) -> String { "_PdCap\(id)" }

    /// The bookmark name of an index mark.
    static func markAnchor(_ id: Int) -> String { "_PdIdx\(id)" }
}

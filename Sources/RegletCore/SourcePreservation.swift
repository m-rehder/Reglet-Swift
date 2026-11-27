import Foundation

/// Tracks which `PortableDocument` instances were returned as-is by a reader.
/// The model is immutable, so a document that is still the exact instance the
/// reader produced cannot have been modified. The DOCX writer uses this to
/// emit the original package verbatim (lossless open+save); a document rebuilt
/// with a copy or a builder is a different instance and is regenerated.
///
/// The keys are held weakly, so registering a document does not keep it (or
/// its package) alive.
package enum SourcePreservation {
    private final class WeakBox {
        weak var value: PortableDocument?
        init(_ value: PortableDocument) { self.value = value }
    }

    private static let lock = NSLock()
    private static var pristine: [ObjectIdentifier: WeakBox] = [:]

    /// Remembers a document as unmodified since it was read.
    package static func markPristine(_ document: PortableDocument) {
        lock.lock()
        defer { lock.unlock() }
        pristine[ObjectIdentifier(document)] = WeakBox(document)
    }

    /// Whether the document is still the exact instance a reader returned.
    package static func isPristine(_ document: PortableDocument?) -> Bool {
        guard let document else { return false }
        lock.lock()
        defer { lock.unlock() }
        return pristine[ObjectIdentifier(document)]?.value === document
    }

    /// Whether only parts a writer patches changed: the section list is
    /// untouched (reference equality), the defaults are unchanged, no named
    /// styles were added and the language is the same. Then the original
    /// package can be adopted for the body and only metadata/settings patched.
    package static func isBodyUnchanged(_ document: PortableDocument) -> Bool {
        guard let sourceSections = document.sourceSections else { return false }
        return sectionsIdentical(document.sections, sourceSections)
            && document.defaults == DocumentDefaults.default
            && document.styles.isEmpty
            && document.metadata.language == document.sourceMetadata?.language
    }

    /// Reference identity of two section lists (the model is immutable, so the
    /// same `Section` instances mean an untouched section list).
    private static func sectionsIdentical(_ lhs: [Section], _ rhs: [Section]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0 === $1 }
    }
}

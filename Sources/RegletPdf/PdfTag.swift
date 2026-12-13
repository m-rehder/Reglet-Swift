/// A structure element described before anything is drawn for it (the tagged PDF of the CSS layout, ADR-0053 step
/// 10e), as .NET `PdfTag`: its parent, role and key. The structure tree makes the element when content is first drawn
/// for it or for an element inside it, and orders the kids of an element by their keys, the order of the document,
/// whatever order the drawings come in.
package final class PdfTag {
    /// The element it stands in; nil for the document.
    package let parent: PdfTag?
    /// The standard structure type (`P`, `H1`, `Table`, `Link`, ...).
    package let role: String
    /// Its place in the document: kids are ordered by it.
    package let key: Int64
    /// The alternate text (a figure's).
    package let alt: String?
    /// The scope of a header cell (`Column`, `Row`), written as its table attribute.
    package let scope: String?

    package init(_ parent: PdfTag?, _ role: String, _ key: Int64, alt: String? = nil, scope: String? = nil) {
        self.parent = parent
        self.role = role
        self.key = key
        self.alt = alt
        self.scope = scope
    }
}

/// How the comments of a document (ADR-0026) are written into a PDF.
public enum PdfCommentMode: Sendable {
    /// The comments are not written (default, like a PDF exported from Word).
    case none
    /// Every comment becomes a sticky note (`/Text` annotation) at its anchor; the replies follow the text of
    /// the comment in its contents. Comments in a header, footer or note are reported and not written.
    case annotations
}

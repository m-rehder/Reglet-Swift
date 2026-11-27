import Foundation

/// What the bytes of an `EmbeddedObject` are.
public enum EmbeddedObjectKind: Int, Sendable {
    /// An OLE compound file (DOCX `oleObjectN.bin`, ODT `draw:object-ole`).
    case oleStorage
    /// An Open XML package such as an embedded workbook (DOCX `PackageN.xlsx`); DOCX only.
    case package
}

/// An object another program owns, embedded in the document (ADR-0029): kept as opaque bytes with a preview
/// picture. The library never opens, runs or updates it. DOCX and ODT store it; PDF draws the preview.
public final class EmbeddedObject: Block {
    /// A transparent 1x1 PNG, drawn by the writers when an object has no preview (so the file stays valid).
    package static let placeholderPreviewPng: [UInt8] = Array(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII=")!)

    /// What the bytes are.
    public let kind: EmbeddedObjectKind
    /// The bytes of the object.
    public let data: [UInt8]
    /// The size on the page.
    public let width: Length
    /// The size on the page.
    public let height: Length
    /// The OLE program id (`Excel.Sheet.12`); may be empty.
    public let progId: String
    /// The file extension of a `.package` part without the dot (`xlsx`), lowercase; `bin` by default.
    public let fileExtension: String
    /// The preview picture (PNG or JPEG), or nil.
    public let preview: ImageBlock?

    /// Creates an embedded object.
    /// - Throws: `RegletError.invalidArgument` if the data is empty, a size is not positive, the preview is an
    ///   SVG or the extension is not 1 to 8 letters or digits.
    public init(
        _ data: [UInt8], kind: EmbeddedObjectKind, width: Length, height: Length,
        progId: String = "", fileExtension: String = "bin", preview: ImageBlock? = nil
    ) throws {
        guard !data.isEmpty else {
            throw RegletError.invalidArgument("The data of an embedded object must not be empty.")
        }
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("The size of an embedded object must be positive.")
        }
        if preview?.mediaType == .svg {
            throw RegletError.invalidArgument("The preview of an embedded object must be a PNG or JPEG.")
        }
        guard (1...8).contains(fileExtension.utf8.count), fileExtension.utf8.allSatisfy({
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
        }) else {
            throw RegletError.invalidArgument("The file extension must be 1 to 8 letters or digits.")
        }
        self.kind = kind
        self.data = data
        self.width = width
        self.height = height
        self.progId = progId
        self.fileExtension = fileExtension.lowercased()
        self.preview = preview
        super.init()
    }
}

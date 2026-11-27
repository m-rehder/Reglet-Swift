/// A PNG or JPEG image whose top-left corner sits in a cell (Excel's one-cell anchor).
public struct WorksheetImage: Hashable, Sendable {
    /// The image bytes.
    public let data: [UInt8]
    /// The format and pixel size read from the bytes; use it to keep the aspect ratio when scaling.
    public let info: ImageInfo
    /// The anchor cell.
    public let cell: CellAddress
    /// The shown width in pixels; nil keeps the image's own width.
    public let widthPixels: Int?
    /// The shown height in pixels; nil keeps the image's own height.
    public let heightPixels: Int?
    /// Alternative text; nil means none.
    public var alternativeText: String?

    /// Creates an image anchored at a cell.
    /// - Throws: `RegletError` when the bytes are neither PNG nor JPEG or a size is not positive.
    public init(_ data: [UInt8], at cell: CellAddress, widthPixels: Int? = nil, heightPixels: Int? = nil, alternativeText: String? = nil) throws {
        for size in [widthPixels, heightPixels] {
            // Excel stores the size in EMU (9525 per pixel); past Int32 it would not fit the file.
            if let size, size <= 0 || size > Int(Int32.max) {
                throw RegletError.invalidArgument("An image size must be 1–\(Int32.max) pixels.")
            }
        }
        info = try ImageInfo.read(data)
        guard info.mediaType == .png || info.mediaType == .jpeg else {
            throw RegletError.invalidArgument("A worksheet image must be PNG or JPEG.")
        }
        self.data = data
        self.cell = cell
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
        self.alternativeText = alternativeText
    }
}

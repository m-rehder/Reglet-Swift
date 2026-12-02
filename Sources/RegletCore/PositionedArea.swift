/// A block of fixed size in the text flow whose shapes and text boxes are placed by hand (ADR-0048): each item's
/// `DrawingShape.offsetX` and `DrawingShape.offsetY` are the position of its top left corner in the area. The area
/// takes exactly its height in the flow; the text of a text box sits at its place without an inset, and what does not
/// fit is clipped. The other placement properties of the items (wrap, anchors, alignment) are not used. A form with a
/// fixed grid is built from such areas, with tables that grow with the data between them.
public final class PositionedArea: Block, ShapeGroup {
    /// The most items in one area.
    public static let maxItems = 1000

    /// The width of the area.
    public let width: Length
    /// The height of the area; the space it takes in the flow.
    public let height: Length
    /// The shapes and text boxes, in drawing order.
    public let items: [DrawingShape]
    /// Alternative text for accessibility.
    public let altText: String?
    package let shapes: [PlacedShape]
    package var isFigure: Bool { false }

    /// Creates a positioned area.
    /// - Parameters:
    ///   - width: The width of the area; positive.
    ///   - height: The height of the area; positive.
    ///   - items: The shapes and text boxes, drawn in this order; their offsets are not negative.
    /// - Throws: `RegletError.invalidArgument` if the size is not positive, there are more than `maxItems` items, or
    ///   an offset is negative.
    public init(width: Length, height: Length, items: [DrawingShape], altText: String? = nil) throws {
        guard width.points.isFinite, height.points.isFinite, width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("The size of a positioned area must be finite and positive.")
        }
        guard items.count <= PositionedArea.maxItems else {
            throw RegletError.invalidArgument("A positioned area has at most \(PositionedArea.maxItems) items.")
        }
        let offsets: [Double] = items.flatMap { [$0.offsetX?.points ?? 0, $0.offsetY?.points ?? 0] }
        guard offsets.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw RegletError.invalidArgument("The offsets of an item are finite and not negative.")
        }
        self.width = width
        self.height = height
        self.items = items
        self.altText = altText
        self.shapes = items.map { PlacedShape(shape: $0, x: $0.offsetX ?? .zero, y: $0.offsetY ?? .zero) }
        super.init()
    }
}

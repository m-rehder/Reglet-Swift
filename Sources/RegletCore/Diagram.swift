import Foundation

/// The symbol of a `FlowNode` (ADR-0030).
public enum FlowNodeKind: Int, Sendable {
    /// A step: a rectangle.
    case process
    /// A decision: a diamond.
    case decision
    /// Start or end: a pill.
    case terminator
    /// Input or output: a parallelogram.
    case inputOutput
}

/// The side of a node a connector leaves or reaches.
public enum FlowSide: Int, Sendable {
    case top, right, bottom, left
}

/// The path of a `FlowConnector`.
public enum FlowRoute: Int, Sendable {
    /// Horizontal and vertical segments (default).
    case elbow
    /// One straight line between the two points.
    case straight
}

/// A symbol of a `Diagram`: its look, text and place.
public final class FlowNode: Sendable {
    public let id: String
    public let kind: FlowNodeKind
    public let text: String
    /// The left edge in the diagram.
    public let x: Length
    /// The top edge in the diagram.
    public let y: Length
    public let width: Length
    public let height: Length
    /// The fill; a light blue when nil.
    public let fill: Color?
    /// The outline; a dark blue when nil.
    public let outline: Color?
    /// The text color; black when nil.
    public let textColor: Color?
    /// The font size of the text (default 10 points).
    public let fontSize: Length

    /// Creates a node.
    /// - Throws: `RegletError.invalidArgument` if the id is empty, a value is not finite, a size is not
    ///   positive, a position is negative or the font size is not positive.
    public init(
        id: String, kind: FlowNodeKind, text: String, x: Length, y: Length, width: Length, height: Length,
        fill: Color? = nil, outline: Color? = nil, textColor: Color? = nil, fontSize: Length? = nil
    ) throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("A node id must not be empty.")
        }
        guard x.points >= 0, y.points >= 0 else {
            throw RegletError.invalidArgument("A node position must be finite and not negative.")
        }
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("A node size must be finite and positive.")
        }
        if let fontSize, !(fontSize.points > 0) {
            throw RegletError.invalidArgument("The font size must be positive.")
        }
        self.id = id
        self.kind = kind
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.fill = fill
        self.outline = outline
        self.textColor = textColor
        self.fontSize = fontSize ?? (try! Length(points: 10))
    }
}

/// An arrow between two nodes of a `Diagram`, drawn as a path (not glued to the nodes).
public final class FlowConnector: Sendable {
    public let from: String
    public let fromSide: FlowSide
    public let to: String
    public let toSide: FlowSide
    /// The path; elbow by default.
    public let route: FlowRoute
    /// A short text next to the start ("Yes", "No"); nil for none.
    public let label: String?
    /// The color of line and arrowheads; black when nil.
    public let color: Color?
    /// The dash pattern of the line.
    public let dash: ShapeDash
    /// Whether an arrowhead stands at the end (default true).
    public let arrowEnd: Bool
    /// Whether an arrowhead stands at the start (default false).
    public let arrowStart: Bool

    /// Creates a connector.
    /// - Throws: `RegletError.invalidArgument` if an id is empty.
    public init(
        from: String, fromSide: FlowSide, to: String, toSide: FlowSide,
        route: FlowRoute = .elbow, label: String? = nil, color: Color? = nil, dash: ShapeDash = .solid,
        arrowEnd: Bool = true, arrowStart: Bool = false
    ) throws {
        guard !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw RegletError.invalidArgument("A connector needs two node ids.")
        }
        self.from = from
        self.fromSide = fromSide
        self.to = to
        self.toSide = toSide
        self.route = route
        self.label = label
        self.color = color
        self.dash = dash
        self.arrowEnd = arrowEnd
        self.arrowStart = arrowStart
    }
}

/// A shape of an expanded diagram and the position of its top left corner in the diagram.
package struct PlacedShape {
    package let shape: DrawingShape
    package let x: Length
    package let y: Length

    package init(shape: DrawingShape, x: Length, y: Length) {
        self.shape = shape
        self.x = x
        self.y = y
    }
}

/// A flow diagram (ADR-0030): nodes with fixed positions and connectors between them, in an area of fixed size. It is
/// drawn as a group of shapes; the connectors are paths with arrowheads, not glued to the nodes. The caller places
/// the nodes; there is no automatic layout and the elbow route does not avoid other nodes.
public final class Diagram: Block {
    /// The most nodes in one diagram.
    public static let maxNodes = 1000
    /// The most connectors in one diagram.
    public static let maxConnectors = 4000

    public let width: Length
    public let height: Length
    public let nodes: [FlowNode]
    public let connectors: [FlowConnector]
    /// Alternative text for accessibility.
    public let altText: String?
    /// The shapes the diagram is drawn as, with their positions in the area, in drawing order.
    package let shapes: [PlacedShape]

    /// Creates a diagram.
    /// - Throws: `RegletError.invalidArgument` if the size is not positive, the node count is not 1 to 1000, there
    ///   are more than 4000 connectors, an id is used twice, a node lies outside the area or a connector refers to an
    ///   unknown node.
    public init(
        width: Length, height: Length, nodes: [FlowNode], connectors: [FlowConnector] = [], altText: String? = nil
    ) throws {
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("The size of a diagram must be finite and positive.")
        }
        guard !nodes.isEmpty, nodes.count <= Diagram.maxNodes, connectors.count <= Diagram.maxConnectors else {
            throw RegletError.invalidArgument(
                "A diagram has 1 to \(Diagram.maxNodes) nodes and at most \(Diagram.maxConnectors) connectors.")
        }
        var ids = Set<String>()
        for node in nodes {
            guard ids.insert(node.id).inserted else {
                throw RegletError.invalidArgument("The node id '\(node.id)' is used twice.")
            }
            if node.x.points + node.width.points > width.points + 0.001
                || node.y.points + node.height.points > height.points + 0.001 {
                throw RegletError.invalidArgument("The node '\(node.id)' lies outside the diagram.")
            }
        }
        for connector in connectors where !ids.contains(connector.from) || !ids.contains(connector.to) {
            throw RegletError.invalidArgument(
                "The connector from '\(connector.from)' to '\(connector.to)' refers to an unknown node.")
        }
        self.width = width
        self.height = height
        self.nodes = nodes
        self.connectors = connectors
        self.altText = altText
        self.shapes = try DiagramLayout.build(nodes, connectors)
        super.init()
    }
}

extension Diagram: ShapeGroup {
    package var isFigure: Bool { true }
    package var wrap: ImageWrap { .none }
    package var placement: FloatPlacement { FloatPlacement() }
}

/// A block drawn as shapes at fixed places in a box of its own size: a `Diagram` or a `PositionedArea`. The writers
/// place both alike.
package protocol ShapeGroup: Block {
    /// The width of the box.
    var width: Length { get }
    /// The height of the box.
    var height: Length { get }
    /// The shapes with the positions of their top left corners in the box, in drawing order.
    var shapes: [PlacedShape] { get }
    /// Alternative text for accessibility.
    var altText: String? { get }
    /// A figure (a diagram): tagged as a figure, its text boxes inset by 4 pt, followed by a small space. Otherwise a
    /// part of the text (a positioned area): its text sits exactly where it is placed and the box takes its own height.
    var isFigure: Bool { get }
    /// The wrapping when the box floats; `.none` stands in the text flow.
    var wrap: ImageWrap { get }
    /// The position of a floating box.
    var placement: FloatPlacement { get }
}

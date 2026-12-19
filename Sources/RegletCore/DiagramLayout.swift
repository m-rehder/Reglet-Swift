import Foundation

/// Turns a `Diagram` into positioned `DrawingShape`s (ADR-0030). Mirrors the .NET `DiagramLayout` step by step.
package enum DiagramLayout {
    private static let kappa = 0.5522847498
    private static let stub = 12.0
    private static let arrowLength = 8.0
    private static let arrowHalfWidth = 3.5
    private static let labelSize = 9.0
    private static let charWidth = 0.5
    private static let inset = 7.2
    private static let defaultFill = Color(r: 0xDD, g: 0xEB, b: 0xF7)
    private static let defaultOutline = Color(r: 0x1F, g: 0x4E, b: 0x79)
    private static let black = Color(r: 0, g: 0, b: 0)

    private struct Point { var x: Double; var y: Double }

    static func build(_ nodes: [FlowNode], _ connectors: [FlowConnector]) throws -> [PlacedShape] {
        var shapes: [PlacedShape] = []
        var byId: [String: FlowNode] = [:]
        for node in nodes { byId[node.id] = node }
        for node in nodes { try addNode(&shapes, node) }
        for connector in connectors {
            try addConnector(&shapes, connector, byId[connector.from]!, byId[connector.to]!)
        }
        return shapes
    }

    private static func length(_ points: Double) -> Length { Length.unchecked(points) }

    /// Rounds to three decimals like the .NET `Math.Round(points, 3)`.
    private static func rounded(_ points: Double) -> Length { Length.unchecked((points * 1000).rounded(.toNearestOrEven) / 1000) }

    private static func addNode(_ shapes: inout [PlacedShape], _ node: FlowNode) throws {
        let x = node.x.points, y = node.y.points, w = node.width.points, h = node.height.points
        let fill = node.fill ?? defaultFill
        let outline = node.outline ?? defaultOutline
        if node.kind == .process {
            shapes.append(PlacedShape(
                shape: try DrawingShape(
                    .textBox, width: node.width, height: node.height, content: try textBlocks(node.text, node, w, h),
                    fill: fill, outline: outline, altText: node.text.isEmpty ? nil : node.text),
                x: node.x, y: node.y))
            return
        }

        let path: [ShapePathStep]
        switch node.kind {
        case .decision: path = polygon([(w / 2, 0), (w, h / 2), (w / 2, h), (0, h / 2)])
        case .inputOutput:
            let slant = min(h * 0.3, w / 4)
            path = polygon([(slant, 0), (w, 0), (w - slant, h), (0, h)])
        default: path = pill(w, h)
        }
        shapes.append(PlacedShape(
            shape: try DrawingShape(.freeform, width: node.width, height: node.height, path: path, fill: fill, outline: outline),
            x: node.x, y: node.y))

        // The text sits in a box without fill or outline inside the symbol.
        let ix: Double, iy: Double, iw: Double, ih: Double
        switch node.kind {
        case .decision: (ix, iy, iw, ih) = (x + w * 0.2, y + h * 0.2, w * 0.6, h * 0.6)
        case .inputOutput:
            let slant = min(h * 0.3, w / 4)
            (ix, iy, iw, ih) = (x + slant, y, w - 2 * slant, h)
        default: (ix, iy, iw, ih) = (x + h / 4, y, w - h / 2, h)
        }
        if !node.text.isEmpty {
            shapes.append(PlacedShape(
                shape: try DrawingShape(
                    .textBox, width: rounded(iw), height: rounded(ih), content: try textBlocks(node.text, node, iw, ih)),
                x: rounded(ix), y: rounded(iy)))
        }
    }

    private static func polygon(_ points: [(Double, Double)]) -> [ShapePathStep] {
        var steps = [ShapePathStep(.moveTo, x: rounded(points[0].0), y: rounded(points[0].1))]
        for p in points.dropFirst() { steps.append(ShapePathStep(.lineTo, x: rounded(p.0), y: rounded(p.1))) }
        steps.append(ShapePathStep(.close, x: .zero, y: .zero))
        return steps
    }

    private static func pill(_ w: Double, _ h: Double) -> [ShapePathStep] {
        let r = min(h / 2, w / 2)
        let k = kappa * r
        func move(_ x: Double, _ y: Double) -> ShapePathStep { ShapePathStep(.moveTo, x: rounded(x), y: rounded(y)) }
        func line(_ x: Double, _ y: Double) -> ShapePathStep { ShapePathStep(.lineTo, x: rounded(x), y: rounded(y)) }
        func cubic(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double, _ y: Double) -> ShapePathStep {
            ShapePathStep(.cubicTo, x: rounded(x), y: rounded(y), x1: rounded(x1), y1: rounded(y1), x2: rounded(x2), y2: rounded(y2))
        }
        return [
            move(r, 0),
            line(w - r, 0),
            cubic(w - r + k, 0, w, r - k, w, r),
            cubic(w, r + k, w - r + k, h, w - r, h),
            line(r, h),
            cubic(r - k, h, 0, r + k, 0, r),
            cubic(0, r - k, r - k, 0, r, 0),
            ShapePathStep(.close, x: .zero, y: .zero),
        ]
    }

    /// A centred paragraph in the box; the space above centres it vertically by an estimate of the wrapped height.
    private static func textBlocks(_ text: String, _ node: FlowNode, _ width: Double, _ height: Double) throws -> [Block] {
        let size = node.fontSize.points
        let run = try TextRun(text: text, fontSize: node.fontSize, color: node.textColor ?? black)
        let lines = text.isEmpty ? 1 : Int((Double(text.utf16.count) * size * charWidth / max(size, width - 2 * inset)).rounded(.up))
        let above = max(0, (height - Double(lines) * size * 1.2) / 2 - inset / 2)
        let style = try ParagraphStyle(alignment: .center, spaceBefore: rounded(above), spaceAfter: .zero)
        return [Paragraph(run, style: style)]
    }

    private static func anchor(_ node: FlowNode, _ side: FlowSide) -> Point {
        let x = node.x.points, y = node.y.points, w = node.width.points, h = node.height.points
        switch side {
        case .top: return Point(x: x + w / 2, y: y)
        case .right: return Point(x: x + w, y: y + h / 2)
        case .bottom: return Point(x: x + w / 2, y: y + h)
        case .left: return Point(x: x, y: y + h / 2)
        }
    }

    private static func direction(_ side: FlowSide) -> Point {
        switch side {
        case .top: return Point(x: 0, y: -1)
        case .right: return Point(x: 1, y: 0)
        case .bottom: return Point(x: 0, y: 1)
        case .left: return Point(x: -1, y: 0)
        }
    }

    /// The points of the path between the two anchors.
    /// The shapes of a diagram scaled by a factor below one: geometry, paths, outline widths, text sizes and paragraph
    /// spacing, so that a diagram shrunk to fit keeps its text inside the boxes. Mirrors the .NET `DiagramLayout.Scale`.
    package static func scale(_ shapes: [PlacedShape], _ scale: Double) throws -> [PlacedShape] {
        if scale >= 1 { return shapes }
        // A finite length times a factor below one stays valid.
        func s(_ length: Length) -> Length { (try? Length(points: length.points * scale)) ?? length }
        func text(_ block: Block) throws -> Block {
            guard let paragraph = block as? Paragraph else { return block }
            let inlines: [Inline] = try paragraph.inlines.map { inline in
                guard let run = inline as? TextRun else { return inline }
                return try TextRun(text: run.text, bold: run.bold, italic: run.italic, fontSize: run.fontSize.map(s), color: run.color)
            }
            let style = try paragraph.style
                .with(spaceBefore: paragraph.style.spaceBefore.map(s))
                .with(spaceAfter: paragraph.style.spaceAfter.map(s))
            return Paragraph(inlines: inlines, style: style)
        }
        return try shapes.map { placed in
            let shape = placed.shape
            let scaled = try DrawingShape(
                shape.kind, width: s(shape.width), height: s(shape.height),
                content: try shape.content?.map(text),
                path: shape.path?.map { ShapePathStep($0.command, x: s($0.x), y: s($0.y), x1: s($0.x1), y1: s($0.y1), x2: s($0.x2), y2: s($0.y2)) },
                fill: shape.fill, outline: shape.outline,
                outlineWidth: try Length(points: max(0.1, shape.outlineWidth.points * scale)),
                dash: shape.dash, startArrow: shape.startArrow, endArrow: shape.endArrow,
                startArrowWidth: shape.startArrowWidth, startArrowLength: shape.startArrowLength,
                endArrowWidth: shape.endArrowWidth, endArrowLength: shape.endArrowLength,
                labelHorizontalAlignment: shape.labelHorizontalAlignment, labelVerticalAlignment: shape.labelVerticalAlignment,
                labelOffsetX: s(shape.labelOffsetX), labelOffsetY: s(shape.labelOffsetY),
                rotation: shape.rotation, altText: shape.altText)
            return PlacedShape(shape: scaled, x: s(placed.x), y: s(placed.y))
        }
    }

    private static func route(_ connector: FlowConnector, _ from: FlowNode, _ to: FlowNode) -> [Point] {
        let a = anchor(from, connector.fromSide)
        let b = anchor(to, connector.toSide)
        if connector.route == .straight { return [a, b] }

        let da = direction(connector.fromSide)
        let db = direction(connector.toSide)
        var stubLength = stub
        if da.x == -db.x && da.y == -db.y {
            let distance = (b.x - a.x) * da.x + (b.y - a.y) * da.y
            if distance > 0 { stubLength = min(stub, distance / 2) }
        }

        let p1 = Point(x: a.x + da.x * stubLength, y: a.y + da.y * stubLength)
        let p3 = Point(x: b.x + db.x * stubLength, y: b.y + db.y * stubLength)
        var points = [a, p1]
        if da.x != 0 && db.x != 0 {
            let mid = da.x == db.x ? (da.x > 0 ? max(p1.x, p3.x) : min(p1.x, p3.x)) : (p1.x + p3.x) / 2
            points.append(Point(x: mid, y: p1.y))
            points.append(Point(x: mid, y: p3.y))
        } else if da.y != 0 && db.y != 0 {
            let mid = da.y == db.y ? (da.y > 0 ? max(p1.y, p3.y) : min(p1.y, p3.y)) : (p1.y + p3.y) / 2
            points.append(Point(x: p1.x, y: mid))
            points.append(Point(x: p3.x, y: mid))
        } else if da.x != 0 {
            points.append(Point(x: p3.x, y: p1.y))
        } else {
            points.append(Point(x: p1.x, y: p3.y))
        }
        points.append(p3)
        points.append(b)

        // Drop repeated points and points in the middle of a straight run.
        var result: [Point] = []
        for point in points {
            if let last = result.last, abs(last.x - point.x) < 0.001, abs(last.y - point.y) < 0.001 { continue }
            while result.count >= 2 && collinear(result[result.count - 2], result[result.count - 1], point) {
                result.removeLast()
            }
            result.append(point)
        }
        return result
    }

    private static func collinear(_ a: Point, _ b: Point, _ c: Point) -> Bool {
        (abs(a.x - b.x) < 0.001 && abs(b.x - c.x) < 0.001) || (abs(a.y - b.y) < 0.001 && abs(b.y - c.y) < 0.001)
    }

    private static func addConnector(
        _ shapes: inout [PlacedShape], _ connector: FlowConnector, _ from: FlowNode, _ to: FlowNode
    ) throws {
        let routePoints = route(connector, from, to)
        let color = connector.color ?? black
        var line = routePoints
        if line.count < 2 { return }

        var triangles: [[Point]] = []
        if connector.arrowEnd { triangles.append(arrow(line, atEnd: true)) }
        if connector.arrowStart { triangles.append(arrow(line, atEnd: false)) }

        // The line stops at the base of an arrowhead.
        if connector.arrowEnd { line[line.count - 1] = shorten(line[line.count - 1], line[line.count - 2]) }
        if connector.arrowStart { line[0] = shorten(line[0], line[1]) }

        shapes.append(try freeform(line, closed: false, fill: nil, outline: color, dash: connector.dash))
        for triangle in triangles {
            shapes.append(try freeform(triangle, closed: true, fill: color, outline: nil, dash: .solid))
        }
        if let label = connector.label, !label.isEmpty {
            shapes.append(try makeLabel(connector, label, routePoints))
        }
    }

    private static func shorten(_ end: Point, _ previous: Point) -> Point {
        let dx = previous.x - end.x
        let dy = previous.y - end.y
        let len = (dx * dx + dy * dy).squareRoot()
        if len < 0.001 { return end }
        let cut = min(arrowLength, len * 0.8)
        return Point(x: end.x + dx / len * cut, y: end.y + dy / len * cut)
    }

    private static func arrow(_ line: [Point], atEnd: Bool) -> [Point] {
        let tip = atEnd ? line[line.count - 1] : line[0]
        let from = atEnd ? line[line.count - 2] : line[1]
        let dx = tip.x - from.x
        let dy = tip.y - from.y
        let len = (dx * dx + dy * dy).squareRoot()
        if len < 0.001 { return [tip, tip, tip] }
        let ux = dx / len, uy = dy / len
        let length2 = min(arrowLength, len)
        let baseX = tip.x - ux * length2
        let baseY = tip.y - uy * length2
        return [
            tip,
            Point(x: baseX - uy * arrowHalfWidth, y: baseY + ux * arrowHalfWidth),
            Point(x: baseX + uy * arrowHalfWidth, y: baseY - ux * arrowHalfWidth),
        ]
    }

    private static func freeform(
        _ points: [Point], closed: Bool, fill: Color?, outline: Color?, dash: ShapeDash
    ) throws -> PlacedShape {
        let pad = 0.5
        let minX = points.map(\.x).min()! - pad
        let minY = points.map(\.y).min()! - pad
        let width = points.map(\.x).max()! + pad - minX
        let height = points.map(\.y).max()! + pad - minY
        var steps: [ShapePathStep] = []
        for (i, p) in points.enumerated() {
            steps.append(ShapePathStep(i == 0 ? .moveTo : .lineTo, x: rounded(p.x - minX), y: rounded(p.y - minY)))
        }
        if closed { steps.append(ShapePathStep(.close, x: .zero, y: .zero)) }
        return PlacedShape(
            shape: try DrawingShape(.freeform, width: rounded(width), height: rounded(height), path: steps, fill: fill, outline: outline, dash: dash),
            x: rounded(minX), y: rounded(minY))
    }

    private static func makeLabel(_ connector: FlowConnector, _ text: String, _ route: [Point]) throws -> PlacedShape {
        let width = Double(text.utf16.count) * labelSize * charWidth + 2 * inset
        let height = labelSize * 1.2 + inset
        let a = route[0]
        let d = direction(connector.fromSide)
        let left = d.x < 0 ? a.x - 2 - width : a.x + 2
        let top = d.y > 0 ? a.y + 2 : a.y - height - (d.y < 0 ? 2 : 0)
        let run = try TextRun(text: text, fontSize: length(labelSize), color: connector.color ?? black)
        let style = try ParagraphStyle(alignment: d.x < 0 ? .right : .left, spaceBefore: .zero, spaceAfter: .zero)
        return PlacedShape(
            shape: try DrawingShape(.textBox, width: rounded(width), height: rounded(height), content: [Paragraph(run, style: style)]),
            x: rounded(max(0, left)), y: rounded(max(0, top)))
    }
}

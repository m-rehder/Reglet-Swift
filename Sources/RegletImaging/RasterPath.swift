import Foundation
import RegletCore

/// A PDF path in user space: subpaths of lines and cubic Béziers.
final class RasterPath {
    /// The most points one path keeps; a hostile stream could otherwise grow it without end.
    static let maxPoints = 1_000_000

    struct Segment {
        let c1: RasterPoint
        let c2: RasterPoint
        let to: RasterPoint
        let curve: Bool
    }

    struct Figure {
        let start: RasterPoint
        /// Each segment ends at its point; a curve has its two control points too.
        var segments: [Segment] = []
        var closed = false
    }

    private(set) var figures: [Figure] = []
    private var points = 0
    private(set) var overflowed = false
    private(set) var current: RasterPoint?

    var isEmpty: Bool { figures.isEmpty }

    /// The points the path holds (curves count their control points).
    var pointCount: Int { points }

    /// Adds the figures of another path through a mapping (a glyph placed on the page).
    func append(_ other: RasterPath, _ map: Affine) {
        for figure in other.figures {
            if overflowed { return }
            let start = map.apply(figure.start.x, figure.start.y)
            moveTo(start.x, start.y)
            for segment in figure.segments {
                let end = map.apply(segment.to.x, segment.to.y)
                if segment.curve {
                    let p1 = map.apply(segment.c1.x, segment.c1.y)
                    let p2 = map.apply(segment.c2.x, segment.c2.y)
                    curveTo(p1.x, p1.y, p2.x, p2.y, end.x, end.y)
                } else {
                    lineTo(end.x, end.y)
                }
            }
            if figure.closed { close() }
        }
    }

    func moveTo(_ x: Double, _ y: Double) {
        if count(1) {
            figures.append(Figure(start: (x, y)))
            current = (x, y)
        }
    }

    func lineTo(_ x: Double, _ y: Double) {
        guard current != nil else { return }
        if count(1) {
            openFigure()
            figures[figures.count - 1].segments.append(Segment(c1: (x, y), c2: (x, y), to: (x, y), curve: false))
            current = (x, y)
        }
    }

    func curveTo(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x3: Double, _ y3: Double) {
        guard current != nil else { return }
        if count(3) {
            openFigure()
            figures[figures.count - 1].segments.append(Segment(c1: (x1, y1), c2: (x2, y2), to: (x3, y3), curve: true))
            current = (x3, y3)
        }
    }

    func close() {
        if !figures.isEmpty && current != nil {
            figures[figures.count - 1].closed = true
            current = figures[figures.count - 1].start
        }
    }

    func rectangle(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        moveTo(x, y)
        lineTo(x + width, y)
        lineTo(x + width, y + height)
        lineTo(x, y + height)
        close()
    }

    private func openFigure() {
        // A segment after a closed figure starts a new one at the point it closed at.
        if figures[figures.count - 1].closed {
            figures.append(Figure(start: figures[figures.count - 1].start))
        }
    }

    private func count(_ added: Int) -> Bool {
        if points + added > Self.maxPoints {
            overflowed = true
            return false
        }

        points += added
        return true
    }

    /// The figures as polylines through `map`, curves split so that no chord strays more than `tolerance` (in the
    /// units after mapping) from the curve; nil when they would flatten to more than `maxPoints` points.
    func flatten(_ map: Affine, _ tolerance: Double, maxPoints: Int = .max) -> [(points: [RasterPoint], closed: Bool)]? {
        var result: [(points: [RasterPoint], closed: Bool)] = []
        result.reserveCapacity(figures.count)
        var total = 0
        for figure in figures {
            var line: [RasterPoint] = [map.apply(figure.start.x, figure.start.y)]
            for segment in figure.segments {
                let end = map.apply(segment.to.x, segment.to.y)
                if segment.curve {
                    Self.addCurve(&line, line[line.count - 1], map.apply(segment.c1.x, segment.c1.y), map.apply(segment.c2.x, segment.c2.y), end, tolerance)
                } else {
                    line.append(end)
                }
                // Checked a segment: one figure of many curves would else be flattened whole first.
                if total + line.count > maxPoints { return nil }
            }

            total += line.count
            if total > maxPoints { return nil }
            result.append((line, figure.closed))
        }

        return result
    }

    private static func addCurve(
        _ points: inout [RasterPoint], _ p0: RasterPoint, _ p1: RasterPoint, _ p2: RasterPoint, _ p3: RasterPoint, _ tolerance: Double
    ) {
        // The second differences bound how far the chords stray (as in most rasterizers).
        let ddx0: Double = p0.x - 2 * p1.x + p2.x
        let ddy0: Double = p0.y - 2 * p1.y + p2.y
        let ddx1: Double = p1.x - 2 * p2.x + p3.x
        let ddy1: Double = p1.y - 2 * p2.y + p3.y
        let dd = max((ddx0 * ddx0 + ddy0 * ddy0).squareRoot(), (ddx1 * ddx1 + ddy1 * ddy1).squareRoot())
        let steps = dd.isFinite ? clampToInt((0.75 * dd / tolerance).squareRoot().rounded(.up), 1, 256) : 1
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let u = 1 - t
            let a: Double = u * u * u
            let b: Double = 3 * u * u * t
            let c: Double = 3 * u * t * t
            let d: Double = t * t * t
            points.append((a * p0.x + b * p1.x + c * p2.x + d * p3.x, a * p0.y + b * p1.y + c * p2.y + d * p3.y))
        }
    }
}

/// Stroke outlines as polygons that all turn the same way, so that the non-zero rule unites them.
enum Stroker {
    /// The most dash pieces one subpath is cut into; more draw the line solid.
    private static let maxDashPieces = 200_000

    /// `budget` counts down the points made; below 0 the outline was cut short.
    static func outline(
        _ lines: [(points: [RasterPoint], closed: Bool)],
        width: Double,
        cap: Int,
        join: Int,
        miterLimit: Double,
        dashes: [Double],
        phase: Double,
        tolerance: Double,
        budget: inout Int
    ) -> [[RasterPoint]] {
        let half = width / 2
        var polygons: [[RasterPoint]] = []
        for (raw, closed) in lines {
            if budget < 0 { break }
            var points = distinct(raw)
            if closed && points.count > 1 && points[0] == points[points.count - 1] {
                points.removeLast()
            }

            if points.count == 1 {
                // A zero-length subpath draws a dot with round and square caps.
                if cap == 1 {
                    polygons.append(circle(points[0], half, tolerance))
                    budget -= polygons[polygons.count - 1].count
                } else if cap == 2 {
                    let (x, y) = points[0]
                    polygons.append([(x - half, y - half), (x + half, y - half), (x + half, y + half), (x - half, y + half)])
                    budget -= 4
                }

                continue
            }

            if !dashes.isEmpty {
                var path = points
                if closed { path.append(points[0]) }
                for piece in dash(path, dashes, phase, budget) {
                    line(&polygons, piece, closed: false, half, cap, join, miterLimit, tolerance, &budget)
                    if budget < 0 { break }
                }
            } else {
                line(&polygons, points, closed: closed, half, cap, join, miterLimit, tolerance, &budget)
            }
        }

        for index in polygons.indices where area(polygons[index]) < 0 {
            polygons[index].reverse()
        }

        return polygons
    }

    private static func line(
        _ polygons: inout [[RasterPoint]], _ points: [RasterPoint], closed: Bool, _ half: Double, _ cap: Int, _ join: Int,
        _ miterLimit: Double, _ tolerance: Double, _ budget: inout Int
    ) {
        guard points.count >= 2 else { return }
        // The budget is counted as the polygons are made: one long line would else build them all before it is cut short.
        let segments = closed ? points.count : points.count - 1
        var segment = 0
        while segment < segments && budget >= 0 {
            let index = segment
            segment += 1
            budget -= 4
            let a = points[index]
            let b = points[(index + 1) % points.count]
            let (nx, ny) = normal(a, b)
            polygons.append([
                (a.x + nx * half, a.y + ny * half), (b.x + nx * half, b.y + ny * half),
                (b.x - nx * half, b.y - ny * half), (a.x - nx * half, a.y - ny * half),
            ])
        }

        // Joins at the inner points, and where a closed line meets itself.
        var before = polygons.count
        var index = closed ? 0 : 1
        while index < (closed ? points.count : points.count - 1) && budget >= 0 {
            let previous = points[(index - 1 + points.count) % points.count]
            Self.join(&polygons, previous, points[index], points[(index + 1) % points.count], half, join, miterLimit, tolerance)
            while before < polygons.count {
                budget -= polygons[before].count
                before += 1
            }
            index += 1
        }

        if !closed {
            Self.cap(&polygons, points[1], points[0], half, cap, tolerance)
            Self.cap(&polygons, points[points.count - 2], points[points.count - 1], half, cap, tolerance)
        }

        for index in before..<polygons.count { budget -= polygons[index].count }
    }

    private static func join(
        _ polygons: inout [[RasterPoint]], _ a: RasterPoint, _ p: RasterPoint, _ b: RasterPoint, _ half: Double, _ join: Int,
        _ miterLimit: Double, _ tolerance: Double
    ) {
        let (n0x, n0y) = normal(a, p)
        let (n1x, n1y) = normal(p, b)
        let (d0x, d0y) = (n0y, -n0x)
        let (d1x, d1y) = (n1y, -n1x)
        let cross: Double = d0x * d1y - d0y * d1x
        let dot: Double = d0x * d1x + d0y * d1y
        if abs(cross) < 1e-9 && dot > 0 { return }

        if join == 1 {
            polygons.append(circle(p, half, tolerance))
            return
        }

        // The outer side is right of a left turn (the normal points left of the direction).
        let side: Double = cross > 0 ? -1 : 1
        let outer0: RasterPoint = (p.x + side * n0x * half, p.y + side * n0y * half)
        let outer1: RasterPoint = (p.x + side * n1x * half, p.y + side * n1y * half)

        // The miter's length over the line width is 1 / sin(θ/2), θ the angle between the segments (cos θ = -dot).
        let sinHalf = max(0, (1 + dot) / 2).squareRoot()
        if join == 0 && sinHalf > 1e-9 && 1 / sinHalf <= miterLimit {
            let scale: Double = half / (1 + n0x * n1x + n0y * n1y)
            let tip: RasterPoint = (p.x + side * (n0x + n1x) * scale, p.y + side * (n0y + n1y) * scale)
            polygons.append([p, outer0, tip, outer1])
        } else {
            polygons.append([p, outer0, outer1])
            if abs(cross) < 1e-9 {
                polygons.append([p, (p.x - side * n0x * half, p.y - side * n0y * half), (p.x - side * n1x * half, p.y - side * n1y * half)])
            }
        }
    }

    private static func cap(_ polygons: inout [[RasterPoint]], _ from: RasterPoint, _ end: RasterPoint, _ half: Double, _ cap: Int, _ tolerance: Double) {
        if cap == 1 {
            polygons.append(circle(end, half, tolerance))
        } else if cap == 2 {
            let (nx, ny) = normal(from, end)
            let (dx, dy) = (ny, -nx)
            let left: RasterPoint = (end.x + nx * half, end.y + ny * half)
            let right: RasterPoint = (end.x - nx * half, end.y - ny * half)
            polygons.append([left, (left.x + dx * half, left.y + dy * half), (right.x + dx * half, right.y + dy * half), right])
        }
    }

    /// The unit normal left of the direction from `a` to `b`.
    private static func normal(_ a: RasterPoint, _ b: RasterPoint) -> RasterPoint {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = (dx * dx + dy * dy).squareRoot()
        return length > 0 ? (-dy / length, dx / length) : (0, 0)
    }

    static func circle(_ center: RasterPoint, _ radius: Double, _ tolerance: Double) -> [RasterPoint] {
        let steps = radius > tolerance ? clampToInt((Double.pi / acos(1 - tolerance / radius)).rounded(.up), 8, 256) : 8
        var points: [RasterPoint] = []
        points.reserveCapacity(steps)
        for step in 0..<steps {
            let angle = 2 * Double.pi * Double(step) / Double(steps)
            points.append((center.x + radius * cos(angle), center.y + radius * sin(angle)))
        }

        return points
    }

    private static func dash(_ points: [RasterPoint], _ dashes: [Double], _ phase: Double, _ budget: Int) -> [[RasterPoint]] {
        let period = dashes.reduce(0, +)
        var length = 0.0
        for index in 1..<points.count { length += distance(points[index - 1], points[index]) }

        // Too many pieces (a tiny pattern on a long line) are as good as a solid line.
        if !(period > 0) || length / period * Double(dashes.count) > Double(min(maxDashPieces, budget / 4)) {
            return [points]
        }

        var at = phase.truncatingRemainder(dividingBy: period)
        if at < 0 { at += period }
        var dash = 0
        while at >= dashes[dash] {
            at -= dashes[dash]
            dash = (dash + 1) % dashes.count
        }

        var left = dashes[dash] - at
        var on = dash % 2 == 0
        var pieces: [[RasterPoint]] = []
        var current: [RasterPoint]? = on ? [points[0]] : nil
        for index in 1..<points.count {
            let from = points[index - 1]
            let to = points[index]
            let segment = distance(from, to)
            var done = 0.0
            while segment - done > left {
                done += left
                let t = done / segment
                let point: RasterPoint = (from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t)
                if on {
                    current!.append(point)
                    pieces.append(current!)
                    current = nil
                } else {
                    current = [point]
                }

                on.toggle()
                dash = (dash + 1) % dashes.count
                left = dashes[dash]
            }

            left -= segment - done
            current?.append(to)
        }

        if let current, current.count > 1 { pieces.append(current) }
        return pieces
    }

    private static func distinct(_ points: [RasterPoint]) -> [RasterPoint] {
        var result: [RasterPoint] = []
        result.reserveCapacity(points.count)
        for point in points where result.isEmpty || result[result.count - 1] != point {
            result.append(point)
        }

        return result
    }

    private static func distance(_ a: RasterPoint, _ b: RasterPoint) -> Double {
        let dx: Double = b.x - a.x
        let dy: Double = b.y - a.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func area(_ polygon: [RasterPoint]) -> Double {
        var sum = 0.0
        for index in polygon.indices {
            let (x0, y0) = polygon[index]
            let (x1, y1) = polygon[(index + 1) % polygon.count]
            sum += x0 * y1 - x1 * y0
        }

        return sum
    }
}

/// A point in device pixels or user space.
typealias RasterPoint = (x: Double, y: Double)

/// `value` within `low`...`high` as an integer; NaN is `low` (Swift traps where .NET converts NaN).
func clampToInt(_ value: Double, _ low: Int, _ high: Int) -> Int {
    value.isNaN ? low : Int(min(max(value, Double(low)), Double(high)))
}

/// Turns polygons in device pixels into coverage: 16 sample lines a pixel row, each crossed exactly in x, with the
/// non-zero or even-odd rule (ADR-0053 phase 7a).
final class ScanlineRasterizer {
    private static let samples = 16
    private static let sampleWeight: Float = 1 / Float(samples)

    private struct Edge {
        let x0, y0, x1, y1: Double
        let winding: Int

        func x(at y: Double) -> Double { x0 + (y - y0) * (x1 - x0) / (y1 - y0) }
    }

    private let width: Int
    private let height: Int
    private var cover: [Float]
    private var run: [Float]
    private var edges: [Edge] = []
    private var active: [Int] = []
    private var crossings: [(x: Double, winding: Int)] = []

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        cover = [Float](repeating: 0, count: width + 2)
        run = [Float](repeating: 0, count: width + 2)
    }

    /// The number of edges of the current shape.
    var edgeCount: Int { edges.count }

    func clear() { edges.removeAll(keepingCapacity: true) }

    /// Adds a closed polygon in device pixels.
    func addPolygon(_ points: [RasterPoint]) {
        for index in points.indices {
            addLine(points[index], points[(index + 1) % points.count])
        }
    }

    func addLine(_ from: RasterPoint, _ to: RasterPoint) {
        // Coordinates beyond a trillion pixels are garbage; their differences would overflow to infinity.
        guard from.y != to.y, abs(from.x) < 1e12, abs(from.y) < 1e12, abs(to.x) < 1e12, abs(to.y) < 1e12 else { return }
        edges.append(from.y < to.y
            ? Edge(x0: from.x, y0: from.y, x1: to.x, y1: to.y, winding: 1)
            : Edge(x0: to.x, y0: to.y, x1: from.x, y1: from.y, winding: -1))
    }

    /// Calls `row` for every pixel row the shape touches with the coverage (0 to 1) of the pixels `x0` to `x1`;
    /// returns the pixels visited, the work it cost.
    @discardableResult
    func fill(evenOdd: Bool, budget: Int64 = .max, _ row: (_ y: Int, _ x0: Int, _ x1: Int, _ cover: [Float]) -> Void) -> Int64 {
        guard !edges.isEmpty else { return 0 }
        edges.sort { $0.y0 < $1.y0 }
        let samples = Self.samples
        let minY = max(0, Int(edges[0].y0.rounded(.down)))
        var maxY = -Double.infinity
        for edge in edges { maxY = max(maxY, edge.y1) }
        let lastRow = Int(min(Double(height - 1), maxY.rounded(.up)))
        var next = 0
        var work: Int64 = 0
        active.removeAll(keepingCapacity: true)
        var y = minY
        while y <= lastRow && work <= budget {
            defer { y += 1 }
            // Rows that no edge reaches are skipped.
            if active.isEmpty && next < edges.count && edges[next].y0 >= Double(y + 1) {
                y = Int(min(Double(lastRow), edges[next].y0.rounded(.down)))
            }

            work += Int64(samples)
            var left = Int.max, right = -1
            for sample in 0..<samples {
                let sampleY = Double(y) + (Double(sample) + 0.5) / Double(samples)
                while next < edges.count && edges[next].y0 <= sampleY {
                    active.append(next)
                    next += 1
                }

                var kept = 0
                for at in active.indices where edges[active[at]].y1 > sampleY {
                    active[kept] = active[at]
                    kept += 1
                }

                active.removeSubrange(kept...)
                if active.isEmpty {
                    if next >= edges.count { break }
                    continue
                }

                crossings.removeAll(keepingCapacity: true)
                for index in active {
                    let edge = edges[index]
                    if edge.y0 <= sampleY { crossings.append((edge.x(at: sampleY), edge.winding)) }
                }

                work += Int64(crossings.count)
                sortByX()
                var winding = 0
                var start = 0.0
                for (x, step) in crossings {
                    let wasInside = evenOdd ? winding & 1 != 0 : winding != 0
                    winding += step
                    let isInside = evenOdd ? winding & 1 != 0 : winding != 0
                    if !wasInside && isInside {
                        start = x
                    } else if wasInside && !isInside {
                        span(start, x, &left, &right)
                    }
                }
            }

            if right < left { continue }

            // Whole pixels were counted as a running sum, partial ones directly.
            // Unsafe buffers: the checked access to the stored arrays cost four times the time per pixel.
            cover.withUnsafeMutableBufferPointer { cover in
                run.withUnsafeMutableBufferPointer { run in
                    var sum: Float = 0
                    for x in left...right {
                        sum += run[x]
                        let value = cover[x] + sum
                        cover[x] = value < 0 ? 0 : value > 1 ? 1 : value
                        run[x] = 0
                    }

                    run[right + 1] = 0
                }
            }

            row(y, left, right, cover)
            cover.withUnsafeMutableBufferPointer { cover in
                for x in left...right { cover[x] = 0 }
            }
            work += Int64(right - left + 1)
        }

        return work
    }

    /// Insertion sort for the usual few crossings of a row, a full sort for many.
    private func sortByX() {
        if crossings.count > 16 {
            crossings.sort { $0.x < $1.x }
            return
        }

        var index = 1
        while index < crossings.count {
            let item = crossings[index]
            var at = index - 1
            while at >= 0 && crossings[at].x > item.x {
                crossings[at + 1] = crossings[at]
                at -= 1
            }

            crossings[at + 1] = item
            index += 1
        }
    }

    private func span(_ from: Double, _ to: Double, _ left: inout Int, _ right: inout Int) {
        let from = min(max(from, 0), Double(width))
        let to = min(max(to, 0), Double(width))
        guard to > from else { return }
        let first = Int(from)
        let last = Int(to)
        let weight = Self.sampleWeight
        if first == last {
            cover[first] += Float(to - from) * weight
        } else {
            cover[first] += Float(Double(first + 1) - from) * weight
            if last > first + 1 {
                run[first + 1] += weight
                run[last] -= weight
            }

            if last < width { cover[last] += Float(to - Double(last)) * weight }
        }

        left = min(left, first)
        right = max(right, min(last, width - 1))
    }
}

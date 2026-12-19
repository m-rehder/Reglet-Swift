import Foundation
import RegletCore
import RegletXml

/// The outlines of ODF drawing objects as the steps of a freeform: `svg:d`, `draw:points` and the
/// `draw:enhanced-geometry` of a custom shape with its equations (ODF 1.3 part 3, 19.145 and 19.171), and the place
/// `draw:transform` gives a shape.
enum OdtShapeGeometry {
    /// The unturned box of a shape, in points, and its clockwise rotation in degrees about its centre.
    struct Place {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var rotation = 0.0
    }

    /// The share of the radius at which the control points of a quarter ellipse lie.
    private static let quarter = 0.5522847498
    /// Hundredths of a millimetre per point.
    private static let hundredths = 2540.0 / 72.0
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg

    /// Collects steps in the coordinates of a view box.
    private struct Outline {
        typealias Step = (command: ShapePathCommand, x: Double, y: Double, x1: Double, y1: Double, x2: Double, y2: Double)
        private(set) var steps: [Step] = []
        private(set) var x = 0.0
        private(set) var y = 0.0
        private var start = (x: 0.0, y: 0.0)

        mutating func move(_ x: Double, _ y: Double) {
            start = (x, y)
            add(.moveTo, x, y)
        }

        mutating func line(_ x: Double, _ y: Double) { add(.lineTo, x, y) }

        mutating func curve(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double, _ y: Double) {
            add(.cubicTo, x, y, x1, y1, x2, y2)
        }

        mutating func quadratic(_ cx: Double, _ cy: Double, _ toX: Double, _ toY: Double) {
            let x1 = x + (2 * (cx - x) / 3), y1 = y + (2 * (cy - y) / 3)
            curve(x1, y1, toX + (2 * (cx - toX) / 3), toY + (2 * (cy - toY) / 3), toX, toY)
        }

        mutating func close() { add(.close, start.x, start.y) }

        /// An arc of the ellipse around (cx, cy); the angles count clockwise on the page, in radians.
        mutating func arc(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ start: Double, _ sweep: Double, move: Bool) {
            let x = cx + (rx * cos(start)), y = cy + (ry * sin(start))
            if move { self.move(x, y) } else { line(x, y) }
            guard start.isFinite, sweep.isFinite else { return }

            let sweep = min(max(sweep, -2 * Double.pi), 2 * Double.pi)
            let parts = max(1, Int(((abs(sweep) / (Double.pi / 2)) - 1e-9).rounded(.up)))
            let step = sweep / Double(parts)
            let reach = 4.0 / 3.0 * tan(step / 4)
            for part in 0..<parts {
                let from = start + (Double(part) * step), to = from + step
                let x1 = cx + (rx * (cos(from) - (reach * sin(from)))), y1 = cy + (ry * (sin(from) + (reach * cos(from))))
                let x2 = cx + (rx * (cos(to) + (reach * sin(to)))), y2 = cy + (ry * (sin(to) - (reach * cos(to))))
                curve(x1, y1, x2, y2, cx + (rx * cos(to)), cy + (ry * sin(to)))
            }
        }

        private mutating func add(
            _ command: ShapePathCommand, _ x: Double, _ y: Double, _ x1: Double = 0, _ y1: Double = 0, _ x2: Double = 0, _ y2: Double = 0
        ) {
            (self.x, self.y) = (x, y)
            steps.append((command, x, y, x1, y1, x2, y2))
        }

        /// The start and the box around all points, control points included; nil without any.
        func bounds() -> (startX: Double, startY: Double, left: Double, top: Double, right: Double, bottom: Double)? {
            guard let first = steps.first else { return nil }
            var box = (left: first.x, top: first.y, right: first.x, bottom: first.y)
            func include(_ x: Double, _ y: Double) {
                box = (min(box.left, x), min(box.top, y), max(box.right, x), max(box.bottom, y))
            }
            for step in steps {
                include(step.x, step.y)
                if step.command == .cubicTo {
                    include(step.x1, step.y1)
                    include(step.x2, step.y2)
                }
            }
            return (first.x, first.y, box.left, box.top, box.right, box.bottom)
        }

        /// The steps scaled from the view box to the size of the shape; nil without any or with a value out of range.
        func scale(_ box: [Double], _ width: Double, _ height: Double, mirrorX: Bool = false, mirrorY: Bool = false) -> [ShapePathStep]? {
            guard steps.first?.command == .moveTo, steps.allSatisfy({ step in
                let sum = abs(step.x) + abs(step.y) + abs(step.x1) + abs(step.y1) + abs(step.x2) + abs(step.y2)
                return sum < 1e12
            }) else { return nil }
            var failed = false
            func length(_ value: Double) -> Length {
                if let length = try? Length(points: value) { return length }
                failed = true
                return .zero
            }
            func atX(_ x: Double) -> Length { length((mirrorX ? box[2] - (x - box[0]) : x - box[0]) * width / box[2]) }
            func atY(_ y: Double) -> Length { length((mirrorY ? box[3] - (y - box[1]) : y - box[1]) * height / box[3]) }
            let result = steps.map { step -> ShapePathStep in
                switch step.command {
                case .close: return ShapePathStep(.close, x: .zero, y: .zero)
                case .cubicTo:
                    return ShapePathStep(
                        .cubicTo, x: atX(step.x), y: atY(step.y), x1: atX(step.x1), y1: atY(step.y1), x2: atX(step.x2), y2: atY(step.y2))
                default: return ShapePathStep(step.command, x: atX(step.x), y: atY(step.y))
                }
            }
            return failed ? nil : result
        }
    }

    /// The outline of `draw:path`, `draw:polygon` or `draw:polyline`; nil when it cannot be read.
    static func path(_ element: XmlElement, _ width: Length, _ height: Length) -> [ShapePathStep]? {
        guard let box = box(element.attribute(svg, "viewBox")), box[2] > 0, box[3] > 0 else { return nil }
        var outline = Outline()
        if let points = element.attribute(draw, "points") {
            let values = numbers(points)
            var index = 0
            while index + 1 < values.count {
                if index == 0 { outline.move(values[0], values[1]) } else { outline.line(values[index], values[index + 1]) }
                index += 2
            }
            if element.name.localName == "polygon", values.count > 1 { outline.close() }
        } else if !readSvgPath(element.attribute(svg, "d") ?? "", &outline) {
            return nil
        }
        return outline.scale(box, width.points, height.points)
    }

    /// The way of a connector that is not straight and the box around it, in points: LibreOffice writes it in `svg:d` in
    /// hundredths of a millimetre. Nil without one that leads from the start to the end of the connector.
    static func connector(_ element: XmlElement) -> (place: Place, steps: [ShapePathStep])? {
        func end(_ name: String) -> Double? { OdtStyleReading.parseLength(element.attribute(svg, name))?.points }
        var outline = Outline()
        guard element.name.localName == "connector", let data = element.attribute(svg, "d"),
              let x1 = end("x1"), let y1 = end("y1"), let x2 = end("x2"), let y2 = end("y2"),
              readSvgPath(data, &outline), let bounds = outline.bounds() else { return nil }
        let toX = x1 + ((outline.x - bounds.startX) / hundredths), toY = y1 + ((outline.y - bounds.startY) / hundredths)
        let width = bounds.right - bounds.left, height = bounds.bottom - bounds.top
        guard abs(toX - x2) < 1, abs(toY - y2) < 1,
              let steps = outline.scale(
                  [bounds.left, bounds.top, max(width, 1e-6), max(height, 1e-6)], width / hundredths, height / hundredths)
        else { return nil }
        let place = Place(
            x: x1 + ((bounds.left - bounds.startX) / hundredths), y: y1 + ((bounds.top - bounds.startY) / hundredths),
            width: width / hundredths, height: height / hundredths)
        return (place, steps)
    }

    /// Reads SVG path data without elliptical arcs, which no ODF writer uses here; false for anything else.
    private static func readSvgPath(_ data: String, _ outline: inout Outline) -> Bool {
        let tokens = tokens(data, svgToken)
        var index = 0
        var lastX = 0.0, lastY = 0.0
        var last: Character = " "
        while index < tokens.count {
            let name = tokens[index].first!
            index += 1
            let command = Character(name.uppercased())
            if command == "Z" {
                outline.close()
                last = command
                continue
            }
            let count: Int
            switch command {
            case "M", "L", "T": count = 2
            case "H", "V": count = 1
            case "S", "Q": count = 4
            case "C": count = 6
            default: return false
            }

            var first = true
            repeat {
                var p: [Double] = []
                for i in 0..<count {
                    guard index < tokens.count, let number = Double(tokens[index]) else { return false }
                    index += 1
                    let relative = name != command
                    p.append(number + (!relative ? 0 : command == "V" || (command != "H" && i % 2 == 1) ? outline.y : outline.x))
                }

                // The control point of a smooth curve mirrors the last one of a curve of the same kind before it.
                let smooth = (command == "S" && (last == "C" || last == "S")) || (command == "T" && (last == "Q" || last == "T"))
                let mirrorX = smooth ? (2 * outline.x) - lastX : outline.x
                let mirrorY = smooth ? (2 * outline.y) - lastY : outline.y
                switch command {
                case "M" where first: outline.move(p[0], p[1])
                case "M", "L": outline.line(p[0], p[1])
                case "H": outline.line(p[0], outline.y)
                case "V": outline.line(outline.x, p[0])
                case "C":
                    (lastX, lastY) = (p[2], p[3])
                    outline.curve(p[0], p[1], p[2], p[3], p[4], p[5])
                case "S":
                    (lastX, lastY) = (p[0], p[1])
                    outline.curve(mirrorX, mirrorY, p[0], p[1], p[2], p[3])
                case "Q":
                    (lastX, lastY) = (p[0], p[1])
                    outline.quadratic(p[0], p[1], p[2], p[3])
                default:
                    (lastX, lastY) = (mirrorX, mirrorY)
                    outline.quadratic(mirrorX, mirrorY, p[0], p[1])
                }
                last = command
                first = false
            } while index < tokens.count && !tokens[index].first!.isLetter
        }
        return true
    }

    /// The outline of a custom shape and whether it is filled; nil when its path cannot be read.
    // shortcut: the stretch points of a shape are not used, so its corners are stretched with it; add them when that shows.
    static func enhanced(_ geometry: XmlElement, _ width: Length, _ height: Length) -> (steps: [ShapePathStep], filled: Bool)? {
        let logicalWidth = width.points * hundredths, logicalHeight = height.points * hundredths
        var box = box(geometry.attribute(svg, "viewBox")) ?? [0, 0, 0, 0]
        if box[2] <= 0 || box[3] <= 0 {
            // Shapes from Office Open XML have no view box: their path counts in its own size or in hundredths of a millimetre.
            let own = numbers(geometry.attributes.first { $0.name.localName == "sub-view-size" }?.value)
            box = own.count >= 2 && own[0] > 0 && own[1] > 0 ? [0, 0, own[0], own[1]] : [0, 0, logicalWidth, logicalHeight]
        }

        let formulas = Formulas(geometry, box, logicalWidth, logicalHeight)
        let tokens = tokens(geometry.attribute(draw, "enhanced-path") ?? "", enhancedToken)
        var outline = Outline()
        var index = 0
        var filled = false, unfilled = false, drawn = false
        while index < tokens.count {
            let command = tokens[index]
            index += 1
            let count: Int
            switch command {
            case "Z":
                outline.close()
                continue
            case "F":
                unfilled = true
                continue
            case "S":
                continue
            case "N":
                filled = filled || (drawn && !unfilled)
                drawn = false
                unfilled = false
                continue
            case "M", "L", "X", "Y": count = 2
            case "Q": count = 4
            case "C", "T", "U": count = 6
            case "A", "B", "W", "V": count = 8
            default: return nil
            }

            drawn = true
            var pass = 0
            repeat {
                var p: [Double] = []
                for _ in 0..<count {
                    guard index < tokens.count else { return nil }
                    let value = formulas.value(tokens[index])
                    index += 1
                    guard value.isFinite else { return nil }
                    p.append(value)
                }

                switch command {
                case "M" where pass == 0: outline.move(p[0], p[1])
                case "M", "L": outline.line(p[0], p[1])
                case "C": outline.curve(p[0], p[1], p[2], p[3], p[4], p[5])
                case "Q": outline.quadratic(p[0], p[1], p[2], p[3])
                case "X", "Y":
                    // A quarter ellipse that leaves along the x axis (X) or the y axis (Y); further ones take turns.
                    let x = outline.x, y = outline.y
                    if (command == "X") == (pass % 2 == 0) {
                        outline.curve(x + (quarter * (p[0] - x)), y, p[0], p[1] + (quarter * (y - p[1])), p[0], p[1])
                    } else {
                        outline.curve(x, y + (quarter * (p[1] - y)), p[0] + (quarter * (x - p[0])), p[1], p[0], p[1])
                    }
                case "T", "U":
                    outline.arc(p[0], p[1], p[2], p[3], p[4] * Double.pi / 180, (p[5] - p[4]) * Double.pi / 180, move: command == "U")
                default:
                    // The box of the ellipse and the directions of the start and the end; A and B run against the clock.
                    let cx = (p[0] + p[2]) / 2, cy = (p[1] + p[3]) / 2, rx = abs(p[2] - p[0]) / 2, ry = abs(p[3] - p[1]) / 2
                    if rx == 0 || ry == 0 { return nil }
                    let start = atan2((p[5] - cy) / ry, (p[4] - cx) / rx)
                    var sweep = atan2((p[7] - cy) / ry, (p[6] - cx) / rx) - start
                    let clockwise = command == "W" || command == "V"
                    if clockwise && sweep <= 0 { sweep += 2 * Double.pi } else if !clockwise && sweep >= 0 { sweep -= 2 * Double.pi }
                    outline.arc(cx, cy, rx, ry, start, sweep, move: command == "B" || command == "V")
                }
                pass += 1
            } while index < tokens.count && !isCommand(tokens[index])
        }

        guard let steps = outline.scale(
            box, width.points, height.points, mirrorX: geometry.attribute(draw, "mirror-horizontal") == "true",
            mirrorY: geometry.attribute(draw, "mirror-vertical") == "true") else { return nil }
        return (steps, filled || (drawn && !unfilled))
    }

    private static func isCommand(_ token: String) -> Bool { token.count == 1 && ("A"..."Z").contains(token) }

    /// The place of a shape with `draw:transform`. Nil for a transform that cannot be read; a slant is left out and
    /// `exact` false.
    static func transform(
        _ transform: String, _ width: Double, _ height: Double, length: (String) -> Double?
    ) -> (place: Place?, exact: Bool) {
        var exact = true
        var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0
        let whole = NSRange(transform.startIndex..., in: transform)
        let matches = transformStep.matches(in: transform, range: whole)
        let rest = transformStep.stringByReplacingMatches(in: transform, range: whole, withTemplate: "")
        guard !matches.isEmpty, rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,")).isEmpty else { return (nil, true) }

        for match in matches {
            let name = String(transform[Range(match.range(at: 1), in: transform)!])
            let values = transform[Range(match.range(at: 2), in: transform)!]
                .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init)
            func number(_ index: Int, _ missing: Double = .nan) -> Double { index >= values.count ? missing : Double(values[index]) ?? .nan }
            func distance(_ index: Int) -> Double { index >= values.count ? 0 : length(values[index]) ?? .nan }
            let next: (a: Double, b: Double, c: Double, d: Double, e: Double, f: Double)
            switch name {
            case "rotate":
                // ODF turns against the clock.
                let sine = sin(-number(0)), cosine = cos(-number(0))
                next = (cosine, sine, -sine, cosine, 0, 0)
            case "translate": next = (1, 0, 0, 1, distance(0), distance(1))
            case "scale": next = (number(0), 0, 0, number(1, number(0)), 0, 0)
            case "skewX", "skewY":
                exact = exact && abs(number(0)) < 0.01
                continue
            default: next = (number(0), number(1), number(2), number(3), distance(4), distance(5))
            }

            // The steps work on the shape one after the other, from left to right.
            let nextA = (next.a * a) + (next.c * b), nextB = (next.b * a) + (next.d * b)
            let nextC = (next.a * c) + (next.c * d), nextD = (next.b * c) + (next.d * d)
            let nextE = (next.a * e) + (next.c * f) + next.e, nextF = (next.b * e) + (next.d * f) + next.f
            (a, b, c, d, e, f) = (nextA, nextB, nextC, nextD, nextE, nextF)
        }

        let newWidth = width * ((a * a) + (b * b)).squareRoot(), newHeight = height * ((c * c) + (d * d)).squareRoot()
        let centerX = (a * width / 2) + (c * height / 2) + e, centerY = (b * width / 2) + (d * height / 2) + f
        let rotation = atan2(b, a) * 180 / Double.pi
        guard (newWidth + newHeight + centerX + centerY + rotation).isFinite else { return (nil, exact) }
        return (Place(
            x: centerX - (newWidth / 2), y: centerY - (newHeight / 2), width: newWidth, height: newHeight, rotation: rotation), exact)
    }

    private static func numbers(_ text: String?) -> [Double] {
        (text ?? "").split(whereSeparator: { $0 == " " || $0 == "," || $0.isNewline || $0 == "\t" }).map { Double($0) ?? .nan }
    }

    private static func box(_ viewBox: String?) -> [Double]? {
        let box = numbers(viewBox)
        return box.count == 4 && box.allSatisfy { $0.isFinite } ? box : nil
    }

    /// The values of the equations, modifiers and names a custom shape path refers to; NaN for anything invalid.
    private final class Formulas {
        /// The most parentheses, functions and equations inside one another.
        private static let maxDepth = 256
        private var depth = 0
        private var values: [String: Double] = [:]
        private var equations: [String: String] = [:]
        private let modifiers: [Double]
        private let box: [Double]
        private let logicalWidth: Double
        private let logicalHeight: Double

        init(_ geometry: XmlElement, _ box: [Double], _ logicalWidth: Double, _ logicalHeight: Double) {
            self.box = box
            self.logicalWidth = logicalWidth
            self.logicalHeight = logicalHeight
            modifiers = numbers(geometry.attribute(draw, "modifiers"))
            for equation in geometry.elements where equation.name.namespace == draw && equation.name.localName == "equation" {
                let name = equation.attribute(draw, "name") ?? ""
                if equations[name] == nil { equations[name] = equation.attribute(draw, "formula") ?? "" }
            }
        }

        /// A number, `$n`, `?name` or a named value.
        func value(_ token: String) -> Double {
            if token.hasPrefix("$") {
                guard let index = Int(token.dropFirst()), modifiers.indices.contains(index) else { return .nan }
                return modifiers[index]
            }
            if token.hasPrefix("?") {
                let name = String(token.dropFirst())
                if let known = values[name] { return known }
                values[name] = .nan // what an equation that refers to itself finds
                guard let formula = equations[name] else { return .nan }
                var parser = Parser(formulas: self, tokens: tokens(formula, formulaToken))
                let value = parser.evaluate()
                values[name] = value
                return value
            }
            switch token {
            case "pi": return Double.pi
            case "left": return box[0]
            case "top": return box[1]
            case "right": return box[0] + box[2]
            case "bottom": return box[1] + box[3]
            case "width": return box[2]
            case "height": return box[3]
            case "xstretch", "ystretch": return 0
            case "hasstroke", "hasfill": return 1
            case "logwidth": return logicalWidth
            case "logheight": return logicalHeight
            default: return token.first!.isLetter ? .nan : Double(token) ?? .nan
            }
        }

        /// Evaluates one `draw:formula`: + - * /, parentheses, the functions of ODF and the values above.
        private struct Parser {
            let formulas: Formulas
            let tokens: [String]
            var index = 0

            init(formulas: Formulas, tokens: [String]) {
                self.formulas = formulas
                self.tokens = tokens
            }

            private var next: String { index < tokens.count ? tokens[index] : "" }

            mutating func evaluate() -> Double {
                let value = sum()
                return index == tokens.count ? value : .nan
            }

            private mutating func take(_ token: String) -> Bool {
                guard next == token else { return false }
                index += 1
                return true
            }

            private mutating func sum() -> Double {
                var value = product()
                while true {
                    if take("+") { value += product() } else if take("-") { value -= product() } else { return value }
                }
            }

            private mutating func product() -> Double {
                var value = factor()
                while true {
                    if take("*") { value *= factor() } else if take("/") { value /= factor() } else { return value }
                }
            }

            private mutating func factor() -> Double {
                guard formulas.depth < Formulas.maxDepth else { return .nan }
                formulas.depth += 1
                defer { formulas.depth -= 1 }
                if take("-") { return -factor() }
                if take("+") { return factor() }
                if take("(") {
                    let inner = sum()
                    return take(")") ? inner : .nan
                }
                let token = next
                if token.isEmpty { return .nan }
                index += 1
                if !take("(") { return formulas.value(token) }

                var arguments: [Double] = []
                repeat { arguments.append(sum()) } while take(",")
                guard take(")") else { return .nan }
                switch (token, arguments.count) {
                case ("abs", 1): return abs(arguments[0])
                case ("sqrt", 1): return arguments[0].squareRoot()
                case ("sin", 1): return sin(arguments[0])
                case ("cos", 1): return cos(arguments[0])
                case ("tan", 1): return tan(arguments[0])
                case ("atan", 1): return atan(arguments[0])
                case ("atan2", 2): return atan2(arguments[0], arguments[1])
                case ("min", 2): return arguments.contains { $0.isNaN } ? .nan : min(arguments[0], arguments[1])
                case ("max", 2): return arguments.contains { $0.isNaN } ? .nan : max(arguments[0], arguments[1])
                case ("if", 3): return arguments[0] > 0 ? arguments[1] : arguments[2]
                default: return .nan
                }
            }
        }
    }

    private static func tokens(_ text: String, _ regex: NSRegularExpression) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    private static let svgToken = try! NSRegularExpression(pattern: #"[A-Za-z]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?"#)
    private static let enhancedToken = try! NSRegularExpression(
        pattern: #"[?$]\w+|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?|[a-z]+\w*|[A-Z]"#)
    private static let formulaToken = try! NSRegularExpression(
        pattern: #"[?$]\w+|(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?|[A-Za-z]\w*|[^\s]"#)
    private static let transformStep = try! NSRegularExpression(pattern: #"([A-Za-z]+)\s*\(([^)]*)\)"#)
}

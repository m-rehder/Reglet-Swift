import Foundation

/// A thing a laid-out formula consists of; positions are measured from the left edge, upward from the baseline.
package enum MathItem {
    /// A run of text with its baseline start point and size.
    case glyphs(text: String, italic: Bool, x: Double, y: Double, size: Double)
    /// A filled bar (fraction bar, root bar): left edge, bottom edge, width and thickness.
    case rule(x: Double, y: Double, width: Double, thickness: Double)
    /// An open stroked path (root hook, big operators).
    case path(points: [(x: Double, y: Double)], thickness: Double)
}

/// A laid-out part: its size and what to draw, relative to its own left edge and baseline.
package struct MathBox {
    package var width = 0.0
    package var ascent = 0.0
    package var descent = 0.0
    package var items: [MathItem] = []

    package var height: Double { ascent + descent }

    mutating func add(_ child: MathBox, _ x: Double, _ y: Double) {
        for item in child.items {
            switch item {
            case let .glyphs(text, italic, gx, gy, size): items.append(.glyphs(text: text, italic: italic, x: gx + x, y: gy + y, size: size))
            case let .rule(rx, ry, w, t): items.append(.rule(x: rx + x, y: ry + y, width: w, thickness: t))
            case let .path(points, t): items.append(.path(points: points.map { ($0.x + x, $0.y + y) }, thickness: t))
            }
        }
        ascent = max(ascent, child.ascent + y)
        descent = max(descent, child.descent - y)
        width = max(width, x + child.width)
    }
}

/// A simple TeX-like layout of a formula (ADR-0031), mirroring the .NET `MathLayout`. The width of text comes from the
/// caller, so the PDF can use the metrics of the document font and the ODT writer an estimate for the frame size.
package struct MathLayout {
    private static let binaryOperators = "+-−=±×÷<>≤≥≠≈·∓∗"
    private let measure: (String, Bool, Double) -> Double

    package init(measure: @escaping (String, Bool, Double) -> Double) { self.measure = measure }

    /// The estimate of the text width used where no font is at hand (ODT frame size).
    package static func estimateWidth(_ text: String, _ italic: Bool, _ size: Double) -> Double {
        var sum = 0.0
        for scalar in text.utf16 {
            let unit = UnicodeScalar(scalar)
            let character = Character(unit ?? " ")
            // As .NET's char.IsDigit and char.IsLetter: by general category, so "²" is no digit.
            let category = unit?.properties.generalCategory
            if category == .decimalNumber || character == " " { sum += 0.5 }
            else if [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(category) { sum += 0.55 }
            else if binaryOperators.contains(character) { sum += 0.6 }
            else { sum += 0.4 }
        }
        return sum * size
    }

    package func layout(_ node: MathNode, _ size: Double) -> MathBox {
        switch node {
        case let text as MathText where text.text == "−" || text.text == "-":
            // The minus sign is drawn as a bar: the standard fonts have no U+2212.
            var box = MathBox(width: 0.55 * size, ascent: 0.75 * size, descent: 0.25 * size)
            box.items.append(.rule(x: 0.05 * size, y: 0.25 * size - 0.03 * size, width: 0.45 * size, thickness: 0.06 * size))
            return box
        case let text as MathText:
            let italic = text.style == .italic
            var box = MathBox(width: measure(text.text, italic, size), ascent: 0.75 * size, descent: 0.25 * size)
            box.items.append(.glyphs(text: text.text, italic: italic, x: 0, y: 0, size: size))
            return box
        case let row as MathRow:
            return sequence(row.items, size)
        case let fraction as MathFraction:
            let num = layout(fraction.numerator, size)
            let den = layout(fraction.denominator, size)
            let axis = 0.25
            let thickness = 0.05 * size
            let gap = 0.15 * size
            let width = max(num.width, den.width) + 0.2 * size
            var box = MathBox(width: width)
            box.items.append(.rule(x: 0, y: axis * size - thickness / 2, width: width, thickness: thickness))
            box.add(num, (width - num.width) / 2, axis * size + thickness / 2 + gap + num.descent)
            box.add(den, (width - den.width) / 2, axis * size - thickness / 2 - gap - den.ascent)
            box.ascent = max(box.ascent, axis * size + thickness)
            return box
        case let script as MathScript:
            let box = layout(script.base, size)
            return scripts(box, script.subscriptNode, script.superscript, size, box.width)
        case let radical as MathRadical:
            return makeRadical(radical, size)
        case let nary as MathNary:
            return makeNary(nary, size)
        case let delimiter as MathDelimiter:
            return delimited(delimiter, size)
        default:
            return MathBox()
        }
    }

    private func sequence(_ items: [MathNode], _ size: Double) -> MathBox {
        var box = MathBox()
        var x = 0.0
        for item in items {
            let child = layout(item, size)
            var isOperator = false
            if let text = item as? MathText, text.text.count == 1, let first = text.text.first,
               MathLayout.binaryOperators.contains(first) { isOperator = true }
            if isOperator { x += 0.2 * size }
            box.add(child, x, 0)
            x += child.width + (isOperator ? 0.2 * size : 0)
        }
        box.width = x
        return box
    }

    private func scripts(_ start: MathBox, _ subscriptNode: MathNode?, _ superscript: MathNode?, _ size: Double, _ x: Double) -> MathBox {
        var box = start
        let small = size * 0.7
        let sup = superscript.map { layout($0, small) }
        let sub = subscriptNode.map { layout($0, small) }
        let supShift = max(0.4 * size, box.ascent - 0.45 * small)
        var subShift = max(0.22 * size, box.descent + 0.1 * size)
        if let sup, let sub {
            let gap = (supShift - sup.descent) - (-subShift + sub.ascent)
            if gap < 0.15 * size { subShift += 0.15 * size - gap }
        }
        var width = x
        if let sup {
            box.add(sup, x, supShift)
            width = max(width, x + sup.width)
        }
        if let sub {
            box.add(sub, x, -subShift)
            width = max(width, x + sub.width)
        }
        box.width = width + 0.05 * size
        return box
    }

    private func makeRadical(_ radical: MathRadical, _ size: Double) -> MathBox {
        let body = layout(radical.radicand, size)
        let degree = radical.degree.map { layout($0, size * 0.5) }
        let top = body.ascent + 0.15 * size
        let bottom = -body.descent
        let lead = degree.map { max(0, $0.width - 0.3 * size) } ?? 0
        let thickness = 0.05 * size
        var box = MathBox()
        let hook: [(x: Double, y: Double)] = [
            (lead, bottom + 0.45 * (top - bottom)),
            (lead + 0.15 * size, bottom + 0.4 * (top - bottom)),
            (lead + 0.3 * size, bottom),
            (lead + 0.55 * size, top),
        ]
        box.items.append(.path(points: hook, thickness: thickness))
        box.items.append(.rule(x: lead + 0.55 * size, y: top - thickness, width: body.width + 0.15 * size, thickness: thickness))
        box.add(body, lead + 0.6 * size, 0)
        if let degree { box.add(degree, 0, bottom + 0.6 * (top - bottom)) }
        box.ascent = max(box.ascent, top)
        box.width = lead + 0.6 * size + body.width + 0.15 * size
        return box
    }

    private func makeNary(_ nary: MathNary, _ size: Double) -> MathBox {
        let opBox = MathLayout.operatorShape(nary.op, size)
        var head: MathBox
        if nary.limitsAbove {
            let small = size * 0.7
            let upper = nary.upper.map { layout($0, small) }
            let lower = nary.lower.map { layout($0, small) }
            let width = max(opBox.width, max(upper?.width ?? 0, lower?.width ?? 0))
            head = MathBox(width: width)
            head.add(opBox, (width - opBox.width) / 2, 0)
            if let upper { head.add(upper, (width - upper.width) / 2, opBox.ascent + 0.1 * size + upper.descent) }
            if let lower { head.add(lower, (width - lower.width) / 2, -opBox.descent - 0.1 * size - lower.ascent) }
        } else {
            head = scripts(opBox, nary.lower, nary.upper, size, opBox.width)
            head.width += 0.1 * size
        }
        let body = layout(nary.body, size)
        var box = MathBox()
        box.add(head, 0, 0)
        box.add(body, head.width + 0.15 * size, 0)
        return box
    }

    /// The big operator as vector strokes (no math font is needed), centred on the formula axis.
    private static func operatorShape(_ op: Character, _ size: Double) -> MathBox {
        let integral = "∫∬∭∮".contains(op)
        let count = op == "∬" ? 2 : op == "∭" ? 3 : 1
        let w = integral ? 0.55 * size : 0.9 * size
        let h = integral ? 1.9 * size : 1.25 * size
        let thickness = (integral ? 0.075 : 0.07) * size
        let bottom = 0.25 * size - h / 2
        var box = MathBox(width: w + Double(count - 1) * 0.35 * w, ascent: bottom + h, descent: -bottom)

        func line(_ dx: Double, _ points: [(Double, Double)]) {
            box.items.append(.path(points: points.map { (dx + $0.0 * w, bottom + $0.1 * h) }, thickness: thickness))
        }

        switch op {
        case "∑": line(0, [(1, 0.9), (1, 1), (0, 1), (0.55, 0.5), (0, 0), (1, 0), (1, 0.1)])
        case "∏":
            line(0, [(0, 1), (1, 1)])
            line(0, [(0.15, 1), (0.15, 0)])
            line(0, [(0.85, 1), (0.85, 0)])
        case "⋃": line(0, [(0, 1), (0, 0.4), (0.1, 0.15), (0.3, 0.02), (0.5, 0), (0.7, 0.02), (0.9, 0.15), (1, 0.4), (1, 1)])
        case "⋂": line(0, [(0, 0), (0, 0.6), (0.1, 0.85), (0.3, 0.98), (0.5, 1), (0.7, 0.98), (0.9, 0.85), (1, 0.6), (1, 0)])
        default:
            for i in 0..<count {
                line(Double(i) * 0.35 * w, [(0.88, 0.88), (0.78, 0.98), (0.65, 0.97), (0.57, 0.85), (0.5, 0.55), (0.43, 0.15), (0.35, 0.03), (0.22, 0.02), (0.12, 0.12)])
            }
            if op == "∮" {
                // A ring around the stem; the angle in its own value keeps the type checker fast on Linux.
                line(0, (0..<13).map { (k: Int) -> (Double, Double) in
                    let angle = Double(k) * Double.pi / 6
                    return (0.5 + 0.45 * cos(angle), 0.45 + 0.1 * sin(angle) * 1.8)
                })
            }
        }
        return box
    }

    private static func bracketWidth(_ bracket: Character) -> Double {
        switch bracket {
        case "|": return 0.2
        case "‖": return 0.3
        case "⌊", "⌋", "⌈", "⌉", "⟨", "⟩": return 0.4
        default: return 0.35
        }
    }

    private func delimited(_ delimiter: MathDelimiter, _ size: Double) -> MathBox {
        var content = MathBox()
        var x = 0.0
        for (index, item) in delimiter.items.enumerated() {
            if index > 0 {
                let comma = layout(try! MathText(",", style: .normal), size)
                content.add(comma, x, 0)
                x += comma.width + 0.15 * size
            }
            let child = layout(item, size)
            content.add(child, x, 0)
            x += child.width
        }
        content.width = x
        let glyph = max(size, content.height)
        let center = (content.ascent - content.descent) / 2
        var box = MathBox()
        var left = 0.0
        if let open = delimiter.open {
            box.items.append(.glyphs(text: String(open), italic: false, x: 0, y: center - 0.25 * glyph, size: glyph))
            left = MathLayout.bracketWidth(open) * glyph
            box.width = left
        }
        box.add(content, left, 0)
        box.width = left + content.width
        if let close = delimiter.close {
            box.items.append(.glyphs(text: String(close), italic: false, x: box.width, y: center - 0.25 * glyph, size: glyph))
            box.width += MathLayout.bracketWidth(close) * glyph
        }
        box.ascent = max(box.ascent, center + 0.5 * glyph)
        box.descent = max(box.descent, 0.5 * glyph - center)
        return box
    }
}

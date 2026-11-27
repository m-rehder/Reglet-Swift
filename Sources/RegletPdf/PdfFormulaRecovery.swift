import Foundation
import RegletCore

extension PdfDocumentReader {
    private static let relations = Array("=≈≠≤≥∼∝→⇒⇔<>≡≃")
    private static let wordPattern = try! NSRegularExpression(pattern: "\\p{L}{6,}")
    private static let numericPattern = try! NSRegularExpression(pattern: "\\d+[.,]?\\d*")
    private static let equationNumber = try! NSRegularExpression(pattern: "[,.;]?\\(\\d+(\\.\\d+)?[a-z]?\\)$")

    private static func utf16Length(_ text: String) -> Int { text.utf16.count }

    private static func median<T: Comparable>(_ values: [T]) -> T { values.sorted()[values.count / 2] }

    /// ADR-0034: replaces clusters of lines that form a display formula (around a fraction bar or a sum with limits, or a
    /// short line with a relation sign) with one line that carries an `Equation`.
    static func recoverFormulas(
        _ lines: [Line], _ rules: [PdfTextSegment], _ ink: [PdfTextSegment], _ warnings: inout [ReadWarning]
    ) throws -> [Line] {
        if lines.isEmpty { return lines }

        var parent = Array(0..<lines.count)
        func find(_ i: Int) -> Int {
            if parent[i] != i { parent[i] = find(parent[i]) }
            return parent[i]
        }
        func union(_ a: Int, _ b: Int) { parent[find(a)] = find(b) }
        var seeds: [Int] = []
        func addSeed(_ i: Int) { if !seeds.contains(i) { seeds.append(i) } }
        func isText(_ i: Int) -> Bool { lines[i].image == nil && !lines[i].segments.isEmpty }
        func minX(_ i: Int) -> Double { lines[i].segments.map(\.x).min()! }
        func maxX(_ i: Int) -> Double { lines[i].segments.map(\.endX).max()! }
        func overlaps(_ i: Int, _ from: Double, _ to: Double) -> Bool { maxX(i) > from - 1 && minX(i) < to + 1 }

        // Fraction bars: the main line sits just under the bar, numerator lines above, denominator lines below.
        for rule in rules where rule.endX - rule.x >= 4 && rule.endX - rule.x <= 220 {
            let near = (0..<lines.count).filter { isText($0) && overlaps($0, rule.x - 3 * lines[$0].size, rule.endX + 3 * lines[$0].size) }
            let mains = near.filter { abs(lines[$0].y - (rule.y - 0.25 * lines[$0].size)) <= 0.2 * lines[$0].size }
            guard let main = mains.first else { continue }
            let size = lines[main].size
            let above = near.filter {
                $0 != main && overlaps($0, rule.x, rule.endX) && lines[$0].y > rule.y + 0.1 * size && lines[$0].y <= rule.y + 1.7 * size
            }
            let below = near.filter {
                $0 != main && overlaps($0, rule.x, rule.endX) && lines[$0].y < lines[main].y - 0.3 * size && lines[$0].y >= rule.y - 1.7 * size
            }
            if above.isEmpty || below.isEmpty { continue }
            for member in above + below { union(main, member) }
            addSeed(main)
        }

        // Big operators: lines with limits above and below (a limit line may also hold the limits of a neighbour).
        for i in 0..<lines.count where isText(i) {
            for op in lines[i].segments where op.text.count == 1 && MathNary.operators.contains(op.text) {
                for j in 0..<lines.count where j != i && isText(j) && lines[j].size < op.size * 0.9 && overlaps(j, op.x, op.endX)
                    && abs(lines[j].y - op.y) <= 2 * op.size
                    && lines[j].segments.contains(where: { ($0.x + $0.endX) / 2 >= op.x - op.size && ($0.x + $0.endX) / 2 <= op.endX + op.size }) {
                    union(i, j)
                    addSeed(i)
                }
            }
        }

        // Short lines with a relation sign (display equations without any structure).
        let prose = (0..<lines.count).filter { isText($0) && utf16Length(lineText(lines[$0])) >= 35 }
        for i in 0..<lines.count where isText(i) && isDisplayLine(lines[i], lines, prose) { addSeed(i) }

        var groupKeys: [Int] = []
        for seed in seeds where !groupKeys.contains(find(seed)) { groupKeys.append(find(seed)) }
        var replace: [Int: Line] = [:]
        var drop = Set<Int>()
        for key in groupKeys {
            let members = (0..<lines.count).filter { find($0) == key }
            var segments = members.flatMap { lines[$0].segments }
            let minY = segments.map(\.y).min()! - 3
            let maxY = segments.map(\.y).max()! + 3
            let left = segments.map(\.x).min()!
            let right = segments.map(\.endX).max()!
            let biggest = segments.map(\.size).max()!
            var inside = rules.filter {
                $0.y >= minY - 6 && $0.y <= maxY + 1.5 * biggest && $0.endX > left - 1 && $0.x < right + 1
            }

            // A short rule in line with text and with nothing above or below is a minus sign.
            for rule in inside {
                let candidates = segments.filter { !$0.text.isEmpty }
                guard let neighbour = candidates.enumerated().min(by: { a, b in
                    let da = abs(a.element.y - rule.y + 0.25 * a.element.size)
                    let db = abs(b.element.y - rule.y + 0.25 * b.element.size)
                    return da != db ? da < db : a.offset < b.offset
                })?.element else { continue }
                let size = neighbour.size
                let covered = segments.contains {
                    ($0.x + $0.endX) / 2 >= rule.x && ($0.x + $0.endX) / 2 <= rule.endX
                        && abs($0.y - (rule.y - 0.25 * size)) > 0.3 * size
                }
                let inLine = segments.contains {
                    abs($0.y - (rule.y - 0.25 * size)) <= 0.3 * size && (abs($0.x - rule.endX) <= size || abs(rule.x - $0.endX) <= size)
                }
                if rule.endX - rule.x <= 2.5 * size && !covered && inLine {
                    segments.append(PdfTextSegment(
                        x: rule.x, y: rule.y - 0.25 * size, size: size, text: "−", bold: false, italic: false,
                        unmapped: false, endX: rule.endX))
                    inside.removeAll { $0 == rule }
                }
            }

            let (number, body, original) = trailingNumber(segments, lines, prose)
            if number != nil {
                if let index = segments.firstIndex(of: original!) { segments.remove(at: index) }
                if let body { segments.append(body) }
            }

            if !looksLikeFormula(segments) || inDrawing(segments, ink, rules) { continue }

            // Word and other Unicode math producers mark italics in the letters themselves (U+1D400 block).
            let unicodeItalics = segments.contains { $0.text.unicodeScalars.contains(where: isMathAlphanumeric) }
            var root = try MathBuilder(inside, unicodeItalics).build(segments, 0)
            if let number {
                root = try MathRow([root, MathText(" " + number.text.trimmingCharacters(in: .whitespaces), style: .normal)])
            }

            if let text = root as? MathText, text.text.utf16.count < 2 { continue }
            if let row = root as? MathRow, row.items.allSatisfy({ $0 is MathText }),
               !segments.contains(where: { segment in segment.text.first.map { relations.contains($0) } ?? false }) { continue }

            let first = members.min()!
            var largest = members[0]
            for member in members where lines[member].size > lines[largest].size { largest = member }
            let main = lines[largest]
            let ordered = segments.enumerated().sorted { a, b in
                a.element.y != b.element.y ? a.element.y > b.element.y
                    : a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
            }.map(\.element)
            let alt = ordered.map(\.text).joined()
            let line = Line(y: main.y, size: main.size, runs: [], last: nil)
            if let firstSegment = segments.first { line.segments.append(firstSegment) }
            line.image = Equation(root, altText: String(alt.prefix(300)))
            replace[first] = line
            for member in members where member != first { drop.insert(member) }
        }

        if replace.isEmpty { return lines }
        if !warnings.contains(where: { $0.message.contains("formula") }) {
            warnings.append(ReadWarning("PDF: display formulas were recovered as equations; the structure is a guess."))
        }

        var result: [Line] = []
        for i in 0..<lines.count where !drop.contains(i) {
            result.append(replace[i] ?? lines[i])
        }
        return result
    }

    /// ADR-0034: turns the outlines of operators (`path` pseudo segments) into text segments of the operator, sized like
    /// the text next to them. A rule with two legs hanging from it is a product sign; integral outlines side by side are a
    /// double or triple integral, one with a ring a contour integral.
    static func resolveOperatorShapes(_ segments: [PdfTextSegment]) -> [PdfTextSegment] {
        let shapes = segments.filter(\.path)
        if shapes.isEmpty { return segments }
        // Ink and vertical strokes stay for the formula check (a label inside a chart).
        var result = segments.filter { !$0.path || $0.text == "" || $0.text == "|" }
        let text = result.filter { !$0.rule && $0.image < 0 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        // Only in a formula: a relation sign close by, or (for a root sign) an overbar that starts where the sign ends.
        let rulesOnPage = result.filter(\.rule)
        func inFormula(_ op: String, _ minX: Double, _ maxX: Double, _ center: Double, _ height: Double) -> Bool {
            if op == "√" {
                return rulesOnPage.contains { abs($0.x - maxX) <= 2 && $0.y >= center && $0.y <= center + height / 2 + 2 }
            }
            return text.contains { segment in
                segment.text.contains(where: { relations.contains($0) }) && abs(segment.y - center) <= height
                    && segment.x <= maxX + 8 * height && segment.endX >= minX - 8 * height
            }
        }

        func addOperator(_ op: String, _ minX: Double, _ maxX: Double, _ center: Double, _ height: Double) {
            if !inFormula(op, minX, maxX, center, height) { return }
            // The size of the formula around it: the largest text close by (the limits next to it are smaller).
            let middle = (minX + maxX) / 2
            let near = text.filter { abs($0.y - center) <= height && abs(($0.x + $0.endX) / 2 - middle) <= 4 * height }
            let size = near.map(\.size).max() ?? height / 1.5
            result.append(PdfTextSegment(
                x: minX, y: center - 0.25 * size, size: size, text: op, bold: false, italic: false, unmapped: false, endX: maxX))
        }

        var legs = shapes.filter { $0.text == "|" }
        for rule in result.filter(\.rule) {
            let hanging = legs.filter { $0.x >= rule.x - 1 && $0.endX <= rule.endX + 1 && abs($0.y + $0.size / 2 - rule.y) <= 1.5 }
            if hanging.count >= 2 {
                let bottom = hanging.map { $0.y - $0.size / 2 }.min()!
                if let index = result.firstIndex(of: rule) { result.remove(at: index) }
                legs.removeAll { hanging.contains($0) }
                result.removeAll { hanging.contains($0) }
                addOperator("∏", rule.x, rule.endX, (rule.y + bottom) / 2, rule.y - bottom)
            }
        }

        let integrals = shapes.filter { $0.text == "∫" }.enumerated().sorted { a, b in
            let ya = a.element.y.rounded(.toNearestOrEven), yb = b.element.y.rounded(.toNearestOrEven)
            return ya != yb ? ya > yb : a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
        }.map(\.element)
        let rings = shapes.filter { $0.text == "○" }
        var i = 0
        while i < integrals.count {
            let first = integrals[i]
            var j = i + 1
            while j < integrals.count && j - i < 3
                    && integrals[j].x - integrals[j - 1].x <= 0.6 * (integrals[j - 1].endX - integrals[j - 1].x)
                    && abs(integrals[j].y - first.y) < 1 {
                j += 1
            }
            let last = integrals[j - 1]
            let ring = rings.contains { ($0.x + $0.endX) / 2 >= first.x && ($0.x + $0.endX) / 2 <= last.endX && abs($0.y - first.y) <= first.size / 2 }
            let op: String
            switch (j - i, ring) {
            case (1, true): op = "∮"
            case (1, false): op = "∫"
            case (2, _): op = "∬"
            default: op = "∭"
            }
            addOperator(op, first.x, last.endX, first.y, first.size)
            i = j
        }

        for shape in shapes where ["∑", "⋃", "⋂", "√"].contains(shape.text) {
            addOperator(shape.text, shape.x, shape.endX, shape.y, shape.size)
        }
        return result
    }

    /// A label inside a chart or on a picture: at least three pieces of graphics touch the area of the candidate widened by
    /// one text height: ink, vertical strokes (axes), images, and rules that are not within the candidate's own width.
    private static func inDrawing(_ segments: [PdfTextSegment], _ ink: [PdfTextSegment], _ rules: [PdfTextSegment]) -> Bool {
        let size = segments.map(\.size).max()!
        let ownLeft = segments.map(\.x).min()!
        let ownRight = segments.map(\.endX).max()!
        let left = ownLeft - size, right = ownRight + size
        let bottom = segments.map(\.y).min()! - size
        let top = segments.map(\.y).max()! + 2 * size
        func touches(_ piece: PdfTextSegment) -> Bool {
            piece.endX >= left && piece.x <= right && piece.y + piece.size / 2 >= bottom && piece.y - piece.size / 2 <= top
        }
        let touching = ink.filter(touches).count
            + rules.filter { touches($0) && ($0.x < ownLeft - 1 || $0.endX > ownRight + 1) }.count
        return touching >= 3
    }

    private static func isMathAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        (0x1D400...0x1D7FF).contains(scalar.value) || scalar.value == 0x210E
    }

    /// Mathematical italic letters (𝑥, 𝛼, ℎ) become plain letters with the italic mark, so that the formula is edited
    /// like one typed in Word. Other mathematical alphanumerics stay as they are.
    static func plainLetters(_ segment: PdfTextSegment) -> PdfTextSegment {
        if !segment.text.unicodeScalars.contains(where: isMathAlphanumeric) { return segment }
        var text = ""
        var italic = false
        for scalar in segment.text.unicodeScalars {
            let value = Int(scalar.value)
            var plain: String?
            switch value {
            case 0x210E: plain = "h"
            case 0x1D434...0x1D467:
                let index = value - 0x1D434
                plain = String(UnicodeScalar(UInt8(index < 26 ? 65 + index : 97 + index - 26)))
            case 0x1D6E2...0x1D6FA:
                plain = value - 0x1D6E2 == 17 ? "\u{03F4}" : String(UnicodeScalar(UInt32(0x391 + value - 0x1D6E2))!)
            case 0x1D6FC...0x1D714: plain = String(UnicodeScalar(UInt32(0x3B1 + value - 0x1D6FC))!)
            case 0x1D715: plain = "\u{2202}"
            case 0x1D716: plain = "\u{03F5}"
            case 0x1D717: plain = "\u{03D1}"
            case 0x1D718: plain = "\u{03F0}"
            case 0x1D719: plain = "\u{03D5}"
            case 0x1D71A: plain = "\u{03F1}"
            case 0x1D71B: plain = "\u{03D6}"
            default: plain = nil
            }
            if plain != nil { italic = true }
            text += plain ?? String(scalar)
        }
        var result = segment
        result.text = text
        result.italic = italic
        return result
    }

    private static func looksLikeFormula(_ segments: [PdfTextSegment]) -> Bool {
        let ordered = segments.enumerated().sorted { a, b in
            a.element.y != b.element.y ? a.element.y > b.element.y
                : a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
        }.map(\.element)
        let text = ordered.map(\.text).joined(separator: " ")
        let joined = ordered.map(\.text).joined()
        let full = NSRange(location: 0, length: joined.utf16.count)
        let numbers = numericPattern.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
        return text.utf16.count <= 120 && segments.count <= 60 && wordPattern.firstMatch(in: joined, range: full) == nil
            && numbers <= 6 && text.filter { $0 == "(" }.count == text.filter { $0 == ")" }.count
    }

    private static func lineText(_ line: Line) -> String {
        line.segments.enumerated().sorted { a, b in
            a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
        }.map(\.element.text).joined()
    }

    /// The equation number "(7)" at the right end: a piece of its own, or the tail of the last piece (then split by width).
    private static func trailingNumber(
        _ segments: [PdfTextSegment], _ lines: [Line], _ prose: [Int]
    ) -> (number: PdfTextSegment?, body: PdfTextSegment?, original: PdfTextSegment?) {
        guard let candidate = segments.enumerated().sorted(by: { a, b in
            a.element.endX != b.element.endX ? a.element.endX > b.element.endX : a.offset < b.offset
        }).first?.element else { return (nil, nil, nil) }
        let text = candidate.text as NSString
        guard let match = equationNumber.firstMatch(in: candidate.text, range: NSRange(location: 0, length: text.length)) else {
            return (nil, nil, nil)
        }
        if prose.isEmpty || (segments.count < 2 && match.range.location == 0) { return (nil, nil, nil) }
        let proseRight = median(prose.map { lines[$0].segments.map(\.endX).max()! })
        if candidate.endX < proseRight - 2 * candidate.size { return (nil, nil, nil) }
        if match.range.location == 0 { return (candidate, nil, candidate) }

        let split = candidate.x + (candidate.endX - candidate.x) * Double(match.range.location) / Double(text.length)
        var body = candidate
        body.text = text.substring(to: match.range.location)
        body.endX = split
        var number = candidate
        number.text = text.substring(from: match.range.location)
        number.x = split
        return (number, body, candidate)
    }

    private static func isDisplayLine(_ line: Line, _ lines: [Line], _ prose: [Int]) -> Bool {
        let text = lineText(line)
        let length = utf16Length(text)
        if length < 3 || length > 70 || !text.contains(where: { relations.contains($0) }) || prose.isEmpty { return false }

        let segments = line.segments
        let biggest = segments.map(\.size).max()!

        // Flush-left equations (as in many journals) have no indent: a relation with scripts and no real words is enough.
        if length <= 60 && segments.contains(where: { $0.size < 0.85 * biggest }) && looksLikeFormula(segments) { return true }

        let shortPieces = segments.filter { utf16Length($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) <= 2 }.count
        if shortPieces * 2 < segments.count { return false }

        let center = (segments.map(\.x).min()! + segments.map(\.endX).max()!) / 2
        let near = prose.map { lines[$0] }.filter {
            $0.segments.map(\.x).min()! <= center && $0.segments.map(\.endX).max()! >= center
        }
        if near.isEmpty { return false }

        let proseLeft = median(near.map { $0.segments.map(\.x).min()! })
        let proseRight = median(near.map { $0.segments.map(\.endX).max()! })
        let width = proseRight - proseLeft
        var lastPiece = segments[0]
        for segment in segments where segment.endX > lastPiece.endX { lastPiece = segment }
        let nsLast = lastPiece.text as NSString
        let tail = equationNumber.firstMatch(in: lastPiece.text, range: NSRange(location: 0, length: nsLast.length))
        let end: Double
        if let tail, tail.range.location > 0 {
            end = lastPiece.x + (lastPiece.endX - lastPiece.x) * Double(tail.range.location) / Double(nsLast.length)
        } else if tail != nil {
            end = segments.filter { $0 != lastPiece }.map(\.endX).max() ?? lastPiece.endX
        } else {
            end = lastPiece.endX
        }
        return width > 0 && segments.map(\.x).min()! >= proseLeft + 0.08 * width && end <= proseRight - 0.08 * width
    }

    /// Builds the formula tree of one cluster from positioned pieces and rules (ADR-0034).
    private final class MathBuilder {
        private let rules: [PdfTextSegment]
        private let unicodeItalics: Bool

        init(_ rules: [PdfTextSegment], _ unicodeItalics: Bool = false) {
            self.rules = rules
            self.unicodeItalics = unicodeItalics
        }

        private final class Item {
            let x: Double
            let endX: Double
            let y: Double
            let size: Double
            let text: String
            let node: MathNode?
            let italic: Bool
            var sup: [PdfTextSegment] = []
            var sub: [PdfTextSegment] = []

            init(_ x: Double, _ endX: Double, _ y: Double, _ size: Double, _ text: String, _ node: MathNode?, _ italic: Bool = false) {
                self.x = x; self.endX = endX; self.y = y; self.size = size; self.text = text; self.node = node; self.italic = italic
            }
        }

        private func inner(_ done: [PdfTextSegment]) -> MathBuilder { MathBuilder(rules.filter { !done.contains($0) }, unicodeItalics) }

        private func sortedByX<T>(_ values: [T], _ key: (T) -> Double) -> [T] {
            values.enumerated().sorted { a, b in
                key(a.element) != key(b.element) ? key(a.element) < key(b.element) : a.offset < b.offset
            }.map(\.element)
        }

        func build(_ segments: [PdfTextSegment], _ depth: Int) throws -> MathNode {
            var work = segments.filter { !$0.rule && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(PdfDocumentReader.plainLetters)
            var items: [Item] = []
            if work.isEmpty { return try MathText(" ") }

            if depth < 6 {
                let minX = work.map(\.x).min()!
                let maxX = work.map(\.endX).max()!
                let minY = work.map(\.y).min()!
                let maxY = work.map(\.y).max()!
                let maxSize = work.map(\.size).max()!
                let local = rules.filter {
                    $0.endX > minX - 1 && $0.x < maxX + 1 && $0.y >= minY - 4 && $0.y <= maxY + 1.4 * maxSize && $0.endX - $0.x >= 4
                }.enumerated().sorted { a, b in
                    let wa = a.element.endX - a.element.x, wb = b.element.endX - b.element.x
                    return wa != wb ? wa > wb : a.offset < b.offset
                }.map(\.element)
                var done: [PdfTextSegment] = []
                for rule in local {
                    let covered = work.filter { ($0.x + $0.endX) / 2 >= rule.x - 1 && ($0.x + $0.endX) / 2 <= rule.endX + 1 }
                    if covered.isEmpty { continue }
                    let size = covered.map(\.size).max()!
                    if done.contains(where: { rule.x >= $0.x - 1 && rule.endX <= $0.endX + 1 && abs(rule.y - $0.y) > 0.3 * size }) {
                        continue // inside the numerator or denominator of a wider bar: found there
                    }

                    done.append(rule)
                    let radical = work.first { $0.text.contains("√") && $0.endX >= rule.x - 5 && $0.endX <= rule.x + 3 }
                    let overbar = radical == nil && covered.allSatisfy { $0.y < rule.y }
                    if radical != nil || overbar {
                        let radicand = covered.filter { $0.y < rule.y && $0.y > rule.y - 2 * size && $0 != radical }
                        if !radicand.isEmpty {
                            let degree: [PdfTextSegment]
                            if let radical {
                                // The degree sits over the hook of the root sign, smaller and higher than its baseline.
                                degree = work.filter {
                                    $0.x < radical.x + 0.5 * (radical.endX - radical.x) && $0.endX >= radical.x - 2 * size
                                        && $0.size < radical.size * 0.8 && $0.y > radical.y && !radicand.contains($0)
                                }
                            } else {
                                degree = []
                            }
                            let node = try MathRadical(
                                try inner(done).build(radicand, depth + 1),
                                degree: degree.isEmpty ? nil : try inner(done).build(degree, depth + 1))
                            items.append(Item(
                                radical == nil ? rule.x : min(radical!.x, rule.x), rule.endX, radicand.map(\.y).min()!, size, "", node))
                            for used in radicand + degree + (radical.map { [$0] } ?? []) {
                                if let index = work.firstIndex(of: used) { work.remove(at: index) }
                            }
                        }
                        continue
                    }

                    let numerator = covered.filter { $0.y > rule.y }
                    let denominator = covered.filter { $0.y < rule.y }
                    if numerator.isEmpty || denominator.isEmpty { continue }
                    items.append(Item(
                        rule.x, rule.endX, rule.y - 0.25 * size, size, "",
                        try MathFraction(try inner(done).build(numerator, depth + 1), try inner(done).build(denominator, depth + 1))))
                    for used in numerator + denominator {
                        if let index = work.firstIndex(of: used) { work.remove(at: index) }
                    }
                }
            }

            if work.isEmpty && items.isEmpty { return try MathText(" ") }

            let mainSize = max(work.map(\.size).max() ?? 0, items.map(\.size).max() ?? 0)
            var all = items
            var scripts: [PdfTextSegment] = []
            for segment in sortedByX(work, { $0.x }) {
                if segment.size >= mainSize * 0.8 || segment.text.utf16.count > 3 {
                    all.append(Item(segment.x, segment.endX, segment.y, segment.size, segment.text, nil, segment.italic))
                } else {
                    scripts.append(segment)
                }
            }

            all = sortedByX(all, { $0.x })
            for script in scripts {
                let center = (script.x + script.endX) / 2
                let owner = all.first(where: { $0.text.count == 1 && "∑∏⋃⋂".contains($0.text) && center >= $0.x - 1 && center <= $0.endX + 1 })
                    ?? all.last(where: { $0.x < script.x + 0.3 * script.size })
                guard let owner else {
                    all.insert(Item(script.x, script.endX, script.y, script.size, script.text, nil, script.italic), at: 0)
                    continue
                }

                let offset = script.y - owner.y
                if offset > 0.2 * mainSize {
                    owner.sup.append(script)
                } else if offset < -0.2 * mainSize {
                    owner.sub.append(script)
                } else {
                    all.append(Item(script.x, script.endX, script.y, script.size, script.text, nil, script.italic))
                    all = sortedByX(all, { $0.x })
                }
            }

            return try row(all, depth)
        }

        private func isOperatorItem(_ item: Item) -> Bool {
            item.node == nil && item.text.count == 1
                && (PdfDocumentReader.relations.contains(item.text.first!) || "+−-±∓".contains(item.text))
        }

        private func row(_ all: [Item], _ depth: Int) throws -> MathNode {
            var nodes: [MathNode] = []
            var pending = ""
            var pendingStyle: MathTextStyle?
            var last: Item?

            func flush() throws {
                if !pending.isEmpty {
                    nodes.append(try MathText(pending, style: pendingStyle ?? .normal))
                    pending = ""
                    pendingStyle = nil
                }
            }

            var index = 0
            while index < all.count {
                let item = all[index]
                let gap = last.map { item.x - $0.endX } ?? 0
                let hasScripts = !item.sup.isEmpty || !item.sub.isEmpty
                var node = item.node
                if node == nil, item.text.count == 1, MathNary.operators.contains(item.text) {
                    var stop = index + 1
                    while stop < all.count && !isOperatorItem(all[stop]) { stop += 1 }
                    let body = stop > index + 1 ? try row(Array(all[(index + 1)..<stop]), depth + 1) : try MathText(" ")
                    try flush()
                    nodes.append(try MathNary(
                        item.text.first!, body: body,
                        lower: item.sub.isEmpty ? nil : try build(item.sub, depth + 1),
                        upper: item.sup.isEmpty ? nil : try build(item.sup, depth + 1)))
                    index = stop
                    last = all[max(0, stop - 1)]
                    continue
                }

                let style: MathTextStyle = unicodeItalics
                    ? (item.italic ? .italic : .normal)
                    : (item.text.count == 1 && item.text.first!.isLetter ? .italic : .normal)
                if node == nil && !hasScripts {
                    if (pendingStyle != nil && pendingStyle != style) || (gap > 0.25 * item.size && !pending.isEmpty) {
                        if pendingStyle == style || pendingStyle == nil {
                            pending.append(" ")
                        } else {
                            try flush()
                        }
                    }
                    if pendingStyle == nil { pendingStyle = style }
                    pending += item.text
                } else {
                    try flush()
                    if node == nil { node = try MathText(item.text, style: style) }
                    if hasScripts {
                        node = try MathScript(
                            node!,
                            superscript: item.sup.isEmpty ? nil : try build(item.sup, depth + 1),
                            subscript: item.sub.isEmpty ? nil : try build(item.sub, depth + 1))
                    }
                    nodes.append(node!)
                }

                last = item
                index += 1
            }

            try flush()
            return nodes.count == 1 ? nodes[0] : try MathRow(nodes)
        }
    }
}

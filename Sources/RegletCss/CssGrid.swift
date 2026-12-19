import Foundation
import RegletCore

enum CssTrackKind { case length, minContent, maxContent, auto, flex, fitContent }

/// One side of a track's size: a length or percentage, a keyword, a factor (`fr`) or `fit-content()` with its limit.
struct CssTrackSize {
    var kind: CssTrackKind
    var length = CssLength.auto
    var factor = 0.0
}

/// A track of a grid: its `minmax()` (css-grid-1 §7.2); a size alone is both sides of it.
struct CssTrack {
    let min: CssTrackSize
    let max: CssTrackSize

    static let auto = CssTrack(min: CssTrackSize(kind: .auto), max: CssTrackSize(kind: .auto))

    /// A track size as written; nil when it is none.
    static func parse(_ word: String, _ length: (String) -> CssLength?) -> CssTrack? {
        if word.hasPrefix("minmax("), word.hasSuffix(")"), let comma = word.firstIndex(of: ",") {
            let inner = word.index(word.startIndex, offsetBy: 7)..<comma
            guard let least = side(CssValues.trim(String(word[inner])), length), least.kind != .flex,
                  let most = side(CssValues.trim(String(word[word.index(after: comma)...].dropLast())), length) else { return nil }
            return CssTrack(min: least, max: most)
        }
        if word.hasPrefix("fit-content("), word.hasSuffix(")") {
            guard var limit = side(CssValues.trim(String(word.dropFirst(12).dropLast())), length), limit.kind == .length else { return nil }
            limit.kind = .fitContent
            return CssTrack(min: CssTrackSize(kind: .auto), max: limit)
        }
        guard let size = side(word, length) else { return nil }
        return CssTrack(min: size.kind == .flex ? CssTrackSize(kind: .auto) : size, max: size)
    }

    private static func side(_ word: String, _ length: (String) -> CssLength?) -> CssTrackSize? {
        switch word {
        case "auto": return CssTrackSize(kind: .auto)
        case "min-content": return CssTrackSize(kind: .minContent)
        case "max-content": return CssTrackSize(kind: .maxContent)
        default:
            if word.hasSuffix("fr") {
                // Cut at 10^6 as the flex factors are, so a hostile factor gives a big track, not an overflow.
                guard let factor = CssValues.number(String(word.dropLast(2))), factor >= 0 else { return nil }
                return CssTrackSize(kind: .flex, factor: Swift.min(factor, 1_000_000))
            }
            guard let given = length(word), given.kind == .points || given.kind == .percent, given.value >= 0 else { return nil }
            return CssTrackSize(kind: .length, length: given)
        }
    }
}

/// Tracks in a row and the names of the lines around them (one set of names more than tracks).
struct CssTrackSequence {
    private(set) var tracks: [CssTrack] = []
    private(set) var names: [[String]] = [[]]

    mutating func add(_ track: CssTrack) {
        tracks.append(track)
        names.append([])
    }

    mutating func name(_ name: String) { names[names.count - 1].append(name) }

    mutating func append(_ other: CssTrackSequence) {
        names[names.count - 1] += other.names[0]
        for index in other.tracks.indices where tracks.count < CssGrid.maxTracks {
            add(other.tracks[index])
            names[names.count - 1] += other.names[index + 1]
        }
    }
}

/// A track list (css-grid-1 §7.2): the tracks before and after its `repeat(auto-fill | auto-fit)`, and the tracks that one
/// repeats (nil without one). Names are compared without regard to case.
struct CssTrackList {
    private(set) var head = CssTrackSequence()
    private(set) var repeated: CssTrackSequence?
    private(set) var tail = CssTrackSequence()
    private(set) var fit = false

    /// A track list as written (lower case); nil when it is none or not valid.
    static func parse(_ value: String, _ length: (String) -> CssLength?) -> CssTrackList? {
        var list = CssTrackList()
        return list.read(value, length) ? list : nil
    }

    private mutating func read(_ text: String, _ length: (String) -> CssLength?) -> Bool {
        var inNames = false
        for word in Self.tokens(text) {
            let place = repeated == nil ? \CssTrackList.head : \CssTrackList.tail
            if word == "[" || word == "]" {
                if inNames == (word == "[") { return false }
                inNames.toggle()
            } else if inNames {
                self[keyPath: place].name(word)
            } else if word.hasPrefix("repeat("), word.hasSuffix(")"), let comma = word.firstIndex(of: ",") {
                let count = CssValues.trim(String(word[word.index(word.startIndex, offsetBy: 7)..<comma]))
                // A repeat() does not hold another one.
                let inner = String(word[word.index(after: comma)...].dropLast())
                guard !Self.tokens(inner).contains(where: { $0.hasPrefix("repeat(") }), let tracks = Self.parse(inner, length)?.head, !tracks.tracks.isEmpty else { return false }
                if count == "auto-fill" || count == "auto-fit" {
                    if repeated != nil { return false }
                    (repeated, fit) = (tracks, count == "auto-fit")
                } else if count.utf8.allSatisfy({ (48...57).contains($0) }), let times = Int32(count), times > 0 {
                    for _ in 0..<times {
                        if self[keyPath: place].tracks.count >= CssGrid.maxTracks { break }
                        self[keyPath: place].append(tracks)
                    }
                } else {
                    return false
                }
            } else if let track = CssTrack.parse(word, length) {
                if self[keyPath: place].tracks.count < CssGrid.maxTracks { self[keyPath: place].add(track) }
            } else {
                return false
            }
        }
        return !inNames
    }

    /// The words of a track list, its brackets apart.
    static func tokens(_ text: String) -> [String] {
        CssValues.words(text.replacingOccurrences(of: "[", with: " [ ").replacingOccurrences(of: "]", with: " ] "))
    }

    func expand(_ repetitions: Int) -> CssTrackSequence {
        var all = head
        if let repeated {
            for _ in 0..<repetitions {
                if all.tracks.count >= CssGrid.maxTracks { break }
                all.append(repeated)
            }
        }
        all.append(tail)
        return all
    }

    /// How often the automatic repeat fits the space (css-grid-1 §7.2.3.2); once without a definite one.
    static func repetitions(_ list: CssTrackList?, _ available: Double?, _ gap: Double) -> Int {
        guard let list, let repeated = list.repeated, let space = available else { return 1 }
        func fixed(_ track: CssTrack) -> Double {
            let least = track.min.kind == .length ? track.min.length.resolve(space) : 0
            return track.max.kind == .length ? max(track.max.length.resolve(space), least) : least
        }
        let others = (list.head.tracks + list.tail.tracks).reduce(0) { $0 + fixed($1) + gap }
        let each = repeated.tracks.reduce(0) { $0 + fixed($1) + gap }

        // A repeated track takes at least a pixel, so that no division by zero gives endless tracks (§7.2.3.2).
        return Int(min(max(((space + gap - others + 0.001) / max(each, CssValues.pixel)).rounded(.down), 1), Double(CssGrid.maxTracks)))
    }
}

/// A grid line an item names (css-grid-1 §8.3): a number, a name, both, or a `span` of them; the default is `auto`.
struct CssGridLine {
    var number: Int?
    var name: String?
    var span = false

    /// Names a place (not auto, not a span).
    var isLine: Bool { (number != nil || name != nil) && !span }

    /// A line as written; nil when it is not valid.
    static func parse(_ value: String) -> CssGridLine? {
        var line = CssGridLine()
        for word in CssValues.words(value) {
            if word == "span" && !line.span {
                line.span = true
            } else if line.number == nil, let given = Int32(word) {
                line.number = min(max(Int(given), -CssGrid.maxTracks), CssGrid.maxTracks)
            } else if line.name == nil, let first = word.first, first.isLetter || first == "_" || first == "-", !word.contains("(") {
                line.name = word
            } else {
                return nil
            }
        }
        if let number = line.number, number == 0 || (line.span && number < 0) { return nil }
        if line.span && line.number == nil && line.name == nil { return nil }
        if line.name == "auto" { return line.span || line.number != nil ? nil : CssGridLine() }
        return line
    }
}

/// An item in its grid: the first row and column it takes, and how many.
struct CssGridItem {
    let box: CssBlock
    let index: Int
    let row: Int, rowSpan: Int
    let column: Int, columnSpan: Int
}

/// A grid container's items in their places and the tracks they need, explicit and implicit (css-grid-1 §8; as .NET `CssGrid`).
struct CssGrid {
    /// The most explicit tracks, and the farthest line an item can name.
    static let maxTracks = 10_000

    // Cells looked at while placing the items of one grid.
    private static let maxSteps = 50_000_000

    /// In the order the items show (`order`); `CssGridItem.index` is their place in the document.
    let items: [CssGridItem]
    let columns: [CssTrack]
    let rows: [CssTrack]

    /// The quoted strings of a value, and the value with a lone quote in the place of each.
    static func strings(_ value: String) -> (found: [String], rest: String) {
        var found: [String] = []
        var rest = ""
        var at = value.startIndex
        while at < value.endIndex {
            let c = value[at]
            let next = value.index(after: at)
            if c == "\"" || c == "'", let end = value[next...].firstIndex(of: c) {
                found.append(String(value[next..<end]))
                rest += " \" "
                at = value.index(after: end)
            } else {
                rest.append(c)
                at = next
            }
        }
        return (found, rest)
    }

    /// The rows of `grid-template-areas` as written; nil unless all are as long.
    static func areas(_ value: String) -> [[String]]? {
        let rows = strings(value).found.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard let first = rows.first, rows.count <= maxTracks, !first.isEmpty, first.count <= maxTracks, rows.allSatisfy({ $0.count == first.count }) else { return nil }
        return rows
    }

    private typealias Extent = (start: Int?, span: Int)

    private struct Place {
        let box: CssBlock
        let index: Int
        var major: Extent
        var minor: Extent
    }

    private struct Cell: Hashable { let major: Int, minor: Int }
    private struct Shape: Hashable { let major: Int, minor: Int, start: Int? }

    /// Places the items; `spend` counts the cells they take.
    static func build(_ box: CssBlock, _ columnRepetitions: Int, _ rowRepetitions: Int, _ spend: (Int) throws -> Void) throws -> CssGrid {
        let style = box.style
        let columns = Axis(style.gridColumns, columnRepetitions, style.gridAreas, byRow: false)
        let rows = Axis(style.gridRows, rowRepetitions, style.gridAreas, byRow: true)

        // css-grid-1 §8.5 in the terms of grid-auto-flow: row, where the major axis is the rows; column turns the axes.
        let turned = style.gridFlowColumn
        let (major, minor) = turned ? (columns, rows) : (rows, columns)
        var items = box.children.filter { !$0.outsideFlex }.enumerated().map { index, child -> Place in
            let lines = child.style.gridLines
            let (row, column) = (rows.resolve(lines[0], lines[2]), columns.resolve(lines[1], lines[3]))
            return Place(box: child, index: index, major: turned ? column : row, minor: turned ? row : column)
        }
        items.sort { ($0.box.style.order, $0.index) < ($1.box.style.order, $1.index) }

        // Lines before the first explicit one move everything down by as many tracks.
        let leadMajor = -min(0, items.compactMap(\.major.start).min() ?? 0)
        let leadMinor = -min(0, items.compactMap(\.minor.start).min() ?? 0)
        for i in items.indices {
            items[i].major.start = items[i].major.start.map { $0 + leadMajor }
            items[i].minor.start = items[i].minor.start.map { $0 + leadMinor }
        }

        var taken = Set<Cell>()
        var steps = 0
        func free(_ atMajor: Int, _ atMinor: Int, _ item: Place) throws -> Bool {
            for i in atMajor..<atMajor + item.major.span {
                for j in atMinor..<atMinor + item.minor.span {
                    steps += 1
                    if steps > maxSteps { throw RegletError.validation("An HTML grid has too many items and tracks.") }
                    if taken.contains(Cell(major: i, minor: j)) { return false }
                }
            }
            return true
        }
        func take(_ index: Int, _ atMajor: Int, _ atMinor: Int) throws {
            let item = items[index]
            try spend(item.major.span * item.minor.span)
            (items[index].major.start, items[index].minor.start) = (atMajor, atMinor)
            for i in atMajor..<atMajor + item.major.span {
                for j in atMinor..<atMinor + item.minor.span { taken.insert(Cell(major: i, minor: j)) }
            }
        }

        // Which items leave a side open, before any is placed.
        let given = items.map { (major: $0.major.start, minor: $0.minor.start) }
        for i in items.indices {
            if let row = given[i].major, let column = given[i].minor { try take(i, row, column) }
        }

        // Items that name their row only: the first free columns in it, after those placed there before (unless dense).
        var inRow: [Int: Int] = [:]
        for i in items.indices where given[i].minor == nil {
            guard let at = given[i].major else { continue }
            var next = style.gridDense ? 0 : inRow[at] ?? 0
            while try !free(at, next, items[i]) { next += 1 }
            try take(i, at, next)
            inRow[at] = next + items[i].minor.span
        }

        let width = max(leadMinor + minor.count, items.map { ($0.minor.start ?? 0) + $0.minor.span }.max() ?? 0)

        // The others by the cursor. Dense starts over for each item; as cells only fill up, an item of a size and column
        // seen before goes on where that one was found.
        var cursor = (major: 0, minor: 0)
        var found: [Shape: (major: Int, minor: Int)] = [:]
        for i in items.indices where given[i].major == nil {
            let item = items[i]
            let shape = Shape(major: item.major.span, minor: item.minor.span, start: item.minor.start)
            if style.gridDense { cursor = found[shape] ?? (0, 0) }
            if let column = item.minor.start {
                cursor.major += column < cursor.minor ? 1 : 0
                cursor.minor = column
                while try !free(cursor.major, cursor.minor, item) { cursor.major += 1 }
            } else {
                while try cursor.minor + item.minor.span > width || !free(cursor.major, cursor.minor, item) {
                    cursor.minor += 1
                    if cursor.minor + item.minor.span > width { cursor = (cursor.major + 1, 0) }
                }
            }
            try take(i, cursor.major, cursor.minor)
            found[shape] = cursor
        }

        let height = max(leadMajor + major.count, items.map { $0.major.start! + $0.major.span }.max() ?? 0)
        let (majorTracks, majorMap) = major.tracks(turned ? style.gridAutoColumns : style.gridAutoRows, leadMajor, height, items.map { ($0.major.start!, $0.major.span) })
        let (minorTracks, minorMap) = minor.tracks(turned ? style.gridAutoRows : style.gridAutoColumns, leadMinor, width, items.map { ($0.minor.start!, $0.minor.span) })
        return CssGrid(items: items.map { item in
            let (m, n) = (majorMap[item.major.start!], minorMap[item.minor.start!])
            return turned ? CssGridItem(box: item.box, index: item.index, row: n, rowSpan: item.minor.span, column: m, columnSpan: item.major.span)
                : CssGridItem(box: item.box, index: item.index, row: m, rowSpan: item.major.span, column: n, columnSpan: item.minor.span)
        }, columns: turned ? majorTracks : minorTracks, rows: turned ? minorTracks : majorTracks)
    }

    /// The explicit tracks and named lines of one axis.
    private struct Axis {
        private let explicit: CssTrackSequence
        private var lines: [String: [Int]] = [:]
        // The tracks of auto-fit, which go when no item stands in them.
        private var fitted = 0..<0
        private(set) var count: Int

        init(_ list: CssTrackList?, _ repetitions: Int, _ areas: [[String]]?, byRow: Bool) {
            explicit = list?.expand(repetitions) ?? CssTrackSequence()
            if let list, list.fit, let repeated = list.repeated {
                let from = min(list.head.tracks.count, explicit.tracks.count)
                fitted = from..<min(explicit.tracks.count, from + repeated.tracks.count * repetitions)
            }
            for (line, names) in explicit.names.enumerated() {
                for name in names { lines[name, default: []].append(line) }
            }
            count = explicit.tracks.count
            if let areas {
                count = max(count, byRow ? areas.count : areas[0].count)
                var extents: [String: (from: Int, to: Int)] = [:]
                for (row, names) in areas.enumerated() {
                    for (column, name) in names.enumerated() where !name.hasPrefix(".") {
                        let at = byRow ? row : column
                        let known = extents[name] ?? (at, at)
                        extents[name] = (min(known.from, at), max(known.to, at))
                    }
                }
                for (name, extent) in extents {
                    lines[name + "-start", default: []].append(extent.from)
                    lines[name + "-end", default: []].append(extent.to + 1)
                }
            }
            for name in lines.keys { lines[name]!.sort() }
        }

        /// The first track and the number of tracks between two lines (css-grid-1 §8.3); no start when they leave it open.
        func resolve(_ start: CssGridLine, _ given: CssGridLine) -> Extent {
            let end = start.span && given.span ? CssGridLine() : given
            if !start.isLine && !end.isLine {
                let span = start.span ? start : end
                return (nil, span.name == nil ? span.number ?? 1 : 1)
            }
            var from = start.isLine ? line(start, "-start") : 0
            var to = end.isLine ? line(end, "-end") : 0
            if !end.isLine {
                to = !end.span ? from + 1 : end.name == nil ? from + end.number! : next(end, from, forward: true)
            } else if !start.isLine {
                from = !start.span ? to - 1 : start.name == nil ? to - start.number! : next(start, to, forward: false)
            }
            return (min(from, to), max(1, abs(to - from)))
        }

        private func line(_ line: CssGridLine, _ side: String) -> Int {
            guard let name = line.name else { return line.number! > 0 ? line.number! - 1 : count + 1 + line.number! }
            if line.number == nil, let area = lines[name + side] { return area[0] }

            // All implicit lines count as having the name.
            let named = lines[name] ?? []
            let number = line.number ?? 1
            if number > 0 { return number <= named.count ? named[number - 1] : count + number - named.count }
            return -number <= named.count ? named[named.count + number] : number + named.count
        }

        /// The line a span of a name reaches from another line, forwards or backwards.
        private func next(_ span: CssGridLine, _ from: Int, forward: Bool) -> Int {
            let named = (lines[span.name!] ?? []).filter { forward ? $0 > from : $0 < from }
            let number = span.number ?? 1
            if number > named.count { return forward ? max(count, from) + number - named.count : min(0, from) - number + named.count }
            return forward ? named[number - 1] : named[named.count - number]
        }

        /// The tracks of the axis with the implicit ones around the explicit, and where each track went (empty ones of auto-fit go).
        func tracks(_ implicit: [CssTrack], _ lead: Int, _ count: Int, _ items: [(start: Int, span: Int)]) -> ([CssTrack], [Int]) {
            var used = [Int](repeating: 0, count: count + 1)
            if !fitted.isEmpty {
                for item in items {
                    used[item.start] += 1
                    used[item.start + item.span] -= 1
                }
            }
            var tracks: [CssTrack] = []
            var map = [Int](repeating: 0, count: count)
            var inside = 0
            for index in 0..<count {
                inside += used[index]
                map[index] = tracks.count
                let at = index - lead
                if fitted.contains(at) && inside == 0 { continue }
                let n = implicit.count
                tracks.append(at >= 0 && at < explicit.tracks.count ? explicit.tracks[at] : implicit[at < 0 ? ((at % n) + n) % n : (at - explicit.tracks.count) % n])
            }
            return (tracks, map)
        }
    }
}

/// What an item asks of the tracks it stands in: its outer minimum, min-content and max-content sizes, and its size without
/// content (`floor`) when the minimum is automatic (css-grid-1 §6.6), nil when it is given.
struct CssTrackDemand {
    let start: Int
    let span: Int
    var minimum: Double
    let min: Double
    let max: Double
    let floor: Double?
}

/// The sizes of the tracks of one axis (css-grid-1 §11).
enum CssTrackSizing {
    /// - Parameters:
    ///   - available: The space of the axis; nil for one that is sized by its content.
    ///   - maxContent: Without a space: the tracks at their largest content, else at their smallest.
    ///   - stretch: Tracks of size auto share what is left of the space.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func size(_ tracks: [CssTrack], _ items: [CssTrackDemand], _ available: Double?, gap: Double, maxContent: Bool, stretch: Bool) -> [Double] {
        let n = tracks.count
        // A percentage of an unknown size is auto.
        func kind(_ side: CssTrackSize) -> CssTrackKind { side.length.kind == .percent && available == nil ? .auto : side.kind }
        func intrinsic(_ kind: CssTrackKind) -> Bool { kind != .length && kind != .flex }
        let least = tracks.map { kind($0.min) }
        let most = tracks.map { kind($0.max) }
        var size = (0..<n).map { least[$0] == .length ? tracks[$0].min.length.resolve(available ?? 0) : 0 }
        let cap = (0..<n).map { most[$0] == .fitContent ? tracks[$0].max.length.resolve(available ?? 0) : Double.infinity }
        var limit = (0..<n).map { most[$0] == .length ? max(size[$0], tracks[$0].max.length.resolve(available ?? 0)) : Double.infinity }

        var crossing: [CssTrackDemand] = []
        var spanning: [CssTrackDemand] = []
        var grown = [Double](repeating: -1, count: n)
        for given in items {
            let range = given.start..<given.start + given.span
            let flex = range.contains { most[$0] == .flex }
            let fixedMost = range.reduce(0) { $0 + (most[$1] == .length ? limit[$1] : .infinity) }

            // The automatic minimum: none across flexible tracks, and no more than fixed tracks hold.
            var item = given
            if let floor = given.floor {
                item.minimum = given.span > 1 && flex ? floor : min(given.minimum, max(floor, fixedMost + gap * Double(given.span - 1)))
            }
            if item.span > 1 {
                if flex { crossing.append(item) } else { spanning.append(item) }
                continue
            }
            let only = item.start
            switch least[only] {
            case .minContent: size[only] = max(size[only], item.min)
            case .maxContent: size[only] = max(size[only], item.max)
            case .auto: size[only] = max(size[only], item.minimum)
            default: break
            }
            if intrinsic(most[only]) { grown[only] = max(grown[only], most[only] == .minContent ? item.min : min(item.max, cap[only])) }
        }
        for t in 0..<n { limit[t] = max(size[t], grown[t] >= 0 ? grown[t] : limit[t]) }

        // Limits made finite in the last step may still grow freely.
        var open = [Bool](repeating: false, count: n)

        // Distributes what the items ask beyond the tracks they span (§11.5.1) to the affected tracks: up to their limits
        // first, then beyond. Items of one step are taken together: each track grows by the most one of them asks.
        func grow(_ group: [CssTrackDemand], _ demand: (CssTrackDemand) -> Double, limits: Bool = false, byFactor: Bool = false, _ affects: (Int) -> Bool) {
            // Planned growth, -1 for a track the step does not touch.
            var planned = [Double](repeating: -1, count: n)
            for item in group {
                var affected: [Int] = []
                var free = demand(item) - gap * Double(item.span - 1)
                for t in item.start..<item.start + item.span {
                    free -= limits && limit[t] != .infinity ? limit[t] : size[t]
                    if affects(t) { affected.append(t) }
                }
                for t in affected { planned[t] = max(planned[t], 0) }
                if free <= 0 || affected.isEmpty { continue }

                var shares: [Int: Double] = [:]
                func add(_ t: Int, _ more: Double) { shares[t, default: 0] += more }
                let factors = byFactor ? affected.reduce(0) { $0 + tracks[$1].max.factor } : 0
                if factors > 0 {
                    for t in affected { add(t, free * tracks[t].max.factor / factors) }
                } else {
                    free = share(affected, free, { t in !limits ? limit[t] - size[t] : limit[t] == .infinity ? cap[t] - size[t] : open[t] ? cap[t] - limit[t] : 0 }, add)
                    let beyond = limits ? affected : affected.filter { intrinsic(most[$0]) }

                    // Beyond the limits without end, but fit-content() ends at its own.
                    _ = share(beyond.isEmpty ? affected : beyond, free, { t in limits ? cap[t] - (shares[t] ?? 0) - (limit[t] == .infinity ? size[t] : limit[t]) : .infinity }, add)
                }
                for (t, more) in shares { planned[t] = max(planned[t], more) }
            }
            for t in 0..<n {
                if limits {
                    let infinite = limit[t] == .infinity
                    open[t] = infinite && planned[t] >= 0
                    if planned[t] >= 0 { limit[t] = (infinite ? size[t] : limit[t]) + planned[t] }
                } else if planned[t] > 0 {
                    size[t] += planned[t]
                    limit[t] = max(limit[t], size[t])
                }
            }
        }

        for (_, group) in Dictionary(grouping: spanning, by: \.span).sorted(by: { $0.key < $1.key }) {
            grow(group, \.minimum) { intrinsic(least[$0]) }
            grow(group, \.min) { least[$0] == .minContent || least[$0] == .maxContent }
            grow(group, \.max) { least[$0] == .maxContent }
            grow(group, \.min, limits: true) { intrinsic(most[$0]) }
            grow(group, \.max, limits: true) { intrinsic(most[$0]) && most[$0] != .minContent }
        }

        // Items across flexible tracks grow those alone, by their factors.
        grow(crossing, \.minimum, byFactor: true) { most[$0] == .flex && intrinsic(least[$0]) }
        grow(crossing, \.min, byFactor: true) { most[$0] == .flex && (least[$0] == .minContent || least[$0] == .maxContent) }
        for t in 0..<n { limit[t] = limit[t] == .infinity ? size[t] : max(size[t], min(limit[t], max(cap[t], size[t]))) }

        func flex(_ fraction: Double) {
            for t in 0..<n where most[t] == .flex { size[t] = max(size[t], fraction * tracks[t].max.factor) }
        }

        // The size of one fr (§11.7.1): flexible tracks whose content is larger than their share count as fixed.
        func fraction(_ range: Range<Int>, _ given: Double) -> Double {
            var room = given
            var flexible: [(track: Int, share: Double)] = []
            for t in range {
                if most[t] == .flex && tracks[t].max.factor > 0 { flexible.append((t, size[t] / tracks[t].max.factor)) } else { room -= size[t] }
            }
            var factors = flexible.reduce(0) { $0 + tracks[$1.track].max.factor }
            for (t, _) in flexible.sorted(by: { ($1.share, $0.track) < ($0.share, $1.track) }) {
                let factor = tracks[t].max.factor
                if size[t] <= room / max(1, factors) * factor { break }
                (room, factors) = (room - size[t], factors - factor)
            }
            return factors > 1e-9 ? max(0, room / max(1, factors)) : 0
        }

        // Maximise (§11.6), then the flexible tracks (§11.7), then stretch those of size auto (§11.8).
        if let available {
            let space = available - gap * Double(max(0, n - 1))
            let sizes = size
            _ = share(Array(0..<n), space - size.reduce(0, +), { limit[$0] - sizes[$0] }, { size[$0] += $1 })
            flex(fraction(0..<n, space))
            let auto = (0..<n).filter { most[$0] == .auto }
            let free = space - size.reduce(0, +)
            if stretch && free > 0 {
                for t in auto { size[t] += free / Double(auto.count) }
            }
        } else if maxContent {
            size = limit
            var largest = 0.0
            for t in 0..<n where most[t] == .flex { largest = max(largest, size[t] / max(1, tracks[t].max.factor)) }
            for item in items {
                let range = item.start..<item.start + item.span
                if range.contains(where: { most[$0] == .flex }) { largest = max(largest, fraction(range, item.max - gap * Double(item.span - 1))) }
            }
            flex(largest)
        }
        return size
    }

    /// Shares space out equally, no track beyond its room; returns what is left.
    private static func share(_ tracks: [Int], _ given: Double, _ room: (Int) -> Double, _ add: (Int, Double) -> Void) -> Double {
        var space = given
        if space <= 0 { return 0 }
        var left = Double(tracks.count)
        for (track, most) in tracks.map({ (track: $0, room: max(0, room($0))) }).sorted(by: { ($0.room, $0.track) < ($1.room, $1.track) }) {
            let more = min(most, space / left)
            left -= 1
            space -= more
            add(track, more)
        }
        return space
    }
}

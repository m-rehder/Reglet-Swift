/// Result of the bidi resolution: embedding level per character.
package struct BidiResult {
    package let levels: [UInt8]
    package let removed: [Bool]
}

/// Unicode bidirectional algorithm (UAX #9) for direction-correct output
/// (phase P, P04). Works on code points and uses the generated Unicode data.
package enum BidiAlgorithm {
    private static let maxDepth = 125
    private static let maxBracketStack = 63

    /// Determines the paragraph direction P2/P3 (0 = LTR, 1 = RTL).
    package static func paragraphLevel(_ codePoints: [Int]) -> Int {
        for codePoint in codePoints {
            let bidiClass = BidiData.bidiClass(codePoint)
            if bidiClass == .l { return 0 }
            if bidiClass == .r || bidiClass == .al { return 1 }
        }
        return 0
    }

    /// Resolves the embedding levels of a paragraph.
    package static func resolve(_ codePoints: [Int], paragraphLevel: Int) -> BidiResult {
        // Without right-to-left letters, Arabic digits and explicit embeddings every character of a left-to-right
        // paragraph resolves to level 0 (W7 turns European digits into L); most text never needs the full algorithm.
        guard paragraphLevel == 0 else { return resolveFull(codePoints, paragraphLevel: paragraphLevel) }
        var removed = [Bool](repeating: false, count: codePoints.count)
        for index in codePoints.indices {
            let bidiClass = BidiData.bidiClass(codePoints[index])
            if bidiClass == .r || bidiClass == .al || bidiClass == .an || bidiClass.rawValue >= BidiClass.lre.rawValue {
                return resolveFull(codePoints, paragraphLevel: paragraphLevel)
            }
            removed[index] = bidiClass == .bn
        }
        return BidiResult(levels: [UInt8](repeating: 0, count: codePoints.count), removed: removed)
    }

    /// The full algorithm, without the shortcut for left-to-right text.
    package static func resolveFull(_ codePoints: [Int], paragraphLevel: Int) -> BidiResult {
        let count = codePoints.count
        var original = [BidiClass](repeating: .l, count: count)
        for index in 0..<count {
            original[index] = BidiData.bidiClass(codePoints[index])
        }

        var types = original
        var levels = [UInt8](repeating: 0, count: count)
        var removed = [Bool](repeating: false, count: count)

        let (matchingPdi, matchingIsolate) = matchIsolates(original)
        applyExplicitLevels(
            codePoints, original, &types, &levels, &removed, matchingPdi, paragraphLevel)

        var order: [Int] = []
        order.reserveCapacity(count)
        for index in 0..<count where !removed[index] {
            order.append(index)
        }

        let runs = buildRuns(order, levels)
        var runOf = [Int](repeating: -1, count: count)
        for runIndex in 0..<runs.count {
            for position in runs[runIndex].start...runs[runIndex].end {
                runOf[order[position]] = runIndex
            }
        }

        // continuation of a sequence run across an isolate with a matching PDI.
        var next = [Int](repeating: -1, count: runs.count)
        for runIndex in 0..<runs.count {
            let lastIndex = order[runs[runIndex].end]
            if isIsolate(original[lastIndex]), matchingPdi[lastIndex] >= 0 {
                next[runIndex] = runOf[matchingPdi[lastIndex]]
            }
        }

        for runIndex in 0..<runs.count {
            let firstIndex = order[runs[runIndex].start]
            if original[firstIndex] == .pdi, matchingIsolate[firstIndex] >= 0 {
                continue // continuation, not a sequence start
            }

            var sequence: [Int] = []
            var cursor = runIndex
            while cursor >= 0 {
                for position in runs[cursor].start...runs[cursor].end {
                    sequence.append(order[position])
                }
                cursor = next[cursor]
            }

            resolveSequence(
                codePoints, original, &types, sequence, runs[runIndex].level, levels, removed,
                paragraphLevel)
        }

        // I1/I2: implicit levels based on the resolved types.
        for index in order {
            var level = Int(levels[index])
            let type = types[index]
            if (level & 1) == 0 {
                if type == .r {
                    level += 1
                } else if type == .en || type == .an {
                    level += 2
                }
            } else if type == .l || type == .en || type == .an {
                level += 1
            }

            levels[index] = UInt8(level)
        }

        // X9 characters retain a neighbour's level so they do not split a visual run.
        for index in 0..<count where removed[index] {
            let neighbour = index > 0 ? index - 1 : (removed.firstIndex(of: false) ?? -1)
            levels[index] = neighbour >= 0 ? levels[neighbour] : UInt8(paragraphLevel)
        }

        applyL1(original, &levels, removed, paragraphLevel)
        return BidiResult(levels: levels, removed: removed)
    }

    /// Establishes the visual order (UAX #9, L2).
    package static func reorderVisual(_ levels: [UInt8]) -> [Int] {
        var order = Array(0..<levels.count)

        var maxLevel = 0
        var lowestOdd = UInt8.max
        for level in levels {
            maxLevel = max(maxLevel, Int(level))
            if (level & 1) == 1 {
                lowestOdd = min(lowestOdd, level)
            }
        }

        if lowestOdd == UInt8.max {
            return order
        }

        var level = maxLevel
        while level >= Int(lowestOdd) {
            var index = 0
            while index < order.count {
                if Int(levels[order[index]]) < level {
                    index += 1
                    continue
                }

                let start = index
                while index < order.count, Int(levels[order[index]]) >= level {
                    index += 1
                }

                order.replaceSubrange(start..<index, with: order[start..<index].reversed())
            }
            level -= 1
        }

        return order
    }

    private static func matchIsolates(_ original: [BidiClass]) -> ([Int], [Int]) {
        var matchingPdi = [Int](repeating: -1, count: original.count)
        var matchingIsolate = [Int](repeating: -1, count: original.count)
        var stack: [Int] = []
        for index in 0..<original.count {
            if isIsolate(original[index]) {
                stack.append(index)
            } else if original[index] == .pdi, !stack.isEmpty {
                let open = stack.removeLast()
                matchingPdi[open] = index
                matchingIsolate[index] = open
            }
        }
        return (matchingPdi, matchingIsolate)
    }

    private static func applyExplicitLevels(
        _ codePoints: [Int], _ original: [BidiClass], _ types: inout [BidiClass],
        _ levels: inout [UInt8], _ removed: inout [Bool], _ matchingPdi: [Int], _ paragraphLevel: Int
    ) {
        var stack: [(level: Int, override: BidiClass, isIsolate: Bool)] = [
            (paragraphLevel, .on, false)
        ]
        var overflowIsolate = 0
        var overflowEmbedding = 0
        var validIsolate = 0

        for index in 0..<original.count {
            let current = stack[stack.count - 1]
            switch original[index] {
            case .rle, .lre, .rlo, .lro:
                removed[index] = true
                types[index] = .bn
                levels[index] = UInt8(current.level)
                let newLevel = (original[index] == .rle || original[index] == .rlo)
                    ? nextOdd(current.level) : nextEven(current.level)
                if newLevel <= maxDepth, overflowIsolate == 0, overflowEmbedding == 0 {
                    let over: BidiClass = original[index] == .rlo ? .r
                        : original[index] == .lro ? .l : .on
                    stack.append((newLevel, over, false))
                } else if overflowIsolate == 0 {
                    overflowEmbedding += 1
                }

            case .rli, .lri, .fsi:
                levels[index] = UInt8(current.level)
                types[index] = .on
                let rightToLeft = original[index] == .rli
                    || (original[index] == .fsi && fsiIsRightToLeft(codePoints, original, matchingPdi, index))
                let newLevel = rightToLeft ? nextOdd(current.level) : nextEven(current.level)
                if newLevel <= maxDepth, overflowIsolate == 0, overflowEmbedding == 0 {
                    stack.append((newLevel, .on, true))
                    validIsolate += 1
                } else {
                    overflowIsolate += 1
                }

            case .pdi:
                if overflowIsolate > 0 {
                    overflowIsolate -= 1
                } else if validIsolate > 0 {
                    overflowEmbedding = 0
                    while !stack[stack.count - 1].isIsolate {
                        stack.removeLast()
                    }
                    stack.removeLast()
                    validIsolate -= 1
                }

                levels[index] = UInt8(stack[stack.count - 1].level)
                types[index] = .on

            case .pdf:
                removed[index] = true
                types[index] = .bn
                levels[index] = UInt8(current.level)
                if overflowIsolate > 0 {
                    // nothing
                } else if overflowEmbedding > 0 {
                    overflowEmbedding -= 1
                } else if !stack[stack.count - 1].isIsolate, stack.count > 1 {
                    stack.removeLast()
                }

            case .b:
                levels[index] = UInt8(paragraphLevel)
                stack = [(paragraphLevel, .on, false)]
                overflowIsolate = 0
                overflowEmbedding = 0
                validIsolate = 0

            default:
                if original[index] == .bn {
                    removed[index] = true
                    levels[index] = UInt8(current.level)
                    types[index] = .bn
                    break
                }

                levels[index] = UInt8(current.level)
                switch current.override {
                case .l: types[index] = .l
                case .r: types[index] = .r
                default: types[index] = original[index]
                }
            }
        }
    }

    private static func fsiIsRightToLeft(
        _ codePoints: [Int], _ original: [BidiClass], _ matchingPdi: [Int], _ index: Int
    ) -> Bool {
        let end = matchingPdi[index] >= 0 ? matchingPdi[index] : codePoints.count
        var i = index + 1
        while i < end {
            if isIsolate(original[i]), matchingPdi[i] >= 0 {
                i = matchingPdi[i] + 1
                continue
            }
            if original[i] == .l { return false }
            if original[i] == .r || original[i] == .al { return true }
            i += 1
        }
        return false
    }

    private static func buildRuns(
        _ order: [Int], _ levels: [UInt8]
    ) -> [(start: Int, end: Int, level: Int)] {
        var runs: [(start: Int, end: Int, level: Int)] = []
        var start = 0
        var position = 1
        while position <= order.count {
            if position == order.count || levels[order[position]] != levels[order[start]] {
                runs.append((start, position - 1, Int(levels[order[start]])))
                start = position
            }
            position += 1
        }
        return runs
    }

    /// Applies W1–N2 to an isolating run sequence and writes the types back.
    private static func resolveSequence(
        _ codePoints: [Int], _ original: [BidiClass], _ types: inout [BidiClass],
        _ sequence: [Int], _ sequenceLevel: Int, _ levels: [UInt8], _ removed: [Bool],
        _ paragraphLevel: Int
    ) {
        let length = sequence.count
        var work = [BidiClass](repeating: .on, count: length)
        for index in 0..<length {
            work[index] = types[sequence[index]]
        }

        let sos = sequenceDirection(
            sequenceLevel, prevLevel(sequence[0], levels, removed, paragraphLevel))
        let lastIndex = sequence[length - 1]
        let eos = isIsolate(original[lastIndex])
            ? directionOf(paragraphLevel)
            : sequenceDirection(sequenceLevel, nextLevel(lastIndex, levels, removed, paragraphLevel))

        applyWeak(&work, original, sequence, sos)
        applyBrackets(codePoints, &work, original, sequence, sequenceLevel, sos)
        applyNeutrals(&work, sos, eos, directionOf(sequenceLevel))

        for index in 0..<length {
            types[sequence[index]] = work[index]
        }
    }

    private static func applyWeak(
        _ work: inout [BidiClass], _ original: [BidiClass], _ sequence: [Int], _ sos: BidiClass
    ) {
        // W1
        for index in 0..<work.count where work[index] == .nsm {
            if index == 0 {
                work[index] = sos
            } else if isIsolate(original[sequence[index - 1]]) || original[sequence[index - 1]] == .pdi {
                work[index] = .on
            } else {
                work[index] = work[index - 1]
            }
        }

        // W2
        var strong = sos
        for index in 0..<work.count {
            if work[index] == .en, strong == .al {
                work[index] = .an
            }
            if work[index] == .l || work[index] == .r || work[index] == .al {
                strong = work[index]
            }
        }

        // W3
        for index in 0..<work.count where work[index] == .al {
            work[index] = .r
        }

        // W4
        if work.count >= 2 {
            for index in 1..<(work.count - 1) {
                if work[index] == .es, work[index - 1] == .en, work[index + 1] == .en {
                    work[index] = .en
                } else if work[index] == .cs,
                          (work[index - 1] == .en && work[index + 1] == .en)
                              || (work[index - 1] == .an && work[index + 1] == .an) {
                    work[index] = work[index - 1]
                }
            }
        }

        // W5
        var index = 0
        while index < work.count {
            if work[index] != .et {
                index += 1
                continue
            }
            let start = index
            while index < work.count, work[index] == .et {
                index += 1
            }
            let adjacentEn = (start > 0 && work[start - 1] == .en)
                || (index < work.count && work[index] == .en)
            if adjacentEn {
                for j in start..<index { work[j] = .en }
            }
        }

        // W6
        for index in 0..<work.count where work[index] == .es || work[index] == .et || work[index] == .cs {
            work[index] = .on
        }

        // W7
        strong = sos
        for index in 0..<work.count {
            if work[index] == .en, strong == .l {
                work[index] = .l
            }
            if work[index] == .l || work[index] == .r {
                strong = work[index]
            }
        }
    }

    private static func applyBrackets(
        _ codePoints: [Int], _ work: inout [BidiClass], _ original: [BidiClass], _ sequence: [Int],
        _ sequenceLevel: Int, _ sos: BidiClass
    ) {
        var stack: [(index: Int, paired: Int)] = []
        var pairs: [(open: Int, close: Int)] = []
        for index in 0..<work.count {
            // BD14/BD15: only a bracket whose current type is ON counts (an override LRO/RLO turns it into L/R).
            guard let bracket = BidiData.bracket(codePoints[sequence[index]]), work[index] == .on else { continue }

            if bracket.isOpen {
                // BD16: the bracket stack is limited to 63 elements; on overflow the
                // pairing is aborted for the rest of the sequence.
                if stack.count >= maxBracketStack { break }
                stack.append((index, canonicalBracket(bracket.paired)))
                continue
            }

            // Closing bracket: search for a matching opening one. If none is found,
            // the stack stays unchanged (the bracket is ignored).
            let closer = canonicalBracket(codePoints[sequence[index]])
            var match = -1
            var s = stack.count - 1
            while s >= 0 {
                if stack[s].paired == closer {
                    match = s
                    break
                }
                s -= 1
            }

            if match >= 0 {
                pairs.append((stack[match].index, index))
                stack.removeSubrange(match..<stack.count)
            }
        }

        pairs.sort { $0.open < $1.open }
        let embedding = directionOf(sequenceLevel)
        let opposite: BidiClass = embedding == .l ? .r : .l

        for pair in pairs {
            let (insideEmbedding, insideOpposite) = strongInside(
                work, pair.open + 1, pair.close - 1, embedding, opposite)
            var resolved: BidiClass?
            if insideEmbedding {
                resolved = embedding
            } else if insideOpposite {
                let before = strongBefore(work, pair.open, sos)
                resolved = before == opposite ? opposite : embedding
            }

            guard let resolved else { continue }

            work[pair.open] = resolved
            work[pair.close] = resolved

            // Following NSM follow the bracket.
            var i = pair.open + 1
            while i < pair.close, original[sequence[i]] == .nsm {
                work[i] = resolved
                i += 1
            }

            i = pair.close + 1
            while i < work.count, original[sequence[i]] == .nsm {
                work[i] = resolved
                i += 1
            }
        }
    }

    private static func strongInside(
        _ work: [BidiClass], _ start: Int, _ end: Int, _ embedding: BidiClass, _ opposite: BidiClass
    ) -> (embedding: Bool, opposite: Bool) {
        var foundEmbedding = false
        var foundOpposite = false
        if start <= end {
            for index in start...end {
                let strong = asStrong(work[index])
                if strong == embedding {
                    foundEmbedding = true
                } else if strong == opposite {
                    foundOpposite = true
                }
            }
        }
        return (foundEmbedding, foundOpposite)
    }

    private static func canonicalBracket(_ codePoint: Int) -> Int {
        switch codePoint {
        case 0x2329: return 0x3008
        case 0x232A: return 0x3009
        default: return codePoint
        }
    }

    private static func strongBefore(_ work: [BidiClass], _ index: Int, _ sos: BidiClass) -> BidiClass {
        var i = index - 1
        while i >= 0 {
            let strong = asStrong(work[i])
            if strong != .on { return strong }
            i -= 1
        }
        return sos == .l ? .l : .r
    }

    private static func applyNeutrals(
        _ work: inout [BidiClass], _ sos: BidiClass, _ eos: BidiClass, _ embedding: BidiClass
    ) {
        var index = 0
        while index < work.count {
            if !isNeutral(work[index]) {
                index += 1
                continue
            }

            let start = index
            while index < work.count, isNeutral(work[index]) {
                index += 1
            }

            var before = start == 0 ? sos : asStrong(work[start - 1])
            var after = index == work.count ? eos : asStrong(work[index])
            if before == .on { before = sos }
            if after == .on { after = eos }

            let resolved = before == after ? before : embedding
            for j in start..<index { work[j] = resolved }
        }
    }

    private static func asStrong(_ type: BidiClass) -> BidiClass {
        switch type {
        case .l: return .l
        case .r, .al, .en, .an: return .r
        default: return .on
        }
    }

    private static func isNeutral(_ type: BidiClass) -> Bool {
        type == .b || type == .s || type == .ws || type == .on
    }

    private static func sequenceDirection(_ level: Int, _ neighborLevel: Int) -> BidiClass {
        directionOf(max(level, neighborLevel))
    }

    private static func prevLevel(
        _ index: Int, _ levels: [UInt8], _ removed: [Bool], _ paragraphLevel: Int
    ) -> Int {
        index - 1 >= 0 ? Int(levels[index - 1]) : paragraphLevel
    }

    private static func nextLevel(
        _ index: Int, _ levels: [UInt8], _ removed: [Bool], _ paragraphLevel: Int
    ) -> Int {
        index + 1 < levels.count ? Int(levels[index + 1]) : paragraphLevel
    }

    private static func directionOf(_ level: Int) -> BidiClass { (level & 1) == 0 ? .l : .r }

    private static func isIsolate(_ type: BidiClass) -> Bool {
        type == .lri || type == .rli || type == .fsi
    }

    private static func nextOdd(_ level: Int) -> Int { (level + 1) | 1 }
    private static func nextEven(_ level: Int) -> Int { (level + 2) & ~1 }

    private static func applyL1(
        _ original: [BidiClass], _ levels: inout [UInt8], _ removed: [Bool], _ paragraphLevel: Int
    ) {
        for index in 0..<original.count where original[index] == .b || original[index] == .s {
            levels[index] = UInt8(paragraphLevel)
            var j = index - 1
            while j >= 0, original[j] == .ws || isIsolate(original[j]) || original[j] == .pdi || removed[j] {
                levels[j] = UInt8(paragraphLevel)
                j -= 1
            }
        }

        var j = original.count - 1
        while j >= 0, original[j] == .ws || isIsolate(original[j]) || original[j] == .pdi || removed[j] {
            levels[j] = UInt8(paragraphLevel)
            j -= 1
        }
    }
}

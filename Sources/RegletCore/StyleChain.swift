/// Resolves styles over their parent chains (`w:basedOn`, `style:parent-style-name`) once each,
/// iteratively and memoized: a crafted long chain neither exhausts the stack nor costs quadratic
/// time. The result for a key equals the recursive definition
/// `resolve(k) = combine(resolve(parent(k)) ?? base, k)` with a per-key cycle guard.
package enum StyleChain {
    /// - Parameters:
    ///   - keys: the keys to resolve; keys without a link resolve to `base`.
    ///   - parent: the parent key of a key, nil at the root.
    ///   - has: whether a key has a link.
    ///   - stop: a parent that ends the chain with its own value (e.g. a named style kept as a reference).
    package static func resolveAll<V>(
        _ keys: [String],
        parent: (String) -> String?,
        has: (String) -> Bool,
        stop: (String) -> V? = { _ in nil },
        base: V,
        combine: (V, String) -> V
    ) -> [String: V] {
        // `memo` holds results that do not depend on where a walk starts and can seed other walks;
        // the root of a walk that hit a cycle only goes into `result`.
        var memo: [String: V] = [:]
        var result: [String: V] = [:]
        for key in keys where result[key] == nil {
            guard has(key) else {
                result[key] = base
                continue
            }
            var path = [key]
            var onPath: Set<String> = [key]
            var start = base
            var cycle = false
            var current = key
            while true {
                guard let next = parent(current) else { break }
                if let value = stop(next) { start = value; break }
                if let value = memo[next] { start = value; break }
                guard has(next) else { break }
                if onPath.contains(next) { cycle = true; break }
                path.append(next)
                onPath.insert(next)
                current = next
            }
            var value = start
            for node in path.reversed() {
                value = combine(value, node)
                // Inside a cycle the result depends on where the walk started; keep only the root.
                if !cycle { memo[node] = value; result[node] = value }
            }
            result[key] = value
        }
        return result
    }

    /// Whether some key's parent is missing or its chain is cyclic.
    package static func hasBrokenChain(_ keys: [String], parent: (String) -> String?, has: (String) -> Bool) -> Bool {
        var finished = Set<String>()
        for key in keys where !finished.contains(key) && has(key) {
            var path: [String] = []
            var onPath = Set<String>()
            var current = key
            while true {
                path.append(current)
                onPath.insert(current)
                guard let next = parent(current) else { break }
                if !has(next) || onPath.contains(next) { return true }
                if finished.contains(next) { break }
                current = next
            }
            finished.formUnion(path)
        }
        return false
    }
}

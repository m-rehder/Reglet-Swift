/// Reports unsupported features according to `UnsupportedContentBehavior`:
/// either collected as a warning or raised as an error. Silent data loss is
/// thereby excluded.
package final class UnsupportedFeatureHandler {
    /// The configured behavior.
    package let behavior: UnsupportedContentBehavior
    private var warnings: [WriteWarning] = []

    package init(_ behavior: UnsupportedContentBehavior) {
        self.behavior = behavior
    }

    /// The warnings collected so far.
    package var collectedWarnings: [WriteWarning] { warnings }

    /// Reports an unsupported feature; throws in `.fail` mode.
    package func report(_ message: String) throws {
        if behavior == .fail {
            throw RegletError.unsupported(message)
        }
        warnings.append(WriteWarning(message))
    }

    private var reported: Set<String> = []

    /// A handler that reports as this one would, into its own list; `adopt` takes its reports over.
    package func fork() -> UnsupportedFeatureHandler {
        let fork = UnsupportedFeatureHandler(behavior)
        fork.reported = reported
        return fork
    }

    /// Takes over the reports of a `fork()`, as if they had been made here.
    package func adopt(_ fork: UnsupportedFeatureHandler) {
        warnings.append(contentsOf: fork.warnings)
        reported.formUnion(fork.reported)
    }

    /// Reports a message once, however often the writer meets the same thing (one per run, cell, …).
    package func reportOnce(_ message: String) throws {
        if reported.insert(message).inserted { try report(message) }
    }
}

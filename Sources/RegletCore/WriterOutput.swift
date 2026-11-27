import Foundation

/// The produced package bytes together with the `WriteResult` (warnings and
/// optional metrics).
public struct WriteOutput: Sendable {
    /// The produced document bytes.
    public let data: [UInt8]
    /// Collected warnings and optional metrics.
    public let result: WriteResult

    public init(data: [UInt8], result: WriteResult) {
        self.data = data
        self.result = result
    }
}

/// Shared output logic of the writers: measures the duration when metrics are
/// requested and assembles the `WriteResult`.
package enum WriterOutput {
    /// Runs `build` while measuring the duration when metrics are requested.
    package static func timed<T>(
        collectMetrics: Bool,
        _ build: () throws -> T
    ) rethrows -> (value: T, duration: TimeInterval) {
        guard collectMetrics else {
            return (try build(), 0)
        }
        let start = DispatchTime.now()
        let value = try build()
        let elapsed = DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds
        return (value, Double(elapsed) / 1_000_000_000)
    }

    /// Assembles a `WriteResult`. `pages` is the page count if the format knows
    /// it (otherwise nil).
    package static func result(
        warnings: [WriteWarning],
        pages: Int?,
        bytes: Int,
        duration: TimeInterval,
        collectMetrics: Bool
    ) -> WriteResult {
        guard collectMetrics else {
            return WriteResult(warnings: warnings)
        }
        return WriteResult(
            warnings: warnings,
            metrics: WriteMetrics(duration: duration, pages: pages, bytes: bytes))
    }
}

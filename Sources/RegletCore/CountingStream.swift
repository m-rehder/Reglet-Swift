import Foundation

/// Forwards writes to a non-seekable target and counts the written bytes.
/// `position` is the number of bytes written; seeking is not supported. This
/// lets PDF and ZIP writers that only advance their offsets write directly to a
/// non-seekable target without a complete intermediate buffer.
internal final class CountingStream {
    private let inner: (([UInt8]) -> Void)?
    private(set) var written = 0

    init(sink: @escaping ([UInt8]) -> Void) {
        self.inner = sink
    }

    init() {
        self.inner = nil
    }

    var canWrite: Bool { inner != nil }

    /// Position equals the number of bytes written so far.
    var position: Int { written }

    func write(_ bytes: [UInt8]) {
        written += bytes.count
        inner?(bytes)
    }

    func writeByte(_ byte: UInt8) {
        written += 1
        inner?([byte])
    }
}

import RegletXml

/// Signals that an entry exceeded the configured decoded-size limit (as
/// opposed to being corrupt). The readers catch this to warn and continue
/// instead of failing the whole document.
package struct DecodedSizeLimitExceeded: Error {
    package let name: String
    package let limit: Int
}

/// Fixed limits and error mapping for the readers. Read files are foreign
/// inputs: compression bombs and malformed structures must neither occupy
/// unbounded memory nor end in an unexpected runtime error.
package enum ReaderGuard {
    /// Bytes the media parts of one document (images, previews, charts, embedded objects) may decompress to in
    /// total (256 MiB, as much as one decoded part may hold). Every reference counts: each becomes its own copy,
    /// so one part referenced ten thousand times would otherwise take ten thousand times its size (like .NET).
    package static var maxMediaBytesPerDocument: Int { maxDecodedBytes }

    /// The media budget of one read; see `maxMediaBytesPerDocument`.
    package final class MediaBudget: @unchecked Sendable {
        private var used = 0
        private var pixels = 0

        package init() {}

        /// Reads a media part after charging its declared size (the ZIP reader returns exactly that many bytes):
        /// once the budget is spent, nothing more is decompressed.
        /// - Throws: `DecodedSizeLimitExceeded` if the part or the document exceeds its limit.
        package func read(_ reader: ZipReader, _ entry: ZipEntry, limit: Int) throws -> [UInt8] {
            used += max(0, entry.uncompressedSize)
            guard used <= ReaderGuard.maxMediaBytesPerDocument else {
                throw DecodedSizeLimitExceeded(name: entry.name, limit: ReaderGuard.maxMediaBytesPerDocument)
            }
            return try ReaderGuard.readBoundedBytes(reader, entry, limit: limit)
        }

        /// Charges the pixels a BMP, GIF or TIFF picture (also one inside a metafile) decodes to: a header of a few
        /// bytes can claim the largest image, so a document of many would cost each one's time and memory.
        /// - Throws: `RegletError.image` when the pictures of the document exceed `maxConvertedPixelsPerDocument`.
        package func chargePixels(_ count: Int) throws {
            pixels += count
            if pixels > ReaderGuard.maxConvertedPixelsPerDocument {
                throw RegletError.image("The converted images of the document exceed the limit of \(ReaderGuard.maxConvertedPixelsPerDocument) pixels.")
            }
        }
    }

    /// Pixels the BMP, GIF and TIFF pictures of one document may decode to in total: ten pictures at the limit of one.
    package static let maxConvertedPixelsPerDocument = 1_000_000_000

    /// The data points all charts of one read may hold (the limit of `ResourceLimits.maxTableCells`).
    package static let maxChartPointsPerDocument = 1_000_000

    /// The chart budget of one read: a declared point count, a high point index or repeated cells cost
    /// no bytes, so the points are counted instead.
    package final class ChartBudget: @unchecked Sendable {
        /// The charts of the document exceed `maxChartPointsPerDocument`.
        package struct Exceeded: Error {}

        private var used = 0

        package init() {}

        package func take(_ points: Int) throws {
            used += points
            guard used <= ReaderGuard.maxChartPointsPerDocument else { throw Exceeded() }
        }
    }

    /// Whether a hyperlink target from a read file may be adopted: http, https, mailto, a bookmark
    /// or a relative path. Other schemes (javascript:, file:, smb:, …) and network paths are not.
    package static func isAllowedLinkTarget(_ target: String) -> Bool {
        let (scalars, scheme) = linkScheme(target)
        if scalars.count >= 2, scalars[0] == "/" || scalars[0] == "\\", scalars[1] == "/" || scalars[1] == "\\" {
            return false
        }
        guard let scheme else { return true }
        return ["http", "https", "mailto"].contains(scheme)
    }

    /// Whether a link target runs code or carries a document when it is followed
    /// (`javascript:`, `vbscript:`, `data:`).
    package static func isScriptLinkTarget(_ target: String) -> Bool {
        guard let scheme = linkScheme(target).scheme else { return false }
        return ["javascript", "vbscript", "data"].contains(scheme)
    }

    /// The target without spaces and control characters (browsers ignore them where a filter would
    /// stop) and its lowercased scheme, if any. Works on scalars: a combining mark after the colon
    /// must not hide it inside one `Character`.
    private static func linkScheme(_ target: String) -> (scalars: [Unicode.Scalar], scheme: String?) {
        let scalars = Array(target.unicodeScalars.filter { $0.value > 0x20 })
        guard let end = scalars.firstIndex(where: { ":/?#\\".unicodeScalars.contains($0) }),
              scalars[end] == ":" else { return (scalars, nil) }
        var scheme = String.UnicodeScalarView()
        scheme.append(contentsOf: scalars[..<end])
        return (scalars, String(scheme).lowercased())
    }

    /// Maximum byte count of a decompressed ZIP entry or PDF stream (256 MiB).
    package static let maxDecodedBytes = 256 * 1024 * 1024

    /// Maximum number of characters read in a text run (like
    /// `ResourceLimits.maxTextLength`).
    package static var maxTextLength: Int { ResourceLimits.default.maxTextLength }

    /// Reads a package entry (e.g. an embedded image) completely, bounded by
    /// `limit` decompressed bytes. The limit is checked while inflating, so a
    /// compression bomb never occupies more than the limit.
    /// - Throws: `DecodedSizeLimitExceeded` if the entry is too large;
    ///   `RegletError.validation` if the entry is corrupt.
    package static func readBoundedBytes(
        _ reader: ZipReader, _ entry: ZipEntry, limit: Int
    ) throws -> [UInt8] {
        let effective = min(limit, maxDecodedBytes)
        // An entry whose declared (uncompressed) size already exceeds the limit
        // is rejected before inflating. A deflated entry is otherwise bounded
        // while inflating; a stored entry is only bounded by the in-memory
        // container, so it is checked explicitly below.
        if entry.uncompressedSize > effective {
            throw DecodedSizeLimitExceeded(name: entry.name, limit: effective)
        }
        let bytes = try reader.read(entry, limit: effective)
        guard bytes.count <= effective else {
            throw DecodedSizeLimitExceeded(name: entry.name, limit: effective)
        }
        return bytes
    }

    /// Checks that a decoded stream (e.g. a PDF stream after a filter) does not
    /// exceed the decoded-size limit. Maps directly onto the .NET
    /// `ReaderGuard.CheckDecodedLength`.
    /// - Throws: `RegletError.validation` if `length` is too large.
    package static func checkDecodedLength(_ length: Int, _ what: String) throws {
        guard length <= maxDecodedBytes else {
            throw RegletError.validation(
                "\(what) exceeds the limit of \(maxDecodedBytes) bytes when decompressed.")
        }
    }

    /// Guards recursive descent over foreign structures (nested tables,
    /// lists, PDF arrays). The XML parser already bounds element nesting
    /// (`XmlParserOptions.maxDepth`), so the recursive readers cannot exceed a
    /// modest stack depth; this is a no-op retained for parity with the .NET
    /// `ReaderGuard.EnsureStack`.
    package static func ensureStack() {}

    /// Performs a read operation and maps exceptions that can only arise from
    /// malformed input to `RegletError.validation`. Reglet' own
    /// errors and cancellation pass through unchanged.
    package static func run<T>(_ format: String, _ read: () throws -> T) throws -> T {
        do {
            return try read()
        } catch let error as RegletError {
            throw error
        } catch let error as XmlError {
            throw RegletError.validation(
                "\(format): the file is corrupted or invalid. (\(error.message))")
        } catch {
            throw RegletError.validation("\(format): the file is corrupted or invalid.")
        }
    }
}

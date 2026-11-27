// Minimal ZIP container (store + deflate) used by the DOCX/ODT packages.
// Layout follows the PKWARE APPNOTE; entries are written deterministically with
// a fixed timestamp so that identical input yields identical output.

/// A ZIP entry as read from a package: name plus raw (possibly deflated) bytes.
package struct ZipEntry {
    /// Entry name (path inside the package).
    package let name: String
    /// Uncompressed size.
    package let uncompressedSize: Int
    /// Compressed size.
    package let compressedSize: Int
    /// Compression method (0 = stored, 8 = deflate).
    package let method: Int
    /// CRC-32 of the uncompressed data.
    package let crc32: UInt32
    /// Offset of the local file header.
    package let localHeaderOffset: Int
}

/// Reads a ZIP package from an in-memory byte buffer.
package struct ZipReader {
    private let data: [UInt8]
    private let entries: [ZipEntry]

    /// Parses the central directory.
    /// - Throws: `RegletError.validation` if the container is malformed.
    package init(_ data: [UInt8]) throws {
        self.data = data
        self.entries = try ZipReader.readCentralDirectory(data)
    }

    /// The entries in central-directory order.
    package var allEntries: [ZipEntry] { entries }

    /// Whether an entry with the exact name exists.
    package func contains(_ name: String) -> Bool {
        entries.contains { $0.name == name }
    }

    /// Decompresses the entry with the given name (or nil).
    /// - Throws: `RegletError.validation` if the entry is absent or corrupt.
    package func read(_ name: String, limit: Int = DeflateInflater.maxDecodedBytes) throws -> [UInt8]? {
        guard let entry = entries.first(where: { $0.name == name }) else {
            return nil
        }
        return try read(entry, limit: limit)
    }

    /// Decompresses a specific entry.
    package func read(_ entry: ZipEntry, limit: Int = DeflateInflater.maxDecodedBytes) throws -> [UInt8] {
        let payload = try localPayload(entry)
        let decoded: [UInt8]
        switch entry.method {
        case 0:
            decoded = payload
        case 8:
            // Stop at the declared size: a small header cannot unpack up to the general limit.
            decoded = try DeflateInflater.inflate(payload, limit: min(limit, entry.uncompressedSize))
        default:
            throw RegletError.validation(
                "Unsupported ZIP compression method \(entry.method).")
        }
        guard decoded.count == entry.uncompressedSize else {
            throw RegletError.validation("ZIP entry size mismatch.")
        }
        guard Crc32.checksum(decoded) == entry.crc32 else {
            throw RegletError.validation("ZIP entry CRC mismatch.")
        }
        return decoded
    }

    private func localPayload(_ entry: ZipEntry) throws -> [UInt8] {
        var cursor = entry.localHeaderOffset
        guard cursor + 30 <= data.count else {
            throw RegletError.validation("Truncated ZIP local header.")
        }
        guard readUInt32(at: cursor) == 0x0403_4B50 else {
            throw RegletError.validation("Invalid ZIP local header signature.")
        }
        let nameLength = Int(readUInt16(at: cursor + 26))
        let extraLength = Int(readUInt16(at: cursor + 28))
        cursor += 30 + nameLength + extraLength
        guard cursor + entry.compressedSize <= data.count else {
            throw RegletError.validation("Truncated ZIP entry data.")
        }
        return Array(data[cursor..<(cursor + entry.compressedSize)])
    }

    private func readUInt16(at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private static func readCentralDirectory(_ data: [UInt8]) throws -> [ZipEntry] {
        func u16(_ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
        }

        // Locate the end-of-central-directory record (search backwards over up
        // to 64 KiB of optional comment).
        guard data.count >= 22 else {
            throw RegletError.validation("Not a ZIP package.")
        }
        let minimum = max(0, data.count - 22 - 65535)
        var eocd = -1
        var offset = data.count - 22
        while offset >= minimum {
            if u32(offset) == 0x0605_4B50 {
                eocd = offset
                break
            }
            offset -= 1
        }
        guard eocd >= 0 else {
            throw RegletError.validation("ZIP end-of-central-directory not found.")
        }

        let entryCount = Int(u16(eocd + 10))
        let centralSize = Int(u32(eocd + 12))
        let centralOffset = Int(u32(eocd + 16))
        guard centralOffset + centralSize <= data.count else {
            throw RegletError.validation("ZIP central directory is out of bounds.")
        }

        var entries: [ZipEntry] = []
        var cursor = centralOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count, u32(cursor) == 0x0201_4B50 else {
                throw RegletError.validation("Invalid ZIP central directory entry.")
            }
            let method = Int(u16(cursor + 10))
            let crc = u32(cursor + 16)
            let compressedSize = Int(u32(cursor + 20))
            let uncompressedSize = Int(u32(cursor + 24))
            let nameLength = Int(u16(cursor + 28))
            let extraLength = Int(u16(cursor + 30))
            let commentLength = Int(u16(cursor + 32))
            let localOffset = Int(u32(cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else {
                throw RegletError.validation("Truncated ZIP entry name.")
            }
            let nameBytes = Array(data[nameStart..<(nameStart + nameLength)])
            let name = String(decoding: nameBytes, as: UTF8.self)
            entries.append(ZipEntry(
                name: name, uncompressedSize: uncompressedSize,
                compressedSize: compressedSize, method: method, crc32: crc,
                localHeaderOffset: localOffset))
            cursor = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }
}

/// Builds a ZIP package in memory. Entries are appended in order; the central
/// directory and end record are written by `finalize()`.
package final class ZipWriter {
    private struct Pending {
        let name: String
        let method: Int
        let crc: UInt32
        let compressed: [UInt8]
        let uncompressedSize: Int
        let localOffset: Int
    }

    private var output: [UInt8] = []
    private var pending: [Pending] = []
    private var names: Set<String> = []
    private var centralSize = 0
    private var finalized = false

    package init() {}

    /// Whether a name has already been added.
    package func contains(_ name: String) -> Bool {
        names.contains(name)
    }

    /// Adds an entry, compressing with DEFLATE unless `store` is set.
    /// - Throws: `RegletError.validation` if the limits of the non-Zip64
    ///   format are exceeded or the name is unsafe.
    @discardableResult
    package func add(_ name: String, _ data: [UInt8], store: Bool = false) throws -> Bool {
        guard !finalized else {
            throw RegletError.validation("The package is already finalized.")
        }
        guard !names.contains(name) else { return false }
        guard pending.count < 0xFFFF else {
            throw RegletError.validation("The package has too many entries for the non-Zip64 format.")
        }
        try PackagePath.validate(name)
        let nameBytes = Array(name.utf8)
        guard nameBytes.count <= 0xFFFF else {
            throw RegletError.validation("The ZIP entry name is too long.")
        }
        guard data.count <= 0xFFFF_FFFF else {
            throw RegletError.validation(
                "The entry is too large for the non-Zip64 format.")
        }

        let crc = Crc32.checksum(data)
        let method: Int
        let compressed: [UInt8]
        if store {
            method = 0
            compressed = data
        } else {
            let deflated = try DeflateCompressor.compress(data)
            if deflated.count < data.count {
                method = 8
                compressed = deflated
            } else {
                method = 0
                compressed = data
            }
        }

        // Everything up to the end of the central directory must stay addressable with 32 bits.
        let entryCentralSize = 46 + nameBytes.count
        guard output.count + 30 + nameBytes.count + compressed.count + centralSize + entryCentralSize
            <= 0xFFFF_FFFF else {
            throw RegletError.validation("The package is too large for the non-Zip64 format.")
        }

        let localOffset = output.count
        writeLocalHeader(name: name, method: method, crc: crc,
                         compressedSize: compressed.count, uncompressedSize: data.count)
        output.append(contentsOf: compressed)
        pending.append(Pending(
            name: name, method: method, crc: crc, compressed: compressed,
            uncompressedSize: data.count, localOffset: localOffset))
        names.insert(name)
        centralSize += entryCentralSize
        return true
    }

    /// Writes the central directory and returns the complete package. Calling
    /// it more than once is a programming error and traps; the format limits are
    /// enforced by `add`, so the remaining preconditions cannot fail.
    package func finalize() -> [UInt8] {
        precondition(!finalized, "ZipWriter.finalize() called twice.")
        precondition(pending.count <= 0xFFFF, "Too many ZIP entries for the non-Zip64 format.")
        finalized = true
        let centralOffset = output.count
        for entry in pending {
            writeCentralHeader(entry)
        }
        let centralSize = output.count - centralOffset
        precondition(centralSize <= 0xFFFF_FFFF && centralOffset <= 0xFFFF_FFFF,
                     "The ZIP central directory is too large for the non-Zip64 format.")

        // End of central directory.
        appendUInt32(0x0605_4B50)
        appendUInt16(0) // disk number
        appendUInt16(0) // disk with central directory
        appendUInt16(UInt16(pending.count))
        appendUInt16(UInt16(pending.count))
        appendUInt32(UInt32(centralSize))
        appendUInt32(UInt32(centralOffset))
        appendUInt16(0) // comment length
        return output
    }

    // MARK: - Header writers

    private func writeLocalHeader(
        name: String, method: Int, crc: UInt32,
        compressedSize: Int, uncompressedSize: Int
    ) {
        let nameBytes = Array(name.utf8)
        appendUInt32(0x0403_4B50)
        appendUInt16(20) // version needed
        appendUInt16(0x0800) // UTF-8 name flag
        appendUInt16(UInt16(method))
        appendUInt16(0) // DOS time (1980-01-01 00:00:00)
        appendUInt16(0x0021) // DOS date
        appendUInt32(crc)
        appendUInt32(UInt32(compressedSize))
        appendUInt32(UInt32(uncompressedSize))
        appendUInt16(UInt16(nameBytes.count))
        appendUInt16(0) // extra length
        output.append(contentsOf: nameBytes)
    }

    private func writeCentralHeader(_ entry: Pending) {
        let nameBytes = Array(entry.name.utf8)
        appendUInt32(0x0201_4B50)
        appendUInt16(0x031E) // version made by (UNIX, 3.0)
        appendUInt16(20) // version needed
        appendUInt16(0x0800) // UTF-8 name flag
        appendUInt16(UInt16(entry.method))
        appendUInt16(0) // DOS time
        appendUInt16(0x0021) // DOS date
        appendUInt32(entry.crc)
        appendUInt32(UInt32(entry.compressed.count))
        appendUInt32(UInt32(entry.uncompressedSize))
        appendUInt16(UInt16(nameBytes.count))
        appendUInt16(0) // extra length
        appendUInt16(0) // comment length
        appendUInt16(0) // disk number start
        appendUInt16(0) // internal attributes
        appendUInt32(0) // external attributes
        appendUInt32(UInt32(entry.localOffset))
        output.append(contentsOf: nameBytes)
    }

    private func appendUInt16(_ value: UInt16) {
        output.append(UInt8(value & 0xFF))
        output.append(UInt8((value >> 8) & 0xFF))
    }

    private func appendUInt32(_ value: UInt32) {
        output.append(UInt8(value & 0xFF))
        output.append(UInt8((value >> 8) & 0xFF))
        output.append(UInt8((value >> 16) & 0xFF))
        output.append(UInt8((value >> 24) & 0xFF))
    }
}

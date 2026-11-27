import RegletCore
import RegletXml

/// A package part loaded as XML, with the line of every element.
struct LoadedXml {
    let root: XmlElement
    private let newlines: [Int]

    init(root: XmlElement, bytes: [UInt8]) {
        self.root = root
        newlines = bytes.indices.filter { bytes[$0] == 0x0A }
    }

    /// The 1-based line of an element's start tag.
    func line(_ element: XmlElement) -> Int { Self.line(element.sourceOffset, newlines) }

    static func line(_ offset: Int, _ newlines: [Int]) -> Int {
        var low = 0, high = newlines.count
        while low < high {
            let middle = (low + high) / 2
            if newlines[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low + 1
    }
}

/// Loads a package part as XML within the reader limits; a malformed part is reported.
enum PackageXml {
    static func load(_ zip: ZipReader, _ entry: ZipEntry, _ issues: IssueList) throws -> LoadedXml? {
        let bytes: [UInt8]
        do {
            bytes = try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes)
        } catch {
            try issues.error(entry.name, nil, "The part cannot be decompressed: \(message(error))")
            return nil
        }
        do {
            return LoadedXml(root: try XmlPullParser.parse(bytes), bytes: bytes)
        } catch let error as XmlError {
            let newlines = bytes.indices.filter { bytes[$0] == 0x0A }
            try issues.error(entry.name, LoadedXml.line(error.offset, newlines), "The XML is not well-formed: \(error.message)")
            return nil
        }
    }

    static func read(_ zip: ZipReader, _ entry: ZipEntry, _ issues: IssueList) throws -> [UInt8]? {
        do {
            return try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes)
        } catch {
            try issues.error(entry.name, nil, "The part cannot be decompressed: \(message(error))")
            return nil
        }
    }

    static func message(_ error: Error) -> String {
        if case let RegletError.validation(text) = error { return text }
        return String(describing: error)
    }
}

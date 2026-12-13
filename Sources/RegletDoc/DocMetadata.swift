import RegletCore

/// The document properties of the summary information property set (MS-OLEPS) as RTF's info group.
enum DocMetadata {
    static func infoRtf(_ file: DocFile) throws -> String {
        guard let stream = file.summary, stream.count >= 48, try DocFile.u16(stream, 0) == 0xFFFE else { return "" }
        let set = try DocFile.i32(stream, 44)
        guard set >= 0, set + 8 <= stream.count else { return "" }
        let count = min(try DocFile.i32(stream, set + 4), 1000)
        var values: [Int: Int] = [:]
        var index = 0
        while index < count, set + 8 + index * 8 + 8 <= stream.count {
            values[try DocFile.i32(stream, set + 8 + index * 8)] = set + (try DocFile.i32(stream, set + 12 + index * 8))
            index += 1
        }

        // PID 1 is the code page of the single-byte strings.
        var codePage = 1252
        if let at = values[1], at >= 0, at + 6 <= stream.count, try DocFile.u16(stream, at) == 2 { codePage = try DocFile.u16(stream, at + 4) }
        func text(_ id: Int) throws -> String? {
            guard let offset = values[id], offset >= 0, offset + 8 <= stream.count else { return nil }
            let (type, length) = (try DocFile.i32(stream, offset), try DocFile.i32(stream, offset + 4))
            let start = offset + 8
            var units: [UInt16]
            if type == 0x1F, length > 0, start + length * 2 <= stream.count {
                units = (0..<length).map { UInt16(stream[start + $0 * 2]) | UInt16(stream[start + 1 + $0 * 2]) << 8 }
            } else if type == 0x1E, length > 0, start + length <= stream.count {
                units = (CodePageDecoder.make(codePage) ?? .windows1252).decode(Array(stream[start..<(start + length)]))
            } else {
                return nil
            }
            while units.last == 0 { units.removeLast() }
            return String(decoding: units, as: UTF16.self)
        }

        var rtf = "{\\info"
        for (id, word) in [(2, "title"), (3, "subject"), (4, "author"), (5, "keywords")] {
            if let value = try text(id), !value.isEmpty { rtf += "{\\\(word) \(DocRtf.escaped(value))}" }
        }
        return rtf + "}"
    }
}

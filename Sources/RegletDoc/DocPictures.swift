import RegletCore

/// Pictures as RTF `\pict` groups: in-line pictures (a PICF in the Data stream followed by an OfficeArt BLIP) and
/// floating ones (a shape anchored at a CP, whose BLIP is in the drawing group's store). PNG, JPEG, EMF and WMF pass as
/// they are; DIB and TIFF become PNG; what cannot be shown is reported.
final class DocPictures {
    private static let maxRecords = 100_000

    private let file: DocFile
    private let warn: (String) -> Void
    private var pibs: [Int: Int]?
    private var store: [Int] = []
    private var anchorTables: [[Int: (id: Int, width: Int, height: Int)]?] = [nil, nil]
    private var inlines: [Int: String] = [:]
    private var floatings: [Int: String] = [:]
    private var decoded = 0

    init(_ file: DocFile, warn: @escaping (String) -> Void) {
        self.file = file
        self.warn = warn
    }

    /// The picture of an in-line picture character, from its PICF at `fc` in the Data stream; a picture is decoded once,
    /// however often the text shows it.
    func inline(_ fc: Int) throws -> String {
        if let known = inlines[fc] { return known }
        let pict = try readInline(fc)
        inlines[fc] = pict
        return pict
    }

    private func readInline(_ fc: Int) throws -> String {
        guard let data = file.data, fc >= 0, fc + 68 <= data.count else {
            warn("DOC: a picture whose data is missing is left out.")
            return ""
        }
        let end = min(fc + Int(UInt32(truncatingIfNeeded: try DocFile.i32(data, fc))), data.count)
        let header = try DocFile.u16(data, fc + 4)
        let mode = try DocFile.u16(data, fc + 6)
        let (width, height) = (Sprms.short(data, fc + 28), Sprms.short(data, fc + 30))
        let (scaleX, scaleY) = (try DocFile.u16(data, fc + 32), try DocFile.u16(data, fc + 34))
        var at = fc + header
        if mode == 0x66, at < end { at += 1 + Int(data[at]) }
        guard mode == 0x64 || mode == 0x66 else {
            warn("DOC: a picture in an old metafile form is left out.")
            return ""
        }

        // An OfficeArtInlineSpContainer: the shape, then the BLIP store entries it uses.
        for record in try Self.records(data, at, end) {
            if record.type == 0xF004 { continue }
            if record.type == 0xF007, let blip = try blip(data, record.start, record.start + record.length, file.word) {
                return Self.pict(blip, width * scaleX / 1000, height * scaleY / 1000)
            }
            if record.type >= 0xF018, record.type <= 0xF117,
               let direct = try picture(data, record.type, record.instance, record.start, record.start + record.length) {
                return Self.pict(direct, width * scaleX / 1000, height * scaleY / 1000)
            }
        }
        warn("DOC: a picture in a form that cannot be read is left out.")
        return ""
    }

    /// The picture of a floating shape anchored at `cp` (PlcSpa), read in line.
    func floating(_ cp: Int) throws -> String {
        if let known = floatings[cp] { return known }
        // Shapes of the headers have their own list, counted from the start of the header story.
        let header = cp >= file.storyStart(2) && cp < file.storyStart(3)
        var pict = ""
        if let anchor = try anchors(header ? 1 : 0)[header ? cp - file.storyStart(2) : cp] {
            try readDrawings()
            if let pib = pibs?[anchor.id], pib > 0, pib <= store.count, let blip = try blip(file.table, store[pib - 1], -1, file.word) {
                warn("DOC: a floating picture is read in line.")
                pict = Self.pict(blip, abs(anchor.width), abs(anchor.height))
            }
        }
        if pict.isEmpty { warn("DOC: a drawing, text box or shape other than a picture is left out.") }
        floatings[cp] = pict
        return pict
    }

    /// The shapes anchored in the main text (0) or the headers (1), by their CP: shape id and size (FSPA).
    private func anchors(_ kind: Int) throws -> [Int: (id: Int, width: Int, height: Int)] {
        if let known = anchorTables[kind] { return known }
        var found: [Int: (id: Int, width: Int, height: Int)] = [:]
        let spa = try file.tableSlice(kind == 1 ? DocFile.plcSpaHdr : DocFile.plcSpaMom)
        let count = spa.count >= 4 ? (spa.count - 4) / 30 : 0
        for index in 0..<count {
            let entry = (count + 1) * 4 + index * 26
            let cp = try DocFile.i32(spa, index * 4)
            if found[cp] == nil {
                found[cp] = (try DocFile.i32(spa, entry), try DocFile.i32(spa, entry + 12) - DocFile.i32(spa, entry + 4),
                             try DocFile.i32(spa, entry + 16) - DocFile.i32(spa, entry + 8))
            }
        }
        anchorTables[kind] = found
        return found
    }

    /// The drawing group (OfficeArtContent): the BLIP store's entries and each shape's BLIP.
    private func readDrawings() throws {
        guard pibs == nil else { return }
        pibs = [:]
        var shape = -1
        let at = file.tableOffset(DocFile.dggInfo)
        let content = try file.tableSlice(DocFile.dggInfo)
        guard !content.isEmpty else { return }
        var visited = 0
        func walk(_ from: Int, _ to: Int, _ depth: Int) throws {
            for record in try Self.records(file.table, from, to) {
                visited += 1
                if visited > Self.maxRecords || depth > 16 { return }
                switch record.type {
                case 0xF001:
                    for entry in try Self.records(file.table, record.start, record.start + record.length) { store.append(entry.start - 8) }
                case 0xF000, 0xF002, 0xF003, 0xF004:
                    try walk(record.start, record.start + record.length, depth + 1)
                case 0xF00A where record.length >= 8:
                    shape = try DocFile.i32(file.table, record.start)
                case 0xF00B where shape != -1:
                    // The shape's properties: pib (0x4104) names its BLIP in the store.
                    var property = 0
                    while property * 6 + 6 <= record.length {
                        let id = try DocFile.u16(file.table, record.start + property * 6) & 0x3FFF
                        if id == 0x0104 {
                            if pibs?[shape] == nil { pibs?[shape] = try DocFile.i32(file.table, record.start + property * 6 + 2) }
                            break
                        }
                        property += 1
                    }
                default:
                    break
                }
            }
        }
        try walk(at, at + content.count, 0)
    }

    /// The picture of a BLIP store entry (FBSE) at `at`: its BLIP follows it, or is in the document stream at foDelay.
    private func blip(_ source: [UInt8], _ start: Int, _ limit: Int, _ delay: [UInt8]) throws -> (data: [UInt8], kind: String)? {
        var (at, end) = (start, limit)
        guard at >= 0, at + 8 <= source.count else { return nil }
        if end < 0 {
            // A store entry: its record header first.
            guard try DocFile.u16(source, at + 2) == 0xF007 else { return nil }
            end = min(at + 8 + Int(UInt32(truncatingIfNeeded: try DocFile.i32(source, at + 4))), source.count)
            at += 8
        }
        guard at + 36 <= end else { return nil }
        let size = try DocFile.i32(source, at + 20)
        let offset = try DocFile.i32(source, at + 28)
        let nameLength = Int(source[at + 33])
        let blip = at + 36 + nameLength
        if blip + 8 <= end, let record = try Self.records(source, blip, end).first {
            return try picture(source, record.type, record.instance, record.start, record.start + record.length)
        }

        // The BLIP is stored in the document stream (a delayed entry).
        if size > 8, offset >= 0, offset + size <= delay.count, let record = try Self.records(delay, offset, offset + size).first {
            return try picture(delay, record.type, record.instance, record.start, record.start + record.length)
        }
        return nil
    }

    /// A BLIP record's picture: its unique ids skipped, a metafile inflated.
    private func picture(_ source: [UInt8], _ type: Int, _ instance: Int, _ start: Int, _ end: Int) throws -> (data: [UInt8], kind: String)? {
        let uids = instance & 1 == 1 ? 32 : 16
        switch type {
        case 0xF01A, 0xF01B:
            var at = start + uids
            guard at + 34 <= end else { return nil }
            let (size, saved, compression) = (try DocFile.i32(source, at), try DocFile.i32(source, at + 28), source[at + 32])
            at += 34
            guard saved >= 0, at + saved <= end, size >= 0, size <= ReaderGuard.maxDecodedBytes else { return nil }
            try charge(compression == 0 ? size : saved)
            let stored = Array(source[at..<(at + saved)])
            guard let metafile = compression == 0 ? Self.inflate(stored, size) : stored else { return nil }
            return (metafile, type == 0xF01A ? "\\emfblip" : "\\wmetafile8")
        case 0xF01D, 0xF02A, 0xF01E, 0xF01F, 0xF029:
            let data = start + uids + 1
            guard data <= end else { return nil }
            try charge(end - data)
            var bytes = Array(source[data..<end])
            if type == 0xF01D || type == 0xF02A { return (bytes, "\\jpegblip") }
            if type == 0xF01F {
                // A DIB: a bitmap file once its 14-byte file header is in front.
                let colors = bytes.count >= 36 ? try DocFile.i32(bytes, 32) : 0
                let bits = bytes.count >= 16 ? try DocFile.u16(bytes, 14) : 24
                let palette = colors > 0 ? colors : bits <= 8 ? 1 << bits : 0
                let headerSize = bytes.count >= 4 ? try DocFile.i32(bytes, 0) : 40
                func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
                bytes = [0x42, 0x4D] + le32(14 + bytes.count) + [0, 0, 0, 0] + le32(14 + headerSize + palette * 4) + bytes
            }
            if type != 0xF01E {
                do {
                    bytes = try ImageConversion.toPng(bytes)
                } catch {
                    return nil
                }
            }
            return (bytes, "\\pngblip")
        default:
            return nil
        }
    }

    /// Counts the bytes a picture decodes to: all pictures of a document together stay within the decoded-size limit.
    private func charge(_ bytes: Int) throws {
        decoded += bytes
        guard decoded <= ReaderGuard.maxDecodedBytes else {
            throw RegletError.validation("DOC: the pictures are larger than the decoded-size limit.")
        }
    }

    /// A zlib stream (two header bytes, then DEFLATE) inflated to at most `size` bytes.
    private static func inflate(_ compressed: [UInt8], _ size: Int) -> [UInt8]? {
        guard compressed.count > 2, size > 0 else { return nil }
        return try? DeflateInflater.inflate(Array(compressed.dropFirst(2))[...], limit: size, stopAtLimit: true)
    }

    /// The OfficeArt records between two offsets: type, instance, and where its body starts and how long it is.
    private static func records(_ source: [UInt8], _ from: Int, _ limit: Int) throws -> [(type: Int, instance: Int, start: Int, length: Int)] {
        var result: [(type: Int, instance: Int, start: Int, length: Int)] = []
        let end = min(limit, source.count)
        var at = from
        while at >= 0, at + 8 <= end, result.count < maxRecords {
            let instance = try DocFile.u16(source, at) >> 4
            let type = try DocFile.u16(source, at + 2)
            var length = Int(UInt32(truncatingIfNeeded: try DocFile.i32(source, at + 4)))
            let start = at + 8
            if start + length > end { length = end - start }
            result.append((type, instance, start, length))
            at = start + length
        }
        return result
    }

    private static func pict(_ picture: (data: [UInt8], kind: String), _ width: Int, _ height: Int) -> String {
        var rtf = "{\\pict" + picture.kind
        if width > 0, height > 0 { rtf += "\\picwgoal\(width)\\pichgoal\(height)" }
        let digits = Array("0123456789ABCDEF".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(picture.data.count * 2)
        for byte in picture.data {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return rtf + "\n" + String(decoding: hex, as: UTF8.self) + "}"
    }
}

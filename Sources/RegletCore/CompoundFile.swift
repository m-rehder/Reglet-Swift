/// A minimal Microsoft compound file (MS-CFB, version 3, 512-byte sectors): the flat set of streams that an encrypted
/// OOXML package needs, and the streams the DOC reader reads. Port of the .NET `CompoundFile`.
package enum CompoundFile {
    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private static let sectorSize = 512
    private static let miniSectorSize = 64
    private static let miniStreamCutoff = 4096
    private static let maxRegionEntries = 109
    private static let freeSector: UInt32 = 0xFFFF_FFFF
    private static let endOfChain: UInt32 = 0xFFFF_FFFE
    private static let fatSector: UInt32 = 0xFFFF_FFFD
    private static let difatSector: UInt32 = 0xFFFF_FFFC
    private static let directoryEntrySize = 128

    package static func isCompoundFile(_ data: [UInt8]) -> Bool {
        data.count >= signature.count && Array(data[0..<signature.count]) == signature
    }

    package static func write(_ streams: [(name: String, data: [UInt8])]) throws -> [UInt8] {
        guard streams.count <= 64 else {
            throw RegletError.validation("At most 64 streams are supported in a compound file.")
        }

        // 1. The mini stream: all small streams one after the other, in 64-byte mini sectors.
        var miniStream: [UInt8] = []
        var miniFat: [UInt32] = []
        var miniStart: [String: Int] = [:]
        for (name, data) in streams where data.count < miniStreamCutoff {
            miniStart[name] = miniFat.count
            let sectors = max(1, (data.count + miniSectorSize - 1) / miniSectorSize)
            for index in 0..<sectors {
                let offset = index * miniSectorSize
                var chunk = [UInt8](repeating: 0, count: miniSectorSize)
                let count = data.isEmpty ? 0 : min(miniSectorSize, data.count - offset)
                if count > 0 { chunk.replaceSubrange(0..<count, with: data[offset..<offset + count]) }
                miniStream += chunk
                miniFat.append(index == sectors - 1 ? endOfChain : UInt32(miniFat.count + 1))
            }
        }
        let miniFatSectors = (miniFat.count * 4 + sectorSize - 1) / sectorSize

        // 2. Regular streams: the mini stream container and every large stream, sector by sector.
        var regular: [[UInt8]] = []
        var chains: [String: (start: Int, length: Int)] = [:]
        var nextSector = 0
        if !miniStream.isEmpty {
            let sectors = split(miniStream)
            chains["\u{1}mini"] = (nextSector, miniStream.count)
            nextSector += sectors.count
            regular += sectors
        }
        for (name, data) in streams where data.count >= miniStreamCutoff {
            let sectors = split(data)
            chains[name] = (nextSector, data.count)
            nextSector += sectors.count
            regular += sectors
        }
        let miniFatStart = nextSector
        nextSector += miniFatSectors

        // 3. The directory: the root entry and one entry per stream.
        let directorySectors = ((streams.count + 1) * directoryEntrySize + sectorSize - 1) / sectorSize
        let directoryStart = nextSector
        nextSector += directorySectors
        let dataSectors = nextSector

        // 4. The FAT covers the data sectors, itself and the DIFAT sectors.
        let (fatSectors, difatSectors) = try fitFat(dataSectors)
        var fat = [UInt32](repeating: freeSector, count: fatSectors * (sectorSize / 4))
        func chain(_ start: Int, _ sectors: Int) {
            for index in 0..<sectors { fat[start + index] = index == sectors - 1 ? endOfChain : UInt32(start + index + 1) }
        }
        if miniFatSectors > 0 { chain(miniFatStart, miniFatSectors) }
        chain(directoryStart, directorySectors)
        if !miniStream.isEmpty { chain(chains["\u{1}mini"]!.start, (miniStream.count + sectorSize - 1) / sectorSize) }
        for (name, data) in streams where data.count >= miniStreamCutoff {
            chain(chains[name]!.start, (data.count + sectorSize - 1) / sectorSize)
        }
        for index in 0..<fatSectors { fat[dataSectors + index] = fatSector }
        for index in 0..<difatSectors { fat[dataSectors + fatSectors + index] = difatSector }

        // 5. The header.
        var header = [UInt8](repeating: 0, count: sectorSize)
        header.replaceSubrange(0..<8, with: signature)
        put16(&header, 24, 0x003E)
        put16(&header, 26, 0x0003)
        put16(&header, 28, 0xFFFE)
        put16(&header, 30, 9)
        put16(&header, 32, 6)
        put32(&header, 40, 0)
        put32(&header, 44, UInt32(fatSectors))
        put32(&header, 48, UInt32(directoryStart))
        put32(&header, 52, 0)
        put32(&header, 56, UInt32(miniStreamCutoff))
        put32(&header, 60, miniFatSectors > 0 ? UInt32(miniFatStart) : endOfChain)
        put32(&header, 64, UInt32(miniFatSectors))
        put32(&header, 68, difatSectors > 0 ? UInt32(dataSectors + fatSectors) : endOfChain)
        put32(&header, 72, UInt32(difatSectors))
        let headerDifat = headerDifatCapacity(fatSectors, difatSectors)
        for index in 0..<maxRegionEntries {
            put32(&header, 76 + index * 4, index < headerDifat ? UInt32(dataSectors + index) : freeSector)
        }

        var output = header
        // 6. The data sectors.
        for sector in regular { output += sector }

        // 7. The mini FAT.
        var miniFatBytes = [UInt8](repeating: 0, count: miniFatSectors * sectorSize)
        for (index, value) in miniFat.enumerated() { put32(&miniFatBytes, index * 4, value) }
        output += miniFatBytes

        // 8. The directory.
        var directory = [UInt8](repeating: 0, count: directorySectors * directoryEntrySize * 0 + directorySectors * sectorSize)
        writeDirectoryEntry(&directory, 0, "Root Entry", 5, child: streams.isEmpty ? -1 : 1,
                            start: miniStream.isEmpty ? endOfChain : UInt32(chains["\u{1}mini"]!.start), size: miniStream.count)
        for (index, stream) in streams.enumerated() {
            let entry = index + 1
            let start = stream.data.count < miniStreamCutoff ? UInt32(miniStart[stream.name]!) : UInt32(chains[stream.name]!.start)
            writeDirectoryEntry(&directory, entry, stream.name, 2, right: index + 1 < streams.count ? entry + 1 : -1,
                                start: stream.data.isEmpty ? endOfChain : start, size: stream.data.count)
        }
        output += directory

        // 9. The FAT and the DIFAT sectors that do not fit into the header.
        var fatBytes = [UInt8](repeating: 0, count: fatSectors * sectorSize)
        for (index, value) in fat.enumerated() { put32(&fatBytes, index * 4, value) }
        output += fatBytes

        if difatSectors > 0 {
            let extra = fatSectors - headerDifatCapacity(fatSectors, difatSectors)
            var difatBytes = [UInt8](repeating: 0, count: difatSectors * sectorSize)
            let perSector = sectorSize / 4 - 1
            for index in 0..<extra {
                put32(&difatBytes, (index / perSector) * sectorSize + (index % perSector) * 4,
                      UInt32(dataSectors + headerDifatCapacity(fatSectors, difatSectors) + index))
            }
            for sector in 0..<difatSectors {
                let next = sector + 1 < difatSectors ? UInt32(dataSectors + fatSectors + sector + 1) : endOfChain
                put32(&difatBytes, sector * sectorSize + (sectorSize - 4), next)
            }
            output += difatBytes
        }
        return output
    }

    /// The stream with the given name (case-insensitive), or nil when the file has none.
    package static func read(_ data: [UInt8], _ name: String) throws -> [UInt8]? {
        guard isCompoundFile(data), data.count >= sectorSize else {
            throw RegletError.validation("The compound file is too short.")
        }
        guard read16(data, 30) == 9 else {
            throw RegletError.validation("Compound files with sectors other than 512 bytes (version 4) are not read.")
        }
        let fatSectors = Int(read32(data, 44))
        let directoryStart = read32(data, 48)
        let miniFatStart = read32(data, 60)
        let miniFatSectors = Int(read32(data, 64))
        let difatStart = read32(data, 68)
        let difatSectors = Int(read32(data, 72))
        guard fatSectors <= data.count / sectorSize, difatSectors <= data.count / sectorSize,
              miniFatSectors <= data.count / sectorSize else {
            throw RegletError.validation("The compound file states more sectors than it holds.")
        }

        var fatIds: [UInt32] = []
        for index in 0..<maxRegionEntries where fatIds.count < fatSectors {
            let id = read32(data, 76 + index * 4)
            if id != freeSector { fatIds.append(id) }
        }
        var difat = difatStart
        var visited = 0
        while visited < difatSectors, difat != endOfChain, difat != freeSector {
            let sector = try self.sector(data, difat)
            for slot in 0..<(sectorSize / 4 - 1) where fatIds.count < fatSectors {
                let id = read32(sector, slot * 4)
                if id != freeSector { fatIds.append(id) }
            }
            difat = read32(sector, sectorSize - 4)
            visited += 1
        }

        var fat: [UInt32] = []
        for id in fatIds {
            let sector = try self.sector(data, id)
            for slot in 0..<(sectorSize / 4) { fat.append(read32(sector, slot * 4)) }
        }

        let directory = try chain(data, fat, directoryStart, -1)
        let entry = find(directory, name)
        if entry < 0 { return nil }

        let size = Int(read32(directory, entry * directoryEntrySize + 120))
        let start = read32(directory, entry * directoryEntrySize + 116)
        if size == 0 { return [] }
        guard size <= data.count else {
            throw RegletError.validation("The compound file states a stream larger than the file.")
        }

        if size < miniStreamCutoff {
            let rootStart = read32(directory, 116)
            let rootSize = Int(read32(directory, 120))
            let miniStream = try chain(data, fat, rootStart, rootSize)
            let miniFatBytes = miniFatSectors > 0 ? try chain(data, fat, miniFatStart, miniFatSectors * sectorSize) : []
            var miniFat: [UInt32] = []
            var index = 0
            while index + 4 <= miniFatBytes.count { miniFat.append(read32(miniFatBytes, index)); index += 4 }

            var result: [UInt8] = []
            var miniSector = start
            var guardCount = 0
            var fits = true
            while miniSector != endOfChain, miniSector != freeSector, result.count < size, guardCount < 1_000_000 {
                guardCount += 1
                let offset = Int(miniSector) * miniSectorSize
                let count = min(miniSectorSize, size - result.count)
                if offset + count > miniStream.count { fits = false; break }
                result += miniStream[offset..<offset + count]
                miniSector = Int(miniSector) < miniFat.count ? miniFat[Int(miniSector)] : endOfChain
            }
            if fits, result.count == size { return result }
            // Some producers place a small stream in the regular sectors; the FAT chain is then the only reading.
            let fallback = try chain(data, fat, start, size)
            guard fallback.count == size else {
                throw RegletError.validation("The mini stream of the compound file is truncated.")
            }
            return fallback
        }
        return try chain(data, fat, start, size)
    }

    private static func fitFat(_ sectors: Int) throws -> (Int, Int) {
        let perSector = sectorSize / 4
        for fat in 1..<1_000_000 {
            let difat = fat <= maxRegionEntries ? 0 : (fat - maxRegionEntries + perSector - 2) / (perSector - 1)
            if fat * perSector >= sectors + fat + difat { return (fat, difat) }
        }
        throw RegletError.validation("The compound file would be too large.")
    }

    private static func headerDifatCapacity(_ fat: Int, _ difat: Int) -> Int { difat == 0 ? fat : maxRegionEntries }

    private static func split(_ data: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: data.count, by: sectorSize).map { offset in
            var sector = [UInt8](repeating: 0, count: sectorSize)
            let count = min(sectorSize, data.count - offset)
            sector.replaceSubrange(0..<count, with: data[offset..<offset + count])
            return sector
        }
    }

    private static func chain(_ data: [UInt8], _ fat: [UInt32], _ start: UInt32, _ size: Int) throws -> [UInt8] {
        var result: [UInt8] = []
        var sector = start
        var guardCount = 0
        while sector != endOfChain, sector != freeSector {
            // A chain cannot have more sectors than the file: a longer one loops (like .NET 7a26672).
            guardCount += 1
            guard guardCount <= data.count / sectorSize + 1 else {
                throw RegletError.validation("A sector chain of the compound file loops.")
            }
            guard Int(sector) < fat.count else {
                throw RegletError.validation("The compound file references a sector outside its FAT.")
            }
            result += try self.sector(data, sector)
            if size >= 0, result.count >= size { break }
            sector = fat[Int(sector)]
        }
        return size >= 0 && result.count > size ? Array(result[0..<size]) : result
    }

    private static func sector(_ data: [UInt8], _ index: UInt32) throws -> [UInt8] {
        let offset = sectorSize + Int(index) * sectorSize
        guard offset + sectorSize <= data.count else {
            throw RegletError.validation("The compound file is truncated.")
        }
        return Array(data[offset..<offset + sectorSize])
    }

    private static func writeDirectoryEntry(
        _ directory: inout [UInt8], _ index: Int, _ name: String, _ type: UInt8,
        child: Int32 = -1, right: Int32 = -1, left: Int32 = -1, start: UInt32 = endOfChain, size: Int
    ) {
        let offset = index * directoryEntrySize
        let units = Array(name.utf16)
        for (position, unit) in units.prefix(31).enumerated() {
            directory[offset + position * 2] = UInt8(unit & 0xFF)
            directory[offset + position * 2 + 1] = UInt8(unit >> 8)
        }
        put16(&directory, offset + 64, UInt16(min(units.count, 31) * 2 + 2))
        directory[offset + 66] = type
        directory[offset + 67] = 1
        put32(&directory, offset + 68, UInt32(bitPattern: left))
        put32(&directory, offset + 72, UInt32(bitPattern: right))
        put32(&directory, offset + 76, UInt32(bitPattern: child))
        put32(&directory, offset + 116, start)
        put32(&directory, offset + 120, UInt32(truncatingIfNeeded: size))
        put32(&directory, offset + 124, UInt32(truncatingIfNeeded: size >> 32))
    }

    private static func writeDirectoryEntry(
        _ directory: inout [UInt8], _ index: Int, _ name: String, _ type: UInt8,
        child: Int = -1, right: Int = -1, left: Int = -1, start: UInt32 = endOfChain, size: Int
    ) {
        writeDirectoryEntry(&directory, index, name, type, child: Int32(child), right: Int32(right),
                            left: Int32(left), start: start, size: size)
    }

    private static func entryName(_ directory: [UInt8], _ index: Int) -> String {
        let offset = index * directoryEntrySize
        let length = Int(read16(directory, offset + 64))
        guard length >= 2, length <= 64, offset + length <= directory.count else { return "" }
        let units = stride(from: 0, to: length - 2, by: 2).map {
            UInt16(directory[offset + $0]) | UInt16(directory[offset + $0 + 1]) << 8
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func put16(_ target: inout [UInt8], _ offset: Int, _ value: UInt16) {
        target[offset] = UInt8(value & 0xFF)
        target[offset + 1] = UInt8(value >> 8)
    }

    private static func put32(_ target: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for shift in 0..<4 { target[offset + shift] = UInt8((value >> (8 * UInt32(shift))) & 0xFF) }
    }

    /// The stream of that name among the root storage's children: their tree is walked from the root's child, each entry
    /// once, so a stream of an embedded object (inside a storage) is never taken for the document's own.
    private static func find(_ directory: [UInt8], _ name: String) -> Int {
        let count = directory.count / directoryEntrySize
        var pending = [count > 0 ? Int(Int32(bitPattern: read32(directory, 76))) : -1]
        var seen: Set<Int> = []
        let wanted = name.lowercased()
        while let index = pending.popLast() {
            guard index > 0, index < count, seen.insert(index).inserted else { continue }
            let offset = index * directoryEntrySize
            if directory[offset + 66] == 2, entryName(directory, index).lowercased() == wanted { return index }
            pending.append(Int(Int32(bitPattern: read32(directory, offset + 68))))
            pending.append(Int(Int32(bitPattern: read32(directory, offset + 72))))
        }
        return -1
    }

    private static func read16(_ source: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(source[offset]) | UInt16(source[offset + 1]) << 8
    }

    private static func read32(_ source: [UInt8], _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(source[offset + $1]) << (8 * UInt32($1)) }
    }
}

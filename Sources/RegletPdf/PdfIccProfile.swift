/// Creates a minimal sRGB ICC profile (ICC v2, RGB display) for the PDF/A
/// OutputIntent (phase R, R02). The profile is generated from code at runtime;
/// no binary file in the repository (zero dependency).
enum PdfIccProfile {
    /// Minimal sRGB profile with the required tags (desc, wtpt, rXYZ/gXYZ/bXYZ,
    /// rTRC/gTRC/bTRC, cprt).
    static func srgb() -> [UInt8] {
        var tags: [(signature: UInt32, data: [UInt8])] = [
            (signature("bTRC"), curve(2.2)),
            (signature("bXYZ"), xyz(0.1430612, 0.0606190, 0.7139280)),
            (signature("cprt"), text("Public Domain")),
            (signature("desc"), description("sRGB IEC61966-2.1")),
            (signature("gTRC"), curve(2.2)),
            (signature("gXYZ"), xyz(0.3851515, 0.7168870, 0.0970813)),
            (signature("rTRC"), curve(2.2)),
            (signature("rXYZ"), xyz(0.4360657, 0.2224932, 0.0139239)),
            (signature("wtpt"), xyz(0.9642, 1.0000, 0.8249)),
        ]
        tags.sort { $0.signature < $1.signature }

        let headerSize = 128
        let tableSize = 4 + tags.count * 12
        var offset = headerSize + tableSize
        var offsets = [Int](repeating: 0, count: tags.count)
        for index in 0..<tags.count {
            offsets[index] = offset
            offset += (tags[index].data.count + 3) & ~3
        }

        var profile = [UInt8](repeating: 0, count: offset)
        writeHeader(&profile)

        writeU32(&profile, headerSize, UInt32(tags.count))
        for index in 0..<tags.count {
            let entry = headerSize + 4 + index * 12
            writeU32(&profile, entry, tags[index].signature)
            writeU32(&profile, entry + 4, UInt32(offsets[index]))
            writeU32(&profile, entry + 8, UInt32(tags[index].data.count))
            for (byteIndex, byte) in tags[index].data.enumerated() {
                profile[offsets[index] + byteIndex] = byte
            }
        }

        // Set the profile size (field 0) only after assembly.
        writeU32(&profile, 0, UInt32(profile.count))
        return profile
    }

    private static func writeHeader(_ profile: inout [UInt8]) {
        writeU32(&profile, 8, 0x0210_0000) // Version 2.1
        writeAscii(&profile, 12, "mntr") // Display device
        writeAscii(&profile, 16, "RGB ")
        writeAscii(&profile, 20, "XYZ ")
        writeU16(&profile, 24, 2026)
        writeU16(&profile, 26, 10)
        writeU16(&profile, 28, 1)
        writeAscii(&profile, 36, "acsp")

        // PCS illuminant D50 (s15Fixed16).
        writeFixed16(&profile, 68, 0.9642)
        writeFixed16(&profile, 72, 1.0000)
        writeFixed16(&profile, 76, 0.8249)
    }

    private static func xyz(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 20)
        writeAscii(&data, 0, "XYZ ")
        writeFixed16(&data, 8, x)
        writeFixed16(&data, 12, y)
        writeFixed16(&data, 16, z)
        return data
    }

    private static func curve(_ gamma: Double) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 14)
        writeAscii(&data, 0, "curv")
        writeU32(&data, 8, 1)
        writeU16(&data, 12, UInt16(clamping: Int((gamma * 256).rounded(.toNearestOrEven))))
        return data
    }

    private static func text(_ value: String) -> [UInt8] {
        let bytes = Array(value.utf8)
        var data = [UInt8](repeating: 0, count: 8 + bytes.count + 1)
        writeAscii(&data, 0, "text")
        for (index, byte) in bytes.enumerated() { data[8 + index] = byte }
        return data
    }

    private static func description(_ value: String) -> [UInt8] {
        let ascii = Array(value.utf8)
        var data = [UInt8](repeating: 0, count: 12 + ascii.count + 1 + 4 + 4 + 2 + 1)
        writeAscii(&data, 0, "desc")
        writeU32(&data, 8, UInt32(ascii.count + 1))
        for (index, byte) in ascii.enumerated() { data[12 + index] = byte }
        // Unicode language code, Unicode count, ScriptCode and ScriptCode count remain 0.
        return data
    }

    private static func writeFixed16(_ destination: inout [UInt8], _ offset: Int, _ value: Double) {
        writeU32(&destination, offset, UInt32(bitPattern: Int32((value * 65536).rounded(.toNearestOrEven))))
    }

    private static func writeAscii(_ destination: inout [UInt8], _ offset: Int, _ value: String) {
        for (index, byte) in value.utf8.enumerated() { destination[offset + index] = byte }
    }

    private static func writeU16(_ destination: inout [UInt8], _ offset: Int, _ value: UInt16) {
        destination[offset] = UInt8((value >> 8) & 0xFF)
        destination[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeU32(_ destination: inout [UInt8], _ offset: Int, _ value: UInt32) {
        destination[offset] = UInt8((value >> 24) & 0xFF)
        destination[offset + 1] = UInt8((value >> 16) & 0xFF)
        destination[offset + 2] = UInt8((value >> 8) & 0xFF)
        destination[offset + 3] = UInt8(value & 0xFF)
    }

    private static func signature(_ value: String) -> UInt32 {
        let bytes = Array(value.utf8)
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }
}

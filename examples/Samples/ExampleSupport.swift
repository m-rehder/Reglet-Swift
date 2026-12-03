import Foundation
import Reglet
import RegletCore
import RegletDocx
import RegletOdt
import RegletPdf

/// An example: suite (upstream), name, document, target formats and writer
/// options; or, instead of a document, an action that writes its own files.
struct Example {
    /// The suite (`pdfsharp`, `gembox` or `reglet`).
    let suite: String
    /// The example name (without suite).
    let name: String
    /// The document to write; nil when `run` writes the files.
    let document: PortableDocument?
    /// Formats to write to (default: DOCX, ODT, PDF).
    var formats: [String] = ["docx", "odt", "pdf"]
    /// Optional format-specific writer options per file extension.
    var optionsFor: ((String) -> SampleWriteOptions?)?
    /// Instead of a document: gets the output directory and returns the files it wrote (a workbook).
    var run: ((String) throws -> [String])?

    /// Unique file name prefix, e.g. `pdfsharp-hello-world`.
    var fullName: String { "\(suite)-\(name)" }
}

/// Format-specific writer options chosen per extension.
enum SampleWriteOptions {
    case docx(DocxWriteOptions)
    case odt(OdtWriteOptions)
    case pdf(PdfWriteOptions)
}

/// Filler text from the PDFsharp/MigraDoc examples.
enum FillerText {
    static let shortText = "Andigna cons nonsectem accummo diamet nis diat."

    static let text =
        "Loboreet autpat, quis adigna conse dipit la consed exeril et utpatetuer autat, "
        + "voloboreet, consequamet ilit nos aut in henit ullam, sim doloreratis dolobore tat, "
        + "venim quissequat. Nisci tat laor ametumsan vulla feuisim ing eliquisi tatum autat, "
        + "velenisit iustionsed tis dunt exerostrud dolore verae."

    static let mediumText =
        "Incinibh ecte dionsent am, sisl ute magna faccum ing eu feugait ulla consequismod "
        + "tetum zzrilluptat. Ut velis accum dit la corper inci essequat, venis nisl dolutat. "
        + "Sandipit esequisit autpat. Magnibh et laortie feugiamcommy nulluptat dolorpero "
        + "eupis nonum augait wis dit, quamcon sequipit at vel il eui blaorper si tat ipit at "
        + "nis nullan hent num dunt irit."
}

/// Shared assets for the examples. The images are generated so that no binary
/// files lie in the repository (zero dependency is preserved).
enum ExampleAssets {
    /// Creates a valid, single-color RGB PNG (stored DEFLATE blocks).
    static func solidPng(_ width: Int, _ height: Int, _ red: UInt8, _ green: UInt8, _ blue: UInt8) -> [UInt8] {
        var raw: [UInt8] = []
        raw.reserveCapacity(height * (1 + width * 3))
        for _ in 0..<height {
            raw.append(0)
            for _ in 0..<width {
                raw.append(red); raw.append(green); raw.append(blue)
            }
        }

        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&png, "IHDR", ihdr)
        appendChunk(&png, "IDAT", zlibStored(raw))
        appendChunk(&png, "IEND", [])
        return png
    }

    /// Wraps raw bytes as a zlib stream with stored (uncompressed) DEFLATE
    /// blocks. Valid input for any inflater; keeps the example free of a
    /// dependency on the package's compressor.
    private static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var output: [UInt8] = [0x78, 0x01]
        var offset = 0
        repeat {
            let chunk = min(65535, data.count - offset)
            let isFinal = offset + chunk >= data.count
            output.append(isFinal ? 1 : 0)
            output.append(UInt8(chunk & 0xFF))
            output.append(UInt8((chunk >> 8) & 0xFF))
            let inverted = UInt16(chunk) ^ 0xFFFF
            output.append(UInt8(inverted & 0xFF))
            output.append(UInt8((inverted >> 8) & 0xFF))
            output.append(contentsOf: Array(data[offset..<(offset + chunk)]))
            offset += chunk
        } while offset < data.count
        let checksum = adler32(data)
        output.append(UInt8((checksum >> 24) & 0xFF))
        output.append(UInt8((checksum >> 16) & 0xFF))
        output.append(UInt8((checksum >> 8) & 0xFF))
        output.append(UInt8(checksum & 0xFF))
        return output
    }

    private static func adler32(_ data: [UInt8]) -> UInt32 {
        let modulus: UInt32 = 65521
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % modulus
            b = (b + a) % modulus
        }
        return (b << 16) | a
    }

    private static func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: crc32(Array(type.utf8) + data))
    }

    /// IEEE 802.3 CRC-32 as used by the PNG container.
    private static func crc32(_ data: [UInt8]) -> [UInt8] {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        crc ^= 0xFFFF_FFFF
        return [
            UInt8((crc >> 24) & 0xFF), UInt8((crc >> 16) & 0xFF),
            UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF),
        ]
    }
}

/// Writes a document to a byte buffer in the given format.
func writeBytes(_ document: PortableDocument, _ format: DocumentFormat,
                options: SampleWriteOptions? = nil) throws -> [UInt8] {
    var output: [UInt8] = []
    switch options {
    case .docx(let options): _ = try DocumentWriter.write(document, to: &output, format: format, options: options)
    case .odt(let options): _ = try DocumentWriter.write(document, to: &output, format: format, options: options)
    case .pdf(let options): _ = try DocumentWriter.write(document, to: &output, format: format, options: options)
    case nil: _ = try DocumentWriter.write(document, to: &output, format: format)
    }
    return output
}

/// Writes a document as DOCX bytes (used by the template/reading examples).
func writeDocx(_ document: PortableDocument) throws -> [UInt8] {
    try writeBytes(document, .docx)
}

/// Writes a document as ODT bytes (used by the template examples).
func writeOdt(_ document: PortableDocument) throws -> [UInt8] {
    try writeBytes(document, .odt)
}

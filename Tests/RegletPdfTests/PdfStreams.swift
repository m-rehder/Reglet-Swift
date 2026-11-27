import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Decodes bytes as Latin-1 so PDF structure tokens (which are ASCII) can be
/// searched without lossy UTF-8 repair.
func latin1(_ bytes: [UInt8]) -> String {
    String(bytes.map { Character(UnicodeScalar($0)) })
}

func latin1(_ bytes: ArraySlice<UInt8>) -> String {
    latin1(Array(bytes))
}

/// Shared helpers for reading the produced PDF bytes: xref parsing, FlateDecode
/// stream decompression and text extraction (port of `PdfStreams`).
enum PdfStreams {
    /// Decompresses all `/Filter /FlateDecode` streams and concatenates them.
    static func decompress(_ pdf: [UInt8]) -> String {
        decompressEach(pdf).joined()
    }

    /// The decompressed `/Filter /FlateDecode` streams, one per stream.
    static func decompressEach(_ pdf: [UInt8]) -> [String] {
        let data = pdf
        var result: [String] = []
        var index = 0
        let filter = Array("/Filter /FlateDecode".utf8)
        let streamStart = Array("stream\n".utf8)
        let streamEnd = Array("\nendstream".utf8)
        while index < data.count {
            guard let filterIndex = find(data, filter, index) else { break }
            guard let startMarker = find(data, streamStart, filterIndex) else { break }
            let start = startMarker + streamStart.count
            guard let end = find(data, streamEnd, start) else { break }
            let compressed = Array(data[start..<end])
            if let decoded = try? PdfStreamCompressor.decompress(compressed) {
                result.append(String(decoding: decoded, as: UTF8.self))
            }
            index = end
        }
        return result
    }

    /// Extracts the text pieces of all pages shown via `( … ) Tj`.
    static func extractText(_ pdf: [UInt8]) -> String {
        let content = decompress(pdf)
        var pieces: [String] = []
        let characters = Array(content)
        var index = 0
        while index < characters.count {
            guard characters[index] == "(" else { index += 1; continue }
            var depth = 1
            var current = ""
            var cursor = index + 1
            while cursor < characters.count, depth > 0 {
                let value = characters[cursor]
                if value == "\\", cursor + 1 < characters.count {
                    current.append(characters[cursor + 1])
                    cursor += 2
                    continue
                }
                if value == "(" { depth += 1 }
                if value == ")" { depth -= 1; if depth == 0 { break } }
                current.append(value)
                cursor += 1
            }
            var after = cursor + 1
            while after < characters.count, characters[after] == " " { after += 1 }
            if after + 1 < characters.count, characters[after] == "T", characters[after + 1] == "j" {
                pieces.append(current)
            }
            index = cursor + 1
        }
        return pieces.joined(separator: " ")
    }

    private static func find(_ data: [UInt8], _ needle: [UInt8], _ from: Int) -> Int? {
        guard !needle.isEmpty, data.count >= needle.count else { return nil }
        var index = max(0, from)
        while index + needle.count <= data.count {
            if Array(data[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }
}

/// A minimal structural validator: header, xref offsets, trailer and EOF.
enum PdfValidator {
    static func validate(_ pdf: [UInt8]) -> [String] {
        var errors: [String] = []
        let text = latin1(pdf)
        if !text.hasPrefix("%PDF-1.7") { errors.append("Missing %PDF-1.7 header.") }
        if !text.contains("trailer\n") { errors.append("Missing trailer.") }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%%EOF") {
            errors.append("Missing %%EOF.")
        }

        if let startIndex = text.range(of: "startxref", options: .backwards) {
            let tail = text[startIndex.upperBound...]
            let value = tail.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == " " })
                .first.map(String.init) ?? ""
            if let offset = Int(value), offset >= 0, offset < pdf.count {
                let slice = latin1(pdf[offset...])
                if !slice.hasPrefix("xref") { errors.append("startxref does not point at xref.") }
            } else {
                errors.append("startxref is not a valid offset.")
            }
        } else {
            errors.append("Missing startxref.")
        }

        if let xrefRange = text.range(of: "xref\n") {
            let block = text[xrefRange.upperBound...]
            if let trailerRange = block.range(of: "trailer") {
                let entries = String(block[block.startIndex..<trailerRange.lowerBound])
                    .split(separator: "\n", omittingEmptySubsequences: true)
                for (index, line) in entries.enumerated() where index > 1 {
                    let line = String(line)
                    guard line.count >= 18 else { errors.append("Short xref entry: \(line)"); continue }
                    let typeIndex = line.index(line.startIndex, offsetBy: 17)
                    if line[typeIndex] != "n" { continue }
                    let offsetText = String(line.prefix(10))
                    guard let offset = Int(offsetText), offset < pdf.count else {
                        errors.append("Bad xref offset: \(offsetText)"); continue
                    }
                    let objectNumber = index - 1
                    let slice = latin1(pdf[offset...])
                    if !slice.hasPrefix("\(objectNumber) 0 obj") {
                        errors.append("xref offset \(offset) does not point at object \(objectNumber).")
                    }
                }
            }
        }

        return errors
    }
}

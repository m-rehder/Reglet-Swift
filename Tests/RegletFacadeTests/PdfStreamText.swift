import Foundation
@testable import RegletPdf

/// The FlateDecode streams of a PDF, inflated and joined (as .NET's `PdfStreams.Decompress`).
func inflatedStreams(_ pdf: [UInt8]) -> String {
    var result = ""
    let filter = Array("/Filter /FlateDecode".utf8), start = Array("stream\n".utf8), end = Array("\nendstream".utf8)
    func find(_ needle: [UInt8], _ from: Int) -> Int? {
        guard from < pdf.count else { return nil }
        var index = from
        while index + needle.count <= pdf.count {
            if pdf[index] == needle[0] && Array(pdf[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }
    var index = 0
    while let at = find(filter, index), let open = find(start, at), let close = find(end, open + start.count) {
        if let decoded = try? PdfStreamCompressor.decompress(Array(pdf[(open + start.count)..<close])) {
            result += String(decoding: decoded, as: UTF8.self)
        }
        index = close
    }
    return result
}

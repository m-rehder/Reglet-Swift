import Foundation

/// The PDF/A identity of a loaded file (XMP `pdfaid:part`) and its file identifier, for rewriting.
enum PdfAIdentity {
    static func part(_ file: PdfFile) throws -> Int? {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              case let .reference(number)? = catalog["Metadata"],
              case let .stream(stream) = try file.getObject(number) else { return nil }
        let text = String(decoding: stream.raw, as: UTF8.self)
        guard let expression = try? NSRegularExpression(pattern: "pdfaid:part(?:>|=[\"'])\\s*(\\d)"),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    static func conformance(_ file: PdfFile) throws -> PdfAConformance {
        switch try part(file) {
        case 2: return .pdfA2b
        case 3: return .pdfA3b
        default: return .none
        }
    }

    static func fileId(_ file: PdfFile) -> (original: [UInt8]?, changing: [UInt8]?) {
        if case let .array(items)? = file.trailer["ID"], items.count == 2,
           case let .string(original) = items[0], case let .string(changing) = items[1] {
            return (original, changing)
        }
        return (nil, nil)
    }
}

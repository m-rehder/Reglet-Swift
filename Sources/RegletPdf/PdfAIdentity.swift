import Foundation

/// The PDF/A identity of a loaded file (XMP `pdfaid:part`) and its file identifier, for rewriting.
enum PdfAIdentity {
    static func part(_ file: PdfFile) throws -> Int? {
        guard let text = try xmp(file) else { return nil }
        guard let expression = try? NSRegularExpression(pattern: "pdfaid:part(?:>|=[\"'])\\s*(\\d)"),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    /// Whether the file claims PDF/UA-1, so a metadata edit keeps the claim.
    static func claimsPdfUA(_ file: PdfFile) throws -> Bool {
        guard let text = try xmp(file) else { return false }
        return text.range(of: "pdfuaid:part(?:>|=[\"'])\\s*1\\b", options: .regularExpression) != nil
    }

    /// A decoded XMP package without its PDF/UA claim.
    /// shortcut: only the element and attribute forms of the regex (no spaces around '=', no other prefix).
    static func withoutPdfUA(_ xmp: [UInt8]) -> [UInt8] {
        let text = String(decoding: xmp, as: UTF8.self)
        return Array(text.replacingOccurrences(
            of: "<pdfuaid:part>\\s*1\\s*</pdfuaid:part>\\s*|\\s+pdfuaid:part=[\"']\\s*1\\s*[\"']",
            with: "", options: .regularExpression).utf8)
    }

    private static func xmp(_ file: PdfFile) throws -> String? {
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              case let .reference(number)? = catalog["Metadata"],
              case let .stream(stream) = try file.getObject(number) else { return nil }
        return String(decoding: try file.decodeStream(stream), as: UTF8.self)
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

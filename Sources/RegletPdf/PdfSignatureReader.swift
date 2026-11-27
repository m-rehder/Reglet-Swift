import Foundation
import RegletCore
@_exported import struct RegletCrypto.X509Certificate
import RegletCrypto

/// The result of reading one signature or document timestamp of a PDF.
public struct PdfSignatureInfo: Sendable {
    /// The name of the signature field.
    public var fieldName: String?
    /// The sub-filter, for example `adbe.pkcs7.detached`, `ETSI.CAdES.detached` or `ETSI.RFC3161`.
    public var subFilter: String?
    /// Whether this entry is a document timestamp and not a signature of a person.
    public var isDocumentTimestamp = false
    /// The certificate of the signer (of the time-stamp authority for a document timestamp).
    public var certificate: X509Certificate?
    /// The subject of the certificate, for display.
    public var subject: String? { certificate?.subject }
    /// The name the signer stated (not verified).
    public var signerName: String?
    /// The reason stated in the signature (not verified).
    public var reason: String?
    /// The location stated in the signature (not verified).
    public var location: String?
    /// The signing time: the verified time of a document timestamp, otherwise the time the signer
    /// claims (the signed attribute or `/M`); the claim proves nothing without `timestampTime`.
    public var signingTime: Date?
    /// The time of a verified time-stamp token over the signature (B-T); nil without one.
    public var timestampTime: Date?
    /// Whether the signature covers the file up to its end. False means later revisions follow.
    public var coversWholeFile = false
    /// Whether the signature, its digest and a time-stamp token are valid.
    public var isValid = false
    /// Whether the certificate chains to a trusted root of the read options; nil when no roots were given.
    public var isTrusted: Bool?
    /// The problems of the chain check (expired, untrusted root, …).
    public var chainProblems: [String] = []
    /// What is wrong with the signature; empty when it is valid.
    public var problems: [String] = []
}

/// The settings for reading the signatures of a PDF.
public struct PdfSignatureReadOptions: Sendable {
    public static let `default` = PdfSignatureReadOptions()

    /// The password of an encrypted PDF.
    public var password: String?
    /// The trusted root certificates. Without them only the cryptographic signature is checked and a
    /// certificate is not judged trusted; with them the chain is built against exactly these roots.
    /// Revocation is never checked (the library does not use the network).
    public var trustedRoots: [X509Certificate] = []

    public init(password: String? = nil, trustedRoots: [X509Certificate] = []) {
        self.password = password
        self.trustedRoots = trustedRoots
    }
}

/// Reads and verifies the digital signatures and document timestamps of a PDF (ISO 32000, 12.8):
/// the byte range, the CMS signature over its digest, an embedded time-stamp token and, with
/// trusted roots, the certificate chain. The reader checks what the file proves; trust, revocation
/// and the validation material stay with the caller, as for the DOCX and ODT signatures.
public enum PdfSignatureReader {
    private static let maxFields = 10_000

    /// Reads the signatures of a PDF. A file without a signature yields an empty list; a signature
    /// that does not verify is returned with `isValid` false and the reasons in `problems`.
    /// - Throws: `RegletError.validation` if the file is not a readable PDF.
    public static func read(_ pdf: [UInt8], options: PdfSignatureReadOptions = .default) throws -> [PdfSignatureInfo] {
        return try ReaderGuard.run("PDF") {
            let file = try PdfFile.load(pdf, password: options.password)
            var result: [PdfSignatureInfo] = []
            let catalog = try file.dictionary(file.trailer["Root"])
            let acroForm = try file.dictionary(catalog?["AcroForm"])
            guard let fields = try file.array(acroForm?["Fields"]) else { return result }

            var visited = Set<ObjectIdentifier>()
            var queue = fields.map { ($0, "") }
            var head = 0
            while head < queue.count, visited.count < maxFields {
                let (item, parentName) = queue[head]
                head += 1
                guard let field = try file.dictionary(item), visited.insert(ObjectIdentifier(field)).inserted else { continue }
                var name = parentName
                if case let .string(bytes) = try file.resolve(field["T"]) {
                    name = (parentName.isEmpty ? "" : parentName + ".") + PdfTextString.decode(bytes)
                }
                if let kids = try file.array(field["Kids"]) { queue += kids.map { ($0, name) } }
                if let value = try file.dictionary(field["V"]), value["ByteRange"] != nil {
                    result.append(try verify(file, pdf, value, name, options))
                }
            }
            return result
        }
    }

    private static func verify(
        _ file: PdfFile, _ data: [UInt8], _ signature: PdfDictionary, _ fieldName: String, _ options: PdfSignatureReadOptions
    ) throws -> PdfSignatureInfo {
        let subFilter = try file.name(signature["SubFilter"])
        let isTimestamp = try file.name(signature["Type"]) == "DocTimeStamp" || subFilter == "ETSI.RFC3161"
        var info = PdfSignatureInfo()
        info.fieldName = fieldName
        info.subFilter = subFilter
        info.isDocumentTimestamp = isTimestamp
        info.signerName = try text(file, signature, "Name")
        info.reason = try text(file, signature, "Reason")
        info.location = try text(file, signature, "Location")

        var problems: [String] = []
        guard let range = try readByteRange(file, data, signature, &problems) else {
            info.problems = problems
            return info
        }
        info.coversWholeFile = range.coversWholeFile
        let covered = range.covered

        var certificate: X509Certificate?
        var extra: [X509Certificate] = []
        var signingTime = parseDate(try text(file, signature, "M"))
        var timestampTime: Date?
        var stamp: (time: Date?, authority: X509Certificate?, certificates: [X509Certificate])?
        var stampSound = false

        if isTimestamp {
            let stamp = CmsVerifier.verifyTimestamp(range.contents, stamped: covered, problems: &problems)
            timestampTime = stamp.time
            certificate = stamp.authority
            extra = stamp.certificates
            signingTime = timestampTime ?? signingTime
        } else {
            let cms = CmsVerifier.verify(range.contents) { $0.hash(covered) }
            problems += cms.problems
            certificate = cms.signer
            extra = cms.certificates
            signingTime = cms.signingTime ?? signingTime
            if let token = cms.timestampToken {
                let before = problems.count
                stamp = CmsVerifier.verifyTimestamp(token, stamped: cms.signatureValue, problems: &problems)
                timestampTime = stamp?.time
                stampSound = problems.count == before
            }
        }

        if let certificate, !options.trustedRoots.isEmpty {
            // The chain is judged at the verified time-stamp time, or now: a signing time that the
            // signer claims by itself must not decide whether its certificate was valid. A time-stamp
            // counts only when it is sound and its authority chains to a trusted root too (like .NET 9b0448f).
            var chainTime = timestampTime
            var authorityIssues: [String] = []
            if !isTimestamp, let time = timestampTime {
                if stampSound, let authority = stamp?.authority {
                    authorityIssues = CertificateChain.problems(
                        for: authority, embedded: stamp?.certificates ?? [], roots: options.trustedRoots, at: time)
                } else {
                    authorityIssues = ["the time-stamp is not sound."]
                }
                if !authorityIssues.isEmpty {
                    chainTime = nil
                    authorityIssues = ["The time-stamp authority is not trusted; the chain is judged at the current time."]
                        + authorityIssues.map { "Time-stamp authority: " + $0 }
                }
            }
            let issues = CertificateChain.problems(
                for: certificate, embedded: extra, roots: options.trustedRoots, at: chainTime ?? Date())
            info.isTrusted = issues.isEmpty
            info.chainProblems = authorityIssues + issues
        }
        info.certificate = certificate
        info.signingTime = signingTime
        info.timestampTime = timestampTime
        info.isValid = problems.isEmpty
        info.problems = problems
        return info
    }

    /// Checks the byte range (`[0 a b c]`: the file without the contents string) and returns the
    /// covered bytes and the decoded contents; nil with a problem for a bad range.
    private static func readByteRange(
        _ file: PdfFile, _ data: [UInt8], _ signature: PdfDictionary, _ problems: inout [String]
    ) throws -> (covered: [UInt8], contents: [UInt8], coversWholeFile: Bool)? {
        var numbers: [Int64] = []
        if let items = try file.array(signature["ByteRange"]) {
            for item in items {
                guard let number = try file.integer(item), number >= 0 else { numbers = []; break }
                numbers.append(number)
            }
        }
        guard numbers.count == 4 else {
            problems.append("PDF signature: the byte range is missing or malformed.")
            return nil
        }
        let (start, firstLength, secondStart, secondLength) = (numbers[0], numbers[1], numbers[2], numbers[3])
        let size = Int64(data.count)
        guard start == 0, firstLength <= secondStart, secondStart <= size, secondLength <= size - secondStart else {
            problems.append("PDF signature: the byte range does not fit the file.")
            return nil
        }
        // The gap is the contents string <hex…>; the signature must not hide behind another gap.
        let gap = Array(data[Int(firstLength)..<Int(secondStart)])
        guard gap.count >= 2, gap.first == UInt8(ascii: "<"), gap.last == UInt8(ascii: ">") else {
            problems.append("PDF signature: the byte range leaves out more than the signature contents.")
            return nil
        }
        var contents: [UInt8] = []
        var high = -1
        for character in gap[1..<(gap.count - 1)] {
            let digit: Int
            switch character {
            case 48...57: digit = Int(character) - 48
            case 97...102: digit = Int(character) - 87
            case 65...70: digit = Int(character) - 55
            case 32, 10, 13, 9: continue
            default:
                problems.append("PDF signature: the contents are not a hexadecimal string.")
                return nil
            }
            if high < 0 { high = digit } else { contents.append(UInt8(high << 4 | digit)); high = -1 }
        }
        let whitespace: Set<UInt8> = [32, 10, 13, 9, 0]
        let coversWholeFile = data[Int(secondStart + secondLength)...].allSatisfy { whitespace.contains($0) }
        let covered = Array(data[0..<Int(firstLength)]) + Array(data[Int(secondStart)..<Int(secondStart + secondLength)])
        return (covered, contents, coversWholeFile)
    }

    private static func text(_ file: PdfFile, _ dictionary: PdfDictionary, _ key: String) throws -> String? {
        if case let .string(bytes) = try file.resolve(dictionary[key]) { return PdfTextString.decode(bytes) }
        return nil
    }

    /// Reads a PDF date (`D:YYYYMMDDHHmmSSOHH'mm'`, ISO 32000, 7.9.4).
    static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let value = Array(text.hasPrefix("D:") ? text.dropFirst(2) : Substring(text))
        guard value.count >= 4, value[0..<4].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        func part(_ index: Int, _ length: Int, _ fallback: Int) -> Int {
            guard value.count >= index + length, let number = Int(String(value[index..<index + length])) else { return fallback }
            return number
        }
        var offset = 0
        if value.count > 14, value[14] == "+" || value[14] == "-" {
            offset = part(15, 2, 0) * 3600 + part(18, 2, 0) * 60
            if value[14] == "-" { offset = -offset }
        }
        var components = DateComponents()
        components.year = part(0, 4, 1); components.month = part(4, 2, 1); components.day = part(6, 2, 1)
        components.hour = part(8, 2, 0); components.minute = part(10, 2, 0); components.second = part(12, 2, 0)
        guard (1...12).contains(components.month!), (1...31).contains(components.day!),
              components.hour! < 24, components.minute! < 60, components.second! < 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components).map { $0.addingTimeInterval(-Double(offset)) }
    }
}

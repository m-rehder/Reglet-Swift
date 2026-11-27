import Foundation
import RegletCore
import RegletCrypto

/// Writes the signature field and the signature dictionary of a PDF and signs the document (phase
/// BJ, BJ02). The signature value is a detached CMS SignedData over the file bytes without the
/// signature value itself (the `/ByteRange`). The placeholders (byte range and signature value) have
/// a fixed width, so the values can be written into the finished file without changing its length.
final class PdfSignatureWriter {
    private static let byteRangeDigits = 12

    private let file: PdfFileWriter
    private let options: PdfSignatureOptions
    let fieldObject: Int
    private let signatureObject: Int
    private let dssObject: Int
    private let certificateObject: Int
    private var byteRangeStart = 0
    private var contentsStart = 0
    private var contentsEnd = 0

    init(_ file: PdfFileWriter, _ options: PdfSignatureOptions) throws {
        try options.validate()
        self.file = file
        self.options = options
        fieldObject = file.reserveObject()
        signatureObject = file.reserveObject()
        dssObject = file.reserveObject()
        certificateObject = file.reserveObject()
    }

    /// The document security store (the catalog refers to it in the PAdES baseline); nil otherwise.
    var dssObjectNumber: Int? { options.pades ? dssObject : nil }

    /// Writes the field and the signature dictionary with the placeholders. They belong to the
    /// cross-reference table, so this happens before it.
    func writeObjects(pageObject: Int?) {
        file.writeObject(fieldObject) { tokens in
            tokens.writeDictionary { field in
                field.writeName("Type"); field.writeName("Annot")
                field.writeName("Subtype"); field.writeName("Widget")
                field.writeName("FT"); field.writeName("Sig")
                field.writeName("T"); tokens.writeLiteralString("Signature1")
                field.writeName("V"); field.writeReference(signatureObject)
                field.writeName("Rect")
                field.writeArray { rect in for _ in 0..<4 { rect.writeInteger(0) } }
                field.writeName("F"); field.writeInteger(4)
                if let pageObject { field.writeName("P"); field.writeReference(pageObject) }
            }
        }

        let zeros = String(repeating: "0", count: Self.byteRangeDigits)
        file.writeObject(signatureObject) { tokens in
            tokens.writeDictionary { signature in
                signature.writeName("Type"); signature.writeName("Sig")
                signature.writeName("Filter"); signature.writeName("Adobe.PPKLite")
                signature.writeName("SubFilter")
                tokens.writeName(options.pades ? "ETSI.CAdES.detached" : "adbe.pkcs7.detached")
                signature.writeName("ByteRange")
                byteRangeStart = file.position
                tokens.writeRaw("[0 \(zeros) \(zeros) \(zeros)]")

                signature.writeName("Contents")
                // The gap of the byte range is the whole hex string including "<" and ">" (ISO 32000-2, 12.8.1).
                contentsStart = file.position
                tokens.writeRaw("<" + String(repeating: "0", count: options.reservedSize * 2) + ">")
                contentsEnd = file.position

                if let name = options.name, !name.isEmpty { signature.writeName("Name"); tokens.writeLiteralString(name) }
                if let reason = options.reason, !reason.isEmpty { signature.writeName("Reason"); tokens.writeLiteralString(reason) }
                if let location = options.location, !location.isEmpty {
                    signature.writeName("Location"); tokens.writeLiteralString(location)
                }
                signature.writeName("M"); tokens.writeLiteralString(Self.pdfDate(Date()))

                // The build properties name the creating software; Acrobat otherwise shows "not available".
                signature.writeName("Prop_Build")
                signature.writeDictionary { build in
                    build.writeName("App")
                    build.writeDictionary { app in app.writeName("Name"); app.writeName("Reglet") }
                }
            }
        }

        if options.pades {
            // The document security store (ETSI EN 319 142-1, 5.4): the signer and the chain as DER streams.
            file.writeStreamObject(certificateObject, options.certificate.der)
            let chain = options.additionalCertificates.map { certificate -> Int in
                let number = file.reserveObject()
                file.writeStreamObject(number, certificate.der)
                return number
            }
            file.writeObject(dssObject) { tokens in
                tokens.writeDictionary { dss in
                    dss.writeName("Type"); dss.writeName("DSS")
                    dss.writeName("Certs")
                    dss.writeArray { certs in
                        certs.writeReference(certificateObject)
                        for number in chain { certs.writeReference(number) }
                    }
                }
            }
        }
    }

    /// Signs the finished file and writes the byte range and the signature value into it.
    func sign() throws {
        let length = file.position
        // The byte range is final before the digest is calculated: it belongs to the signed data.
        func digits(_ value: Int) -> String { String(format: "%0\(Self.byteRangeDigits)d", value) }
        let range = "[0 \(digits(contentsStart)) \(digits(contentsEnd)) \(digits(length - contentsEnd))]"
        file.tokens.bytes.replaceSubrange(byteRangeStart..<(byteRangeStart + range.utf8.count), with: Array(range.utf8))

        let data = file.tokens.bytes
        let signed = Array(data[0..<contentsStart]) + Array(data[contentsEnd..<length])
        let signature = try CmsSigner.signDetached(
            content: signed, certificate: options.certificate, key: options.privateKey, signingTime: Date(),
            pades: options.pades, additionalCertificates: options.additionalCertificates,
            timestamp: try options.timestamp.map { try $0.authority() })
        guard signature.count <= options.reservedSize else {
            throw RegletError.write(
                "The signature needs \(signature.count) bytes, but only \(options.reservedSize) are reserved.")
        }
        let hex = Array(signature.map { String(format: "%02X", $0) }.joined().utf8)
        let padded = hex + [UInt8](repeating: UInt8(ascii: "0"), count: options.reservedSize * 2 - hex.count)
        file.tokens.bytes.replaceSubrange((contentsStart + 1)..<(contentsStart + 1 + padded.count), with: padded)
        signatureContents = signature

        // OF-E03 (B-LT): the validation material goes into an incremental update, so the signed
        // revision stays untouched and the signature keeps its value.
        if let validation = options.longTermValidation, !validation.isEmpty {
            let signedFile = file.tokens.bytes
            file.tokens.bytes = try PdfLongTermValidation.append(
                PdfFile.load(signedFile), signedFile, dssObject: options.pades ? dssObject : nil,
                signatureContents: signature, validation: validation)
        }
    }

    /// The CMS value written by `sign()` (the key of the validation entry of a long-term signature).
    private(set) var signatureContents: [UInt8] = []

    /// The PDF date format (ISO 32000-1, 7.9.4).
    static func pdfDate(_ value: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "D:" + formatter.string(from: value) + "Z"
    }
}

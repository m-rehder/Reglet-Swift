import Foundation
import RegletCore
import RegletCrypto

/// Appends the validation material of a long-term signature (OF-E03, PAdES B-LT) as an incremental
/// update: certificates, OCSP responses and CRLs go into the document security store, with an entry
/// for this signature (ETSI EN 319 142-1, 5.4). The signed revision stays untouched.
enum PdfLongTermValidation {
    static func append(
        _ file: PdfFile, _ data: [UInt8], dssObject: Int?, signatureContents: [UInt8], validation: PdfValidationData
    ) throws -> [UInt8] {
        guard !validation.isEmpty else { return data }
        let update = try PdfIncrementalUpdate(file, data)
        func stream(_ content: [UInt8]) -> Int {
            let number = update.reserve()
            update.writeStreamObject(number, content)
            return number
        }
        let certificates = validation.certificates.map { stream($0.der) }
        let ocsp = validation.ocspResponses.map(stream)
        let crls = validation.crls.map(stream)

        // The key of the VRI entry: the SHA-1 of the signature contents in upper-case hex.
        let key = SHA1.hash(signatureContents).map { String(format: "%02X", $0) }.joined()

        func references(_ tokens: PdfTokenWriter, _ name: String, _ numbers: [Int]) {
            guard !numbers.isEmpty else { return }
            tokens.writeName(name)
            tokens.writeArray { array in for number in numbers { array.writeReference(number) } }
        }
        let store = dssObject ?? update.reserve()
        update.writeObject(store) { tokens in
            tokens.writeDictionary { dss in
                dss.writeName("Type"); dss.writeName("DSS")
                references(dss, "Certs", certificates)
                references(dss, "OCSPs", ocsp)
                references(dss, "CRLs", crls)
                dss.writeName("VRI")
                dss.writeDictionary { vri in
                    vri.writeName(key)
                    vri.writeDictionary { entry in
                        references(entry, "Cert", certificates)
                        references(entry, "OCSP", ocsp)
                        references(entry, "CRL", crls)
                    }
                }
            }
        }

        // The catalog of the first revision has to name the store when it is new.
        if dssObject == nil, case let .reference(catalogNumber)? = file.trailer["Root"],
           let catalog = try file.dictionary(file.trailer["Root"]) {
            update.writeObject(catalogNumber) { tokens in
                tokens.writeDictionary { rewritten in
                    for name in catalog.entries.keys.sorted() where name != "DSS" {
                        rewritten.writeName(name)
                        PdfValueWriter.write(rewritten, catalog.entries[name]!)
                    }
                    rewritten.writeName("DSS"); rewritten.writeReference(store)
                }
            }
        }
        return try update.complete()
    }
}

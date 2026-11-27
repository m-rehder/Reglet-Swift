import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RegletCore
@_exported import struct RegletCrypto.RsaPrivateKey
import RegletCrypto

/// An RFC 3161 time-stamp authority (OF-E03). Its token over the signature value is embedded in the
/// signature (PAdES baseline B-T); a document timestamp is the token over a whole revision.
public struct PdfTimestampOptions {
    /// Sends the DER `TimeStampReq` (RFC 3161) and returns the DER `TimeStampResp`; plug in any TSA client.
    public var responder: (([UInt8]) throws -> [UInt8])?
    /// The URL of a TSA (RFC 3161 over HTTP). Ignored when `responder` is set.
    public var url: String?
    /// The policy OID the request asks for (optional).
    public var policy: String?

    public init(responder: (([UInt8]) throws -> [UInt8])? = nil, url: String? = nil, policy: String? = nil) {
        self.responder = responder
        self.url = url
        self.policy = policy
    }

    var isConfigured: Bool { responder != nil || (url?.isEmpty == false) }

    /// The authority the signer asks.
    func authority() throws -> TimestampAuthority {
        if let responder { return TimestampAuthority(policy: policy, request: responder) }
        guard let url, let target = URL(string: url) else {
            throw RegletError.invalidArgument("The timestamp has neither a responder nor a valid URL.")
        }
        return TimestampAuthority(policy: policy) { request in try PdfTimestampTransport.post(request, to: target) }
    }
}

/// The digital signature of a PDF (phase BJ, BJ02): a signature field on the first page and a CMS
/// signature (RSA, SHA-256) over the file without the signature value.
public struct PdfSignatureOptions {
    private static let maxReservedSize = 1024 * 1024

    /// The certificate of the signer.
    public var certificate: X509Certificate
    /// The RSA private key of the certificate.
    public var privateKey: RsaPrivateKey
    /// The name, reason and location the signature states (not verified by readers).
    public var name: String?
    public var reason: String?
    public var location: String?
    /// The space reserved for the signature value in bytes (default 8192). It grows with the chain and
    /// a time-stamp token; a signature that does not fit is an error.
    public var reservedSize = 8192
    /// Further certificates of the chain that are embedded.
    public var additionalCertificates: [X509Certificate] = []
    /// The PAdES baseline (`ETSI.CAdES.detached`, document security store).
    public var pades = false
    /// A time-stamp authority for the token over the signature value (B-T).
    public var timestamp: PdfTimestampOptions?
    /// Validation material for a long-term signature (B-LT); requires `pades`.
    public var longTermValidation: PdfValidationData?

    /// - Throws: `RegletError.invalidArgument` if the key does not belong to the certificate.
    public init(certificate: X509Certificate, privateKey: RsaPrivateKey) throws {
        guard privateKey.matches(certificate) else {
            throw RegletError.invalidArgument("The private key does not belong to the signature certificate.")
        }
        self.certificate = certificate
        self.privateKey = privateKey
    }

    func validate() throws {
        guard (1...Self.maxReservedSize).contains(reservedSize) else {
            throw RegletError.invalidArgument("The reserved size of the signature must be between 1 and \(Self.maxReservedSize).")
        }
        if longTermValidation != nil && !pades {
            throw RegletError.invalidArgument(
                "The validation material of a long-term signature requires the PAdES baseline (pades = true).")
        }
    }
}

/// Validation material for a long-term signature (OF-E03, B-LT): certificates and revocation
/// information the writer puts into the document security store. The library does not fetch them.
public struct PdfValidationData {
    public var certificates: [X509Certificate]
    /// DER `OCSPResponse` values.
    public var ocspResponses: [[UInt8]]
    /// DER `CertificateList` values.
    public var crls: [[UInt8]]

    public init(certificates: [X509Certificate] = [], ocspResponses: [[UInt8]] = [], crls: [[UInt8]] = []) {
        self.certificates = certificates
        self.ocspResponses = ocspResponses
        self.crls = crls
    }

    var isEmpty: Bool { certificates.isEmpty && ocspResponses.isEmpty && crls.isEmpty }
}

/// RFC 3161 over HTTP: POST with the content type `application/timestamp-query`.
enum PdfTimestampTransport {
    static func post(_ request: [UInt8], to url: URL) throws -> [UInt8] {
        var message = URLRequest(url: url, timeoutInterval: 30)
        message.httpMethod = "POST"
        message.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        message.httpBody = Data(request)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<[UInt8], Error> = .failure(RegletError.write("No answer."))
        let task = URLSession.shared.dataTask(with: message) { data, response, error in
            if let error { result = .failure(error) }
            else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                result = .failure(RegletError.write("HTTP status \(http.statusCode)."))
            } else { result = .success([UInt8](data ?? Data())) }
            done.signal()
        }
        task.resume()
        done.wait()
        do { return try result.get() } catch {
            throw RegletError.write("The time-stamp authority at '\(url.absoluteString)' did not answer: \(error)")
        }
    }
}

import Foundation

/// Builds and checks a certificate chain against trusted roots (RFC 5280, the part a PDF signature
/// needs): names and key identifiers, signatures, validity at a time, basic constraints and key usage.
/// Revocation is not checked; the library never calls the network.
package enum CertificateChain {
    /// - Returns: the problems; empty when the chain is complete and trusted.
    package static func problems(
        for certificate: X509Certificate, embedded: [X509Certificate], roots: [X509Certificate], at time: Date
    ) -> [String] {
        var problems: [String] = []
        var chain = [certificate]
        var trusted = roots.contains(certificate)
        while !trusted, chain.count < 12 {
            let current = chain[chain.count - 1]
            let candidates = (roots + embedded).filter { candidate in
                candidate.subjectRaw == current.issuerRaw && !chain.contains(candidate)
                    && (current.authorityKeyIdentifier == nil || candidate.subjectKeyIdentifier == nil
                        || current.authorityKeyIdentifier == candidate.subjectKeyIdentifier)
            }
            let issuer = candidates.first { signs(current, by: $0) }
            if issuer == nil, let bad = candidates.first {
                problems.append("NotSignatureValid: the signature of '\(current.subject)' is not valid for its issuer '\(bad.subject)'.")
                return problems
            }
            guard let issuer else {
                if current.issuerRaw == current.subjectRaw, signs(current, by: current) {
                    problems.append("UntrustedRoot: the root '\(current.subject)' is not a trusted root.")
                } else {
                    problems.append("PartialChain: the issuer of '\(current.subject)' was not found.")
                }
                break
            }
            chain.append(issuer)
            trusted = roots.contains(issuer)
        }
        if !trusted && problems.isEmpty { problems.append("PartialChain: the chain is too long or does not end in a trusted root.") }

        for (index, member) in chain.enumerated() {
            if time < member.notBefore || time > member.notAfter {
                problems.append("NotTimeValid: the certificate '\(member.subject)' is not valid at the checked time.")
            }
            if index > 0 {
                if !member.isCertificateAuthority || !member.mayIssueCertificates {
                    problems.append("InvalidBasicConstraints: '\(member.subject)' may not issue certificates.")
                } else if let limit = member.pathLengthConstraint, index - 1 > limit {
                    problems.append("InvalidBasicConstraints: the path length of '\(member.subject)' is exceeded.")
                }
            }
        }
        return problems
    }

    private static func signs(_ certificate: X509Certificate, by issuer: X509Certificate) -> Bool {
        return (try? SignatureAlgorithms.verify(
            algorithmOid: certificate.signatureAlgorithmOid, parameters: certificate.signatureAlgorithmParameters,
            fallbackHash: .sha256, data: certificate.tbsRaw, signature: certificate.signatureValue,
            certificate: issuer)) ?? false
    }
}

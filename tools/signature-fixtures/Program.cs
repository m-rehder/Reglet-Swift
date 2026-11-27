// Writes the signed PDFs and certificates that the Swift signature tests read (see
// build/make-signature-fixtures.sh). The .NET library signs; the Swift reader verifies.
using System.Formats.Asn1;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Security.Cryptography.Pkcs;
using System.Text;
using Reglet;

var output = args[0];
Directory.CreateDirectory(output);

X509Certificate2 Make(string name, AsymmetricAlgorithm key, HashAlgorithmName hash, bool ca, DateTimeOffset from, DateTimeOffset to, X509Certificate2? issuer = null)
{
    var subject = new X500DistinguishedName("CN=" + name);
    CertificateRequest request = key switch
    {
        RSA rsa => new CertificateRequest(subject, rsa, hash, RSASignaturePadding.Pkcs1),
        ECDsa ec => new CertificateRequest(subject, ec, hash),
        _ => throw new NotSupportedException(),
    };
    request.CertificateExtensions.Add(new X509BasicConstraintsExtension(ca, false, 0, true));
    request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));
    var created = issuer is null
        ? request.CreateSelfSigned(from, to)
        : request.Create(issuer, from, to, RandomNumberGenerator.GetBytes(8));
    var withKey = issuer is null ? created : key switch
    {
        RSA rsa => created.CopyWithPrivateKey(rsa),
        ECDsa ec => created.CopyWithPrivateKey(ec),
        _ => throw new NotSupportedException(),
    };
    return X509CertificateLoader.LoadPkcs12(withKey.Export(X509ContentType.Pfx, "x"), "x", X509KeyStorageFlags.Exportable);
}

void Save(string name, X509Certificate2 certificate) => File.WriteAllBytes(Path.Combine(output, name + ".cer"), certificate.RawData);

byte[] Sign(X509Certificate2 certificate, bool pades = false, PdfTimestampOptions? timestamp = null, IReadOnlyList<X509Certificate2>? extra = null)
{
    var options = new PdfWriteOptions
    {
        Signature = new PdfSignatureOptions(certificate)
        {
            Name = "Tester",
            Reason = "Automated test",
            Pades = pades,
            Timestamp = timestamp,
            AdditionalCertificates = extra ?? [],
        },
    };
    var document = new PortableDocument(
        new DocumentMetadata { Title = "Signed" },
        new Section(new Paragraph(new TextRun("The content of the signed document."))));
    using var buffer = new MemoryStream();
    new PdfDocumentWriter().WriteAsync(document, buffer, options).GetAwaiter().GetResult();
    return buffer.ToArray();
}

PdfTimestampOptions Authority(X509Certificate2 certificate, byte[]? imprintOverride = null, DateTimeOffset? time = null) => new()
{
    Responder = request =>
    {
        var imprint = new AsnReader(request, AsnEncodingRules.DER).ReadSequence();
        imprint.ReadInteger();
        var messageImprint = imprint.ReadEncodedValue().ToArray();
        var info = new AsnWriter(AsnEncodingRules.DER);
        using (info.PushSequence())
        {
            info.WriteInteger(1);
            info.WriteObjectIdentifier("1.2.3.4.1");
            if (imprintOverride is null)
            {
                info.WriteEncodedValue(messageImprint);
            }
            else
            {
                using (info.PushSequence())
                {
                    using (info.PushSequence()) { info.WriteObjectIdentifier("2.16.840.1.101.3.4.2.1"); info.WriteNull(); }
                    info.WriteOctetString(imprintOverride);
                }
            }

            info.WriteInteger(42);
            info.WriteGeneralizedTime(time ?? DateTimeOffset.UtcNow, omitFractionalSeconds: true);
        }

        var tstInfo = info.Encode();
        var attributes = new AsnWriter(AsnEncodingRules.DER);
        using (attributes.PushSetOf())
        {
            using (attributes.PushSequence()) { attributes.WriteObjectIdentifier("1.2.840.113549.1.9.3"); using (attributes.PushSetOf()) attributes.WriteObjectIdentifier("1.2.840.113549.1.9.16.1.4"); }
            using (attributes.PushSequence()) { attributes.WriteObjectIdentifier("1.2.840.113549.1.9.4"); using (attributes.PushSetOf()) attributes.WriteOctetString(SHA256.HashData(tstInfo)); }
        }

        var attributeBytes = attributes.Encode();
        using var rsa = certificate.GetRSAPrivateKey()!;
        var signature = rsa.SignData(attributeBytes, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var attributesImplicit = (byte[])attributeBytes.Clone();
        attributesImplicit[0] = 0xA0;

        var signerInfo = new AsnWriter(AsnEncodingRules.DER);
        using (signerInfo.PushSequence())
        {
            signerInfo.WriteInteger(1);
            using (signerInfo.PushSequence()) { signerInfo.WriteEncodedValue(certificate.IssuerName.RawData); signerInfo.WriteIntegerUnsigned(certificate.SerialNumberBytes.Span); }
            using (signerInfo.PushSequence()) { signerInfo.WriteObjectIdentifier("2.16.840.1.101.3.4.2.1"); signerInfo.WriteNull(); }
            signerInfo.WriteEncodedValue(attributesImplicit);
            using (signerInfo.PushSequence()) { signerInfo.WriteObjectIdentifier("1.2.840.113549.1.1.1"); signerInfo.WriteNull(); }
            signerInfo.WriteOctetString(signature);
        }

        var signedData = new AsnWriter(AsnEncodingRules.DER);
        using (signedData.PushSequence())
        {
            signedData.WriteObjectIdentifier("1.2.840.113549.1.7.2");
            using (signedData.PushSequence(new Asn1Tag(TagClass.ContextSpecific, 0)))
            using (signedData.PushSequence())
            {
                signedData.WriteInteger(3);
                using (signedData.PushSetOf()) using (signedData.PushSequence()) { signedData.WriteObjectIdentifier("2.16.840.1.101.3.4.2.1"); signedData.WriteNull(); }
                using (signedData.PushSequence())
                {
                    signedData.WriteObjectIdentifier("1.2.840.113549.1.9.16.1.4");
                    using (signedData.PushSequence(new Asn1Tag(TagClass.ContextSpecific, 0))) signedData.WriteOctetString(tstInfo);
                }

                using (signedData.PushSequence(new Asn1Tag(TagClass.ContextSpecific, 0))) signedData.WriteEncodedValue(certificate.RawData);
                using (signedData.PushSetOf()) signedData.WriteEncodedValue(signerInfo.Encode());
            }
        }

        var response = new AsnWriter(AsnEncodingRules.DER);
        using (response.PushSequence())
        {
            using (response.PushSequence()) response.WriteInteger(0);
            response.WriteEncodedValue(signedData.Encode());
        }

        return response.Encode();
    },
};

// The .NET writer signs with RSA only; ECDSA and PSS signatures are put into the same file by signing its
// byte range with SignedCms and replacing the contents string.
byte[] Resign(byte[] pdf, X509Certificate2 certificate, HashAlgorithmName digest, RSASignaturePadding? padding = null)
{
    var text = Encoding.Latin1.GetString(pdf);
    var range = System.Text.RegularExpressions.Regex.Match(text, @"/ByteRange \[\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*\]");
    var (a, b, c, d) = (int.Parse(range.Groups[1].Value), int.Parse(range.Groups[2].Value), int.Parse(range.Groups[3].Value), int.Parse(range.Groups[4].Value));
    var covered = pdf[a..(a + b)].Concat(pdf[c..(c + d)]).ToArray();
    var cms = new SignedCms(new ContentInfo(covered), detached: true);
    var signer = new CmsSigner(SubjectIdentifierType.IssuerAndSerialNumber, certificate)
    {
        DigestAlgorithm = new Oid(digest.Name switch { "SHA384" => "2.16.840.1.101.3.4.2.2", "SHA512" => "2.16.840.1.101.3.4.2.3", _ => "2.16.840.1.101.3.4.2.1" }),
        IncludeOption = X509IncludeOption.EndCertOnly,
    };
    signer.SignedAttributes.Add(new Pkcs9SigningTime());
    if (padding is not null) signer.SignaturePadding = padding;
    cms.ComputeSignature(signer);
    var hex = Convert.ToHexString(cms.Encode()).ToLowerInvariant();
    var gap = c - b - 2;
    if (hex.Length > gap) throw new InvalidOperationException("The signature does not fit the reserved space.");
    var result = (byte[])pdf.Clone();
    Encoding.ASCII.GetBytes(hex.PadRight(gap, '0')).CopyTo(result, b + 1);
    return result;
}

var now = DateTimeOffset.UtcNow;
void Write(string name, byte[] bytes) => File.WriteAllBytes(Path.Combine(output, name + ".pdf"), bytes);

// Key types and sizes.
using var rsa2048 = RSA.Create(2048);
var rsa = Make("Swift RSA", rsa2048, HashAlgorithmName.SHA256, true, now.AddDays(-1), now.AddYears(30));
Save("rsa", rsa); Write("rsa", Sign(rsa)); Write("rsa-pades", Sign(rsa, pades: true));

using var rsa3072 = RSA.Create(3072);
var rsaBig = Make("Swift RSA 3072 SHA384", rsa3072, HashAlgorithmName.SHA384, true, now.AddDays(-1), now.AddYears(30));
Save("rsa3072", rsaBig); Write("rsa3072", Resign(Sign(rsa), rsaBig, HashAlgorithmName.SHA384));
Write("rsa-pss", Resign(Sign(rsa), rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pss));

foreach (var (name, curve) in new[] { ("p256", ECCurve.NamedCurves.nistP256), ("p384", ECCurve.NamedCurves.nistP384), ("p521", ECCurve.NamedCurves.nistP521) })
{
    using var ec = ECDsa.Create(curve);
    var certificate = Make("Swift EC " + name, ec, HashAlgorithmName.SHA256, true, now.AddDays(-1), now.AddYears(30));
    Save(name, certificate);
    Write(name, Resign(Sign(rsa), certificate, name == "p384" ? HashAlgorithmName.SHA384 : name == "p521" ? HashAlgorithmName.SHA512 : HashAlgorithmName.SHA256));
}

// A chain: root -> intermediate -> leaf, signed with the leaf; the intermediate travels in the file.
using var rootKey = RSA.Create(2048);
using var intermediateKey = RSA.Create(2048);
using var leafKey = RSA.Create(2048);
var root = Make("Swift Chain Root", rootKey, HashAlgorithmName.SHA256, true, now.AddDays(-30), now.AddYears(30));
var intermediate = Make("Swift Chain Intermediate", intermediateKey, HashAlgorithmName.SHA256, true, now.AddDays(-20), now.AddYears(20), root);
var leaf = Make("Swift Chain Leaf", leafKey, HashAlgorithmName.SHA256, false, now.AddDays(-10), now.AddYears(10), intermediate);
Save("chain-root", root); Save("chain-leaf", leaf);
Write("chain", Sign(leaf, pades: true, extra: [intermediate]));

// A leaf whose validity has ended.
using var expiredKey = RSA.Create(2048);
var expired = Make("Swift Expired", expiredKey, HashAlgorithmName.SHA256, true, now.AddDays(-60), now.AddDays(-1));
Save("expired", expired); Write("expired", Sign(expired));

// B-T and document timestamp.
using var tsaKey = RSA.Create(2048);
var tsa = Make("Swift Test TSA", tsaKey, HashAlgorithmName.SHA256, true, now.AddDays(-1), now.AddYears(30));
Save("tsa", tsa);
Write("bt", Sign(rsa, pades: true, timestamp: Authority(tsa)));
Write("bt-wrong-imprint", Sign(rsa, pades: true, timestamp: Authority(tsa, SHA256.HashData([1, 2, 3]))));
// An expired signer and a self-made authority that claims a time when the certificate was still valid: only a
// trusted authority's time may move the date the chain is judged at.
using var lapsedKey = RSA.Create(2048);
using var rogueKey = RSA.Create(2048);
var lapsed = Make("Swift Lapsed", lapsedKey, HashAlgorithmName.SHA256, true, now.AddDays(-60), now.AddDays(-5));
var rogue = Make("Swift Rogue TSA", rogueKey, HashAlgorithmName.SHA256, true, now.AddDays(-90), now.AddYears(30));
Save("lapsed", lapsed); Save("rogue-tsa", rogue);
Write("bt-lapsed", Sign(lapsed, pades: true, timestamp: Authority(rogue, time: now.AddDays(-10))));
using var stamped = new MemoryStream();
PdfDocumentTimestamp.Add(new MemoryStream(Sign(rsa, pades: true)), stamped, Authority(tsa));
Write("doc-timestamp", stamped.ToArray());

// DOCX and ODT signed by the .NET library (the Swift readers verify them).
var package = new PortableDocument(new DocumentMetadata { Title = "Signed" }, new Section(new Paragraph(new TextRun("Signed content."))));
byte[] Docx(DocxSignatureOptions signature) { using var m = new MemoryStream(); new DocxDocumentWriter().WriteAsync(package, m, new DocxWriteOptions { Signature = signature }).GetAwaiter().GetResult(); return m.ToArray(); }
byte[] Odt(OdtSignatureOptions signature) { using var m = new MemoryStream(); new OdtDocumentWriter().WriteAsync(package, m, new OdtWriteOptions { Signature = signature }).GetAwaiter().GetResult(); return m.ToArray(); }
File.WriteAllBytes(Path.Combine(output, "signed.docx"), Docx(new DocxSignatureOptions(rsa)));
File.WriteAllBytes(Path.Combine(output, "signed-chain.docx"), Docx(new DocxSignatureOptions(leaf) { AdditionalCertificates = [intermediate] }));
File.WriteAllBytes(Path.Combine(output, "signed.odt"), Odt(new OdtSignatureOptions(rsa)));
{
    using var m = new MemoryStream();
    new DocxDocumentWriter().WriteAsync(package, m, new DocxWriteOptions { Encryption = new DocxEncryptionOptions("geheim") { SpinCount = 1000 } }).GetAwaiter().GetResult();
    File.WriteAllBytes(Path.Combine(output, "encrypted.docx"), m.ToArray());
}
{
    using var m = new MemoryStream();
    new OdtDocumentWriter().WriteAsync(package, m, new OdtWriteOptions { Encryption = new OdtEncryptionOptions("geheim") { IterationCount = 1000 } }).GetAwaiter().GetResult();
    File.WriteAllBytes(Path.Combine(output, "encrypted.odt"), m.ToArray());
}
Console.WriteLine("Fixtures written to " + output);

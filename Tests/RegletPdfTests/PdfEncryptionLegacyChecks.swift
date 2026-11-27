import Foundation
import XCTest
@testable import RegletPdf

/// Reads foreign encrypted PDFs of the legacy revisions (R2/R3 RC4, R4 AES-128).
/// The fixtures were produced with pypdf; the reader must decrypt their streams
/// and reject a wrong password. The write path (R6/AES-256) is covered by
/// PdfEncryptionChecks.
final class PdfEncryptionLegacyChecks: XCTestCase {
    private func read(_ base64: String, _ password: String?) throws -> String {
        let bytes = [UInt8](Data(base64Encoded: base64)!)
        return try MiniPdf(bytes, password: password).allText()
    }

    func testReadsRc4_40_R2() throws {
        XCTAssertEqual(try read(Self.rc4_40, "user"), "RC4-40Body")
        XCTAssertEqual(try read(Self.rc4_40, "owner"), "RC4-40Body")
        XCTAssertThrowsError(try read(Self.rc4_40, "wrong"))
    }

    func testReadsRc4_128_R3() throws {
        XCTAssertEqual(try read(Self.rc4_128, "user"), "RC4-128Body")
        XCTAssertEqual(try read(Self.rc4_128, "owner"), "RC4-128Body")
        XCTAssertThrowsError(try read(Self.rc4_128, "wrong"))
    }

    func testReadsAes128_R4() throws {
        XCTAssertEqual(try read(Self.aes128, "user"), "AES-128Body")
        XCTAssertEqual(try read(Self.aes128, "owner"), "AES-128Body")
        XCTAssertThrowsError(try read(Self.aes128, "wrong"))
    }

    private static let rc4_40 =
        "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPGNjYzc3NjhjODM+Ci9UaXRsZSA8ZWZkYjY1OWE4MDQxZGZmNTRk" +
        "YmRjMTYzNmY+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lkcyBbIDQgMCBSIF0KPj4KZW5k" +
        "b2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAgb2JqCjw8Ci9UeXBlIC9QYWdl" +
        "Ci9SZXNvdXJjZXMgPDwKPj4KL01lZGlhQm94IFsgMC4wIDAuMCAyMDAgMjAwIF0KL1BhcmVudCAyIDAgUgovQ29udGVudHMgNSAw" +
        "IFIKPj4KZW5kb2JqCjUgMCBvYmoKPDwKL0xlbmd0aCA0MQo+PgpzdHJlYW0KFWLxFI87VnME5XcpEZzwnm1B09R9rS8/rTta4HEF" +
        "PNAOU2i0frMbhSgKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9WIDEKL1IgMgovTGVuZ3RoIDQwCi9QIDQyOTQ5NjcyOTIK" +
        "L0ZpbHRlciAvU3RhbmRhcmQKL08gPDk0ZTgwOTQ0MTk2NjJhNzc0NDQyZmIwNzJlM2Q5ZjE5ZTlkMTMwZWMwOWE0ZDAwNjFlNzhm" +
        "ZTkyMGY3YWI2MmY+Ci9VIDw1YmVkOGU5OGVhN2ZjYjk2YTc5ZjExZDNjZjEwZmQxY2M4ZTVkNTc3NDY0NzM0ZWVhZDA2ZjBjNDc5" +
        "ZTlmYTdmPgo+PgplbmRvYmoKeHJlZgowIDcKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAw" +
        "OTUgMDAwMDAgbiAKMDAwMDAwMDE1NCAwMDAwMCBuIAowMDAwMDAwMjAzIDAwMDAwIG4gCjAwMDAwMDAzMTMgMDAwMDAgbiAKMDAw" +
        "MDAwMDQwNCAwMDAwMCBuIAp0cmFpbGVyCjw8Ci9TaXplIDcKL1Jvb3QgMyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDM0MzczMDM4" +
        "MzgzNDM2NjQzNTM2MzEzNDY0NjYzOTM5MzYzNDM5MzMzNjMyMzkzMzYzMzY2NjY1MzYzNzM2Mzc+IDwzNDM3MzAzODM4MzQzNjY0" +
        "MzUzNjMxMzQ2NDY2MzkzOTM2MzQzOTMzMzYzMjM5MzM2MzM2NjY2NTM2MzczNjM3PiBdCi9FbmNyeXB0IDYgMCBSCj4+CnN0YXJ0" +
        "eHJlZgo2MTgKJSVFT0YK"

    private static let rc4_128 =
        "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDFmYmMzNzM3OTI+Ci9UaXRsZSA8M2NhMDI0MjE5MWY1ZDgxNDQ2" +
        "OWU3ZGNjYjBiMT4KPj4KZW5kb2JqCjIgMCBvYmoKPDwKL1R5cGUgL1BhZ2VzCi9Db3VudCAxCi9LaWRzIFsgNCAwIFIgXQo+Pgpl" +
        "bmRvYmoKMyAwIG9iago8PAovVHlwZSAvQ2F0YWxvZwovUGFnZXMgMiAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1Bh" +
        "Z2UKL1Jlc291cmNlcyA8PAo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDIwMCAyMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA1" +
        "IDAgUgo+PgplbmRvYmoKNSAwIG9iago8PAovTGVuZ3RoIDQyCj4+CnN0cmVhbQqa+qDD13OPBXFAF6YuKh858L+0HFrcm/KkWuIO" +
        "3CTJJ4tfyzMrGIMcqUEKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9WIDIKL1IgMwovTGVuZ3RoIDEyOAovUCA0Mjk0OTY3" +
        "MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDwwYmEzODM1Zjg4ZjkwMzg4ZTc0ZTU0NTg0MTI1Y2UxNDJiZTBkZTI0YzZiMGQzNzc0" +
        "NmUwNzViODkxNzU2NjcxPgovVSA8YzQzZjRiNDA1YWM2YTYyMDVmNjAyZDQ3YWU1YjE0OTMyOGJmNGU1ZTRlNzU4YTQxNjQwMDRl" +
        "NTZmZmZhMDEwOD4KPj4KZW5kb2JqCnhyZWYKMCA3CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAw" +
        "MDAwMDk3IDAwMDAwIG4gCjAwMDAwMDAxNTYgMDAwMDAgbiAKMDAwMDAwMDIwNSAwMDAwMCBuIAowMDAwMDAwMzE1IDAwMDAwIG4g" +
        "CjAwMDAwMDA0MDcgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSA3Ci9Sb290IDMgMCBSCi9JbmZvIDEgMCBSCi9JRCBbIDwzNTM2" +
        "NjUzMTM0MzAzMzY0MzQzNDM0NjQzODM2NjIzODM4NjMzMjMxMzkzNTYxMzEzMTMyMzQzNDM1NjYzOTYxPiA8MzUzNjY1MzEzNDMw" +
        "MzM2NDM0MzQzNDY0MzgzNjYyMzgzODYzMzIzMTM5MzU2MTMxMzEzMjM0MzQzNTY2Mzk2MT4gXQovRW5jcnlwdCA2IDAgUgo+Pgpz" +
        "dGFydHhyZWYKNjIyCiUlRU9GCg=="

    private static let aes128 =
        "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPGM0ZWE2YzNhNmQ3MWYwY2ZkYzkwNzhmYjNiN2E5NjAyMWI2MTU4" +
        "Y2U1ZWQ1M2IzZDJhMTIwYWIxNGM4Zjg5MmQ+Ci9UaXRsZSA8MGQ0OTBiY2Y3NDVjNTA2OWQyMDg5MTNhYjY4ZmUxOGVlMDU3ODM1" +
        "NmFiYTkzNjA0NWUwMGI2NzQyNjk3OWM4ZD4KPj4KZW5kb2JqCjIgMCBvYmoKPDwKL1R5cGUgL1BhZ2VzCi9Db3VudCAxCi9LaWRz" +
        "IFsgNCAwIFIgXQo+PgplbmRvYmoKMyAwIG9iago8PAovVHlwZSAvQ2F0YWxvZwovUGFnZXMgMiAwIFIKPj4KZW5kb2JqCjQgMCBv" +
        "YmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDIwMCAyMDAgXQovUGFyZW50IDIg" +
        "MCBSCi9Db250ZW50cyA1IDAgUgo+PgplbmRvYmoKNSAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQrMO5AZSdb4WtHW5iO3" +
        "TqOT1KCIHnm2kfbAKxs1yEZ/FVZS6NTg6tProdlgxqxOx7FQ0dd+EXFPo/LSwXD9bMcPCmVuZHN0cmVhbQplbmRvYmoKNiAwIG9i" +
        "ago8PAovViA0Ci9SIDQKL0xlbmd0aCAxMjgKL1AgNDI5NDk2NzI5MgovRmlsdGVyIC9TdGFuZGFyZAovTyA8MGJhMzgzNWY4OGY5" +
        "MDM4OGU3NGU1NDU4NDEyNWNlMTQyYmUwZGUyNGM2YjBkMzc3NDZlMDc1Yjg5MTc1NjY3MT4KL1UgPDJmNWVlMGY0YjI4ODExZjUy" +
        "NmM3MjYyMzQ0YzU2NWY0MjhiZjRlNWU0ZTc1OGE0MTY0MDA0ZTU2ZmZmYTAxMDg+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVu" +
        "dCAvRG9jT3BlbgovQ0ZNIC9BRVNWMgovTGVuZ3RoIDE2Cj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKPj4KZW5kb2Jq" +
        "CnhyZWYKMCA3CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAwMTg3IDAwMDAwIG4gCjAwMDAw" +
        "MDAyNDYgMDAwMDAgbiAKMDAwMDAwMDI5NSAwMDAwMCBuIAowMDAwMDAwNDA1IDAwMDAwIG4gCjAwMDAwMDA1MTkgMDAwMDAgbiAK" +
        "dHJhaWxlcgo8PAovU2l6ZSA3Ci9Sb290IDMgMCBSCi9JbmZvIDEgMCBSCi9JRCBbIDwzNzMzMzUzOTM3NjU2MzM1MzM2MTMzNjYz" +
        "NDY0MzQzNDMzMzU2MjY0MzIzMjM1NjY2NDM4MzczMDMwMzc2NTYyPiA8MzczMzM1MzkzNzY1NjMzNTMzNjEzMzY2MzQ2NDM0MzQz" +
        "MzM1NjI2NDMyMzIzNTY2NjQzODM3MzAzMDM3NjU2Mj4gXQovRW5jcnlwdCA2IDAgUgo+PgpzdGFydHhyZWYKODI2CiUlRU9GCg=="

}

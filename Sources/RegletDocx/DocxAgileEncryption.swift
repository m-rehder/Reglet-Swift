import Foundation
import RegletCore
import RegletCrypto
import RegletXml

/// The ECMA-376 agile encryption of a DOCX (OF-E01): the package is wrapped in a compound file whose
/// `EncryptionInfo` stream holds the XML descriptor and whose `EncryptedPackage` stream holds the
/// AES-256-CBC encrypted package in 4 KB segments (MS-OFFCRYPTO 2.3.4.10–2.3.4.15, hard-wired to
/// AES-256/SHA-512 as Word writes it). Port of the .NET `DocxAgileEncryption`.
public struct DocxEncryptionOptions: Sendable {
    /// The password that opens the document.
    public let password: String
    /// The number of hash iterations of the key derivation (Word writes 100000).
    public var spinCount = 100_000

    /// - Throws: `RegletError.invalidArgument` if the password is empty.
    public init(password: String) throws {
        guard !password.isEmpty else { throw RegletError.invalidArgument("The password is empty.") }
        self.password = password
    }
}

enum DocxAgileEncryption {
    private static let segmentLength = 4096
    private static let saltSize = 16
    private static let blockSize = 16
    private static let keyBits = 256
    private static let hashSize = 64
    private static let encryptionNamespace = "http://schemas.microsoft.com/office/2006/encryption"
    private static let passwordNamespace = "http://schemas.microsoft.com/office/2006/keyEncryptor/password"

    private static let verifierHashInputBlockKey: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
    private static let verifierHashValueBlockKey: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
    private static let keyValueBlockKey: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]
    private static let dataIntegrityKeyBlockKey: [UInt8] = [0x5F, 0xB2, 0xAD, 0x01, 0x0C, 0xB9, 0xE1, 0xF6]
    private static let dataIntegrityValueBlockKey: [UInt8] = [0xA0, 0x67, 0x7F, 0x02, 0xB2, 0x2C, 0x84, 0x33]

    static func isEncrypted(_ data: [UInt8]) -> Bool { CompoundFile.isCompoundFile(data) }

    static func encrypt(_ package: [UInt8], _ options: DocxEncryptionOptions) throws -> [UInt8] {
        guard (0...10_000_000).contains(options.spinCount) else {
            throw RegletError.invalidArgument("The spin count must be between 0 and 10,000,000 (MS-OFFCRYPTO).")
        }
        let passwordSalt = Hmac.randomBytes(saltSize)
        let keySalt = Hmac.randomBytes(saltSize)
        let iterated = iteratePassword(utf16le(options.password), passwordSalt, options.spinCount)

        let verifierInput = Hmac.randomBytes(saltSize)
        let encryptedVerifierInput = try aes(true, verifierInput, deriveKey(iterated, verifierHashInputBlockKey), passwordSalt)
        let encryptedVerifierHash = try aes(true, SHA512.hash(verifierInput), deriveKey(iterated, verifierHashValueBlockKey), passwordSalt)

        let secretKey = normalize(Hmac.randomBytes(saltSize), keyBits / 8)
        let encryptedKeyValue = try aes(true, secretKey, deriveKey(iterated, keyValueBlockKey), passwordSalt)

        var payload = littleEndian(UInt64(package.count))
        var index = 0
        repeat {
            let offset = index * segmentLength
            let count = min(segmentLength, package.count - offset)
            let segment = Array(package[offset..<offset + count])
            let padded = normalize(segment, (segment.count + blockSize - 1) / blockSize * blockSize, fill: 0)
            payload += try aes(true, padded, secretKey, segmentIv(keySalt, index))
            index += 1
        } while index * segmentLength < package.count

        let hmacKey = Hmac.randomBytes(hashSize)
        let encryptedHmacKey = try aes(true, hmacKey, secretKey, segmentIv(keySalt, dataIntegrityKeyBlockKey))
        let hmacValue = Hmac.compute(.sha512, key: hmacKey, data: payload)
        let encryptedHmacValue = try aes(true, hmacValue, secretKey, segmentIv(keySalt, dataIntegrityValueBlockKey))

        func b64(_ bytes: [UInt8]) -> String { Data(bytes).base64EncodedString() }
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<encryption xmlns=\"\(encryptionNamespace)\" xmlns:p=\"\(passwordNamespace)\">"
            + "<keyData saltSize=\"\(saltSize)\" blockSize=\"\(blockSize)\" keyBits=\"\(keyBits)\" hashSize=\"\(hashSize)\""
            + " cipherAlgorithm=\"AES\" cipherChaining=\"ChainingModeCBC\" hashAlgorithm=\"SHA512\" saltValue=\"\(b64(keySalt))\"/>"
            + "<dataIntegrity encryptedHmacKey=\"\(b64(encryptedHmacKey))\" encryptedHmacValue=\"\(b64(encryptedHmacValue))\"/>"
            + "<keyEncryptors><keyEncryptor uri=\"\(passwordNamespace)\">"
            + "<p:encryptedKey spinCount=\"\(options.spinCount)\" saltSize=\"\(saltSize)\" blockSize=\"\(blockSize)\""
            + " keyBits=\"\(keyBits)\" hashSize=\"\(hashSize)\" cipherAlgorithm=\"AES\" cipherChaining=\"ChainingModeCBC\""
            + " hashAlgorithm=\"SHA512\" saltValue=\"\(b64(passwordSalt))\""
            + " encryptedVerifierHashInput=\"\(b64(encryptedVerifierInput))\" encryptedVerifierHashValue=\"\(b64(encryptedVerifierHash))\""
            + " encryptedKeyValue=\"\(b64(encryptedKeyValue))\"/></keyEncryptor></keyEncryptors></encryption>"
        // Version 4.4 and the agile flag (8 bytes in total), then the XML descriptor.
        let info: [UInt8] = [4, 0, 4, 0, 0x40, 0, 0, 0] + Array(xml.utf8)
        return try CompoundFile.write([("EncryptionInfo", info), ("EncryptedPackage", payload)])
    }

    /// - Throws: `RegletError.validation` if the container, the password or the integrity check failed.
    static func decrypt(_ file: [UInt8], password: String) throws -> [UInt8] {
        guard let info = try CompoundFile.read(file, "EncryptionInfo") else {
            throw RegletError.validation("The encrypted DOCX has no encryption information.")
        }
        guard let payload = try CompoundFile.read(file, "EncryptedPackage") else {
            throw RegletError.validation("The encrypted DOCX has no encrypted package.")
        }
        guard info.count >= 9, info[0] == 4, info[1] == 0, info[2] == 4, info[3] == 0, info[4] == 0x40,
              info[5] == 0, info[6] == 0, info[7] == 0 else {
            throw RegletError.validation("The DOCX uses an encryption format other than ECMA-376 agile encryption.")
        }
        let descriptor = try parseDescriptor(Array(info[8...]))
        let iterated = iteratePassword(utf16le(password), descriptor.passwordSalt, descriptor.spinCount)

        let verifierInput = try aes(false, descriptor.encryptedVerifierHashInput, deriveKey(iterated, verifierHashInputBlockKey), descriptor.passwordSalt)
        let expectedHash = try aes(false, descriptor.encryptedVerifierHashValue, deriveKey(iterated, verifierHashValueBlockKey), descriptor.passwordSalt)
        guard expectedHash.count >= hashSize, Hmac.equal(SHA512.hash(verifierInput), Array(expectedHash[0..<hashSize])) else {
            throw RegletError.validation("The password of the encrypted DOCX is wrong.")
        }
        let secretKey = try aes(false, descriptor.encryptedKeyValue, deriveKey(iterated, keyValueBlockKey), descriptor.passwordSalt)

        guard payload.count >= 8 else { throw RegletError.validation("The encrypted DOCX package is truncated.") }
        let total = (0..<8).reduce(UInt64(0)) { $0 | UInt64(payload[$1]) << (8 * UInt64($1)) }
        guard total <= UInt64(payload.count) else {
            throw RegletError.validation("The encrypted DOCX states an invalid package size.")
        }

        var package: [UInt8] = []
        package.reserveCapacity(Int(total))
        var offset = 8
        var segment = 0
        while package.count < Int(total), offset < payload.count {
            let count = min(segmentLength, payload.count - offset)
            guard count % blockSize == 0 else {
                throw RegletError.validation("The encrypted DOCX package is truncated.")
            }
            let decrypted = try aes(false, Array(payload[offset..<offset + count]), secretKey, segmentIv(descriptor.keySalt, segment))
            package += decrypted.prefix(Int(total) - package.count)
            offset += count
            segment += 1
        }
        guard package.count == Int(total) else {
            throw RegletError.validation("The encrypted DOCX package is truncated.")
        }

        let hmacKey = try aes(false, descriptor.encryptedHmacKey, secretKey, segmentIv(descriptor.keySalt, dataIntegrityKeyBlockKey))
        let hmacValue = try aes(false, descriptor.encryptedHmacValue, secretKey, segmentIv(descriptor.keySalt, dataIntegrityValueBlockKey))
        guard hmacValue.count >= hashSize,
              Hmac.equal(Hmac.compute(.sha512, key: Array(hmacKey.prefix(hashSize)), data: payload), Array(hmacValue[0..<hashSize])) else {
            throw RegletError.validation("The encrypted DOCX was modified (the integrity check failed).")
        }
        return package
    }

    private struct Descriptor {
        var spinCount: Int
        var passwordSalt, keySalt, encryptedVerifierHashInput, encryptedVerifierHashValue: [UInt8]
        var encryptedKeyValue, encryptedHmacKey, encryptedHmacValue: [UInt8]
    }

    private static func parseDescriptor(_ bytes: [UInt8]) throws -> Descriptor {
        let root: XmlElement
        do { root = try XmlPullParser.parse(bytes) } catch {
            throw RegletError.validation("The encryption information of the DOCX is not valid XML.")
        }
        guard let keyData = root.descendants(encryptionNamespace, "keyData").first else {
            throw RegletError.validation("The encryption information has no key data.")
        }
        guard let encryptedKey = root.descendants(passwordNamespace, "encryptedKey").first else {
            throw RegletError.validation("The encryption information has no password key.")
        }
        guard let integrity = root.descendants(encryptionNamespace, "dataIntegrity").first else {
            throw RegletError.validation("The encryption information has no integrity data.")
        }
        guard keyData.attribute("", "cipherAlgorithm") == "AES", keyData.attribute("", "hashAlgorithm") == "SHA512",
              keyData.attribute("", "keyBits") == String(keyBits) else {
            throw RegletError.validation(
                "The DOCX is encrypted with an algorithm other than AES-256/SHA-512; only the agile default is supported.")
        }
        func value(_ element: XmlElement, _ name: String) throws -> [UInt8] {
            guard let text = element.attribute("", name) else {
                throw RegletError.validation("The encryption information has no '\(name)'.")
            }
            guard let data = Data(base64Encoded: text) else {
                throw RegletError.validation("The encryption information has an invalid '\(name)'.")
            }
            return [UInt8](data)
        }
        // A hostile spin count would stall the key derivation; Word writes 100000.
        let spin = encryptedKey.attribute("", "spinCount").flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil } ?? 100_000
        guard spin <= 10_000_000 else {
            throw RegletError.validation("The encrypted DOCX states an unreasonable spin count.")
        }
        return Descriptor(
            spinCount: spin,
            passwordSalt: try value(encryptedKey, "saltValue"), keySalt: try value(keyData, "saltValue"),
            encryptedVerifierHashInput: try value(encryptedKey, "encryptedVerifierHashInput"),
            encryptedVerifierHashValue: try value(encryptedKey, "encryptedVerifierHashValue"),
            encryptedKeyValue: try value(encryptedKey, "encryptedKeyValue"),
            encryptedHmacKey: try value(integrity, "encryptedHmacKey"),
            encryptedHmacValue: try value(integrity, "encryptedHmacValue"))
    }

    private static func utf16le(_ text: String) -> [UInt8] { text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }

    private static func littleEndian(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) } }

    /// The iterated SHA-512 hash of the password (MS-OFFCRYPTO 2.3.4.11).
    private static func iteratePassword(_ password: [UInt8], _ salt: [UInt8], _ spinCount: Int) -> [UInt8] {
        var hash = SHA512.hash(salt + password)
        for index in 0..<spinCount {
            hash = SHA512.hash(littleEndian(UInt64(index)).prefix(4) + hash)
        }
        return hash
    }

    private static func deriveKey(_ iterated: [UInt8], _ blockKey: [UInt8]) -> [UInt8] {
        Array(SHA512.hash(iterated + blockKey).prefix(keyBits / 8))
    }

    private static func segmentIv(_ salt: [UInt8], _ segment: Int) -> [UInt8] {
        Array(SHA512.hash(salt + littleEndian(UInt64(segment)).prefix(4)).prefix(blockSize))
    }

    private static func segmentIv(_ salt: [UInt8], _ blockKey: [UInt8]) -> [UInt8] {
        Array(SHA512.hash(salt + blockKey).prefix(blockSize))
    }

    private static func aes(_ encrypt: Bool, _ data: [UInt8], _ key: [UInt8], _ iv: [UInt8]) throws -> [UInt8] {
        do {
            return encrypt
                ? try AES.encryptCBC(key: key, iv: Array(iv.prefix(blockSize)), plaintext: data, padding: .none)
                : try AES.decryptCBC(key: key, iv: Array(iv.prefix(blockSize)), ciphertext: data, padding: .none)
        } catch {
            throw RegletError.validation("The encrypted DOCX holds data that cannot be decrypted.")
        }
    }

    /// Grows (filling with `fill`) or cuts the data to the given length.
    private static func normalize(_ data: [UInt8], _ length: Int, fill: UInt8 = 0x36) -> [UInt8] {
        data.count >= length ? Array(data.prefix(length)) : data + [UInt8](repeating: fill, count: length - data.count)
    }
}

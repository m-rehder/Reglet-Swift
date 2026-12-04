import Foundation
import RegletCore
import RegletCrypto

/// The PDF standard security handler. `create` writes revision 6 with
/// AES-256-CBC (ISO 32000-2, 7.6.4: `/V 5 /R 6 /CFM /AESV3`): a random 256-bit
/// file key, the `/U`/`/UE` and `/O`/`/OE` entries from the hardened SHA-2 hash
/// (Algorithm 2.B) and the encrypted `/Perms`. The older revisions (RC4, AES-128
/// with the MD5-based key of Algorithm 2) are only derived for reading.
/// Encrypts the strings and streams of objects as they are written: of a new file (`PdfStandardSecurity`) or of an
/// incremental update of an encrypted file with its own key and method (`PdfDecryptor`).
protocol PdfEncryptor: AnyObject {
    /// Encrypts a string of the object.
    func encrypt(_ data: [UInt8], objectNumber: Int) -> [UInt8]
    /// Encrypts the data of a stream object.
    func encryptStream(_ data: [UInt8], objectNumber: Int) -> [UInt8]
}

final class PdfStandardSecurity: PdfEncryptor {
    /// The 32-byte padding string of ISO 32000-1, Algorithm 2, step (a).
    static let padding: [UInt8] = [
        0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
        0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
    ]

    /// The AESV2 key-mixing suffix of Algorithm 1 (`"sAlT"`).
    static let aesSalt: [UInt8] = Array("sAlT".utf8)

    let key: [UInt8]
    /// The 48-byte `/O` entry (hash, validation salt, key salt).
    let o: [UInt8]
    /// The 48-byte `/U` entry (hash, validation salt, key salt).
    let u: [UInt8]
    /// The 32-byte `/OE` entry: the file key encrypted with the owner password.
    let oe: [UInt8]
    /// The 32-byte `/UE` entry: the file key encrypted with the user password.
    let ue: [UInt8]
    /// The 16-byte `/Perms` entry: the permissions encrypted with the file key.
    let perms: [UInt8]
    /// The signed 32-bit `/P` value.
    let permissions: Int32

    private init(
        key: [UInt8], owner: [UInt8], user: [UInt8], ownerKey: [UInt8],
        userKey: [UInt8], perms: [UInt8], permissions: Int32
    ) {
        self.key = key
        self.o = owner
        self.u = user
        self.oe = ownerKey
        self.ue = userKey
        self.perms = perms
        self.permissions = permissions
    }

    /// Creates the handler (revision 6, AES-256) from the passwords.
    static func create(
        _ userPassword: String?, _ ownerPassword: String?, _ permissions: PdfPermissions
    ) throws -> PdfStandardSecurity {
        let user = passwordBytes(userPassword)
        let owner = (ownerPassword?.isEmpty ?? true) ? user : passwordBytes(ownerPassword)
        let permissionBits = toPermissionBits(permissions)
        let fileKey = SecureRandom.bytes(32)

        // Algorithm 8: /U and /UE.
        let userValidationSalt = SecureRandom.bytes(8)
        let userKeySalt = SecureRandom.bytes(8)
        let userEntry = hashR6(user, userValidationSalt, []) + userValidationSalt + userKeySalt
        let userKey = try aes256EncryptNoPad(hashR6(user, userKeySalt, []), fileKey)

        // Algorithm 9: /O and /OE bind the complete /U entry.
        let ownerValidationSalt = SecureRandom.bytes(8)
        let ownerKeySalt = SecureRandom.bytes(8)
        let ownerEntry = hashR6(owner, ownerValidationSalt, userEntry) + ownerValidationSalt + ownerKeySalt
        let ownerKey = try aes256EncryptNoPad(hashR6(owner, ownerKeySalt, userEntry), fileKey)

        // Algorithm 10: /Perms = AES-256-ECB(P (4 bytes LE), 0xFFFFFFFF, 'T', "adb", 4 random bytes).
        var perms = [UInt8](repeating: 0, count: 16)
        writeLittleEndian(permissionBits, into: &perms, at: 0)
        for index in 4..<8 { perms[index] = 0xFF }
        perms[8] = UInt8(ascii: "T")
        perms[9] = UInt8(ascii: "a")
        perms[10] = UInt8(ascii: "d")
        perms[11] = UInt8(ascii: "b")
        for index in 12..<16 { perms[index] = SecureRandom.bytes(1)[0] }
        perms = try AES.encryptECB(key: fileKey, plaintext: perms)

        return PdfStandardSecurity(
            key: fileKey, owner: ownerEntry, user: userEntry, ownerKey: ownerKey,
            userKey: userKey, perms: perms, permissions: permissionBits)
    }

    /// The password as UTF-8, at most 127 bytes (ISO 32000-2, 7.6.4.3.2).
    /// Compatibility normalization (NFKC) stands in for SASLprep so that visually
    /// equal passwords match.
    static func passwordBytes(_ password: String?) -> [UInt8] {
        let normalized = (password ?? "").precomposedStringWithCompatibilityMapping
        let bytes = Array(normalized.utf8)
        return bytes.count > 127 ? Array(bytes[0..<127]) : bytes
    }

    /// Algorithm 2.B (R6): the hardened hash of a password with salt and user vector.
    static func hashR6(_ password: [UInt8], _ salt: [UInt8], _ userVector: [UInt8]) -> [UInt8] {
        let input = password + salt + userVector
        return algorithm2B(SHA256.hash(input), password, userVector)
    }

    /// Algorithm 2.B (R6): iterated SHA-256/384/512 with AES-128-CBC, at least 64 rounds.
    static func algorithm2B(_ initial: [UInt8], _ password: [UInt8], _ userVector: [UInt8]) -> [UInt8] {
        var key = initial
        var round = 0
        var encrypted: [UInt8] = []
        repeat {
            var k1 = [UInt8]()
            k1.reserveCapacity(64 * (password.count + key.count + userVector.count))
            for _ in 0..<64 {
                k1.append(contentsOf: password)
                k1.append(contentsOf: key)
                k1.append(contentsOf: userVector)
            }

            encrypted = try! AES.encryptCBC(
                key: Array(key[0..<16]), iv: Array(key[16..<32]), plaintext: k1, padding: .none)

            let selector = encrypted[0..<16].reduce(0) { $0 + Int($1) } % 3
            switch selector {
            case 0: key = SHA256.hash(encrypted)
            case 1: key = SHA384.hash(encrypted)
            default: key = SHA512.hash(encrypted)
            }
            round += 1
        } while round < 64 || Int(encrypted[encrypted.count - 1]) > round - 32

        return Array(key[0..<32])
    }

    static func aes256EncryptNoPad(_ key: [UInt8], _ data: [UInt8]) throws -> [UInt8] {
        try AES.encryptCBC(key: key, iv: [UInt8](repeating: 0, count: 16), plaintext: data, padding: .none)
    }

    /// Encrypts a stream (as a string: AESV3 has one method for both).
    func encryptStream(_ data: [UInt8], objectNumber: Int) -> [UInt8] { encrypt(data, objectNumber: objectNumber) }

    /// Encrypts a string or stream: AES-256-CBC with the file key and a random IV (AESV3).
    func encrypt(_ data: [UInt8], objectNumber: Int) -> [UInt8] {
        let iv = SecureRandom.bytes(16)
        // The 32-byte file key and PKCS#7 padding cannot fail, so this mirrors the
        // non-throwing .NET `Encrypt`.
        let cipher = try! AES.encryptCBC(key: key, iv: iv, plaintext: data, padding: .pkcs7)
        return iv + cipher
    }

    /// Maps the flags onto the bits of the `/P` entry (reserved bits stay set).
    static func toPermissionBits(_ permissions: PdfPermissions) -> Int32 {
        // Bits 3-32 are set (all allowed); bits 1-2 are reserved and stay 0.
        var value = Int32(bitPattern: 0xFFFF_FFFC)
        clear(PdfPermissions.print, 1 << 2)
        clear(PdfPermissions.modifyContents, 1 << 3)
        clear(PdfPermissions.copy, 1 << 4)
        clear(PdfPermissions.annotate, 1 << 5)
        clear(PdfPermissions.fillForms, 1 << 8)
        clear(PdfPermissions.extractForAccessibility, 1 << 9)
        clear(PdfPermissions.assemble, 1 << 10)
        clear(PdfPermissions.printHighQuality, 1 << 11)
        return value

        func clear(_ permission: PdfPermissions, _ bit: Int32) {
            if !permissions.contains(permission) {
                value &= ~bit
            }
        }
    }

    /// Algorithm 2 (step a): pads or truncates a password to the 32-byte padding string.
    static func padPassword(_ password: String?) -> [UInt8] {
        let bytes = latin1Bytes(password ?? "")
        var padded = [UInt8](repeating: 0, count: 32)
        let count = min(bytes.count, 32)
        padded[0..<count] = bytes[0..<count]
        padded[count..<32] = padding[0..<(32 - count)]
        return padded
    }

    /// Algorithm 3: computes the `/O` entry. Unlike the file key (Algorithm 2),
    /// the 50 extra MD5 rounds hash the full digest; only the final result is
    /// truncated to n bytes.
    static func computeOwnerEntry(
        _ ownerPassword: String, _ userPassword: String, _ revision: Int, _ keyLength: Int
    ) -> [UInt8] {
        var digest = MD5.hash(padPassword(ownerPassword))
        if revision >= 3 {
            for _ in 0..<50 { digest = MD5.hash(digest) }
        }

        let rc4Key = Array(digest[0..<keyLength])
        var result = rc4(rc4Key, padPassword(userPassword))
        if revision >= 3 {
            for index in 1...19 {
                result = rc4(xorKey(rc4Key, UInt8(index)), result)
            }
        }
        return result
    }

    /// Algorithm 2: derives the file encryption key from the padded user password.
    static func computeEncryptionKey(
        _ paddedUserPassword: [UInt8], _ ownerEntry: [UInt8], _ permissions: Int32,
        _ id: [UInt8], _ revision: Int, _ keyLength: Int, _ encryptMetadata: Bool = true
    ) -> [UInt8] {
        // Step (e): for R>=4 with /EncryptMetadata false, append 0xFFFFFFFF.
        let extra = revision >= 4 && !encryptMetadata ? 4 : 0
        var input = [UInt8](repeating: 0, count: paddedUserPassword.count + ownerEntry.count + 4 + id.count + extra)
        input[0..<paddedUserPassword.count] = paddedUserPassword[0...]
        let ownerStart = paddedUserPassword.count
        input[ownerStart..<(ownerStart + ownerEntry.count)] = ownerEntry[0...]
        writeLittleEndian(permissions, into: &input, at: ownerStart + ownerEntry.count)
        let idStart = ownerStart + ownerEntry.count + 4
        input[idStart..<(idStart + id.count)] = id[0...]
        if extra == 4 {
            for index in (input.count - 4)..<input.count { input[index] = 0xFF }
        }

        var digest = MD5.hash(input)
        if revision >= 3 {
            for _ in 0..<50 { digest = MD5.hash(Array(digest[0..<keyLength])) }
        }
        return Array(digest[0..<keyLength])
    }

    /// Algorithms 4 and 5: computes the `/U` entry (always 32 bytes).
    static func computeUserEntry(_ key: [UInt8], _ id: [UInt8], _ revision: Int) -> [UInt8] {
        if revision == 2 {
            return rc4(key, padding) + [UInt8](repeating: 0, count: 32 - padding.count)
        }

        let input = padding + id
        var digest = rc4(key, MD5.hash(input))
        for index in 1...19 {
            digest = rc4(xorKey(key, UInt8(index)), digest)
        }
        return digest + [UInt8](repeating: 0, count: max(0, 32 - digest.count))
    }

    /// Algorithm 1: derives the per-object key. For AES a `"sAlT"` suffix is
    /// mixed in; the result is truncated to `min(n+5, 16)` bytes either way.
    static func computeObjectKey(
        _ fileKey: [UInt8], _ objectNumber: Int, _ generation: Int, _ aes: Bool
    ) -> [UInt8] {
        var input = [UInt8](repeating: 0, count: fileKey.count + 5 + (aes ? 4 : 0))
        input[0..<fileKey.count] = fileKey[0...]
        input[fileKey.count] = UInt8(truncatingIfNeeded: objectNumber)
        input[fileKey.count + 1] = UInt8(truncatingIfNeeded: objectNumber >> 8)
        input[fileKey.count + 2] = UInt8(truncatingIfNeeded: objectNumber >> 16)
        input[fileKey.count + 3] = UInt8(truncatingIfNeeded: generation)
        input[fileKey.count + 4] = UInt8(truncatingIfNeeded: generation >> 8)
        if aes {
            input[fileKey.count + 5..<(fileKey.count + 9)] = aesSalt[0...]
        }

        let digest = MD5.hash(input)
        return Array(digest[0..<min(fileKey.count + 5, 16)])
    }

    /// Algorithm 7: recovers the padded user password from `/O`.
    static func recoverUserPassword(
        _ ownerPassword: String, _ ownerEntry: [UInt8], _ revision: Int, _ keyLength: Int
    ) -> [UInt8] {
        var digest = MD5.hash(padPassword(ownerPassword))
        if revision >= 3 {
            for _ in 0..<50 { digest = MD5.hash(digest) }
        }

        let rc4Key = Array(digest[0..<keyLength])
        var result = Array(ownerEntry[0..<min(ownerEntry.count, 32)])
        if revision == 2 {
            return rc4(rc4Key, result)
        }
        for index in stride(from: 19, through: 1, by: -1) {
            result = rc4(xorKey(rc4Key, UInt8(index)), result)
        }
        return rc4(rc4Key, result)
    }

    /// RC4 (symmetric): the same call encrypts and decrypts.
    static func rc4(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        RC4.apply(key, data)
    }

    static func xorKey(_ key: [UInt8], _ value: UInt8) -> [UInt8] {
        key.map { $0 ^ value }
    }

    private static func latin1Bytes(_ value: String) -> [UInt8] {
        // .NET's Latin1 encoder maps each UTF-16 code unit; anything above 0xFF becomes '?'.
        value.utf16.map { $0 <= 0xFF ? UInt8(truncatingIfNeeded: $0) : UInt8(ascii: "?") }
    }

    private static func writeLittleEndian(_ value: Int32, into destination: inout [UInt8], at offset: Int) {
        let bits = UInt32(bitPattern: value)
        destination[offset] = UInt8(truncatingIfNeeded: bits)
        destination[offset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
        destination[offset + 2] = UInt8(truncatingIfNeeded: bits >> 16)
        destination[offset + 3] = UInt8(truncatingIfNeeded: bits >> 24)
    }
}

/// Decrypts strings and streams of an encrypted PDF. Supports the standard
/// security handler with RC4 (R2/R3), AES-128-CBC (R4/`AESV2`) and AES-256-CBC
/// (V5/R5/R6/`AESV3`) so that files written by `PdfStandardSecurity` and by other
/// producers can be read.
final class PdfDecryptor: PdfEncryptor {
    private let key: [UInt8]
    private let aes: Bool
    private let aes256: Bool
    private let encryptMetadata: Bool
    /// Whether the file was opened with the owner password, which grants every right.
    let owner: Bool
    /// The permission bits of `/P` (ISO 32000-1, table 22); all set when the file names none.
    let permissions: Int32

    private init(key: [UInt8], aes: Bool, aes256: Bool, encryptMetadata: Bool, owner: Bool = false, permissions: Int32 = -1) {
        self.key = key
        self.aes = aes
        self.aes256 = aes256
        self.encryptMetadata = encryptMetadata
        self.owner = owner
        self.permissions = permissions
    }

    /// Derives the file key and verifies the password (user first, then owner).
    ///
    /// - Throws: `RegletError.unsupported` if the encryption is not the
    ///   standard handler or a supported revision; `.validation` if the password
    ///   is wrong or missing.
    static func open(
        _ encrypt: PdfDictionary, _ trailer: PdfDictionary, _ password: String?
    ) throws -> PdfDecryptor {
        if name(encrypt["Filter"]) != "Standard" {
            throw RegletError.unsupported(
                "Only the PDF standard security handler (/Filter /Standard) is supported.")
        }

        let version = Int(integer(encrypt["V"]) ?? 0)
        let revision = Int(integer(encrypt["R"]) ?? 2)
        if version >= 5 || revision >= 5 {
            return try openV5(encrypt, password, revision)
        }

        if revision < 2 || revision > 4 {
            throw RegletError.unsupported(
                "The PDF encryption revision R\(revision) is not supported (R2-R4 or V5/R5-R6).")
        }

        guard let owner = bytes(encrypt["O"]), let user = bytes(encrypt["U"]),
              owner.count >= 32, user.count >= 32 else {
            throw RegletError.unsupported(
                "The PDF encryption dictionary is incomplete (/O or /U is missing).")
        }

        let permissions = Int32(truncatingIfNeeded: integer(encrypt["P"]) ?? -1)
        let keyLength = keyLength(encrypt, revision)
        let aes = revision >= 4 && isAes(encrypt)
        let encryptMetadata = !(encrypt["EncryptMetadata"].flatMap { value -> Bool? in
            if case let .boolean(flag) = value { return flag }
            return nil
        } == false)
        let id = firstId(trailer)

        // Try the given password as user password, then as owner password.
        let userKey = PdfStandardSecurity.computeEncryptionKey(
            PdfStandardSecurity.padPassword(password), owner, permissions, id, revision, keyLength, encryptMetadata)
        if verify(userKey, user, id, revision) {
            return PdfDecryptor(key: userKey, aes: aes, aes256: false, encryptMetadata: encryptMetadata, permissions: permissions)
        }

        let recovered = PdfStandardSecurity.recoverUserPassword(
            password ?? "", owner, revision, keyLength)
        let ownerKey = PdfStandardSecurity.computeEncryptionKey(
            recovered, owner, permissions, id, revision, keyLength, encryptMetadata)
        if verify(ownerKey, user, id, revision) {
            return PdfDecryptor(key: ownerKey, aes: aes, aes256: false, encryptMetadata: encryptMetadata, owner: true, permissions: permissions)
        }

        throw RegletError.validation(
            "The PDF is encrypted and the password is wrong or missing.")
    }

    /// Decrypts a string or stream with the per-object key (RC4/AES-128) or the
    /// file key (AES-256).
    func decrypt(_ data: [UInt8], _ objectNumber: Int, _ generation: Int) throws -> [UInt8] {
        if aes256 {
            return try Self.aesCbcDecrypt(key, data)
        }
        let objectKey = PdfStandardSecurity.computeObjectKey(key, objectNumber, generation, aes)
        return aes ? try Self.aesCbcDecrypt(objectKey, data) : PdfStandardSecurity.rc4(objectKey, data)
    }

    /// Encrypts a string of a new revision with the file's method (ADR-0052: an incremental update of an encrypted
    /// form): AES with a random IV (AES-256 with the file key, AES-128 with the object key), else RC4 with the object key.
    func encrypt(_ data: [UInt8], objectNumber: Int) -> [UInt8] {
        if !aes && !aes256 {
            return PdfStandardSecurity.rc4(PdfStandardSecurity.computeObjectKey(key, objectNumber, 0, false), data)
        }
        let iv = SecureRandom.bytes(16)
        let cipherKey = aes256 ? key : PdfStandardSecurity.computeObjectKey(key, objectNumber, 0, true)
        // A 16- or 32-byte key with PKCS#7 padding cannot fail (as in `PdfStandardSecurity.encrypt`).
        return iv + (try! AES.encryptCBC(key: cipherKey, iv: iv, plaintext: data, padding: .pkcs7))
    }

    /// Encrypts the data of a stream of a new revision (this reader uses one method for strings and streams).
    func encryptStream(_ data: [UInt8], objectNumber: Int) -> [UInt8] { encrypt(data, objectNumber: objectNumber) }

    /// Whether a stream of the given dictionary is encrypted (metadata may be exempt).
    func decryptsStream(_ dictionary: PdfDictionary) -> Bool {
        encryptMetadata || Self.name(dictionary["Type"]) != "Metadata"
    }

    /// V5 (AES-256, R5/R6): the file key is stored encrypted in /UE (user) or /OE (owner).
    private static func openV5(
        _ encrypt: PdfDictionary, _ password: String?, _ revision: Int
    ) throws -> PdfDecryptor {
        if revision < 5 || revision > 6 {
            throw RegletError.unsupported(
                "The PDF AES-256 revision R\(revision) is not supported (R5/R6).")
        }

        guard let owner = bytes(encrypt["O"]), let user = bytes(encrypt["U"]),
              let ownerEncrypted = bytes(encrypt["OE"]), let userEncrypted = bytes(encrypt["UE"]),
              owner.count >= 48, user.count >= 48,
              ownerEncrypted.count >= 32, userEncrypted.count >= 32 else {
            throw RegletError.unsupported(
                "The PDF AES-256 encryption dictionary is incomplete (/O, /U, /OE or /UE).")
        }

        let encryptMetadata = !(encrypt["EncryptMetadata"].flatMap { value -> Bool? in
            if case let .boolean(flag) = value { return flag }
            return nil
        } == false)
        let passwordBytes = PdfStandardSecurity.passwordBytes(password)
        let permissions = Int32(truncatingIfNeeded: integer(encrypt["P"]) ?? -1)

        // User password: validate against /U[0..32], recover the file key from /UE.
        let userValidationSalt = Array(user[32..<40])
        if Array(hashV5(passwordBytes, userValidationSalt, [], revision)[0..<32]) == Array(user[0..<32]) {
            let intermediate = hashV5(passwordBytes, Array(user[40..<48]), [], revision)
            return PdfDecryptor(
                key: try aes256DecryptNoPad(intermediate, userEncrypted),
                aes: false, aes256: true, encryptMetadata: encryptMetadata, permissions: permissions)
        }

        // Owner password: the hash input additionally binds the first 48 bytes of /U.
        let userVector = Array(user[0..<48])
        if Array(hashV5(passwordBytes, Array(owner[32..<40]), userVector, revision)[0..<32]) == Array(owner[0..<32]) {
            let intermediate = hashV5(passwordBytes, Array(owner[40..<48]), userVector, revision)
            return PdfDecryptor(
                key: try aes256DecryptNoPad(intermediate, ownerEncrypted),
                aes: false, aes256: true, encryptMetadata: encryptMetadata, owner: true, permissions: permissions)
        }

        throw RegletError.validation(
            "The PDF is encrypted and the password is wrong or missing.")
    }

    /// Algorithm 2.A/2.B: hashes the password with the salt (R6 is hardened).
    private static func hashV5(
        _ password: [UInt8], _ salt: [UInt8], _ userVector: [UInt8], _ revision: Int
    ) -> [UInt8] {
        revision == 5
            ? SHA256.hash(password + salt + userVector)
            : PdfStandardSecurity.hashR6(password, salt, userVector)
    }

    private static func aesCbcDecrypt(_ key: [UInt8], _ data: [UInt8]) throws -> [UInt8] {
        if data.count < 32 || data.count % 16 != 0 { return data }
        do {
            return try AES.decryptCBC(
                key: key, iv: Array(data[0..<16]), ciphertext: Array(data[16...]), padding: .pkcs7)
        } catch {
            // A malformed encrypted string/stream is a document validation problem,
            // not a bug in the cipher.
            throw RegletError.validation("The encrypted PDF data could not be decrypted.")
        }
    }

    /// AES-256-CBC with a zero IV and no padding (decrypts /UE and /OE).
    private static func aes256DecryptNoPad(_ key: [UInt8], _ data: [UInt8]) throws -> [UInt8] {
        do {
            return try AES.decryptCBC(
                key: key, iv: [UInt8](repeating: 0, count: 16), ciphertext: data, padding: .none)
        } catch {
            throw RegletError.validation("The PDF file key could not be recovered.")
        }
    }

    private static func verify(_ key: [UInt8], _ user: [UInt8], _ id: [UInt8], _ revision: Int) -> Bool {
        let computed = PdfStandardSecurity.computeUserEntry(key, id, revision)
        return revision == 2
            ? Array(computed[0..<32]) == Array(user[0..<32])
            : Array(computed[0..<16]) == Array(user[0..<16])
    }

    private static func keyLength(_ encrypt: PdfDictionary, _ revision: Int) -> Int {
        // For V>=4 the crypt-filter /Length is in bytes (5-16); the document
        // /Length is in bits.
        if revision >= 4,
           case let .dictionary(cf)? = encrypt["CF"],
           let streamFilter = name(encrypt["StmF"]),
           case let .dictionary(filter)? = cf[streamFilter],
           let bytes = integer(filter["Length"]) {
            return min(max(Int(bytes), 5), 16)
        }
        return min(max(Int(integer(encrypt["Length"]) ?? 40) / 8, 5), 16)
    }

    private static func isAes(_ encrypt: PdfDictionary) -> Bool {
        guard case let .dictionary(cf)? = encrypt["CF"],
              let streamFilter = name(encrypt["StmF"]),
              case let .dictionary(standard)? = cf[streamFilter] else {
            return false
        }
        return name(standard["CFM"]) == "AESV2"
    }

    private static func firstId(_ trailer: PdfDictionary) -> [UInt8] {
        if case let .array(items)? = trailer["ID"], let first = items.first,
           case let .string(id) = first {
            return id
        }
        return []
    }

    private static func bytes(_ value: PdfValue?) -> [UInt8]? {
        if case let .string(text)? = value { return text }
        return nil
    }

    private static func integer(_ value: PdfValue?) -> Int64? {
        switch value {
        case let .integer(integer)?: return integer
        case let .real(real)?:
            // .NET only accepts integer-valued reals and does an unchecked `(long)`
            // cast; `Int64(Double)` would trap for values outside the Int64 range.
            guard real.isFinite, abs(real.truncatingRemainder(dividingBy: 1)) < 1e-9 else {
                return nil
            }
            if let exact = Int64(exactly: real) { return exact }
            return real > 0 ? Int64.max : Int64.min
        default: return nil
        }
    }

    private static func name(_ value: PdfValue?) -> String? {
        if case let .name(name)? = value { return name }
        return nil
    }
}

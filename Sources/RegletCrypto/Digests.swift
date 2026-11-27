// Message digests: MD5 (RFC 1321), SHA-256/384/512 (FIPS 180-4).
// Pure Swift, no platform crypto, so behaviour is identical on all targets.

import Foundation

/// MD5 (RFC 1321). Used only for legacy PDF encryption revisions R2–R4.
package enum MD5 {
    package static func hash(_ message: [UInt8]) -> [UInt8] {
        var context = Context()
        context.update(message)
        return context.finalize()
    }

    private struct Context {
        private var a: UInt32 = 0x6745_2301
        private var b: UInt32 = 0xefcd_ab89
        private var c: UInt32 = 0x98ba_dcfe
        private var d: UInt32 = 0x1032_5476

        private var buffer = [UInt8]()
        private var totalBytes: UInt64 = 0

        private static let s: [UInt32] = [
            7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
            5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
            4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
            6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
        ]

        // K[i] = floor(2^32 * abs(sin(i + 1))), RFC 1321.
        private static let k: [UInt32] = [
            0xd76a_a478, 0xe8c7_b756, 0x2420_70db, 0xc1bd_ceee,
            0xf57c_0faf, 0x4787_c62a, 0xa830_4613, 0xfd46_9501,
            0x6980_98d8, 0x8b44_f7af, 0xffff_5bb1, 0x895c_d7be,
            0x6b90_1122, 0xfd98_7193, 0xa679_438e, 0x49b4_0821,
            0xf61e_2562, 0xc040_b340, 0x265e_5a51, 0xe9b6_c7aa,
            0xd62f_105d, 0x0244_1453, 0xd8a1_e681, 0xe7d3_fbc8,
            0x21e1_cde6, 0xc337_07d6, 0xf4d5_0d87, 0x455a_14ed,
            0xa9e3_e905, 0xfcef_a3f8, 0x676f_02d9, 0x8d2a_4c8a,
            0xfffa_3942, 0x8771_f681, 0x6d9d_6122, 0xfde5_380c,
            0xa4be_ea44, 0x4bde_cfa9, 0xf6bb_4b60, 0xbebf_bc70,
            0x289b_7ec6, 0xeaa1_27fa, 0xd4ef_3085, 0x0488_1d05,
            0xd9d4_d039, 0xe6db_99e5, 0x1fa2_7cf8, 0xc4ac_5665,
            0xf429_2244, 0x432a_ff97, 0xab94_23a7, 0xfc93_a039,
            0x655b_59c3, 0x8f0c_cc92, 0xffef_f47d, 0x8584_5dd1,
            0x6fa8_7e4f, 0xfe2c_e6e0, 0xa301_4314, 0x4e08_11a1,
            0xf753_7e82, 0xbd3a_f235, 0x2ad7_d2bb, 0xeb86_d391,
        ]

        mutating func update(_ bytes: [UInt8]) {
            totalBytes += UInt64(bytes.count)
            buffer.append(contentsOf: bytes)
            var offset = 0
            while buffer.count - offset >= 64 {
                process(Array(buffer[offset..<(offset + 64)]))
                offset += 64
            }
            if offset > 0 {
                buffer.removeFirst(offset)
            }
        }

        mutating func finalize() -> [UInt8] {
            let bitLength = totalBytes &* 8
            var padding: [UInt8] = [0x80]
            while (totalBytes + UInt64(padding.count)) % 64 != 56 {
                padding.append(0)
            }
            for shift in stride(from: 0, through: 56, by: 8) {
                padding.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
            }
            update(padding)

            var result = [UInt8]()
            for word in [a, b, c, d] {
                result.append(UInt8(word & 0xFF))
                result.append(UInt8((word >> 8) & 0xFF))
                result.append(UInt8((word >> 16) & 0xFF))
                result.append(UInt8((word >> 24) & 0xFF))
            }
            return result
        }

        private mutating func process(_ chunk: [UInt8]) {
            var m = [UInt32](repeating: 0, count: 16)
            for index in 0..<16 {
                m[index] = UInt32(chunk[index * 4])
                    | (UInt32(chunk[index * 4 + 1]) << 8)
                    | (UInt32(chunk[index * 4 + 2]) << 16)
                    | (UInt32(chunk[index * 4 + 3]) << 24)
            }

            var (aa, bb, cc, dd) = (a, b, c, d)
            for index in 0..<64 {
                let (f, g): (UInt32, Int)
                switch index {
                case 0..<16:
                    f = (bb & cc) | (~bb & dd); g = index
                case 16..<32:
                    f = (dd & bb) | (~dd & cc); g = (5 * index + 1) % 16
                case 32..<48:
                    f = bb ^ cc ^ dd; g = (3 * index + 5) % 16
                default:
                    f = cc ^ (bb | ~dd); g = (7 * index) % 16
                }
                let temp = dd
                dd = cc
                cc = bb
                let rotated = (aa &+ f &+ Self.k[index] &+ m[g])
                bb = bb &+ rotated.rotatedLeft(by: Self.s[index])
                aa = temp
            }

            a = a &+ aa
            b = b &+ bb
            c = c &+ cc
            d = d &+ dd
        }
    }
}

/// SHA-256 (FIPS 180-4).
package enum SHA256 {
    package static func hash(_ message: [UInt8]) -> [UInt8] {
        var context = SHA256Context()
        context.update(message)
        return context.finalize()
    }
}

struct SHA256Context {
    private var state: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
        0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    private var buffer = [UInt8]()
    private var totalBytes: UInt64 = 0

    private static let constants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1,
        0x923f_82a4, 0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
        0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786,
        0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147,
        0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
        0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
        0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a,
        0x5b9c_ca4f, 0x682e_6ff3, 0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
        0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    mutating func update(_ bytes: [UInt8]) {
        totalBytes += UInt64(bytes.count)
        buffer.append(contentsOf: bytes)
        var offset = 0
        while buffer.count - offset >= 64 {
            process(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    mutating func finalize() -> [UInt8] {
        let bitLength = totalBytes &* 8
        var padding: [UInt8] = [0x80]
        while (totalBytes + UInt64(padding.count)) % 64 != 56 {
            padding.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            padding.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }
        update(padding)

        var result = [UInt8]()
        for word in state {
            result.append(UInt8((word >> 24) & 0xFF))
            result.append(UInt8((word >> 16) & 0xFF))
            result.append(UInt8((word >> 8) & 0xFF))
            result.append(UInt8(word & 0xFF))
        }
        return result
    }

    private mutating func process(_ chunk: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for index in 0..<16 {
            w[index] = UInt32(chunk[index * 4]) << 24
                | UInt32(chunk[index * 4 + 1]) << 16
                | UInt32(chunk[index * 4 + 2]) << 8
                | UInt32(chunk[index * 4 + 3])
        }
        for index in 16..<64 {
            let s0 = w[index - 15].rotatedRight(by: 7) ^ w[index - 15].rotatedRight(by: 18)
                ^ (w[index - 15] >> 3)
            let s1 = w[index - 2].rotatedRight(by: 17) ^ w[index - 2].rotatedRight(by: 19)
                ^ (w[index - 2] >> 10)
            w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
        }

        var (a, b, c, d, e, f, g, h) = (state[0], state[1], state[2], state[3],
                                         state[4], state[5], state[6], state[7])
        for index in 0..<64 {
            let s1 = e.rotatedRight(by: 6) ^ e.rotatedRight(by: 11) ^ e.rotatedRight(by: 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ Self.constants[index] &+ w[index]
            let s0 = a.rotatedRight(by: 2) ^ a.rotatedRight(by: 13) ^ a.rotatedRight(by: 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ temp1
            d = c; c = b; b = a; a = temp1 &+ temp2
        }

        state[0] = state[0] &+ a; state[1] = state[1] &+ b
        state[2] = state[2] &+ c; state[3] = state[3] &+ d
        state[4] = state[4] &+ e; state[5] = state[5] &+ f
        state[6] = state[6] &+ g; state[7] = state[7] &+ h
    }
}

/// SHA-512 (FIPS 180-4) with a parametrised initial state, used for SHA-512 and
/// (with different constants) SHA-384.
package enum SHA512 {
    package static func hash(_ message: [UInt8]) -> [UInt8] {
        var context = SHA512Context(iv: sha512IV)
        context.update(message)
        return context.finalize()
    }

    static let sha512IV: [UInt64] = [
        0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b,
        0xa54f_f53a_5f1d_36f1, 0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f,
        0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179,
    ]
}

/// SHA-384 (FIPS 180-4): SHA-512 with a different IV, truncated to 48 bytes.
package enum SHA384 {
    package static func hash(_ message: [UInt8]) -> [UInt8] {
        var context = SHA512Context(iv: Self.iv, truncateTo: 48)
        context.update(message)
        return context.finalize()
    }

    static let iv: [UInt64] = [
        0xcbbb_9d5d_c105_9ed8, 0x629a_292a_367c_d507, 0x9159_015a_3070_dd17,
        0x152f_ecd8_f70e_5939, 0x6733_2667_ffc0_0b31, 0x8eb4_4a87_6858_1511,
        0xdb0c_2e0d_64f9_8fa7, 0x47b5_481d_befa_4fa4,
    ]
}

struct SHA512Context {
    private var state: [UInt64]
    private var buffer = [UInt8]()
    private var totalBytes: UInt64 = 0
    private let truncateTo: Int?

    init(iv: [UInt64], truncateTo: Int? = nil) {
        self.state = iv
        self.truncateTo = truncateTo
    }

    private static let constants: [UInt64] = [
        0x428a_2f98_d728_ae22, 0x7137_4491_23ef_65cd, 0xb5c0_fbcf_ec4d_3b2f,
        0xe9b5_dba5_8189_dbbc, 0x3956_c25b_f348_b538, 0x59f1_11f1_b605_d019,
        0x923f_82a4_af19_4f9b, 0xab1c_5ed5_da6d_8118, 0xd807_aa98_a303_0242,
        0x1283_5b01_4570_6fbe, 0x2431_85be_4ee4_b28c, 0x550c_7dc3_d5ff_b4e2,
        0x72be_5d74_f27b_896f, 0x80de_b1fe_3b16_96b1, 0x9bdc_06a7_25c7_1235,
        0xc19b_f174_cf69_2694, 0xe49b_69c1_9ef1_4ad2, 0xefbe_4786_384f_25e3,
        0x0fc1_9dc6_8b8c_d5b5, 0x240c_a1cc_77ac_9c65, 0x2de9_2c6f_592b_0275,
        0x4a74_84aa_6ea6_e483, 0x5cb0_a9dc_bd41_fbd4, 0x76f9_88da_8311_53b5,
        0x983e_5152_ee66_dfab, 0xa831_c66d_2db4_3210, 0xb003_27c8_98fb_213f,
        0xbf59_7fc7_beef_0ee4, 0xc6e0_0bf3_3da8_8fc2, 0xd5a7_9147_930a_a725,
        0x06ca_6351_e003_826f, 0x1429_2967_0a0e_6e70, 0x27b7_0a85_46d2_2ffc,
        0x2e1b_2138_5c26_c926, 0x4d2c_6dfc_5ac4_2aed, 0x5338_0d13_9d95_b3df,
        0x650a_7354_8baf_63de, 0x766a_0abb_3c77_b2a8, 0x81c2_c92e_47ed_aee6,
        0x9272_2c85_1482_353b, 0xa2bf_e8a1_4cf1_0364, 0xa81a_664b_bc42_3001,
        0xc24b_8b70_d0f8_9791, 0xc76c_51a3_0654_be30, 0xd192_e819_d6ef_5218,
        0xd699_0624_5565_a910, 0xf40e_3585_5771_202a, 0x106a_a070_32bb_d1b8,
        0x19a4_c116_b8d2_d0c8, 0x1e37_6c08_5141_ab53, 0x2748_774c_df8e_eb99,
        0x34b0_bcb5_e19b_48a8, 0x391c_0cb3_c5c9_5a63, 0x4ed8_aa4a_e341_8acb,
        0x5b9c_ca4f_7763_e373, 0x682e_6ff3_d6b2_b8a3, 0x748f_82ee_5def_b2fc,
        0x78a5_636f_4317_2f60, 0x84c8_7814_a1f0_ab72, 0x8cc7_0208_1a64_39ec,
        0x90be_fffa_2363_1e28, 0xa450_6ceb_de82_bde9, 0xbef9_a3f7_b2c6_7915,
        0xc671_78f2_e372_532b, 0xca27_3ece_ea26_619c, 0xd186_b8c7_21c0_c207,
        0xeada_7dd6_cde0_eb1e, 0xf57d_4f7f_ee6e_d178, 0x06f0_67aa_7217_6fba,
        0x0a63_7dc5_a2c8_98a6, 0x113f_9804_bef9_0dae, 0x1b71_0b35_131c_471b,
        0x28db_77f5_2304_7d84, 0x32ca_ab7b_40c7_2493, 0x3c9e_be0a_15c9_bebc,
        0x431d_67c4_9c10_0d4c, 0x4cc5_d4be_cb3e_42b6, 0x597f_299c_fc65_7e2a,
        0x5fcb_6fab_3ad6_faec, 0x6c44_198c_4a47_5817,
    ]

    mutating func update(_ bytes: [UInt8]) {
        totalBytes += UInt64(bytes.count)
        buffer.append(contentsOf: bytes)
        var offset = 0
        while buffer.count - offset >= 128 {
            process(Array(buffer[offset..<(offset + 128)]))
            offset += 128
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    mutating func finalize() -> [UInt8] {
        let bitLength = totalBytes &* 8
        var padding: [UInt8] = [0x80]
        while (totalBytes + UInt64(padding.count)) % 128 != 112 {
            padding.append(0)
        }
        for shift in stride(from: 120, through: 0, by: -8) {
            padding.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }
        // Append padding without re-counting it in totalBytes.
        buffer.append(contentsOf: padding)
        var offset = 0
        while buffer.count - offset >= 128 {
            process(Array(buffer[offset..<(offset + 128)]))
            offset += 128
        }
        buffer.removeAll(keepingCapacity: false)

        var result = [UInt8]()
        for word in state {
            for shift in stride(from: 56, through: 0, by: -8) {
                result.append(UInt8((word >> UInt64(shift)) & 0xFF))
            }
        }
        if let truncateTo { return Array(result.prefix(truncateTo)) }
        return result
    }

    private mutating func process(_ chunk: [UInt8]) {
        var w = [UInt64](repeating: 0, count: 80)
        for index in 0..<16 {
            var word: UInt64 = 0
            for byte in 0..<8 {
                word = (word << 8) | UInt64(chunk[index * 8 + byte])
            }
            w[index] = word
        }
        for index in 16..<80 {
            let s0 = w[index - 15].rotatedRight(by: 1) ^ w[index - 15].rotatedRight(by: 8)
                ^ (w[index - 15] >> 7)
            let s1 = w[index - 2].rotatedRight(by: 19) ^ w[index - 2].rotatedRight(by: 61)
                ^ (w[index - 2] >> 6)
            w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
        }

        var (a, b, c, d, e, f, g, h) = (state[0], state[1], state[2], state[3],
                                         state[4], state[5], state[6], state[7])
        for index in 0..<80 {
            let s1 = e.rotatedRight(by: 14) ^ e.rotatedRight(by: 18) ^ e.rotatedRight(by: 41)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ Self.constants[index] &+ w[index]
            let s0 = a.rotatedRight(by: 28) ^ a.rotatedRight(by: 34) ^ a.rotatedRight(by: 39)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ temp1
            d = c; c = b; b = a; a = temp1 &+ temp2
        }

        state[0] = state[0] &+ a; state[1] = state[1] &+ b
        state[2] = state[2] &+ c; state[3] = state[3] &+ d
        state[4] = state[4] &+ e; state[5] = state[5] &+ f
        state[6] = state[6] &+ g; state[7] = state[7] &+ h
    }
}

extension UInt32 {
    @inline(__always)
    func rotatedLeft(by count: UInt32) -> UInt32 {
        (self << count) | (self >> (32 - count))
    }

    @inline(__always)
    func rotatedRight(by count: UInt32) -> UInt32 {
        (self >> count) | (self << (32 - count))
    }
}

extension UInt64 {
    @inline(__always)
    func rotatedRight(by count: UInt32) -> UInt64 {
        (self >> count) | (self << (64 - count))
    }
}

/// SHA-1 (FIPS 180-4). Only for checking the signatures of old certificates; not a safe digest.
package enum SHA1 {
    package static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
        var data = message
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        let bits = UInt64(message.count) &* 8
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((bits >> UInt64(shift)) & 0xFF)) }
        var w = [UInt32](repeating: 0, count: 80)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let o = chunk + i * 4
                w[i] = UInt32(data[o]) << 24 | UInt32(data[o + 1]) << 16 | UInt32(data[o + 2]) << 8 | UInt32(data[o + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = x << 1 | x >> 31
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A82_7999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9_EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1B_BCDC
                default: f = b ^ c ^ d; k = 0xCA62_C1D6
                }
                let t = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = b << 30 | b >> 2; b = a; a = t
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
        }
        return h.flatMap { [UInt8($0 >> 24), UInt8(($0 >> 16) & 0xFF), UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] }
    }
}

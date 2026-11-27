import Foundation
import XCTest
@testable import RegletCore
import RegletHyphenation

/// The shipped hyphenation patterns (port of the .NET `HyphenationLanguagesChecks`).
final class HyphenationLanguagesChecks: XCTestCase {
    func testLoadsEveryLanguage() throws {
        XCTAssertGreaterThanOrEqual(HyphenationLanguages.available.count, 24)
        for language in HyphenationLanguages.available {
            XCTAssertGreaterThan(try HyphenationLanguages.load(language).count, 100, language)
        }
        XCTAssertTrue(try HyphenationLanguages.load("de-1996") === HyphenationLanguages.load("DE-1996"))
    }

    /// The European languages added for Reglet 1.0 (340eb72): a common long word of each is broken,
    /// also in Greek and Cyrillic.
    func testHyphenatesTheAddedLanguages() throws {
        let words = [("sk", "nemocnica"), ("lt", "kalbotyra"), ("et", "raamatukogu"), ("uk", "бібліотека"),
                     ("sl", "knjižnica"), ("el", "βιβλιοθήκη"), ("be", "бібліятэка"), ("sq", "kompjuteri"),
                     ("gl", "biblioteca"), ("bg", "библиотека"), ("eu", "liburutegia")]
        for (language, word) in words {
            let breaks = try HyphenationLanguages.load(language).breakPositions(word)
            XCTAssertFalse(breaks.isEmpty, "\(language): \(word)")
            XCTAssertTrue(breaks.allSatisfy { $0 > 0 && $0 < word.count }, "\(language): \(breaks)")
        }
    }

    /// Every position was compared against every pattern of a length (36,709 German patterns); now a
    /// position is looked up (f7ae3cc). Fewer rounds than .NET: the debug build is slower.
    func testHyphenatesQuickly() throws {
        let german = try HyphenationLanguages.load("de")
        let start = Date()
        for _ in 0..<300 {
            _ = german.breakPositions("Donaudampfschifffahrtsgesellschaftskapitän")
            _ = german.breakPositions("Rechtsschutzversicherungsgesellschaften")
            _ = german.breakPositions("Grundstücksverkehrsgenehmigungszuständigkeitsübertragungsverordnung")
        }
        _ = german.breakPositions(String(repeating: "abcdefghij", count: 2_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "hyphenation is fast")
    }

    func testResolvesNames() throws {
        XCTAssertTrue(HyphenationLanguages.isAvailable("de") && HyphenationLanguages.isAvailable("de_AT") && HyphenationLanguages.isAvailable("en"))
        XCTAssertTrue(try HyphenationLanguages.load("de-CH") === HyphenationLanguages.load("de-CH-1901"))
        XCTAssertFalse(HyphenationLanguages.isAvailable("xx"))
        XCTAssertThrowsError(try HyphenationLanguages.load("xx"))
    }

    func testHyphenatesKnownWords() throws {
        XCTAssertEqual(try HyphenationLanguages.load("en-US").breakPositions("hyphenation"), [2, 6])
        XCTAssertEqual(try HyphenationLanguages.load("de").breakPositions("Silbentrennung"), [3, 6, 10])
        XCTAssertTrue(try HyphenationLanguages.load("de").breakPositions("Donaudampfschifffahrt").contains(5))
        XCTAssertFalse(try HyphenationLanguages.load("fr").breakPositions("informatique").isEmpty)
    }
}

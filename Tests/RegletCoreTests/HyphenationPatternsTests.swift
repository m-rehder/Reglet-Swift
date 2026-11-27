import XCTest
@testable import RegletCore

/// Port of the pattern part of the .NET `HyphenationChecks` (BJ01): the Liang algorithm.
final class HyphenationPatternsTests: XCTestCase {
    /// "hy3ph" allows the break in "hy-phen".
    private let patterns = HyphenationPatterns.parse("hy3ph\n")

    /// Two patterns with the same letters both apply: the higher priority of each position wins (the
    /// even 2 forbids the break). Every non-digit belongs to a pattern, as in TeX: a hyphen or an
    /// apostrophe (Ukrainian) is not dropped (.NET 340eb72, f7ae3cc).
    func testMergesDuplicatesAndKeepsNonLetters() {
        let twice = HyphenationPatterns.parse("x2y x1y", leftMinimum: 1, rightMinimum: 1)
        XCTAssertEqual(twice.count, 2)
        XCTAssertEqual(twice.breakPositions("axyb"), [])
        XCTAssertEqual(HyphenationPatterns.parse("x1y", leftMinimum: 1, rightMinimum: 1).breakPositions("axyb"), [2])
        let hyphen = HyphenationPatterns.parse("a-1b", leftMinimum: 1, rightMinimum: 1)
        XCTAssertEqual(hyphen.breakPositions("xa-by"), [3])
        XCTAssertEqual(hyphen.breakPositions("xaby"), [], "the pattern needs its hyphen")
    }

    func testCalculatesBreakPositions() {
        XCTAssertEqual(patterns.count, 1)
        XCTAssertEqual(patterns.breakPositions("hyphen"), [2])
        XCTAssertEqual(patterns.breakPositions("cat"), [])
        XCTAssertEqual(patterns.breakPositions("HYPHEN"), [2], "Patterns match case-insensitively.")
    }

    func testAppliesToWordsAndText() {
        XCTAssertEqual(patterns.apply("hyphen"), "hy\u{00AD}phen")
        XCTAssertEqual(patterns.applyToText("a hyphen here"), "a hy\u{00AD}phen here")
        XCTAssertEqual(patterns.applyToText("hyphen"), "hy\u{00AD}phen", "A word at the end of the text.")
    }

    func testIgnoresShortWordsAndEmptyPatterns() {
        XCTAssertEqual(patterns.apply("hy"), "hy")
        XCTAssertEqual(patterns.apply(""), "")
        XCTAssertEqual(HyphenationPatterns.empty.applyToText("hyphen"), "hyphen")
    }

    func testParsesCommentsAndPriorities() {
        // % starts a comment; the higher value at a position wins, an even one forbids the break.
        let set = HyphenationPatterns.parse("% header\n1b .ach4 % hy3ph\n", leftMinimum: 1, rightMinimum: 1)
        XCTAssertEqual(set.count, 2)
        XCTAssertEqual(set.breakPositions("abab"), [1, 3])
        XCTAssertEqual(HyphenationPatterns.parse("1b 2b", leftMinimum: 1, rightMinimum: 1).breakPositions("abab"), [])
        XCTAssertEqual(HyphenationPatterns.parse(".ab1c").breakPositions("abcabcab"), [2],
                       "A pattern with a point only matches at the word border (.NET 3dd95eb).")
    }
}

import XCTest
@testable import RegletCore

final class TextRunTests: XCTestCase {
    func testDefaults() {
        let run = TextRun(text: "Hello")
        XCTAssertEqual(run.text, "Hello")
        // Tri-state (ADR-0010): nothing is set.
        XCTAssertNil(run.bold)
        XCTAssertNil(run.italic)
        XCTAssertNil(run.underline)
        XCTAssertNil(run.underlineStyle)
        XCTAssertFalse(run.isUnderlined)
        XCTAssertNil(run.strikethrough)
        XCTAssertNil(run.baseline)
        XCTAssertNil(run.color)
        XCTAssertNil(run.fontSize)
        XCTAssertNil(run.fontFamily)
        XCTAssertNil(run.hidden)
        XCTAssertNil(run.characterStyleName)
    }

    func testIsUnderlined() throws {
        XCTAssertFalse(TextRun(text: "a").isUnderlined)
        XCTAssertTrue(try TextRun(text: "a", underline: true).isUnderlined)
        XCTAssertTrue(try TextRun(text: "a", underlineStyle: .double).isUnderlined)
        XCTAssertTrue(
            try TextRun(text: "a", underline: true, underlineStyle: .dashed).isUnderlined
        )
        // An explicit style wins over the shorthand.
        XCTAssertFalse(try TextRun(text: "a", underline: true, underlineStyle: TextUnderlineStyle.none).isUnderlined)
    }

    func testInvalidKerningThrows() {
        XCTAssertThrowsError(try TextRun(text: "a", kerning: try Length(points: -1)))
    }

    func testInvalidHorizontalScalingThrows() {
        XCTAssertThrowsError(try TextRun(text: "a", horizontalScaling: 0))
        XCTAssertThrowsError(try TextRun(text: "a", horizontalScaling: -5))
        XCTAssertThrowsError(try TextRun(text: "a", horizontalScaling: .nan))
        XCTAssertThrowsError(try TextRun(text: "a", horizontalScaling: .infinity))
        XCTAssertNoThrow(try TextRun(text: "a", horizontalScaling: 50))
    }

    func testInvalidFontSizeThrows() {
        XCTAssertThrowsError(try TextRun(text: "a", fontSize: try Length(points: 0)))
        XCTAssertThrowsError(try TextRun(text: "a", fontSize: try Length(points: -4)))
        XCTAssertNoThrow(try TextRun(text: "a", fontSize: try Length(points: 10)))
    }

    func testWhitespaceFontFamilyThrows() {
        XCTAssertThrowsError(try TextRun(text: "a", fontFamily: "   "))
        XCTAssertNoThrow(try TextRun(text: "a", fontFamily: "Arial"))
        XCTAssertNoThrow(TextRun(text: "a"))
    }
}

final class ParagraphStyleTests: XCTestCase {
    func testDefaults() {
        let style = ParagraphStyle.default
        // Tri-state (ADR-0012 to ADR-0018): nothing is set.
        XCTAssertNil(style.styleName)
        XCTAssertNil(style.alignment)
        XCTAssertNil(style.spaceBefore)
        XCTAssertNil(style.spaceAfter)
        XCTAssertNil(style.lineSpacing)
        XCTAssertNil(style.keepWithNext)
        XCTAssertNil(style.keepTogether)
        XCTAssertNil(style.pageBreakBefore)
        XCTAssertNil(style.tabStops)
        XCTAssertNil(style.rightToLeft)
        XCTAssertNil(style.bold)
        XCTAssertNil(style.fontFamily)
    }

    func testNegativeSpacingThrows() {
        XCTAssertThrowsError(try ParagraphStyle(spaceBefore: try Length(points: -1)))
        XCTAssertThrowsError(try ParagraphStyle(spaceAfter: try Length(points: -1)))
    }

    func testWithFunctions() throws {
        var style = ParagraphStyle.default
        style = style.with(alignment: .center)
        XCTAssertEqual(style.alignment, .center)
        XCTAssertNil(style.spaceBefore)

        style = style.with(styleName: "MyStyle")
        XCTAssertEqual(style.styleName, "MyStyle")

        XCTAssertThrowsError(try style.with(spaceBefore: Length(points: -2)))
        XCTAssertThrowsError(try style.with(spaceAfter: Length(points: -2)))

        style = try style.with(spaceAfter: Length(points: 8))
        XCTAssertEqual(style.spaceAfter?.points, 8)
        // An explicit 0 is kept apart from "not set".
        style = try style.with(spaceAfter: .zero)
        XCTAssertEqual(style.spaceAfter, .zero)
    }

    func testAllAttributes() throws {
        let lineSpacing = try LineSpacing.multiple(1.5)
        let style = try ParagraphStyle(
            styleName: "X", alignment: .right,
            spaceBefore: .init(points: 1), spaceAfter: .init(points: 2),
            leftIndent: .init(points: 3), rightIndent: .init(points: 4),
            firstLineIndent: .init(points: -5),
            lineSpacing: lineSpacing,
            borders: .all(try ParagraphBorder()),
            background: .white,
            keepWithNext: true, keepTogether: true, pageBreakBefore: true,
            tabStops: [try TabStop(position: .init(points: 36))],
            rightToLeft: true
        )
        XCTAssertEqual((style.firstLineIndent ?? .zero).points, -5)
        XCTAssertEqual(style.lineSpacing?.factor, 1.5)
        XCTAssertTrue(style.borders?.top != nil)
        XCTAssertEqual(style.tabStops?.count, 1)
    }
}

final class LineSpacingTests: XCTestCase {
    func testMultiple() throws {
        let spacing = try LineSpacing.multiple(1.5)
        XCTAssertEqual(spacing.rule, .multiple)
        XCTAssertEqual(spacing.factor, 1.5)
    }

    func testAtLeast() throws {
        let spacing = try LineSpacing.atLeast(Length(points: 20))
        XCTAssertEqual(spacing.rule, .atLeast)
        XCTAssertEqual(spacing.height.points, 20)
    }

    func testExactly() throws {
        let spacing = try LineSpacing.exactly(Length(points: 20))
        XCTAssertEqual(spacing.rule, .exactly)
        XCTAssertEqual(spacing.height.points, 20)
    }

    func testInvalidThrows() {
        XCTAssertThrowsError(try LineSpacing.multiple(0))
        XCTAssertThrowsError(try LineSpacing.multiple(-1))
        XCTAssertThrowsError(try LineSpacing.multiple(.nan))
        XCTAssertThrowsError(try LineSpacing.multiple(.infinity))
        XCTAssertThrowsError(try LineSpacing.atLeast(Length(points: 0)))
        XCTAssertThrowsError(try LineSpacing.exactly(Length(points: -3)))
    }
}

final class BorderTests: XCTestCase {
    func testDefaults() throws {
        let border = try ParagraphBorder()
        XCTAssertEqual(border.style, .single)
        XCTAssertEqual(border.width.points, 0.5)
        XCTAssertEqual(border.color, .black)
    }

    func testZeroWidthThrows() {
        XCTAssertThrowsError(try ParagraphBorder(width: try Length(points: 0)))
    }

    func testBordersAll() throws {
        let border = try ParagraphBorder()
        let borders = ParagraphBorders.all(border)
        XCTAssertEqual(borders.top, border)
        XCTAssertEqual(borders.right, border)
        XCTAssertEqual(borders.bottom, border)
        XCTAssertEqual(borders.left, border)
    }
}

final class TabStopTests: XCTestCase {
    func testDefaults() throws {
        let stop = try TabStop(position: Length(points: 36))
        XCTAssertEqual(stop.alignment, .left)
        XCTAssertEqual(stop.leader, .none)
    }

    func testNegativePositionThrows() {
        XCTAssertThrowsError(try TabStop(position: try Length(points: -1)))
    }
}
/// Port of the precedence rules of the .NET `RunFormatResolver` (ADR-0010).
final class RunFormatResolverTests: XCTestCase {
    func testRunBeatsCharacterStyleBeatsParagraphStyle() throws {
        let paragraph = try ParagraphStyle(bold: true, italic: true, underline: true, textColor: Color.black, fontFamily: "P")
        let character = try CharacterStyle(name: "C", italic: false, fontFamily: "C")
        let run = try TextRun(text: "x", fontFamily: "R", characterStyleName: "C")
        let resolved = RunFormatResolver.resolve(run, paragraphStyle: paragraph, characterStyle: character)
        XCTAssertEqual(resolved.bold, true, "inherited from the paragraph style")
        XCTAssertEqual(resolved.italic, false, "an explicit off of the character style wins")
        XCTAssertEqual(resolved.underlineStyle, TextUnderlineStyle.single, "the shorthand becomes a single underline")
        XCTAssertEqual(resolved.fontFamily, "R", "the run itself wins")
        XCTAssertEqual(resolved.color, Color.black)
        XCTAssertEqual(resolved.characterStyleName, "C")
    }

    func testUnsetValuesResolveToTheRootDefaults() {
        let resolved = RunFormatResolver.resolve(TextRun(text: "x"), paragraphStyle: nil, characterStyle: nil)
        XCTAssertEqual(resolved.bold, false)
        XCTAssertEqual(resolved.underlineStyle, TextUnderlineStyle.none)
        XCTAssertEqual(resolved.strikethrough, TextStrikethrough.none)
        XCTAssertEqual(resolved.baseline, .normal)
        XCTAssertNil(resolved.fontFamily)
    }

    func testFindsCharacterStylesByExactName() throws {
        let styles = [try CharacterStyle(name: "Strong", bold: true)]
        XCTAssertEqual(RunFormatResolver.find(styles, "Strong")?.bold, true)
        XCTAssertNil(RunFormatResolver.find(styles, "strong"))
        XCTAssertNil(RunFormatResolver.find(styles, nil))
        XCTAssertThrowsError(try CharacterStyle(name: ""))
    }
}

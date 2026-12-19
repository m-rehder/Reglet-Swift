import Foundation
import XCTest
import RegletCore
@testable import RegletFonts

final class FontFaceTests: XCTestCase {
    func testReadsFaceInformation() throws {
        let face = try FontFace.load(
            SyntheticFont.build(family: "Probe Sans", style: "Bold Italic", weight: 700, fsSelection: 0x21))
        XCTAssertEqual(face.familyName, "Probe Sans")
        XCTAssertEqual(face.styleName, "Bold Italic")
        XCTAssertEqual(face.postScriptName, "ProbeSans-BoldItalic")
        XCTAssertEqual(face.weight, 700)
        XCTAssertTrue(face.isBold)
        XCTAssertTrue(face.isItalic)
        XCTAssertEqual(face.glyphCount, SyntheticFont.glyphCount)
        XCTAssertEqual(face.description, "Probe Sans Bold Italic")
    }

    func testDefaultsWithoutOs2Table() throws {
        let face = try FontFace.load(SyntheticFont.build(family: "Plain", style: "Regular", withOs2: false))
        XCTAssertEqual(face.weight, 400)
        XCTAssertFalse(face.isBold)
        XCTAssertFalse(face.isItalic)
        XCTAssertEqual(face.embedding, .installable)
        XCTAssertTrue(face.canEmbed)
        XCTAssertTrue(face.allowsSubsetting)
    }

    func testMapsEmbeddingPermissions() throws {
        func face(_ fsType: UInt16) throws -> FontFace {
            try FontFace.load(SyntheticFont.build(family: "P", style: "Regular", fsType: fsType))
        }
        XCTAssertEqual(try face(0x0002).embedding, .restricted)
        XCTAssertFalse(try face(0x0002).canEmbed)
        XCTAssertEqual(try face(0x0004).embedding, .previewAndPrint)
        XCTAssertEqual(try face(0x0008).embedding, .editable)
        XCTAssertEqual(try face(0x0006).embedding, .previewAndPrint)
        XCTAssertFalse(try face(0x0100).allowsSubsetting)
        XCTAssertFalse(try face(0x0200).canEmbed)
    }

    func testReportsCharacterCoverage() throws {
        let face = try FontFace.load(SyntheticFont.build(family: "P", style: "Regular"))
        XCTAssertTrue(face.supports(Int(UInt8(ascii: "A"))))
        XCTAssertFalse(face.supports(Int(UInt8(ascii: "a"))))
        XCTAssertTrue(face.canRender("ABBA"))
        XCTAssertEqual(face.missingCodePoints("AaBaä"), [Int(UInt8(ascii: "a")), 0xE4])
    }

    func testRejectsUnsupportedAndBrokenFiles() {
        XCTAssertThrowsError(try FontFace.load(SyntheticFont.withVersion(0x4F54_544F))) { error in
            guard case RegletError.unsupported = error else {
                return XCTFail("expected unsupported, got \(error)")
            }
        }
        XCTAssertThrowsError(try FontFace.load([UInt8](repeating: 0, count: 40))) { error in
            guard case RegletError.font = error else {
                return XCTFail("expected font error, got \(error)")
            }
        }
        XCTAssertThrowsError(
            try FontFace.loadFile(FileManager.default.temporaryDirectory
                .appendingPathComponent("reglet-missing-\(UUID().uuidString).ttf").path))
        XCTAssertThrowsError(
            try FontFace.load(SyntheticFont.build(family: "P", style: "Regular", os2Length: 40)))
    }

    func testCopiesInputBytes() throws {
        var data = SyntheticFont.build(family: "Copy", style: "Regular")
        let face = try FontFace.load(data)
        for index in data.indices { data[index] = 0 }
        XCTAssertEqual(face.familyName, "Copy")
        XCTAssertTrue(face.supports(Int(UInt8(ascii: "A"))))
    }

    func testLoadsRealSystemFont() throws {
        let candidates = [
            "/System/Library/Fonts/Geneva.ttf",
            "/System/Library/Fonts/Monaco.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ]
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw XCTSkip("No real TrueType font available for a smoke test.")
        }
        let face = try FontFace.loadFile(path)
        XCTAssertGreaterThan(face.glyphCount, 0)
        XCTAssertTrue(face.supports(Int(UInt8(ascii: "A"))))
        XCTAssertFalse(face.familyName.isEmpty)
    }
}

final class FontCollectionTests: XCTestCase {
    private func regular(_ family: String) throws -> FontFace {
        try FontFace.load(SyntheticFont.build(family: family, style: "Regular"))
    }

    private func bold(_ family: String) throws -> FontFace {
        try FontFace.load(SyntheticFont.build(family: family, style: "Bold", weight: 700, fsSelection: 0x20))
    }

    func testImmutableAndCaseInsensitive() throws {
        let face = try regular("Probe")
        let one = try FontCollection.empty.add(face)
        let two = try one.addDefault(face)

        XCTAssertEqual(FontCollection.empty.count, 0)
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(two.count, 2)
        XCTAssertTrue(one.contains("PROBE"))
        XCTAssertTrue(one.match("probe", bold: false, italic: false)?.face === face)
        XCTAssertTrue(two.match(nil, bold: false, italic: false)?.face === face)
        XCTAssertNil(one.match("Other", bold: false, italic: false))
    }

    func testRejectsDuplicateSlot() throws {
        let face = try regular("Probe")
        let collection = try FontCollection.empty.add(face)
        XCTAssertThrowsError(try collection.add(try regular("Probe")))
        let extended = try collection.add("Probe", face, bold: true, italic: false)
        XCTAssertEqual(extended.faces("Probe").count, 2)
    }

    func testMatchesVariantsWithFallback() throws {
        let regularFace = try regular("Probe")
        let boldFace = try bold("Probe")
        let collection = try FontCollection.empty.add(regularFace).add(boldFace)

        XCTAssertTrue(collection.match("Probe", bold: true, italic: false)?.face === boldFace)
        let boldItalic = try XCTUnwrap(collection.match("Probe", bold: true, italic: true))
        XCTAssertTrue(boldItalic.face === boldFace)
        XCTAssertFalse(boldItalic.syntheticBold)
        XCTAssertTrue(boldItalic.syntheticItalic)
        let italicOnly = try XCTUnwrap(collection.match("Probe", bold: false, italic: true))
        XCTAssertTrue(italicOnly.face === regularFace)
        XCTAssertTrue(italicOnly.syntheticItalic)

        let boldOnly = try FontCollection.empty.add(boldFace)
        XCTAssertTrue(boldOnly.match("Probe", bold: false, italic: false)?.face === boldFace)
    }

    func testLoadsDirectoryDeterministically() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-fonts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data(SyntheticFont.build(family: "Dir", style: "Bold", weight: 700, fsSelection: 0x20))
            .write(to: directory.appendingPathComponent("b-bold.ttf"))
        try Data(SyntheticFont.build(family: "Dir", style: "Regular"))
            .write(to: directory.appendingPathComponent("a-regular.ttf"))
        try Data("no font".utf8).write(to: directory.appendingPathComponent("readme.txt"))

        let collection = try FontCollection.fromDirectory(directory.path)
        XCTAssertEqual(collection.count, 2)
        XCTAssertEqual(collection.familyNames, ["Dir"])
        XCTAssertEqual(collection.faces("Dir").map(\.styleName), ["Regular", "Bold"])

        // Light, Condensed and Regular all claim "normal" (as in a macOS .ttc): the directory still loads, and the
        // weight closest to 400 with a plain style name wins, not the first file. The same for bold.
        try Data(SyntheticFont.build(family: "Dir", style: "Light", weight: 300))
            .write(to: directory.appendingPathComponent("0-light.ttf"))
        try Data(SyntheticFont.build(family: "Dir", style: "Condensed", weight: 400))
            .write(to: directory.appendingPathComponent("1-condensed.ttf"))
        try Data(SyntheticFont.build(family: "Dir", style: "Semibold", weight: 600, fsSelection: 0x20))
            .write(to: directory.appendingPathComponent("2-semibold.ttf"))
        let crowded = try FontCollection.fromDirectory(directory.path)
        XCTAssertEqual(crowded.faces("Dir").map(\.styleName), ["Regular", "Bold"])

        // A corrupted file and a CFF font (as in every macOS font directory) are skipped, the others stay.
        try Data([1, 2, 3, 4]).write(to: directory.appendingPathComponent("3-broken.ttf"))
        try Data(Array("OTTO".utf8) + [UInt8](repeating: 0, count: 8)).write(to: directory.appendingPathComponent("4-cff.ttf"))
        let skipped = try FontCollection.fromDirectory(directory.path)
        XCTAssertEqual(skipped.faces("Dir").map(\.styleName), ["Regular", "Bold"])

        // Audit 6, nit: when no font file can be read at all (no permission), that is an error, not an empty collection.
        let locked = directory.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let file = locked.appendingPathComponent("a.ttf")
        try Data(SyntheticFont.build(family: "Locked", style: "Regular")).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        if (try? Data(contentsOf: file)) == nil {
            XCTAssertThrowsError(try FontCollection.fromDirectory(locked.path), "a directory whose fonts cannot be read is an error")
        }
    }

    /// Every installed font stayed in memory, about a gigabyte on macOS: its data is now read when it is needed.
    func testInstalledFontsAreReadWhenNeeded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-installed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let one = SyntheticFont.build(family: "One", style: "Regular")
        try Data(one).write(to: directory.appendingPathComponent("one.ttf"))
        try Data(SyntheticFont.build(family: "Two", style: "Regular")).write(to: directory.appendingPathComponent("two.ttf"))
        try Data([1, 2, 3, 4]).write(to: directory.appendingPathComponent("broken.ttf"))

        let installed = try FontCollection.fromDirectories([directory.path])
        let chosen = try FontCollection.fromDirectory(directory.path)
        XCTAssertEqual(installed.familyNames.sorted(), ["One", "Two"])
        XCTAssertTrue(try XCTUnwrap(installed.faces("Two").first).info.rawData.isEmpty, "listing keeps no data")
        let used = try XCTUnwrap(installed.faces("One").first)
        XCTAssertEqual(try used.rawData, one, "an installed font gives its file")

        // A font in use and those of a given directory stay; an installed font that went is an error, not a crash.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("one.ttf"))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("two.ttf"))
        XCTAssertEqual(try used.rawData, one)
        XCTAssertNoThrow(try XCTUnwrap(chosen.faces("Two").first).rawData)
        let gone = try XCTUnwrap(installed.faces("Two").first)
        XCTAssertThrowsError(try gone.rawData)
        XCTAssertFalse(gone.supports(65))
    }
}

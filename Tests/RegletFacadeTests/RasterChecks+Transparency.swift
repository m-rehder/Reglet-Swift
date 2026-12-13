import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
@testable import RegletPdf

/// Transparency on PDF pages as PNG (ADR-0053 phase 7c, third step), port of the .NET `RasterChecks.Transparency`: the
/// sixteen blend modes, soft masks in the graphics state and transparency groups; hostile groups and masks; with
/// `REGLET_PDFTOPPM`, pages of each compared with poppler.
extension RasterChecks {
    private static let blendStates = "/ExtGState << /M << /BM /Multiply >> /S << /BM /Screen >> /D << /BM /Difference >> /L << /BM /Luminosity >> /U << /BM [/Unknown /Darken] >> /H << /ca 0.5 >> >>"
    private static let maskGroup = "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceRGB /I true >>"

    /// A 0.5 grey drawn in each mode over 0.8 grey (204): Splash's integer formulas.
    func testBlendModesPaint() throws {
        let page = try draw("0.8 g 0 0 100 100 re f 0.5 g q /M gs 0 0 20 100 re f Q q /S gs 20 0 20 100 re f Q q /D gs 40 0 20 100 re f Q q /U gs 60 0 20 100 re f Q q /M gs 80 50 20 50 re f Q",
                            "/Resources << \(Self.blendStates) >>")
        XCTAssertTrue(page.has(10, 50, 102, 102, 102, 0) && page.has(30, 50, 230, 230, 230, 0) && page.has(50, 50, 76, 76, 76, 0) && page.has(70, 50, 128, 128, 128, 0), "multiply, screen, difference and an array's first known mode")

        // Over nothing (the page is transparent there) a blend mode paints the colour itself.
        XCTAssertTrue(try draw("0.5 g /M gs 0 0 50 100 re f", "/Resources << \(Self.blendStates) >>").has(25, 50, 128, 128, 128, 0), "a blend mode over nothing")

        // Luminosity: the backdrop's hue with the source's luminosity.
        let luminosity = try draw("1 0 0 rg 0 0 100 100 re f 0.5 g /L gs 0 0 100 100 re f", "/Resources << \(Self.blendStates) >>")
        XCTAssertTrue(luminosity.has(50, 50, 255, 74, 74, 0), "the luminosity mode")
        XCTAssertTrue(luminosity.image.warnings.isEmpty, "blend modes are drawn without a warning")
    }

    func testSoftMasksPaint() throws {
        // A luminosity mask whose group paints its left half white on a black backdrop: red shows only there.
        let resources = "/Resources << /ExtGState << /G 5 0 R >> >>"
        let luminosity = try draw("/G gs 1 0 0 rg 0 0 100 100 re f", resources, ["<< /SMask << /S /Luminosity /G 6 0 R >> >>", stream("1 g 0 0 50 100 re f", Self.maskGroup)])
        XCTAssertTrue(luminosity.has(25, 50, 255, 0, 0, 0) && luminosity.has(75, 50, 255, 255, 255, 0), "a luminosity soft mask")

        // The same with a white backdrop and a transfer function that inverts it.
        let inverted = try draw("/G gs 1 0 0 rg 0 0 100 100 re f", resources,
                                ["<< /SMask << /S /Luminosity /G 6 0 R /BC [1 1 1] /TR << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >> >> >>", stream("0 g 0 0 50 100 re f", Self.maskGroup)])
        XCTAssertTrue(inverted.has(25, 50, 255, 0, 0, 0) && inverted.has(75, 50, 255, 255, 255, 0), "a backdrop colour and a transfer function")

        // An alpha mask: the group's opacity (0.5) becomes the mask; outside its box the backdrop's grey (black: none).
        let alpha = try draw("/G gs 0 0 1 rg 0 0 100 100 re f", resources,
                             ["<< /SMask << /S /Alpha /G 6 0 R >> >>", stream("/H gs 0 g 0 0 100 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 100 50] /Group << /S /Transparency /I true >> /Resources << /ExtGState << /H << /ca 0.5 >> >> >>")])
        XCTAssertTrue(alpha.has(50, 75, 127, 127, 255, 1) && alpha.has(50, 25, 255, 255, 255, 0), "an alpha soft mask within its box")

        // q and Q keep the mask with the state.
        let cleared = try draw("q /G gs Q 1 0 0 rg 0 0 100 100 re f", resources, ["<< /SMask << /S /Luminosity /G 6 0 R >> >>", stream("1 g 0 0 50 100 re f", Self.maskGroup)])
        XCTAssertTrue(cleared.has(75, 50, 255, 0, 0, 0), "a soft mask restored away by Q")
    }

    func testGroupsPaint() throws {
        // Two overlapping black squares in a group drawn at half opacity: the overlap no darker (one alpha for the group).
        let forms = "/Resources << /XObject << /F 5 0 R >> /ExtGState << /H << /ca 0.5 >> /M << /BM /Multiply >> >> >>"
        let squares = "0 g 10 10 50 50 re f 40 40 50 50 re f"
        let group = try draw("/H gs /F Do", forms, [stream(squares, "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>")])
        XCTAssertTrue(group.has(20, 80, 127, 127, 127, 1) && group.has(50, 50, 127, 127, 127, 1) && group.has(95, 5, 255, 255, 255, 0), "a group's opacity applied once")
        let direct = try draw("/H gs /F Do", forms, [stream(squares, "/Type /XObject /Subtype /Form /BBox [0 0 100 100]")])
        XCTAssertTrue(direct.has(50, 50, 63, 63, 63, 1), "a form that is no group: each square at half opacity")

        // A non-isolated group sees what lies under it: multiply inside it darkens the page's red; an isolated one does not.
        let resources = "/Resources << /ExtGState << /M << /BM /Multiply >> >> >>"
        let nonIsolated = try draw("1 0 0 rg 0 0 100 100 re f 0.5 g /F Do", forms.replacingOccurrences(of: "/ca 0.5", with: "/ca 1"),
                                   [stream("/M gs 0.5 g 20 20 60 60 re f", "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >> \(resources)")])
        XCTAssertTrue(nonIsolated.has(50, 50, 128, 0, 0, 1), "a non-isolated group's blend mode over the page")
        let isolated = try draw("1 0 0 rg 0 0 100 100 re f /H gs /F Do", forms,
                                [stream("1 g 0 0 100 100 re f /M gs 0.5 g 20 20 60 60 re f", "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true >> \(resources)")])
        XCTAssertTrue(isolated.has(50, 50, 191, 64, 64, 1), "an isolated group: its own white under the multiply, then laid on at half opacity")
    }

    /// Knockout groups: each element replaces what the group drew before it, and blends with what lies under the group.
    func testKnockoutPaint() throws {
        // Red, then blue over it, both at half opacity: where they overlap only the blue shows, over white.
        let squares = "/H gs 1 0 0 rg 10 10 50 50 re f 0 0 1 rg 40 40 50 50 re f"
        let states = "/ExtGState << /H << /ca 0.5 >> /M << /BM /Multiply >> >>"
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 100 100]"
        let isolated = try draw("/F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                                [stream(squares, "\(form) /Group << /S /Transparency /I true /K true >> /Resources << \(states) >>")])
        XCTAssertTrue(isolated.has(50, 50, 127, 127, 255, 1) && isolated.has(20, 80, 255, 127, 127, 1), "an isolated knockout group: the blue alone where they overlap")
        XCTAssertTrue(isolated.image.warnings.isEmpty, "knockout groups are drawn without a warning")
        let ordinary = try draw("/F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                                [stream(squares, "\(form) /Group << /S /Transparency /I true >> /Resources << \(states) >>")])
        XCTAssertTrue(ordinary.has(50, 50, 127, 63, 191, 1), "without knockout the red shows through the blue")

        // A transparent shape knocks out too: the blue at opacity 0 clears the red under it.
        let cleared = try draw("/F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                               [stream("1 0 0 rg 10 10 50 50 re f /Z gs 0 0 1 rg 40 40 50 50 re f", "\(form) /Group << /S /Transparency /I true /K true >> /Resources << /ExtGState << /Z << /ca 0 >> >> >>")])
        XCTAssertTrue(cleared.has(50, 50, 255, 255, 255, 0) && cleared.has(20, 80, 255, 0, 0, 0), "a transparent shape in a knockout group clears")

        // Non-isolated, multiply: the blue blends with the grey under the group, not with the red before it.
        let blended = try draw("0.5 g 0 0 100 100 re f /F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                               [stream("/M gs 1 0 0 rg 10 10 50 50 re f 0 0 1 rg 40 40 50 50 re f", "\(form) /Group << /S /Transparency /K true >> /Resources << \(states) >>")])
        XCTAssertTrue(blended.has(50, 50, 0, 0, 128, 1) && blended.has(20, 80, 128, 0, 0, 1) && blended.has(95, 5, 128, 128, 128, 1), "a non-isolated knockout group blends with its backdrop")
    }

    func testHostileTransparency() throws {
        // The work limit is lowered in the Debug build, which is many times slower.
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 10_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }

        let group = stream("0 g 0 0 1000 1000 re f", "/Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Group << /S /Transparency /I true >>")
        try timed(page(String(repeating: "/F Do ", count: 100_000), "/Resources << /XObject << /F 5 0 R >> >>", [group]), "100,000 page-sized groups")
        try timed(page("0.5 g 0 0 100 100 re f " + String(repeating: "/F Do ", count: 100_000), "/Resources << /XObject << /F 5 0 R >> >>",
                       [group.replacingOccurrences(of: "/I true", with: "/K true")]), "100,000 page-sized knockout groups")
        let masks = String(repeating: "/G gs ", count: 100_000) + "0 0 100 100 re f"
        try timed(page(masks, "/Resources << /ExtGState << /G 5 0 R >> >>",
                       ["<< /SMask << /S /Luminosity /G 6 0 R >> >>", stream("1 g 0 0 50 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Group << /S /Transparency /I true >>")]), "a soft mask set 100,000 times")
        try timed(page(masks, "/Resources << /ExtGState << /G 5 0 R >> >>",
                       ["<< /SMask << /S /Luminosity /G 6 0 R >> >>", stream("1 g 0 0 50 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Group << /S /Transparency >>")]), "a non-isolated soft mask set 100,000 times")

        // A mask whose group sets masks ten times each, sixteen deep; groups nested sixteen deep.
        try timed(page("/G gs 0 0 100 100 re f", "/Resources << /ExtGState << /G 5 0 R >> >>",
                       ["<< /SMask << /S /Alpha /G 6 0 R >> >>", stream(String(repeating: "/G gs 0 0 10 10 re f ", count: 10), "/Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Group << /S /Transparency >> /Resources << /ExtGState << /G 5 0 R >> >>")]), "a soft mask drawn within itself")
        try timed(page("/F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                       [stream("/F Do /F Do 0 0 10 10 re f", "/Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Group << /S /Transparency /I true >> /Resources << /XObject << /F 5 0 R >> >>")]), "groups nested within themselves")

        // Damaged soft masks and groups draw what they can: no group stream, a mask that is a number, a group without a box.
        for mask in ["<< /SMask << /S /Luminosity /G 99 0 R >> >>", "<< /SMask 7 >>", "<< /SMask << /S /Alpha /G 6 0 R >> >>"] {
            let picture = try draw("/G gs 1 0 0 rg 0 0 100 100 re f", "/Resources << /ExtGState << /G 5 0 R >> >>", [mask, stream("0 g 0 0 10 10 re f", "/Type /XObject /Subtype /Form /Group << /S /Transparency >>")])
            XCTAssertTrue(picture.has(50, 50, 255, 0, 0, 0), "a damaged soft mask is not applied: \(mask)")
        }

        // Seventy masks that hide everything, then one that shows everything: masks are not held against the page's memory.
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>"
        let many = try draw(String(repeating: "/G gs ", count: 70) + "/Z gs 1 0 0 rg 0 0 100 100 re f", "/Resources << /ExtGState << /G 5 0 R /Z 7 0 R >> >>",
                            ["<< /SMask << /S /Alpha /G 6 0 R >> >>", stream("", form), "<< /SMask << /S /Alpha /G 8 0 R >> >>", stream("0 g 0 0 100 100 re f", form)])
        XCTAssertTrue(many.has(50, 50, 255, 0, 0, 0), "the last of 71 soft masks applies")

        // A long /BM array costs its names once; a mask drawn under many matrices is kept 16 times at most.
        try timed(page(String(repeating: "/B gs ", count: 100_000), "/Resources << /ExtGState << /B << /BM [" + String(repeating: "/X ", count: 200_000) + "] >> >> >>"), "a blend mode array of 200,000 names")
        try timed(page(String(repeating: "1 0 0 1 0.001 0 cm /G gs ", count: 2000) + String(repeating: "/G gs ", count: 300_000), "/Resources << /ExtGState << /G 5 0 R >> >>",
                       ["<< /SMask << /S /Luminosity /G 6 0 R >> >>", stream("1 g 0 0 5 5 re f", "/Type /XObject /Subtype /Form /BBox [0 0 10 10] /Group << /S /Transparency /I true >>")]), "a soft mask under 2,000 matrices, then set 300,000 times")

        let huge = try draw("/H gs /F Do", "/Resources << /XObject << /F 5 0 R >> /ExtGState << /H << /ca 0.5 >> >> >>",
                            [stream("0 g 0 0 100 100 re f", "/Type /XObject /Subtype /Form /BBox [-1000000000000 -1000000000000 1000000000000 1000000000000] /Group << /S /Transparency >>")])
        XCTAssertTrue(huge.has(50, 50, 127, 127, 127, 1), "a group with a huge box")
    }
}

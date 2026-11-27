import Foundation
import XCTest

/// Documentation gate of milestone G (phase 29): the shipped documentation set
/// exists and stays consistent with the package (zero-dependency manifest and
/// `Package.swift`).
final class DocumentationChecks: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // RegletFacadeTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repository root
    }

    private func contents(_ relativePath: String) throws -> String {
        try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testDocumentationSetExists() throws {
        let required = [
            "README.md",
            "LICENSE",
            "ZERO-DEPENDENCY.md",
            "CONTRIBUTING.md",
            "SECURITY.md",
            "docs/feature-matrix.md",
            "docs/versioning.md",
            "docs/release-notes.md",
            "build/zero-dependency.json",
            "build/check-zero-dependency.sh",
            "build/run-examples.sh",
            "build/run-benchmarks.sh",
            "build/benchmarks.txt",
            "build/api-surface.sh",
            "build/api-surface.txt",
            "build/cross-parity.sh",
            "build/release.sh",
            "build/release-notes.sh",
            "build/set-version.sh",
            "build/checksums.sh",
        ]
        for path in required {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent(path).path),
                "missing documentation file: \(path)")
        }
    }

    func testReadmeDocumentsTheProducts() throws {
        let readme = try contents("README.md")
        for product in [
            "Reglet", "RegletCore", "RegletFonts",
            "RegletOdt", "RegletDocx", "RegletPdf",
        ] {
            XCTAssertTrue(readme.contains(product), "README should mention \(product)")
        }
        XCTAssertTrue(readme.contains("swift run MinimalExample"), "README should document the examples")
    }

    func testLicenseIsMit() throws {
        XCTAssertTrue(try contents("LICENSE").hasPrefix("MIT License"))
    }

    func testZeroDependencyManifestMatchesSources() throws {
        let json = try contents("build/zero-dependency.json")
        let data = Data(json.utf8)
        let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let declared = Set((manifest?["shippedTargets"] as? [String]) ?? [])

        let sources = repositoryRoot.appendingPathComponent("Sources")
        let actual = Set(
            try FileManager.default.contentsOfDirectory(atPath: sources.path)
                .filter { name in
                    var isDirectory: ObjCBool = false
                    FileManager.default.fileExists(
                        atPath: sources.appendingPathComponent(name).path, isDirectory: &isDirectory)
                    return isDirectory.boolValue
                }
                .map { "Sources/\($0)" })

        XCTAssertEqual(declared, actual, "zero-dependency manifest and Sources/ differ")
    }

    func testPackageDeclaresNoExternalDependency() throws {
        let package = try contents("Package.swift")
        XCTAssertFalse(
            package.contains(".package(url:") || package.contains(".package(path:"),
            "the package must stay dependency-free")
        XCTAssertFalse(package.contains(".binaryTarget("), "no binary targets are allowed")
    }

    func testApiSurfaceBaselineExists() throws {
        let baseline = try contents("build/api-surface.txt")
        let lines = baseline.split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 100, "the API surface baseline should list all symbols")
        XCTAssertTrue(
            lines.contains { $0.contains("Reglet: enum DocumentWriter") },
            "the baseline should contain the facade's DocumentWriter")
        XCTAssertTrue(
            lines.contains { $0.contains("RegletCore: class PortableDocument") },
            "the baseline should contain the core model")
        // Sorted and deduplicated contract.
        let sorted = lines.sorted()
        XCTAssertEqual(lines.map { String($0) }, sorted.map { String($0) }, "the baseline must be sorted")
        XCTAssertEqual(Set(lines).count, lines.count, "the baseline must be deduplicated")
    }

    func testBenchmarkThresholdsCoverScenarios() throws {
        let thresholds = try contents("build/benchmarks.txt")
        for scenario in [
            "pdf-1000-pages", "pdf-10000-pages", "docx-10000-bloecke",
            "odt-10000-bloecke", "pdf-large-image", "parallel-8x1000-pages",
        ] {
            XCTAssertTrue(thresholds.contains(scenario), "missing benchmark threshold: \(scenario)")
        }
    }

    func testCrossParityHelpersExist() throws {
        for path in [
            "tools/ParityWriter/main.swift",
            "tools/parity/DotNetReference.cs",
            "tools/parity/P.csproj.template",
            "build/parity_compare.py",
        ] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent(path).path),
                "missing parity helper: \(path)")
        }
    }
}

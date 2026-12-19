// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "reglet-swift",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "Reglet", targets: ["Reglet"]),
        .library(name: "RegletCore", targets: ["RegletCore"]),
        .library(name: "RegletFonts", targets: ["RegletFonts"]),
        .library(name: "RegletOdt", targets: ["RegletOdt"]),
        .library(name: "RegletDocx", targets: ["RegletDocx"]),
        .library(name: "RegletPdf", targets: ["RegletPdf"]),
        .library(name: "RegletHtml", targets: ["RegletHtml"]),
        .library(name: "RegletMarkdown", targets: ["RegletMarkdown"]),
        .library(name: "RegletRtf", targets: ["RegletRtf"]),
        .library(name: "RegletDoc", targets: ["RegletDoc"]),
        .library(name: "RegletImaging", targets: ["RegletImaging"]),
        .library(name: "RegletCss", targets: ["RegletCss"]),
        .library(name: "RegletXlsx", targets: ["RegletXlsx"]),
        .library(name: "RegletOds", targets: ["RegletOds"]),
        .library(name: "RegletValidation", targets: ["RegletValidation"]),
        .library(name: "RegletHyphenation", targets: ["RegletHyphenation"]),
    ],
    targets: [
        .target(name: "RegletXml"),
        .target(name: "RegletCrypto", dependencies: ["RegletXml"]),
        .target(name: "RegletCore", dependencies: ["RegletXml"]),
        .target(name: "RegletFonts", dependencies: ["RegletCore"]),
        // Optional TeX hyphenation patterns of 24 languages; the facade does not reference it.
        .target(
            name: "RegletHyphenation",
            dependencies: ["RegletCore"],
            exclude: ["THIRD-PARTY-NOTICES.md"],
            resources: [.copy("Patterns")]),
        .target(name: "RegletOdt", dependencies: ["RegletCore", "RegletXml", "RegletFonts", "RegletCrypto"]),
        .target(name: "RegletDocx", dependencies: ["RegletCore", "RegletXml", "RegletFonts", "RegletCrypto"]),
        .target(
            name: "RegletPdf",
            dependencies: ["RegletCore", "RegletXml", "RegletFonts", "RegletCrypto"]
        ),
        .target(name: "RegletHtml", dependencies: ["RegletCore"]),
        // Markdown and plain text (ADR-0053); reads Markdown through the HTML reader.
        .target(name: "RegletMarkdown", dependencies: ["RegletCore", "RegletHtml"]),
        // RTF written (ADR-0053 phase 4).
        .target(name: "RegletRtf", dependencies: ["RegletCore"]),
        // Word 97–2003 read through RTF (ADR-0053 phase 9).
        .target(name: "RegletDoc", dependencies: ["RegletCore", "RegletRtf"]),
        // PDF pages drawn as PNG (ADR-0053 phase 7a); the facade does not reference it.
        .target(name: "RegletImaging", dependencies: ["RegletCore", "RegletFonts", "RegletPdf", "RegletCrypto"]),
        // HTML to PDF with a CSS layout (ADR-0053 phase 10); the facade does not reference it.
        .target(name: "RegletCss", dependencies: ["RegletCore", "RegletFonts", "RegletHtml", "RegletPdf"]),
        .target(name: "RegletXlsx", dependencies: ["RegletCore", "RegletXml"]),
        // Workbooks as ODS (ADR-0047); the facade does not reference it.
        .target(name: "RegletOds", dependencies: ["RegletCore", "RegletXml"]),
        // Document validator (ADR-0044); ECMA-376 and ODF schemas embedded unmodified.
        .target(
            name: "RegletValidation",
            dependencies: ["RegletCore", "RegletXml", "RegletPdf"],
            exclude: ["THIRD-PARTY-NOTICES.md"],
            resources: [.copy("Schemas")]),
        .target(
            name: "Reglet",
            dependencies: [
                "RegletCore", "RegletFonts", "RegletOdt",
                "RegletDocx", "RegletPdf", "RegletHtml", "RegletMarkdown", "RegletRtf", "RegletDoc", "RegletXml",
            ]
        ),
        // Examples (phase 29): runnable consumers of the package.
        .executableTarget(
            name: "MinimalExample",
            dependencies: ["Reglet", "RegletCore"],
            path: "examples/MinimalExample"),
        .executableTarget(
            name: "FullExample",
            dependencies: ["Reglet", "RegletCore"],
            path: "examples/FullExample"),
        .executableTarget(
            name: "Samples",
            dependencies: [
                "Reglet", "RegletCore", "RegletDocx",
                "RegletOdt", "RegletPdf", "RegletXlsx", "RegletOds",
            ],
            path: "examples/Samples"),
        // Performance/memory sanity (phase 30, analogue of the .NET phase U).
        .executableTarget(
            name: "Benchmarks",
            dependencies: ["Reglet", "RegletCore", "RegletPdf"],
            path: "benchmarks"),
        // Cross-parity helper (phase 30): writes the parity document for the
        // comparison against the .NET reference. Build tool, not shipped.
        .executableTarget(
            name: "ParityWriter",
            dependencies: ["Reglet", "RegletCore", "RegletOds", "RegletCss"],
            path: "tools/ParityWriter"),
        .testTarget(
            name: "RegletCoreTests",
            dependencies: ["RegletCore", "RegletXml"]),
        .testTarget(name: "RegletXmlTests", dependencies: ["RegletXml"]),
        .testTarget(name: "RegletCryptoTests", dependencies: ["RegletCrypto"]),
        .testTarget(name: "RegletFontsTests", dependencies: ["RegletFonts"]),
        .testTarget(
            name: "RegletOdtTests",
            dependencies: ["RegletOdt", "RegletCore", "RegletXml"]),
        .testTarget(
            name: "RegletDocxTests",
            dependencies: ["RegletDocx", "RegletCore", "RegletXml"]),
        .testTarget(
            name: "RegletPdfTests",
            dependencies: [
                "RegletPdf", "RegletCore", "RegletFonts", "RegletHyphenation",
                "RegletDocx", "RegletOdt", "RegletXml",
            ],
            exclude: ["Fixtures"]),
        .testTarget(
            name: "RegletValidationTests",
            dependencies: ["RegletValidation", "RegletCore", "RegletDocx", "RegletOdt", "RegletPdf", "RegletXlsx"]),
        .testTarget(
            name: "RegletXlsxTests",
            dependencies: ["RegletXlsx", "RegletCore"]),
        .testTarget(
            name: "RegletOdsTests",
            dependencies: ["RegletOds", "RegletCore", "RegletValidation"]),
        .testTarget(
            name: "RegletHyphenationTests",
            dependencies: ["RegletHyphenation", "RegletCore"]),
        .testTarget(
            name: "RegletAccessibilityTests",
            dependencies: [
                "RegletCore", "RegletPdf", "RegletDocx", "RegletOdt",
            ]),
        .testTarget(
            name: "RegletFacadeTests",
            dependencies: [
                "Reglet", "RegletCore", "RegletDocx", "RegletOdt", "RegletPdf", "RegletHtml", "RegletMarkdown", "RegletRtf", "RegletDoc", "RegletXml",
                "RegletValidation", "RegletCrypto", "RegletImaging", "RegletCss",
            ],
            resources: [.copy("fixtures")]),
    ]
)

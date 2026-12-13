// swift-tools-version:5.9
import PackageDescription

// The Reglet MCP server (ADR-0045), a package of its own: it depends on the official MCP Swift SDK, while the
// library package (../..) stays free of dependencies (decision 2026-11-25).
let package = Package(
    name: "reglet-mcp",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "reglet-mcp", targets: ["reglet-mcp"])],
    dependencies: [
        .package(name: "reglet-swift", path: "../.."),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
    ],
    targets: [
        .target(
            name: "RegletMcpServer",
            dependencies: [
                .product(name: "Reglet", package: "reglet-swift"),
                .product(name: "RegletCore", package: "reglet-swift"),
                .product(name: "RegletPdf", package: "reglet-swift"),
                .product(name: "RegletMarkdown", package: "reglet-swift"),
                .product(name: "RegletDocx", package: "reglet-swift"),
                .product(name: "RegletOdt", package: "reglet-swift"),
                .product(name: "RegletXlsx", package: "reglet-swift"),
                .product(name: "RegletOds", package: "reglet-swift"),
                .product(name: "RegletValidation", package: "reglet-swift"),
                .product(name: "RegletImaging", package: "reglet-swift"),
                .product(name: "RegletCss", package: "reglet-swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]),
        .executableTarget(name: "reglet-mcp", dependencies: ["RegletMcpServer"]),
        .testTarget(
            name: "RegletMcpServerTests",
            dependencies: [
                "RegletMcpServer", "reglet-mcp",
                .product(name: "RegletCore", package: "reglet-swift"),
                .product(name: "RegletPdf", package: "reglet-swift"),
                .product(name: "RegletXlsx", package: "reglet-swift"),
            ]),
    ]
)

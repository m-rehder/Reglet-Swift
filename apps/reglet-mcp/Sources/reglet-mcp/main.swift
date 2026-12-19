import Foundation
import MCP
import RegletMcpServer

// The Reglet MCP server (ADR-0045), over stdio:
//   reglet-mcp [--root <directory>]...
// Tools may read and write files only inside the root directories; without --root the working directory is the root.
var roots: [String] = []
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--root":
        guard let root = arguments.next() else {
            FileHandle.standardError.write(Data("--root needs a directory.\n".utf8))
            exit(2)
        }
        roots.append(root)
    case "--help", "-h":
        FileHandle.standardError.write(Data("reglet-mcp [--root <directory>]...  MCP server over stdio; tools use files inside the roots (default: the working directory).\n".utf8))
        exit(0)
    default:
        FileHandle.standardError.write(Data("Unknown argument '\(argument)'. Use --root <directory>.\n".utf8))
        exit(2)
    }
}

let policy: PathPolicy
do {
    policy = try PathPolicy(roots.isEmpty ? [FileManager.default.currentDirectoryPath] : roots)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}

let tools = DocumentTools(paths: policy)
let server = Server(
    name: "reglet",
    version: "1.19.0",
    instructions: "Reglet creates, converts, reads, fills and validates DOCX, ODT, PDF, HTML and XLSX files without Office or LibreOffice. "
        + "Paths are relative to, and must stay inside: " + policy.roots.joined(separator: ", ") + ".",
    capabilities: .init(tools: .init(listChanged: false)))
await server.withMethodHandler(ListTools.self) { _ in .init(tools: ToolCatalog.tools) }
await server.withMethodHandler(CallTool.self) { [tools] parameters in ToolCatalog.call(parameters.name, parameters.arguments, tools) }
try await server.start(transport: StdioTransport())
await server.waitUntilCompleted()

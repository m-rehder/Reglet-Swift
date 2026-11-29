import Foundation

/// A failure a tool reports to the agent (an MCP tool result with `isError`), not a fault of the server.
public struct ToolError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The directories the server may read and write (ADR-0045): the `--root` arguments, or the working
/// directory. Every path a tool gets is resolved against the first root, made absolute, and must lie inside
/// a root after following symbolic links, so that neither `..` nor a link leads out, also not a link whose
/// target does not exist yet (writing to it would create the target).
public struct PathPolicy: Sendable {
    /// The allowed directories, for the server's description.
    public let roots: [String]

    /// - Throws: `ToolError` when there is no root or a root does not exist.
    public init(_ roots: [String]) throws {
        var resolved: [String] = []
        for root in roots {
            let real = try Self.real(Self.absolute(root, base: FileManager.default.currentDirectoryPath))
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: real, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ToolError("The root directory '\(root)' does not exist.")
            }
            if !resolved.contains(real) { resolved.append(real) }
        }
        guard !resolved.isEmpty else { throw ToolError("The server needs at least one root directory.") }
        self.roots = resolved
    }

    /// A file to read: it must exist inside a root.
    public func existing(_ path: String) throws -> String {
        let full = try resolve(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ToolError("The file '\(path)' does not exist.")
        }
        return full
    }

    /// A file to write: its folder must exist inside a root; an existing file is replaced only when allowed.
    public func writable(_ path: String, overwrite: Bool) throws -> String {
        let full = try resolve(path)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory) {
            if isDirectory.boolValue { throw ToolError("'\(path)' is a directory.") }
            if !overwrite { throw ToolError("'\(path)' exists; pass overwrite: true to replace it.") }
        }
        let folder = (full as NSString).deletingLastPathComponent
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ToolError("The folder of '\(path)' does not exist.")
        }
        return full
    }

    private func resolve(_ path: String) throws -> String {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("A path is required.") }
        guard !path.contains("\0") else { throw ToolError("'\(path)' is not a valid path.") }
        let real = try Self.real(Self.absolute(path, base: roots[0]))
        guard roots.contains(where: { Self.isInside(real, $0) }) else {
            throw ToolError("'\(path)' is outside the directories this server may use (\(roots.joined(separator: ", "))).")
        }
        return real
    }

    /// The absolute, lexically normalised path (`.` and `..` removed), as .NET's `Path.GetFullPath`.
    static func absolute(_ path: String, base: String) -> String {
        let joined = path.hasPrefix("/") ? path : base + "/" + path
        var parts: [Substring] = []
        for part in joined.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The real path: the existing part through `realpath` (every link on the way and the spelling on disk, as the
    /// OS sees them); a missing part stays as written, except that a dangling link is followed to its target. All links
    /// on the way share one budget, so a loop of links is an error, not a hang.
    static func real(_ path: String) throws -> String {
        var links = 0
        return try real(path, links: &links)
    }

    private static func real(_ path: String, links: inout Int) throws -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard path != "/" else { return path }
        let parent = try real((path as NSString).deletingLastPathComponent, links: &links)
        let current = (parent == "/" ? "" : parent) + "/" + (path as NSString).lastPathComponent
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: current) else { return current }
        links += 1
        guard links <= 40 else { throw ToolError("'\(path)' has too many levels of symbolic links.") }
        return try real(absolute(target, base: parent), links: &links)
    }

    /// Existing parts carry their spelling on disk (`real`), so the comparison keeps case also on macOS, where a
    /// volume may distinguish `reports` from `Reports`.
    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}

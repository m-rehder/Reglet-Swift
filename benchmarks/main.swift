import Foundation
import Reglet
import RegletCore
import RegletPdf

// Performance/memory sanity (phase 30, analogue of the .NET phase U). Runs a few
// fixed scenarios, prints a table and compares the durations against the
// thresholds in build/benchmarks.txt. An exceedance aborts with exit code 1.
//
// Note: the PNG creation is duplicated locally on purpose so the benchmark does
// not depend on the test or example targets.

func findRoot() -> String {
    var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while directory.path != "/" {
        if FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("Package.swift").path) {
            return directory.path
        }
        directory.deleteLastPathComponent()
    }
    return FileManager.default.currentDirectoryPath
}

struct Threshold {
    let maxMilliseconds: Double
    let maxBytes: Int
}

func loadThresholds(_ path: String) -> [String: Threshold] {
    var thresholds: [String: Threshold] = [:]
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return thresholds }
    for raw in text.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count >= 3,
              let ms = Double(parts[1]), let bytes = Int(parts[2]) else { continue }
        thresholds[parts[0]] = Threshold(maxMilliseconds: ms, maxBytes: bytes)
    }
    return thresholds
}

struct Result {
    let name: String
    let milliseconds: Double
    let bytes: Int
}

func pagedDocument(_ pages: Int) throws -> PortableDocument {
    let builder = PortableDocumentBuilder()
    for index in 0..<pages {
        _ = builder.pageBreak()
        _ = builder.paragraph("Page \(index)")
    }
    return try builder.build()
}

func writePdf(_ pages: Int) throws -> Int {
    var output: [UInt8] = []
    _ = try DocumentWriter.write(try pagedDocument(pages), to: &output, format: .pdf)
    return output.count
}

func writeBlocks(_ format: DocumentFormat) throws -> Int {
    let builder = PortableDocumentBuilder()
    for index in 0..<10_000 {
        _ = builder.paragraph("Paragraph \(index)")
    }
    var output: [UInt8] = []
    _ = try DocumentWriter.write(try builder.build(), to: &output, format: format)
    return output.count
}

func writeLargeImage() throws -> Int {
    let png = solidPng(2000, 2000, 20, 80, 160)
    var output: [UInt8] = []
    _ = try DocumentWriter.write(
        try PortableDocumentBuilder()
            .image(png, mediaType: .png, altText: "Large")
            .build(),
        to: &output, format: .pdf)
    return output.count
}

func writeParallel() throws -> Int {
    let document = try pagedDocument(1_000)
    let lock = NSLock()
    var total = 0
    var failure: Error?
    DispatchQueue.concurrentPerform(iterations: 8) { _ in
        var output: [UInt8] = []
        do {
            _ = try DocumentWriter.write(document, to: &output, format: .pdf)
        } catch {
            lock.lock(); failure = failure ?? error; lock.unlock()
        }
        lock.lock(); total += output.count; lock.unlock()
    }
    if let failure { throw failure }
    return total
}

func measure(_ name: String, _ body: () throws -> Int) rethrows -> Result {
    _ = try body()  // warm-up
    let start = Date()
    let bytes = try body()
    let milliseconds = Date().timeIntervalSince(start) * 1000
    return Result(name: name, milliseconds: milliseconds, bytes: bytes)
}

func run() throws -> Int32 {
    let root = findRoot()
    let thresholdsPath = (root as NSString).appendingPathComponent("build/benchmarks.txt")
    let thresholds = loadThresholds(thresholdsPath)
    guard !thresholds.isEmpty else {
        FileHandle.standardError.write(Data(
            "ERROR: no benchmark thresholds found at \(thresholdsPath).\n".utf8))
        return 1
    }

    let scenarios: [(String, () throws -> Int)] = [
        ("pdf-1000-pages", { try writePdf(1_000) }),
        ("pdf-10000-pages", { try writePdf(10_000) }),
        ("docx-10000-bloecke", { try writeBlocks(.docx) }),
        ("odt-10000-bloecke", { try writeBlocks(.odt) }),
        ("pdf-large-image", { try writeLargeImage() }),
        ("parallel-8x1000-pages", { try writeParallel() }),
    ]

    var results: [Result] = []
    for (name, body) in scenarios {
        results.append(try measure(name, body))
    }

    func column(_ value: String, _ width: Int) -> String {
        value.count >= width ? value : value + String(repeating: " ", count: width - value.count)
    }
    print("\(column("Scenario", 24)) \(column("Duration ms", 12)) \(column("Bytes", 12))")
    for result in results {
        let duration = String(format: "%.1f", result.milliseconds)
        let bytes = String(result.bytes)
        print("\(column(result.name, 24)) \(column(duration, 12)) \(column(bytes, 12))")
    }

    var failures = 0
    for result in results {
        guard let limit = thresholds[result.name] else {
            print("Note: no threshold for '\(result.name)'.")
            continue
        }
        if result.milliseconds > limit.maxMilliseconds {
            FileHandle.standardError.write(Data(
                "REGRESSION: '\(result.name)' took \(String(format: "%.1f", result.milliseconds)) ms (limit \(limit.maxMilliseconds) ms).\n".utf8))
            failures += 1
        }
        if result.bytes > limit.maxBytes {
            FileHandle.standardError.write(Data(
                "REGRESSION: '\(result.name)' produced \(result.bytes) bytes (limit \(limit.maxBytes)).\n".utf8))
            failures += 1
        }
    }

    if failures > 0 {
        FileHandle.standardError.write(Data("\(failures) benchmark(s) above the threshold.\n".utf8))
        return 1
    }
    print("Benchmarks within the thresholds.")
    return 0
}

do {
    exit(try run())
} catch {
    FileHandle.standardError.write(Data("benchmark error: \(error)\n".utf8))
    exit(1)
}

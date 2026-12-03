import Foundation
import Reglet
import RegletCore

/// Shared flow of the examples: `--out <directory>`, an optional suite
/// (`pdfsharp`/`gembox`/`reglet`) and an optional example name; runs the chosen examples
/// and returns the exit code.
enum ExampleRunner {
    static func run(arguments: [String], examples: [Example], defaultOutputDirectory: String) throws -> Int32 {
        var output = defaultOutputDirectory
        var suite: String?
        var name: String?

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--out" {
                guard index + 1 < arguments.count else {
                    FileHandle.standardError.write(Data("Missing value after --out.\n".utf8))
                    return 1
                }
                index += 1
                output = arguments[index]
            } else if argument.hasPrefix("--") {
                FileHandle.standardError.write(Data("Unknown option '\(argument)'.\n".utf8))
                return 1
            } else if suite == nil, examples.contains(where: { $0.suite == argument }) {
                suite = argument
            } else {
                name = argument
            }
            index += 1
        }

        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

        let chosen = examples
            .filter { suite == nil || $0.suite == suite }
            .filter { name == nil || $0.name == name }

        if chosen.isEmpty {
            let suites = Set(examples.map(\.suite)).sorted().joined(separator: ", ")
            let names = examples
                .filter { suite == nil || $0.suite == suite }
                .map(\.name)
                .joined(separator: ", ")
            FileHandle.standardError.write(
                Data("No examples found (suites: \(suites); names: \(names)).\n".utf8))
            return 1
        }

        for example in chosen {
            print("\(example.suite)/\(example.name):")
            for path in try example.run?(output) ?? [] {
                print("  \((path as NSString).lastPathComponent)")
            }

            guard let document = example.document else { continue }
            for extensionName in example.formats {
                let path = (output as NSString)
                    .appendingPathComponent("\(example.fullName).\(extensionName)")
                let result = try DocumentWriter.write(
                    document, toFile: path,
                    optionsFor: example.optionsFor?(extensionName))
                print("  \((path as NSString).lastPathComponent) (warnings: \(result.warnings.count))")
                for warning in result.warnings {
                    print("    - \(warning.message)")
                }
            }
        }

        print("Done (\(chosen.count) examples). Output: \(output)")
        return 0
    }
}

private extension DocumentWriter {
    /// Dispatches to the format-specific overload from a `SampleWriteOptions`.
    static func write(
        _ document: PortableDocument,
        toFile path: String,
        optionsFor: SampleWriteOptions?
    ) throws -> WriteResult {
        switch optionsFor {
        case .docx(let options): return try write(document, toFile: path, options: options)
        case .odt(let options): return try write(document, toFile: path, options: options)
        case .pdf(let options): return try write(document, toFile: path, options: options)
        case nil: return try write(document, toFile: path)
        }
    }
}

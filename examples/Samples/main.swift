import Foundation
import Reglet

// Reglet rebuilds of the PDFsharp/MigraDoc and GemBox.Document examples, and examples of Reglet's own gallery.
// Usage: swift run Samples [pdfsharp|gembox|reglet] [--out <directory>] [example]

do {
    let examples = try PdfSharpSamples.all() + GemBoxSamples.all() + RegletSamples.all()
    let defaultOutput = (NSTemporaryDirectory() as NSString)
        .appendingPathComponent("reglet-samples")
    let exitCode = try ExampleRunner.run(
        arguments: Array(CommandLine.arguments.dropFirst()),
        examples: examples, defaultOutputDirectory: defaultOutput)
    exit(exitCode)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}

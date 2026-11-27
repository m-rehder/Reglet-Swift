# Contributing to Reglet (Swift)

Thanks for your interest. This guideline describes the process and the quality gates.

## Principles

- **Zero dependency:** shipped targets use only the Swift standard library and Foundation. No
  new package, native or binary dependency (see [ZERO-DEPENDENCY.md](ZERO-DEPENDENCY.md)).
- **Synchrony:** the public API is synchronous (`throws`, optional `isCancelled`); no
  `Task`/`async` in the writers.
- **Handling:** `swift build` and `swift test` are warnings-free; all public symbols are
  documented with `///`.
- **Language:** **English** for all code, messages, documentation comments and Markdown. Use
  English (US) spelling and wording.
- **Parity:** behaviour follows the .NET reference ([Reglet](https://github.com/m-rehder/Reglet)). Where
  the Swift API must differ idiomatically, the deviation is documented at the symbol.

## Development

```bash
swift build
swift test
```

## Quality gates

A contribution counts as green when all of the following pass:

```bash
swift build                        # warnings-free
swift build -c release             # warnings-free (release)
swift test                         # all suites green
build/check-zero-dependency.sh     # no packages/binaries/fonts
build/run-examples.sh              # examples run as consumers
build/run-benchmarks.sh            # performance within the thresholds
build/api-surface.sh               # public API matches the frozen baseline
build/cross-parity.sh              # .NET vs Swift on the parity document
```

Cross-check suites and jobs are skipped automatically when their external tool is missing
(`ZipInteropTests` needs `python3`/`unzip`, `CryptoInteropTests` needs `openssl`,
`build/cross-parity.sh` and the PDF reference parity test need `dotnet` and the reference
repository). `build/api-surface.sh` needs the Swift toolchain
(`swift-symbolgraph-extract`).

## Process

1. Describe an issue (goal, affected formats) or pick up an existing one.
2. One topic per commit; implement, test, then review the change.
3. Commit messages in English, describing what changes for the user of the library.
4. Review along the project standards and the specification; fix findings.
5. Merge only when all gates are green.

## License

By contributing you agree that your contribution is published under the
[MIT license](LICENSE).

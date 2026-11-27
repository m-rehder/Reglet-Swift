#!/usr/bin/env bash
#
# Builds and runs all examples under examples/ into a temporary directory. This
# keeps the examples verified as independent consumers.
#
# Usage:  build/run-examples.sh
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

require() {
  if [ ! -f "$1" ]; then
    echo "ERROR: example artifact missing: $1" >&2
    exit 1
  fi
}

swift build

swift run MinimalExample "$out/minimal"
swift run FullExample "$out/full"
swift run Samples --out "$out/samples"

# PDFsharp/MigraDoc examples: each DOCX, ODT and PDF.
for name in hello-world paragraph-layout tables hello-migradoc accessibility page-furniture; do
  for ext in docx odt pdf; do
    require "$out/samples/pdfsharp-$name.$ext"
  done
done

# GemBox examples: most as DOCX, ODT and PDF.
for name in getting-started writing character-formatting paragraph-formatting lists tables document-properties headers-footers pictures page-setup unit-conversion right-to-left reading combining find-and-replace; do
  for ext in docx odt pdf; do
    require "$out/samples/gembox-$name.$ext"
  done
done

# Templates only DOCX/ODT, watermark only PDF.
require "$out/samples/gembox-templates.docx"
require "$out/samples/gembox-templates.odt"
require "$out/samples/gembox-watermarks.pdf"

# MinimalExample writes "minimal", FullExample writes "bericht" — each DOCX/ODT/PDF.
for ext in docx odt pdf; do
  require "$out/minimal/minimal.$ext"
  require "$out/full/bericht.$ext"
done

count="$(find "$out" -type f | wc -l | tr -d ' ')"
echo "Examples OK ($count files)."

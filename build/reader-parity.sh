#!/usr/bin/env bash
#
# Reader parity: the .NET and the Swift reader read the same files and the models are compared.
# The corpus: a feature document written by .NET (tools/parity/ReaderParity.cs), the .NET
# examples and, when LibreOffice is installed, LibreOffice conversions of both (foreign XML).
#
# Usage:  build/reader-parity.sh docx|odt|pdf|html|pdfs|rtf [reference-repo]
#   html  = HTML files (written by .NET, hand-written, LibreOffice's HTML export)
#   rtf   = RTF files (the feature document and the examples written as RTF by .NET, LibreOffice's RTF export)
#   pdfs  = the PDFs read with PdfReadOptions.RecoverStructure (ADR-0033)
#   REGLET_SOFFICE  path to soffice (default: the macOS app bundle, skipped when missing)
set -euo pipefail

extension="${1:?usage: build/reader-parity.sh docx|odt|pdf|html|pdfs|rtf [reference-repo]}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
reference="$(cd "${2:-${REGLET_REFERENCE:-$root/../Reglet}}" && pwd -P)"
soffice="${REGLET_SOFFICE:-/Applications/LibreOffice.app/Contents/MacOS/soffice}"
# Physical paths: MSBuild resolves the project references wrongly through the /var symlink.
work="$(cd "$(mktemp -d)" && pwd -P)"
trap '[ -n "${KEEP_WORK:-}" ] && echo "work: $work" || rm -rf "$work"' EXIT
corpus="$work/corpus"
mkdir -p "$corpus/gen" "$corpus/examples" "$work/tool"

sed "s#__REFERENCE__#$reference#; s#<AssemblyName>DotNetReference</AssemblyName>#<AssemblyName>ReaderParity</AssemblyName>#" \
  "$root/tools/parity/P.csproj.template" > "$work/tool/ReaderParity.csproj"
cp "$root/tools/parity/ReaderParity.cs" "$work/tool/Program.cs"
dotnet build "$work/tool" -c Release -v q -nologo > /dev/null
tool="$work/tool/bin/Release/net10.0/ReaderParity"
"$tool" gen "$corpus/gen" > /dev/null
dotnet run --project "$reference/examples/Gallery" -c Release -v q -- --out "$corpus/examples" > /dev/null
if [ "$extension" = "rtf" ]; then
  # The gallery writes no RTF: .NET reads its DOCX, ODT and HTML examples and writes them as RTF.
  mkdir -p "$corpus/examples-rtf"
  "$tool" rtf "$corpus/examples-rtf" "$corpus"/examples/*.docx "$corpus"/examples/*.odt "$corpus"/examples/*.html
fi

if [ -x "$soffice" ]; then
  # LibreOffice writes its own XML for the same content: convert the other format to this one.
  case "$extension" in
    docx) other=odt; filter="docx:MS Word 2007 XML" ;;
    odt) other=docx; filter=odt ;;
    pdf|pdfs) other=odt; filter=pdf ;;
    html) other=docx; filter=html ;;
    rtf) other=docx; filter=rtf ;;
  esac
  mkdir -p "$corpus/libreoffice"
  "$soffice" --headless --convert-to "$filter" --outdir "$corpus/libreoffice" \
    "$corpus"/gen/*."$other" "$corpus"/examples/*."$other" > /dev/null 2>&1 || true
fi

if [ "$extension" = "pdfs" ]; then
  # The recovery reads the same PDFs as the plain reader; the suffix selects it in both dumpers.
  while IFS= read -r -d '' file; do cp "$file" "${file%.pdf}.recover.pdf"; done < <(find "$corpus" -name "*.pdf" -not -name "*.recover.pdf" -print0)
  extension="recover.pdf"
fi
files=()
while IFS= read -r -d '' file; do files+=("$file"); done < <(find "$corpus" -name "*.$extension" -print0)
"$tool" dump "${files[@]}"
swift build --package-path "$root" --product ParityWriter > /dev/null
"$root/.build/debug/ParityWriter" dump "${files[@]}"
python3 -I "$root/tools/parity/reader_compare.py" "$corpus" "$extension"

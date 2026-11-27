#!/usr/bin/env bash
#
# Writer parity on read documents: the .NET and the Swift side read the same DOCX/ODT files
# (a feature document from tools/parity/ReaderParity.cs and the .NET example gallery) and write each in
# the two other formats; build/parity_compare.py compares the results like cross-parity.sh.
# The readers produce the same model (build/reader-parity.sh), so a difference is a writer gap.
#
# Usage:  build/writer-parity.sh [reference-repo]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
reference="$(cd "${1:-${REGLET_REFERENCE:-$root/../Reglet}}" && pwd -P)"
# Physical paths: MSBuild resolves the project references wrongly through the /var symlink.
work="$(cd "$(mktemp -d)" && pwd -P)"
trap '[ -n "${KEEP_WORK:-}" ] && echo "work: $work" || rm -rf "$work"' EXIT
mkdir -p "$work/corpus" "$work/tool" "$work/net" "$work/swift"

sed "s#__REFERENCE__#$reference#; s#<AssemblyName>DotNetReference</AssemblyName>#<AssemblyName>ReaderParity</AssemblyName>#" \
  "$root/tools/parity/P.csproj.template" > "$work/tool/ReaderParity.csproj"
cp "$root/tools/parity/ReaderParity.cs" "$work/tool/Program.cs"
dotnet build "$work/tool" -c Release -v q -nologo > /dev/null
tool="$work/tool/bin/Release/net10.0/ReaderParity"
"$tool" gen "$work/corpus" > /dev/null
dotnet run --project "$reference/examples/Gallery" -c Release -v q -- --out "$work/corpus" > /dev/null
rm -f "$work"/corpus/*.pdf

files=()
while IFS= read -r -d '' file; do files+=("$file"); done < <(find "$work/corpus" \( -name "*.docx" -o -name "*.odt" \) -print0)
"$tool" convert "$work/net" "${files[@]}"
swift build --package-path "$root" --product ParityWriter > /dev/null
"$root/.build/debug/ParityWriter" convert "$work/swift" "${files[@]}"
python3 "$root/build/parity_compare.py" "$work/swift" "$work/net" --all

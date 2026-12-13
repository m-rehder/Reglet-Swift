#!/usr/bin/env python3
"""Phase 30 cross-parity comparison.

Compares the packages produced by the Swift port (first argument) and the .NET
reference (second argument):

- DOCX/ODT: every XML/`.rels` part must be byte-identical. The DEFLATE byte
  streams inside the ZIP container are not compared (different compressor
  implementations), only the decompressed XML payloads.
- RTF: the bytes must be identical.
- PDF: the object graph must be structurally identical after normalising the
  `/Length` entries and expanding the compressed streams (the Swift compressor
  produces different DEFLATE bytes).

Limits of the PDF comparison: it is textual/heuristic. The header, xref table and
trailer are not compared, and binary (non-XML) ZIP parts are ignored. It is a
coarse drift detector, complemented by the precise object-graph parity tests in
`Tests/RegletPdfTests/PdfReferenceParityTests.swift`.

Exit code 0 when everything matches, 1 otherwise.
"""

import re
import sys
import zipfile
import zlib


# A date field without a value is written with the current time; the two writers run one after
# the other, so the seconds of text:date-value may differ.
DATE_VALUE_SECONDS = re.compile(rb'(text:date-value="\d{4}-\d\d-\d\dT\d\d:\d\d):\d\d')


def xml_parts(path):
    """Returns {entry name: decompressed bytes} for all XML/rels parts."""
    parts = {}
    with zipfile.ZipFile(path) as archive:
        for name in archive.namelist():
            if name.endswith(".xml") or name.endswith(".rels"):
                parts[name] = DATE_VALUE_SECONDS.sub(rb"\1", archive.read(name))
    return parts


def compare_zip(label, swift_path, ref_path):
    swift = xml_parts(swift_path)
    ref = xml_parts(ref_path)
    problems = []

    only_swift = sorted(set(swift) - set(ref))
    only_ref = sorted(set(ref) - set(swift))
    if only_swift:
        problems.append(f"{label}: parts only in Swift: {only_swift}")
    if only_ref:
        problems.append(f"{label}: parts only in .NET: {only_ref}")

    common = sorted(set(swift) & set(ref))
    for name in common:
        if swift[name] != ref[name]:
            problems.append(f"{label}: XML part differs: {name}")

    return common, problems


def pdf_objects(data):
    """A crude but stable normalisation: split the PDF into indirect objects and
    replace each stream body with its inflated bytes (or a marker if it is not
    FlateDecode) so that the object graph can be compared textually."""
    text = data.decode("latin-1")
    objects = {}
    for match in re.finditer(r"(\d+)\s+(\d+)\s+obj(.*?)endobj", text, re.DOTALL):
        number, _, body = match.group(1), match.group(2), match.group(3)
        stream = re.search(r"stream\r?\n(.*?)\r?\nendstream", body, re.DOTALL)
        if stream:
            raw = stream.group(1).encode("latin-1")
            # Cut by /Length when it is a direct number: a compressed body may end in a CR byte,
            # which the pattern above takes for the line break.
            length = re.search(r"/Length\s+(\d+)\s", body)
            start = body.find("stream", length.end() if length else 0) if length else -1
            if length and start >= 0:
                begin = start + len("stream") + (2 if body[start + 6:start + 8] == "\r\n" else 1)
                if int(length.group(1)) > len(raw) and body[begin:begin + int(length.group(1))].__len__() == int(length.group(1)):
                    raw = body[begin:begin + int(length.group(1))].encode("latin-1")
            try:
                inflated = zlib.decompress(raw)
                marker = "INFLATED:" + inflated.decode("latin-1")
            except zlib.error:
                marker = "RAW:" + raw.decode("latin-1")
            body = body[: stream.start(1)] + marker + body[stream.end(1):]
        # Normalise /Length values, which differ after re-compression.
        body = re.sub(r"/Length\s+\d+", "/Length N", body)
        objects[number] = body
    return objects


def compare_pdf(label, swift_path, ref_path):
    with open(swift_path, "rb") as handle:
        swift = pdf_objects(handle.read())
    with open(ref_path, "rb") as handle:
        ref = pdf_objects(handle.read())

    problems = []
    if sorted(swift) != sorted(ref):
        problems.append(
            f"{label}: object numbers differ (Swift {len(swift)}, .NET {len(ref)})")
    for number in sorted(set(swift) & set(ref)):
        if swift[number] != ref[number]:
            problems.append(f"{label}: object {number} differs")
    return sorted(set(swift) & set(ref)), problems


def main():
    if len(sys.argv) < 3:
        print("Usage: parity_compare.py <swift-dir> <ref-dir>", file=sys.stderr)
        return 2

    swift_dir, ref_dir = sys.argv[1], sys.argv[2]
    problems = []
    summary = []

    # parity: the base document; styles: named styles, explicit offs, defaults;
    # lists: shared numbering definitions (ADR-0009).
    # --all: every file the reference wrote (build/writer-parity.sh), compared by its extension.
    if len(sys.argv) > 3 and sys.argv[3] == "--all":
        import os
        for name in sorted(os.listdir(ref_dir)):
            compare = compare_pdf if name.endswith(".pdf") else compare_zip
            common, found = compare(name, f"{swift_dir}/{name}", f"{ref_dir}/{name}")
            summary.append(f"{name}: {len(common)} parts compared")
            problems += found
        names = ()
    else:
        names = ("parity", "styles", "lists", "sections", "tables", "fields", "shapes", "tabs", "charts", "forms", "barcodes", "comments", "revisions", "macros", "ole", "flow", "math", "longflow")

    for name in names:
        docx_common, docx_problems = compare_zip(
            f"{name}.docx", f"{swift_dir}/{name}.docx", f"{ref_dir}/{name}.docx")
        odt_common, odt_problems = compare_zip(
            f"{name}.odt", f"{swift_dir}/{name}.odt", f"{ref_dir}/{name}.odt")
        pdf_common, pdf_problems = compare_pdf(
            f"{name}.pdf", f"{swift_dir}/{name}.pdf", f"{ref_dir}/{name}.pdf")

        summary.append(f"{name}.docx: {len(docx_common)} XML parts compared")
        summary.append(f"{name}.odt:  {len(odt_common)} XML parts compared")
        summary.append(f"{name}.pdf:  {len(pdf_common)} objects compared")
        problems += docx_problems + odt_problems + pdf_problems

        # RTF (ADR-0053 phase 4) is plain ASCII: the bytes must be identical.
        with open(f"{swift_dir}/{name}.rtf", "rb") as a, open(f"{ref_dir}/{name}.rtf", "rb") as b:
            same = a.read() == b.read()
        summary.append(f"{name}.rtf:  {'identical' if same else 'DIFFERENT'}")
        if not same:
            problems.append(f"{name}.rtf: bytes differ between Swift and .NET")

    if names:
        html_swift, html_ref = f"{swift_dir}/html.html", f"{ref_dir}/html.html"
        with open(html_swift, "rb") as a, open(html_ref, "rb") as b:
            same = a.read() == b.read()
        summary.append(f"html.html: {'identical' if same else 'DIFFERENT'}")
        if not same:
            problems.append("html.html: bytes differ between Swift and .NET")
        common, found = compare_zip("workbook.ods", f"{swift_dir}/workbook.ods", f"{ref_dir}/workbook.ods")
        summary.append(f"workbook.ods: {len(common)} XML parts compared")
        problems += found
        common, found = compare_pdf("annotations.pdf", f"{swift_dir}/annotations.pdf", f"{ref_dir}/annotations.pdf")
        summary.append(f"annotations.pdf: {len(common)} objects compared")
        problems += found

    for line in summary:
        print(line)

    if problems:
        for problem in problems:
            print("MISMATCH: " + problem, file=sys.stderr)
        print(f"{len(problems)} parity mismatch(es).", file=sys.stderr)
        return 1

    print("Cross-parity OK: DOCX/ODT/RTF byte-identical, PDF structurally identical.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

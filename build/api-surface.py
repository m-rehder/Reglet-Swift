#!/usr/bin/env python3
"""Phase 30 (E09): dumps the public API surface of the shipped targets to a
sorted, deterministic text file and/or diffs it against the frozen baseline.

The baseline (`build/api-surface.txt`) is the API freeze for version 1.0. Any
change to the public API must be reviewed and the baseline updated deliberately:

    build/api-surface.sh            # verify against the baseline
    UPDATE_API_SURFACE=1 build/api-surface.sh   # accept the current surface

Uses `swift-symbolgraph-extract` from the active toolchain. The output is
normalized (symbol kinds + dotted paths, sorted, deduplicated) so it does not
depend on build paths or timestamps.
"""

import json
import os
import subprocess
import sys
import tempfile

MODULES = [
    "RegletCore",
    "RegletFonts",
    "RegletDocx",
    "RegletOdt",
    "RegletPdf",
    "RegletHtml",
    "RegletMarkdown",
    "RegletRtf",
    "RegletHyphenation",
    "RegletImaging",
    "RegletCss",
    "RegletXlsx",
    "RegletOds",
    "RegletValidation",
    "Reglet",
]


def find_tool() -> str:
    try:
        out = subprocess.run(
            ["xcrun", "--find", "swift-symbolgraph-extract"],
            capture_output=True, text=True, check=True)
        return out.stdout.strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        pass
    tool = subprocess.run(
        ["which", "swift-symbolgraph-extract"], capture_output=True, text=True
    ).stdout.strip()
    if tool:
        return tool
    print("ERROR: swift-symbolgraph-extract not found (needs Xcode/Swift toolchain).", file=sys.stderr)
    sys.exit(2)


def extract(tool: str, module: str, build_dir: str, sdk: str, target: str, out_dir: str) -> dict:
    subprocess.run(
        [
            tool,
            "-module-name", module,
            "-I", build_dir,
            "-sdk", sdk,
            "-target", target,
            "-output-dir", out_dir,
            "-minimum-access-level", "public",
        ],
        check=True,
    )
    with open(os.path.join(out_dir, module + ".symbols.json"), encoding="utf-8") as handle:
        return json.load(handle)


def surface(build_dir: str) -> str:
    try:
        sdk = subprocess.run(
            ["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True
        ).stdout.strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        print("ERROR: an SDK is required (xcrun --show-sdk-path failed).", file=sys.stderr)
        sys.exit(2)

    tool = find_tool()
    target = subprocess.run(
        ["swift", "-print-target-info"], capture_output=True, text=True, check=True)
    info = json.loads(target.stdout).get("target", {})
    triple = info.get("triple", "arm64-apple-macosx")
    # The module is built for the host OS version; the symbol graph only needs a
    # consistent triple, so the host triple is used unchanged.
    lines = []
    with tempfile.TemporaryDirectory() as tmp:
        for module in MODULES:
            document = extract(tool, module, build_dir, sdk, triple, tmp)
            for symbol in document.get("symbols", []):
                path = ".".join(symbol["pathComponents"])
                kind = symbol["kind"]["identifier"].split(".")[-1]
                lines.append(f"{module}: {kind} {path}")
    return "\n".join(sorted(set(lines))) + "\n"


def main() -> int:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    build_dir = os.environ.get("SWIFT_BUILD_DIR", os.path.join(root, ".build", "release"))
    baseline_path = os.path.join(root, "build", "api-surface.txt")

    if not os.path.isdir(build_dir):
        print(f"ERROR: build directory missing: {build_dir} (run `swift build -c release`).", file=sys.stderr)
        return 2

    current = surface(build_dir)

    if os.environ.get("UPDATE_API_SURFACE") == "1":
        with open(baseline_path, "w", encoding="utf-8") as handle:
            handle.write(current)
        print(f"API surface written ({baseline_path}).")
        return 0

    if not os.path.exists(baseline_path):
        print(f"ERROR: baseline missing: {baseline_path}; run UPDATE_API_SURFACE=1 first.", file=sys.stderr)
        return 2

    with open(baseline_path, encoding="utf-8") as handle:
        baseline = handle.read()

    if current == baseline:
        count = len(current.splitlines())
        print(f"API surface OK ({count} symbols, frozen in build/api-surface.txt).")
        return 0

    import difflib

    diff = difflib.unified_diff(
        baseline.splitlines(), current.splitlines(),
        fromfile="build/api-surface.txt", tofile="current", lineterm="")
    print("\n".join(diff))
    print("ERROR: the public API differs from the frozen baseline.", file=sys.stderr)
    print("       Review the change; to accept it run: UPDATE_API_SURFACE=1 build/api-surface.sh", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())

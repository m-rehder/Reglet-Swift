"""Compares the model dumps of the .NET and the Swift reader per file (<file>.net.txt and
<file>.swift.txt). Indices are dropped, so one missing block does not shift every later line.
Usage: reader_compare.py <corpus-dir> <extension>; exit code 1 when a file differs."""
import difflib, glob, os, re, sys

# Computed .NET properties (no stored counterpart in Swift) and package bookkeeping.
NOISE = re.compile(r'\.(isUnderlined|isEmpty) = |sourceHasUnmodelledContent')

# The recovery re-encodes Flate images as PNG; the Deflate output of the two platforms differs in size (ADR-0033).
RECOVERED_IMAGE_BYTES = re.compile(r'\.data = <\d+ bytes>')

def load(path):
    if not os.path.exists(path):
        return ['<missing dump>']
    recovered = '.recover.pdf.' in path
    return [re.sub(r'\[\d+\]', '[]', line) for line in open(path, encoding='utf-8').read().splitlines()
            if not NOISE.search(line) and not (recovered and RECOVERED_IMAGE_BYTES.search(line))]

root, extension = sys.argv[1], sys.argv[2]
different = 0
for document in sorted(glob.glob(f'{root}/**/*.{extension}', recursive=True)):
    diff = [line for line in difflib.unified_diff(load(document + '.net.txt'), load(document + '.swift.txt'), n=0, lineterm='')
            if not line.startswith(('---', '+++', '@@'))]
    if diff:
        different += 1
        print(f'##### {os.path.relpath(document, root)}')
        print('\n'.join(line[:200] for line in diff))
print(f'{different} file(s) differ.')
sys.exit(1 if different else 0)

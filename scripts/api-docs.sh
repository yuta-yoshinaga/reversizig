#!/usr/bin/env bash
# Build the API documentation in _site/ with Zig's own generator. A file or a public
# declaration without a description fails the build.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
command -v zig >/dev/null || PATH="$HOME/.local/bin:$PATH"
export ZIG_GLOBAL_CACHE_DIR=${ZIG_GLOBAL_CACHE_DIR:-$PWD/.zig-cache/global}

python3 -I - <<'PY'
import pathlib, re, sys

missing = []
for path in sorted(pathlib.Path('src').rglob('*.zig')):
    lines = path.read_text().splitlines()
    if not lines or not lines[0].startswith('//!'): missing.append(f'{path}:1')
    for number, line in enumerate(lines[1:], 2):
        if re.match(r'\s*pub ', line) and not lines[number - 2].lstrip().startswith('///'):
            missing.append(f'{path}:{number}')
if missing: sys.exit('api-docs: no description: ' + ' '.join(missing))
PY

rm -rf _site
zig build-lib -Mreversizig=src/root.zig --cache-dir .zig-cache -fno-emit-bin -femit-docs=_site

# The page also loads the sources of the standard library, so that links to it work.
# They are large, and GitHub Pages does not compress this file type: do it here.
gzip -9n _site/sources.tar
python3 -I - <<'PY'
import pathlib, sys

for name, old, new in [
    ('main.js', 'fetch("sources.tar")', 'fetch("sources.tar.gz")'),
    ('main.js', '''throw new Error("unable to download sources");
      return response.arrayBuffer();''', '''throw new Error("unable to download sources");
      return new Response(response.body.pipeThrough(new DecompressionStream("gzip"))).arrayBuffer();'''),
]:
    path = pathlib.Path('_site', name)
    text = path.read_text()
    if text.count(old) != 1: sys.exit(f'api-docs: {name} of this Zig version does not contain: {old}')
    path.write_text(text.replace(old, new))
PY
# GitHub Pages refuses a file that not everyone can read.
chmod -R a+rX _site

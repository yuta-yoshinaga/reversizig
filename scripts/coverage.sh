#!/usr/bin/env bash
# Measure the line coverage of the unit tests, and fail below 80%. Needs Docker, for kcov.
# The tests themselves are not counted. src/main.zig is not measured, because no unit test
# runs it: scripts/smoke-image.sh starts the real server.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
image=kcov/kcov:v42@sha256:30c442617f3d8e040bf0ec2cba19cc2ee517b668f3a3d50b2d3de1c435138a8a
command -v zig >/dev/null || PATH="$HOME/.local/bin:$PATH"
command -v docker >/dev/null || { echo 'coverage: Docker is required' >&2; exit 2; }
export ZIG_GLOBAL_CACHE_DIR=${ZIG_GLOBAL_CACHE_DIR:-$PWD/.zig-cache/global}

out=.zig-cache/coverage
rm -rf "$out"
mkdir -p "$out"
# kcov cannot read the debug information of Zig's own code generator, so use LLVM.
zig test -fllvm src/root.zig --test-no-exec -femit-bin="$out/unit"
# kcov traces the tests, which the default system call filter of Docker may refuse.
if ! docker run --rm --security-opt seccomp=unconfined -u "$(id -u):$(id -g)" -v "$PWD:$PWD" -w "$PWD" \
  "$image" kcov --include-path="$PWD/src" "$out/report" "$out/unit" >"$out/log" 2>&1; then
  tail -n 40 "$out/log" >&2
  exit 1
fi
if grep -q 'SKIP' "$out/log"; then echo 'coverage: a test was skipped' >&2; exit 1; fi

python3 -I - "$out"/report/unit*/cobertura.xml <<'PY'
import pathlib, re, sys, xml.etree.ElementTree as xml

def tests(path):
    """The lines of the tests, and of the helpers that follow `const testing`."""
    skip, inside, rest = set(), False, False
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if line.startswith('test '):
            skip.add(number)
            inside = line.endswith('{')
        rest = rest or line.startswith('const testing = ')
        if inside or rest: skip.add(number)
        if line == '}': inside = False
    return skip

root = xml.parse(sys.argv[1]).getroot()
base = pathlib.Path(root.findtext('sources/source'))
total = hit = 0
measured = set()
for item in sorted(root.iter('class'), key=lambda c: c.get('filename')):
    path = base / item.get('filename')
    skip = tests(path)
    lines = {int(l.get('number')): int(l.get('hits')) > 0 for l in item.iter('line')}
    lines = {n: h for n, h in lines.items() if n not in skip}
    if not lines: continue
    measured.add(str(path.relative_to(pathlib.Path.cwd())))
    total += len(lines); hit += sum(lines.values())
    missed = ' '.join(str(n) for n, h in sorted(lines.items()) if not h)
    print(f'{100 * sum(lines.values()) / len(lines):6.1f}%  {path.relative_to(pathlib.Path.cwd())}  {missed}')
# Apart from main.zig, these only declare types or import the other files.
empty = {'src/main.zig', 'src/web.zig', 'src/root.zig', 'src/domain.zig'}
missing = {str(p) for p in pathlib.Path('src').rglob('*.zig')} - measured - empty
if missing: sys.exit('coverage: not measured: ' + ' '.join(sorted(missing)))
print(f'{100 * hit / total:6.1f}%  of {total} lines')
if hit < 0.8 * total: sys.exit('coverage: below 80%')
PY

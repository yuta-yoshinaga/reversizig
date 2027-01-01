#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin"
cat > "$tmp/bin/curl" <<'CURL'
#!/usr/bin/env bash
while (($#)); do
  if [[ $1 == -o ]]; then shift; printf 'bad archive' > "$1"; exit 0; fi
  shift
done
exit 2
CURL
cat > "$tmp/bin/uname" <<'UNAME'
#!/usr/bin/env bash
printf '%s\n' "${TEST_MACHINE:-x86_64}"
UNAME
cat > "$tmp/bin/tar" <<'TAR'
#!/usr/bin/env bash
touch "$TAR_MARKER"
TAR
chmod +x "$tmp/bin/"*

if PATH="$tmp/bin:$PATH" TAR_MARKER="$tmp/tar-ran" "$root/scripts/install-zig.sh" "$tmp/install" >"$tmp/hash.out" 2>&1; then
  echo 'FAIL - a mismatched Zig archive was accepted' >&2
  exit 1
fi
grep -q 'FAILED' "$tmp/hash.out"
[[ ! -e "$tmp/tar-ran" && ! -e "$tmp/install" ]] || { echo 'FAIL - hash failure changed the install directory' >&2; exit 1; }

if PATH="$tmp/bin:$PATH" TEST_MACHINE=riscv64 TAR_MARKER="$tmp/unknown-tar" "$root/scripts/install-zig.sh" "$tmp/unknown-install" >"$tmp/arch.out" 2>&1; then
  echo 'FAIL - an unknown architecture was accepted' >&2
  exit 1
fi
grep -q 'unsupported machine architecture: riscv64' "$tmp/arch.out"
[[ ! -e "$tmp/unknown-install" && ! -e "$tmp/unknown-tar" ]] || { echo 'FAIL - unknown architecture changed files' >&2; exit 1; }

version=$(sed -n 's/^version=//p' "$root/scripts/install-zig.sh")
x86_64_sha256=$(sed -n 's/^x86_64_sha256=//p' "$root/scripts/install-zig.sh")
aarch64_sha256=$(sed -n 's/^aarch64_sha256=//p' "$root/scripts/install-zig.sh")
[[ $(grep -cF ".minimum_zig_version = \"$version\"" "$root/build.zig.zon") == 1 ]]
grep -qF "Zig $version が必要です" "$root/README.md"
grep -qF "Use Zig $version" "$root/CLAUDE.md"
grep -q install-zig.sh "$root/Dockerfile"
if grep -rnF -e "$version" -e "$x86_64_sha256" -e "$aarch64_sha256" "$root/Dockerfile" "$root/.github/workflows"; then
  echo 'FAIL - Dockerfile or workflow hardcodes the Zig version or checksum' >&2
  exit 1
fi
echo 'install-zig: ok'

#!/usr/bin/env bash
set -euo pipefail

version=0.17.1
x86_64_sha256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
aarch64_sha256=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795

if (($# != 1)); then
  echo "usage: $0 <dir>" >&2
  exit 2
fi

case "$(uname -m)" in
  x86_64) arch=x86_64; expected_sha256=$x86_64_sha256 ;;
  aarch64) arch=aarch64; expected_sha256=$aarch64_sha256 ;;
  *) echo "unsupported machine architecture: $(uname -m)" >&2; exit 1 ;;
esac

destination=$1
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
url="https://ziglang.org/download/${version}/zig-${arch}-linux-${version}.tar.xz"
curl -fsSL --retry 3 "$url" -o "$archive"
echo "$expected_sha256  $archive" | sha256sum -c -
mkdir -p "$destination"
tar -xJf "$archive" --strip-components=1 -C "$destination"

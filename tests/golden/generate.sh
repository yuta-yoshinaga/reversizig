#!/usr/bin/env bash
# Record the replies of reversigo with a fixed sequence in place of its random numbers.
# Usage: generate.sh <reversigo checkout> <tag>   (writes cpu_games.jsonl beside this script)
# The checkout is only read: the changes are made to a temporary copy.
set -euo pipefail
source_repo=${1:?usage: generate.sh <reversigo checkout> <tag>}
tag=${2:?usage: generate.sh <reversigo checkout> <tag>}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
git -C "$source_repo" archive "$tag" | tar x -C "$temp"
play="$temp/internal/domain/ReversiPlay.go"
sed -i -e 's/rand\.Intn(/PickN(/' -e '/"math\/rand"/d' "$play"
[[ $(grep -c 'PickN(' "$play") -eq 5 ]] || { echo "expected 5 random choices" >&2; exit 1; }
cp "$here/pick.go.txt" "$temp/internal/domain/pick.go"
cp "$here/generate_test.go.txt" "$temp/internal/infrastructure/web/generate_test.go"
(cd "$temp" && GOLDEN_OUT="$here/cpu_games.jsonl" go test ./internal/infrastructure/web -run '^TestGenerateGolden$' -count=1)

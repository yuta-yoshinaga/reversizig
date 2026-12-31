#!/usr/bin/env bash
# Tests of the skill scripts and of scripts/verify-deploy.sh, with stand-ins for zig, gh and curl.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { echo "ok - $1"; PASS=$((PASS+1)); }
bad() { echo "FAIL - $1"; cat "$TMP/out"; FAIL=$((FAIL+1)); }
check() { # name, exit code, command
  local label=$1 expected=$2 rc=0; shift 2
  "$@" >"$TMP/out" 2>&1 || rc=$?
  if [[ $rc == "$expected" ]]; then ok "$label"; else bad "$label: expected exit $expected, got $rc"; fi
}
last() { if [[ $(tail -n 1 "$TMP/out") == "$1" ]]; then ok "verdict $1"; else bad "expected the last line $1"; fi; }
says() { if grep -Fq -- "$1" "$TMP/out"; then ok "says $1"; else bad "expected '$1' in the output"; fi; }

# mutate.sh: the stand-in prints Zig test summaries in the supported formats.
mutate=$ROOT/.claude/skills/mutation-proof/scripts/mutate.sh
sample=$TMP/crlf.zig
printf 'OLD\r\nKEEP\r\n' > "$sample"
cat > "$TMP/zig-test" <<'CASE'
#!/usr/bin/env bash
passed() { echo "All $1 tests passed."; }
failed() { echo "$1 passed; 0 skipped; $2 failed."; }
if grep -q NEW "$1"; then
  case $2 in
    proven) echo 'run test 3 pass, 1 fail (4 total)'; exit 1 ;;
    buildfail) echo 'run test 55 pass, 1 fail (56 total)'; exit 1 ;;
    standalone) failed 8 3; exit 1 ;;
    skipped) echo '5 passed; 2 skipped; 0 failed.'; exit 0 ;;
    skipfail) echo '+- run test 54 pass, 1 skip, 1 fail (56 total)'; exit 1 ;;
    crash) echo '+- run test 56 pass, 1 crash (57 total)'; exit 1 ;;
    many) echo '+- run test 1 pass, 9 fail (10 total)'; exit 1 ;;
    panic) echo 'thread 42 panic: probe'; echo 'terminated with signal ABRT'; exit 134 ;;
    passing) passed 3; exit 0 ;;
    compile) echo 'error: expected type expression'; exit 1 ;;
    zero) echo 'No tests to run'; exit 1 ;;
    other) passed 3; exit 1 ;;
    broken) echo 'run test 2 pass, 1 fail (3 total)'; exit 1 ;;
  esac
fi
[[ $2 == broken ]] && { echo 'run test 2 pass, 1 fail (3 total)'; exit 1; }
[[ $2 == skipped ]] && { echo '5 passed; 2 skipped; 0 failed.'; exit 0; }
passed 11
CASE
chmod +x "$TMP/zig-test"
mutation() { check "mutation $1" "$2" bash "$mutate" "$sample" OLD NEW -- "$TMP/zig-test" "$sample" "$1"; last "$3"; }
mutation proven 0 PROVEN
mutation buildfail 0 PROVEN
mutation standalone 0 PROVEN
mutation skipped 1 'NOT PROVEN'
mutation skipfail 0 PROVEN
mutation crash 0 PROVEN
mutation many 0 PROVEN; says 'WARNING'
mutation panic 1 INCONCLUSIVE
mutation passing 1 'NOT PROVEN'
mutation compile 1 INCONCLUSIVE
mutation zero 1 INCONCLUSIVE
mutation other 1 INCONCLUSIVE
mutation broken 1 'BROKEN BASELINE'
if [[ $(od -An -c "$sample" | tr -d ' \n') == 'OLD\r\nKEEP\r\n' ]]; then ok 'bytes restored'; else bad 'bytes not restored'; fi
printf 'OLD OLD\r\n' > "$TMP/twice.zig"
check 'mutation refuses a literal that occurs twice' 3 bash "$mutate" "$TMP/twice.zig" OLD NEW -- true
check 'mutation refuses a literal that does not occur' 3 bash "$mutate" "$TMP/twice.zig" ABSENT NEW -- true
check 'mutation needs a command' 2 bash "$mutate" "$TMP/twice.zig" OLD NEW --
mkdir "$TMP/parent"; printf 'OLD\n' > "$TMP/parent/item.zig"
check 'mutation exits 4 when it cannot restore' 4 bash "$mutate" "$TMP/parent/item.zig" OLD NEW -- bash -c 'rm -rf "$1"; printf blocked > "$1"' _ "$TMP/parent"
backup=$(sed -n 's/.*backup kept at //p' "$TMP/out" | head -n 1)
if [[ -f $backup && $(cat "$backup") == OLD ]]; then ok 'the backup is kept'; rm -f "$backup"; else bad 'the backup is missing'; fi

# merge-gate.sh: every required check must have passed on the expected commit.
mkdir "$TMP/ghbin"
cat > "$TMP/ghbin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  'pr view') [[ $* == *headRefOid* ]] && echo "${GH_HEAD:-abc123}" || echo 0 ;;
  'pr checks') [[ ${GH_FAIL:-} != checks ]] || exit 1; echo "$GH_CHECKS" ;;
  api*) [[ ${GH_FAIL:-} != inline ]] || exit 1 ;;
esac
GH
chmod +x "$TMP/ghbin/gh"
gate=$ROOT/.claude/skills/land-pr/scripts/merge-gate.sh
required=('Hook Tests' 'Zig Tests' 'Coverage' 'Docker Image' 'Shared Page' 'Browser Tests')
checks() { # name of one check, its bucket (or `absent`), an extra check, its bucket
  local name bucket
  { for name in "${required[@]}"; do
      bucket=pass; [[ $name != "${1:-}" ]] || bucket=$2
      [[ $bucket == absent ]] || jq -nc --arg n "$name" --arg b "$bucket" '{name:$n,bucket:$b}'
    done
    [[ -z ${3:-} ]] || jq -nc --arg n "$3" --arg b "$4" '{name:$n,bucket:$b}'
  } | jq -sc .
}
merge() { # name, exit code, checks, more environment
  local label=$1 expected=$2 json=$3; shift 3
  check "merge gate $label" "$expected" env PATH="$TMP/ghbin:$PATH" GH_CHECKS="$json" "$@" bash "$gate" 1 abc123
  if [[ $expected == 0 ]]; then says 'VERDICT: gate passed'; else says 'VERDICT: BLOCKED'; fi
}
merge 'passes' 0 "$(checks)"
for name in "${required[@]}"; do
  merge "blocks without $name" 1 "$(checks "$name" absent)"
  merge "blocks when $name is skipped" 1 "$(checks "$name" skipping)"
done
merge 'blocks a failed check' 1 "$(checks 'Zig Tests' fail)"
merge 'blocks a pending check' 1 "$(checks 'Zig Tests' pending)"
merge 'blocks another failed check' 1 "$(checks '' '' CodeQL fail)"
merge 'blocks another pending check' 1 "$(checks '' '' CodeQL pending)"
merge 'allows a waiting Renovate update' 0 "$(checks '' '' renovate/stability-days pending)"
merge 'blocks a failed Renovate check' 1 "$(checks '' '' renovate/stability-days fail)"
merge 'blocks another commit' 1 "$(checks)" GH_HEAD=def456
merge 'blocks when the checks cannot be read' 1 "$(checks)" GH_FAIL=checks
merge 'blocks when the comments cannot be read' 1 "$(checks)" GH_FAIL=inline

# verify-deploy.sh with a fake site, and commits that change the site or only a document.
site=$TMP/site
git init -q "$site"
commit_site() {
  mkdir -p "$site/$(dirname "$1")"
  echo "$2" > "$site/$1"
  git -C "$site" add -- "$1"
  git -C "$site" -c user.name=t -c user.email=t@example.invalid commit -qm "$1"
  git -C "$site" rev-parse HEAD
}
mkdir "$TMP/sitebin"
printf '#!/usr/bin/env bash\n[[ $RUNS != down ]] || exit 7\necho "$RUNS"\n' > "$TMP/sitebin/curl"
chmod +x "$TMP/sitebin/curl"
verify() { # name, exit code, running commit, wanted commit, expected output
  check "verify-deploy $1" "$2" env -C "$site" PATH="$TMP/sitebin:$PATH" RUNS="$3" bash "$ROOT/scripts/verify-deploy.sh" https://site.invalid "$4" 0
  says "$5"
}
old=$(commit_site README.md one)
docs=$(commit_site README.md two)
verify 'accepts the commit itself' 0 "$docs" "$docs" "runs $docs"
verify 'accepts an older commit with the same site' 0 "$old" "$docs" 'no deploy was needed'
# Every path of the build filter of Render that CLAUDE.md lists changes the site.
filter=$(sed -n 's/.*Build Filter is `\([^`]*\)`.*/\1/p' "$ROOT/CLAUDE.md" | tr ',' '\n' | sed 's/^ *//; s|/\*\*$|/file|')
[[ $(wc -l <<<"$filter") -ge 6 ]] || bad 'the build filter is not in CLAUDE.md'
while IFS= read -r path; do
  before=$(git -C "$site" rev-parse HEAD)
  after=$(commit_site "$path" changed)
  verify "refuses the site before a change of $path" 1 "$before" "$after" "want $after"
done <<<"$filter"
new=$(git -C "$site" rev-parse HEAD)
check 'verify-deploy compares the whole site from a subdirectory' 1 env -C "$site/public" PATH="$TMP/sitebin:$PATH" RUNS="$old" bash "$ROOT/scripts/verify-deploy.sh" https://site.invalid "$new" 0
verify 'refuses a build without a commit' 1 unknown "$new" "runs 'unknown'"
verify 'refuses a site that does not answer' 1 down "$new" "runs 'no answer'"
verify 'refuses a commit it cannot find' 1 2222222222222222222222222222222222222222 "$new" "want $new"
verify 'refuses a short commit' 2 "$new" "${new:0:7}" 'not a full commit SHA'

echo "$PASS passed, $FAIL failed"
[[ $FAIL == 0 ]]

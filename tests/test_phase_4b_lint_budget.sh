#!/usr/bin/env bash
# tests/test_phase_4b_lint_budget.sh
#
# Tests for the memory-budgeted ShellCheck step of check_phase_4b_automation
# (#3032): scripts/lib/p4b-shellcheck-budget.sh. ShellCheck's extended analysis
# needed 10.8 GB on the unsplit 10,461-line suite and killed 7.9 GB private
# runners, so the suite is a driver plus parts under tests/phase_4b_automation/
# and every lint run is held to a max-RSS budget. Proves:
#   - the budget env var is honoured and invalid values fall back to 2048 MB
#   - a run over the budget FAILS and names the file; a run inside it passes
#     and prints its measured MB
#   - the parts directory is discovered fail-closed (empty, unsourced, missing,
#     duplicated and out-of-order parts all fail)
#   - missing python3 fails closed in CI and warns locally
#   - the real check_phase_4b_automation --check applies the guard
# ShellCheck itself is faked (a tiny script) for the deterministic cases; one
# case uses the real binary when it is installed. No network.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/scripts/lib/p4b-shellcheck-budget.sh"
CHECK="$ROOT/scripts/ci/check_phase_4b_automation"
[ -f "$LIB" ] || { echo "missing required lib: $LIB" >&2; exit 1; }
# shellcheck source=../scripts/lib/lint-tooling.sh
. "$ROOT/scripts/lib/lint-tooling.sh"
# shellcheck source=../scripts/lib/p4b-shellcheck-budget.sh
. "$LIB"

PASS=0; FAIL=0
pass() { echo "  PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-lint-budget.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Fake ShellCheck: exits 0 unless the file's name contains "dirty".
FAKE="$WORK/fake-bin"
mkdir -p "$FAKE"
cat > "$FAKE/shellcheck" <<'SH'
#!/usr/bin/env bash
for a in "$@"; do f="$a"; done
case "$f" in *dirty*) echo "In $f line 1: SC9999 (warning): fake finding"; exit 1 ;; esac
exit 0
SH
chmod +x "$FAKE/shellcheck"

# --- budget parsing -----------------------------------------------------------
echo "budget parsing"
b_ok=1
for v in "" abc 0 00 -5 1.5 "1 2" 9999999999 "0x10"; do
  got="$(P4B_SHELLCHECK_RSS_BUDGET_MB="$v" p4b_shellcheck_budget_mb)"
  [ "$got" = 2048 ] || { b_ok=0; fail "budget '$v' gave '$got', expected the 2048 default"; }
done
[ "$(env -u P4B_SHELLCHECK_RSS_BUDGET_MB bash -c ". '$LIB'; p4b_shellcheck_budget_mb")" = 2048 ] \
  || { b_ok=0; fail "unset budget is not 2048"; }
[ "$(P4B_SHELLCHECK_RSS_BUDGET_MB=512 p4b_shellcheck_budget_mb)" = 512 ] || { b_ok=0; fail "512 not honoured"; }
[ "$(P4B_SHELLCHECK_RSS_BUDGET_MB=0100 p4b_shellcheck_budget_mb)" = 100 ] || { b_ok=0; fail "leading zeros not stripped"; }
[ "$b_ok" -eq 1 ] && pass "invalid budgets fall back to 2048; valid ones are honoured"

# --- budget enforcement -------------------------------------------------------
echo "budget enforcement"
ENF="$WORK/enf"; mkdir -p "$ENF/sub"
printf '#!/usr/bin/env bash\ntrue\n' > "$ENF/sub/clean.sh"
printf '#!/usr/bin/env bash\ntrue\n' > "$ENF/sub/dirty.sh"

out="$(PATH="$FAKE:$PATH" P4B_SHELLCHECK_RSS_BUDGET_MB=1 p4b_shellcheck_lint_each "$ENF" "$ENF/sub/clean.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL: shellcheck sub/clean.sh: max RSS [0-9]* MB is over the 1 MB budget' <<< "$out"; then
  pass "a run over a 1 MB budget fails and names the file"
else
  fail "budget 1 should fail naming sub/clean.sh (rc=$rc): $out"
fi

out="$(PATH="$FAKE:$PATH" env -u P4B_SHELLCHECK_RSS_BUDGET_MB bash -c ". '$ROOT/scripts/lib/lint-tooling.sh'; . '$LIB'; p4b_shellcheck_lint_each '$ENF' '$ENF/sub/clean.sh'" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^shellcheck sub/clean.sh: max RSS [0-9]* MB (budget 2048 MB)$' <<< "$out"; then
  pass "the default budget passes and prints the measured MB"
else
  fail "default budget should pass with a per-file MB line (rc=$rc): $out"
fi

out="$(PATH="$FAKE:$PATH" p4b_shellcheck_lint_each "$ENF" "$ENF/sub/dirty.sh" "$ENF/sub/clean.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL: shellcheck exited 1 for sub/dirty.sh' <<< "$out" \
   && grep -q '^shellcheck sub/clean.sh: max RSS' <<< "$out"; then
  pass "a ShellCheck warning fails the step and the remaining files are still linted"
else
  fail "a warning should fail and still lint the next file (rc=$rc): $out"
fi

out="$(PATH="$FAKE:$PATH" p4b_shellcheck_lint_each "$ENF" "$ENF/sub/missing.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL: missing file to lint: sub/missing.sh' <<< "$out"; then
  pass "a missing file fails closed"
else
  fail "a missing file should fail (rc=$rc): $out"
fi

# Real ShellCheck, when installed: the wrapper must read a non-zero RSS from it.
if command -v shellcheck >/dev/null 2>&1; then
  out="$(P4B_SHELLCHECK_RSS_BUDGET_MB=1 p4b_shellcheck_lint_each "$ENF" "$ENF/sub/clean.sh" 2>&1)" && rc=0 || rc=$?
  out2="$(p4b_shellcheck_lint_each "$ENF" "$ENF/sub/clean.sh" 2>&1)" && rc2=0 || rc2=$?
  if [ "$rc" -ne 0 ] && [ "$rc2" -eq 0 ] && grep -q 'is over the 1 MB budget' <<< "$out"; then
    pass "the real shellcheck binary is measured: over a 1 MB budget fails, default passes"
  else
    fail "real shellcheck measurement wrong (rc=$rc rc2=$rc2): $out / $out2"
  fi
else
  echo "  SKIP: real shellcheck not installed"
fi

# --- python3 missing ------------------------------------------------------------
echo "python3 missing"
NOPY="$WORK/nopy"; mkdir -p "$NOPY"
for t in bash env mktemp rm cat; do ln -s "$(command -v "$t")" "$NOPY/$t"; done
cp "$FAKE/shellcheck" "$NOPY/shellcheck"
out="$(PATH="$NOPY" CI=true MERGEPATH_REQUIRE_SHELLCHECK='' p4b_shellcheck_lint_each "$ENF" "$ENF/sub/clean.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL: python3 is required to measure ShellCheck memory' <<< "$out"; then
  pass "missing python3 fails closed in CI"
else
  fail "missing python3 should fail in CI (rc=$rc): $out"
fi
out="$(PATH="$NOPY" CI='' MERGEPATH_REQUIRE_SHELLCHECK=0 p4b_shellcheck_lint_each "$ENF" "$ENF/sub/clean.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'WARN: python3 is not installed' <<< "$out"; then
  pass "missing python3 warns, still lints, and passes locally"
else
  fail "missing python3 should warn locally (rc=$rc): $out"
fi

# --- parts discovery --------------------------------------------------------------
echo "parts discovery"
mk_tree() { # <name> <driver-sourced names...> -- <names on disk...>
  local t="$WORK/tree-$1"; shift
  rm -rf "$t"; mkdir -p "$t/tests/phase_4b_automation"
  : > "$t/tests/test_phase_4b_automation.sh"
  while [ "$1" != -- ]; do
    printf '. "$ROOT/tests/phase_4b_automation/%s"\n' "$1" >> "$t/tests/test_phase_4b_automation.sh"; shift
  done
  shift
  for n in "$@"; do : > "$t/tests/phase_4b_automation/$n"; done
  printf '%s' "$t"
}
expect_fail() { # <label> <regex> <tree>
  local out rc=0
  out="$(p4b_suite_parts "$3" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] && grep -q "$2" <<< "$out"; then pass "$1"; else fail "$1 (rc=$rc): $out"; fi
}
t="$(mk_tree good 01-a.sh 02-b.sh -- 01-a.sh 02-b.sh)"
if p4b_suite_parts "$t" >/dev/null && [ "$P4B_SUITE_PARTS" = $'tests/phase_4b_automation/01-a.sh\ntests/phase_4b_automation/02-b.sh\n' ]; then
  pass "a consistent driver and parts directory is accepted, in order"
else
  fail "a consistent tree should be accepted (got: $P4B_SUITE_PARTS)"
fi
expect_fail "an empty parts directory fails" 'holds no \*.sh part' "$(mk_tree empty --)"
t="$(mk_tree extra 01-a.sh -- 01-a.sh 02-b.sh)"
out="$(p4b_suite_parts "$t" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -q 'WARN: tests/phase_4b_automation/02-b.sh is not sourced' <<< "$out" \
   && p4b_suite_parts "$t" >/dev/null && [ "$P4B_SUITE_PARTS" = $'tests/phase_4b_automation/01-a.sh\n' ]; then
  pass "on a consumer an unsourced extra file warns and is left out of the suite (kit allow-extras)"
else
  fail "an unsourced extra on a consumer should warn, not fail (rc=$rc): $out"
fi
t="$(mk_tree hubextra 01-a.sh -- 01-a.sh 02-b.sh)"; mkdir -p "$t/scripts"; : > "$t/scripts/sync-to-downstream.sh"
expect_fail "on the hub a part the driver never sources fails" '02-b.sh is not sourced' "$t"
expect_fail "a sourced part that is missing fails" '03-c.sh, which does not exist' "$(mk_tree gone 01-a.sh 03-c.sh -- 01-a.sh)"
expect_fail "a part sourced twice fails" 'more than once' "$(mk_tree dup 01-a.sh 01-a.sh -- 01-a.sh)"
expect_fail "parts sourced out of order fail" 'out of file-name order' "$(mk_tree order 02-b.sh 01-a.sh -- 01-a.sh 02-b.sh)"
expect_fail "a driver that sources nothing fails" 'sources no part' "$(mk_tree none -- 01-a.sh)"
rm -rf "$WORK/tree-nodir/tests"; mkdir -p "$WORK/tree-nodir/tests"; : > "$WORK/tree-nodir/tests/test_phase_4b_automation.sh"
expect_fail "a missing parts directory fails" 'tests/phase_4b_automation/ is missing' "$WORK/tree-nodir"
expect_fail "a missing driver fails" 'missing required test' "$WORK/tree-nodriver"

# The real tree is consistent.
if p4b_suite_parts "$ROOT" >/dev/null; then
  pass "the real tests/phase_4b_automation/ matches what the driver sources"
else
  fail "the real tree is inconsistent: $(p4b_suite_parts "$ROOT" 2>&1)"
fi

# --- the real check applies the guard -----------------------------------------------
echo "check_phase_4b_automation --check"
out="$(PATH="$FAKE:$PATH" P4B_SHELLCHECK_RSS_BUDGET_MB=1 "$CHECK" --check 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'FAIL: shellcheck tests/phase_4b_automation/01-modes-publication.sh: max RSS [0-9]* MB is over the 1 MB budget' <<< "$out" \
   && grep -q 'check_phase_4b_automation: FAIL' <<< "$out"; then
  pass "--check fails with a 1 MB budget and names the part that is over it"
else
  fail "--check should fail over a 1 MB budget (rc=$rc): $(printf '%s' "$out" | tail -5)"
fi
out="$(PATH="$FAKE:$PATH" env -u P4B_SHELLCHECK_RSS_BUDGET_MB "$CHECK" --check 2>&1)" && rc=0 || rc=$?
n_lines="$(grep -c '^shellcheck .*: max RSS [0-9]* MB (budget 2048 MB)$' <<< "$out" || true)"
# Count the parts the driver sources (the set --check lints), not the files on
# disk: a consumer may keep unsourced extras in this allow-extras kit.
p4b_suite_parts "$ROOT" >/dev/null || true
parts="$(grep -c . <<< "$P4B_SUITE_PARTS" || true)"
if [ "$rc" -eq 0 ] && [ "$n_lines" -ge $((parts + 1)) ] \
   && grep -q '^shellcheck tests/phase_4b_automation/15-.*max RSS' <<< "$out"; then
  pass "--check passes at the default budget and prints one MB line per linted file ($n_lines lines, $parts parts)"
else
  fail "--check should pass at the default budget (rc=$rc, mb lines=$n_lines): $(printf '%s' "$out" | tail -5)"
fi

echo
echo "Summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

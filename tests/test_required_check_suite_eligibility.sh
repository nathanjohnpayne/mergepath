#!/usr/bin/env bash
# Tests for scripts/required-check-suite-eligibility.sh (#1261).
#
# The helper applies GitHub's documented rule for required status checks:
# only the latest check suite of each workflow counts, so a Checks-API run
# that GitHub attached to an older suite of a workflow with a newer run on
# the head does not count. Fixtures model the fleet shapes measured on
# 2026-12-30: friends-and-family-billing#726 (the shared suite superseded by
# a later run of the same workflow and event), fiveacross#2055 (a newer run
# of the same workflow under a different event does not supersede), and the
# ordinary counted and failing cases. A stub gh serves the fixtures by
# endpoint and records every call.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$ROOT/scripts/required-check-suite-eligibility.sh"
[ -x "$HELPER" ] || { echo "missing or non-executable $HELPER" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "test_required_check_suite_eligibility: ERROR (jq is required)" >&2; exit 1; }

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/required-check-suite-eligibility-test.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT

PASS=0
FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

SHA=0123456789abcdef0123456789abcdef01234567
STUB="$WORKDIR/bin"
mkdir -p "$STUB"
# Fixture layout under $FX: pr.json, branch.json, runs.json (pages of
# workflow runs), statuses.json (pages of commit statuses), and
# checks/<context with spaces as _>.json (pages of check runs). FX_FAIL makes
# any call whose argv contains it fail.
cat >"$STUB/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FX/calls.log"
if [ -n "${FX_FAIL:-}" ]; then
  case "$*" in *"$FX_FAIL"*) echo "HTTP 502" >&2; exit 1 ;; esac
fi
[ "${1:-}" = api ] || exit 1
endpoint="" check_name=""
for arg in "$@"; do
  case "$arg" in
    repos/*) endpoint=$arg ;;
    check_name=*) check_name=${arg#check_name=} ;;
  esac
done
case "$endpoint" in
  repos/o/r/pulls/7) cat "$FX/pr.json" ;;
  repos/o/r/branches/*) cat "$FX/branch.json" ;;
  repos/o/r/actions/runs) cat "$FX/runs.json" ;;
  repos/o/r/commits/*/statuses) cat "$FX/statuses.json" ;;
  repos/o/r/commits/*/check-runs)
    f="$FX/checks/$(printf '%s' "$check_name" | tr ' ' _).json"
    if [ -f "$f" ]; then cat "$f"; else echo '[{"total_count":0,"check_runs":[]}]'; fi
    ;;
  *) echo "unexpected endpoint: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$STUB/gh"

GHA=15368
# fixture <name>: a fresh fixture directory with one required context set.
fixture() {
  FX="$WORKDIR/$1"
  rm -rf "$FX"
  mkdir -p "$FX/checks"
  : >"$FX/calls.log"
  printf '{"head":{"sha":"%s"},"base":{"ref":"main"}}' "$SHA" >"$FX/pr.json"
  required '[{"context":"Codex P1 unresolved threads","app_id":15368},{"context":"Label Gate","app_id":15368}]'
  echo '[[]]' >"$FX/statuses.json"
  export FX
}
required() {  # <checks json>
  jq -n --argjson c "$1" \
    '{protected: true, protection: {required_status_checks: {checks: $c, contexts: [$c[].context]}}}' \
    >"$FX/branch.json"
}
# runs <workflow-run json objects...>: one page of workflow runs.
runs() {
  jq -s '[{total_count: length, workflow_runs: .}]' <<<"$*" >"$FX/runs.json"
}
wrun() {  # <run id> <workflow id> <event> <suite id> [name]
  printf '{"id":%s,"workflow_id":%s,"event":"%s","check_suite_id":%s,"name":"%s"}\n' \
    "$1" "$2" "$3" "$4" "${5:-Workflow $2}"
}
crun() {  # <run id> <suite id> <status> <conclusion|null> [app id] [app slug]
  local c=$4
  [ "$c" = null ] || c="\"$c\""
  printf '{"id":%s,"status":"%s","conclusion":%s,"check_suite":{"id":%s},"app":{"id":%s,"slug":"%s"}}\n' \
    "$1" "$3" "$c" "$2" "${5:-$GHA}" "${6:-github-actions}"
}
checks() {  # <context> <check-run json objects...>: one page for that context
  local ctx=$1
  shift
  jq -s '[{total_count: length, check_runs: .}]' <<<"$*" \
    >"$FX/checks/$(printf '%s' "$ctx" | tr ' ' _).json"
}
helper() {  # runs the helper on o/r#7; sets OUT and RC
  set +e
  OUT=$(PATH="$STUB:$PATH" "$HELPER" o/r 7 2>&1)
  RC=$?
  set -e
}
expect() {  # <label> <rc> <needle...>
  local label=$1 rc=$2 needle bad=""
  shift 2
  [ "$RC" = "$rc" ] || bad="rc=$RC (want $rc)"
  for needle in "$@"; do
    grep -qF -- "$needle" <<<"$OUT" || bad="$bad missing '$needle'"
  done
  if [ -z "$bad" ]; then pass "$label"; else fail "$label: $bad; output:
$OUT"; fi
}
refute() {  # <label> <needle>
  if grep -qF -- "$2" <<<"$OUT"; then fail "$1: unexpected '$2'; output:
$OUT"; else pass "$1"; fi
}

# The f&f#726 shape. The Checks-API run of Codex P1 sits in the suite of
# Auto-clear run 100, and Auto-clear ran again on the head (run 101) with the
# same event. Label Gate's job-native run is in that newer suite.
shared_superseded() {
  fixture "$1"
  runs "$(wrun 100 1 pull_request_target 1000 'Auto-clear blocking labels')" \
       "$(wrun 101 1 pull_request_target 1001 'Auto-clear blocking labels')" \
       "$(wrun 200 2 pull_request 2000 'Codex P1 Gate relay')"
  checks "Codex P1 unresolved threads" "$(crun 9001 1000 completed success)"
  checks "Label Gate" "$(crun 9002 1001 completed success)"
}

shared_superseded stale
helper
expect "a Checks-API run in a superseded suite is IGNORED, and the PR is unsatisfied" 1 \
  "IGNORED   Codex P1 unresolved threads" \
  "suite 1000 of 'Auto-clear blocking labels' (run 100, pull_request_target), superseded by run 101" \
  "PASS      Label Gate" \
  "republishing does not help" \
  "verdict: 1 required context(s) not satisfied."
grep -q "check_name=Codex P1 unresolved threads" "$FX/calls.log" \
  && grep -q "filter=latest" "$FX/calls.log" \
  && grep -q "head_sha=$SHA" "$FX/calls.log" \
  && grep -q "repos/o/r/branches/main" "$FX/calls.log" \
  && pass "reads the base branch, the head's workflow runs and GitHub's latest run per suite" \
  || fail "unexpected reads: $(cat "$FX/calls.log")"
grep -q "/protection" "$FX/calls.log" \
  && fail "read the admin-only protection endpoint" \
  || pass "never reads the admin-only protection endpoint"

# Without the newer Auto-clear run the shared suite is current, so it counts.
shared_superseded current
runs "$(wrun 100 1 pull_request_target 1000 'Auto-clear blocking labels')" \
     "$(wrun 200 2 pull_request 1001 'Codex P1 Gate relay')"
helper
expect "the same run counts while its suite is the latest of its workflow" 0 \
  "PASS      Codex P1 unresolved threads" "verdict: every required context counts as green."
refute "a counted head prints no recovery advice" "republishing"

# fiveacross#2055: the newer run of the suite's workflow has another event, so
# both suites are current.
shared_superseded per_event
runs "$(wrun 100 1 pull_request 1000 'repo-lint-local')" \
     "$(wrun 101 1 push 1001 'repo-lint-local')"
helper
expect "latest is chosen per workflow and event: a newer push run supersedes no pull_request suite" 0 \
  "PASS      Codex P1 unresolved threads"

# A newer run under an event GitHub does not evaluate supersedes nothing.
shared_superseded dispatch
runs "$(wrun 100 1 pull_request_target 1000)" "$(wrun 101 1 workflow_dispatch 1002)" \
     "$(wrun 200 2 pull_request 1001)"
helper
expect "a newer workflow_dispatch run does not supersede an evaluated suite" 0 \
  "PASS      Codex P1 unresolved threads"

# A suite whose only run was triggered by an event GitHub does not evaluate
# never counts.
shared_superseded unevaluated
runs "$(wrun 100 1 schedule 1000 'Sweep')" "$(wrun 101 2 pull_request 1001)"
helper
expect "a suite of an unevaluated event does not count" 1 \
  "IGNORED   Codex P1 unresolved threads" \
  "suite 1000 of 'Sweep' (run 100, schedule), an event GitHub does not evaluate for pull requests"

# A red Checks-API run in a superseded suite does not block either: the
# context passes on its job-native run, and the output says the red was
# not counted (the #2247 lineage assumption does not hold on such a head).
shared_superseded stale_red
checks "Codex P1 unresolved threads" "$(crun 9001 1000 completed failure)" "$(crun 9003 1001 completed success)"
helper
expect "a red run in a superseded suite counts neither way" 0 \
  "PASS      Codex P1 unresolved threads (a non-green run in a superseded suite does not count either way)"

# Counted failure and pending.
shared_superseded failing
checks "Label Gate" "$(crun 9002 1001 completed failure)"
helper
expect "a counted failure is FAILING" 1 "FAILING   Label Gate: counted run(s) failure×1"
shared_superseded pending
checks "Label Gate" "$(crun 9002 1001 in_progress null)"
helper
expect "a counted run in progress is PENDING" 1 "PENDING   Label Gate"

# Absent context.
shared_superseded absent
rm -f "$FX/checks/Label_Gate.json"
helper
expect "a context with no run on the head is EXPECTED" 1 "EXPECTED  Label Gate: no run of this name on the head"

# App pinning: another app's run of a pinned context is not this context.
shared_superseded pinned
checks "Label Gate" "$(crun 9002 77 completed success 999 some-other-app)"
helper
expect "a run from an app other than the pinned one does not satisfy the context" 1 "EXPECTED  Label Gate"

# Unpinned context: another app's check run counts, and so does a commit status.
shared_superseded unpinned
required '[{"context":"Codex P1 unresolved threads","app_id":15368},{"context":"Label Gate","app_id":null}]'
runs "$(wrun 100 1 pull_request_target 1000)" "$(wrun 200 2 pull_request 1001)"
checks "Label Gate" "$(crun 9002 77 completed success 999 some-other-app)"
helper
expect "an unpinned context counts another app's run" 0 "PASS      Label Gate"
grep -q "commits/$SHA/statuses" "$FX/calls.log" && pass "an unpinned context reads commit statuses" \
  || fail "an unpinned context did not read commit statuses"
shared_superseded status_only
required '[{"context":"Label Gate","app_id":null}]'
rm -f "$FX/checks/Label_Gate.json"
echo '[[{"context":"Label Gate","state":"success"},{"context":"Label Gate","state":"failure"}]]' >"$FX/statuses.json"
helper
expect "an unpinned context is met by its latest commit status" 0 "PASS      Label Gate"
echo '[[{"context":"Label Gate","state":"pending"}]]' >"$FX/statuses.json"
helper
expect "a pending latest commit status is PENDING" 1 "PENDING   Label Gate"

# A github-actions run in a suite with no listed workflow run is counted, and
# the output says so rather than claiming it is ignored.
shared_superseded unmapped
checks "Codex P1 unresolved threads" "$(crun 9001 5555 completed success)"
helper
expect "a run in an unlisted Actions suite is counted and flagged" 0 \
  "PASS      Codex P1 unresolved threads [1 run(s) in a suite with no listed workflow run, counted]"

# Pagination: workflow runs and check runs over several pages.
shared_superseded paged
printf '%s\n' "[$(jq -s '{total_count: 3, workflow_runs: .}' <<<"$(wrun 100 1 pull_request_target 1000)"),$(jq -s '{total_count: 3, workflow_runs: .}' <<<"$(wrun 101 1 pull_request_target 1001) $(wrun 200 2 pull_request 2000)")]" >"$FX/runs.json"
printf '%s\n' "[$(jq -s '{total_count: 2, check_runs: .}' <<<"$(crun 9001 1000 completed success)"),$(jq -s '{total_count: 2, check_runs: .}' <<<"$(crun 9004 2000 completed failure)")]" \
  >"$FX/checks/Codex_P1_unresolved_threads.json"
helper
expect "every page counts: a counted failure on page two is found" 1 "FAILING   Codex P1 unresolved threads"
grep -q -- "--paginate --slurp" "$FX/calls.log" && pass "list reads paginate" || fail "list reads do not paginate"

# No required checks.
shared_superseded none
echo '{"protected":false}' >"$FX/branch.json"
helper
expect "a branch without required checks has nothing to evaluate" 0 "requires no status checks"

# Every read failure is "not established", exit 3.
for failing in "repos/o/r/pulls/7" "repos/o/r/branches/main" "repos/o/r/actions/runs" "check_name=Label Gate"; do
  shared_superseded "fail_$(printf '%s' "$failing" | tr -c 'A-Za-z0-9' _)"
  FX_FAIL="$failing" helper
  expect "a failed read ($failing) is not established" 3 "not established:"
done
shared_superseded fail_status
required '[{"context":"Label Gate","app_id":null}]'
FX_FAIL="/statuses" helper
expect "a failed commit-status read is not established" 3 "not established: could not read the commit statuses"
shared_superseded malformed
echo 'not json' >"$FX/runs.json"
helper
expect "a malformed answer is not established" 3 "not established:"
# Malformed but successful answers are not established either (CodeRabbit
# on #3069): a null branch, a page without its array, or a run without the
# fields the rule keys on must not read as missing evidence.
shape_case() {  # <label> <file under $FX> <json>
  shared_superseded "shape_$(printf '%s' "$1" | tr -c 'A-Za-z0-9' _)"
  required '[{"context":"Codex P1 unresolved threads","app_id":15368},{"context":"Label Gate","app_id":null}]'
  printf '%s\n' "$3" >"$FX/$2"
  helper
  expect "$1 is not established" 3 "not established:"
}
shape_case "a null branch answer" branch.json 'null'
shape_case "a protected branch without required_status_checks" branch.json '{"protected":true,"protection":{}}'
shape_case "required checks that are not an array" branch.json '{"protected":true,"protection":{"required_status_checks":{"checks":{},"contexts":[]}}}'
shape_case "a workflow-runs page without workflow_runs" runs.json '[{}]'
shape_case "a workflow run without check_suite_id" runs.json '[{"total_count":1,"workflow_runs":[{"id":1,"workflow_id":1,"event":"push"}]}]'
shape_case "a check-runs page without check_runs" checks/Codex_P1_unresolved_threads.json '[{}]'
shape_case "a check run without its suite" checks/Codex_P1_unresolved_threads.json '[{"total_count":1,"check_runs":[{"id":1,"status":"completed","conclusion":"success","app":{"id":15368,"slug":"github-actions"}}]}]'
shape_case "a statuses page that is not an array" statuses.json '[{}]'
shape_case "a status without state" statuses.json '[[{"context":"Label Gate"}]]'
# Valid empty listings stay valid.
shared_superseded empty_listings
runs
echo '[{"total_count":0,"check_runs":[]}]' >"$FX/checks/Codex_P1_unresolved_threads.json"
rm -f "$FX/checks/Label_Gate.json"
helper
expect "valid empty listings are evidence, not malformed" 1 "EXPECTED  Codex P1 unresolved threads" "EXPECTED  Label Gate"

# GitHub treats commit-status contexts case-insensitively.
shared_superseded status_case
required '[{"context":"Label Gate","app_id":null}]'
rm -f "$FX/checks/Label_Gate.json"
echo '[[{"context":"label gate","state":"success"}]]' >"$FX/statuses.json"
helper
expect "a commit status matches its required context regardless of case" 0 "PASS      Label Gate"

# A pinned context: a status cannot be attributed to an app, so a non-green
# same-name status keeps a green check run from reading PASS (CodeRabbit on
# #3069); a green one, or a status of another name, changes nothing.
shared_superseded pinned_status
echo '[[{"context":"Label Gate","state":"failure"}]]' >"$FX/statuses.json"
helper
expect "a pinned context with a failing same-name status is UNKNOWN, not PASS" 1 \
  "UNKNOWN   Label Gate: its counted run(s) are green, but a same-name commit status reads failure"
grep -q "commits/$SHA/statuses" "$FX/calls.log" && pass "pinned-only contexts still read commit statuses" \
  || fail "pinned-only contexts did not read commit statuses"
echo '[[{"context":"Label Gate","state":"success"},{"context":"Other","state":"failure"}]]' >"$FX/statuses.json"
helper
expect "a green same-name status leaves a pinned context PASS" 1 "PASS      Label Gate"
shared_superseded pinned_status_read_fail
FX_FAIL="/statuses" helper
expect "a failed status read is not established for pinned contexts too" 3 "not established: could not read the commit statuses"

# The advice names the producers that can still clear an IGNORED context.
shared_superseded advice
helper
expect "the IGNORED advice lists the counted producers" 1 \
  "a job-native run in a current" "a commit status GitHub counts for the context" "owner-authorized admin merge (#1261)"

shared_superseded no_head
echo '{"head":{"sha":"abc"},"base":{"ref":"main"}}' >"$FX/pr.json"
helper
expect "a PR without a readable head is not established" 3 "has no readable head SHA"

# Usage.
for args in "" "o/r" "o/r 7 8" "nope 7" "o/r 0" "o/r 7x" "o/r -7"; do
  set +e
  # shellcheck disable=SC2086 # deliberate word splitting of the argument list
  PATH="$STUB:$PATH" "$HELPER" $args >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" = 2 ] && pass "usage error for '$args'" || fail "usage '$args': rc=$rc (want 2)"
done

echo ""
echo "test_required_check_suite_eligibility: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

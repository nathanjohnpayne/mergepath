#!/usr/bin/env bash
# tests/test_wave_audit.sh
#
# Unit tests for scripts/wave-audit.sh (#662): watermark chaining, curated
# scope building, config fail-closed validation, orchestrator dispatch env,
# and the tag-advance rules (APPROVED and empty-scope advance; findings,
# unavailable, and --dry-run never advance).
#
# Strategy: no network, no gh, no real models. A scratch canonical repo (with
# a local bare "origin" for tag pushes) stands in for mergepath via
# WAVE_AUDIT_REPO_DIR; the orchestrator is a fake injected via
# WAVE_AUDIT_ORCHESTRATOR that records argv + P4B_* env + the curated diff.
# Bash 3.2 portable.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WA="$ROOT/scripts/wave-audit.sh"
[ -f "$WA" ] || { echo "missing required path: $WA" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available" >&2; exit 0; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wave-audit-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export FAKE_POLICY_ARGS_LOG="$WORK/policy-args"

# Wave dispatch models the trusted verifier boundary. The actual Git byte
# comparison is exercised by test_marker_provenance.py, not duplicated here.
mkdir -p "$WORK/trusted/scripts/workflow" "$WORK/trusted/scripts/lib"
cp "$WA" "$WORK/trusted/scripts/wave-audit.sh"
# #2771: the canary Codex binding reads request generations with this library.
cp "$ROOT/scripts/lib/codex-request-evidence.sh" "$WORK/trusted/scripts/lib/"
WA="$WORK/trusted/scripts/wave-audit.sh"
cat > "$WORK/trusted/scripts/workflow/resolve_base_policy.sh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${FAKE_POLICY_ARGS_LOG:-/dev/null}"
policy=$(mktemp)
printf 'author_identity: nathanjohnpayne\n' > "$policy"
printf '%s\n' "$policy"
SH
cat > "$WORK/trusted/scripts/workflow/verify-live-propagation.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
jq -e --arg head "$3" --arg base "$4" '.head.sha == $head and .base.sha == $base' >/dev/null || exit 2
[ -f "$5" ] || exit 2
case "${FAKE_LANE:-good}" in good) exit 0 ;; modified) exit 1 ;; *) exit 2 ;; esac
SH

PASS=0; FAIL=0
pass() { echo "  PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# --- scratch canonical repo + bare origin -----------------------------------
CANON="$WORK/canon"
git init -q "$CANON"
git -C "$CANON" config user.email test@example.invalid
git -C "$CANON" config user.name "wave-audit-test"
git -C "$CANON" config commit.gpgsign false
git -C "$CANON" config tag.gpgsign false
mkdir -p "$CANON/scripts" "$CANON/tests" "$CANON/docs" "$CANON/newdir"
cat > "$CANON/.mergepath-sync.yml" <<'YAML'
consumers: []
paths:
  - path: scripts/
    type: kit
    consumers: all
  - path: tests/
    type: kit
    consumers: all
  - path: docs/
    type: canonical
    consumers: all
YAML
printf 'a v1\n' > "$CANON/scripts/a.sh"
printf 't v1\n' > "$CANON/tests/t.sh"
printf 'd v1\n' > "$CANON/docs/d.md"
printf 'legacy v1 predates every audit range\n' > "$CANON/newdir/legacy.txt"
git -C "$CANON" add -A && git -C "$CANON" commit -qm c1
C1="$(git -C "$CANON" rev-parse HEAD)"
printf 'a v2\n' > "$CANON/scripts/a.sh"
printf 'b v1\n' > "$CANON/scripts/b.sh"
printf 't v2\n' > "$CANON/tests/t.sh"
printf 'd v2\n' > "$CANON/docs/d.md"
git -C "$CANON" add -A && git -C "$CANON" commit -qm c2
C2="$(git -C "$CANON" rev-parse HEAD)"
printf 'a v3\n' > "$CANON/scripts/a.sh"
git -C "$CANON" add -A && git -C "$CANON" commit -qm c3
C3="$(git -C "$CANON" rev-parse HEAD)"
printf 't v3\n' > "$CANON/tests/t.sh"
git -C "$CANON" add -A && git -C "$CANON" commit -qm c4
C4="$(git -C "$CANON" rev-parse HEAD)"
printf 'a v5\n' > "$CANON/scripts/a.sh"
git -C "$CANON" add -A && git -C "$CANON" commit -qm c5
C5="$(git -C "$CANON" rev-parse HEAD)"
# c6: manifest gains newdir/ — a PRE-EXISTING path newly put in scope
# (nothing under newdir/ changes in any range; only the manifest does).
cat >> "$CANON/.mergepath-sync.yml" <<'YAML'
  - path: newdir/
    type: kit
    consumers: all
YAML
git -C "$CANON" add -A && git -C "$CANON" commit -qm c6
C6="$(git -C "$CANON" rev-parse HEAD)"

REMOTE="$WORK/remote.git"
git init -q --bare "$REMOTE"
git -C "$CANON" remote add origin "$REMOTE"

remote_has_tag() { git ls-remote --tags "$REMOTE" "refs/tags/wave-audit-pass/$1" | grep -q .; }

# --- fake orchestrator --------------------------------------------------------
CAPTURE="$WORK/capture"
FAKE_ORCH="$WORK/fake-orch.sh"
cat > "$FAKE_ORCH" <<'FAKE'
#!/usr/bin/env bash
set -eu
: "${CAPTURE:?}"
printf '%s\n' "$@" > "$CAPTURE/args"
env | grep '^P4B_' | sort > "$CAPTURE/env" || true
prev=""
for a in "$@"; do
  [ "$prev" = "--diff-file" ] && cp "$a" "$CAPTURE/diff"
  prev="$a"
done
if [ "${FAKE_ORCH_JSON:-}" = retained-tripwire ]; then
  if printf '%s\n' "$@" | grep -Fxq -- --retain-evidence; then
    printf '{"human_tiebreaker_required":true,"review_posted":false,"barrier":{"tripwire":{"tripwires":["authorization-policy-publisher-or-credentials"]}}}\n'
    exit 8
  fi
  FAKE_ORCH_JSON=clean
fi
# FAKE_ORCH_OVERRIDE adds the orchestrator's admin override fields (#2633).
{ case "${FAKE_ORCH_JSON:-}" in
  clean)
    jq -n --arg head "${FAKE_ORCH_HEAD:-}" \
      '{dry_run:true,review_posted:false,head_sha:$head,direction:"codex-reviews-claude",
        reviewer_identity:"nathanpayne-claude",adapter:"fake-claude",repo:"owner/consumer",
        pr_number:82,reviewer_effort:"high",adapter_timeout_seconds:900,
        usage_source:"fixture",token_count:123,
        validated_verdict:{verdict:"APPROVED",findings:[],summary:"clean historical chunk"}}'
    ;;
  advisory)
    jq -n --arg head "${FAKE_ORCH_HEAD:-}" \
      '{dry_run:true,review_posted:false,head_sha:$head,direction:"codex-reviews-claude",
        reviewer_identity:"nathanpayne-claude",adapter:"fake-claude",
        validated_verdict:{verdict:"APPROVED",findings:[{priority:"P3",body:"advisory"}],summary:"approval with advisory"}}'
    ;;
  changes)
    jq -n --arg head "${FAKE_ORCH_HEAD:-}" \
      '{dry_run:true,review_posted:false,head_sha:$head,direction:"codex-reviews-claude",
        reviewer_identity:"nathanpayne-claude",adapter:"fake-claude",
        validated_verdict:{verdict:"CHANGES_REQUESTED",findings:[{priority:"P1",body:"fix"}],summary:"findings"}}'
    ;;
  unavailable)
    # #2879: the exit 4 summary with the barrier escalation it carries.
    jq -n '{fell_back_to_manual:true,review_posted:false,
      reason:"external review barrier (pre-adapter): external review did not reach the current head within 1245s",
      barrier_escalation:{reason:"external review did not reach the current head within 1245s",codex:"not-yet",
        codex_evidence:"wave-request-other-request-after-bound",coderabbit:"reported",
        wave_binding:{state:"hold",reason:"other-request-after-bound",requests:[9001,9002],runs:[]}}}'
    ;;
esac; } | if [ -n "${FAKE_ORCH_OVERRIDE:-}" ]; then
  jq -c '. + {admin_overridden:[{decision:"human-tiebreaker",tripwires:["reviewer-address"]}],
    admin_override_quote:"Owner: run it"}'
else cat; fi
exit "${FAKE_ORCH_EXIT:-0}"
FAKE
chmod +x "$FAKE_ORCH"

# --- fake Codex signal check, requester and comment reader (#2771) -------------
# The check records the barrier's overrides and exits FAKE_CODEX_CHECK_EXIT
# (default 1: Codex has not spoken). The requester records its argv and gate,
# prints {"trigger_posted": FAKE_TRIGGER_POSTED}, and exits
# FAKE_CODEX_REQUEST_EXIT. The reader serves FAKE_CANARY_COMMENTS before the
# requester runs and FAKE_CANARY_COMMENTS_AFTER once it has, so a post shows
# up as a new author request (default: request 9001).
FAKE_CODEX_CHECK="$WORK/fake-codex-check.sh"
cat > "$FAKE_CODEX_CHECK" <<'FAKE'
#!/usr/bin/env bash
: "${CAPTURE:?}"
printf '%s skip_ci=%s require=%s sub=%s\n' "$*" "${CODEX_REVIEW_CHECK_SKIP_CI:-unset}" \
  "${CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD:-unset}" "${CODEX_REVIEW_CHECK_ALLOW_PHASE_4B_SUBSTITUTE:-unset}" \
  >> "$CAPTURE/codex-check"
exit "${FAKE_CODEX_CHECK_EXIT:-1}"
FAKE
chmod +x "$FAKE_CODEX_CHECK"
FAKE_CODEX_REQ="$WORK/fake-codex-request.sh"
cat > "$FAKE_CODEX_REQ" <<'FAKE'
#!/usr/bin/env bash
: "${CAPTURE:?}"
printf '%s GATED=%s\n' "$*" "${MERGEPATH_PHASE_4A_GATED:-unset}" >> "$CAPTURE/codex-request"
printf '{"trigger_posted":%s}\n' "${FAKE_TRIGGER_POSTED:-true}"
exit "${FAKE_CODEX_REQUEST_EXIT:-0}"
FAKE
chmod +x "$FAKE_CODEX_REQ"
FAKE_COMMENTS_GH="$WORK/fake-comments-gh"
cat > "$FAKE_COMMENTS_GH" <<'FAKE'
#!/usr/bin/env bash
: "${CAPTURE:?}"
[ "${FAKE_COMMENTS_EXIT:-0}" = 0 ] || exit "$FAKE_COMMENTS_EXIT"
case "$*" in
  *"/issues/comments/"*)
    # #2879: the release record read back. FAKE_READBACK picks a defect.
    [ -e "$CAPTURE/last-comment" ] || exit 1
    login="${FAKE_READBACK_LOGIN:-nathanpayne-claude}"
    issue="https://api.github.com/repos/${FAKE_READBACK_REPO:-owner/consumer}/issues/${FAKE_READBACK_PR:-82}"
    case "${FAKE_READBACK:-good}" in
      good) jq -Rsc --arg l "$login" --arg i "$issue" '{user:{login:$l},issue_url:$i,body:.}' "$CAPTURE/last-comment" ;;
      no-quote) jq -nc --arg l "$login" --arg i "$issue" '{user:{login:$l},issue_url:$i,body:"<!-- mergepath-wave-audit-release:v1 {} -->"}' ;;
      missing) exit 1 ;;
    esac ;;
  *"/comments"*)
    if [ -e "$CAPTURE/codex-request" ]; then
      # A brace inside ${var:-word} would end the expansion early.
      default_after='[[{"id":9001,"user":{"login":"nathanjohnpayne"},"body":"@codex review","created_at":"2026-10-29T12:00:00Z"}]]'
      printf '%s\n' "${FAKE_CANARY_COMMENTS_AFTER:-$default_after}"
    else
      printf '%s\n' "${FAKE_CANARY_COMMENTS:-[[]]}"
    fi ;;
  *"/reviews"*)
    # #2879: the canary's reviews, read live by the owner release.
    printf '%s\n' "${FAKE_REVIEWS:-[[]]}" ;;
  *"/timeline"*)
    # head_ref_force_pushed events at FAKE_FORCE_PUSHES (space-separated).
    [ "${FAKE_TIMELINE_EXIT:-0}" = 0 ] || exit "$FAKE_TIMELINE_EXIT"
    jq -nc --arg t "${FAKE_FORCE_PUSHES:-}" \
      '[[ $t | split(" ")[] | select(. != "") | {event:"head_ref_force_pushed",created_at:.} ]]' ;;
  *"/pulls/"*)
    # GitHub's clock for when the PR was opened. The pusher-set committer
    # date is never read (no /commits/ route here).
    printf '%s\n' "${FAKE_PR_CREATED:-2026-10-29T11:00:00Z}" ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$FAKE_COMMENTS_GH"

# --- policy fixtures -----------------------------------------------------------
POLICY_GOOD="$WORK/policy-good.yml"
cat > "$POLICY_GOOD" <<'YAML'
author_identity: nathanjohnpayne
propagation_audit:
  effort: high
  timeout_seconds: 900
  diff_max_bytes: 800000
  scope_exclude_prefixes:
    - tests/
    - docs/
YAML
POLICY_NOBLOCK="$WORK/policy-noblock.yml"
printf 'author_identity: nathanjohnpayne\n' > "$POLICY_NOBLOCK"
POLICY_BAD="$WORK/policy-bad.yml"
cat > "$POLICY_BAD" <<'YAML'
propagation_audit:
  effort: turbo
YAML

# The capture reads the hub's live default branch from GitHub with a
# commit-only clone. Every run rewrites that URL to a local fixture, so no
# test touches the network; the fixture is filled in by the #2694 cases.
HUB_FIXTURE="$WORK/hub-fixture.git"
git init -q --bare "$HUB_FIXTURE"
HUB_FIXTURE_URL="file://$HUB_FIXTURE"

run_wa() { # run_wa <policy> <capture-reset> <args...>; FAKE_ORCH_EXIT via env
  local policy="$1" reset="$2"; shift 2
  [ "$reset" = keep ] || { rm -rf "$CAPTURE"; mkdir -p "$CAPTURE"; }
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.${HUB_FIXTURE_URL}.insteadOf" \
  GIT_CONFIG_VALUE_0=https://github.com/nathanjohnpayne/mergepath.git \
  WAVE_AUDIT_REPO_DIR="$CANON" \
  WAVE_AUDIT_ORCHESTRATOR="$FAKE_ORCH" \
  WAVE_AUDIT_CODEX_REQUEST="$FAKE_CODEX_REQ" WAVE_AUDIT_GH="$FAKE_COMMENTS_GH" \
  WAVE_AUDIT_CODEX_CHECK="$FAKE_CODEX_CHECK" \
  WAVE_AUDIT_TEST_CANARY_HEAD="${WAVE_AUDIT_TEST_CANARY_HEAD:-cccccccccccccccccccccccccccccccccccccccc}" \
  WAVE_AUDIT_LANE_VERIFIED_OK=1 \
  MERGEPATH_REVIEW_POLICY_PATH="$policy" \
  CAPTURE="$CAPTURE" \
    bash "$WA" "$@"
}

run_wa_repo() { # run_wa_repo <repo-dir> <policy> <capture-reset> <args...>
  local repo_dir="$1" policy="$2" reset="$3"; shift 3
  [ "$reset" = keep ] || { rm -rf "$CAPTURE"; mkdir -p "$CAPTURE"; }
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.${HUB_FIXTURE_URL}.insteadOf" \
  GIT_CONFIG_VALUE_0=https://github.com/nathanjohnpayne/mergepath.git \
  WAVE_AUDIT_REPO_DIR="$repo_dir" \
  WAVE_AUDIT_ORCHESTRATOR="$FAKE_ORCH" \
  WAVE_AUDIT_CODEX_REQUEST="$FAKE_CODEX_REQ" WAVE_AUDIT_GH="$FAKE_COMMENTS_GH" \
  WAVE_AUDIT_CODEX_CHECK="$FAKE_CODEX_CHECK" \
  WAVE_AUDIT_TEST_CANARY_HEAD="${WAVE_AUDIT_TEST_CANARY_HEAD:-cccccccccccccccccccccccccccccccccccccccc}" \
  WAVE_AUDIT_LANE_VERIFIED_OK=1 \
  MERGEPATH_REVIEW_POLICY_PATH="$policy" \
  CAPTURE="$CAPTURE" \
    bash "$WA" "$@"
}

# Fake gh serves canary metadata and pair fences. FAKE_LANE controls the
# independently tested verifier result rather than bot comment authority.
FAKEBIN="$WORK/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gh" <<'GH'
#!/usr/bin/env bash
if [ "$1" = "pr" ]; then
  count=0
  [ ! -f "${FAKE_GH_STATE:?}" ] || count="$(cat "$FAKE_GH_STATE")"
  count=$((count + 1))
  printf '%s\n' "$count" > "$FAKE_GH_STATE"
  if [ "${FAKE_PAIR_READ_FAIL_AT:-0}" -eq "$count" ]; then
    exit 1
  fi
  live_head="${FAKE_CANARY_HEAD:?}"
  live_base="${FAKE_CANARY_BASE:?}"
  if [ "$count" -ge "${FAKE_PAIR_DRIFT_AT:-999}" ]; then
    live_head="${FAKE_CANARY_HEAD_AFTER:-$live_head}"
    live_base="${FAKE_CANARY_BASE_AFTER:-$live_base}"
  fi
  # #2879: the pair moves once a canary record has been posted.
  if [ -n "${FAKE_DRIFT_AFTER_COMMENT:-}" ] && [ -e "${CAPTURE:-/nonexistent}/last-comment" ]; then
    live_head="${FAKE_CANARY_HEAD_AFTER:-$live_head}"
  fi
  case "$*" in
    *"title,headRefName,headRefOid,baseRefOid"*)
      # meta fetch: title / branch / head oid as tsv. FAKE_TITLE_SHA and
      # FAKE_BRANCH_SHA drive the round-3 title-vs-branch validation tests.
      printf 'sync: bulk reconcile to mergepath@%s\tmergepath-sync/sync-all-%s%s\t%s\t%s\n' \
        "${FAKE_TITLE_SHA:?}" "${FAKE_BRANCH_SHA:?}" "${FAKE_BRANCH_SUFFIX:-}" "$live_head" "$live_base"
      ;;
    *)
      printf '%s\t%s\n' "$live_head" "$live_base"
      ;;
  esac
  exit 0
fi
if [ "$1" = "api" ]; then
  jq -cn --arg head "${FAKE_CANARY_HEAD:?}" --arg base "${FAKE_CANARY_BASE:?}" \
    '{head:{sha:$head},base:{sha:$base,ref:"main",repo:{default_branch:"main"}}}'
  exit 0
fi
exit 1
GH
chmod +x "$FAKEBIN/gh"

run_wa_lane() { # run_wa_lane <FAKE_LANE mode> <args...> — lane check ACTIVE, fake gh
  local lane="$1"; shift
  rm -rf "$CAPTURE"; mkdir -p "$CAPTURE"
  PATH="$FAKEBIN:$PATH" FAKE_LANE="$lane" \
  FAKE_TITLE_SHA="${FAKE_TITLE_SHA:-$C2}" FAKE_BRANCH_SHA="${FAKE_BRANCH_SHA:-$C2}" \
  FAKE_BRANCH_SUFFIX="${FAKE_BRANCH_SUFFIX--0123456789ab}" \
  FAKE_CANARY_HEAD="${FAKE_CANARY_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" \
  FAKE_CANARY_BASE="${FAKE_CANARY_BASE:-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}" \
  FAKE_CANARY_HEAD_AFTER="${FAKE_CANARY_HEAD_AFTER:-${FAKE_CANARY_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}}" \
  FAKE_CANARY_BASE_AFTER="${FAKE_CANARY_BASE_AFTER:-${FAKE_CANARY_BASE:-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}}" \
  FAKE_PAIR_DRIFT_AT="${FAKE_PAIR_DRIFT_AT:-999}" \
  FAKE_PAIR_READ_FAIL_AT="${FAKE_PAIR_READ_FAIL_AT:-0}" \
  FAKE_GH_STATE="$CAPTURE/gh-state" \
  REAL_GIT="${REAL_GIT:-$(command -v git)}" \
  AGE_METADATA_CASE="${AGE_METADATA_CASE:-invalid}" \
  WAVE_AUDIT_REPO_DIR="$CANON" \
  WAVE_AUDIT_ORCHESTRATOR="$FAKE_ORCH" \
  WAVE_AUDIT_CODEX_REQUEST="$FAKE_CODEX_REQ" WAVE_AUDIT_GH="$FAKE_COMMENTS_GH" \
  WAVE_AUDIT_CODEX_CHECK="$FAKE_CODEX_CHECK" \
  WAVE_AUDIT_TEST_CANARY_HEAD="${WAVE_AUDIT_TEST_CANARY_HEAD:-cccccccccccccccccccccccccccccccccccccccc}" \
  WAVE_AUDIT_LANE_VERIFIED_OK=0 \
  MERGEPATH_REVIEW_POLICY_PATH="${LANE_POLICY:-$POLICY_GOOD}" \
  CAPTURE="$CAPTURE" \
    bash "$WA" "$@"
}

# ===========================================================================
echo "wave-audit.sh — title parsing"
# ===========================================================================
got="$(bash "$WA" --parse-title-only "sync: bulk reconcile to mergepath@75eae1c (ready)")" \
  && [ "$got" = "75eae1c" ] && pass "title with suffix parses to sha" \
  || fail "title with suffix (got '${got:-}')"
if bash "$WA" --parse-title-only "sync: no sha named here" >/dev/null 2>&1; then
  fail "sha-less title accepted"
else pass "sha-less title rejected"; fi
help_text="$(bash "$WA" --help)"
grep -q -- '--historical-end <sha> | --finalize-historical' <<<"$help_text" \
  && grep -q 'exit 9' <<<"$help_text" \
  && pass "help renders historical flags and partial-progress exit" \
  || fail "help truncated historical usage contract"

# ===========================================================================
echo "wave-audit.sh — first run (--base), scope, dispatch env, watermark"
# ===========================================================================
out="$(run_wa "$POLICY_GOOD" reset 41 --repo owner/consumer --base "$C1" --head-sha "$C2")" \
  && pass "first run (base=c1 head=c2) exits 0" || fail "first run exited nonzero"
printf '%s' "$out" | jq -e '.orchestrator_exit == 0 and .watermark_advanced == true' >/dev/null \
  && pass "summary JSON reports exit 0 + watermark advanced" \
  || fail "summary JSON wrong: $out"
grep -q -- "--diff-file" "$CAPTURE/args" && pass "orchestrator got --diff-file" || fail "no --diff-file in args"
grep -q "^P4B_CODEX_EFFORT=high$" "$CAPTURE/env" && pass "effort=high exported" || fail "effort env missing"
grep -q "^P4B_CLAUDE_EFFORT=high$" "$CAPTURE/env" && pass "claude-direction effort exported too" || fail "P4B_CLAUDE_EFFORT missing (codex-authored waves would fall back to gating-lane effort)"
grep -q "^P4B_ADAPTER_TIMEOUT_SECONDS=900$" "$CAPTURE/env" && pass "timeout=900 exported" || fail "timeout env missing"
grep -q "^P4B_DIFF_MAX_BYTES=800000$" "$CAPTURE/env" && pass "diff budget exported" || fail "diff budget env missing"
grep -q "scripts/b.sh" "$CAPTURE/diff" && pass "curated diff includes in-scope scripts/" || fail "scripts/ change missing from diff"
if grep -q "tests/t.sh" "$CAPTURE/diff" || grep -q "docs/d.md" "$CAPTURE/diff"; then
  fail "curated diff leaked excluded prefixes"
else pass "curated diff excludes tests/ and docs/"; fi
remote_has_tag "$C2" && pass "watermark tag for c2 pushed to origin" || fail "watermark tag for c2 missing on origin"

# ===========================================================================
echo "wave-audit.sh — watermark chaining + config defaults (no block)"
# ===========================================================================
run_wa "$POLICY_NOBLOCK" reset 42 --repo owner/consumer --head-sha "$C3" >/dev/null \
  && pass "second run resolves base from the c2 watermark" || fail "second run exited nonzero"
grep -q "a v3" "$CAPTURE/diff" && pass "chained diff covers c2..c3" || fail "chained diff missing c3 change"
if grep -q "scripts/b.sh" "$CAPTURE/diff"; then
  fail "chained diff re-covers pre-watermark content"
else pass "chained diff excludes already-audited c1..c2 content"; fi
grep -q "^P4B_CODEX_EFFORT=high$" "$CAPTURE/env" && pass "absent block falls back to effort=high" || fail "default effort wrong"
remote_has_tag "$C3" && pass "watermark advanced to c3" || fail "watermark tag for c3 missing"

# ===========================================================================
echo "wave-audit.sh — empty in-scope range advances vacuously"
# ===========================================================================
out="$(run_wa "$POLICY_GOOD" reset 43 --repo owner/consumer --head-sha "$C4")" \
  && pass "tests-only range (c3..c4) exits 0" || fail "empty-scope run exited nonzero"
[ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched on empty scope" || fail "orchestrator was dispatched"
printf '%s' "$out" | jq -e '.skipped == "empty-scope" and .watermark_advanced == true' >/dev/null \
  && pass "summary JSON reports empty-scope + advance" || fail "summary JSON wrong: $out"
remote_has_tag "$C4" && pass "watermark advanced past excluded-only range" || fail "watermark tag for c4 missing"

# ===========================================================================
echo "wave-audit.sh — verdict/tag rules on c4..c5"
# ===========================================================================
FAKE_ORCH_EXIT=1 run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null 2>&1 \
  && fail "CHANGES_REQUESTED should exit 1" || { [ $? -eq 1 ] && pass "CHANGES_REQUESTED passes exit 1 through" || fail "wrong exit for CHANGES_REQUESTED"; }
remote_has_tag "$C5" && fail "findings advanced the watermark" || pass "no watermark on CHANGES_REQUESTED"

FAKE_ORCH_EXIT=4 run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null 2>&1 \
  && fail "unavailable should exit 4" || { [ $? -eq 4 ] && pass "adapter-unavailable passes exit 4 through" || fail "wrong exit for unavailable"; }
remote_has_tag "$C5" && fail "unavailable advanced the watermark" || pass "no watermark when reviewer unavailable (range chains forward)"

FAKE_ORCH_EXIT=7 run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null 2>"$WORK/err-feedback" \
  && fail "feedback-unaccounted should exit 7" || { [ $? -eq 7 ] && pass "feedback-unaccounted passes exit 7 through" || fail "wrong exit for feedback-unaccounted"; }
grep -q "do NOT fan out" "$WORK/err-feedback" \
  && pass "feedback-unaccounted messaging blocks fan-out" || fail "feedback-unaccounted fail-closed message missing"
remote_has_tag "$C5" && fail "feedback-unaccounted advanced the watermark" || pass "no watermark on feedback-unaccounted"

FAKE_ORCH_EXIT=8 run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null 2>"$WORK/err-cap" \
  && fail "human-tiebreaker stop should exit 8" || { [ $? -eq 8 ] && pass "human-tiebreaker stop passes exit 8 through" || fail "wrong exit for human-tiebreaker stop"; }
grep -q "do NOT fan out" "$WORK/err-cap" \
  && pass "human-tiebreaker messaging blocks fan-out" || fail "human-tiebreaker fail-closed message missing"
grep -q "curated diff over budget, deterministic tripwire, or Codex-cap human tiebreaker" "$WORK/err-cap" \
  && pass "exit-8 messaging names budget, tripwire and cap stops" || fail "exit-8 messaging incorrectly assumes only the Codex cap"

FAKE_ORCH_EXIT=10 run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null 2>"$WORK/err-budget" \
  && fail "request-budget evidence error should exit 10" || { [ $? -eq 10 ] && pass "request-budget evidence error passes exit 10 through" || fail "wrong exit for request-budget evidence error"; }
grep -q "do NOT fan out" "$WORK/err-budget" \
  && pass "request-budget evidence error blocks fan-out" || fail "request-budget evidence fail-closed message missing"

run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" --dry-run >/dev/null \
  && pass "dry-run APPROVED exits 0" || fail "dry-run exited nonzero"
grep -q -- "--dry-run" "$CAPTURE/args" && pass "dry-run forwarded to orchestrator" || fail "--dry-run not forwarded"
remote_has_tag "$C5" && fail "dry-run advanced the watermark" || pass "dry-run never advances the watermark"

run_wa "$POLICY_GOOD" reset 44 --repo owner/consumer --head-sha "$C5" >/dev/null \
  && pass "real APPROVED run exits 0" || fail "approved run exited nonzero"
remote_has_tag "$C5" && pass "watermark advanced on APPROVED" || fail "watermark tag for c5 missing"

# ===========================================================================
echo "wave-audit.sh — #663 review regressions (manifest provenance, push recovery)"
# ===========================================================================
# Manifest scope comes from the AUDITED HEAD commit, not the working tree:
# scribbling the checkout's manifest must not change the audit scope for a
# head whose committed manifest still lists scripts/.
printf 'paths: []\n' > "$CANON/.mergepath-sync.yml"
run_wa "$POLICY_GOOD" reset 47 --repo owner/consumer --base "$C4" --head-sha "$C5" --dry-run >/dev/null \
  && pass "run succeeds under a scribbled working-tree manifest" \
  || fail "run failed under scribbled working-tree manifest"
grep -q "a v5" "$CAPTURE/diff" \
  && pass "scope read from the audited-head manifest, not the working tree" \
  || fail "working-tree manifest leaked into audit scope"
git -C "$CANON" checkout -q -- .mergepath-sync.yml

# A locally-present tag whose PUSH failed is not success: a rerun must still
# push it to origin (previously the early-return skipped the push).
git -C "$REMOTE" tag -d "wave-audit-pass/$C5" >/dev/null
remote_has_tag "$C5" && fail "precondition: remote c5 tag should be deleted" || :
run_wa "$POLICY_GOOD" reset 48 --repo owner/consumer --head-sha "$C5" >/dev/null \
  && pass "rerun with a local-only watermark exits 0" \
  || fail "rerun with a local-only watermark failed"
remote_has_tag "$C5" && pass "rerun pushed the local-only watermark to origin" \
  || fail "local-only watermark still absent on origin after rerun"

# ===========================================================================
echo "wave-audit.sh — canary lane precondition (#663 P1)"
# ===========================================================================
run_wa_lane good 61 --repo owner/consumer --base "$C1" --head-sha "$C2" --dry-run >/dev/null \
  && pass "lane-verified canary dispatches" || fail "lane-verified canary refused"
[ -e "$CAPTURE/args" ] && pass "orchestrator dispatched under a verified lane" || fail "no dispatch under verified lane"
grep -q "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "$CAPTURE/args" \
  && pass "review pinned to the lane-verified head (--head passed through)" \
  || fail "lane-verified head not pinned on dispatch (round-3 P1)"
grep -Fxq -- "--expected-base-sha" "$CAPTURE/args" \
  && grep -Fxq "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" "$CAPTURE/args" \
  && pass "review publication pinned to the lane-verified base" \
  || fail "lane-verified base not passed to the review publisher"
for rejected_lane in modified unreadable; do
  if run_wa_lane "$rejected_lane" 61 --repo owner/consumer --base "$C1" --head-sha "$C2" --dry-run >/dev/null 2>&1; then
    fail "$rejected_lane live verification was accepted"
  else
    [ $? -eq 3 ] && pass "$rejected_lane live verification fails closed (exit 3)" || fail "wrong exit for $rejected_lane proof"
  fi
  [ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched for $rejected_lane proof" || fail "dispatched despite $rejected_lane proof"
done

if FAKE_CANARY_BASE=not-an-oid run_wa_lane good 61 --repo owner/consumer --base "$C1" --head-sha "$C2" --dry-run >/dev/null 2>&1; then
  fail "malformed live head/base pair was accepted"
else
  [ $? -eq 3 ] && pass "malformed live head/base pair fails closed (exit 3)" || fail "wrong exit for malformed live pair"
fi
[ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched for malformed live pair" || fail "dispatched despite malformed live pair"

rc=0
FAKE_PAIR_DRIFT_AT=2 \
FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 61 --repo owner/consumer --base "$C1" --head-sha "$C2" --dry-run \
  > "$WORK/predispatch-drift.json" 2> "$WORK/predispatch-drift.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'before dispatching external review' "$WORK/predispatch-drift.err" \
  && [ ! -e "$CAPTURE/args" ] \
  && pass "same-head base movement before dispatch fails closed" \
  || fail "same-head base movement reached external review"

rc=0
FAKE_PAIR_READ_FAIL_AT=2 run_wa_lane good 61 --repo owner/consumer --base "$C1" \
  --head-sha "$C2" --dry-run > "$WORK/predispatch-unreadable.json" \
  2> "$WORK/predispatch-unreadable.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'could not re-read.*before dispatching external review' "$WORK/predispatch-unreadable.err" \
  && [ ! -e "$CAPTURE/args" ] \
  && pass "unreadable pre-dispatch pair fails closed" \
  || fail "unreadable pre-dispatch pair reached external review"

rc=0
FAKE_PAIR_DRIFT_AT=2 FAKE_CANARY_BASE_AFTER=not-an-oid \
run_wa_lane good 61 --repo owner/consumer --base "$C1" --head-sha "$C2" --dry-run \
  > "$WORK/predispatch-malformed.json" 2> "$WORK/predispatch-malformed.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'invalid PR head/base reading.*before dispatching external review' "$WORK/predispatch-malformed.err" \
  && [ ! -e "$CAPTURE/args" ] \
  && pass "malformed pre-dispatch pair fails closed" \
  || fail "malformed pre-dispatch pair reached external review"

# Round-3 P1: the head is resolved from the lane-verified BRANCH sha, and a
# parseable title must agree with it.
FAKE_TITLE_SHA="$C2" FAKE_BRANCH_SHA="$C2" run_wa_lane good 64 --repo owner/consumer --base "$C1" --dry-run >/dev/null \
  && pass "branch-derived head with agreeing title dispatches" \
  || fail "branch-derived head resolution failed"
grep -q "scripts/b.sh" "$CAPTURE/diff" \
  && pass "audit range keyed off the branch sha" || fail "branch-derived range wrong"
FAKE_TITLE_SHA="$C2" FAKE_BRANCH_SHA="$C2" FAKE_BRANCH_SUFFIX="" \
  run_wa_lane good 64 --repo owner/consumer --base "$C1" --dry-run >/dev/null \
  && pass "legacy SHA-only sync-all branch remains parseable" \
  || fail "legacy SHA-only sync-all branch was rejected"
C2_UPPER="$(printf '%s' "$C2" | tr '[:lower:]' '[:upper:]')"
if FAKE_TITLE_SHA="$C2" FAKE_BRANCH_SHA="$C2_UPPER" \
  FAKE_BRANCH_SUFFIX="-0123456789ab" \
  run_wa_lane good 64 --repo owner/consumer --base "$C1" --dry-run >/dev/null 2>&1; then
  fail "uppercase source SHA widened the scoped sync-all grammar"
else
  [ $? -eq 3 ] && pass "uppercase source SHA in scoped sync-all branch fails closed" \
    || fail "wrong exit for uppercase scoped source SHA"
fi
if FAKE_TITLE_SHA="$C2" FAKE_BRANCH_SHA="$C2" FAKE_BRANCH_SUFFIX="-bad" \
  run_wa_lane good 64 --repo owner/consumer --base "$C1" --dry-run >/dev/null 2>&1; then
  fail "malformed sync-all scope suffix was accepted"
else
  [ $? -eq 3 ] && pass "malformed sync-all scope suffix fails closed" || fail "wrong exit for malformed scope suffix"
fi
if FAKE_TITLE_SHA="$C3" FAKE_BRANCH_SHA="$C2" run_wa_lane good 64 --repo owner/consumer --base "$C1" --dry-run >/dev/null 2>&1; then
  fail "title/branch sha mismatch was accepted"
else
  [ $? -eq 3 ] && pass "title/branch sha mismatch fails closed (exit 3)" || fail "wrong exit for title/branch mismatch"
fi
[ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched on a mismatched wave" || fail "dispatched despite title/branch mismatch"

# Round-4 P2: an operational --head-sha must still match the lane-verified
# branch sha.
if FAKE_BRANCH_SHA="$C2" run_wa_lane good 64 --repo owner/consumer --base "$C1" --head-sha "$C3" --dry-run >/dev/null 2>&1; then
  fail "mismatched --head-sha was accepted on an operational run"
else
  [ $? -eq 3 ] && pass "operational --head-sha mismatch fails closed (exit 3)" || fail "wrong exit for --head-sha mismatch"
fi
[ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched on --head-sha mismatch" || fail "dispatched despite --head-sha mismatch"

# A same-head base move must also stop the paths that advance authority after
# no review or after a completed review. These real workflow runs exercise
# both the empty-scope watermark and the post-review watermark boundary.
printf 'excluded race fixture\n' >> "$CANON/tests/t.sh"
git -C "$CANON" add tests/t.sh && git -C "$CANON" commit -qm race-empty
RACE_EMPTY_HEAD="$(git -C "$CANON" rev-parse HEAD)"
printf 'reviewed race fixture\n' > "$CANON/scripts/race.sh"
git -C "$CANON" add scripts/race.sh && git -C "$CANON" commit -qm race-reviewed
RACE_REVIEW_HEAD="$(git -C "$CANON" rev-parse HEAD)"

rc=0
FAKE_TITLE_SHA="$RACE_EMPTY_HEAD" FAKE_BRANCH_SHA="$RACE_EMPTY_HEAD" \
FAKE_PAIR_DRIFT_AT=2 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 69 --repo owner/consumer --base "$C6" --head-sha "$RACE_EMPTY_HEAD" \
  > "$WORK/empty-pair-drift.json" 2> "$WORK/empty-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] \
  && [ -z "$(git -C "$CANON" tag -l "wave-audit-pass/$RACE_EMPTY_HEAD")" ] \
  && ! remote_has_tag "$RACE_EMPTY_HEAD" \
  && grep -q 'before writing wave watermark' "$WORK/empty-pair-drift.err" \
  && pass "empty-scope pair movement cannot advance the watermark" \
  || fail "empty-scope pair movement wrote authority"

# #2771: a publishing run rechecks the verified pair before it asks Codex,
# because the requester resolves the live head itself. Read 2 is that recheck;
# drift there sends no request and runs no review.
rc=0
FAKE_TITLE_SHA="$RACE_REVIEW_HEAD" FAKE_BRANCH_SHA="$RACE_REVIEW_HEAD" \
FAKE_PAIR_DRIFT_AT=2 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 69 --repo owner/consumer --base "$RACE_EMPTY_HEAD" --head-sha "$RACE_REVIEW_HEAD" \
  > "$WORK/prerequest-pair-drift.json" 2> "$WORK/prerequest-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] && [ ! -e "$CAPTURE/codex-request" ] \
  && grep -q 'before requesting the canary Codex review' "$WORK/prerequest-pair-drift.err" \
  && pass "#2771: pair movement before the Codex request sends no request and runs no review" \
  || fail "#2771: pair movement before the Codex request was not caught (rc=$rc)"

rc=0
FAKE_TITLE_SHA="$RACE_REVIEW_HEAD" FAKE_BRANCH_SHA="$RACE_REVIEW_HEAD" \
FAKE_PAIR_DRIFT_AT=4 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 69 --repo owner/consumer --base "$RACE_EMPTY_HEAD" --head-sha "$RACE_REVIEW_HEAD" \
  > "$WORK/post-review-pair-drift.json" 2> "$WORK/post-review-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -e "$CAPTURE/args" ] \
  && [ -z "$(git -C "$CANON" tag -l "wave-audit-pass/$RACE_REVIEW_HEAD")" ] \
  && ! remote_has_tag "$RACE_REVIEW_HEAD" \
  && grep -q 'before writing wave watermark' "$WORK/post-review-pair-drift.err" \
  && pass "post-review pair movement cannot write a watermark" \
  || fail "post-review pair movement retained stale authority"

rc=0
FAKE_TITLE_SHA="$RACE_REVIEW_HEAD" FAKE_BRANCH_SHA="$RACE_REVIEW_HEAD" \
FAKE_PAIR_DRIFT_AT=5 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 69 --repo owner/consumer --base "$RACE_EMPTY_HEAD" --head-sha "$RACE_REVIEW_HEAD" \
  > "$WORK/prepublish-pair-drift.json" 2> "$WORK/prepublish-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -e "$CAPTURE/args" ] \
  && [ -n "$(git -C "$CANON" tag -l "wave-audit-pass/$RACE_REVIEW_HEAD")" ] \
  && ! remote_has_tag "$RACE_REVIEW_HEAD" \
  && grep -q 'before publishing wave watermark' "$WORK/prepublish-pair-drift.err" \
  && pass "pre-push pair movement retains local watermark without publishing it" \
  || fail "pre-push pair movement published a stale watermark"

rc=0
FAKE_TITLE_SHA="$RACE_REVIEW_HEAD" FAKE_BRANCH_SHA="$RACE_REVIEW_HEAD" \
FAKE_PAIR_DRIFT_AT=4 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 69 --repo owner/consumer --base "$RACE_EMPTY_HEAD" --head-sha "$RACE_REVIEW_HEAD" \
  > "$WORK/local-watermark-pair-drift.json" 2> "$WORK/local-watermark-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -n "$(git -C "$CANON" tag -l "wave-audit-pass/$RACE_REVIEW_HEAD")" ] \
  && ! remote_has_tag "$RACE_REVIEW_HEAD" \
  && grep -q 'before publishing wave watermark' "$WORK/local-watermark-pair-drift.err" \
  && pass "already-local watermark cannot publish after pair movement" \
  || fail "already-local watermark bypassed the publication fence"
git -C "$CANON" tag -d "wave-audit-pass/$RACE_REVIEW_HEAD" >/dev/null

# ===========================================================================
echo "wave-audit.sh — exit-3 fail-closed + newly-manifested paths"
# ===========================================================================
FAKE_ORCH_EXIT=3 run_wa "$POLICY_GOOD" reset 62 --repo owner/consumer --base "$C5" --head-sha "$C6" >/dev/null 2>"$WORK/err62" \
  && fail "orchestrator exit 3 treated as success" \
  || { [ $? -eq 3 ] && pass "orchestrator infra failure passes exit 3 through" || fail "wrong exit for orchestrator exit 3"; }
grep -q "fix the configuration" "$WORK/err62" \
  && pass "exit-3 messaging is fail-closed (no fan-out suggestion)" || fail "exit-3 fail-closed message missing"
remote_has_tag "$C6" && fail "infra failure advanced the watermark" || pass "no watermark on orchestrator infra failure"

run_wa "$POLICY_GOOD" reset 63 --repo owner/consumer --head-sha "$C6" >/dev/null \
  && pass "newly-manifested wave (c5..c6) exits 0" || fail "newly-manifested wave run failed"
grep -q "legacy v1" "$CAPTURE/diff" \
  && pass "pre-existing newly-manifested bytes audited via empty-tree diff" \
  || fail "newly-manifested content missing from audit diff"
remote_has_tag "$C6" && pass "watermark advanced past newly-manifested wave" || fail "watermark tag for c6 missing"

# ===========================================================================
echo "wave-audit.sh — fail-closed config + missing watermark"
# ===========================================================================
run_wa "$POLICY_BAD" reset 45 --repo owner/consumer --head-sha "$C5" >/dev/null 2>&1 \
  && fail "invalid effort accepted" || { [ $? -eq 3 ] && pass "invalid effort fails closed (exit 3)" || fail "wrong exit for invalid effort"; }
[ ! -e "$CAPTURE/args" ] && pass "orchestrator NOT dispatched on invalid config" || fail "orchestrator dispatched despite invalid config"

# Round-4 P2: a checkout missing local tags recovers them from origin —
# the shared watermark namespace, not local state, resolves the base.
for t in $(git -C "$CANON" tag -l 'wave-audit-pass/*'); do git -C "$CANON" tag -d "$t" >/dev/null; done
run_wa "$POLICY_GOOD" reset 65 --repo owner/consumer --head-sha "$C6" >/dev/null \
  && pass "local-tagless checkout resolves the base from origin (multi-machine)" \
  || fail "base not recovered from remote watermark namespace"

for t in $(git -C "$CANON" tag -l 'wave-audit-pass/*'); do git -C "$CANON" tag -d "$t" >/dev/null; done
git -C "$REMOTE" tag -l 'wave-audit-pass/*' | while IFS= read -r t; do git -C "$REMOTE" tag -d "$t" >/dev/null; done
run_wa "$POLICY_GOOD" reset 46 --repo owner/consumer --head-sha "$C2" >/dev/null 2>&1 \
  && fail "run without watermark or --base accepted" || { [ $? -eq 3 ] && pass "no watermark anywhere + no --base fails closed (exit 3)" || fail "wrong exit for missing base"; }

# An oversized range is a deterministic refusal before provider waits and
# feedback accounting, not a transient reviewer-unavailable result (#1186).
echo "wave-audit.sh — pre-dispatch byte budget"
awk 'BEGIN { for (i=0; i<600; i++) print "canonical audit budget fixture " i }' > "$CANON/scripts/large.sh"
git -C "$CANON" add scripts/large.sh && git -C "$CANON" commit -qm oversized
LARGE_HEAD="$(git -C "$CANON" rev-parse HEAD)"
LARGE_BYTES="$(git -C "$CANON" diff "$C6..$LARGE_HEAD" -- scripts/ | wc -c | tr -d ' ')"
POLICY_SMALL="$WORK/policy-small.yml"
sed 's/diff_max_bytes: 800000/diff_max_bytes: 4096/' "$POLICY_GOOD" > "$POLICY_SMALL"
for mode in operational dry-run; do
  budget_args=()
  [ "$mode" != dry-run ] || budget_args=(--dry-run)
  rc=0
  run_wa "$POLICY_SMALL" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" "${budget_args[@]}" > "$WORK/budget.json" 2> "$WORK/budget.err" || rc=$?
  [ "$rc" -eq 8 ] && pass "$mode over-budget returns distinct exit 8" || fail "$mode over-budget returned $rc"
  [ ! -e "$CAPTURE/args" ] && pass "$mode over-budget never dispatches" || fail "$mode over-budget dispatched"
  jq -e --argjson bytes "$LARGE_BYTES" '.skipped == "over-budget" and .orchestrator_exit == null and .watermark_advanced == false and .scope_bytes == $bytes and .diff_max_bytes == 4096' "$WORK/budget.json" >/dev/null \
    && pass "$mode reports measured refusal" || fail "$mode refusal JSON incorrect"
  [ -z "$(git -C "$CANON" tag -l "wave-audit-pass/$LARGE_HEAD")" ] \
    && pass "$mode over-budget leaves local watermark untouched" || fail "$mode over-budget created local tag"
  remote_has_tag "$LARGE_HEAD" && fail "$mode over-budget pushed watermark" || pass "$mode over-budget leaves remote watermark untouched"
done

# #2633: the admin override never overrides the byte budget: an oversized
# range keeps its deterministic exit 8 and dispatches nothing.
rc=0
run_wa "$POLICY_SMALL" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" \
  --admin-override 'Owner: run it' >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 8 ] && [ ! -e "$CAPTURE/args" ] \
  && pass "admin override does not bypass the byte budget" || fail "admin override over-budget returned $rc or dispatched"
# Within budget it forwards the quote and marks the watermark it advances.
rc=0
run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" \
  --admin-override 'Owner: run it' > "$WORK/override.json" 2> "$WORK/override.err" || rc=$?
[ "$rc" -eq 0 ] && pass "admin override dispatches a within-budget range" || fail "admin override returned $rc: $(tail -n 2 "$WORK/override.err")"
grep -A1 -Fx -- '--admin-override' "$CAPTURE/args" 2>/dev/null | tail -n 1 | grep -Fxq 'Owner: run it' \
  && pass "admin override quote is forwarded to the orchestrator" || fail "admin override quote not forwarded"
git -C "$CANON" fetch -q --force "$REMOTE" "refs/tags/wave-audit-pass/$LARGE_HEAD:refs/tags/wave-audit-pass/$LARGE_HEAD" 2>/dev/null || true
git -C "$CANON" tag -l --format='%(contents)' "wave-audit-pass/$LARGE_HEAD" | grep -q 'admin-override=true' \
  && pass "admin override marks the watermark annotation" || fail "watermark annotation lacks admin-override=true"
git -C "$CANON" tag -d "wave-audit-pass/$LARGE_HEAD" >/dev/null 2>&1 || true
git -C "$REMOTE" tag -d "wave-audit-pass/$LARGE_HEAD" >/dev/null 2>&1 || true
# The wave's own final summary carries the orchestrator's override record, so
# a caller reading the last record keeps the quote and the reason codes.
rc=0
FAKE_ORCH_JSON=clean FAKE_ORCH_OVERRIDE=1 run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" \
  --head-sha "$LARGE_HEAD" --dry-run --admin-override 'Owner: run it' > "$WORK/override-summary.json" 2>/dev/null || rc=$?
[ "$rc" -eq 0 ] && jq -se 'last | .orchestrator_exit == 0 and .admin_override_quote == "Owner: run it"
    and .admin_overridden[0].tripwires == ["reviewer-address"]' "$WORK/override-summary.json" >/dev/null \
  && pass "the final wave summary carries the orchestrator's override record" \
  || fail "final wave summary dropped the override record (rc=$rc): $(tail -c 400 "$WORK/override-summary.json")"
rc=0
run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" --dry-run \
  > "$WORK/no-override-summary.json" 2>/dev/null || rc=$?
[ "$rc" -eq 0 ] && jq -se 'last | .admin_overridden == [] and .admin_override_quote == null' "$WORK/no-override-summary.json" >/dev/null \
  && pass "a wave without the override reports empty override fields" \
  || fail "wave without the override reported override fields (rc=$rc)"
# A missing quote never consumes the next option as authorization text.
for option_quote in --dry-run -n; do
  rc=0
  run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" \
    --admin-override "$option_quote" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] \
    && pass "admin override refuses option token $option_quote as its quote" \
    || fail "admin override consumed option token $option_quote (rc=$rc)"
done
# The orchestrator's quote checks apply before the budget exit (POLICY_SMALL
# would exit 8 here) and before a capture writes its scope.
for bad_quote in '  ' $'two\nlines' $'carriage\rreturn' "$(printf 'q%.0s' $(seq 1 501))"; do
  rc=0
  run_wa "$POLICY_SMALL" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" \
    --admin-override "$bad_quote" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] \
    && pass "admin override refuses an unusable quote (${#bad_quote} chars) before the budget exit" \
    || fail "unusable admin override quote (${#bad_quote} chars) returned $rc"
  rm -rf "$WORK/override-capture"; mkdir "$WORK/override-capture"
  rc=0
  run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" \
    --capture-input-dir "$WORK/override-capture" --admin-override "$bad_quote" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 3 ] && [ -z "$(ls -A "$WORK/override-capture")" ] \
    && pass "admin override refuses an unusable quote (${#bad_quote} chars) before capture" \
    || fail "capture accepted an unusable admin override quote (${#bad_quote} chars): rc=$rc"
done
rc=0
run_wa "$POLICY_GOOD" reset 66 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" --dry-run \
  --admin-override "$(printf 'q%.0s' $(seq 1 500))" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && grep -Fxq -- '--admin-override' "$CAPTURE/args" \
  && pass "admin override accepts a 500-character quote" || fail "500-character admin override quote returned $rc"

# Equality remains eligible: mutate > to >= and this control fails.
POLICY_EXACT="$WORK/policy-exact.yml"
sed "s/diff_max_bytes: 800000/diff_max_bytes: $LARGE_BYTES/" "$POLICY_GOOD" > "$POLICY_EXACT"
run_wa "$POLICY_EXACT" reset 67 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" --dry-run >/dev/null \
  && pass "exact-budget range remains eligible" || fail "exact-budget range refused"
[ -e "$CAPTURE/args" ] && pass "exact-budget range dispatches" || fail "exact-budget range did not dispatch"

# Tag annotation time is informational and must not become a freshness gate.
echo "wave-audit.sh — selected watermark annotation age (#1186)"
AGE_TAG="wave-audit-pass/$C6"
TAG_TIME=946684800
GIT_COMMITTER_DATE="@$TAG_TIME +0000" git -C "$CANON" tag -a "$AGE_TAG" "$C6" -m 'age fixture'
git -C "$CANON" push -q origin "refs/tags/$AGE_TAG"
[ "$(git -C "$CANON" show -s --format=%ct "$C6")" != "$TAG_TIME" ] \
  || { echo "age fixture must distinguish commit and tag times" >&2; exit 1; }
START_TIME="$(date +%s)"
rc=0
run_wa "$POLICY_SMALL" reset 68 --repo owner/consumer --head-sha "$LARGE_HEAD" > "$WORK/age.json" 2> "$WORK/age.err" || rc=$?
END_TIME="$(date +%s)"
[ "$rc" -eq 8 ] && [ ! -e "$CAPTURE/args" ] && ! remote_has_tag "$LARGE_HEAD" \
  && pass "old watermark does not change over-budget refusal, dispatch or tagging" \
  || fail "age changed the over-budget outcome"
jq -e --arg tag "$AGE_TAG" --arg base "$C6" --argjson tagged "$TAG_TIME" --argjson start "$START_TIME" --argjson end "$END_TIME" \
  '.base == $base and .base_watermark.tag == $tag and .base_watermark.tagger_timestamp == $tagged and .base_watermark.age_seconds >= ($start - $tagged) and .base_watermark.age_seconds <= ($end - $tagged)' "$WORK/age.json" >/dev/null \
  && pass "over-budget JSON reports selected annotation age, not commit age" \
  || fail "selected annotation age missing or incorrect"
grep -q "tagger_timestamp=$TAG_TIME age_seconds=" "$WORK/age.err" \
  && pass "watermark age is prominent in the refusal log" || fail "watermark age log missing"
rc=0
FAKE_ORCH_EXIT=4 run_wa "$POLICY_GOOD" reset 69 --repo owner/consumer --head-sha "$LARGE_HEAD" > "$WORK/age-unavailable.json" 2> "$WORK/age-unavailable.err" || rc=$?
[ "$rc" -eq 4 ] && [ -e "$CAPTURE/args" ] && ! remote_has_tag "$LARGE_HEAD" \
  && jq -e --arg tag "$AGE_TAG" '.base_watermark.tag == $tag and .base_watermark.age_seconds > 0 and .watermark_advanced == false' "$WORK/age-unavailable.json" >/dev/null \
  && pass "reviewer-unavailable retains exit and tag behavior while reporting age" \
  || fail "unavailable outcome or age incorrect"
out="$(run_wa "$POLICY_GOOD" reset 70 --repo owner/consumer --base "$C6" --head-sha "$LARGE_HEAD" --dry-run 2>/dev/null)"
printf '%s' "$out" | jq -e '.base_watermark == {tag:null, tagger_timestamp:null, age_seconds:null}' >/dev/null \
  && pass "explicit base has unknown age even when a matching tag exists" \
  || fail "explicit base invented a selected watermark"

# A lightweight selected tag has no tagger timestamp; never use commit time.
git -C "$CANON" tag -d "$AGE_TAG" >/dev/null
git -C "$CANON" tag "$AGE_TAG" "$C6"
git -C "$CANON" push -q --force origin "refs/tags/$AGE_TAG" 2>/dev/null
out="$(run_wa "$POLICY_GOOD" reset 71 --repo owner/consumer --head-sha "$LARGE_HEAD" --dry-run 2>/dev/null)"
printf '%s' "$out" | jq -e --arg tag "$AGE_TAG" --arg base "$C6" '.base == $base and .base_watermark == {tag:$tag, tagger_timestamp:null, age_seconds:null}' >/dev/null \
  && pass "unannotated selected tag has unknown age without changing base" \
  || fail "unannotated tag time was invented or changed selection"

# Future annotation time remains visible; elapsed age is unknown, not zero.
FUTURE_TIME=$(( $(date +%s) + 86400 ))
GIT_COMMITTER_DATE="@$FUTURE_TIME +0000" git -C "$CANON" tag -fa "$AGE_TAG" "$C6" -m 'future fixture' >/dev/null
git -C "$CANON" push -q --force origin "refs/tags/$AGE_TAG" 2>/dev/null
out="$(run_wa "$POLICY_GOOD" reset 72 --repo owner/consumer --head-sha "$LARGE_HEAD" --dry-run 2>/dev/null)"
printf '%s' "$out" | jq -e --arg base "$C6" --argjson future "$FUTURE_TIME" '.base == $base and .base_watermark.tagger_timestamp == $future and .base_watermark.age_seconds == null' >/dev/null \
  && pass "future tag time cannot imply verified freshness or change base" \
  || fail "future tag time changed outcome or implied a known age"

# Fail only the new informational metadata read; all selection/diff git calls
# remain real. No malformed tag validation or new authority is under test.
REAL_GIT="$(command -v git)"
cat > "$FAKEBIN/git" <<'GIT'
#!/usr/bin/env bash
case "$*" in
  *'for-each-ref --format=%(taggerdate:unix)'*)
    [ "$AGE_METADATA_CASE" != unavailable ] || { printf '946684800\n'; exit 2; }
    printf 'not-a-timestamp\n'; exit 0 ;;
esac
exec "$REAL_GIT" "$@"
GIT
chmod +x "$FAKEBIN/git"
for metadata_case in invalid unavailable; do
  out="$(PATH="$FAKEBIN:$PATH" REAL_GIT="$REAL_GIT" AGE_METADATA_CASE="$metadata_case" run_wa "$POLICY_GOOD" reset 73 --repo owner/consumer --head-sha "$LARGE_HEAD" --dry-run 2>/dev/null)"
  printf '%s' "$out" | jq -e --arg tag "$AGE_TAG" --arg base "$C6" '.base == $base and .base_watermark == {tag:$tag, tagger_timestamp:null, age_seconds:null}' >/dev/null \
    && pass "$metadata_case metadata leaves base and successful dry-run unchanged" \
    || fail "$metadata_case metadata changed outcome or claimed an age"
done

# ===========================================================================
echo "wave-audit.sh — retained historical prefix and explicit finalization (#1186)"
# ===========================================================================
remote_has_prefix() {
  git ls-remote --tags "$REMOTE" "refs/tags/wave-audit-prefix/$1/$2" | grep -q .
}

# A clean historical provider result is not receipt authority after the
# originally verified pair moves. Dispatch sees the original pair; the
# write-boundary read observes the same head on a different base.
rc=0
FAKE_TITLE_SHA="$LARGE_HEAD" FAKE_BRANCH_SHA="$LARGE_HEAD" \
FAKE_ORCH_JSON=clean FAKE_ORCH_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
FAKE_PAIR_DRIFT_AT=3 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 82 --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" \
  --historical-end "$C2" > "$WORK/historical-pair-drift.json" \
  2> "$WORK/historical-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -e "$CAPTURE/args" ] \
  && [ -z "$(git -C "$CANON" tag -l "wave-audit-prefix/$LARGE_HEAD/$C2")" ] \
  && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && grep -q 'before writing historical prefix receipt' "$WORK/historical-pair-drift.err" \
  && pass "post-review pair movement cannot write a historical receipt" \
  || fail "post-review pair movement retained a stale historical receipt"

rc=0
FAKE_TITLE_SHA="$LARGE_HEAD" FAKE_BRANCH_SHA="$LARGE_HEAD" \
FAKE_ORCH_JSON=clean FAKE_ORCH_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
FAKE_PAIR_DRIFT_AT=4 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 82 --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" \
  --historical-end "$C2" > "$WORK/historical-prepublish-drift.json" \
  2> "$WORK/historical-prepublish-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -e "$CAPTURE/args" ] \
  && [ -n "$(git -C "$CANON" tag -l "wave-audit-prefix/$LARGE_HEAD/$C2")" ] \
  && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && grep -q 'before publishing historical prefix receipt' "$WORK/historical-prepublish-drift.err" \
  && pass "pre-push pair movement retains local historical receipt without publication" \
  || fail "pre-push pair movement published a stale historical receipt"
git -C "$CANON" tag -d "wave-audit-prefix/$LARGE_HEAD/$C2" >/dev/null

# Findings, including advisories attached to APPROVED, preserve the complete
# verdict but write no receipt and grant no clearance.
rc=0
FAKE_ORCH_JSON=advisory run_wa "$POLICY_GOOD" reset 80 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" \
  > "$WORK/historical-advisory.json" 2> "$WORK/historical-advisory.err" || rc=$?
[ "$rc" -eq 1 ] && jq -e \
  '.clearance == false and .watermark_advanced == false and .fanout_authorized == false and
   .prefix_receipt == null and .validated_verdict.verdict == "APPROVED" and
   (.validated_verdict.findings | length) == 1' "$WORK/historical-advisory.json" >/dev/null \
  && pass "APPROVED with advisories stops with its complete verdict and no clearance" \
  || fail "advisory historical outcome was dropped or treated as clean"
remote_has_prefix "$LARGE_HEAD" "$C2" && fail "advisory outcome wrote a prefix receipt" \
  || pass "advisory outcome writes no prefix receipt"

# Top-level dry-run still runs the provider validation, but persists neither
# the prefix receipt nor the ordinary full-wave watermark.
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" --dry-run \
  > "$WORK/historical-dry.json" 2> "$WORK/historical-dry.err" || rc=$?
[ "$rc" -eq 9 ] && jq -e \
  '.receipt_written == false and .clearance == false and .watermark_advanced == false and
   .fanout_authorized == false and .dry_run == true' "$WORK/historical-dry.json" >/dev/null \
  && pass "clean historical dry-run returns distinct partial-progress exit 9" \
  || fail "historical dry-run returned clearance-compatible status"
remote_has_prefix "$LARGE_HEAD" "$C2" && fail "historical dry-run wrote prefix receipt" \
  || pass "historical dry-run writes no prefix receipt"
remote_has_tag "$LARGE_HEAD" && fail "historical dry-run advanced full watermark" \
  || pass "historical dry-run leaves full watermark unchanged"

# Retained historical evidence must request the stricter tripwire boundary;
# unlike a genuine top-level preview, it can publish a reusable prefix receipt.
rc=0
FAKE_ORCH_JSON=retained-tripwire run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C3" \
  > "$WORK/historical-tripwire.json" 2> "$WORK/historical-tripwire.err" || rc=$?
[ "$rc" -eq 8 ] && grep -Fxq -- --retain-evidence "$CAPTURE/args" \
  && jq -e '.human_tiebreaker_required and .review_posted == false' "$WORK/historical-tripwire.json" >/dev/null \
  && ! remote_has_prefix "$LARGE_HEAD" "$C3" && ! remote_has_tag "$LARGE_HEAD" \
  && pass "historical tripwire stops without prefix receipt, watermark or fan-out" \
  || fail "historical retained evidence bypassed the deterministic tripwire"
rc=0
FAKE_ORCH_JSON=retained-tripwire run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C3" --dry-run \
  > "$WORK/historical-tripwire-preview.json" 2> "$WORK/historical-tripwire-preview.err" || rc=$?
[ "$rc" -eq 9 ] && ! grep -Fxq -- --retain-evidence "$CAPTURE/args" \
  && jq -e '.dry_run and .receipt_written == false' "$WORK/historical-tripwire-preview.json" >/dev/null \
  && pass "top-level historical preview retains non-persisting model validation" \
  || fail "historical preview acquired retained-evidence enforcement or receipt authority"

# #2633: a chunk validated past an overridden tripwire keeps the override in
# its exit-9 summary and its persisted receipt, and in an exit-1 summary.
rc=0
FAKE_ORCH_JSON=clean FAKE_ORCH_OVERRIDE=1 run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" --admin-override 'Owner: run it' \
  > "$WORK/historical-override.json" 2> "$WORK/historical-override.err" || rc=$?
git -C "$CANON" fetch -q --force "$REMOTE" "refs/tags/wave-audit-prefix/$LARGE_HEAD/$C2:refs/tags/wave-audit-prefix/$LARGE_HEAD/$C2" 2>/dev/null || true
[ "$rc" -eq 9 ] && jq -e '.admin_override_quote == "Owner: run it" and .admin_overridden[0].tripwires == ["reviewer-address"]' \
    "$WORK/historical-override.json" >/dev/null \
  && git -C "$CANON" for-each-ref --format='%(contents)' "refs/tags/wave-audit-prefix/$LARGE_HEAD/$C2" \
    | jq -e '.review_provenance.admin_override_quote == "Owner: run it"
      and .review_provenance.admin_overridden[0].tripwires == ["reviewer-address"]' >/dev/null \
  && pass "historical override keeps the override in its summary and prefix receipt" \
  || fail "historical override dropped the override fields (rc=$rc): $(tail -n 2 "$WORK/historical-override.err")"
# The exact-receipt retry reuses that receipt without another review; its
# exit-9 summary still reports the override the receipt records.
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" \
  > "$WORK/historical-override-reuse.json" 2> "$WORK/historical-override-reuse.err" || rc=$?
[ "$rc" -eq 9 ] && [ ! -e "$CAPTURE/args" ] \
  && jq -e '.receipt_reused and .admin_override_quote == "Owner: run it"
    and .admin_overridden[0].tripwires == ["reviewer-address"]' "$WORK/historical-override-reuse.json" >/dev/null \
  && pass "reused overridden prefix receipt keeps the override in its summary" \
  || fail "reused overridden prefix receipt dropped the override fields (rc=$rc)"
git -C "$CANON" tag -d "wave-audit-prefix/$LARGE_HEAD/$C2" >/dev/null 2>&1 || true
git -C "$REMOTE" tag -d "wave-audit-prefix/$LARGE_HEAD/$C2" >/dev/null 2>&1 || true
rc=0
FAKE_ORCH_JSON=advisory FAKE_ORCH_OVERRIDE=1 run_wa "$POLICY_GOOD" reset 81 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" --admin-override 'Owner: run it' \
  > "$WORK/historical-override-advisory.json" 2>/dev/null || rc=$?
[ "$rc" -eq 1 ] && jq -e '.admin_override_quote == "Owner: run it" and (.admin_overridden | length) == 1' \
    "$WORK/historical-override-advisory.json" >/dev/null && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && pass "historical override keeps the override in a findings summary" \
  || fail "historical override findings summary dropped the override fields (rc=$rc)"

# Retain the first chunk while its first tag push fails. The local exact
# receipt must make the identical retry a publish-only operation, with no
# second provider run.
HIST_CHUNKS="$WORK/historical-chunks.diff"
: > "$HIST_CHUNKS"
PUSH_FAIL_BIN="$WORK/push-fail-bin"
PUSH_FAIL_STATE="$WORK/push-fail-state"
mkdir -p "$PUSH_FAIL_BIN"
cat > "$PUSH_FAIL_BIN/git" <<'GIT'
#!/usr/bin/env bash
if [ "$1" = "-C" ] && [ "$3" = "push" ] && printf '%s\n' "$*" | grep -q 'refs/tags/wave-audit-prefix/'; then
  if [ ! -e "$PUSH_FAIL_STATE" ]; then
    : > "$PUSH_FAIL_STATE"
    exit 1
  fi
fi
exec "$REAL_GIT" "$@"
GIT
chmod +x "$PUSH_FAIL_BIN/git"
rc=0
PATH="$PUSH_FAIL_BIN:$PATH" REAL_GIT="$REAL_GIT" PUSH_FAIL_STATE="$PUSH_FAIL_STATE" \
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 82 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" \
  > "$WORK/push-failed.json" 2> "$WORK/push-failed.err" || rc=$?
[ "$rc" -eq 3 ] && [ -n "$(git -C "$CANON" tag -l "wave-audit-prefix/$LARGE_HEAD/$C2")" ] \
  && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && pass "failed prefix push leaves the exact validated receipt locally" \
  || fail "failed prefix push did not preserve recoverable local state"
cat "$CAPTURE/diff" >> "$HIST_CHUNKS"
rc=0
FAKE_TITLE_SHA="$LARGE_HEAD" FAKE_BRANCH_SHA="$LARGE_HEAD" \
FAKE_PAIR_DRIFT_AT=2 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 82 --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" \
  --historical-end "$C2" > "$WORK/push-retry-drift.json" \
  2> "$WORK/push-retry-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] \
  && [ -n "$(git -C "$CANON" tag -l "wave-audit-prefix/$LARGE_HEAD/$C2")" ] \
  && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && grep -q 'before publishing retained prefix receipt' "$WORK/push-retry-drift.err" \
  && pass "pair movement blocks retained-receipt publication without deleting local evidence" \
  || fail "retained receipt published across pair movement"
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 82 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" --dry-run \
  > "$WORK/push-retry-dry.json" 2> "$WORK/push-retry-dry.err" || rc=$?
[ "$rc" -eq 9 ] && [ ! -e "$CAPTURE/args" ] && ! remote_has_prefix "$LARGE_HEAD" "$C2" \
  && grep -q 'dry-run made no receipt write or push' "$WORK/push-retry-dry.err" \
  && ! grep -q 'ensured on origin' "$WORK/push-retry-dry.err" \
  && pass "retained-receipt dry-run reports validation without claiming a push" \
  || fail "retained-receipt dry-run claimed or performed publication"
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 82 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C2" \
  > "$WORK/push-retry.json" 2> "$WORK/push-retry.err" || rc=$?
[ "$rc" -eq 9 ] && [ ! -e "$CAPTURE/args" ] \
  && jq -e '.receipt_reused == true and .clearance == false and .fanout_authorized == false' "$WORK/push-retry.json" >/dev/null \
  && remote_has_prefix "$LARGE_HEAD" "$C2" \
  && pass "identical retry publishes retained receipt without another review" \
  || fail "identical retry repeated review or failed to publish receipt"

# A later unavailable chunk leaves the approved prefix intact. Resume it
# from a separate checkout to prove the remote receipt carries continuity
# and the earlier chunk is not reviewed again.
rc=0
FAKE_ORCH_EXIT=4 run_wa "$POLICY_GOOD" reset 82 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C3" \
  > "$WORK/later-unavailable.json" 2> "$WORK/later-unavailable.err" || rc=$?
[ "$rc" -eq 4 ] && ! remote_has_prefix "$LARGE_HEAD" "$C3" \
  && grep -q 'a v3' "$CAPTURE/diff" && ! grep -q 'b v1' "$CAPTURE/diff" \
  && pass "later unavailable chunk preserves earlier prefix and reviews only its suffix" \
  || fail "later unavailable chunk lost or re-reviewed approved prefix"
SECOND_CANON="$WORK/second-canon"
git -C "$CANON" push -q origin "$LARGE_HEAD:refs/heads/historical-test-head"
git clone -q --no-checkout "$REMOTE" "$SECOND_CANON"
git -C "$SECOND_CANON" config user.email test@example.invalid
git -C "$SECOND_CANON" config user.name wave-audit-second
git -C "$SECOND_CANON" config tag.gpgsign false
rc=0
FAKE_ORCH_JSON=clean run_wa_repo "$SECOND_CANON" "$POLICY_GOOD" reset 82 \
  --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$C3" \
  > "$WORK/cross-checkout-resume.json" 2> "$WORK/cross-checkout-resume.err" || rc=$?
[ "$rc" -eq 9 ] && remote_has_prefix "$LARGE_HEAD" "$C3" \
  && grep -q 'a v3' "$CAPTURE/diff" && ! grep -q 'b v1' "$CAPTURE/diff" \
  && pass "cross-checkout resume continues after retained prefix without re-review" \
  || fail "cross-checkout receipt continuity failed"
cat "$CAPTURE/diff" >> "$HIST_CHUNKS"

# Retain the remaining three chunks. Every successful partial remains exit 9
# and explicitly denies fan-out.
for endpoint in "$C5" "$C6" "$LARGE_HEAD"; do
  rc=0
  FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 82 --repo owner/consumer \
    --base "$C1" --head-sha "$LARGE_HEAD" --historical-end "$endpoint" \
    > "$WORK/historical-clean.json" 2> "$WORK/historical-clean.err" || rc=$?
  [ "$rc" -eq 9 ] && jq -e \
    '.receipt_written == true and .clearance == false and .watermark_advanced == false and
     .fanout_authorized == false and .validated_verdict.verdict == "APPROVED" and
     (.validated_verdict.findings | length) == 0' "$WORK/historical-clean.json" >/dev/null \
    && pass "clean chunk through ${endpoint:0:7} retained with exit 9 and no clearance" \
    || fail "clean chunk through ${endpoint:0:7} did not retain safely"
  remote_has_prefix "$LARGE_HEAD" "$endpoint" \
    && pass "prefix receipt through ${endpoint:0:7} pushed" \
    || fail "prefix receipt through ${endpoint:0:7} missing"
  cat "$CAPTURE/diff" >> "$HIST_CHUNKS"
done

# The newly manifested file existed before the initial base. Its complete
# content must enter coverage in the admission chunk, matching full-range
# semantics rather than disappearing as an unchanged file.
grep -q 'legacy v1 predates every audit range' "$HIST_CHUNKS" \
  && pass "cumulative chunks cover pre-existing bytes at manifest admission" \
  || fail "newly manifested pre-existing bytes escaped cumulative chunks"
[ "$(git -C "$CANON" tag -l "wave-audit-prefix/$LARGE_HEAD/*" | wc -l | tr -d ' ')" -eq 5 ] \
  && pass "five exact contiguous prefix receipts retained" \
  || fail "historical receipt chain is not exactly five chunks"
receipt_body="$(git -C "$CANON" for-each-ref --format='%(contents)' "refs/tags/wave-audit-prefix/$LARGE_HEAD/$C6")"
printf '%s' "$receipt_body" | jq -e --arg base "$C5" --arg end "$C6" \
  --arg full "$LARGE_HEAD" '.clearance == false and .chunk_base == $base and
  .prefix_end == $end and .full_head == $full and (.manifest_blob|length) == 40 and
  (.scope_fingerprint|length) == 40 and
  .review_provenance.direction == "codex-reviews-claude" and
  .review_provenance.reviewer_identity == "nathanpayne-claude" and
  .review_provenance.adapter == "fake-claude" and
  (.review_provenance.canary_head | type == "string")' >/dev/null \
  && pass "receipt binds exact scope and actual reviewer provenance" \
  || fail "receipt bindings are incomplete"

# A different intended head with a different manifest blob has a separate
# namespace and starts from the supplied initial base; it cannot consume the
# completed chain for LARGE_HEAD.
printf '\n# manifest drift fixture\n' >> "$CANON/.mergepath-sync.yml"
git -C "$CANON" add .mergepath-sync.yml && git -C "$CANON" commit -qm manifest-drift
DRIFT_HEAD="$(git -C "$CANON" rev-parse HEAD)"
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 83 --repo owner/consumer \
  --base "$C1" --head-sha "$DRIFT_HEAD" --historical-end "$C2" --dry-run \
  > "$WORK/head-manifest-drift.json" 2> "$WORK/head-manifest-drift.err" || rc=$?
[ "$rc" -eq 9 ] && jq -e --arg base "$C1" --arg head "$DRIFT_HEAD" \
  '.historical_chunk.base == $base and .historical_chunk.full_head == $head and
   .receipt_written == false' "$WORK/head-manifest-drift.json" >/dev/null \
  && pass "intended-head and manifest drift cannot reuse another receipt chain" \
  || fail "different intended head reused retained prefix state"

# A boundary manifest that exists but cannot be read is not an empty scope.
READ_FAIL_BIN="$WORK/read-fail-bin"
mkdir -p "$READ_FAIL_BIN"
cat > "$READ_FAIL_BIN/git" <<'GIT'
#!/usr/bin/env bash
if printf '%s\n' "$*" | grep -Fq "show ${READ_FAIL_COMMIT}:.mergepath-sync.yml"; then
  exit 2
fi
exec "$REAL_GIT" "$@"
GIT
chmod +x "$READ_FAIL_BIN/git"
rc=0
PATH="$READ_FAIL_BIN:$PATH" REAL_GIT="$REAL_GIT" READ_FAIL_COMMIT="$C3" \
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 83 --repo owner/consumer \
  --base "$C1" --head-sha "$DRIFT_HEAD" --historical-end "$C3" \
  > "$WORK/manifest-read-failed.json" 2> "$WORK/manifest-read-failed.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'could not read .mergepath-sync.yml at historical boundary' "$WORK/manifest-read-failed.err" \
  && [ ! -e "$CAPTURE/args" ] \
  && pass "historical boundary manifest read failure stops before review or retention" \
  || fail "historical boundary manifest read failure became empty scope"

TREE_FAIL_BIN="$WORK/tree-fail-bin"
mkdir -p "$TREE_FAIL_BIN"
cat > "$TREE_FAIL_BIN/git" <<'GIT'
#!/usr/bin/env bash
case "$*" in
  *"cat-file -e ${TREE_FAIL_COMMIT}:.mergepath-sync.yml"*|*"ls-tree --name-only ${TREE_FAIL_COMMIT} -- .mergepath-sync.yml"*)
    exit 2 ;;
esac
exec "$REAL_GIT" "$@"
GIT
chmod +x "$TREE_FAIL_BIN/git"
rc=0
PATH="$TREE_FAIL_BIN:$PATH" REAL_GIT="$REAL_GIT" TREE_FAIL_COMMIT="$C3" \
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 83 --repo owner/consumer \
  --base "$C1" --head-sha "$DRIFT_HEAD" --historical-end "$C3" \
  > "$WORK/manifest-tree-failed.json" 2> "$WORK/manifest-tree-failed.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'could not inspect .mergepath-sync.yml at historical boundary' "$WORK/manifest-tree-failed.err" \
  && [ ! -e "$CAPTURE/args" ] \
  && pass "failed historical tree inspection cannot become absent manifest scope" \
  || fail "failed historical tree inspection was treated as absent manifest"

# A malformed zero-length receipt must fail before the chain walker can
# revisit the same cursor indefinitely.
DRIFT_MANIFEST_BLOB="$(git -C "$CANON" rev-parse "$DRIFT_HEAD:.mergepath-sync.yml")"
DRIFT_SCOPE="$(printf 'version=1\nbase=%s\nhead=%s\nmanifest=%s\nexcludes<<EOF\ntests/\ndocs/\nEOF\nscope<<EOF\nnewdir/\nscripts/\nEOF\n' \
  "$C1" "$DRIFT_HEAD" "$DRIFT_MANIFEST_BLOB" | git -C "$CANON" hash-object --stdin)"
BAD_RECEIPT="$WORK/bad-zero-receipt.json"
printf '%s' "$receipt_body" | jq --arg base "$C1" --arg head "$DRIFT_HEAD" \
  --arg manifest "$DRIFT_MANIFEST_BLOB" --arg scope "$DRIFT_SCOPE" --arg point "$C3" \
  '.initial_base=$base | .full_head=$head | .manifest_blob=$manifest |
   .scope_fingerprint=$scope | .chunk_base=$point | .prefix_end=$point' > "$BAD_RECEIPT"
BAD_TAG="wave-audit-prefix/$DRIFT_HEAD/$C3"
git -C "$CANON" tag -a "$BAD_TAG" "$C3" -F "$BAD_RECEIPT"
git -C "$CANON" push -q origin "refs/tags/$BAD_TAG"
rc=0
run_wa "$POLICY_GOOD" reset 83 --repo owner/consumer --base "$C1" \
  --head-sha "$DRIFT_HEAD" --finalize-historical \
  > "$WORK/bad-zero.json" 2> "$WORK/bad-zero.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'not a strict forward range' "$WORK/bad-zero.err" \
  && pass "zero-length receipt fails promptly before chain traversal" \
  || fail "zero-length receipt was accepted or hung chain traversal"

# Changing the configured scope cannot reuse the retained chain.
POLICY_SCOPE_DRIFT="$WORK/policy-scope-drift.yml"
awk '{ print; if ($0 ~ /- docs\//) print "    - newdir/" }' "$POLICY_GOOD" > "$POLICY_SCOPE_DRIFT"
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_SCOPE_DRIFT" reset 83 --repo owner/consumer \
  --base "$C1" --head-sha "$LARGE_HEAD" --finalize-historical \
  > "$WORK/scope-drift.json" 2> "$WORK/scope-drift.err" || rc=$?
[ "$rc" -eq 3 ] && grep -q 'incompatible with the pinned historical scope' "$WORK/scope-drift.err" \
  && pass "scope/config drift rejects retained receipts" \
  || fail "scope/config drift reused historical receipts"

# Merely finishing the last partial never finalizes. The explicit operation
# presents a labeled cumulative receipt package to the ordinary non-dry
# publication path; only its posted approval advances the full watermark.
HIST_SCOPE_FILES=0
HIST_SCOPE_BYTES=0
for endpoint in "$C2" "$C3" "$C5" "$C6" "$LARGE_HEAD"; do
  retained_receipt="$(git -C "$CANON" for-each-ref --format='%(contents)' \
    "refs/tags/wave-audit-prefix/$LARGE_HEAD/$endpoint")"
  HIST_SCOPE_FILES=$((HIST_SCOPE_FILES + $(printf '%s' "$retained_receipt" | jq -r .scope_files)))
  HIST_SCOPE_BYTES=$((HIST_SCOPE_BYTES + $(printf '%s' "$retained_receipt" | jq -r .scope_bytes)))
done
remote_has_tag "$LARGE_HEAD" && fail "partial chain advanced full watermark before finalization" \
  || pass "complete prefix chain alone grants no full-wave clearance"
rc=0
FAKE_TITLE_SHA="$LARGE_HEAD" FAKE_BRANCH_SHA="$LARGE_HEAD" \
FAKE_PAIR_DRIFT_AT=4 FAKE_CANARY_BASE_AFTER=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee \
run_wa_lane good 84 --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" \
  --finalize-historical > "$WORK/finalize-pair-drift.json" \
  2> "$WORK/finalize-pair-drift.err" || rc=$?
[ "$rc" -eq 3 ] && [ -e "$CAPTURE/args" ] && ! remote_has_tag "$LARGE_HEAD" \
  && [ -z "$(git -C "$CANON" tag -l "wave-audit-pass/$LARGE_HEAD")" ] \
  && grep -q 'before writing wave watermark' "$WORK/finalize-pair-drift.err" \
  && pass "post-finalization pair movement cannot advance full watermark" \
  || fail "post-finalization pair movement advanced stale authority"
for final_rc in 4 5; do
  rc=0
  FAKE_ORCH_EXIT="$final_rc" run_wa "$POLICY_GOOD" reset 84 --repo owner/consumer --base "$C1" \
    --head-sha "$LARGE_HEAD" --finalize-historical > "$WORK/historical-final-failed.json" \
    2> "$WORK/historical-final-failed.err" || rc=$?
  [ "$rc" -eq "$final_rc" ] && ! remote_has_tag "$LARGE_HEAD" \
    && grep -q 'do NOT fan out or treat retained prefixes as clearance' "$WORK/historical-final-failed.err" \
    && ! grep -q 'wave may proceed' "$WORK/historical-final-failed.err" \
    && pass "historical finalization exit $final_rc leaves watermark unchanged and denies fan-out" \
    || fail "historical finalization exit $final_rc exposed ordinary fail-open semantics"
done
run_wa "$POLICY_GOOD" reset 84 --repo owner/consumer --base "$C1" \
  --head-sha "$LARGE_HEAD" --finalize-historical > "$WORK/historical-final.json" \
  2> "$WORK/historical-final.err" \
  && pass "explicit historical finalization uses ordinary approval path" \
  || fail "explicit historical finalization failed"
if grep -q -- '--dry-run' "$CAPTURE/args"; then
  fail "historical finalization incorrectly used dry-run publication"
else
  pass "historical finalization is the sole non-dry publication step"
fi
jq -e '.artifact_kind == "wave-audit-cumulative-coverage-receipts" and
  .clearance == false and .claims_prior_posted_approval == false and
  (.review_instruction | contains("not a code diff") and contains("not a prior posted approval")) and
  (.receipts | length) == 5' < <(sed -n '/^+{/,$s/^+//p' "$CAPTURE/diff") >/dev/null \
  && grep -Eq '^@@ -0,0 \+1,[0-9]+ @@$' "$CAPTURE/diff" \
  && pass "final reviewer input identifies cumulative receipts without claiming prior approval" \
  || fail "final cumulative receipt package is mislabeled or incomplete"
remote_has_tag "$LARGE_HEAD" && pass "only explicit successful finalization advances full watermark" \
  || fail "successful finalization did not advance full watermark"
# #2633: with no overridden receipt and no override flag, finalization's
# watermark carries no override marker (control for the case below).
git -C "$CANON" for-each-ref --format='%(contents)' "refs/tags/wave-audit-pass/$LARGE_HEAD" | grep -q 'admin-override=true' \
  && fail "finalization without an overridden receipt marked admin-override" \
  || pass "finalization without an overridden receipt is not marked admin-override"
# A finalization whose retained receipt was validated past an overridden
# tripwire needs no override of its own, yet its watermark is marked.
OVR_HEAD="$(git -C "$CANON" commit-tree "$LARGE_HEAD^{tree}" -p "$LARGE_HEAD" -m 'override finalization head')"
rc=0
FAKE_ORCH_JSON=clean FAKE_ORCH_OVERRIDE=1 run_wa "$POLICY_GOOD" reset 85 --repo owner/consumer \
  --base "$C1" --head-sha "$OVR_HEAD" --historical-end "$OVR_HEAD" --admin-override 'Owner: run it' \
  > "$WORK/override-chunk.json" 2> "$WORK/override-chunk.err" || rc=$?
[ "$rc" -eq 9 ] && pass "overridden historical chunk retained for the finalization case" \
  || fail "overridden historical chunk returned $rc: $(tail -n 2 "$WORK/override-chunk.err")"
rc=0
run_wa "$POLICY_GOOD" reset 85 --repo owner/consumer --base "$C1" --head-sha "$OVR_HEAD" \
  --finalize-historical > "$WORK/override-final.json" 2> "$WORK/override-final.err" || rc=$?
git -C "$CANON" fetch -q --force "$REMOTE" "refs/tags/wave-audit-pass/$OVR_HEAD:refs/tags/wave-audit-pass/$OVR_HEAD" 2>/dev/null || true
[ "$rc" -eq 0 ] && ! grep -Fxq -- '--admin-override' "$CAPTURE/args" \
  && git -C "$CANON" for-each-ref --format='%(contents)' "refs/tags/wave-audit-pass/$OVR_HEAD" | grep -q 'admin-override=true' \
  && pass "finalization over an overridden receipt marks the watermark admin-override=true" \
  || fail "finalization over an overridden receipt (rc=$rc) left the watermark unmarked: $(tail -n 2 "$WORK/override-final.err")"
jq -e --argjson files "$HIST_SCOPE_FILES" --argjson bytes "$HIST_SCOPE_BYTES" \
  '.scope_files == $files and .scope_bytes == $bytes' "$WORK/historical-final.json" >/dev/null \
  && git -C "$CANON" for-each-ref --format='%(contents)' "refs/tags/wave-audit-pass/$LARGE_HEAD" \
    | grep -Fq "files=$HIST_SCOPE_FILES bytes=$HIST_SCOPE_BYTES" \
  && grep -Fq "${HIST_SCOPE_FILES} file(s), ${HIST_SCOPE_BYTES} bytes across retained chunks" \
    "$WORK/historical-final.err" \
  && pass "historical finalization reports cumulative retained coverage metrics" \
  || fail "historical finalization reported receipt-package metrics as audited coverage"

# Fixed intended-head scope survives intermediate manifest removal. A path
# present at both the initial base and full head keeps ordinary deltas in the
# removal chunk, so its old bytes cannot disappear from cumulative coverage.
mkdir -p "$CANON/churn"
printf 'old\n' > "$CANON/churn/f.txt"
cat >> "$CANON/.mergepath-sync.yml" <<'YAML'
  - path: churn/
    type: kit
    consumers: all
YAML
git -C "$CANON" add -A && git -C "$CANON" commit -qm churn-base
CHURN_BASE="$(git -C "$CANON" rev-parse HEAD)"
printf 'new\n' > "$CANON/churn/f.txt"
awk 'BEGIN{drop=0} /  - path: churn\//{drop=1; next} drop && /    consumers: all/{drop=0; next} !drop{print}' \
  "$CANON/.mergepath-sync.yml" > "$WORK/churn-manifest.yml"
mv "$WORK/churn-manifest.yml" "$CANON/.mergepath-sync.yml"
git -C "$CANON" add -A && git -C "$CANON" commit -qm churn-removed
CHURN_MIDDLE="$(git -C "$CANON" rev-parse HEAD)"
cat >> "$CANON/.mergepath-sync.yml" <<'YAML'
  - path: churn/
    type: kit
    consumers: all
YAML
printf 'newer\n' > "$CANON/churn/f.txt"
git -C "$CANON" add .mergepath-sync.yml churn/f.txt && git -C "$CANON" commit -qm churn-readmitted
CHURN_HEAD="$(git -C "$CANON" rev-parse HEAD)"
RECEIPT_TMP="$WORK/receipt-tmp"
mkdir -p "$RECEIPT_TMP"
rc=0
TMPDIR="$RECEIPT_TMP" FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 85 --repo owner/consumer \
  --base "$CHURN_BASE" --head-sha "$CHURN_HEAD" --historical-end "$CHURN_MIDDLE" \
  > "$WORK/churn-first.json" 2> "$WORK/churn-first.err" || rc=$?
[ "$rc" -eq 9 ] && grep -q '^-old' "$CAPTURE/diff" && grep -q '^+new' "$CAPTURE/diff" \
  && pass "removal chunk retains ordinary delta for initial-and-final common path" \
  || fail "intermediate manifest removal suppressed old-byte coverage"
if find "$RECEIPT_TMP" -type f -name 'wave-audit-prefix.*' | grep -q .; then
  fail "successful historical chunk leaked its receipt temp file"
else
  pass "successful historical chunk cleans its receipt temp file"
fi
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 85 --repo owner/consumer \
  --base "$CHURN_BASE" --head-sha "$CHURN_HEAD" --historical-end "$CHURN_HEAD" \
  > "$WORK/churn-second.json" 2> "$WORK/churn-second.err" || rc=$?
[ "$rc" -eq 9 ] && remote_has_prefix "$CHURN_HEAD" "$CHURN_HEAD" \
  && pass "readmission chunk completes fixed-scope two-chunk coverage" \
  || fail "readmission chunk did not complete fixed-scope coverage"

# Real Phase 4b adapters reject an empty diff. Refuse an empty historical
# chunk locally rather than dispatching or manufacturing reviewer evidence.
printf 'excluded-only churn\n' >> "$CANON/tests/t.sh"
git -C "$CANON" add tests/t.sh && git -C "$CANON" commit -qm churn-empty-suffix
EMPTY_HIST_HEAD="$(git -C "$CANON" rev-parse HEAD)"
rc=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 86 --repo owner/consumer \
  --base "$CHURN_HEAD" --head-sha "$EMPTY_HIST_HEAD" --historical-end "$EMPTY_HIST_HEAD" \
  > "$WORK/empty-historical.json" 2> "$WORK/empty-historical.err" || rc=$?
[ "$rc" -eq 3 ] && [ ! -e "$CAPTURE/args" ] \
  && jq -e '.skipped == "empty-historical-chunk" and .clearance == false and
    .receipt_written == false and .watermark_advanced == false and
    .fanout_authorized == false' "$WORK/empty-historical.json" >/dev/null \
  && grep -q 'choose a later endpoint that coalesces this empty interval' "$WORK/empty-historical.err" \
  && pass "empty historical chunk refuses before adapter dispatch or receipt" \
  || fail "empty historical chunk reached adapter or claimed reviewer evidence"

echo
# Capture mode must preserve normal, historical-chunk and finalization inputs
# without invoking the orchestrator or publishing any tag.
capture_tags_before="$(git -C "$CANON" tag -l)"
capture_remote_before="$(git ls-remote --tags "$REMOTE")"
mkdir "$WORK/capture-normal" "$WORK/capture-chunk" "$WORK/capture-final"
run_wa "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$C1" --head-sha "$C2" \
  --capture-input-dir "$WORK/capture-normal" >/dev/null 2>"$WORK/capture-normal.err"
if [ ! -e "$CAPTURE/args" ] && grep -q '^diff --git a/scripts/a.sh' "$WORK/capture-normal/review.diff" \
   && jq -e --arg base "$C1" --arg head "$C2" \
     '.canonical_base_sha == $base and .canonical_head_sha == $head and .historical_end_sha == "" and .finalize_historical == false and .base_on_first_parent == true' \
     "$WORK/capture-normal/scope.json" >/dev/null; then
  pass "normal capture regenerates curated bytes and complete scope without dispatch"
else fail "normal capture"; fi
# #2633: a base reached only through a merge's second parent is not a merged
# hub state; capture records that so escalation keeps the tripwires.
SIDE="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$C1" -m 'side branch, never merged on its own')"
MERGED="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$C2" -p "$SIDE" -m 'merge side')"
mkdir "$WORK/capture-second-parent"
run_wa "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$SIDE" --head-sha "$MERGED" \
  --capture-input-dir "$WORK/capture-second-parent" >/dev/null 2>"$WORK/capture-second-parent.err" || true
if jq -e '.base_on_first_parent == false' "$WORK/capture-second-parent/scope.json" >/dev/null 2>&1; then
  pass "capture records a second-parent base as off the first-parent history"
else fail "second-parent base provenance: $(tail -n 2 "$WORK/capture-second-parent.err")"; fi
# The audited head must have merged: it is on the first-parent history of the
# hub's default branch as GitHub serves it (#2694), not merely byte-equal to
# some commit, and not judged by any local branch, symref or checkout HEAD.
# The hub fixture serves `trunk` as its default; its `main` holds an unmerged
# feature, so the default is read from what the server serves, not a name.
FEATURE="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$C1" -m 'unmerged feature commit on the watermark')"
LOCAL_ONLY="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$MERGED" -m 'local commit never pushed to the hub')"
git -C "$CANON" push -q "$HUB_FIXTURE" "$MERGED:refs/heads/trunk" "$FEATURE:refs/heads/main" "$SIDE:refs/heads/side-anchor"
git -C "$HUB_FIXTURE" symbolic-ref HEAD refs/heads/trunk
git -C "$CANON" push -q origin "$LOCAL_ONLY:refs/heads/local-anchor" "$FEATURE:refs/heads/feature-anchor"
TRUSTED="$WORK/trusted-checkout"; rm -rf "$TRUSTED"
# The trusted checkout sits on a local commit the hub never received, with a
# stale origin/HEAD naming the feature branch: neither may matter.
git clone -q "$REMOTE" "$TRUSTED" && git -C "$TRUSTED" checkout -q --detach "$LOCAL_ONLY"
git -C "$TRUSTED" update-ref refs/remotes/origin/feature-anchor "$FEATURE"
git -C "$TRUSTED" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/feature-anchor
for hcase in "$C2:true:a merged head on the hub default branch's first-parent history" \
             "$MERGED:true:the hub default branch tip itself" \
             "$LOCAL_ONLY:false:an unpushed commit on the trusted checkout's own HEAD" \
             "$FEATURE:false:an unmerged feature commit, even on the hub's main and the local origin/HEAD" \
             "$SIDE:false:a commit reachable only through a merge's second parent"; do
  h=${hcase%%:*}; rest=${hcase#*:}; want=${rest%%:*}; label=${rest#*:}
  rm -rf "$WORK/capture-default"; mkdir "$WORK/capture-default"
  run_wa_repo "$TRUSTED" "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$C1" --head-sha "$h" \
    --capture-input-dir "$WORK/capture-default" >/dev/null 2>"$WORK/capture-default.err" || true
  if jq -e --argjson want "$want" '.head_on_hub_default == $want' "$WORK/capture-default/scope.json" >/dev/null 2>&1; then
    pass "capture records head_on_hub_default=$want for $label"
  else fail "head_on_hub_default for $label: $(cat "$WORK/capture-default/scope.json" 2>/dev/null) $(tail -n 2 "$WORK/capture-default.err")"; fi
done
# An unreachable hub withholds the exemption rather than granting it.
rm -rf "$WORK/capture-default"; mkdir "$WORK/capture-default"
HUB_FIXTURE_URL_SAVED="$HUB_FIXTURE_URL"; HUB_FIXTURE_URL="file://$WORK/no-such-hub.git"
run_wa_repo "$TRUSTED" "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$C1" --head-sha "$C2" \
  --capture-input-dir "$WORK/capture-default" >/dev/null 2>"$WORK/capture-default.err" || true
HUB_FIXTURE_URL="$HUB_FIXTURE_URL_SAVED"
if jq -e '.head_on_hub_default == false' "$WORK/capture-default/scope.json" >/dev/null 2>&1; then
  pass "an unreachable hub records head_on_hub_default=false (withheld, never granted)"
else fail "unreachable hub: $(cat "$WORK/capture-default/scope.json" 2>/dev/null) $(tail -n 2 "$WORK/capture-default.err")"; fi
git -C "$REMOTE" update-ref -d refs/heads/local-anchor; git -C "$REMOTE" update-ref -d refs/heads/feature-anchor
# A recent base with more than a pipe buffer of older history behind it
# (2,500 commits of 41 bytes is ~100 KiB) is the real watermark shape. rev-list
# prints newest first, so an early `grep -q` exit on the base SIGPIPEs it
# under pipefail and reads the valid base as off the history.
LONG_TIP="$C2"
for _ in $(seq 1 2500); do
  LONG_TIP="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$LONG_TIP" -m 'long first-parent history')"
done
RECENT_BASE="$LONG_TIP"
for _ in 1 2 3; do
  LONG_TIP="$(git -C "$CANON" commit-tree "$C2^{tree}" -p "$LONG_TIP" -m 'recent wave')"
done
mkdir "$WORK/capture-long-history"
run_wa "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$RECENT_BASE" --head-sha "$LONG_TIP" \
  --capture-input-dir "$WORK/capture-long-history" >/dev/null 2>"$WORK/capture-long-history.err" || true
if jq -e '.base_on_first_parent == true' "$WORK/capture-long-history/scope.json" >/dev/null 2>&1; then
  pass "capture finds a recent first-parent base with a full pipe buffer of history behind it"
else fail "long-history base provenance: $(tail -n 2 "$WORK/capture-long-history.err")"; fi
run_wa "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$CHURN_BASE" --head-sha "$EMPTY_HIST_HEAD" \
  --historical-end "$CHURN_MIDDLE" --capture-input-dir "$WORK/capture-chunk" >/dev/null 2>"$WORK/capture-chunk.err"
if [ ! -e "$CAPTURE/args" ] && grep -q '^-old' "$WORK/capture-chunk/review.diff" \
   && jq -e --arg end "$CHURN_MIDDLE" '.historical_end_sha == $end and .finalize_historical == false' \
     "$WORK/capture-chunk/scope.json" >/dev/null; then
  pass "historical chunk capture regenerates the pinned committed range"
else fail "historical chunk capture"; fi
run_wa "$POLICY_GOOD" reset 87 --repo owner/consumer --base "$C1" --head-sha "$LARGE_HEAD" \
  --finalize-historical --capture-input-dir "$WORK/capture-final" >/dev/null 2>"$WORK/capture-final.err"
if [ ! -e "$CAPTURE/args" ] && jq -e '.finalize_historical == true and .historical_end_sha == ""' \
     "$WORK/capture-final/scope.json" >/dev/null \
   && jq -e '.artifact_kind == "wave-audit-cumulative-coverage-receipts" and (.receipts | length) == 5' \
     < <(sed -n '/^+{/,$s/^+//p' "$WORK/capture-final/review.diff") >/dev/null; then
  pass "finalization capture regenerates the complete historical receipt package"
else fail "finalization capture"; fi
if [ "$(git -C "$CANON" tag -l)" = "$capture_tags_before" ] \
   && [ "$(git ls-remote --tags "$REMOTE")" = "$capture_remote_before" ]; then
  pass "all capture modes leave local and remote publication state unchanged"
else fail "capture mode published a receipt or watermark"; fi

# ===========================================================================
echo "wave-audit.sh — binding the barrier to the canary's Codex request (#2771)"
# ===========================================================================
# A publishing run binds the orchestrator's Codex arm to ONE request and
# passes it as --wave-codex-request; the barrier then clears only on the
# answer to that request. FAKE_ORCH_EXIT=4 keeps the watermark still.
_bind_case() { # <label> <want-rc> <want-requests> <want-bound|none|nodispatch> <args...>
  local label="$1" want_rc="$2" want_req="$3" want_bound="$4" rc=0 n=0 bound=nodispatch; shift 4
  FAKE_ORCH_EXIT="${FAKE_ORCH_EXIT:-4}" run_wa "$POLICY_GOOD" reset 91 --repo owner/consumer "$@" \
    >/dev/null 2>"$WORK/bind-case.err" || rc=$?
  [ ! -f "$CAPTURE/codex-request" ] || n=$(wc -l < "$CAPTURE/codex-request" | tr -d ' ')
  if [ -e "$CAPTURE/args" ]; then
    bound="$(awk 'prev == "--wave-codex-request" { print; exit } { prev = $0 }' "$CAPTURE/args")"
    bound="${bound:-none}"
  fi
  if [ "$rc" = "$want_rc" ] && [ "$n" = "$want_req" ] && [ "$bound" = "$want_bound" ]; then
    pass "#2771: $label"
  else
    fail "#2771: $label (rc=$rc want $want_rc; requests=$n want $want_req; bound=$bound want $want_bound): $(tail -n 2 "$WORK/bind-case.err")"
  fi
}
_author_req() { jq -nc --argjson id "$1" '{id:$id,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:"2026-10-29T12:00:00Z"}'; }
_bind_case "no Codex signal: one request is sent and the barrier is bound to it" 4 1 9001 --base "$C1" --head-sha "$C2"
grep -qx -- "--trigger-only --allow-moving-head 91 owner/consumer GATED=true" "$CAPTURE/codex-request" \
  && grep -qx -- "--diagnostic-signal-only 91 owner/consumer skip_ci=1 require=1 sub=false" "$CAPTURE/codex-check" \
  && pass "#2771: the check uses the barrier's flag and overrides; the request is trigger-only and gated" \
  || fail "#2771: check/request argv wrong: $(cat "$CAPTURE/codex-check" "$CAPTURE/codex-request" 2>/dev/null)"
FAKE_CODEX_CHECK_EXIT=0 \
  _bind_case "Codex already spoke on the head: no request, barrier unbound (today's behaviour)" 4 0 none --base "$C1" --head-sha "$C2"
FAKE_CODEX_CHECK_EXIT=2 \
  _bind_case "Codex cannot report: no request, barrier unbound" 4 0 none --base "$C1" --head-sha "$C2"
# Codex on #2875: an outstanding author request for this head is bound before
# the rc-0 shortcut. A rerun after an unsolicited App review completed must
# still wait for the audit's own request instead of opening on that review.
FAKE_CODEX_CHECK_EXIT=0 FAKE_CANARY_COMMENTS="[[$(_author_req 501)]]" \
  _bind_case "rerun after an unsolicited review: the outstanding request stays bound" 4 0 501 --base "$C1" --head-sha "$C2"
[ ! -e "$CAPTURE/codex-check" ] \
  && pass "#2771: with an outstanding request the rc-0 shortcut is never consulted" \
  || fail "#2771: the signal check ran despite an outstanding request"
# Codex on #2875: a request before the head's last transition (here a
# force-push, by GitHub's clock) belongs to an earlier canary head, so it is
# not bound; a fresh request is sent and bound.
FAKE_FORCE_PUSHES=2026-10-29T13:00:00Z FAKE_CANARY_COMMENTS="[[$(_author_req 501)]]" \
FAKE_CANARY_COMMENTS_AFTER="[[$(_author_req 501),$(jq -nc '{id:9003,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:"2026-10-29T13:05:00Z"}')]]" \
  _bind_case "a request from an earlier head is not bound; a fresh one is sent and bound" 4 1 9003 --base "$C1" --head-sha "$C2"
FAKE_TIMELINE_EXIT=1 \
  _bind_case "an unreadable head-transition timeline fails closed before any request" 3 0 nodispatch --base "$C1" --head-sha "$C2"
FAKE_PR_CREATED=yesterday \
  _bind_case "a malformed PR creation time fails closed before any request" 3 0 nodispatch --base "$C1" --head-sha "$C2"
# Phase 4b on #2875: freshness never reads the pusher-set committer date, so a
# future-dated head cannot discard the audit's real request. Only GitHub's
# clock is consulted: a request after the PR opened and after the last
# force-push stays bound even when the rc-0 shortcut would otherwise apply.
FAKE_CODEX_CHECK_EXIT=0 FAKE_FORCE_PUSHES="2026-10-29T11:30:00Z" FAKE_CANARY_COMMENTS="[[$(_author_req 501)]]" \
  _bind_case "only GitHub's clock decides freshness: the audit's request after the last force-push stays bound" 4 0 501 --base "$C1" --head-sha "$C2"
WAVE_AUDIT_TEST_CANARY_HEAD=not-a-sha \
  _bind_case "no verified canary head fails closed before any request" 3 0 nodispatch --base "$C1" --head-sha "$C2"
FAKE_CODEX_CHECK_EXIT=3 \
  _bind_case "an unreadable Codex signal fails closed before any request or review" 3 0 nodispatch --base "$C1" --head-sha "$C2"
FAKE_CANARY_COMMENTS="[[$(_author_req 501)]]" \
  _bind_case "a rerun binds the existing author request instead of sending another" 4 0 501 --base "$C1" --head-sha "$C2"
FAKE_CANARY_COMMENTS="[[$(_author_req 501),$(_author_req 505)]]" \
  _bind_case "with several author requests the latest one (the superseding request) is bound" 4 0 505 --base "$C1" --head-sha "$C2"
FAKE_CANARY_COMMENTS='[[{"id":600,"user":{"login":"someone"},"body":"@codex review","created_at":"2026-10-29T11:00:00Z"}]]' \
FAKE_CANARY_COMMENTS_AFTER="[[{\"id\":600,\"user\":{\"login\":\"someone\"},\"body\":\"@codex review\",\"created_at\":\"2026-10-29T11:00:00Z\"},$(_author_req 9002)]]" \
  _bind_case "a foreign mention is not the author's request: one is sent and bound" 4 1 9002 --base "$C1" --head-sha "$C2"
FAKE_TRIGGER_POSTED=false FAKE_CANARY_COMMENTS_AFTER='[[]]' \
  _bind_case "a signal that appears before the requester's scan: nothing posted, barrier unbound" 4 1 none --base "$C1" --head-sha "$C2"
FAKE_TRIGGER_POSTED=true FAKE_CANARY_COMMENTS_AFTER='[[]]' \
  _bind_case "a reported post with no new author request fails closed" 3 1 nodispatch --base "$C1" --head-sha "$C2"
_bind_case "a dry run sends no request and binds nothing" 4 0 none --base "$C1" --head-sha "$C2" --dry-run
FAKE_CODEX_REQUEST_EXIT=5 \
  _bind_case "Codex not enabled (requester exit 5): barrier unbound" 4 1 none --base "$C1" --head-sha "$C2"
FAKE_CODEX_REQUEST_EXIT=7 \
  _bind_case "a spent request cap (requester exit 7): barrier unbound, its cap path decides" 4 1 none --base "$C1" --head-sha "$C2"
FAKE_CODEX_REQUEST_EXIT=6 \
  _bind_case "unaccounted feedback (requester exit 6) stops with exit 7 before review" 7 1 nodispatch --base "$C1" --head-sha "$C2"
FAKE_CODEX_REQUEST_EXIT=3 \
  _bind_case "a failed request stops with exit 3 before review" 3 1 nodispatch --base "$C1" --head-sha "$C2"
FAKE_COMMENTS_EXIT=1 \
  _bind_case "an unreadable canary timeline fails closed without requesting" 3 0 nodispatch --base "$C1" --head-sha "$C2"
FAKE_CANARY_COMMENTS='{"not":"an array"}' \
  _bind_case "a malformed comments read fails closed without requesting" 3 0 nodispatch --base "$C1" --head-sha "$C2"

echo "wave-audit.sh — holding a wave whose reviewer was unavailable (#2879)"
# Every case is a predicate: it returns 0 when the behaviour is right, so the
# same case runs against the production script and against mutants of it.
POLICY_HOLD="$WORK/policy-hold.yml"
cat "$POLICY_GOOD" > "$POLICY_HOLD"
printf '  unavailable_policy: hold\n  hold_max_attempts: 2\n' >> "$POLICY_HOLD"
POLICY_OFF_EXPLICIT="$WORK/policy-off.yml"
cat "$POLICY_GOOD" > "$POLICY_OFF_EXPLICIT"
printf '  unavailable_policy: fail-open\n' >> "$POLICY_OFF_EXPLICIT"
FAKE_COMMENT="$WORK/fake-comment.sh"
cat > "$FAKE_COMMENT" <<'FAKE'
#!/usr/bin/env bash
: "${CAPTURE:?}"
[ "${FAKE_COMMENT_EXIT:-0}" = 0 ] || exit "$FAKE_COMMENT_EXIT"
printf '%s\n' "$*" >> "$CAPTURE/comment-argv"
prev=""
for a in "$@"; do
  if [ "$prev" = --body-file ]; then cat "$a" >> "$CAPTURE/comments"; cp "$a" "$CAPTURE/last-comment"; fi
  prev="$a"
done
# FAKE_RACE_BLOCK_REF: a concurrent audit records this block during the POST.
[ -z "${FAKE_RACE_BLOCK_REF:-}" ] || git -C "$FAKE_RACE_REMOTE" tag "$FAKE_RACE_BLOCK_REF" "$FAKE_RACE_OBJ"
# FAKE_COMMENT_SILENT: exit 0 but print no URL (a post that cannot be shown).
[ -z "${FAKE_COMMENT_SILENT:-}" ] || exit 0
printf 'https://github.com/owner/consumer/pull/82#issuecomment-%s\n' "$(wc -l < "$CAPTURE/comment-argv" | tr -d ' ')"
FAKE
chmod +x "$FAKE_COMMENT"
# Holds reject at the remote when REJECT_HOLD_PUSH is set (local transport
# hands the hook the pusher's environment).
cat > "$REMOTE/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
while read -r _old _new ref; do
  case "$ref" in refs/tags/wave-audit-hold/*) [ -z "${REJECT_HOLD_PUSH:-}" ] || exit 1 ;; esac
  case "$ref" in refs/tags/wave-audit-block/*-1) [ -z "${REJECT_PERMANENT_BLOCK:-}" ] || exit 1 ;; esac
done
exit 0
HOOK
chmod +x "$REMOTE/hooks/pre-receive"

# The release reads the canary's feedback accounting live. FAKE_ACCT picks the
# answer; after-post turns unaccounted once a canary record exists.
FAKE_ACCT_CMD="$WORK/fake-accounting.sh"
cat > "$FAKE_ACCT_CMD" <<'FAKE'
#!/usr/bin/env bash
mode="${FAKE_ACCT:-clear}"
if [ "$mode" = after-post ]; then
  if [ -e "${CAPTURE:?}/last-comment" ]; then mode=unaccounted; else mode=clear; fi
fi
case "$mode" in
  clear) printf '{"status":"clear","posted":0,"accounted":0}\n' ;;
  unaccounted) printf '{"status":"unaccounted","posted":1,"accounted":0}\n'; exit 1 ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$FAKE_ACCT_CMD"
export MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$FAKE_ACCT_CMD"
HOLD_HEAD="$C3"; HOLD_BASE="$C2"
QUOTE="Release this wave unaudited; the canary is byte-verified and CI is green."
reset_holds() {
  local t
  for t in $(git -C "$REMOTE" tag -l 'wave-audit-hold/*') $(git -C "$REMOTE" tag -l 'wave-audit-block/*') "wave-audit-pass/$HOLD_HEAD" "wave-audit-pass/$C4"; do
    git -C "$REMOTE" tag -d "$t" >/dev/null 2>&1 || true
  done
  for t in $(git -C "$CANON" tag -l 'wave-audit-hold/*') $(git -C "$CANON" tag -l 'wave-audit-block/*') "wave-audit-pass/$HOLD_HEAD" "wave-audit-pass/$C4"; do
    git -C "$CANON" tag -d "$t" >/dev/null 2>&1 || true
  done
}
holds_on_origin() { git ls-remote --refs --tags "$REMOTE" "refs/tags/wave-audit-hold/$HOLD_HEAD/$HOLD_BASE/*" | grep -c . || true; }
HOLD_OUT="$WORK/hold.out"; HOLD_ERR="$WORK/hold.err"
hrun() { # hrun <policy> <args...>; rc in HRC. Runs the script at $WA.
  HRC=0
  WAVE_AUDIT_COMMENT_CMD="$FAKE_COMMENT" GH_AS_REVIEWER_IDENTITY="${GH_AS_REVIEWER_IDENTITY-nathanpayne-claude}" \
    run_wa "$1" reset "${@:2}" > "$HOLD_OUT" 2> "$HOLD_ERR" || HRC=$?
}
hold_args=(82 --repo owner/consumer --base "$HOLD_BASE" --head-sha "$HOLD_HEAD")
dispatched() { [ -e "$CAPTURE/args" ]; }
asked_codex() { [ -e "$CAPTURE/codex-request" ] || [ -e "$CAPTURE/codex-check" ]; }

t_switch_off() { # default policy: exit 4 fails open exactly as before
  reset_holds
  FAKE_ORCH_EXIT=4 FAKE_ORCH_JSON=unavailable hrun "$POLICY_GOOD" "${hold_args[@]}"
  [ "$HRC" = 4 ] && [ "$(holds_on_origin)" = 0 ] && [ ! -e "$CAPTURE/comments" ] \
    && grep -q 'the wave may proceed on CI + lane' "$HOLD_ERR" \
    && jq -e 'has("audit_state") or has("hold") or has("fanout_authorized") | not' "$HOLD_OUT" >/dev/null
}
t_switch_off_explicit() {
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_OFF_EXPLICIT" "${hold_args[@]}"
  [ "$HRC" = 4 ] && [ "$(holds_on_origin)" = 0 ] && ! jq -e 'has("hold")' "$HOLD_OUT" >/dev/null
}
t_clean() { # switch on, reviewer available: unchanged approval plus audit_state
  reset_holds
  FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 0 ] && remote_has_tag "$HOLD_HEAD" && [ ! -e "$CAPTURE/comments" ] \
    && jq -e '.audit_state == "approved" and .audited == true and .watermark_advanced == true' "$HOLD_OUT" >/dev/null
}
t_hold_then_clear() {
  reset_holds
  FAKE_ORCH_EXIT=4 FAKE_ORCH_JSON=unavailable hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 11 ] || return 1
  [ "$(holds_on_origin)" = 1 ] && ! remote_has_tag "$HOLD_HEAD" || return 1
  jq -e '.audit_state == "held" and .audited == false and .fanout_authorized == false
    and .watermark_advanced == false and .hold.attempt == 1 and .hold.max_attempts == 2
    and .hold.orchestrator_exit == 4 and .hold.recovery_command == null
    and .hold.codex_evidence == "wave-request-other-request-after-bound"
    and .hold.codex_binding.request == "9001"
    and .hold.codex_binding.requests == [9001,9002]
    and (.hold.hold_comment_url | test("issuecomment"))' "$HOLD_OUT" >/dev/null || return 1
  grep -q 'mergepath-wave-audit-hold:v1' "$CAPTURE/comments" && grep -q 'no independent audit was performed' "$CAPTURE/comments" || return 1
  ! grep -qi 'may proceed' "$HOLD_ERR" || return 1
  ! grep -Eqi 'approv|reviewed' "$CAPTURE/comments" || return 1
  FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 0 ] && remote_has_tag "$HOLD_HEAD" && jq -e '.audit_state == "approved"' "$HOLD_OUT" >/dev/null
}
t_terminal() { # attempt M is terminal; later runs neither ask Codex nor dispatch
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  jq -e '.audit_state == "needs-owner" and .hold.attempt == 2
    and (.hold.recovery_command == "scripts/wave-audit.sh 82 --repo owner/consumer --base '"$HOLD_BASE"' --head-sha '"$HOLD_HEAD"' --owner-release \"<verbatim owner quote>\"")' \
    "$HOLD_OUT" >/dev/null || return 1
  grep -qF -- "--base $HOLD_BASE --head-sha $HOLD_HEAD --owner-release \"<verbatim owner quote>\"" "$HOLD_ERR" || return 1
  grep -qF -- '--owner-release "<verbatim owner quote>"' "$CAPTURE/comments" || return 1
  FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 12 ] && ! dispatched && ! asked_codex && [ "$(holds_on_origin)" = 2 ] \
    && ! remote_has_tag "$HOLD_HEAD" && grep -qF -- '--owner-release' "$HOLD_ERR"
}
to_terminal() {
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 12 ]
}
t_release() {
  to_terminal || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "  $QUOTE  "
  [ "$HRC" = 13 ] && ! dispatched && ! asked_codex && ! remote_has_tag "$HOLD_HEAD" || return 1
  jq -e --arg q "$QUOTE" '.audit_state == "released-unaudited" and .audited == false
    and .fanout_authorized == true and .watermark_advanced == false
    and .owner_release.quote == $q and .owner_release.authorized_by == "nathanjohnpayne"
    and .owner_release.released_by == "nathanpayne-claude" and .owner_release.holds_recorded == 2
    and (.owner_release.comment_url | test("issuecomment"))' "$HOLD_OUT" >/dev/null || return 1
  grep -qF "> $QUOTE" "$CAPTURE/comments" && grep -q 'released unaudited by owner' "$CAPTURE/comments" \
    && grep -q 'mergepath-wave-audit-release:v1' "$CAPTURE/comments" || return 1
  # A release after one hold needs no exhausted budget, and leaves the next
  # audit's base where it was: the range is re-covered later, not forgiven.
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 13 ] && ! remote_has_tag "$HOLD_HEAD"
}
bad_release() { # bad_release <setup: terminal|none> <policy> <args...>
  local setup="$1" policy="$2"; shift 2
  if [ "$setup" = terminal ]; then to_terminal || return 1; else reset_holds; fi
  hrun "$policy" "$@"
  [ "$HRC" = 3 ] && [ ! -e "$CAPTURE/comments" ] && ! dispatched && ! remote_has_tag "$HOLD_HEAD"
}
t_bad_placeholder() { bad_release terminal "$POLICY_HOLD" "${hold_args[@]}" --owner-release "<verbatim owner quote>"; }
t_bad_brackets() { bad_release terminal "$POLICY_HOLD" "${hold_args[@]}" --owner-release "<paste the owner's own words in here>"; }
t_bad_placeholder_bare() { bad_release terminal "$POLICY_HOLD" "${hold_args[@]}" --owner-release "please use the verbatim owner quote here"; }
t_bad_short() { bad_release terminal "$POLICY_HOLD" "${hold_args[@]}" --owner-release "ok release it"; }
t_bad_no_prior_hold() { bad_release none "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"; }
t_bad_switch_off() { bad_release terminal "$POLICY_GOOD" "${hold_args[@]}" --owner-release "$QUOTE"; }

check_case() { # check_case <fn> <label>
  if "$1"; then pass "#2879: $2"; else fail "#2879: $2 (rc=$HRC): $(tail -n 2 "$HOLD_ERR" 2>/dev/null)"; fi
}
check_case t_switch_off "switch off (default): exit 4 still fails open, unchanged, with no hold"
check_case t_switch_off_explicit "switch off (explicit fail-open): exit 4 unchanged"
check_case t_clean "switch on, clean canary: approval and watermark as before, audit_state approved"
check_case t_hold_then_clear "exit 4 holds (attempt 1, binding evidence carried, no watermark), then a clean rerun approves"
check_case t_terminal "attempt M is needs-owner with the exact recovery command; later runs never ask Codex or dispatch"
check_case t_release "owner release: exit 13 unaudited, verbatim quote on the canary, no review and no watermark"

for orc in 5 2; do
  reset_holds
  FAKE_ORCH_EXIT=$orc hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 11 ] && [ "$(holds_on_origin)" = 1 ] \
    && pass "#2879: orchestrator exit $orc (no audit happened) holds too" \
    || fail "#2879: orchestrator exit $orc did not hold (rc=$HRC)"
done
reset_holds
FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}" --dry-run
[ "$HRC" = 4 ] && [ "$(holds_on_origin)" = 0 ] && grep -q 'would HOLD' "$HOLD_ERR" \
  && pass "#2879: a dry run previews the hold without recording one" \
  || fail "#2879: dry run under hold (rc=$HRC)"
reset_holds
FAKE_COMMENT_EXIT=1 FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"
[ "$HRC" = 11 ] && [ "$(holds_on_origin)" = 1 ] && jq -e '.hold.hold_comment_url == null' "$HOLD_OUT" >/dev/null \
  && pass "#2879: a failed canary comment still holds; the tag is the state" \
  || fail "#2879: failed hold comment (rc=$HRC)"
reset_holds
REJECT_HOLD_PUSH=1 FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"
[ "$HRC" = 3 ] && [ "$(holds_on_origin)" = 0 ] && grep -q 'do NOT fan out' "$HOLD_ERR" \
  && pass "#2879: an unpushable hold fails closed (exit 3), never proceeds" \
  || fail "#2879: unpushable hold (rc=$HRC)"
reset_holds
git -C "$CANON" remote set-url origin "$WORK/missing-remote.git"
FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${hold_args[@]}"
git -C "$CANON" remote set-url origin "$REMOTE"
[ "$HRC" = 3 ] && ! dispatched \
  && pass "#2879: an unreadable hold count fails closed before any review" \
  || fail "#2879: unreadable hold count (rc=$HRC)"

check_case t_bad_placeholder "release: the placeholder quote is refused"
check_case t_bad_brackets "release: a bracketed placeholder is refused"
check_case t_bad_placeholder_bare "release: placeholder wording without brackets is refused"
check_case t_bad_short "release: a quote under 20 characters is refused"
check_case t_bad_no_prior_hold "release: no recorded hold for the range is refused"
check_case t_bad_switch_off "release: refused under fail-open (nothing is held)"
_bad_args() { # _bad_args <label> <args...>: terminal state, then a malformed release
  local label="$1"; shift
  if bad_release terminal "$POLICY_HOLD" "${hold_args[@]}" "$@"; then pass "#2879: release: $label"
  else fail "#2879: release: $label (rc=$HRC): $(tail -n 1 "$HOLD_ERR")"; fi
}
_bad_args "a missing quote is refused" --owner-release
_bad_args "an empty quote is refused" --owner-release ""
_bad_args "a whitespace-only quote is refused" --owner-release "                         "
_bad_args "an option in place of the quote is refused" --owner-release --dry-run
_bad_args "a multi-line quote is refused" --owner-release "$(printf 'line one of the owner quote\nline two of it')"
_bad_args "a quote carrying a comment marker is refused" --owner-release "release it now -->  please, owner"
_bad_args "a quote over 2000 characters is refused" --owner-release "$(printf 'x%.0s' $(seq 1 2001))"
_bad_args "combined with --dry-run is refused" --owner-release "$QUOTE" --dry-run
_bad_args "combined with --admin-override is refused" --owner-release "$QUOTE" --admin-override "Owner: run it past the tripwire"
GH_AS_REVIEWER_IDENTITY="" _bad_args "without a reviewer identity to record it is refused" --owner-release "$QUOTE"
FAKE_COMMENT_EXIT=1 _bad_args "a failed release record leaves the wave held (exit 3, not 13)" --owner-release "$QUOTE"
# Codex on #2887: a zero exit is not proof the record landed. Each readback
# defect leaves the wave held. These cases expect the posted body, so they
# check exit 3 and the absence of a watermark and dispatch.
bad_readback() { # bad_readback <label>; FAKE_READBACK* via env
  to_terminal || { fail "#2879: readback: $1 (setup)"; return; }
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  if [ "$HRC" = 3 ] && ! dispatched && ! remote_has_tag "$HOLD_HEAD" && grep -q 'stays held' "$HOLD_ERR"; then
    pass "#2879: release readback: $1"
  else fail "#2879: release readback: $1 (rc=$HRC): $(tail -n 1 "$HOLD_ERR")"; fi
}
FAKE_COMMENT_SILENT=1 bad_readback "a post that returns no comment URL stays held"
FAKE_READBACK=missing bad_readback "an unreadable record stays held"
FAKE_READBACK_LOGIN=someone-else bad_readback "a record by another identity stays held"
FAKE_READBACK_REPO=owner/other bad_readback "a record on another repository stays held"
FAKE_READBACK=no-quote bad_readback "a record without the verbatim quote stays held"
# Under hold, an invalid hold_max_attempts fails closed.
for bad in 'hold_max_attempts: 0' 'hold_max_attempts: 11' 'hold_max_attempts: two'; do
  cat "$POLICY_GOOD" > "$WORK/policy-badhold.yml"
  printf '  unavailable_policy: hold\n  %s\n' "$bad" >> "$WORK/policy-badhold.yml"
  reset_holds
  FAKE_ORCH_EXIT=0 hrun "$WORK/policy-badhold.yml" "${hold_args[@]}"
  [ "$HRC" = 3 ] && ! dispatched && pass "#2879: under hold, invalid '$bad' fails closed" || fail "#2879: under hold, invalid '$bad' (rc=$HRC)"
done
# Switch off is inert: neither key can fail a run (owner, on #2887).
t_off_ignores_keys() {
  local bad
  for bad in 'hold_max_attempts: 0' 'hold_max_attempts: two' 'unavailable_policy: maybe'; do
    cat "$POLICY_GOOD" > "$WORK/policy-offbad.yml"; printf '  %s\n' "$bad" >> "$WORK/policy-offbad.yml"
    reset_holds
    FAKE_ORCH_EXIT=4 hrun "$WORK/policy-offbad.yml" "${hold_args[@]}"
    [ "$HRC" = 4 ] && dispatched && [ "$(holds_on_origin)" = 0 ] && grep -q 'the wave may proceed on CI + lane' "$HOLD_ERR" || return 1
  done
  grep -q "is not hold; treating it as fail-open" "$HOLD_ERR"
}
check_case t_off_ignores_keys "switch off: invalid hold keys or an unknown policy value never fail the run"

# Phase 4b on #2887: a release answers "no audit could run", never a range
# whose audit ran and blocked, and it rechecks the pair after its writes.
t_release_after_reject() { # hold, then CHANGES_REQUESTED: never releasable
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=1 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 1 ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'CHANGES_REQUESTED' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ] && ! dispatched
}
t_release_after_stop() { # hold, then a feedback stop: refused until a later hold
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=7 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 7 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'exit 7 stopped this range' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 13 ]
}
t_release_after_requester_stop() { # the requester's own feedback refusal blocks too
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_CODEX_REQUEST_EXIT=6 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 7 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'exit 7 stopped this range' "$HOLD_ERR"
}
t_release_after_approval() { # an approved range is never "released unaudited"
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 0 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'audited and approved' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ]
}
lane_release() { # lane_release: lane check ACTIVE, release on the held C2..C3 range
  HRC=0
  LANE_POLICY="$POLICY_HOLD" WAVE_AUDIT_COMMENT_CMD="$FAKE_COMMENT" GH_AS_REVIEWER_IDENTITY=nathanpayne-claude \
  FAKE_TITLE_SHA="$HOLD_HEAD" FAKE_BRANCH_SHA="$HOLD_HEAD" \
    run_wa_lane good 82 --repo owner/consumer --base "$HOLD_BASE" --head-sha "$HOLD_HEAD" \
      --owner-release "$QUOTE" > "$HOLD_OUT" 2> "$HOLD_ERR" || HRC=$?
}
t_release_drift() {
  to_terminal || return 1
  lane_release; [ "$HRC" = 13 ] || return 1    # control: the lane harness releases
  to_terminal || return 1
  FAKE_DRIFT_AFTER_COMMENT=1 FAKE_CANARY_HEAD_AFTER=dddddddddddddddddddddddddddddddddddddddd lane_release
  [ "$HRC" = 3 ] && grep -q 'before publishing the owner release' "$HOLD_ERR" \
    && ! jq -e '.fanout_authorized' "$HOLD_OUT" >/dev/null 2>&1
}
FIN_HEAD="$(git -C "$CANON" commit-tree "$LARGE_HEAD^{tree}" -p "$LARGE_HEAD" -m 'held finalization head (#2879)')"
FIN_READY=0
FAKE_ORCH_JSON=clean run_wa "$POLICY_GOOD" reset 86 --repo owner/consumer \
  --base "$C1" --head-sha "$FIN_HEAD" --historical-end "$FIN_HEAD" >/dev/null 2>&1 || FIN_READY=$?
[ "$FIN_READY" = 9 ] && pass "#2879: a retained chunk sets up the held finalization case" \
  || fail "#2879: finalization setup returned $FIN_READY"
fin_args=(86 --repo owner/consumer --base "$C1" --head-sha "$FIN_HEAD" --finalize-historical)
t_finalize_hold() { # finalization publishes, so it holds, ends, and releases
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 11 ] || return 1
  git ls-remote --refs --tags "$REMOTE" "refs/tags/wave-audit-hold/$FIN_HEAD/$C1/1" | grep -q . || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 12 ] || return 1
  jq -e '.hold.recovery_command | contains("--finalize-historical --owner-release")' "$HOLD_OUT" >/dev/null || return 1
  FAKE_ORCH_EXIT=0 hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 12 ] && ! dispatched || return 1
  FAKE_READBACK_PR=86 hrun "$POLICY_HOLD" "${fin_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 13 ] && ! dispatched && ! git ls-remote --tags "$REMOTE" "refs/tags/wave-audit-pass/$FIN_HEAD" | grep -q .
}
check_case t_release_after_reject "release after a later CHANGES_REQUESTED on the range is refused for good"
check_case t_release_after_stop "release after a later feedback stop is refused until another hold is recorded"
check_case t_release_after_requester_stop "the requester's feedback refusal bars release too"
check_case t_release_after_approval "an approved range is never released as unaudited"
check_case t_release_drift "pair movement during the release record fails closed before exit 13"
check_case t_finalize_hold "historical finalization holds, reaches needs-owner and releases"
reset_holds
FAKE_ORCH_EXIT=4 hrun "$POLICY_GOOD" "${fin_args[@]}"
[ "$HRC" = 4 ] && [ "$(git ls-remote --refs --tags "$REMOTE" "refs/tags/wave-audit-hold/$FIN_HEAD/*" | grep -c . || true)" = 0 ] \
  && pass "#2879: switch off, finalization exit 4 is unchanged" || fail "#2879: switch-off finalization (rc=$HRC)"

# Phase 4b round 2 on #2887: the release reads the canary's live state at
# its authority boundary, every verdict blocks whatever the exit, a vacuous
# range cannot reach the watermark, and the record survives its own guards.
t_live_feedback_before() { # findings posted after the hold: refused, nothing posted
  to_terminal || return 1
  FAKE_ACCT=unaccounted hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'unaccounted' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ]
}
t_live_feedback_after() { # findings land during the POST: the record is void
  to_terminal || return 1
  FAKE_ACCT=after-post hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'is VOID' "$HOLD_ERR" && ! jq -e '.fanout_authorized' "$HOLD_OUT" >/dev/null 2>&1
}
t_live_review() { # a standing CHANGES_REQUESTED review refuses; a later approval by that reviewer clears it
  to_terminal || return 1
  FAKE_REVIEWS='[[{"id":1,"user":{"login":"nathanpayne-codex"},"state":"CHANGES_REQUESTED","submitted_at":"2026-10-29T12:00:00Z"}]]' \
    hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'CHANGES_REQUESTED review stands' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ] || return 1
  FAKE_REVIEWS='[[{"id":1,"user":{"login":"nathanpayne-codex"},"state":"CHANGES_REQUESTED","submitted_at":"2026-10-29T12:00:00Z"},{"id":2,"user":{"login":"nathanpayne-codex"},"state":"APPROVED","submitted_at":"2026-10-29T13:00:00Z"}]]' \
    hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 13 ]
}
t_verdict_exit3() { # exit 3 carrying a CHANGES_REQUESTED verdict blocks for good
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=3 FAKE_ORCH_JSON=changes hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 3 ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'CHANGES_REQUESTED review was posted' "$HOLD_ERR"
}
t_verdict_exit3_finalize() { # the same for historical finalization
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=3 FAKE_ORCH_JSON=changes hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 3 ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${fin_args[@]}"; [ "$HRC" = 12 ] || return 1
  FAKE_READBACK_PR=86 hrun "$POLICY_HOLD" "${fin_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'CHANGES_REQUESTED review was posted' "$HOLD_ERR"
}
t_infra_exit3() { # a verdict-less exit 3 after the last hold also blocks until another hold
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_ORCH_EXIT=3 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 3 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'exit 3 stopped this range' "$HOLD_ERR"
}
t_empty_scope_release() { # a vacuous range never reaches the watermark through a release
  reset_holds
  hrun "$POLICY_HOLD" 82 --repo owner/consumer --base "$C3" --head-sha "$C4" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'nothing is held to release' "$HOLD_ERR" && ! remote_has_tag "$C4" && ! dispatched
}
t_codex_quote() { # the reviewer wrapper would refuse it: refused before any write
  to_terminal || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "Release it; the @Codex review never answered on this canary"
  [ "$HRC" = 3 ] && grep -q 'must not mention @codex' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ]
}
QUOTE_DASHES="Release it now -- do not wait for another --owner-release retry"
t_lossless_marker() { # the machine record decodes to the verbatim quote
  local marker
  to_terminal || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE_DASHES"
  [ "$HRC" = 13 ] || return 1
  marker="$(sed -n 's/^<!-- mergepath-wave-audit-release:v1 \(.*\) -->$/\1/p' "$CAPTURE/comments")"
  case "$marker" in *--*|'') return 1 ;; esac
  [ "$(printf '%s' "$marker" | jq -r .quote)" = "$QUOTE_DASHES" ] \
    && jq -e --arg q "$QUOTE_DASHES" '.owner_release.quote == $q' "$HOLD_OUT" >/dev/null
}
check_case t_live_feedback_before "release: findings posted after the hold are refused before anything is posted"
check_case t_live_feedback_after "release: findings landing during the POST void the record and stay held"
check_case t_live_review "release: a standing CHANGES_REQUESTED review refuses; a later approval clears it"
check_case t_verdict_exit3 "a CHANGES_REQUESTED verdict carried by exit 3 bars release for good"
check_case t_verdict_exit3_finalize "the same for historical finalization"
check_case t_infra_exit3 "a verdict-less exit 3 after the last hold bars release until another hold"
check_case t_empty_scope_release "release on a vacuous range is refused before the watermark write"
check_case t_codex_quote "release: a quote mentioning @codex is refused before any write"
check_case t_lossless_marker "release marker is lossless JSON that decodes to the verbatim quote"

# Phase 4b round 3 on #2887: an attempt that records no hold bars release
# (write-ahead), a block recorded during the POST voids it, and a block
# whose push failed still vetoes in this checkout.
t_prestop() {
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  FAKE_CODEX_REQUEST_EXIT=3 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 3 ] && ! dispatched || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'recorded no outcome' "$HOLD_ERR" && [ ! -e "$CAPTURE/comments" ] || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 13 ]
}
t_post_race() {
  to_terminal || return 1
  FAKE_RACE_REMOTE="$REMOTE" FAKE_RACE_OBJ="$HOLD_HEAD" \
  FAKE_RACE_BLOCK_REF="wave-audit-block/$HOLD_HEAD/$HOLD_BASE/0-1" \
    hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'recorded after the release record was posted' "$HOLD_ERR" \
    && ! jq -e '.fanout_authorized' "$HOLD_OUT" >/dev/null 2>&1
}
t_local_block() {
  reset_holds
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 11 ] || return 1
  REJECT_PERMANENT_BLOCK=1 FAKE_ORCH_EXIT=3 FAKE_ORCH_JSON=changes hrun "$POLICY_HOLD" "${hold_args[@]}"
  [ "$HRC" = 3 ] && grep -q 'kept locally' "$HOLD_ERR" || return 1
  ! git ls-remote --tags "$REMOTE" "refs/tags/wave-audit-block/$HOLD_HEAD/$HOLD_BASE/1-1" | grep -q . || return 1
  FAKE_ORCH_EXIT=4 hrun "$POLICY_HOLD" "${hold_args[@]}"; [ "$HRC" = 12 ] || return 1
  hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ] && grep -q 'CHANGES_REQUESTED review was posted' "$HOLD_ERR"
}
check_case t_prestop "a stop before dispatch (requester failure) bars release until a later hold"
check_case t_post_race "a block recorded during the release POST voids the release"
check_case t_local_block "a permanent block whose push failed still vetoes release in this checkout"

# Mutation checks: each mutant reverts one production line a case pins; the
# case must FAIL against it. A sed that changes nothing is itself a failure.
WA_PROD="$WA"
WA_MUT="$WORK/trusted/scripts/wave-audit-mutant.sh"
mutant() { # mutant <label> <case-fn> <sed-expr>
  local label="$1" fn="$2" expr="$3" ok=0
  sed -e "$expr" "$WA_PROD" > "$WA_MUT"
  if cmp -s "$WA_PROD" "$WA_MUT"; then fail "#2879 mutation: '$label' did not apply"; return; fi
  WA="$WA_MUT"
  "$fn" >/dev/null 2>&1 || ok=1
  WA="$WA_PROD"
  [ "$ok" = 1 ] && pass "#2879 mutation caught: $label" || fail "#2879 mutation survived: $label"
}
mutant "default switch flipped to hold" t_switch_off 's/|| UNAVAILABLE_POLICY=fail-open$/|| UNAVAILABLE_POLICY=hold/'
mutant "held arm removed (fail open again)" t_hold_then_clear 's/^      record_hold "\$orc"$/      :/'
mutant "approval loses audit_state" t_clean 's/audit_state:"approved", audited:true/audited:true/'
mutant "attempt counter stuck at 1" t_terminal 's/^  n=\$((n + 1))$/  n=1/'
mutant "terminal state re-dispatches" t_terminal 's/if \[ "\$HOLDS" -ge "\$HOLD_MAX" \]; then/if false; then/'
mutant "binding evidence dropped" t_hold_then_clear 's/+ (\$s.barrier_escalation.wave_binding \/\/ {}) end)/end)/'
mutant "release writes a watermark" t_release 's/^    exit 13$/    advance_watermark; exit 13/'
mutant "release runs without a prior hold" t_bad_no_prior_hold 's/\[ "\$HOLDS" -ge 1 \] \\$/true \\/'
mutant "placeholder brackets accepted" t_bad_brackets "s/\*'<'\*|\*'>'\*) die 3/*'@@never@@'*) die 3/"
mutant "placeholder wording accepted" t_bad_placeholder_bare "s/\*'verbatim owner quote'\*) die 3/*'@@never@@'*) die 3/"
t_readback_wrong_author() {
  to_terminal || return 1
  FAKE_READBACK_LOGIN=someone-else hrun "$POLICY_HOLD" "${hold_args[@]}" --owner-release "$QUOTE"
  [ "$HRC" = 3 ]
}
mutant "release record not read back" t_readback_wrong_author 's/(.user.login \/\/ "") == \$by/true/'
mutant "recovery command drops the range" t_terminal 's/ --base %s --head-sha %s%s --owner-release/ --owner-release/'
mutant "non-hold outcomes not recorded" t_release_after_reject 's/^    1|3|6|7|8|10) record_block "\$orc" ;;$/    1|3|6|7|8|10) : ;;/'
mutant "verdict carried by exit 3 not recorded" t_verdict_exit3 's/^    record_block 1$/    :/'
mutant "live feedback not checked before the POST" t_live_feedback_before 's/|| die 3 "--owner-release refused for \${REPO}#\${PR}: \$blocker"/|| :/'
mutant "live feedback not rechecked after the POST" t_live_feedback_after 's/|| die 3 "--owner-release: \$blocker after/|| : "/'
mutant "standing CHANGES_REQUESTED review ignored" t_live_review 's/any(.state == "CHANGES_REQUESTED")/any(.state == "@@never@@")/'
mutant "release reaches the vacuous watermark" t_empty_scope_release 's/^  \[ "\$OWNER_RELEASE_SET" = false \] \\$/  true \\/'
mutant "@codex quote reaches the wrapper" t_codex_quote "s/grep -q '@codex'/grep -q '@@never@@'/"
mutant "marker encoding lossy" t_lossless_marker '/mergepath-wave-audit-release:v1 %s/s/u002d/u0020/'
mutant "block ordering ignored" t_release_after_stop 's/if \[ "\$n" -ge "\$holds" \]; then/if false; then/'
mutant "requester feedback stop not recorded" t_release_after_requester_stop 's/^      \[ "\$UNAVAILABLE_POLICY" != hold \] || record_block 7$/      :/'
mutant "approval not checked" t_release_after_approval 's/if \[ -n "\$pass" \]; then printf/if false; then printf/'
mutant "final pair recheck removed" t_release_drift 's/^    revalidate_canary_pair "publishing the owner release"$/    :/'
mutant "finalization fails open" t_finalize_hold 's/^      \*) record_hold "\$orc" ;;$/      *) : ;;/'
mutant "finalization recovery drops the flag" t_finalize_hold "s/printf ' --finalize-historical'/printf ''/"
mutant "no write-ahead before dispatch" t_prestop 's/^  \[ "\$UNAVAILABLE_POLICY" != hold \] || record_block pending$/  :/'
mutant "blocks not rechecked after the POST" t_post_race 's/|| die 3 "--owner-release: \$blocker, recorded after/|| : "/'
mutant "local block records ignored" t_local_block 's/^\$local_refs$//'
mutant "hold keys validated with the switch off" t_off_ignores_keys 's/^if \[ "\$UNAVAILABLE_POLICY" = hold \]; then$/if true; then/'
mutant "release accepted under fail-open" t_bad_switch_off 's/\[ "\$UNAVAILABLE_POLICY" != hold \]; then/false; then/;s/^elif \[ "\$OWNER_RELEASE_SET" = true \]; then/elif false; then/'
reset_holds

echo "Summary: $PASS passed, $FAIL failed"
if [ -s "$FAKE_POLICY_ARGS_LOG" ] && grep -q -- '--base-ref main --base-sha ' "$FAKE_POLICY_ARGS_LOG" \
  && ! grep -q -- '--pr ' "$FAKE_POLICY_ARGS_LOG"; then
  pass "governing policy resolves the observed exact base without a second PR read"
else
  fail "governing policy was not bound to the observed exact base"
fi
[ "$FAIL" -eq 0 ]

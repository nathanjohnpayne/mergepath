# shellcheck shell=bash
# tests/phase_4b_automation/12-rate-limit-codex-arm.sh: part 12 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 7957-8730 follow; concatenated bodies equal the unsplit suite (#3032) ---
# 3. Codex still working (rc 1 ⇒ not-yet) ⇒ PENDING, and the budget DOES
#    start. Deliberately not an escalation: the wait is on Codex, which is
#    self-clearing, and the next probe can find it reported and open on it.
#    Escalating here would page a human on a PR whose Codex round was about
#    to land — the #835 objection to escalating a rate limit unconditionally.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
# shellcheck disable=SC2154 # p4b-split: _ratelimited set in 11-request-budget.sh
out="$(_barrier 1 7 "$_ratelimited")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad codexnotyet-not-pending"
printf '%s' "$out" | jq -e '.coderabbit == "rate-limited"' >/dev/null 2>&1 || bad="$bad codexnotyet-class"
[ -f "$_marker" ] || bad="$bad codexnotyet-no-marker"
# And no allowance is spent in any direction while it holds: should_trigger
# declines on rate_limit, and a resume answers a pause rather than a limit.
printf '%s' "$out" | jq -e '.trigger == "skipped" and .resume == "skipped"' >/dev/null 2>&1 \
  || bad="$bad codexnotyet-spent-allowance"

# 4. When THAT wait does exhaust, the escalation names the refusal rather than
#    the clock. The manual fallback's renderer carries only this string, so
#    "did not reach the current head" would send an operator to wait longer or
#    re-nudge a provider that has already refused.
# Age case 3's marker past barrier-both.yml's 100s budget. Backdating the
# marker is how every other bound assertion in this suite exhausts a wait.
printf '%s\n' "$(( $(date +%s) - 100000 ))" >"$_marker"
out="$(_barrier 1 7 "$_ratelimited")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad exhausted-not-escalated"
printf '%s' "$out" | jq -e '.reason | test("rate limited")' >/dev/null 2>&1 || bad="$bad exhausted-reason-ratelimit"
printf '%s' "$out" | jq -e '.reason | test("Codex")' >/dev/null 2>&1 || bad="$bad exhausted-reason-codex"
rm -rf "$WORK/barrier-state/phase-4b-barrier"

# 5. Criterion 3: a CodeRabbit that is genuinely just SLOW is untouched. Every
#    other rc-7 observed still takes the bounded wait, so the fix cannot be
#    "stop waiting on CodeRabbit" — which would let Phase 4b approve ahead of
#    a review that was seconds from landing.
for _o in none in_progress paused awaiting-summary summary-without-head-review; do
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  out="$(_barrier 0 7 "{\"head_sha\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"probe\":{\"observed\":\"$_o\"}}")" && rc=0 || rc=$?
  [ "$rc" = 1 ] || bad="$bad slow-$_o-not-pending"
  printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad slow-$_o-class"
  [ -f "$_marker" ] || bad="$bad slow-$_o-no-marker"
done
rm -rf "$WORK/barrier-state/phase-4b-barrier"

if [ -z "$bad" ]; then
  pass "#1178/#2120: a bare rate limit permits adapter review when Codex is reported or waived, and holds only on Codex"
else
  fail "#1178 rate-limited routing wrong:$bad"
fi

# --- #1335: same-content CodeRabbit carry-forward on a base-only head --------
#
# The #1318 shape: CodeRabbit does not review merge commits, so on a base-only
# update head the probe stays rc 7 forever and the barrier used to wait out its
# whole budget, then hand off to a human. The CodeRabbit arm now carries its
# review of the last content head forward — but ONLY when the #705
# external-review fingerprint of that commit equals this head's. Every other
# case must stay exactly the not-yet it was.
bad=""
_H=1111111111111111111111111111111111111111
_L=2222222222222222222222222222222222222222
_marker="$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_H.pending"
_fplog="$WORK/stub-fp.log"
cat >"$WORK/stub-fp.sh" <<'EOF'
#!/bin/sh
# Fingerprint delegate stub. P4B_TEST_FP_<ref> is the fingerprint for that
# ref: unset means requires_review false (no fingerprint), FAIL means the
# delegate itself failed.
ref="" files=""
while [ $# -gt 0 ]; do
  case "$1" in --ref) ref=$2; shift 2 ;; --files-json) files=$2; shift 2 ;; *) shift ;; esac
done
printf '%s\n' "$ref" >>"$P4B_TEST_FP_LOG"
# Which changed-file list this call hashed: path + content checksum.
printf '%s %s\n' "$files" "$(cksum <"$files" 2>/dev/null || echo MISSING)" >>"$P4B_TEST_FP_LOG.files"
eval "fp=\${P4B_TEST_FP_$ref:-}"
[ "$fp" != FAIL ] || exit 2
if [ -z "$fp" ]; then
  printf '{"requires_review":false,"fingerprint":""}'
else
  printf '{"requires_review":true,"fingerprint":"%s"}' "$fp"
fi
EOF
chmod +x "$WORK/stub-fp.sh"
export P4B_EXTERNAL_REVIEW_FINGERPRINT="$WORK/stub-fp.sh" P4B_TEST_FP_LOG="$_fplog"
# <observed> <state> <permits> [reviewed]
_cfjson() {
  printf '{"head_sha":"%s","probe":{"mode":true,"observed":"%s","carryforward":{"reviewed_head":"%s","head_context_state":"%s","head_context_permits_clearance":%s}}}' \
    "$_H" "$1" "${4-$_L}" "$2" "$3"
}
_cfreset() { rm -rf "$WORK/barrier-state/phase-4b-barrier"; : >"$_fplog"; : >"$_fplog.files"; }
export "P4B_TEST_FP_$_H=external-review:v2:same" "P4B_TEST_FP_$_L=external-review:v2:same"

# 1. The #1318 head: identical PR content, CodeRabbit finished its run on the
#    head without reviewing it. OPENS, names the carry, starts no budget, and
#    fingerprints exactly the two commits involved.
for _o in summary-without-head-review none; do
  _cfreset
  out="$(_barrier 0 7 "$(_cfjson "$_o" success true)" "" "$_H")" && rc=0 || rc=$?
  [ "$rc" = 0 ] || bad="$bad carried-$_o-rc=$rc"
  printf '%s' "$out" | jq -e --arg l "$_L" '.decision == "open" and .coderabbit == "carried"
    and .coderabbit_carryforward.source_commit == $l
    and .coderabbit_carryforward.fingerprint == "external-review:v2:same"' >/dev/null 2>&1 \
    || bad="$bad carried-$_o-json"
  [ ! -f "$_marker" ] || bad="$bad carried-$_o-started-budget"
  [ "$(sort "$_fplog" | tr '\n' ' ')" = "$_H $_L " ] || bad="$bad carried-$_o-fp-refs"
  # Both fingerprints hash ONE changed-file list — the same path set — or
  # equality proves nothing about the paths only one of them saw.
  [ "$(wc -l <"$_fplog.files" | tr -d ' ')" = 2 ] && [ "$(sort -u "$_fplog.files" | wc -l | tr -d ' ')" = 1 ] \
    && ! grep -q MISSING "$_fplog.files" || bad="$bad carried-$_o-files-list"
done

# 2. FAIL CLOSED on any content change: a different fingerprint is the
#    ordinary not-yet — pending, budget started — never an open.
_cfreset
export "P4B_TEST_FP_$_L=external-review:v2:older"
out="$(_barrier 0 7 "$(_cfjson summary-without-head-review success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad changed-content-rc=$rc"
printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad changed-content-class"
[ -f "$_marker" ] || bad="$bad changed-content-no-budget"
export "P4B_TEST_FP_$_L=external-review:v2:same"

# 3. A fingerprint that cannot be computed, or proves nothing, never carries.
for _case in src-fail head-fail no-review files-fail; do
  _cfreset
  case "$_case" in
    src-fail)  export "P4B_TEST_FP_$_L=FAIL" ;;
    head-fail) export "P4B_TEST_FP_$_H=FAIL" ;;
    no-review) unset "P4B_TEST_FP_$_H" "P4B_TEST_FP_$_L" ;;
  esac
  if [ "$_case" = files-fail ]; then
    out="$(P4B_TEST_FILES_FAIL=true _barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
    [ ! -s "$_fplog" ] || bad="$bad files-fail-still-fingerprinted"
  else
    out="$(_barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
  fi
  [ "$rc" = 1 ] || bad="$bad $_case-rc=$rc"
  printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad $_case-class"
  export "P4B_TEST_FP_$_H=external-review:v2:same" "P4B_TEST_FP_$_L=external-review:v2:same"
done

# 3b. Codex P2 on #1340: the CodeRabbit configuration must be the one the
#     carried review ran under, and the changed-file set must be <head>'s own
#     and complete. Each refusal happens before any fingerprint is computed.
_cfreset
export "P4B_TEST_CFG_$_L=cfgold"
out="$(_barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad cfg-changed-rc=$rc"
printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad cfg-changed-class"
[ ! -s "$_fplog" ] || bad="$bad cfg-changed-fingerprinted"
unset "P4B_TEST_CFG_$_L"
_cfreset
export "P4B_TEST_CFG_$_H=none"
out="$(_barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad cfg-removed-rc=$rc"
unset "P4B_TEST_CFG_$_H"
# A SYMLINKED config (mode 120000) at both commits, identical link blob:
# the target could differ, so it is refused rather than compared.
_cfreset
export "P4B_TEST_CFG_MODE_$_H=120000" "P4B_TEST_CFG_MODE_$_L=120000"
out="$(_barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad cfg-symlink-rc=$rc"
printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad cfg-symlink-class"
[ ! -s "$_fplog" ] || bad="$bad cfg-symlink-fingerprinted"
unset "P4B_TEST_CFG_MODE_$_H" "P4B_TEST_CFG_MODE_$_L"
_cfreset
out="$(P4B_TEST_CFG_FAIL=true _barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad cfg-unreadable-rc=$rc"
[ ! -s "$_fplog" ] || bad="$bad cfg-unreadable-fingerprinted"
_cfreset
out="$(P4B_TEST_COMPARE_COUNT=300 _barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad compare-capped-rc=$rc"
[ ! -s "$_fplog" ] || bad="$bad compare-capped-fingerprinted"
# Control: 299 files and an unchanged config (both absent) still carry.
_cfreset
export "P4B_TEST_CFG_$_H=none" "P4B_TEST_CFG_$_L=none"
out="$(P4B_TEST_COMPARE_COUNT=299 _barrier 0 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad compare-299-noconfig-rc=$rc"
unset "P4B_TEST_CFG_$_H" "P4B_TEST_CFG_$_L"

# 4. The head's own run must be FINISHED, and not the `Review rate limited`
#    kind of success: a run still underway could yet publish a finding, and
#    an unsampled status (trust opt-out) proves nothing. None of these even
#    spends the fingerprint reads.
for _st in 'pending true' 'success false' 'null false' 'failure true'; do
  _cfreset
  _state="${_st% *}" _permits="${_st#* }"
  out="$(_barrier 0 7 "$(_cfjson none "$_state" "$_permits")" "" "$_H")" && rc=0 || rc=$?
  [ "$rc" = 1 ] || bad="$bad status-$_state-$_permits-rc=$rc"
  printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad status-$_state-$_permits-class"
  [ ! -s "$_fplog" ] || bad="$bad status-$_state-$_permits-fingerprinted"
done
# The trust opt-out's real shape: JSON null state and permits, not strings.
_cfreset
out="$(_barrier 0 7 "{\"head_sha\":\"$_H\",\"probe\":{\"mode\":true,\"observed\":\"none\",\"carryforward\":{\"reviewed_head\":\"$_L\",\"head_context_state\":null,\"head_context_permits_clearance\":null}}}" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad status-jsonnull-rc=$rc"
[ ! -s "$_fplog" ] || bad="$bad status-jsonnull-fingerprinted"

# 5. Only an IDLE CodeRabbit carries. A pause, a run in progress or a
#    head-pinned object awaiting its summary is a CodeRabbit that is not done,
#    whatever it reviewed before; a refusal keeps its own #1178 routing.
for _o in paused in_progress awaiting-summary; do
  _cfreset
  out="$(_barrier 0 7 "$(_cfjson "$_o" success true)" "" "$_H")" && rc=0 || rc=$?
  [ "$rc" = 1 ] || bad="$bad observed-$_o-rc=$rc"
  printf '%s' "$out" | jq -e '.coderabbit == "not-yet"' >/dev/null 2>&1 || bad="$bad observed-$_o-class"
done
_cfreset
out="$(_barrier 0 7 "$(_cfjson rate_limit success true)" "" "$_H")" && rc=0 || rc=$?
printf '%s' "$out" | jq -e '.coderabbit == "rate-limited"' >/dev/null 2>&1 || bad="$bad observed-rate_limit-class"

# 6. A summary-only blocking finding (probe rc 2) escalates as before, even
#    when the JSON also carries evidence: carry-forward refines only a not-yet.
_cfreset
out="$(_barrier 0 2 "$(_cfjson terminal success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad rc2-not-escalated"
printf '%s' "$out" | jq -e '.reason | test("summary")' >/dev/null 2>&1 || bad="$bad rc2-reason"

# 7. Evidence that names the head under review is not carry evidence, and a
#    malformed or absent reviewed commit is no evidence at all.
for _rv in "$_H" "not-a-sha" ""; do
  _cfreset
  out="$(_barrier 0 7 "$(_cfjson none success true "$_rv")" "" "$_H")" && rc=0 || rc=$?
  [ "$rc" = 1 ] || bad="$bad reviewed-'$_rv'-rc=$rc"
  [ ! -s "$_fplog" ] || bad="$bad reviewed-'$_rv'-fingerprinted"
done

# 8. Codex still working: CodeRabbit is carried, the hold is on CODEX alone,
#    and no CodeRabbit request is spent or queued behind it.
_cfreset
out="$(_barrier 1 7 "$(_cfjson none success true)" "" "$_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad codexnotyet-rc=$rc"
printf '%s' "$out" | jq -e '.coderabbit == "carried" and .codex == "not-yet" and .trigger == "skipped"' >/dev/null 2>&1 \
  || bad="$bad codexnotyet-json"
_cfreset

unset -f _cfjson _cfreset
unset P4B_EXTERNAL_REVIEW_FINGERPRINT P4B_TEST_FP_LOG "P4B_TEST_FP_$_H" "P4B_TEST_FP_$_L"
if [ -z "$bad" ]; then
  pass "#1335: a base-only head carries CodeRabbit's review of identical PR content, and every content change, unreadable fingerprint, unfinished run or busy CodeRabbit stays not-yet"
else
  fail "#1335 CodeRabbit carry-forward routing wrong:$bad"
fi

# #1335, end to end: an approval that posts over a CARRIED CodeRabbit says so
# in its own Review Metadata — source commit and fingerprint — for the same
# reason the #1178 partial quorum does: a reader who assumes CodeRabbit read
# this exact head would draw a stronger conclusion than the review supports.
_L=2222222222222222222222222222222222222222
cat >"$WORK/stub-cr-carried.sh" <<EOF
#!/bin/sh
printf '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"mode":true,"observed":"none","carryforward":{"reviewed_head":"$_L","head_context_state":"success","head_context_permits_clearance":true}}}'
exit 7
EOF
mkdir -p "$WORK/cf-bin"
cat >"$WORK/cf-bin/gh" <<EOF
#!/usr/bin/env bash
# The orchestrator fake serves none of the carry-forward's reads: the PR base
# sha, the head-bound compare, and the commit/tree reads for the CodeRabbit
# config identity. Everything else goes to the orchestrator fake.
if [ "\${1:-}" = api ]; then
  case "\${2:-} \${4:-}" in
    "repos/o/r/pulls/1335 .base.sha") printf '3333333333333333333333333333333333333333'; exit 0 ;;
  esac
  case "\${2:-}" in
    repos/o/r/compare/*) printf '[{"filename":"scripts/x.sh"}]'; exit 0 ;;
    repos/o/r/commits/*) printf '4444444444444444444444444444444444444444'; exit 0 ;;
    repos/o/r/git/trees/*) printf '[{"path":".coderabbit.yml","mode":"100644","type":"blob","sha":"cfgsame"}]'; exit 0 ;;
  esac
fi
exec "$BIN/gh" "\$@"
EOF
chmod +x "$WORK/stub-cr-carried.sh" "$WORK/cf-bin/gh"
WRAPPER_LOG="$WORK/wrapper-carried.log"
WRAPPER_BODY="$WORK/wrapper-carried-body.md"
WRAPPER_PAYLOAD="$WORK/wrapper-carried-payload.json"
: >"$WORK/stub-fp-e2e.log"
set +e
out="$(env PATH="$WORK/cf-bin:$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_CODERABBIT_WAIT="$WORK/stub-cr-carried.sh" P4B_EXTERNAL_REVIEW_FINGERPRINT="$WORK/stub-fp.sh" \
  P4B_TEST_FP_LOG="$WORK/stub-fp-e2e.log" P4B_TEST_FP_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa=external-review:v2:same "P4B_TEST_FP_$_L=external-review:v2:same" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_WRAPPER_BODY="$WRAPPER_BODY" P4B_WRAPPER_PAYLOAD="$WRAPPER_PAYLOAD" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 1335 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>"$WORK/carried-e2e.err")"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && jq -e '.commit_id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .event == "APPROVE"' "$WRAPPER_PAYLOAD" >/dev/null 2>&1 \
   && grep -qF -- "its review of \`$_L\` carries forward because the external-review fingerprint is unchanged (\`external-review:v2:same\`) (#1335)" "$WRAPPER_BODY" \
   && grep -qF -- "CodeRabbit did not re-review aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "$WORK/carried-e2e.err" \
   && ! grep -q -- "rate limited" "$WRAPPER_BODY"; then
  pass "#1335: an approval over a carried CodeRabbit records the source commit and fingerprint in its Review Metadata"
else fail "#1335 carried-approval metadata (rc=$rc, out=$out, body=$(test -e "$WRAPPER_BODY" && cat "$WRAPPER_BODY" || true), err=$(tail -20 "$WORK/carried-e2e.err" 2>/dev/null || true))"; fi

# 4. The mention follows coderabbit.bot_login. coderabbit-wait.sh probes the
#    configured bot, so a hardcoded @coderabbitai would address an account that
#    never answers in a consumer that renamed it — the probe keeps seeing
#    `none` and the barrier burns its whole budget on every PR.
cat >"$WORK/policy-botlogin.yml" <<'EOF'
coderabbit:
  enabled: true
  bot_login: my-rabbit[bot]
codex:
  enabled: true
EOF
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >> "%s/trigger-argv.log"\nexit 0\n' "$WORK" \
  >"$WORK/barrier-bin/fake-reviewer2"
chmod +x "$WORK/barrier-bin/fake-reviewer2"
: >"$WORK/trigger-argv.log"
(
  export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-botlogin.yml"
  export P4B_ACCT_STATE_DIR="$WORK/barrier-state"
  export P4B_GH_AS_REVIEWER="$WORK/barrier-bin/fake-reviewer2"
  p4b_barrier_post_trigger o/r 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rev-bot
) >/dev/null 2>&1 || true
if grep -q '^@my-rabbit review' "$WORK/trigger-argv.log" \
   && ! grep -q '@coderabbitai' "$WORK/trigger-argv.log"; then
  pass "#842: the trigger mentions the configured coderabbit.bot_login, with the REST-only [bot] suffix stripped"
else
  fail "#842: trigger ignored bot_login: $(tr '\n' ' ' < "$WORK/trigger-argv.log")"
fi

# The bound is what turns an indefinite wait into a human handoff.
mkdir -p "$WORK/barrier-state/phase-4b-barrier"
printf '%s\n' "$(( $(date +%s) - 500 ))" \
  >"$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.pending"
out="$(_barrier 1 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
if [ "$rc" = 2 ] && printf '%s' "$out" | jq -e '.reason | test("within 100s")' >/dev/null; then
  pass "#814: an exhausted bound escalates to a human instead of holding forever"
else
  fail "#814: exhausted bound did not escalate (rc=$rc out=$out)"
fi

# Orchestrator wiring. A not-yet barrier must HOLD on its OWN exit code, and a
# hold is not a fallback: no chat-side handoff is rendered, and the payload
# tells the caller to retry rather than to page a human. Exit 6 rather than 4
# because AGENTS.md, REVIEW_POLICY.md and wave-audit.sh all read 4 as a
# reviewer that will not answer — and wave-audit proceeds fail-open on it.
# Codex reports not-yet here; the CodeRabbit stub installed at the top of this
# file still reports on aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.
printf '#!/bin/sh\nexit 1\n' >"$WORK/stub-cx-notyet.sh"
printf '#!/bin/sh\necho "REGRESSION: reviewer wrapper invoked from the hold path" >&2\nexit 9\n' \
  >"$WORK/stub-rev-guard.sh"
chmod +x "$WORK/stub-cx-notyet.sh" "$WORK/stub-rev-guard.sh"
HANDOFF_LOG="$WORK/handoff-barrier.log"
: >"$HANDOFF_LOG"
# NOT --dry-run: the barrier is deliberately skipped on dry runs (it guards the
# POST, and a dry run posts nothing), so a dry run cannot exercise the hold at
# all. The hold happens before the adapter and before anything is posted, so a
# real run is safe here; the reviewer wrapper is stubbed to fail loudly if the
# hold path ever reaches a write.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 814 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 6 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier_pending')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "false" ] \
   && [ "$(printf '%s' "$out" | jq -r '.retry_after > 0')" = "true" ] \
   && [ ! -s "$HANDOFF_LOG" ]; then
  pass "#814: a not-yet barrier holds on exit 6 with retry_after and renders no handoff — a wait is not a fallback"
else
  fail "#814: barrier hold path wrong (rc=$rc handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out"
fi

# #2879: an escalated barrier falls back with exit 4 and carries its evidence
# (reason, Codex arm and evidence, wave binding) in the summary, so the wave
# audit can say why it holds. Evidence only: no review is posted.
printf '#!/bin/sh\nexit 3\n' >"$WORK/stub-cx-error.sh"
chmod +x "$WORK/stub-cx-error.sh"
: >"$HANDOFF_LOG"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-error.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 814 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && printf '%s' "$out" | jq -e '.fell_back_to_manual == true and .review_posted == false
     and (.barrier_escalation | type == "object")
     and (.barrier_escalation.reason | contains("codex signal check exited 3"))
     and .barrier_escalation.codex == "escalate"
     and (.barrier_escalation | has("codex_evidence") and has("wave_binding"))' >/dev/null; then
  pass "#2879: an escalated barrier's exit 4 summary carries barrier_escalation evidence"
else
  fail "#2879: exit 4 summary lacks barrier_escalation (rc=$rc): $out"
fi

# #1305 orchestrator contract: cap exhaustion has its own terminal exit and
# cannot dispatch the adapter or render the authority-bearing Phase 4b handoff.
cat >"$WORK/policy-cap-stop.yml" <<'EOF'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
phase_4b_automation:
  enabled: true
  mode: local
coderabbit:
  enabled: false
codex:
  enabled: true
  max_review_rounds: 0
EOF
: >"$HANDOFF_LOG"
set +e
# shellcheck disable=SC2154 # p4b-split: _p4a_head set in 09-barrier-machinery.sh
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_TEST_LIVE_HEAD="$_p4a_head" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] \
   && [ "$(printf '%s' "$out" | jq -r '.human_tiebreaker_required')" = true ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = false ] \
   && [ ! -s "$HANDOFF_LOG" ]; then
  pass "#1305: cap exhaustion exits 8 for a human tiebreaker without adapter dispatch or Phase 4b handoff"
else
  fail "#1305: orchestrator cap stop wrong (rc=$rc handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out"
fi
# #2633: the admin override never absorbs a barrier human stop. The barrier
# skips its CodeRabbit arm and carries budget evidence once this stop holds.
: >"$HANDOFF_LOG"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_TEST_LIVE_HEAD="$_p4a_head" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" \
    --admin-override 'Owner: run it' 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] && [ "$(printf '%s' "$out" | jq -r '.human_tiebreaker_required')" = true ] \
   && [ ! -s "$HANDOFF_LOG" ]; then
  pass "#2633: admin override leaves a barrier cap human stop in force"
else
  fail "#2633: admin override absorbed a barrier human stop (rc=$rc): $out"
fi

cat >"$WORK/policy-cap-final-wait.yml" <<'EOF'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
phase_4b_automation:
  enabled: true
  mode: local
coderabbit:
  enabled: false
  max_wait_seconds: 0
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
: >"$HANDOFF_LOG"
set +e
# shellcheck disable=SC2154 # p4b-split: _cap_final set in 11-request-budget.sh
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-final-wait.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-cap-final-wait-exhausted ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = false ] \
   && [ ! -s "$HANDOFF_LOG" ]; then
  pass "#1305: final-request wait exhaustion also exits 8 without adapter dispatch or Phase 4b handoff"
else
  fail "#1305: final-request exhaustion stop wrong (rc=$rc handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out"
fi

# Missing/non-executable adapters cannot skip cap authority checks, but the
# fallback check must not probe or spend CodeRabbit allowance. Below the cap
# the existing manual infrastructure fallback remains available.
cat >"$WORK/cap-fallback-cr.sh" <<'EOF'
#!/usr/bin/env bash
echo invoked >>"$P4B_TEST_CR_PROBE_LOG"
exit 3
EOF
chmod +x "$WORK/cap-fallback-cr.sh"
mkdir -p "$WORK/cap-no-adapter" "$WORK/cap-nonexec-adapter"
printf '#!/usr/bin/env bash\nexit 99\n' >"$WORK/cap-nonexec-adapter/review-via-codex.sh"
chmod 644 "$WORK/cap-nonexec-adapter/review-via-codex.sh"
for _case in exhausted pending expired available; do
  _cfg="$WORK/cap-fallback-$_case.yml"
  _comments='[]'
  _adapter_dir="$WORK/cap-no-adapter"
  case "$_case" in
    exhausted) cp "$WORK/policy-cap-stop.yml" "$_cfg"; _expected=8 ;;
    pending)
      sed 's/max_wait_seconds: 0/max_wait_seconds: 100/' "$WORK/policy-cap-final-wait.yml" >"$_cfg"
      _comments="$_cap_final"; _expected=6
      _adapter_dir="$WORK/cap-nonexec-adapter"
      ;;
    expired) cp "$WORK/policy-cap-final-wait.yml" "$_cfg"; _comments="$_cap_final"; _expected=8 ;;
    available) sed 's/max_review_rounds: 0/max_review_rounds: 3/' "$WORK/policy-cap-stop.yml" >"$_cfg"; _expected=4 ;;
  esac
  sed 's/enabled: false/enabled: true/' "$_cfg" >"$_cfg.cr"
  : >"$HANDOFF_LOG"
  : >"$WORK/cap-fallback-cr.log"
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  set +e
  out="$(MERGEPATH_REVIEW_POLICY_PATH="$_cfg.cr" P4B_ADAPTER_DIR="$_adapter_dir" \
    P4B_TEST_COMMENTS_JSON="$_comments" P4B_TEST_LIVE_HEAD="$_p4a_head" \
    P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
    P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
    P4B_CODERABBIT_WAIT="$WORK/cap-fallback-cr.sh" P4B_TEST_CR_PROBE_LOG="$WORK/cap-fallback-cr.log" \
    P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
    P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
    PATH="$WORK/barrier-bin:$PATH" \
    bash "$ORCH" 7 --repo owner/repo --author claude --reviewer nathanpayne-codex --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/cap-fallback-stderr.log")"; rc=$?
  set -e
  if [ "$rc" = "$_expected" ] && [ ! -s "$WORK/cap-fallback-cr.log" ] \
     && { { [ "$_case" = available ] && [ -s "$HANDOFF_LOG" ]; } \
          || { [ "$_case" != available ] && [ ! -s "$HANDOFF_LOG" ]; }; }; then
    pass "#1305: unavailable adapter preserves $_case cap routing without CodeRabbit calls"
  else
    fail "#1305: unavailable adapter $_case (rc=$rc expected=$_expected): $out $(cat "$WORK/cap-fallback-stderr.log")"
  fi
done

# #1560 slice 3 at the orchestrator. With no adapter, a spent ceiling with no
# human stop renders the manual handoff (exit 4) instead of exit 8. With an
# adapter, a human stop that appears while the adapter runs is caught by the
# post-adapter recheck (acceptance condition 2): exit 8, nothing posted.
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=clear MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" P4B_ADAPTER_DIR="$WORK/cap-no-adapter" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --reviewer nathanpayne-codex --head "$_p4a_head" --diff-file "$DIFF" 2>/dev/null </dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && [ -s "$HANDOFF_LOG" ] && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = true ]; then
  pass "#1560 S3-4: with no adapter, a spent ceiling with no human stop renders the manual handoff, not exit 8"
else
  fail "#1560 S3-4: no-adapter clear ceiling (rc=$rc handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out"
fi

# The no-adapter fallback rechecks the waived ceiling before rendering the
# handoff (#1579): a stop that appears after the cap-only barrier exits 8.
_ceiling_count="$WORK/ceiling-flip-fallback.count"
rm -f "$_ceiling_count"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=flip P4B_TEST_LEDGER_COUNT="$_ceiling_count" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" P4B_ADAPTER_DIR="$WORK/cap-no-adapter" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --reviewer nathanpayne-codex --head "$_p4a_head" --diff-file "$DIFF" 2>/dev/null </dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] && [ ! -s "$HANDOFF_LOG" ] && [ "$(cat "$_ceiling_count")" -ge 2 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-ceiling-human-stop ]; then
  pass "#1560 S3-4: with no adapter, a stop that appears before the handoff is rendered exits 8 instead"
else
  fail "#1560 S3-4: no-adapter fallback ceiling recheck (rc=$rc ledger-calls=$(cat "$_ceiling_count" 2>/dev/null) handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out"
fi

# A new exact author request posted while the adapter runs changes the request
# generation; the post-adapter recheck refuses the stale ceiling authority with
# exit 10 so the next run enters the bounded final-request wait (#1579). The
# fake adapter moves the comments counter past the switch point, so every read
# after it sees the new request.
_gen_race="$WORK/ceiling-generation-race.count"
cat >"$BIN/fake-codex-ceiling-new-request" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf '1000\n' >"$_gen_race"
printf '%s' '{"verdict":"APPROVED","summary":"ceiling review","findings":[]}'
EOF
chmod +x "$BIN/fake-codex-ceiling-new-request"
_gen_after=$(jq -nc --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '[{id:9301,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:$now}]')
rm -f "$_gen_race"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=clear MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-new-request" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_COMMENTS_RACE_FILE="$_gen_race" P4B_TEST_COMMENTS_CHANGE_AFTER=1000 P4B_TEST_COMMENTS_FAIL_AFTER=1000000 P4B_TEST_COMMENTS_JSON_AFTER="$_gen_after" \
  P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-gen.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-ceiling-authority-changed ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.state')" = final-request-pending ] \
   && [ ! -s "$HANDOFF_LOG" ]; then
  pass "#1560 S3-4: a new final request posted during the adapter run voids the ceiling authority (exit 10, nothing posted)"
else
  fail "#1560 S3-4: request generation change during the adapter run (rc=$rc reads=$(cat "$_gen_race" 2>/dev/null)): $out $(tail -3 "$WORK/ceiling-gen.err")"
fi

# A request that lands DURING the recheck's human-stop read is caught by the
# budget read that follows it (#1579): the recheck reads stops first, budget last.
# The approving fake adapter is defined BEFORE the sweep (CodeRabbit on #1579):
# with it missing, every placement would exercise the adapter-failure path
# instead of a review that would otherwise post.
_ceiling_adapter="$WORK/ceiling-adapter.log"
cat >"$BIN/fake-codex-ceiling-approve" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'adapter-ran\n' >"$_ceiling_adapter"
printf '%s' '{"verdict":"APPROVED","summary":"ceiling review","findings":[]}'
EOF
chmod +x "$BIN/fake-codex-ceiling-approve"

# #1583: a request landing during the PRE-DISPATCH recheck's stop read (the
# 2nd ledger read, after the barrier's) holds with exit 6 and spends no
# adapter run; the next run enters that request's bounded wait.
_bump_count="$WORK/ceiling-bump.count"
rm -f "$_gen_race" "$_bump_count" "$_ceiling_adapter"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=bump P4B_TEST_LEDGER_BUMP_AT=2 P4B_TEST_LEDGER_COUNT="$_bump_count" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_COMMENTS_RACE_FILE="$_gen_race" P4B_TEST_COMMENTS_CHANGE_AFTER=1000 P4B_TEST_COMMENTS_FAIL_AFTER=1000000 P4B_TEST_COMMENTS_JSON_AFTER="$_gen_after" \
  P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-bump.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 6 ] && [ ! -s "$_ceiling_adapter" ] && [ ! -s "$HANDOFF_LOG" ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier_pending')" = true ]; then
  pass "#1583: a request that lands before adapter dispatch holds (exit 6) and spends no adapter run"
else
  fail "#1583: pre-dispatch generation change (rc=$rc adapter=$(cat "$_ceiling_adapter" 2>/dev/null) ledger-calls=$(cat "$_bump_count" 2>/dev/null)): $(printf '%s' "$out" | jq -c . 2>/dev/null) $(tail -8 "$WORK/ceiling-bump.err" | tr '\n' ' ')"
fi

# ...but only a genuinely pending replacement holds (#1584 Codex P2). A
# generation change whose fresh state is NOT final-request-pending (here an
# old request outside the freshness window: exhausted, nothing to wait on)
# takes the authority-error path, exit 10, still before any adapter run.
_gen_after_old=$(jq -nc '[{id:9302,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:"2026-07-01T00:00:00Z"}]')
rm -f "$_gen_race" "$_bump_count" "$_ceiling_adapter"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=bump P4B_TEST_LEDGER_BUMP_AT=2 P4B_TEST_LEDGER_COUNT="$_bump_count" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_COMMENTS_RACE_FILE="$_gen_race" P4B_TEST_COMMENTS_CHANGE_AFTER=1000 P4B_TEST_COMMENTS_FAIL_AFTER=1000000 P4B_TEST_COMMENTS_JSON_AFTER="$_gen_after_old" \
  P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-bump.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ ! -s "$_ceiling_adapter" ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.state')" = exhausted ]; then
  pass "#1583: a generation change with nothing pending (exhausted) exits 10 before dispatch, not a hold"
else
  fail "#1583: non-pending generation change before dispatch (rc=$rc adapter=$(cat "$_ceiling_adapter" 2>/dev/null)): $(printf '%s' "$out" | jq -c . 2>/dev/null) $(tail -4 "$WORK/ceiling-bump.err" | tr '\n' ' ')"
fi

# The request lands during the Nth ledger read, i.e. the stop read of each
# recheck in turn. Every recheck reads stops first and the budget last, so
# every placement must exit 10; under a budget-first order the bump during the
# final recheck slips past it. The sweep ends when N passes the run's last
# ledger read (the bump never fires).
_bump_count="$WORK/ceiling-bump.count"
_bump_bad=""; _bump_fired=0
for _bump_at in 3 4 5 6 7 8 9; do
  rm -f "$_gen_race" "$_bump_count"
  : >"$HANDOFF_LOG"
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  set +e
  out="$(P4B_TEST_LEDGER_MODE=bump P4B_TEST_LEDGER_BUMP_AT="$_bump_at" P4B_TEST_LEDGER_COUNT="$_bump_count" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
    P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_COMMENTS_RACE_FILE="$_gen_race" P4B_TEST_COMMENTS_CHANGE_AFTER=1000 P4B_TEST_COMMENTS_FAIL_AFTER=1000000 P4B_TEST_COMMENTS_JSON_AFTER="$_gen_after" \
    P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
    P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
    P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
    bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-bump.err" </dev/null)"; rc=$?
  set -e
  [ "$(cat "$_bump_count" 2>/dev/null || printf 0)" -ge "$_bump_at" ] || break
  _bump_fired=$((_bump_fired + 1))
  # The adapter ran: this placement is a real approve path, not a failure.
  [ -s "$_ceiling_adapter" ] && rm -f "$_ceiling_adapter" || _bump_bad="$_bump_bad at-read-$_bump_at(adapter-did-not-run)"
  [ "$rc" = 10 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
    && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-ceiling-authority-changed ] \
    && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.state')" = final-request-pending ] \
    || _bump_bad="$_bump_bad at-read-$_bump_at(rc=$rc,budget=$(printf '%s' "$out" | jq -r '.barrier.request_budget.state // "?"' 2>/dev/null))"
done
# Three rechecks follow the adapter (post-adapter, and the early and final
# pre-post fences); each must have been swept.
if [ -z "$_bump_bad" ] && [ "$_bump_fired" -ge 3 ]; then
  pass "#1560 S3-4: a request that lands during any recheck's stop read is caught by the budget read after it (exit 10; $_bump_fired placements)"
else
  fail "#1560 S3-4: request during a recheck's stop read slipped through or the sweep was partial (fired=$_bump_fired):${_bump_bad:- none}"
fi

# P1a (#1579 Phase 4b): the PR is retargeted while the adapter runs. Both
# fresh reads agree with each other (new base), so only the comparison with
# the barrier's saved snapshot catches it: exit 10, nothing posted.
_base_race="$WORK/ceiling-base-race.count"
cat >"$BIN/fake-codex-ceiling-retarget" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf '1000\n' >"$_base_race"
printf '%s' '{"verdict":"APPROVED","summary":"ceiling review","findings":[]}'
EOF
chmod +x "$BIN/fake-codex-ceiling-retarget"
rm -f "$_base_race"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=clear MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-retarget" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_BASE_RACE_FILE="$_base_race" P4B_TEST_BASE_RACE_AFTER=1000 \
  P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-retarget.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-ceiling-authority-changed ]; then
  pass "#1560 S3-4: a PR retargeted during the adapter run voids the ceiling authority against the barrier snapshot (exit 10)"
else
  fail "#1560 S3-4: retarget during the adapter run (rc=$rc base-reads=$(cat "$_base_race" 2>/dev/null)): $out $(tail -3 "$WORK/ceiling-retarget.err")"
fi

# P1c (#1579 Phase 4b): a waived spent ceiling that ESCALATES (here because
# allow_phase_4b_substitute=false) still rechecks the ceiling before the
# manual handoff: a stop that appears meanwhile exits 8, not 4.
sed 's/^  max_review_rounds: 0$/  max_review_rounds: 0\
  allow_phase_4b_substitute: false/' "$WORK/policy-cap-stop.yml" >"$WORK/policy-cap-stop-nosub.yml"
grep -q '^  allow_phase_4b_substitute: false$' "$WORK/policy-cap-stop-nosub.yml" \
  || fail "#1560 S3-4: nosub orchestrator fixture is malformed"
_esc_count="$WORK/ceiling-escalate.count"
rm -f "$_esc_count"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=flip P4B_TEST_LEDGER_COUNT="$_esc_count" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop-nosub.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-escalate.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] && [ ! -s "$HANDOFF_LOG" ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-ceiling-human-stop ]; then
  pass "#1560 S3-4: an escalated spent-ceiling waiver rechecks before the manual handoff; a new stop exits 8, not 4"
else
  fail "#1560 S3-4: escalated waiver handoff recheck (rc=$rc ledger-calls=$(cat "$_esc_count" 2>/dev/null) handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out $(tail -3 "$WORK/ceiling-escalate.err")"
fi

_ceiling_count="$WORK/ceiling-flip.count"
_ceiling_adapter="$WORK/ceiling-adapter.log"
rm -f "$_ceiling_count" "$_ceiling_adapter"
: >"$HANDOFF_LOG"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
set +e
out="$(P4B_TEST_LEDGER_MODE=flip P4B_TEST_LEDGER_FLIP_AT=3 P4B_TEST_LEDGER_COUNT="$_ceiling_count" \
  MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
  P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
  bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/ceiling-flip.err" </dev/null)"; rc=$?
set -e
if [ "$rc" = 8 ] && [ -s "$_ceiling_adapter" ] && [ ! -s "$HANDOFF_LOG" ] \
   && [ "$(cat "$_ceiling_count")" = 3 ] \
   && printf '%s' "$out" | jq -e '.human_tiebreaker_required == true and .review_posted == false
        and .barrier.codex_evidence == "request-ceiling-human-stop" and .barrier.human_stops.stops == ["untested-rebuttal"]' >/dev/null 2>&1; then
  pass "#1560 S3-4: a human stop that appears during the adapter run is caught after the adapter and exits 8 with nothing posted"
else
  fail "#1560 S3-4: post-adapter ceiling recheck (rc=$rc adapter=$(cat "$_ceiling_adapter" 2>/dev/null) ledger-calls=$(cat "$_ceiling_count" 2>/dev/null) handoff='$(cat "$HANDOFF_LOG" 2>/dev/null)'): $out $(tail -3 "$WORK/ceiling-flip.err")"
fi


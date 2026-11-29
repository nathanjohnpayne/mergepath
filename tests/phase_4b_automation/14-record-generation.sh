# shellcheck shell=bash
# tests/phase_4b_automation/14-record-generation.sh: part 14 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 9518-10242 follow; concatenated bodies equal the unsplit suite (#3032) ---
# #1598 available-budget route: the original snapshot cannot bypass the new
# final generation-only read after accounting call 3. Refuse and clean up.
_rg_count="$WORK/record-gen-comments.count"
_rg_acct_count="$WORK/record-gen-acct.count"
_rg_body="$WORK/record-gen-body.txt"
_rg_issue="$WORK/record-gen-issue.log"
_rg_acct="$WORK/record-gen-acct"
cat >"$WORK/acct-record-gen.sh" <<'EOF'
#!/usr/bin/env bash
n=0
[ ! -f "$P4B_TEST_ACCT_COUNT" ] || n=$(cat "$P4B_TEST_ACCT_COUNT")
n=$((n + 1)); printf '%s\n' "$n" >"$P4B_TEST_ACCT_COUNT"
[ "$n" -ne 3 ] || printf '99\n' >"$P4B_FAKE_COMMENTS_COUNT"
printf '{"feedback_policy":{},"findings":[],"missing":[]}\n'
EOF
chmod +x "$WORK/acct-record-gen.sh"
cat >"$WORK/record-gen-adapter.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf '%s' '{"verdict":"APPROVED","summary":"final accounting race","findings":[]}'
EOF
chmod +x "$WORK/record-gen-adapter.sh"
rm -rf "$_rg_acct"; rm -f "$_rg_count" "$_rg_acct_count" "$_rg_body" "$_rg_issue" "$_rg_issue.headreads"
: >"$_rg_issue"
set +e
# shellcheck disable=SC2154 # p4b-split: _budget_after, _budget_before, _race_head set in 13-feedback-accounting.sh
out="$(PATH="$WORK/budget-bin:$BIN:$PATH" \
  MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$WORK/acct-record-gen.sh" P4B_TEST_ACCT_COUNT="$_rg_acct_count" \
  CODEX_BIN="$WORK/record-gen-adapter.sh" P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_WRAPPER_LOG="$WORK/record-gen-wrapper.log" \
  P4B_WRAPPER_BODY="$_rg_body" P4B_TEST_POSTED_REVIEW="$WORK/record-gen-posted.json" \
  P4B_FAKE_CREATED_REVIEW_HEAD="$_race_head" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$WORK/record-gen-handoff.log" \
  P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_budget_before" P4B_FAKE_COMMENTS_AFTER="$_budget_after" \
  P4B_FAKE_COMMENTS_COUNT="$_rg_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=99 \
  P4B_ISSUE_LOG="$_rg_issue" P4B_ACCT_STATE_DIR="$_rg_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
    2>"$WORK/record-gen.err")"; rc=$?
set -e
_rg_live=$(jq -c '[.[] | select(.user.login == "nathanjohnpayne") | .id] | sort' "$_budget_after" 2>/dev/null || true)
if [ "$(cat "$_rg_acct_count" 2>/dev/null)" = 3 ] \
   && [ "$rc" = 10 ] && [ ! -e "$_rg_body" ] \
   && [ "$_rg_live" = '[7101]' ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-changed ] \
   && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && [ ! -s "$_rg_issue" ] \
   && [ "$(jq -sr 'last.loop.posted' "$_rg_acct/phase-4b-loops/o-r-pr131.jsonl")" = not-posted ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_rg_acct/phase-4b-loops/o-r-pr131.jsonl")" = true ] \
   && [ ! -e "$_rg_acct/phase-4b-pending/o-r-pr131.json" ] \
   && [ ! -e "$WORK/record-gen-wrapper.log" ]; then
  pass "#1598: available-budget final-accounting request refuses with cleanup and no POST"
else
  fail "#1598: available-budget final-accounting refusal (rc=$rc acct=$(cat "$_rg_acct_count" 2>/dev/null)): $out"
fi

# Unsafe evidence takes the manual-fallback route rather than a hold. Make the
# fallback's own accounting gate fail on its second invocation to prove the
# final fence corrected local state BEFORE that fallible read: even exit 7
# leaves no phantom posted loop or staged ledger record, and the filed issue is
# still closed before control reaches the failing gate.
_race_malformed_after="$WORK/race-comments-malformed-after.json"
_race_gate="$WORK/race-accounting-gate.sh"
_race_gate_count="$WORK/race-accounting-gate.count"
_race_handoff="$WORK/race-handoff.log"
# shellcheck disable=SC2154 # p4b-split: _race_before set in 13-feedback-accounting.sh
jq -c --arg who nathanjohnpayne \
  '. + [{id:"bad",user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]' \
  "$_race_before" >"$_race_malformed_after"
cat >"$_race_gate" <<'EOF'
#!/bin/sh
count_file="${P4B_RACE_ACCOUNTING_COUNT:?}"
count=$(( $( [ -f "$count_file" ] && cat "$count_file" || echo 0 ) + 1 ))
printf '%s\n' "$count" >"$count_file"
if [ "$count" -eq 1 ]; then
  printf '{}\n'
  exit 0
fi
printf '{"posted":1,"accounted":0}\n'
exit 1
EOF
chmod +x "$_race_gate"
# shellcheck disable=SC2154 # p4b-split: _race_acct set in 13-feedback-accounting.sh
rm -rf "$_race_acct"
# shellcheck disable=SC2154 # p4b-split: _race_adapter, _race_count, _race_issue_log, _race_wrapper set in 13-feedback-accounting.sh
rm -f "$_race_count" "$_race_wrapper" "$_race_adapter" "$_race_issue_log" \
  "$_race_issue_log.headreads" "$_race_gate_count" "$_race_handoff"
: >"$_race_issue_log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$_race_gate" P4B_RACE_ACCOUNTING_COUNT="$_race_gate_count" \
  CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_CODERABBIT_WAIT="$WORK/stub-race-coderabbit.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$_race_handoff" \
  P4B_WRAPPER_LOG="$_race_wrapper" P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_race_before" P4B_FAKE_COMMENTS_AFTER="$_race_malformed_after" \
  P4B_FAKE_COMMENTS_COUNT="$_race_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=3 \
  P4B_ISSUE_LOG="$_race_issue_log" P4B_ACCT_STATE_DIR="$_race_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
# shellcheck disable=SC2154 # p4b-split: _race_loop, _race_pending set in 13-feedback-accounting.sh
if [ "$rc" = 7 ] \
   && [ "$(cat "$_race_gate_count" 2>/dev/null)" = 2 ] \
   && [ "$(cat "$_race_count" 2>/dev/null)" = 4 ] \
   && grep -q '^CLOSE #901$' "$_race_issue_log" \
   && [ "$(jq -sr 'length' "$_race_loop" 2>/dev/null)" = 1 ] \
   && [ "$(jq -sr 'last.loop.posted' "$_race_loop" 2>/dev/null)" = "not-posted" ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_race_loop" 2>/dev/null)" = "true" ] \
   && [ ! -e "$_race_pending" ] \
   && [ ! -e "$_race_wrapper" ] \
   && [ ! -e "$_race_handoff" ]; then
  pass "#1085: unsafe pre-POST evidence corrects accounting and closes issues even when the fallback accounting gate then fails"
else
  fail "#1085: unsafe pre-POST cleanup leaked state across fallback-gate failure (rc=$rc gate=$(cat "$_race_gate_count" 2>/dev/null || true) reads=$(cat "$_race_count" 2>/dev/null || true) issue-log=$(tr '\n' ' ' <"$_race_issue_log" 2>/dev/null || true) loop=$(cat "$_race_loop" 2>/dev/null || true) wrapper=$(test -e "$_race_wrapper" && cat "$_race_wrapper" || true) handoff=$(test -e "$_race_handoff" && cat "$_race_handoff" || true)): $out"
fi

# The trigger dedup must FAIL CLOSED on a comments-read failure. jq -s prints
# [] and exits 0 on empty stdin, so a folded read+parse would turn any gh
# failure into "no marker" and re-post on every bounded retry — a
# self-amplifying write loop against the allowance the marker conserves.
# The reviewer wrapper is stubbed so that a REGRESSION here cannot reach the
# real gh-as-reviewer.sh and attempt a live write from the test suite.
printf '#!/bin/sh\necho "boom" >&2\nexit 1\n' >"$WORK/barrier-bin/gh"
printf '#!/bin/sh\necho "REGRESSION: attempted a live trigger post" >&2\nexit 9\n' \
  >"$WORK/barrier-bin/fake-reviewer"
chmod +x "$WORK/barrier-bin/fake-reviewer"
res="$(P4B_ACCT_STATE_DIR="$WORK/barrier-state" PATH="$WORK/barrier-bin:$PATH" \
  P4B_GH_AS_REVIEWER="$WORK/barrier-bin/fake-reviewer" \
  p4b_barrier_maybe_trigger o/r 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rev-bot '{"probe":{"observed":"none"}}' false 2>/dev/null)"
printf '#!/bin/sh\necho "[]"\n' >"$WORK/barrier-bin/gh"
if [ "$res" = "trigger-read-failed" ]; then
  pass "#814: a failed comments read declines to trigger rather than reading as 'never triggered'"
else
  fail "#814: trigger read failure did not fail closed (got '$res')"
fi

# --- #846 + #847: the barrier's write paths ---------------------------------
#
# Direct-source tests over the claimed write core and the resume path. The
# claim wraps the whole read-and-post region; the timeline marker stays the
# only durable record; a resume and a trigger carry distinct markers and can
# never satisfy each other's already-spent test.

# Marker distinctness (#847): kind is part of the spelling, trigger spelling
# is byte-identical to the pre-#847 literal, resume keys on the pause note.
bad=""
[ "$(p4b_barrier_marker trigger deadbee)" = '<!-- mergepath-coderabbit-trigger:deadbee -->' ] || bad="$bad trigger-spelling"
[ "$(p4b_barrier_marker resume pause-771)" = '<!-- mergepath-coderabbit-resume:pause-771 -->' ] || bad="$bad resume-spelling"
_rm="[{\"user\":{\"login\":\"rev-bot\"},\"body\":\"@coderabbitai resume $(p4b_barrier_marker resume pause-771)\"}]"
_tm="[{\"user\":{\"login\":\"rev-bot\"},\"body\":\"@coderabbitai review $(p4b_barrier_marker trigger deadbee)\"}]"
p4b_barrier_write_posted resume pause-771 rev-bot "$_rm"   || bad="$bad resume-marker-missed"
! p4b_barrier_write_posted trigger deadbee rev-bot "$_rm"  || bad="$bad resume-satisfies-trigger"
! p4b_barrier_write_posted resume pause-771 rev-bot "$_tm" || bad="$bad trigger-satisfies-resume"
[ "$(p4b_barrier_write_count resume pause-771 rev-bot "[$( printf '%s' "$_rm" | jq -c '.[0]'),$(printf '%s' "$_rm" | jq -c '.[0]')]")" = "2" ] || bad="$bad count"
if [ -z "$bad" ]; then
  pass "#847: resume and trigger markers are distinct and can never satisfy each other"
else
  fail "#847: marker distinctness wrong:$bad"
fi

# Claim primitives (#846): one winner, ownership is the winner's PID, only
# the next claimant breaks a dead owner's claim, and clear_pending never
# touches claims — an open/drift outcome in one invocation must not delete
# another invocation's LIVE claim mid-region (Codex P2, round 1).
bad=""
_cp="$(p4b_barrier_claim_path owner/repo 99 headsha trigger)"
case "$_cp" in *trigger.claim) ;; *) bad="$bad path-kind" ;; esac
p4b_barrier_claim "$_cp"     || bad="$bad first-claim"
p4b_barrier_claim "$_cp"     && bad="$bad live-owner-stolen"
p4b_barrier_clear_pending owner/repo 99 headsha
[ -d "$_cp" ] || bad="$bad clear-removed-live-claim"
p4b_barrier_release "$_cp"
p4b_barrier_claim "$_cp"     || bad="$bad reclaim-after-release"
p4b_barrier_release "$_cp"
# A dead owner's claim is broken by the NEXT claimant, and only then.
mkdir -p "$_cp"; ( : ) & _deadpid=$!; wait "$_deadpid"; printf '%s\n' "$_deadpid" >"$_cp/pid"
p4b_barrier_claim "$_cp"     || bad="$bad dead-owner-not-broken"
p4b_barrier_release "$_cp"
# A claim with no readable owner is treated as live (fail toward declining).
mkdir -p "$_cp"
p4b_barrier_claim "$_cp"     && bad="$bad ownerless-stolen"
rm -rf "$_cp"
# Two contenders reaping the SAME dead claim: rename is single-winner, so
# exactly one may take it over (rm+mkdir let both in — Codex P2, round 2).
#
# Each contender HOLDS after its attempt until both have attempted. The
# recorded owner is the contender subshell itself, so a winner that exited
# straight after `echo win` left a dead owner behind, and a contender
# scheduled late then correctly reaped THAT claim too: two wins from correct
# code (main push run 42386682145). Holding keeps the winner's owner alive
# for the whole contest, so a second win can only come from a broken reap.
# The waits are bounded so a fixture fault fails the case instead of hanging.
# The reap window is microseconds wide, so one contest catches a broken
# reap only some of the time; every round must produce exactly one win.
_reap_contender() {
  # Start gate: both contenders spin on one file so they enter the claim
  # together, keeping the reap genuinely concurrent rather than whichever
  # fork happened to be scheduled first.
  : >"$WORK/$1.ready"
  local _n=0
  while [ ! -e "$WORK/reap-start" ] && [ "$_n" -lt 200000 ]; do _n=$((_n + 1)); done
  p4b_barrier_claim "$_cp" && echo win
  : >"$WORK/$1.tried"
  _n=0
  while [ ! -e "$WORK/reap-go" ] && [ "$_n" -lt 600 ]; do sleep 0.05; _n=$((_n + 1)); done
}
for _round in 1 2 3 4 5 6 7 8; do
  rm -f "$WORK"/reap-a* "$WORK"/reap-b* "$WORK/reap-go" "$WORK/reap-start"
  rm -rf "$_cp"
  mkdir -p "$_cp"; ( : ) & _deadpid=$!; wait "$_deadpid"; printf '%s\n' "$_deadpid" >"$_cp/pid"
  ( _reap_contender reap-a ) >"$WORK/reap-a" 2>/dev/null &
  _rp_a=$!
  ( _reap_contender reap-b ) >"$WORK/reap-b" 2>/dev/null &
  _rp_b=$!
  _n=0
  while { [ ! -e "$WORK/reap-a.ready" ] || [ ! -e "$WORK/reap-b.ready" ]; } && [ "$_n" -lt 600 ]; do
    sleep 0.05; _n=$((_n + 1))
  done
  : >"$WORK/reap-start"
  _n=0
  while { [ ! -e "$WORK/reap-a.tried" ] || [ ! -e "$WORK/reap-b.tried" ]; } && [ "$_n" -lt 600 ]; do
    sleep 0.05; _n=$((_n + 1))
  done
  [ -e "$WORK/reap-a.tried" ] && [ -e "$WORK/reap-b.tried" ] || bad="$bad reap-contenders-never-attempted"
  : >"$WORK/reap-go"
  wait "$_rp_a" || true
  wait "$_rp_b" || true
  _wins="$(cat "$WORK/reap-a" "$WORK/reap-b" 2>/dev/null | grep -c win || true)"
  [ "${_wins:-0}" = "1" ] || bad="$bad takeover-wins=$_wins(round-$_round)"
done
unset -f _reap_contender
# The free contest above rarely lands in the one ordering the reap lock exists
# for, so force it: B reads the dead owner, then A completes its whole reap
# before B continues. B's `kill` (a function shadowing the builtin, in B's
# subshell only) pauses right after it sees the original owner dead. With the
# lock, B re-reads under it, finds A alive and declines; without it, B removes
# A's LIVE claim and re-creates it, and both win (Codex P2, rounds 2 and 5).
rm -f "$WORK"/reap-a* "$WORK"/reap-b* "$WORK/reap-go"
rm -rf "$_cp"
mkdir -p "$_cp"; ( : ) & _deadpid=$!; wait "$_deadpid"; printf '%s\n' "$_deadpid" >"$_cp/pid"
_reap_hold() {
  local _n=0
  while [ ! -e "$WORK/$1" ] && [ "$_n" -lt 600 ]; do sleep 0.05; _n=$((_n + 1)); done
}
(
  kill() {
    local _rc=0
    builtin kill "$@" || _rc=$?
    if [ "${1:-}" = -0 ] && [ "${2:-}" = "$_deadpid" ] && [ ! -e "$WORK/reap-b.read" ]; then
      : >"$WORK/reap-b.read"
      _reap_hold reap-a.tried
      # A bounded wait that EXPIRES must fail the case: B would then go on
      # without the forced ordering (A might still hold the reap lock, and B
      # would decline there without ever re-reading A's live pid).
      [ -e "$WORK/reap-a.tried" ] || : >"$WORK/reap-b.timeout"
    fi
    return "$_rc"
  }
  p4b_barrier_claim "$_cp" && echo win
  : >"$WORK/reap-b.tried"
  _reap_hold reap-go
) >"$WORK/reap-b" 2>/dev/null &
_rp_b=$!
_reap_hold reap-b.read
( p4b_barrier_claim "$_cp" && echo win; : >"$WORK/reap-a.tried"; _reap_hold reap-go ) >"$WORK/reap-a" 2>/dev/null &
_rp_a=$!
_reap_hold reap-b.tried
[ -e "$WORK/reap-b.read" ] && [ -e "$WORK/reap-a.tried" ] && [ -e "$WORK/reap-b.tried" ] \
  || bad="$bad forced-reap-never-interleaved"
[ ! -e "$WORK/reap-b.timeout" ] || bad="$bad forced-reap-wait-expired"
# Live-owner retention: while A is alive the claim stays A's, and fresh
# concurrent contenders all decline without disturbing it.
[ "$(cat "$_cp/pid" 2>/dev/null)" = "$_rp_a" ] || bad="$bad live-owner-not-retained"
( p4b_barrier_claim "$_cp" && echo win ) >"$WORK/reap-c" 2>/dev/null &
_rp_c=$!
( p4b_barrier_claim "$_cp" && echo win ) >"$WORK/reap-d" 2>/dev/null &
_rp_d=$!
wait "$_rp_c" || true
wait "$_rp_d" || true
[ -z "$(cat "$WORK/reap-c" "$WORK/reap-d" 2>/dev/null)" ] || bad="$bad live-owner-reaped"
[ "$(cat "$_cp/pid" 2>/dev/null)" = "$_rp_a" ] || bad="$bad live-owner-replaced"
: >"$WORK/reap-go"
wait "$_rp_a" || true
wait "$_rp_b" || true
unset -f _reap_hold
_wins="$(cat "$WORK/reap-a" "$WORK/reap-b" 2>/dev/null | grep -c win || true)"
[ "$(cat "$WORK/reap-a" 2>/dev/null)" = win ] || bad="$bad forced-reap-a-lost"
[ "${_wins:-0}" = "1" ] || bad="$bad forced-takeover-wins=$_wins"
rm -rf "$_cp"
# A NON-exclusive mkdir(1) must not be trusted (#846): uutils mkdir exits 0
# for a directory another caller created a moment earlier, so on ubuntu-26.04
# two claimants both took the claim. The fake below exits 0 for anything, the
# extreme of that behaviour; the claim must still go through mkdir(2).
mkdir -p "$WORK/nx-bin" "$WORK/nx-only"
printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then echo "mkdir (uutils coreutils) 0.10.0"; fi\nexit 0\n' >"$WORK/nx-bin/mkdir"
chmod +x "$WORK/nx-bin/mkdir"
mkdir -p "$WORK/nx-existing"
( PATH="$WORK/nx-bin:$PATH"; p4b_barrier_atomic_mkdir "$WORK/nx-existing" ) && bad="$bad nonexclusive-mkdir-trusted"
( PATH="$WORK/nx-bin:$PATH"; p4b_barrier_atomic_mkdir "$WORK/nx-fresh" ) || bad="$bad atomic-mkdir-fresh-failed"
[ -d "$WORK/nx-fresh" ] || bad="$bad atomic-mkdir-made-nothing"
p4b_barrier_claim "$_cp" || bad="$bad nx-first-claim"
( PATH="$WORK/nx-bin:$PATH"; p4b_barrier_claim "$_cp" ) && bad="$bad nonexclusive-mkdir-stole-live-claim"
p4b_barrier_release "$_cp"
# Fail closed: mkdir(1) is never a fallback. With no perl or python3, even a
# GNU-looking mkdir that "succeeds" is not used, and nothing is created.
printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then echo "mkdir (GNU coreutils) 9.5"; fi\n/bin/mkdir "$@" 2>/dev/null; exit 0\n' >"$WORK/nx-only/mkdir"
chmod +x "$WORK/nx-only/mkdir"
# shellcheck disable=SC2123  # PATH is replaced on purpose: it hides perl and python3.
( PATH="$WORK/nx-only"; p4b_barrier_atomic_mkdir "$WORK/nx-noperl" ) && bad="$bad no-syscall-create-not-declined"
[ ! -e "$WORK/nx-noperl" ] || bad="$bad no-syscall-create-used-mkdir1"
p4b_barrier_atomic_mkdir "" && bad="$bad empty-path-created"
# The python3 branch, which hosts with perl never reach: with python3 the only
# interpreter on PATH, a fresh path is created once and a repeat is refused.
# The link targets the concrete interpreter, not whatever `python3` resolves
# to: a pyenv, asdf or mise shim is a `#!/usr/bin/env bash` script that cannot
# find bash on the one-entry PATH, which failed this branch falsely (#3008).
_nx_real_python3() {
  local p
  p="$(command -v python3)" \
    && p="$("$p" -c 'import sys; print(sys.executable)' 2>/dev/null)" \
    && [ -n "$p" ] && [ -x "$p" ] && printf '%s\n' "$p"
}
_nx_python3_branch() { # _nx_python3_branch <tag>: run the branch under the current PATH's python3
  local py tag="$1"
  py="$(_nx_real_python3)" || { bad="$bad $tag-python3-unresolved"; return; }
  mkdir -p "$WORK/py-only"
  ln -s "$py" "$WORK/py-only/python3"
  # shellcheck disable=SC2123  # PATH is replaced on purpose: only python3 is reachable.
  ( PATH="$WORK/py-only"; p4b_barrier_atomic_mkdir "$WORK/nx-py" ) || bad="$bad $tag-python-create-failed"
  [ -d "$WORK/nx-py" ] || bad="$bad $tag-python-create-made-nothing"
  # shellcheck disable=SC2123  # PATH is replaced on purpose: only python3 is reachable.
  ( PATH="$WORK/py-only"; p4b_barrier_atomic_mkdir "$WORK/nx-py" ) && bad="$bad $tag-python-create-not-exclusive"
  rm -rf "$WORK/py-only" "$WORK/nx-py"
}
if command -v python3 >/dev/null 2>&1; then
  _nx_python3_branch direct
  # Behind a shim-style wrapper (what pyenv installs) the branch still passes.
  mkdir -p "$WORK/py-shim"
  printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$(command -v python3)" >"$WORK/py-shim/python3"
  chmod +x "$WORK/py-shim/python3"
  PATH="$WORK/py-shim:$PATH" _nx_python3_branch shim
  rm -rf "$WORK/py-shim"
fi
# A syscall create that ERRORS declines too, and a claim built on it declines
# without leaving a claim behind.
printf '#!/bin/sh\nexit 2\n' >"$WORK/nx-bin/perl"
chmod +x "$WORK/nx-bin/perl"
( PATH="$WORK/nx-bin:$PATH"; p4b_barrier_atomic_mkdir "$WORK/nx-perlerr" ) && bad="$bad erroring-create-not-declined"
( PATH="$WORK/nx-bin:$PATH"; p4b_barrier_claim "$_cp" ) && bad="$bad erroring-create-claimed"
[ ! -e "$_cp" ] || bad="$bad erroring-create-left-claim"
rm -rf "$_cp" "$WORK/nx-bin" "$WORK/nx-only" "$WORK/nx-existing" "$WORK/nx-fresh" "$WORK/nx-noperl" "$WORK/nx-perlerr"
( P4B_CLAIM_DIR=/dev/null/nope p4b_barrier_claim "$(P4B_CLAIM_DIR=/dev/null/nope p4b_barrier_claim_path o/r 1 h trigger)" ) \
  && bad="$bad unusable-dir-claimed"
if [ -z "$bad" ]; then
  pass "#846: claim is single-winner and PID-owned; only the next claimant breaks a dead owner; clear_pending leaves live claims"
else
  fail "#846: claim primitives wrong:$bad"
fi

# #859: the recorded owner must be the process INSIDE the claimed region, not
# `$$`. Every caller reaches the write core through `out="$(...)"`, so the
# region runs in a command substitution — and `$$` does not change there.
# Driven exactly that way, through a substitution, so the assertion cannot pass
# by accident in the top-level shell.
bad=""
_cp="$(p4b_barrier_claim_path owner/repo 98 ownhead trigger)"
rm -rf "$_cp"
_took="$( p4b_barrier_claim "$_cp" && printf ok )"
[ "$_took" = ok ] || bad="$bad substitution-claim-failed"
_owner="$(cat "$_cp/pid" 2>/dev/null || true)"
# On origin/main this recorded $$ — the parent, which is still alive here, so
# the claim read as held and no later claimant could EVER reap it.
[ -n "$_owner" ] && [ "$_owner" != "$$" ] || bad="$bad owner-is-parent"
p4b_barrier_claim "$_cp" || bad="$bad exited-region-not-reclaimable"
rm -rf "$_cp"
# ...and release is ownership-aware: a claim owned by somebody else is a
# successor's LIVE reservation, and deleting it is the double-post this whole
# mechanism exists to prevent (origin/main deleted it).
mkdir -p "$_cp"; printf '999999\n' >"$_cp/pid"
p4b_barrier_release "$_cp"
[ -d "$_cp" ] || bad="$bad foreign-claim-released"
rm -rf "$_cp"
# The winner still releases its own.
p4b_barrier_claim "$_cp" || bad="$bad own-claim-failed"
p4b_barrier_release "$_cp"
[ ! -d "$_cp" ] || bad="$bad own-claim-not-released"
if [ -z "$bad" ]; then
  pass "#859: the claim owner is the process inside the region (not \$\$), and release only removes a claim this process owns"
else
  fail "#859: claim ownership wrong:$bad"
fi

# #858: the claim namespace is shared across checkouts. Two Phase 4b runs from
# two trusted checkouts have different P4B_ACCT_STATE_DIRs; on origin/main that
# gave them different claim directories, so both entered the region and BOTH
# posted. Real concurrent writers with a blocking `gh` stub, released together
# so the overlap is genuine rather than simulated ordering.
bad=""
mkdir -p "$WORK/xc-bin"
cat >"$WORK/xc-bin/gh" <<EOF
#!/bin/sh
printf 'read\\n' >>"$WORK/xc-reads.log"
n=0
while [ ! -e "$WORK/xc-go" ] && [ "\$n" -lt 100 ]; do sleep 0.1; n=\$((n+1)); done
echo "[]"
EOF
cat >"$WORK/xc-wrapper.sh" <<EOF
#!/bin/sh
printf 'WRITE\\n' >>"$WORK/xc-writes.log"
exit 0
EOF
chmod +x "$WORK/xc-bin/gh" "$WORK/xc-wrapper.sh"
: >"$WORK/xc-writes.log"
rm -rf "$WORK/xc-claims" "$WORK/xc-go"
_checkout() { # <state-dir> [key] [dry]
  (
    export P4B_ACCT_STATE_DIR="$1"
    export P4B_CLAIM_DIR="$WORK/xc-claims"
    export P4B_GH_AS_REVIEWER="$WORK/xc-wrapper.sh"
    export PATH="$WORK/xc-bin:$PATH"
    p4b_barrier_maybe_write trigger owner/repo 11 "${2:-xchead}" rev-bot "${3:-false}"
  )
}
# `grep -c` PRINTS 0 and exits 1 on no match, so a `|| printf 0` fallback emits
# "0\n0" — fine for a string compare, but this one feeds `-lt`.
_xc_reads() {
  local n
  n="$(grep -c read "$WORK/xc-reads.log" 2>/dev/null)" || n=0
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  printf '%s' "$n"
}
# The library owns the claim-path spelling; asking it keeps a format change
# from surfacing here as a poll timeout blamed on the claim never appearing
# (CodeRabbit, round 2).
_xc_claim() { ( P4B_CLAIM_DIR="$WORK/xc-claims" p4b_barrier_claim_path owner/repo 11 xchead trigger ); }
_checkout "$WORK/xc-state-a" >"$WORK/xc-out-a" 2>/dev/null &
_xc_a=$!
_n=0
while [ ! -d "$(_xc_claim)" ] && [ "$_n" -lt 100 ]; do
  sleep 0.1; _n=$((_n+1))
done
[ -d "$(_xc_claim)" ] || bad="$bad shared-claim-never-observed"
_checkout "$WORK/xc-state-b" >"$WORK/xc-out-b" 2>/dev/null &
_xc_b=$!
wait "$_xc_b" || true
: >"$WORK/xc-go"
wait "$_xc_a" || true
_xc_n="$(grep -c '^WRITE' "$WORK/xc-writes.log" 2>/dev/null || true)"
[ "${_xc_n:-0}" = "1" ] || bad="$bad cross-checkout-writes=$_xc_n"
grep -q 'triggered' "$WORK/xc-out-a" || bad="$bad checkout-a-output"
grep -q 'trigger-claim-declined' "$WORK/xc-out-b" || bad="$bad checkout-b-output"
# A DRY run reserves nothing: it never posts, so a claim would only make a
# concurrent REAL run decline — and now that the root is shared (above) that
# rehearsal would be blocking a real Phase 4b in another checkout, which is
# exactly what #842's dry-run isolation forbids.
#
# Asserted while the dry run is INSIDE the region, because the claim is
# released on the way out: an after-the-fact directory check passes whether or
# not the claim was ever taken, which is how the first version of this
# assertion came back vacuous under mutation.
rm -rf "$WORK/xc-claims"; rm -f "$WORK/xc-go"; : >"$WORK/xc-writes.log"; : >"$WORK/xc-reads.log"
# The dry run enters the region first and parks in the gh stub. The real run on
# the SAME key follows: it either declines on a claim the rehearsal is holding,
# or reads the timeline itself. Both outcomes are observable before `go` is
# set, so the ordering is gated, never slept.
_checkout "$WORK/xc-state-a" dryhead true >"$WORK/xc-out-dry" 2>/dev/null &
_xc_d=$!
_n=0
while [ "$(_xc_reads)" -lt 1 ] && [ "$_n" -lt 100 ]; do sleep 0.1; _n=$((_n+1)); done
[ "$(_xc_reads)" -ge 1 ] || bad="$bad dry-never-entered-region"
_checkout "$WORK/xc-state-a" dryhead false >"$WORK/xc-out-real" 2>/dev/null &
_xc_r=$!
_n=0
while [ "$(_xc_reads)" -lt 2 ] && [ ! -s "$WORK/xc-out-real" ] && [ "$_n" -lt 100 ]; do
  sleep 0.1; _n=$((_n+1))
done
: >"$WORK/xc-go"
wait "$_xc_d" || true
wait "$_xc_r" || true
[ "$(cat "$WORK/xc-out-dry")" = "would-trigger" ] || bad="$bad dry-output=$(cat "$WORK/xc-out-dry")"
grep -q 'trigger-claim-declined' "$WORK/xc-out-real" && bad="$bad dry-blocked-a-real-run"
[ "$(grep -c '^WRITE' "$WORK/xc-writes.log" 2>/dev/null || true)" = "1" ] || bad="$bad dry-suppressed-the-write"
if [ -z "$bad" ]; then
  pass "#858: two checkouts contend for ONE claim and deliver exactly one write; a dry run reserves nothing"
else
  fail "#858: cross-checkout claim coordination wrong:$bad"
fi

# p4b_barrier_claim_root itself. Everything above pins P4B_CLAIM_DIR, which is
# the FIRST branch the function takes — so #858's actual change, the default
# root, had no coverage at all and a full revert of it left the suite green
# (CodeRabbit, round 1). Each branch is asserted directly here instead, in a
# subshell so the section's pinned override is restored afterwards.
#
# `mkdir -p` reads a relative root as cwd-relative, so a relative value in ANY
# of the three operator-supplied variables would put two invocations started
# from two directories on two different roots — the split #858 removes,
# arriving through an operator-supplied directory instead of through the
# default. Every branch must therefore be absolute, and every relative value
# must be IGNORED rather than anchored: anchoring at $PWD makes the root
# absolute without making it checkout-independent, which is the guarantee under
# test (Codex P2, round 2).
bad=""
_claim_root() ( unset P4B_CLAIM_DIR XDG_STATE_HOME; "$@" >/dev/null 2>&1; p4b_barrier_claim_root )
# Default: per-user, per-HOST, and independent of the checkout.
_r="$(_claim_root export XDG_STATE_HOME="$WORK/xdg-state")"
case "$_r" in
  "$WORK/xdg-state/mergepath/write-claims/"?*) ;;
  *) bad="$bad xdg-root=$_r" ;;
esac
# The host component is load-bearing: ownership is a PID, and PIDs are
# comparable only within one machine.
[ "$_r" != "$WORK/xdg-state/mergepath/write-claims/" ] || bad="$bad host-component-empty"
# HOME is the fallback anchor when XDG_STATE_HOME is unset.
_r="$(_claim_root export HOME="$WORK/fakehome")"
case "$_r" in
  "$WORK/fakehome/.local/state/mergepath/write-claims/"?*) ;;
  *) bad="$bad home-root=$_r" ;;
esac
# A RELATIVE XDG_STATE_HOME must be ignored, not joined — what the XDG base-
# directory spec requires of a reader, and what keeps the root absolute.
_r="$( ( unset P4B_CLAIM_DIR; XDG_STATE_HOME=relative-state HOME="$WORK/fakehome"; export XDG_STATE_HOME HOME; p4b_barrier_claim_root ) )"
case "$_r" in
  "$WORK/fakehome/.local/state/mergepath/write-claims/"?*) ;;
  *) bad="$bad relative-xdg-honoured=$_r" ;;
esac
# A relative OVERRIDE is ignored the same way, and the shared default decides.
# Two runs started from two directories must not disagree about the root; the
# fall-through direction is the safe one, because the shared root is MORE
# serialized than what the operator asked for, never less. Asserted from two
# different working directories so an anchored-at-$PWD implementation, which is
# absolute but still cwd-dependent, cannot pass.
_r="$( ( cd "$WORK" && P4B_CLAIM_DIR=rel-claims HOME="$WORK/fakehome" p4b_barrier_claim_root ) )"
_r2="$( ( cd / && P4B_CLAIM_DIR=rel-claims HOME="$WORK/fakehome" p4b_barrier_claim_root ) )"
[ "$_r" = "$_r2" ] || bad="$bad relative-override-cwd-dependent=$_r/$_r2"
case "$_r" in
  "$WORK/fakehome/.local/state/mergepath/write-claims/"?*) ;;
  *) bad="$bad relative-override-honoured=$_r" ;;
esac
# An absolute override chooses the BASE and nothing else. The host component is
# part of the claim namespace, not of the base, so it survives an override —
# point one at NFS without it and host B reads host A's live PID (Codex P2,
# round 3). The default root's host suffix is reused as the expected value, so
# this cannot pass by both sides being empty.
_host="${_r##*/}"
[ -n "$_host" ] || bad="$bad host-suffix-empty"
_r="$( P4B_CLAIM_DIR="$WORK/abs-claims" p4b_barrier_claim_root )"
[ "$_r" = "$WORK/abs-claims/$_host" ] || bad="$bad absolute-override=$_r"
# No home at all: fall back to today's per-checkout location rather than fail
# closed in a configuration that has always worked.
_r="$( ( unset P4B_CLAIM_DIR XDG_STATE_HOME HOME; P4B_ACCT_STATE_DIR="$WORK/nohome-state" p4b_barrier_claim_root ) )"
[ "$_r" = "$WORK/nohome-state/$_host" ] || bad="$bad homeless-root=$_r"
# ...and P4B_ACCT_STATE_DIR is operator-supplied too, so a relative one is
# ignored on that branch as well and the repo-root default decides. That
# default is absolute by construction (`cd -P` in p4b_repo_root), which is what
# keeps the last branch honest (CodeRabbit round 2, Codex P2 round 2).
# The expected value is computed from p4b_repo_root in the SAME subshell and
# compared whole, not pattern-matched: "some absolute path containing
# /.mergepath/" is satisfied by a wrong checkout root, so the loose form would
# not have measured the contract the comment above states (CodeRabbit, round 3).
_r="$( ( cd "$WORK" && unset P4B_CLAIM_DIR XDG_STATE_HOME HOME; P4B_ACCT_STATE_DIR=rel-state p4b_barrier_claim_root ) )"
[ "$_r" = "$(p4b_repo_root)/.mergepath/$_host" ] || bad="$bad homeless-relative-root=$_r"
# The repo slug is injective: two DISTINCT repos that a `/`→`-` flattening
# collapsed onto one slug must reach two different claim paths, or one run
# declines on the other repository's live claim under the now-shared root
# (Codex P2, round 2).
_p1="$( P4B_CLAIM_DIR="$WORK/abs-claims" p4b_barrier_claim_path foo-bar/baz 3 k trigger )"
_p2="$( P4B_CLAIM_DIR="$WORK/abs-claims" p4b_barrier_claim_path foo/bar-baz 3 k trigger )"
[ "$_p1" != "$_p2" ] || bad="$bad repo-slug-collision=$_p1"
# ...and case-canonical, because GitHub repository identity is case-insensitive:
# `--repo Owner/Repo` and `--repo owner/repo` name ONE repository and must
# reserve ONE claim, which on a case-sensitive filesystem they did not (Codex
# P2, round 3).
_p3="$( P4B_CLAIM_DIR="$WORK/abs-claims" p4b_barrier_claim_path Owner/Repo 3 k trigger )"
_p4="$( P4B_CLAIM_DIR="$WORK/abs-claims" p4b_barrier_claim_path owner/repo 3 k trigger )"
[ "$_p3" = "$_p4" ] || bad="$bad repo-case-split=$_p3/$_p4"
if [ -z "$bad" ]; then
  pass "#858: the claim root is per-user and absolute on every branch, host-scoped even under an override; every relative operator value is ignored; the repo slug is injective and case-canonical"
else
  fail "#858: claim root resolution wrong:$bad"
fi

# The claimed write core, end to end against stubs. The wrapper stub records
# one LINE per delivered write; the gh stub BLOCKS until told to go, which is
# what makes the concurrency test below deterministic on any runner — no
# fixed sleeps, every step gated on an observable file (Codex P2, round 1).
mkdir -p "$WORK/wp-bin" "$WORK/wp-state"
cat >"$WORK/wp-bin/gh" <<EOF
#!/bin/sh
if [ -e "$WORK/wp-hold" ]; then
  n=0
  while [ ! -e "$WORK/wp-go" ] && [ "\$n" -lt 100 ]; do sleep 0.1; n=\$((n+1)); done
fi
echo "[]"
EOF
cat >"$WORK/wp-wrapper.sh" <<EOF
#!/bin/sh
printf 'WRITE: %s\\n' "\$(printf '%s' "\$*" | tr '\\n' ' ')" >>"$WORK/wp-writes.log"
exit 0
EOF
chmod +x "$WORK/wp-bin/gh" "$WORK/wp-wrapper.sh"

_write() { # <kind> <key> [dry]
  (
    export P4B_ACCT_STATE_DIR="$WORK/wp-state"
    export P4B_CLAIM_DIR="$WORK/wp-claims"
    export P4B_GH_AS_REVIEWER="$WORK/wp-wrapper.sh"
    export PATH="$WORK/wp-bin:$PATH"
    p4b_barrier_maybe_write "$1" owner/repo 7 "$2" rev-bot "${3:-false}"
  )
}
# Ask the library for the path rather than re-spelling its format here
# (CodeRabbit, round 2): a hand-written copy turns a format change into a
# poll-loop timeout reported as "claim never observed", which names the wrong
# cause. p4b_barrier_claim_path owns the one spelling.
_wp_claim() { ( P4B_CLAIM_DIR="$WORK/wp-claims" p4b_barrier_claim_path owner/repo 7 "$1" "${2:-trigger}" ); }

# Two concurrent invocations on one head. A takes the claim and blocks inside
# the claimed region (the gh stub waits for wp-go); the test starts B only
# once A's claim is OBSERVABLY held, so B always loses; then A is released.
# Exactly one write is delivered and the loser names the claim.
bad=""
: >"$WORK/wp-writes.log"
rm -f "$WORK/wp-go"; : >"$WORK/wp-hold"
_write trigger race1 >"$WORK/wp-out-a" &
_wp_a=$!
_n=0
while [ ! -d "$(_wp_claim race1)" ] && [ "$_n" -lt 100 ]; do
  sleep 0.1; _n=$((_n+1))
done
[ -d "$(_wp_claim race1)" ] || bad="$bad claim-never-observed"
_write trigger race1 >"$WORK/wp-out-b" &
_wp_b=$!
wait "$_wp_b" || true
: >"$WORK/wp-go"
wait "$_wp_a" || true
rm -f "$WORK/wp-hold" "$WORK/wp-go"
_delivered="$(grep -c '^WRITE:' "$WORK/wp-writes.log" 2>/dev/null || true)"
[ "${_delivered:-0}" = "1" ] || bad="$bad delivered=$_delivered"
grep -q 'triggered' "$WORK/wp-out-a" || bad="$bad winner-output"
grep -q 'trigger-claim-declined' "$WORK/wp-out-b" || bad="$bad loser-output"
if [ -z "$bad" ]; then
  pass "#846: two concurrent write attempts deliver exactly one comment; the loser declines on the claim"
else
  fail "#846: concurrency wrong:$bad"
fi

# The same race for the RESUME class, across two DIFFERENT heads (Codex P1,
# round 1). This is the combination #862's per-head marker key made reachable:
# a bounded retry still running against the old head overlaps a run started
# after a push, both observe the SAME pause note, and neither can see the
# other's comment yet because it has not been posted. The marker scan cannot
# help here — it only counts writes that have landed — so mutual exclusion has
# to come from the claim, which means the claim is keyed on the pause note and
# not on the head. Head-scoping it delivers two resumes against the same note.
bad=""
: >"$WORK/wp-writes.log"
_paused_probe() { # <pause_id> <fresh_at>
  printf '{"probe":{"observed":"paused"},"review":{"id":%s,"fresh_at":"%s"}}' "$1" "$2"
}
_resume_bg() { # <head> <pause_id> <fresh_at> — the CROSS-HEAD race helper.
  (
    export P4B_ACCT_STATE_DIR="$WORK/wp-state"
    export P4B_CLAIM_DIR="$WORK/wp-claims"
    export P4B_GH_AS_REVIEWER="$WORK/wp-wrapper.sh"
    export PATH="$WORK/wp-bin:$PATH"
    p4b_barrier_maybe_resume owner/repo 7 "$1" rev-bot "$(_paused_probe "$2" "$3")" false
  )
}
rm -f "$WORK/wp-go"; : >"$WORK/wp-hold"
_resume_bg oldhead 771 2026-01-01T00:00:00Z >"$WORK/wp-out-r-old" &
_wp_a=$!
_n=0
while [ ! -d "$(_wp_claim pause-771 resume)" ] && [ "$_n" -lt 100 ]; do
  sleep 0.1; _n=$((_n+1))
done
[ -d "$(_wp_claim pause-771 resume)" ] || bad="$bad note-level-claim-never-observed"
# A head-scoped claim would leave this path free and let the second run in.
[ ! -d "$(_wp_claim pause-771-newhead resume)" ] || bad="$bad claim-was-head-scoped"
_resume_bg newhead 771 2026-01-01T00:00:00Z >"$WORK/wp-out-r-new" &
_wp_b=$!
wait "$_wp_b" || true
: >"$WORK/wp-go"
wait "$_wp_a" || true
rm -f "$WORK/wp-hold" "$WORK/wp-go"
_delivered="$(grep -c '^WRITE:' "$WORK/wp-writes.log" 2>/dev/null || true)"
[ "${_delivered:-0}" = "1" ] || bad="$bad delivered=$_delivered"
grep -q '^resumed$' "$WORK/wp-out-r-old" || bad="$bad winner-output=$(cat "$WORK/wp-out-r-old")"
grep -q 'resume-claim-declined' "$WORK/wp-out-r-new" || bad="$bad loser-output=$(cat "$WORK/wp-out-r-new")"
if [ -z "$bad" ]; then
  pass "#862/#846: two heads probing ONE pause note serialize on a note-level claim and deliver exactly one resume"
else
  fail "#862/#846: cross-head resume concurrency wrong:$bad"
fi

# Failure directions of the claimed core, each on a fresh head so claims and
# markers cannot leak between cases.
bad=""
# gh read failure: decline, deliver nothing, and release the claim so the next
# bounded retry can attempt again (over-spend is not traded for starvation).
printf '#!/bin/sh\nexit 1\n' >"$WORK/wp-bin/gh"
: >"$WORK/wp-writes.log"
[ "$(_write trigger rfail1)" = "trigger-read-failed" ] || bad="$bad read-fail-output"
[ ! -s "$WORK/wp-writes.log" ] || bad="$bad read-fail-delivered"
[ ! -d "$(_wp_claim rfail1)" ] || bad="$bad read-fail-claim-held"
# Post failure: reported as failed, claim released — the retry can re-post.
printf '#!/bin/sh\necho "[]"\n' >"$WORK/wp-bin/gh"
printf '#!/bin/sh\nexit 1\n' >"$WORK/wp-wrapper.sh"
[ "$(_write trigger pfail1)" = "trigger-failed" ] || bad="$bad post-fail-output"
[ ! -d "$(_wp_claim pfail1)" ] || bad="$bad post-fail-claim-held"
printf '#!/bin/sh\nprintf "WRITE: %%s\\n" "$(printf "%%s" "$*" | tr "\\n" " ")" >>"%s"\nexit 0\n' "$WORK/wp-writes.log" >"$WORK/wp-wrapper.sh"
chmod +x "$WORK/wp-wrapper.sh"
# Already spent: the timeline marker wins over everything, including dry-run.
cat >"$WORK/wp-bin/gh" <<EOF
#!/bin/sh
printf '[{"user":{"login":"rev-bot"},"body":"x $(p4b_barrier_marker trigger spent1)"}]\n'
EOF
chmod +x "$WORK/wp-bin/gh"
[ "$(_write trigger spent1)" = "already-trigger" ] || bad="$bad spent-output"
if [ -z "$bad" ]; then
  pass "#846: read failure, post failure and already-spent each decline without starving the head"
else
  fail "#846: failure directions wrong:$bad"
fi


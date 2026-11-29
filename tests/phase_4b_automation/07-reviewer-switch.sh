# shellcheck shell=bash
# tests/phase_4b_automation/07-reviewer-switch.sh: part 7 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 4097-4890 follow; concatenated bodies equal the unsplit suite (#3032) ---
# p4b1143r2_run <pr> <codex-or-claude-fake> <switch-from> <reviewer-wrapper> [extra env VAR=VAL...]
# Runs for real against a codex-authored body (→ claude reviewer), with the
# body switching to $P4B1143R2_BODY2 from the <switch-from>'th body read.
# Body reads in a findings run are: 1 up-front, 2 pre-issue-filing, 3 pre-POST.
p4b1143r2_run() {
  local pr="$1" fake="$2" from="$3" revwrap="$4"; shift 4
  local out rc=0
  # Same fixture precondition as the round-1 runner, for the same reason: a
  # missing body file reads to the orchestrator as an empty one, and an empty
  # body refuses with a message these cases would happily match.
  if ! p4b1143_fixture_ok "$P4B1143R2_BODY1" || ! p4b1143_fixture_ok "$P4B1143R2_BODY2"; then
    printf 'FIXTURE-MISSING %s or %s' "$P4B1143R2_BODY1" "$P4B1143R2_BODY2"; return 0
  fi
  [ -x "$revwrap" ] || { printf 'REVIEWER-STUB-NOT-EXECUTABLE %s' "$revwrap"; return 0; }
  set +e
  out="$(env MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
    CLAUDE_BIN="$BIN/$fake" \
    OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
    P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
    P4B_GH_AS_REVIEWER="$revwrap" \
    P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$WORK/p4b1143r2-handoff.log" \
    P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    P4B_ISSUE_LOG="$WORK/p4b1143r2-issues-${pr}.log" \
    P4B_FAKE_PR_BODY_FILE="$P4B1143R2_BODY1" \
    P4B_FAKE_PR_BODY_FILE2="$P4B1143R2_BODY2" \
    P4B_FAKE_PR_BODY2_FROM="$from" \
    P4B_FAKE_PR_BODY_COUNT="$WORK/p4b1143r2-count-${pr}" \
    P4B_FAKE_PR_BODY_SWAPPED="$WORK/p4b1143r2-swapped-${pr}" \
    "$@" \
    bash "$ORCH" "$pr" --repo o/r --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>&1)"
  rc=$?
  set -e
  printf 'rc=%s %s' "$rc" "$out"
}

# Counting, done so that a count which could not be TAKEN can never read as
# zero. Two distinct traps meet here:
#
#   1. `grep -c` exits 1 when the count is legitimately ZERO while still
#      printing "0", so `$(grep -c … || echo 0)` yields the two-line string
#      "0\n0" and every later `-eq` on it is a syntax error the `if` swallows
#      as false. `|| true` is therefore required, which means the STATUS
#      cannot be the guard either.
#   2. With the status unusable, "could not look" and "looked, found none"
#      are indistinguishable unless something else separates them. STDOUT
#      does: a real count is digits; grep absent, file absent and file
#      unreadable all produce empty stdout.
#
# So judge the stdout SHAPE and fail closed on anything else. Returning 0 for
# an unusable count would make the "filed nothing" assertion below pass for a
# run that filed plenty — the same swallowed-failure class as trap 1, one
# level up. `grep` is resolved through PATH on purpose: it is not at
# /usr/bin/grep on every platform (NixOS, minimal containers), and $BIN holds
# only this suite's `gh` and `fake-*` shims so it cannot be shadowed.
p4b1143r2_count() {  # <pattern> <file> -> digits on stdout, or rc 1
  local n
  n="$(grep -c "$1" "$2" 2>/dev/null || true)"
  case "$n" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s' "$n"
}

# (g) The attack itself, caught at the FIRST approval-side effect. The body
#     flips to `claude` — the very agent selected as reviewer — before the
#     step-9 issues are filed. Nothing may be filed and nothing may post.
printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n' > "$P4B1143R2_BODY2"
: > "$WORK/p4b1143r2-issues-1144.log"
got="$(p4b1143r2_run 1144 fake-claude-approve-p2-usage 2 "$P4B1143R2_GUARD")"
_filed="$(p4b1143r2_count '^ARGV gh issue create' "$WORK/p4b1143r2-issues-1144.log")" || _filed=""
case "$got" in
  rc=0*) fail "#1143: a mid-run Authoring-Agent flip to the reviewer's own agent still APPROVED: $got" ;;
  *"Authoring-Agent changed during review"*)
    if [ -z "$_filed" ]; then
      fail "#1143: could not count filed issues — this assertion proves nothing, do not read it as a pass"
    elif [ "$_filed" -eq 0 ]; then
      pass "#1143: identity drift before the first approval-side effect refuses and files nothing"
    else
      fail "#1143: refused the drift but filed $_filed post-review issue(s) anyway"
    fi ;;
  *) fail "#1143: mid-run identity drift refused, but not by the identity fence: $got" ;;
esac

# (h) Drift that lands AFTER filing is caught by the pre-POST fence, and this
#     run's filed issues are closed as superseded — the same cleanup the
#     head-drift path at that fence already performs.
: > "$WORK/p4b1143r2-issues-1145.log"
got="$(p4b1143r2_run 1145 fake-claude-approve-p2-usage 3 "$P4B1143R2_GUARD")"
_filed="$(p4b1143r2_count '^ARGV gh issue create' "$WORK/p4b1143r2-issues-1145.log")" || _filed=""
_closed="$(p4b1143r2_count '^CLOSE #' "$WORK/p4b1143r2-issues-1145.log")" || _closed=""
case "$got" in
  rc=0*) fail "#1143: identity drift in the pre-POST window still APPROVED: $got" ;;
  *"Authoring-Agent changed during review"*)
    if [ -z "$_filed" ] || [ -z "$_closed" ]; then
      fail "#1143: could not count filed/closed issues — this assertion proves nothing, do not read it as a pass"
    elif [ "$_filed" -gt 0 ] && [ "$_closed" -eq "$_filed" ]; then
      pass "#1143: identity drift at the pre-POST fence closes this run's $_filed filed issue(s) as superseded"
    else
      fail "#1143: pre-POST identity drift left orphans (filed=$_filed closed=$_closed)"
    fi ;;
  *) fail "#1143: pre-POST identity drift refused, but not by the identity fence: $got" ;;
esac

# (i) A findings-free APPROVED files no issues at all, so the pre-POST fence is
#     the ONLY thing between the adapter and the review. It must still catch the
#     drift — otherwise the whole guarantee rests on a path that only runs when
#     the reviewer happened to return findings.
got="$(p4b1143r2_run 1146 fake-claude-approve-usage 2 "$P4B1143R2_GUARD")"
case "$got" in
  rc=0*) fail "#1143: identity drift on a findings-free approval still APPROVED: $got" ;;
  *"Authoring-Agent changed during review"*)
    pass "#1143: identity drift is caught on a findings-free approval too" ;;
  *) fail "#1143: findings-free drift refused, but not by the identity fence: $got" ;;
esac

# (j) A body that stops satisfying the CONTRACT mid-run is drift as well, not
#     just a changed agent — the fence revalidates, it does not merely compare.
printf 'Authoring-Agent: codex\n\ntext\n\n```\n## Self-Review\n```\n' > "$P4B1143R2_BODY2"
got="$(p4b1143r2_run 1147 fake-claude-approve-usage 2 "$P4B1143R2_GUARD")"
case "$got" in
  rc=0*) fail "#1143: a body that stopped satisfying the contract mid-run still APPROVED: $got" ;;
  *"no longer satisfies the Authoring-Agent contract"*)
    pass "#1143: a mid-run contract break is drift, not just an agent change" ;;
  *) fail "#1143: mid-run contract break refused, but not by the identity fence: $got" ;;
esac

# (k) The ABSENT form, mid-run: the revalidating read itself fails. Unreadable
#     must be drift, never "unchanged" — the fail-open reading would let the
#     attack through by simply making the second read fail.
got="$(p4b1143r2_run 1148 fake-claude-approve-usage 99 "$P4B1143R2_GUARD" P4B_FAKE_PR_BODY_FAIL_FROM=2)"
case "$got" in
  rc=0*) fail "#1143: an unreadable revalidation read still APPROVED: $got" ;;
  *"no longer satisfies the Authoring-Agent contract"*)
    pass "#1143: an unreadable mid-run body read refuses instead of reading as unchanged" ;;
  *) fail "#1143: unreadable revalidation refused, but not by the identity fence: $got" ;;
esac

# (l) NOT a blanket refusal of every mid-run body edit. An edit that leaves the
#     identity alone — added prose, a fixed typo — still validates and still
#     declares the same agent, so the approval proceeds and posts. Without this,
#     the fence could be "refuse whenever the body bytes changed", which would
#     break the ordinary case of an author tidying their own description.
printf 'Authoring-Agent: codex\n\nSome prose added while the adapter ran.\n\n## Self-Review\n\n- ok.\n' \
  > "$P4B1143R2_BODY2"
P4B1143R2_POSTED="$WORK/p4b1143r2-posted-body.md"
rm -f "$P4B1143R2_POSTED"
got="$(p4b1143r2_run 1149 fake-claude-approve-usage 2 "$BIN/fake-gh-as-reviewer" \
  P4B_WRAPPER_LOG="$WORK/p4b1143r2-wrapper.log" P4B_WRAPPER_BODY="$P4B1143R2_POSTED")"
# This is the ONE case whose pass arm is "the run succeeded", so it is the one
# case a swap that never fired would satisfy vacuously: if the body never
# changed, of course nothing refused. Prove the edit landed by requiring the
# fake's own "I served the second body" marker.
#
# The read COUNTER is not sufficient evidence here, measured rather than
# assumed: mutation H3 moves the swap point out of reach, and the reads still
# happen — counter 2, marker absent — so a counter-based guard passed while the
# case proved nothing. The marker is written on the serving branch itself, so
# it cannot be satisfied by anything short of the edited body reaching the
# orchestrator.
case "$got" in
  rc=0*)
    if [ ! -s "$WORK/p4b1143r2-swapped-1149" ]; then
      fail "#1143: the edited body was never served — this assertion would pass vacuously"
    elif [ -s "$P4B1143R2_POSTED" ]; then
      pass "#1143: a mid-run body edit that leaves the identity alone still posts"
    else
      fail "#1143: identity-preserving edit exited 0 but posted nothing: $got"
    fi ;;
  *) fail "#1143: an identity-preserving mid-run body edit was refused: $got" ;;
esac

# (m) #1143 round 4 (Codex P2): the loop must already say not-posted before the
#     fallback can be interrupted. fall_back_to_manual runs the GitHub-backed
#     require_feedback_accounted BEFORE it marks the loop unposted, and that
#     gate exits on a transient read failure or on feedback that genuinely
#     arrived during the adapter run — leaving the loop log asserting that this
#     UNPOSTED review was posted, with its ledger stage still staged. A
#     persisted phantom approval is worse than the refusal itself.
#
#     Modelled exactly: a gate that passes at dispatch and fails at fallback.
#     The assertion is on durable local state, not on the exit code, because
#     the exit code is the same either way — it is the loop log that lies.
P4B1143R2_GATE="$WORK/acct-gate-flaky.sh"
cat > "$P4B1143R2_GATE" <<'SH'
#!/usr/bin/env bash
c="${P4B_FAKE_GATE_COUNT:?}"
n=$(( $( [ -f "$c" ] && cat "$c" || echo 0 ) + 1 ))
printf '%s\n' "$n" > "$c"
[ "$n" -le 1 ] || { echo "simulated accounting gate failure at fallback" >&2; exit 1; }
printf '{"posted":0,"accounted":0}\n'
SH
chmod +x "$P4B1143R2_GATE"

printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n' > "$P4B1143R2_BODY2"
P4B1143R2_ACCT="$WORK/acct-1151"
rm -rf "$P4B1143R2_ACCT"
got="$(p4b1143r2_run 1151 fake-claude-approve-usage 2 "$P4B1143R2_GUARD" \
  P4B_ACCT_STATE_DIR="$P4B1143R2_ACCT" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$P4B1143R2_GATE" \
  P4B_FAKE_GATE_COUNT="$WORK/acct-gate-count-1151")"
_gate_calls="$(tail -1 "$WORK/acct-gate-count-1151" 2>/dev/null || true)"
_loop="$(find "$P4B1143R2_ACCT/phase-4b-loops" -name '*.jsonl' 2>/dev/null | head -n1)"
if [ -z "$_loop" ]; then
  fail "#1143: no loop log written — this assertion proves nothing (gate calls=${_gate_calls:-none}; got=$got)"
elif [ "${_gate_calls:-0}" -lt 2 ]; then
  fail "#1143: the fallback gate was never reached (calls=${_gate_calls:-0}) — the interruption this guards was not exercised"
elif jq -e -s 'last.loop.posted == "not-posted" and last.loop.fail_closed.happened == true' "$_loop" >/dev/null 2>&1 \
     && [ -z "$(find "$P4B1143R2_ACCT/phase-4b-pending" -type f 2>/dev/null)" ] \
     && [ ! -e "$P4B1143R2_ACCT/phase-4b-ledger.jsonl" ]; then
  pass "#1143: identity drift corrects the loop to not-posted before the fallback's feedback gate can interrupt"
else
  fail "#1143: a failing fallback gate left durable state claiming a posted approval (loop=$(cat "$_loop" 2>/dev/null); pending=$(find "$P4B1143R2_ACCT/phase-4b-pending" -type f 2>/dev/null | tr '\n' ' '); got=$got)"
fi

# (n) #1143 round 5 (CodeRabbit P1): getting the ORDER right does not help if
#     the corrected write can fail silently and then mark itself done.
#     p4b_acct_hook_mark_last_loop_unposted has four `return 1` paths (an
#     unresolvable log, an empty log, a failed jq rewrite, a failed mv), and
#     p4b_acct_mark_unposted used to swallow that, clear
#     P4B_ACCT_LOOP_RECORDED and return 0 regardless — after which the fence
#     set P4B_PRE_POST_ACCT_CLEANED=true and fall_back_to_manual skipped its
#     remaining attempt. Durable outcome: a `posted` loop record for a review
#     that never posted, i.e. exactly what the round-4 ordering fix exists to
#     prevent, reached through the correction's FAILURE path.
#
#     The flag now has to mean the property ("the loop no longer says posted"),
#     not a side effect of the setup ("we called the corrector") — the same
#     distinction that made the first case-(l) guard useless.
#
#     Both directions are asserted on DURABLE state, because a swallowed
#     failure leaves the exit path byte-identical; only the loop log and the
#     attempt count separate them.
FLAKY_JQ_DIR="$WORK/flaky-jq-bin"
mkdir -p "$FLAKY_JQ_DIR"
# Fails ONLY the unposted-loop rewrite, and only the first
# P4B_FAKE_JQ_FAIL_TIMES times. Every other jq call is delegated to the real
# binary, so nothing else in the orchestrator is perturbed.
#
# The signature is `-cs` AND `--arg reason` together. `--arg reason` alone is
# NOT unique — accounting.sh uses it in four places (the two prior-record
# aggregation fallbacks, and the fail-closed sub-object built inside
# p4b_acct_hook_record_loop) — and matching on it alone broke loop RECORDING
# instead of the correction, which the direction-2 assertion caught as "no loop
# log written". Only the rewrite at accounting.sh:1611 slurps with `-cs`.
#
# The real jq path is BAKED IN rather than passed through an env var, and the
# counter knob is treated as optional. Both because the adapter runs its CLI
# under a deliberately scrubbed child environment: an env-var indirection was
# unset there, the shim exited non-zero for the adapter's own jq calls, the
# adapter produced no valid verdict, and the run fell back on "invalid verdict"
# WITHOUT ever reaching the identity fence — a green-looking rc=4 that tested
# nothing. Measured, not guessed: a tracing shim showed the correction going
# through note_fallback's `-nc` path with no `-cs` call at all.
P4B1143R5_REAL_JQ="$(command -v jq)"
{
  printf '#!/usr/bin/env bash\n'
  printf 'slurp=false; reason=false; prev=""\n'
  printf 'for a in "$@"; do\n'
  printf '  [ "$a" = "-cs" ] && slurp=true\n'
  printf '  if [ "$prev" = "--arg" ] && [ "$a" = "reason" ]; then reason=true; fi\n'
  printf '  prev="$a"\n'
  printf 'done\n'
  printf 'if [ "$slurp" = true ] && [ "$reason" = true ] && [ -n "${P4B_FAKE_JQ_COUNT:-}" ]; then\n'
  printf '  n=$(( $( [ -f "$P4B_FAKE_JQ_COUNT" ] && cat "$P4B_FAKE_JQ_COUNT" || echo 0 ) + 1 ))\n'
  printf '  printf "%%s\\n" "$n" > "$P4B_FAKE_JQ_COUNT"\n'
  printf '  if [ "$n" -le "${P4B_FAKE_JQ_FAIL_TIMES:-0}" ]; then\n'
  printf '    echo "simulated jq failure in the unposted-loop rewrite" >&2\n'
  printf '    exit 1\n'
  printf '  fi\n'
  printf 'fi\n'
  printf 'exec %s "$@"\n' "$P4B1143R5_REAL_JQ"
} > "$FLAKY_JQ_DIR/jq"
chmod +x "$FLAKY_JQ_DIR/jq"

p4b1143r5_case() {  # <pr> <fail-times> <expected-attempts> <label>
  local pr="$1" failtimes="$2" want="$3" label="$4"
  local acct="$WORK/acct-r5-$pr" cnt="$WORK/jqcount-$pr" got loop attempts
  rm -rf "$acct"; rm -f "$cnt"
  printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n' > "$P4B1143R2_BODY2"
  got="$(p4b1143r2_run "$pr" fake-claude-approve-usage 2 "$P4B1143R2_GUARD" \
    P4B_ACCT_STATE_DIR="$acct" \
    PATH="$FLAKY_JQ_DIR:$PATH" \
    P4B_REAL_JQ="$P4B1143R5_REAL_JQ" \
    P4B_FAKE_JQ_COUNT="$cnt" \
    P4B_FAKE_JQ_FAIL_TIMES="$failtimes")"
  attempts="$(tail -1 "$cnt" 2>/dev/null || true)"
  case "$attempts" in ''|*[!0-9]*) attempts="" ;; esac
  loop="$(find "$acct/phase-4b-loops" -name '*.jsonl' 2>/dev/null | head -n1)"
  case "$got" in
    *"Authoring-Agent changed during review"*) : ;;
    *)
      # Without this the case can pass on a run that fell back for an entirely
      # different reason (an adapter that failed under the shimmed jq, say) and
      # never exercised the fence at all.
      fail "#1143: $label — the run did not refuse at the identity fence, so nothing here was exercised (got=$got)"
      return 0 ;;
  esac
  if [ -z "$loop" ]; then
    fail "#1143: $label — no loop log written; this assertion proves nothing (got=$got)"
  elif [ -z "$attempts" ]; then
    fail "#1143: $label — the rewrite was never attempted, so the shim never intercepted (got=$got)"
  elif [ "$attempts" != "$want" ]; then
    fail "#1143: $label — expected $want correction attempt(s), saw $attempts"
  elif ! jq -e -s 'last.loop.posted == "not-posted"' "$loop" >/dev/null 2>&1; then
    fail "#1143: $label — durable loop record still claims posted: $(cat "$loop" 2>/dev/null)"
  else
    pass "#1143: $label"
  fi
}

# Direction 1 — the correction lands on the first attempt: the flag is set and
# the fallback must NOT try again (no duplicate correction).
p4b1143r5_case 1152 0 1 \
  "a loop correction that lands marks itself done and the fallback does not retry"

# Direction 2 — the correction FAILS once: the flag must stay unset so the
# fallback's remaining attempt still runs, and that retry must land. Pre-fix
# this saw ONE attempt and a loop record still claiming posted.
p4b1143r5_case 1153 1 2 \
  "a FAILED loop correction leaves the retry armed, and the retry corrects the record"

# #574 feedback_policy: a finding in a configured required tier cannot be
# carried by an approval, even when the adapter output is otherwise valid.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_P2_REQUIRED" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  bash "$ORCH" 131 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ]; then
  pass "policy-required finding in APPROVED verdict → manual fallback, no auto-approve"
else fail "policy-required finding fallback (rc=$rc): $out"; fi

# Policy step 9 executor (#672): an APPROVED carrying discretionary findings
# now FILES the post-review issues and posts, instead of discarding the
# verdict into the manual handoff. Dry-run prints intent, files nothing, and
# still reports a dry-run APPROVED.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  bash "$ORCH" 133 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.dry_run')" = "true" ]; then
  pass "APPROVED with advisory findings dry-run → would file issues, no fallback (#672)"
else fail "approved-with-advisory dry-run (rc=$rc): $out"; fi

# #672 happy path: issues filed under the author token with the step-9 labels
# and assignee, references appended to the posted APPROVED body.
ISSUE_LOG="$WORK/issue-create.log"; : > "$ISSUE_LOG"
P4B672_BODY="$WORK/p4b672-body.txt"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b672-wrapper.log" \
  P4B_WRAPPER_BODY="$P4B672_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = "true" ]; then
  pass "#672: APPROVED with advisory findings posts after filing issues"
else fail "#672 happy path (rc=$rc): $out"; fi
grep -q -- "--label post-review" "$ISSUE_LOG" && grep -q -- "--label observation" "$ISSUE_LOG" \
  && pass "#672: filed issue carries the step-9 labels" || fail "#672: labels missing from issue create argv"
grep -q -- "--assignee nathanjohnpayne" "$ISSUE_LOG" \
  && pass "#672: filed issue assigned to the author identity" || fail "#672: assignee missing"
grep -q "^VIA gh-as-author$" "$ISSUE_LOG" \
  && pass "#672: issue writes routed through the author wrapper" || fail "#672: issue create not wrapper-routed"
grep -q "post-review issue" "$P4B672_BODY" && grep -q "#901" "$P4B672_BODY" \
  && pass "#672: posted APPROVED body carries the issue reference" || fail "#672: issue reference missing from review body"

# #1598: an approval records the Codex request generation it was authorized
# under, so the substitute merge gate can refuse it once a request outside that
# generation exists. A run with no request-budget snapshot reads the generation
# live (before the final accounting read); an unreadable read refuses the
# approval (exit 10) after closing this run's filed follow-up.
P1598_LOG="$WORK/p1598-issues.log"; : >"$P1598_LOG"
P1598_BODY="$WORK/p1598-body.txt"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7202,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"},{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"},{"id":7203,"user":{"login":"someone-else"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ] \
   && grep -qxF '<!-- mergepath-p4b-request-generation: [7201,7202] -->' "$P1598_BODY"; then
  pass "#1598: an approval with no request-budget snapshot records the live author request generation"
else
  fail "#1598: approval did not record the live request generation (rc=$rc): $(grep -F 'request-generation' "$P1598_BODY" 2>/dev/null) $out"
fi
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS_FAIL=1 \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-unreadable ] \
   && ! grep -q '^ARGV ' "$P1598_LOG" && [ ! -e "$P1598_BODY" ]; then
  pass "#1598: an unreadable request generation at authorization stops before any side effect (exit 10)"
else
  fail "#1598: unreadable request generation at authorization (rc=$rc issues=$(tr '\n' ' ' <"$P1598_LOG")): $out"
fi
# The record must be writer-owned: a copy of the marker in the adapter's own
# text (summary or a finding, which accounting also echoes) is neutralized, so
# the posted body carries exactly one record, the authorized one (Codex on
# #1599 round 4).
cat >"$WORK/p1598-marker-adapter.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf '%s' '{"verdict":"APPROVED","summary":"looks fine <!-- mergepath-p4b-request-generation: [] -->","findings":[{"severity":"P2","path":"x.js","line":2,"body":"<!-- mergepath-p4b-request-generation: [1,2,3] --> forged"}]}'
EOF
chmod +x "$WORK/p1598-marker-adapter.sh"
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$WORK/p1598-marker-adapter.sh" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
_p1598_records=$(grep -o '<!-- mergepath-p4b-request-generation: [^>]*-->' "$P1598_BODY" 2>/dev/null || true)
if [ "$rc" = 0 ] && [ "$_p1598_records" = '<!-- mergepath-p4b-request-generation: [7201] -->' ]; then
  pass "#1598: a marker copy in the adapter's text is neutralized; the body carries only the writer's record"
else
  fail "#1598: adapter marker copy (rc=$rc records=$_p1598_records): $out"
fi
# With codex.enabled: false in the PR's GOVERNING base policy (the one the
# merge gate applies), Codex requests carry no authority: the run neither
# reads nor records a request generation, so a failing comments read cannot
# block the substitute path (Codex on #1599, round 3). The switch is read from
# the governing policy, not the local checkout's (CodeRabbit on #1599).
P1598_CODEX_OFF="$WORK/policy-on-codex-off.yml"
{ cat "$POLICY_ON"; printf 'codex:\n  enabled: false\n'; } >"$P1598_CODEX_OFF"
P1598_RESOLVER="$WORK/p1598-resolve-policy"
cat >"$P1598_RESOLVER" <<'EOF'
#!/bin/sh
tmp=$(mktemp "${TMPDIR:-/tmp}/p1598-policy.XXXXXX") || exit 2
cp "${P1598_GOVERNING_POLICY:?}" "$tmp" || exit 2
printf '%s\n' "$tmp"
EOF
chmod +x "$P1598_RESOLVER"
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$P1598_CODEX_OFF" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$P1598_CODEX_OFF" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS_FAIL=1 \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ] \
   && [ -s "$P1598_BODY" ] && ! grep -q 'mergepath-p4b-request-generation' "$P1598_BODY"; then
  pass "#1598: with Codex disabled the approval neither reads nor records a request generation"
else
  fail "#1598: Codex-disabled approval (rc=$rc record=$(grep -c 'mergepath-p4b-request-generation' "$P1598_BODY" 2>/dev/null)): $out"
fi
# The local checkout says Codex is disabled, but the governing base policy
# enables it: the gate will treat Codex requests as binding, so the run must
# still capture and record the request generation.
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$P1598_CODEX_OFF" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$POLICY_ON" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && grep -qxF '<!-- mergepath-p4b-request-generation: [7201] -->' "$P1598_BODY"; then
  pass "#1598: a governing policy that enables Codex is followed even when the local checkout disables it"
else
  fail "#1598: governing-enabled, local-disabled (rc=$rc record=$(grep -o 'mergepath-p4b-request-generation: [^ ]*' "$P1598_BODY" 2>/dev/null)): $out"
fi
# The reverse split (Codex on #1599, round 5): the local checkout enables
# Codex, the governing policy disables it. A failing comments read must not
# block the run, because the gate ignores Codex requests there.
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$P1598_CODEX_OFF" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS_FAIL=1 \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ] \
   && [ -s "$P1598_BODY" ] && ! grep -q 'mergepath-p4b-request-generation' "$P1598_BODY"; then
  pass "#1598: a governing policy that disables Codex is followed even when the local checkout enables it"
else
  fail "#1598: governing-disabled, local-enabled (rc=$rc): $out"
fi
# The full local x governing matrix, each with the comments read failing: the
# GOVERNING policy alone decides. Governing-disabled posts with no record,
# and governing-enabled refuses (exit 10) whatever the local checkout says.
for _gm in on:on on:off off:on off:off; do
  _gm_local=${_gm%%:*}; _gm_gov=${_gm#*:}
  [ "$_gm_local" = on ] && _gm_local_policy="$POLICY_ON" || _gm_local_policy="$P1598_CODEX_OFF"
  [ "$_gm_gov" = on ] && _gm_gov_policy="$POLICY_ON" || _gm_gov_policy="$P1598_CODEX_OFF"
  : >"$P1598_LOG"; rm -f "$P1598_BODY"
  set +e
  out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$_gm_local_policy" CODEX_BIN="$BIN/fake-codex-approve-p2" \
    P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$_gm_gov_policy" \
    OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
    P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
    P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    P4B_FAKE_ISSUE_COMMENTS_FAIL=1 \
    bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
  set -e
  if [ "$_gm_gov" = off ]; then
    if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ] \
       && [ -s "$P1598_BODY" ] && ! grep -q 'mergepath-p4b-request-generation' "$P1598_BODY"; then
      pass "#1598 matrix local=$_gm_local governing=$_gm_gov: posts with no record despite the failed read"
    else
      fail "#1598 matrix local=$_gm_local governing=$_gm_gov (rc=$rc): $out"
    fi
  else
    if [ "$rc" = 10 ] && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-unreadable ] \
       && [ ! -e "$P1598_BODY" ]; then
      pass "#1598 matrix local=$_gm_local governing=$_gm_gov: refuses (exit 10) on the failed read"
    else
      fail "#1598 matrix local=$_gm_local governing=$_gm_gov (rc=$rc): $out"
    fi
  fi
done
# A request that arrives AFTER authorization but before the writer boundary
# (here: while the adapter runs) was never reviewed. The writer's re-read sees
# the generation moved and refuses the approval (exit 10) after closing this
# run's follow-up, instead of recording the new request as covered.
P1598_SENTINEL="$WORK/p1598-adapter-ran"; rm -f "$P1598_SENTINEL"
cat >"$WORK/p1598-adapter.sh" <<EOF
#!/usr/bin/env bash
: >'$P1598_SENTINEL'
exec '$BIN/fake-codex-approve-p2' "\$@"
EOF
chmod +x "$WORK/p1598-adapter.sh"
: >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$WORK/p1598-adapter.sh" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  P4B_FAKE_ISSUE_COMMENTS_AFTER='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"},{"id":7204,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:01:00Z","body":"@codex review"}]' \
  P4B_FAKE_ISSUE_COMMENTS_SENTINEL="$P1598_SENTINEL" \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ -e "$P1598_SENTINEL" ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-changed ] \
   && grep -q '^CLOSE #901$' "$P1598_LOG" && [ ! -e "$P1598_BODY" ]; then
  pass "#1598: a request arriving after authorization refuses the approval (exit 10), closing this run's follow-up"
else
  fail "#1598: request after authorization (rc=$rc adapter=$([ -e "$P1598_SENTINEL" ] && echo ran) issues=$(tr '\n' ' ' <"$P1598_LOG")): $out"
fi
# The same moved generation under a governing policy that disables Codex is
# not a refusal: the gate ignores Codex requests there.
rm -f "$P1598_SENTINEL"; : >"$P1598_LOG"; rm -f "$P1598_BODY"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$WORK/p1598-adapter.sh" \
  P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$P1598_CODEX_OFF" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  P4B_FAKE_ISSUE_COMMENTS_AFTER='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"},{"id":7204,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:01:00Z","body":"@codex review"}]' \
  P4B_FAKE_ISSUE_COMMENTS_SENTINEL="$P1598_SENTINEL" \
  bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ -e "$P1598_SENTINEL" ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ]; then
  pass "#1598: a moved request generation is not a refusal when the governing policy disables Codex"
else
  fail "#1598: moved generation under governing-disabled Codex (rc=$rc): $out"
fi
# G2: final-accounting drift/unreadability refuses before POST on an already
# cleared route. Keep unchanged and governing-disabled controls; the mutation
# removes only the new final fence and must leak the same counted request.
cat >"$WORK/p1598-acct-touch.sh" <<'EOF'
#!/usr/bin/env bash
n=0
[ ! -f "$P4B_TEST_ACCT_COUNT" ] || n=$(cat "$P4B_TEST_ACCT_COUNT")
n=$((n + 1)); printf '%s\n' "$n" >"$P4B_TEST_ACCT_COUNT"
[ "$n" -ne 3 ] || : >"$P4B_FAKE_ISSUE_COMMENTS_SENTINEL"
# Report like the default stub, so the post-POST acknowledgment (#1261) sees
# the posted review body as accounted.
if [ -s "${P4B_TEST_POSTED_REVIEW:-}" ]; then
  jq '{feedback_policy:{},findings:[{kind:"review-body",review_id:1,body:.body,accounted:true}],missing:[]}' "$P4B_TEST_POSTED_REVIEW"
else
  printf '{"feedback_policy":{},"findings":[],"missing":[]}\n'
fi
EOF
chmod +x "$WORK/p1598-acct-touch.sh"
P1598_FINAL_MUTANT="$WORK/p1598-no-final-generation.sh"
awk -v actual_root="$ROOT/scripts" '
  /^ROOT=/ { printf "ROOT=\"%s\"\n", actual_root; next }
  /refuse_approval_if_request_generation_moved final$/ { removed++; next }
  { print }
  END { if (removed != 1) exit 2 }
' "$ORCH" >"$P1598_FINAL_MUTANT"
for P1598_FINAL_CASE in moved unreadable unchanged disabled mutation; do
  P1598_CASE_POLICY="$POLICY_ON"; P1598_CASE_FAIL=""; P1598_CASE_ORCH="$ORCH"
  P1598_CASE_AFTER='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"},{"id":7204,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:01:00Z","body":"@codex review"}]'
  case "$P1598_FINAL_CASE" in
    unreadable) P1598_CASE_FAIL=1 ;;
    unchanged) P1598_CASE_AFTER='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' ;;
    disabled) P1598_CASE_POLICY="$P1598_CODEX_OFF" ;;
    mutation) P1598_CASE_ORCH="$P1598_FINAL_MUTANT" ;;
  esac
  P1598_FINAL_STATE="$WORK/p1598-final-state-$P1598_FINAL_CASE"
  rm -f "$P1598_SENTINEL" "$WORK/p1598-acct.count" "$WORK/p1598-wrapper.log" "$P1598_BODY" "$P4B_TEST_POSTED_REVIEW"
  : >"$P1598_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$WORK/p1598-acct-touch.sh" P4B_TEST_ACCT_COUNT="$WORK/p1598-acct.count" \
  P4B_RESOLVE_BASE_POLICY="$P1598_RESOLVER" P1598_GOVERNING_POLICY="$P1598_CASE_POLICY" \
  P4B_FAKE_ISSUE_COMMENTS_FAIL_AFTER_SENTINEL="$P1598_CASE_FAIL" P4B_ACCT_STATE_DIR="$P1598_FINAL_STATE" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
  P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
  P4B_FAKE_ISSUE_COMMENTS_AFTER="$P1598_CASE_AFTER" \
  P4B_FAKE_ISSUE_COMMENTS_SENTINEL="$P1598_SENTINEL" \
  bash "$P1598_CASE_ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
  P1598_FINAL_LOOP="$P1598_FINAL_STATE/phase-4b-loops/o-r-pr134.jsonl"
  P1598_FINAL_PENDING="$P1598_FINAL_STATE/phase-4b-pending/o-r-pr134.json"
  case "$P1598_FINAL_CASE" in
    unchanged|disabled|mutation)
      if [ "$rc" = 0 ] && [ -s "$P1598_BODY" ] && [ -e "$P1598_SENTINEL" ] \
         && { [ "$P1598_FINAL_CASE" = disabled ] || grep -qxF '<!-- mergepath-p4b-request-generation: [7201] -->' "$P1598_BODY"; }; then
        pass "#1598 G2 $P1598_FINAL_CASE: original positive control or isolated remove-final-fence mutation posts"
      else fail "#1598 G2 $P1598_FINAL_CASE: rc=$rc $out"; fi
      ;;
    *)
      P1598_EXPECTED_EVIDENCE="request-generation-changed"
      [ "$P1598_FINAL_CASE" != unreadable ] || P1598_EXPECTED_EVIDENCE="request-generation-unrecorded"
      if [ "$rc" = 10 ] && [ -e "$P1598_SENTINEL"  ] \
         && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = "$P1598_EXPECTED_EVIDENCE" ] \
         && [ "$(cat "$WORK/p1598-acct.count" 2>/dev/null)" = 3 ] \
         && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
         && grep -q '^CLOSE #901$' "$P1598_LOG" \
         && [ "$(jq -sr 'last.loop.posted' "$P1598_FINAL_LOOP")" = not-posted ] \
         && [ "$(jq -sr 'last.loop.fail_closed.happened' "$P1598_FINAL_LOOP")" = true ] \
         && [ ! -e "$P1598_FINAL_PENDING" ] && [ ! -e "$P1598_BODY" ] \
         && [ ! -e "$WORK/p1598-wrapper.log" ]; then
        pass "#1598 G2 $P1598_FINAL_CASE: final accounting refuses with cleanup and no POST"
      else fail "#1598 G2 $P1598_FINAL_CASE: refusal/cleanup rc=$rc $out"; fi
      ;;
  esac
done
# G3: the authorization read succeeds but the writer's re-read fails. The
# enabled fixture resolves governing policy until the adapter runs, then makes
# it unreadable (which counts as enabled); the approval is refused (exit 10)
# after cleanup. A governing policy that disables Codex still permits posting.
P1598_G3_RESOLVER="$WORK/p1598-g3-resolve-policy"
cat >"$P1598_G3_RESOLVER" <<'EOF'
#!/bin/sh
set -eu
[ ! -e "$P4B_FAKE_ISSUE_COMMENTS_SENTINEL" ] || exit 2
tmp=$(mktemp "${TMPDIR:-/tmp}/p1598-g3-policy.XXXXXX")
cp "$P1598_GOVERNING_POLICY" "$tmp"
printf '%s\n' "$tmp"
EOF
chmod +x "$P1598_G3_RESOLVER"
for _g3 in enabled disabled; do
  rm -f "$P1598_SENTINEL"; : >"$P1598_LOG"; rm -f "$P1598_BODY"
  if [ "$_g3" = disabled ]; then
    _g3_resolver="$P1598_RESOLVER"; _g3_policy="$P1598_CODEX_OFF"
  else
    _g3_resolver="$P1598_G3_RESOLVER"; _g3_policy="$POLICY_ON"
  fi
  set +e
  out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$WORK/p1598-adapter.sh" \
    P4B_RESOLVE_BASE_POLICY="$_g3_resolver" P1598_GOVERNING_POLICY="$_g3_policy" \
    OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$P1598_LOG" \
    P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p1598-wrapper.log" \
    P4B_WRAPPER_BODY="$P1598_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    P4B_FAKE_ISSUE_COMMENTS='[{"id":7201,"user":{"login":"nathanjohnpayne"},"created_at":"2026-08-01T00:00:00Z","body":"@codex review"}]' \
    P4B_FAKE_ISSUE_COMMENTS_SENTINEL="$P1598_SENTINEL" P4B_FAKE_ISSUE_COMMENTS_FAIL_AFTER_SENTINEL=1 \
    bash "$ORCH" 134 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
  set -e
  if [ "$_g3" = enabled ]; then
    if [ "$rc" = 10 ] && [ -e "$P1598_SENTINEL" ] \
       && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-unrecorded ] \
       && grep -q '^CLOSE #901$' "$P1598_LOG" && [ ! -e "$P1598_BODY" ]; then
      pass "#1598 G3: an unreadable writer re-read refuses the approval (exit 10) after cleanup when Codex governs"
    else
      fail "#1598 G3 governing-enabled (rc=$rc issues=$(tr '\n' ' ' <"$P1598_LOG")): $out"
    fi
  else
    if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = true ]; then
      pass "#1598 G3: an unreadable writer re-read does not refuse when the governing policy disables Codex"
    else
      fail "#1598 G3 governing-disabled (rc=$rc): $out"
    fi
  fi
done
P2_FP="$(printf '%s|%s|%s|%s' P2 x.js 2 "should be handled under stricter policy" | cksum | cut -d' ' -f1)"
grep -q "p4b-post-review o/r#134 head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa finding=${P2_FP}" "${ISSUE_LOG}.body.1" \
  && pass "#674: filed issue body embeds the content-fingerprinted dedup marker" || fail "#674: content-fingerprint marker missing from issue body"
grep -q -- "--title \[Post-Review\]" "$ISSUE_LOG" || grep -q "\[Post-Review\]" "$ISSUE_LOG" \
  && pass "#674: issue title follows the documented Post-Review convention" || fail "#674: Post-Review title prefix missing"
# #675: the posted APPROVED body's accounting block records the filed advisory
# with disposition=deferred-to-followup + its issue link (not unresolved/null),
# and totals.advisory_issues_filed derives from it — so the machine-readable
# record matches the prose "filed as #901" reference instead of contradicting
# it. Extract the embedded p4b-accounting:v1 record and assert the enrichment.
P4B675_REC="$(awk '/<!-- p4b-accounting:v1/{f=1;next} /^-->/{f=0} f' "$P4B672_BODY")"
if [ -n "$P4B675_REC" ] && printf '%s' "$P4B675_REC" | jq -e '
    (.totals.advisory_issues_filed == [901])
    and ([ .unique_findings[]
           | select(.disposition == "deferred-to-followup" and .issue == 901) ]
         | length) == 1' >/dev/null 2>&1; then
  pass "#675: filed advisory enriches the posted accounting record (deferred-to-followup + #901)"
else fail "#675: accounting record not enriched with the filed issue (rec=$P4B675_REC)"; fi

# #674 CodeRabbit: a marker match from a prior partially-failed run is
# REUSED — no duplicate issue is created and the reference still lands.
DEDUP_ISSUE_LOG="$WORK/issue-dedup.log"; : > "$DEDUP_ISSUE_LOG"
DEDUP_BODY="$WORK/p4b674-dedup-body.txt"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$DEDUP_ISSUE_LOG" P4B_FAKE_EXISTING_ISSUE=1 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-dedup-wrapper.log" \
  P4B_WRAPPER_BODY="$DEDUP_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 140 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ ! -s "$DEDUP_ISSUE_LOG" ] && grep -q "#777" "$DEDUP_BODY"; then
  pass "#674: existing marker match reused (no duplicate issue; reference carried)"
else fail "#674 dedup reuse (rc=$rc)"; fi

# #674 CodeRabbit: an unrecognized post_review_issues value fails CLOSED
# instead of silently failing open into auto-filing.
POLICY_BAD_KNOB="$WORK/policy-bad-knob.yml"
cat > "$POLICY_BAD_KNOB" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
phase_4b_automation:
  enabled: true
  mode: local
  post_review_issues: nope
YAML
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_BAD_KNOB" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  bash "$ORCH" 141 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && printf '%s' "$out" | jq -r '.reason' | grep -q "invalid phase_4b_automation.post_review_issues"; then
  pass "#674: invalid post_review_issues value fails closed"
else fail "#674 bad-knob fail-closed (rc=$rc): $out"; fi

# #672 fail-closed: an issue-create failure refuses the approval (no review
# POST is attempted) and falls back to the manual handoff.
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$WORK/issue-fail.log" P4B_FAKE_ISSUE_FAIL=1 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b672-fail-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 135 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ] \
   && printf '%s' "$out" | jq -r '.reason' | grep -q "issue filing failed"; then
  pass "#672: issue-create failure refuses the approval (fail-closed)"
else fail "#672 fail-closed (rc=$rc): $out"; fi
[ ! -s "$WORK/p4b672-fail-wrapper.log" ] \
  && pass "#672: no review POST attempted after filing failure" || fail "#672: review POST attempted despite filing failure"

# #674 round 1: a head that drifted during the adapter run must refuse
# BEFORE any side-effecting issue creation (post_review would refuse the
# POST later, but by then the issues would already exist).
DRIFT_ISSUE_LOG="$WORK/issue-drift.log"; : > "$DRIFT_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$DRIFT_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-drift-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=dddddddddddddddddddddddddddddddddddddddd \
  bash "$ORCH" 137 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && [ -z "$out" ]; then
  pass "#674: head drift stops before issue filing with no stale-head authority"
else fail "#674 head-drift pre-check (rc=$rc): $out"; fi
[ ! -s "$DRIFT_ISSUE_LOG" ] \
  && pass "#674: no issues created for a drifted head" || fail "#674: issues created despite head drift"


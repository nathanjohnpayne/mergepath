# shellcheck shell=bash
# tests/phase_4b_automation/13-feedback-accounting.sh: part 13 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 8731-9517 follow; concatenated bodies equal the unsplit suite (#3032) ---
# #1581: feedback that becomes unaccounted while the adapter runs refuses the
# approval at the writer boundary (the 2nd accounting call, after the one
# before dispatch): exit 7, adapter ran, nothing posted.
_acct_count="$WORK/acct-late.count"
cat >"$WORK/acct-late.sh" <<'EOF'
#!/usr/bin/env bash
n=0
[ ! -f "$P4B_TEST_ACCT_COUNT" ] || n=$(cat "$P4B_TEST_ACCT_COUNT")
n=$((n + 1)); printf '%s\n' "$n" >"$P4B_TEST_ACCT_COUNT"
if [ "$n" -ge "${P4B_TEST_ACCT_FAIL_AT:-999}" ]; then
  printf '{"feedback_policy":{},"findings":[],"missing":[{"kind":"inline","finding_id":1}]}\n'
  exit 1
fi
printf '{"feedback_policy":{},"findings":[],"missing":[]}\n'
EOF
chmod +x "$WORK/acct-late.sh"
# Call 2 is the writer-boundary read before the final authority fence; call 3
# is the read after it, so a finding that lands during the final (slow) Codex
# ledger rebuild still refuses the approval (#1584 Phase 4b P1).
for _acct_at in 2 3; do
  # shellcheck disable=SC2154 # p4b-split: _ceiling_adapter set in 12-rate-limit-codex-arm.sh
  rm -f "$_acct_count" "$_ceiling_adapter"
  : >"$HANDOFF_LOG"
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  set +e
  # shellcheck disable=SC2154 # p4b-split: _p4a_head set in 09-barrier-machinery.sh
  out="$(P4B_TEST_LEDGER_MODE=clear MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$WORK/acct-late.sh" \
    P4B_TEST_ACCT_COUNT="$_acct_count" P4B_TEST_ACCT_FAIL_AT="$_acct_at" \
    MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-stop.yml" CODEX_BIN="$BIN/fake-codex-ceiling-approve" \
    P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
    P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
    P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" PATH="$WORK/barrier-bin:$PATH" \
    bash "$ORCH" 7 --repo owner/repo --author claude --head "$_p4a_head" --diff-file "$DIFF" 2>"$WORK/acct-late.err" </dev/null)"; rc=$?
  set -e
  if [ "$rc" = 7 ] && [ -s "$_ceiling_adapter" ] && [ ! -s "$HANDOFF_LOG" ] \
     && [ "$(cat "$_acct_count")" = "$_acct_at" ] \
     && ! grep -q 'REGRESSION: reviewer wrapper invoked' "$WORK/acct-late.err"; then
    pass "#1581: feedback unaccounted at accounting call $_acct_at (after the adapter ran) refuses the approval with exit 7, nothing posted"
  else
    fail "#1581: late feedback at accounting call $_acct_at (rc=$rc calls=$(cat "$_acct_count" 2>/dev/null) adapter=$(cat "$_ceiling_adapter" 2>/dev/null)): $(tail -4 "$WORK/acct-late.err")"
  fi
done

# A pre-side-effect hold must leave NO accounting trace. Evaluate the full
# barrier once before the adapter, then revalidate only a timeout-derived Codex
# waiver immediately afterward. A second targeted recheck belongs immediately
# before the final live-head fence and review POST; it owns explicit cleanup
# for the accounting/issues that necessarily precede it. Neither targeted read
# re-probes CodeRabbit.
# The ordering must be anchored on the CALL SITE, not on the helper reference
# inside run_same_head_barrier's definition (CodeRabbit on #842). That
# definition sits near the top of the file, so its line number is below the
# loop record no matter where the barrier is actually invoked — an ordering
# assertion anchored there passes even after someone moves the call after
# p4b_acct_hook_record_loop, which is precisely the regression this guards.
# Matched on the trailing quote, not a line anchor: the call is indented inside
# the dry-run guard, and `run_same_head_barrier(` is the definition.
n_eval="$(grep -c 'p4b_same_head_barrier ' "$ORCH" || true)"
n_call="$(grep -c 'run_same_head_barrier "' "$ORCH" || true)"
_n_timeout_recheck="$(grep -c '^  revalidate_phase4a_timeout_generation ' "$ORCH" || true)"
_full_barrier_line="$(grep -n 'run_same_head_barrier "pre-adapter"' "$ORCH" | cut -d: -f1)"
_cap_guard_line="$(grep -n 'run_same_head_barrier "pre-fallback" cap-only' "$ORCH" | cut -d: -f1)"
_missing_adapter_line="$(grep -n 'fall_back_to_manual "no adapter for reviewer' "$ORCH" | cut -d: -f1)"
_adapter_line="$(grep -n 'VERDICT_JSON="$(p4b_run_with_timeout ' "$ORCH" | cut -d: -f1)"
_budget_post_adapter_line="$(grep -n '^  revalidate_codex_request_budget_authority post-adapter$' "$ORCH" | cut -d: -f1)"
_adapter_rc_line="$(grep -n '^if \[ "\$ADAPTER_RC" -ne 0 \]; then$' "$ORCH" | cut -d: -f1)"
_validate_line="$(grep -n '^if ! p4b_validate_verdict ' "$ORCH" | cut -d: -f1)"
_post_adapter_line="$(grep -n '^  revalidate_phase4a_timeout_generation post-adapter$' "$ORCH" | cut -d: -f1)"
_issue_line="$(grep -n '^[[:space:]]*_pri_out="$(p4b_file_post_review_issues ' "$ORCH" | cut -d: -f1)"
_first_loop_line="$(grep -n '^[[:space:]]*if p4b_acct_hook_record_loop ' "$ORCH" | head -1 | cut -d: -f1)"
_budget_fallback_line="$(grep -n '^  revalidate_codex_request_budget_authority pre-post$' "$ORCH" | head -1 | cut -d: -f1)"
_feedback_fallback_line="$(grep -n '^  require_feedback_accounted$' "$ORCH" | head -1 | cut -d: -f1)"
_fallback_accounting_line="$(grep -n '^[[:space:]]*p4b_acct_hook_note_fallback ' "$ORCH" | head -1 | cut -d: -f1)"
_budget_fallback_final_line="$(grep -n '^  revalidate_codex_request_budget_authority pre-post$' "$ORCH" | sed -n '2p' | cut -d: -f1)"
_handoff_capture_line="$(grep -n '^[[:space:]]*handoff_output=$(PHASE_4B_REVIEWER_IDENTITY=' "$ORCH" | cut -d: -f1)"
_fallback_warn_line="$(grep -n '^  p4b_warn "falling back to the manual Phase 4b handoff:' "$ORCH" | cut -d: -f1)"
_handoff_case_line="$(grep -n '^    case "\$handoff_rc" in$' "$ORCH" | cut -d: -f1)"
_fallback_json_line="$(grep -n '^  printf .*| jq -s --argjson pr "\$PR" --arg repo "\$REPO" --arg head ' "$ORCH" | sed -n '1p' | cut -d: -f1)"
_budget_pre_post_line="$(grep -n '^  revalidate_codex_request_budget_authority pre-post$' "$ORCH" | tail -1 | cut -d: -f1)"
_budget_pre_post_early_line="$(grep -n '^  revalidate_codex_request_budget_authority pre-post$' "$ORCH" | sed -n '3p' | cut -d: -f1)"
_pre_post_line="$(grep -n '^  revalidate_phase4a_timeout_generation pre-post$' "$ORCH" | cut -d: -f1)"
_live_head_line="$(grep -n '^  live_head="$(gh_api_scalar --shape sha "live PR head for ' "$ORCH" | tail -1 | cut -d: -f1)"
_base_fence_line="$(grep -n '^  if ! revalidate_expected_base pre-post; then$' "$ORCH" | cut -d: -f1)"
_payload_line="$(grep -n '^  payload_file="$(mktemp ' "$ORCH" | cut -d: -f1)"
if [ "$n_eval" = "1" ] && [ "$n_call" = "2" ] && [ "$_n_timeout_recheck" = "2" ] \
   && [ "$_cap_guard_line" -lt "$_missing_adapter_line" ] \
   && [ "$_full_barrier_line" -lt "$_adapter_line" ] \
   && [ "$_adapter_line" -lt "$_budget_post_adapter_line" ] \
   && [ "$_budget_post_adapter_line" -lt "$_adapter_rc_line" ] \
   && [ "$_adapter_rc_line" -lt "$_validate_line" ] \
   && [ "$_validate_line" -lt "$_post_adapter_line" ] \
   && [ "$_post_adapter_line" -lt "$_issue_line" ] \
   && [ "$_post_adapter_line" -lt "$_first_loop_line" ] \
   && [ "$_budget_fallback_line" -lt "$_feedback_fallback_line" ] \
   && [ "$_feedback_fallback_line" -lt "$_fallback_accounting_line" ] \
   && [ "$_fallback_accounting_line" -lt "$_handoff_capture_line" ] \
   && [ "$_handoff_capture_line" -lt "$_budget_fallback_final_line" ] \
   && [ "$_budget_fallback_final_line" -lt "$_fallback_warn_line" ] \
   && [ "$_fallback_warn_line" -lt "$_handoff_case_line" ] \
   && [ "$_handoff_case_line" -lt "$_fallback_json_line" ] \
   && [ "$_issue_line" -lt "$_budget_pre_post_early_line" ] \
   && [ "$_first_loop_line" -lt "$_budget_pre_post_early_line" ] \
   && [ "$_budget_pre_post_early_line" -lt "$_pre_post_line" ] \
   && [ "$_issue_line" -lt "$_pre_post_line" ] \
   && [ "$_first_loop_line" -lt "$_pre_post_line" ] \
   && [ "$_pre_post_line" -lt "$_live_head_line" ] \
   && [ "$_live_head_line" -lt "$_base_fence_line" ] \
   && [ "$_base_fence_line" -lt "$_budget_pre_post_line" ] \
   && [ "$_budget_pre_post_line" -lt "$_payload_line" ] \
   && [ "$_live_head_line" -lt "$_payload_line" ]; then
  pass "#814/#1085/#1305: full barrier precedes the adapter; targeted authority reads fence adapter exits, fallback, side effects, and review POST"
else
  fail "#814/#1085/#1305: barrier/recheck ordering drifted (barrier=$_full_barrier_line adapter=$_adapter_line budget-post=$_budget_post_adapter_line rc=$_adapter_rc_line validate=$_validate_line timeout-post=$_post_adapter_line fallback-budget=$_budget_fallback_line fallback-feedback=$_feedback_fallback_line fallback-accounting=$_fallback_accounting_line handoff-capture=$_handoff_capture_line fallback-final=$_budget_fallback_final_line fallback-warn=$_fallback_warn_line handoff-case=$_handoff_case_line fallback-json=$_fallback_json_line issue=$_issue_line loop=$_first_loop_line budget-prepost-early=$_budget_pre_post_early_line timeout-prepost=$_pre_post_line live-head=$_live_head_line base=$_base_fence_line budget-prepost-final=$_budget_pre_post_line payload=$_payload_line; evals=$n_eval calls=$n_call rechecks=$_n_timeout_recheck)"
fi

# Behavioral form of the adapter-window race. The first timeline read carries
# a valid timeout for trigger A, so the pre-adapter barrier opens. The second
# read happens after the adapter and adds trigger B without changing HEAD. The
# obsolete timeout must hold with exit 6 before the reviewer wrapper can post.
_race_head=cccccccccccccccccccccccccccccccccccccccc
_race_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_race_head trigger_comment_id=4101 -->"
_race_before="$WORK/race-comments-before.json"
_race_after="$WORK/race-comments-after.json"
_race_count="$WORK/race-comments-count"
_race_wrapper="$WORK/race-wrapper.log"
_race_adapter="$WORK/race-adapter.log"
jq -cn --arg who nathanjohnpayne --arg marker "$_race_marker" '
  [{id:4101,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:00:00Z"},
   {id:4102,user:{login:$who},body:$marker,created_at:"2026-08-30T00:15:00Z"}]' >"$_race_before"
jq -c --arg who nathanjohnpayne \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]' \
  "$_race_before" >"$_race_after"
cat >"$WORK/stub-race-coderabbit.sh" <<EOF
#!/bin/sh
printf '%s' '{"head_sha":"$_race_head","probe":{"mode":true,"observed":"terminal"}}'
EOF
chmod +x "$WORK/stub-race-coderabbit.sh"
cat >"$BIN/fake-codex-race-approve-p2" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'adapter-ran\n' >"$_race_adapter"
printf '%s' '{"verdict":"APPROVED","summary":"advisory only","findings":[{"severity":"P2","path":"x.js","line":2,"body":"race-window advisory"}]}'
EOF
chmod +x "$BIN/fake-codex-race-approve-p2"
rm -f "$_race_count" "$_race_wrapper" "$_race_adapter"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_CODERABBIT_WAIT="$WORK/stub-race-coderabbit.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_WRAPPER_LOG="$_race_wrapper" P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_race_before" P4B_FAKE_COMMENTS_AFTER="$_race_after" \
  P4B_FAKE_COMMENTS_COUNT="$_race_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=2 \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
# Read 1 is the barrier and read 2 the request-generation capture at
# authorization (#1598); the trigger lands after it, in the adapter window.
if [ "$rc" = 6 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = superseded ] \
   && [ "$(cat "$_race_count" 2>/dev/null)" = 3 ] \
   && grep -q '^adapter-ran$' "$_race_adapter" \
   && [ ! -e "$_race_wrapper" ]; then
  pass "#1085: a proven adapter-window Codex trigger retracts the old timeout before the first approval-side effect"
else
  fail "#1085: adapter-window trigger race did not hold safely (rc=$rc reads=$(cat "$_race_count" 2>/dev/null || true) adapter=$(cat "$_race_adapter" 2>/dev/null || true) wrapper=$(test -e "$_race_wrapper" && cat "$_race_wrapper" || true)): $out"
fi

# A second race lands after the post-adapter read, while step-9 filing and
# accounting are in progress. The final pre-POST read must still refuse the
# obsolete waiver, close this run's issue, correct the provisional loop to
# not-posted/fail-closed, discard its staged ledger record, and never invoke
# the reviewer wrapper.
_race_issue_log="$WORK/race-late-issue.log"
_race_acct="$WORK/race-late-acct"
_race_loop="$_race_acct/phase-4b-loops/o-r-pr131.jsonl"
_race_pending="$_race_acct/phase-4b-pending/o-r-pr131.json"
rm -rf "$_race_acct"
rm -f "$_race_count" "$_race_wrapper" "$_race_adapter" "$_race_issue_log" "$_race_issue_log.headreads"
: >"$_race_issue_log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_CODERABBIT_WAIT="$WORK/stub-race-coderabbit.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-rev-guard.sh" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_WRAPPER_LOG="$_race_wrapper" P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_race_before" P4B_FAKE_COMMENTS_AFTER="$_race_after" \
  P4B_FAKE_COMMENTS_COUNT="$_race_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=3 \
  P4B_ISSUE_LOG="$_race_issue_log" P4B_ACCT_STATE_DIR="$_race_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 6 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = superseded ] \
   && [ "$(cat "$_race_count" 2>/dev/null)" = 4 ] \
   && grep -q '^adapter-ran$' "$_race_adapter" \
   && grep -q '^ARGV ' "$_race_issue_log" \
   && grep -q '^CLOSE #901$' "$_race_issue_log" \
   && [ "$(jq -sr 'last.loop.posted' "$_race_loop" 2>/dev/null)" = "not-posted" ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_race_loop" 2>/dev/null)" = "true" ] \
   && [ ! -e "$_race_pending" ] \
   && [ ! -e "$_race_wrapper" ]; then
  pass "#1085: a pre-POST trigger retracts the old timeout and cleans filed issues plus provisional accounting before holding"
else
  fail "#1085: pre-POST trigger race did not cleanly hold (rc=$rc reads=$(cat "$_race_count" 2>/dev/null || true) issue-log=$(tr '\n' ' ' <"$_race_issue_log" 2>/dev/null || true) loop=$(cat "$_race_loop" 2>/dev/null || true) wrapper=$(test -e "$_race_wrapper" && cat "$_race_wrapper" || true)): $out"
fi

# #1598 on the Phase 4a timeout route (no request-budget snapshot): a request
# that lands AFTER the timeout's last recheck (read 4) but before the writer's
# generation verification (read 5) was never reviewed. It must not be recorded
# as covered: the writer sees the generation moved since authorization (read 2)
# and refuses the approval (exit 10), closing this run's follow-up, correcting
# the provisional loop and never invoking the reviewer wrapper. Without a new
# request the same run reaches the reviewer wrapper.
for _tr_case in moved unchanged; do
  case "$_tr_case" in
    moved) _tr_switch=4; _tr_reviewer="$WORK/stub-rev-guard.sh" ;;
    *) _tr_switch=99; _tr_reviewer="$BIN/fake-gh-as-reviewer" ;;
  esac
  _tr_body="$WORK/timeout-record-body.txt"; rm -f "$_tr_body"
  rm -rf "$_race_acct"
  rm -f "$_race_count" "$_race_wrapper" "$_race_adapter" "$_race_issue_log" "$_race_issue_log.headreads"
  : >"$_race_issue_log"
  set +e
  out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
    CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
    P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
    P4B_CODERABBIT_WAIT="$WORK/stub-race-coderabbit.sh" \
    P4B_GH_AS_REVIEWER="$_tr_reviewer" P4B_WRAPPER_BODY="$_tr_body" \
    P4B_TEST_POSTED_REVIEW="$WORK/timeout-record-posted.json" P4B_FAKE_CREATED_REVIEW_HEAD="$_race_head" \
    P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
    P4B_WRAPPER_LOG="$_race_wrapper" P4B_FAKE_LIVE_HEAD="$_race_head" \
    P4B_FAKE_COMMENTS_BEFORE="$_race_before" P4B_FAKE_COMMENTS_AFTER="$_race_after" \
    P4B_FAKE_COMMENTS_COUNT="$_race_count" P4B_FAKE_COMMENTS_SWITCH_AFTER="$_tr_switch" \
    P4B_ISSUE_LOG="$_race_issue_log" P4B_ACCT_STATE_DIR="$_race_acct" \
    bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
  set -e
  _tr_diag="rc=$rc reads=$(cat "$_race_count" 2>/dev/null || true) issue-log=$(tr '\n' ' ' <"$_race_issue_log" 2>/dev/null || true) wrapper=$(test -e "$_race_wrapper" && echo invoked || true)"
  if [ "$_tr_case" = unchanged ]; then
    if [ "$(cat "$_race_count" 2>/dev/null)" = 6 ] && grep -q '^adapter-ran$' "$_race_adapter" && [ -e "$_race_wrapper" ] \
       && grep -qxF '<!-- mergepath-p4b-request-generation: [4101] -->' "$_tr_body"; then
      pass "#1598: on the timeout route an unchanged request generation reaches the review POST, recording [4101]"
    else
      fail "#1598: timeout-route control did not reach the review POST ($_tr_diag): $out"
    fi
    continue
  fi
  if [ "$rc" = 10 ] \
     && [ "$(printf '%s' "$out" | jq -r '.barrier.codex_evidence')" = request-generation-changed ] \
     && [ "$(cat "$_race_count" 2>/dev/null)" = 5 ] \
     && grep -q '^adapter-ran$' "$_race_adapter" \
     && grep -q '^ARGV ' "$_race_issue_log" \
     && grep -q '^CLOSE #901$' "$_race_issue_log" \
     && [ "$(jq -sr 'last.loop.posted' "$_race_loop" 2>/dev/null)" = "not-posted" ] \
     && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_race_loop" 2>/dev/null)" = "true" ] \
     && [ ! -e "$_race_pending" ] \
     && [ ! -e "$_race_wrapper" ]; then
    pass "#1598: on the timeout route a request after the last timeout recheck is refused, never recorded as covered"
  else
    fail "#1598: timeout-route request after authorization ($_tr_diag): $out"
  fi
done
# G1: the timeout route must observe a counted request arriving during the
# third accounting call and refuse with cleanup before the reviewer wrapper.
cat >"$WORK/acct-timeout-final.sh" <<'EOF'
#!/usr/bin/env bash
n=0
[ ! -f "$P4B_TEST_ACCT_COUNT" ] || n=$(cat "$P4B_TEST_ACCT_COUNT")
n=$((n + 1)); printf '%s\n' "$n" >"$P4B_TEST_ACCT_COUNT"
[ "$n" -ne 3 ] || printf '99\n' >"$P4B_FAKE_COMMENTS_COUNT"
# Report like the default stub, so the post-POST acknowledgment (#1261) sees
# the posted review body as accounted.
if [ -s "${P4B_TEST_POSTED_REVIEW:-}" ]; then
  jq '{feedback_policy:{},findings:[{kind:"review-body",review_id:1,body:.body,accounted:true}],missing:[]}' "$P4B_TEST_POSTED_REVIEW"
else
  printf '{"feedback_policy":{},"findings":[],"missing":[]}\n'
fi
EOF
chmod +x "$WORK/acct-timeout-final.sh"
_g1_body="$WORK/timeout-final-body.txt"; _g1_acct_count="$WORK/timeout-final-acct.count"
rm -rf "$_race_acct"
rm -f "$_race_count" "$_race_wrapper" "$_race_adapter" "$_race_issue_log" "$_race_issue_log.headreads" "$_g1_body" "$_g1_acct_count"
: >"$_race_issue_log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$WORK/acct-timeout-final.sh" P4B_TEST_ACCT_COUNT="$_g1_acct_count" \
  CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-notyet.sh" \
  P4B_CODERABBIT_WAIT="$WORK/stub-race-coderabbit.sh" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_WRAPPER_BODY="$_g1_body" \
  P4B_TEST_POSTED_REVIEW="$WORK/timeout-final-posted.json" P4B_FAKE_CREATED_REVIEW_HEAD="$_race_head" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_WRAPPER_LOG="$_race_wrapper" P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_race_before" P4B_FAKE_COMMENTS_AFTER="$_race_after" \
  P4B_FAKE_COMMENTS_COUNT="$_race_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=6 \
  P4B_ISSUE_LOG="$_race_issue_log" P4B_ACCT_STATE_DIR="$_race_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] && [ ! -e "$_race_wrapper" ] && [ ! -e "$_g1_body" ] \
   && [ "$(cat "$_g1_acct_count" 2>/dev/null)" = 3 ] \
   && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = false ] \
   && grep -q '^CLOSE #901$' "$_race_issue_log" \
   && [ "$(jq -sr 'last.loop.posted' "$_race_loop")" = not-posted ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_race_loop")" = true ] \
   && [ ! -e "$_race_pending" ]; then
  pass "#1598 G1: timeout final-accounting request refuses with cleanup and no POST"
else
  fail "#1598 G1: timeout final-accounting refusal (rc=$rc acct=$(cat "$_g1_acct_count" 2>/dev/null)): $out"
fi

# #1305/#1474: an account-blocked Codex with budget remaining may dispatch the
# adapter, but that below-cap snapshot is not permanent authority. A final
# allowed request arriving during the adapter window invalidates approval and
# manual-fallback exits without changing HEAD. Changed authority evidence uses
# exit 10; a clean rerun observes the request and enters the ordinary bounded
# final-request wait.
cat >"$WORK/policy-cap-adapter-race.yml" <<'EOF'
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
  max_wait_seconds: 100
codex:
  enabled: true
  max_review_rounds: 1
  reaction_freshness_window_seconds: 1800
EOF
cat >"$WORK/stub-cx-blocked.sh" <<'EOF'
#!/bin/sh
exit 2
EOF
cat >"$WORK/stub-budget-reviewer-guard.sh" <<'EOF'
#!/bin/sh
printf 'invoked\n' >"$P4B_BUDGET_REVIEWER_LOG"
exit 9
EOF
mkdir -p "$WORK/budget-bin"
cat >"$WORK/budget-bin/gh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = api ] && [ "\${2:-}" = repos/o/r/pulls/131 ]; then
  for a in "\$@"; do
    case "\$a" in
      *'{head_sha:.head.sha'*)
        if [ -n "\${P4B_FAKE_TUPLE_FILE:-}" ] && [ -r "\$P4B_FAKE_TUPLE_FILE" ]; then
          cat "\$P4B_FAKE_TUPLE_FILE"
        else
          jq -nc --arg h "\${P4B_FAKE_LIVE_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" \
            '{head_sha:\$h,base_ref:"main",base_sha:"3333333333333333333333333333333333333333",default_branch:"main"}'
        fi
        exit 0
        ;;
    esac
  done
  if [ -n "\${P4B_FAKE_PREP_FLIP_ARM:-}" ] && [ -e "\$P4B_FAKE_PREP_FLIP_ARM" ] \
     && [ "\$(cat "\${P4B_FAKE_COMMENTS_COUNT:?}" 2>/dev/null || printf 0)" -ge 5 ]; then
    prep_comments="\$(cat "\$P4B_FAKE_COMMENTS_COUNT")"
    cp "\${P4B_FAKE_COMMENTS_AFTER:?}" "\${P4B_FAKE_COMMENTS_BEFORE:?}"
    rm -f "\$P4B_FAKE_PREP_FLIP_ARM"
    printf 'preparation-read-flipped-after-comments-%s\n' "\$prep_comments" \
      >"\${P4B_FAKE_PREP_FLIP_LOG:?}"
  fi
fi
exec "$BIN/gh" "\$@"
EOF
_budget_fail_adapter="$WORK/budget-adapter-failure-adapter.log"
cat >"$BIN/fake-codex-budget-fail" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'adapter-ran\n' >"$_budget_fail_adapter"
exit 9
EOF
chmod +x "$WORK/stub-cx-blocked.sh" "$WORK/stub-budget-reviewer-guard.sh" \
  "$WORK/budget-bin/gh" "$BIN/fake-codex-budget-fail"
_budget_before="$WORK/budget-comments-before.json"
_budget_after="$WORK/budget-comments-after.json"
_budget_unreadable="$WORK/budget-comments-unreadable.json"
_budget_accounting_gate="$WORK/budget-accounting-gate.sh"
_budget_capture_handoff="$WORK/budget-capture-handoff.sh"
printf '[]\n' >"$_budget_before"
jq -nc --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '[{id:7101,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:$now}]' \
  >"$_budget_after"
printf 'not-json\n' >"$_budget_unreadable"
cat >"$_budget_accounting_gate" <<'EOF'
#!/usr/bin/env bash
printf 'accounting-ran\n' >>"${P4B_BUDGET_ACCOUNTING_LOG:?}"
printf '{"feedback_policy":{},"findings":[],"missing":[]}\n'
EOF
chmod +x "$_budget_accounting_gate"
cat >"$_budget_capture_handoff" <<'EOF'
#!/usr/bin/env bash
printf 'helper-ran\n' >"${P4B_HANDOFF_LOG:?}"
if [ "${P4B_HANDOFF_FLIP_TIMELINE:-false}" = true ]; then
  cp "${P4B_FAKE_COMMENTS_AFTER:?}" "${P4B_FAKE_COMMENTS_BEFORE:?}"
fi
printf 'STALE-HANDOFF-MARKER\n'
EOF
chmod +x "$_budget_capture_handoff"

for _budget_outcome in approve adapter-failure unreadable accounting-window-adapter-failure stable-failure; do
  _budget_count="$WORK/budget-${_budget_outcome}-comments.count"
  _budget_adapter="$WORK/budget-${_budget_outcome}-adapter.log"
  _budget_reviewer="$WORK/budget-${_budget_outcome}-reviewer.log"
  _budget_handoff="$WORK/budget-${_budget_outcome}-handoff.log"
  _budget_stderr="$WORK/budget-${_budget_outcome}-stderr.log"
  _budget_accounting="$WORK/budget-${_budget_outcome}-accounting.log"
  _budget_before_path="$WORK/budget-${_budget_outcome}-comments-before.json"
  rm -f "$_budget_count" "$_budget_adapter" "$_budget_reviewer" "$_budget_handoff" \
    "$_budget_stderr" "$_budget_accounting" "$_budget_before_path" "$_budget_fail_adapter"
  cp "$_budget_before" "$_budget_before_path"
  _budget_after_path="$_budget_after"
  _budget_switch_after=3
  _budget_accounting_cmd="$WORK/clear-feedback.sh"
  _budget_handoff_cmd="$BIN/fake-handoff"
  _budget_handoff_flip=false
  case "$_budget_outcome" in
    approve) _budget_codex="$BIN/fake-codex-race-approve-p2" ;;
    adapter-failure) _budget_codex="$BIN/fake-codex-budget-fail"; _budget_adapter="$_budget_fail_adapter" ;;
    unreadable) _budget_codex="$BIN/fake-codex-race-approve-p2"; _budget_after_path="$_budget_unreadable" ;;
    accounting-window-adapter-failure)
      _budget_codex="$BIN/fake-codex-budget-fail"
      _budget_adapter="$_budget_fail_adapter"
      _budget_switch_after=99
      _budget_accounting_cmd="$_budget_accounting_gate"
      _budget_handoff_cmd="$_budget_capture_handoff"
      _budget_handoff_flip=true
      ;;
    stable-failure)
      _budget_codex="$BIN/fake-codex-budget-fail"
      _budget_adapter="$_budget_fail_adapter"
      _budget_after_path="$_budget_before_path"
      _budget_handoff_cmd="$_budget_capture_handoff"
      ;;
  esac
  rm -f "$_race_adapter"
  set +e
  out="$(PATH="$WORK/budget-bin:$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
    CODEX_BIN="$_budget_codex" P4B_BUDGET_ADAPTER_LOG="$_budget_adapter" \
    P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
    P4B_GH_AS_REVIEWER="$WORK/stub-budget-reviewer-guard.sh" \
    P4B_BUDGET_REVIEWER_LOG="$_budget_reviewer" \
    MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$_budget_accounting_cmd" \
    P4B_BUDGET_ACCOUNTING_LOG="$_budget_accounting" \
    P4B_HANDOFF="$_budget_handoff_cmd" P4B_HANDOFF_LOG="$_budget_handoff" \
    P4B_HANDOFF_FLIP_TIMELINE="$_budget_handoff_flip" \
    P4B_FAKE_LIVE_HEAD="$_race_head" \
    P4B_FAKE_COMMENTS_BEFORE="$_budget_before_path" P4B_FAKE_COMMENTS_AFTER="$_budget_after_path" \
    P4B_FAKE_COMMENTS_COUNT="$_budget_count" P4B_FAKE_COMMENTS_SWITCH_AFTER="$_budget_switch_after" \
    bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
      2>"$_budget_stderr")"; rc=$?
  set -e
  if [ "$_budget_outcome" = approve ] || [ "$_budget_outcome" = unreadable ]; then
    _budget_adapter_evidence="$(cat "$_race_adapter" 2>/dev/null || true)"
  else
    _budget_adapter_evidence="$(cat "$_budget_adapter" 2>/dev/null || true)"
  fi
  if [ "$_budget_outcome" = accounting-window-adapter-failure ]; then
    if [ "$rc" = 10 ] \
       && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = request-generation-changed ] \
       && [ "$(cat "$_budget_count" 2>/dev/null || true)" = 6 ] \
       && [ "$_budget_adapter_evidence" = adapter-ran ] \
       && [ "$(grep -c '^accounting-ran$' "$_budget_accounting" 2>/dev/null || true)" = 2 ] \
       && [ "$(cat "$_budget_handoff" 2>/dev/null || true)" = helper-ran ] \
       && cmp -s "$_budget_before_path" "$_budget_after" \
       && ! grep -q 'STALE-HANDOFF-MARKER' "$_budget_stderr" \
       && ! printf '%s' "$out" | grep -q 'STALE-HANDOFF-MARKER' \
       && [ ! -e "$_budget_reviewer" ] \
       && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual // false')" = false ]; then
      pass "#1474: post-helper generation drift suppresses the captured manual handoff"
    else
      fail "#1474: post-helper authority leak (rc=$rc reads=$(cat "$_budget_count" 2>/dev/null || true) adapter=$_budget_adapter_evidence accounting-calls=$(grep -c '^accounting-ran$' "$_budget_accounting" 2>/dev/null || true) helper=$(cat "$_budget_handoff" 2>/dev/null || true) stderr=$(tr '\n' ' ' <"$_budget_stderr" 2>/dev/null || true) reviewer=$(cat "$_budget_reviewer" 2>/dev/null || true)): $out"
    fi
  elif [ "$_budget_outcome" = stable-failure ]; then
    if [ "$rc" = 4 ] \
       && [ "$(printf '%s' "$out" | jq -r .fell_back_to_manual)" = true ] \
       && [ "$(cat "$_budget_count" 2>/dev/null || true)" = 6 ] \
       && [ "$_budget_adapter_evidence" = adapter-ran ] \
       && [ ! -e "$_budget_reviewer" ] \
       && [ "$(cat "$_budget_handoff" 2>/dev/null || true)" = helper-ran ] \
       && grep -q 'STALE-HANDOFF-MARKER' "$_budget_stderr"; then
      pass "#1305: unchanged below-cap generation publishes the captured manual handoff"
    else
      fail "#1305: stable adapter-failure control changed (rc=$rc reads=$(cat "$_budget_count" 2>/dev/null || true) adapter=$_budget_adapter_evidence reviewer=$(cat "$_budget_reviewer" 2>/dev/null || true) helper=$(cat "$_budget_handoff" 2>/dev/null || true) stderr=$(tr '\n' ' ' <"$_budget_stderr" 2>/dev/null || true)): $out"
    fi
  else
    _budget_expected_reason='request-generation-changed'
    [ "$_budget_outcome" != unreadable ] || _budget_expected_reason='request-generation-reread-failed'
    if [ "$rc" = 10 ] \
       && [ "$(printf '%s' "$out" | jq -r .infrastructure_error)" = true ] \
       && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = "$_budget_expected_reason" ] \
       && [ "$(cat "$_budget_count" 2>/dev/null || true)" = 4 ] \
       && [ "$_budget_adapter_evidence" = adapter-ran ] \
       && [ ! -e "$_budget_reviewer" ] \
       && [ ! -e "$_budget_handoff" ]; then
      pass "#1305: adapter-window $_budget_outcome authority stops on $_budget_expected_reason with exit 10"
    else
      fail "#1305: adapter-window $_budget_outcome authority leak (rc=$rc reads=$(cat "$_budget_count" 2>/dev/null || true) adapter=$_budget_adapter_evidence reviewer=$(cat "$_budget_reviewer" 2>/dev/null || true) handoff=$(cat "$_budget_handoff" 2>/dev/null || true)): $out"
    fi
  fi
done

# The request-generation list can stay byte-for-byte stable while the policy
# authority that made it "available" changes. Exercise both halves of that
# snapshot: the full PR tuple (base advance and retarget) and the semantic
# governing budget (including an unreadable replacement). Every change occurs
# inside an adapter that records its own execution, so exit 10 cannot be an
# earlier barrier refusal.
_budget_tuple_before="$WORK/budget-tuple-before.json"
_budget_tuple_advance="$WORK/budget-tuple-advance.json"
_budget_tuple_retarget="$WORK/budget-tuple-retarget.json"
jq -nc --arg h "$_race_head" \
  '{head_sha:$h,base_ref:"main",base_sha:"3333333333333333333333333333333333333333",default_branch:"main"}' \
  >"$_budget_tuple_before"
jq -nc --arg h "$_race_head" \
  '{head_sha:$h,base_ref:"main",base_sha:"4444444444444444444444444444444444444444",default_branch:"main"}' \
  >"$_budget_tuple_advance"
jq -nc --arg h "$_race_head" \
  '{head_sha:$h,base_ref:"release",base_sha:"3333333333333333333333333333333333333333",default_branch:"main"}' \
  >"$_budget_tuple_retarget"
_budget_policy_before="$WORK/budget-policy-before.yml"
_budget_policy_lowered="$WORK/budget-policy-lowered.yml"
cp "$WORK/policy-cap-adapter-race.yml" "$_budget_policy_before"
sed 's/max_review_rounds: 1/max_review_rounds: 0/' \
  "$WORK/policy-cap-adapter-race.yml" >"$_budget_policy_lowered"

for _budget_policy_case in base-advance retarget lowered-cap unreadable-policy; do
  _budget_case_adapter="$WORK/budget-${_budget_policy_case}-adapter.sh"
  _budget_case_adapter_log="$WORK/budget-${_budget_policy_case}-adapter.log"
  _budget_case_count="$WORK/budget-${_budget_policy_case}-comments.count"
  _budget_case_reviewer="$WORK/budget-${_budget_policy_case}-reviewer.log"
  _budget_case_handoff="$WORK/budget-${_budget_policy_case}-handoff.log"
  _budget_case_tuple="$WORK/budget-${_budget_policy_case}-tuple.json"
  _budget_case_policy="$WORK/budget-${_budget_policy_case}-policy.yml"
  cp "$_budget_tuple_before" "$_budget_case_tuple"
  cp "$_budget_policy_before" "$_budget_case_policy"
  case "$_budget_policy_case" in
    base-advance)
      _budget_case_mutation="cp '$_budget_tuple_advance' '$_budget_case_tuple'"
      _budget_case_reason="pr-policy-tuple-changed"
      ;;
    retarget)
      _budget_case_mutation="cp '$_budget_tuple_retarget' '$_budget_case_tuple'"
      _budget_case_reason="pr-policy-tuple-changed"
      ;;
    lowered-cap)
      _budget_case_mutation="cp '$_budget_policy_lowered' '$_budget_case_policy'"
      _budget_case_reason="governing-budget-changed"
      ;;
    unreadable-policy)
      _budget_case_mutation="rm -f '$_budget_case_policy'"
      _budget_case_reason="governing-policy-unreadable"
      ;;
  esac
  cat >"$_budget_case_adapter" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'adapter-ran\n' >'$_budget_case_adapter_log'
$_budget_case_mutation
printf '%s' '{"verdict":"APPROVED","summary":"stale policy authority must not publish","findings":[]}'
EOF
  chmod +x "$_budget_case_adapter"
  rm -f "$_budget_case_adapter_log" "$_budget_case_count" \
    "$_budget_case_reviewer" "$_budget_case_handoff"
  set +e
  out="$(PATH="$WORK/budget-bin:$BIN:$PATH" \
    MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
    P4B_TEST_BASE_POLICY_PATH="$_budget_case_policy" \
    P4B_FAKE_TUPLE_FILE="$_budget_case_tuple" \
    CODEX_BIN="$_budget_case_adapter" P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
    P4B_GH_AS_REVIEWER="$WORK/stub-budget-reviewer-guard.sh" \
    P4B_BUDGET_REVIEWER_LOG="$_budget_case_reviewer" \
    P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$_budget_case_handoff" \
    P4B_FAKE_LIVE_HEAD="$_race_head" \
    P4B_FAKE_COMMENTS_BEFORE="$_budget_before" P4B_FAKE_COMMENTS_AFTER="$_budget_before" \
    P4B_FAKE_COMMENTS_COUNT="$_budget_case_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=99 \
    bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
      2>/dev/null)"; rc=$?
  set -e
  if [ "$rc" = 10 ] \
     && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = "$_budget_case_reason" ] \
     && [ "$(cat "$_budget_case_adapter_log" 2>/dev/null || true)" = adapter-ran ] \
     && [ ! -e "$_budget_case_reviewer" ] \
     && [ ! -e "$_budget_case_handoff" ]; then
    pass "#1474: unchanged request generation rejects $_budget_policy_case authority drift after adapter dispatch"
  else
    fail "#1474: $_budget_policy_case authority drift leaked (rc=$rc reads=$(cat "$_budget_case_count" 2>/dev/null || true) adapter=$(cat "$_budget_case_adapter_log" 2>/dev/null || true) reviewer=$(cat "$_budget_case_reviewer" 2>/dev/null || true) handoff=$(cat "$_budget_case_handoff" 2>/dev/null || true)): $out"
  fi
done

# The no-adapter path shares the central fallback writer but skips adapter
# dispatch entirely. Make the handoff helper absent too: the unconditional
# final fence must still refuse fallback JSON after the feedback gate changes
# the request generation.
# Accounting now runs before immutable capture and again in the central
# fallback; both reads must retain the final request-generation refusal.
_budget_missing_count="$WORK/budget-missing-adapter-comments.count"
_budget_missing_accounting="$WORK/budget-missing-adapter-accounting.log"
_budget_missing_handoff="$WORK/budget-missing-adapter-handoff.log"
rm -f "$_budget_missing_count" "$_budget_missing_accounting" "$_budget_missing_handoff"
set +e
out="$(PATH="$WORK/budget-bin:$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
  P4B_ADAPTER_DIR="$WORK/cap-no-adapter" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$_budget_accounting_gate" \
  P4B_BUDGET_ACCOUNTING_LOG="$_budget_missing_accounting" \
  P4B_HANDOFF="$WORK/missing-budget-handoff" P4B_HANDOFF_LOG="$_budget_missing_handoff" \
  P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_budget_before" P4B_FAKE_COMMENTS_AFTER="$_budget_after" \
  P4B_FAKE_COMMENTS_COUNT="$_budget_missing_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=4 \
  bash "$ORCH" 131 --repo o/r --author claude --reviewer nathanpayne-codex \
    --head "$_race_head" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = request-generation-changed ] \
   && [ "$(cat "$_budget_missing_count" 2>/dev/null || true)" = 5 ] \
   && [ "$(grep -c '^accounting-ran$' "$_budget_missing_accounting" 2>/dev/null || true)" = 2 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual // false')" = false ] \
   && [ ! -e "$_budget_missing_handoff" ]; then
  pass "#1474: missing helper still rechecks generation before fallback JSON"
else
  fail "#1474: missing-adapter accounting-window authority leak (rc=$rc reads=$(cat "$_budget_missing_count" 2>/dev/null || true) accounting-calls=$(grep -c '^accounting-ran$' "$_budget_missing_accounting" 2>/dev/null || true) handoff=$(cat "$_budget_missing_handoff" 2>/dev/null || true)): $out"
fi

# The same request can land after the first post-adapter fence, while approval
# follow-up issues and provisional accounting are created. The final pre-POST
# fence must refuse it, close this run's issue, correct the loop to not-posted,
# and render neither a review nor a manual handoff.
_budget_count="$WORK/budget-prepost-comments.count"
_budget_reviewer="$WORK/budget-prepost-reviewer.log"
_budget_handoff="$WORK/budget-prepost-handoff.log"
_budget_issue="$WORK/budget-prepost-issue.log"
_budget_acct="$WORK/budget-prepost-acct"
_budget_loop="$_budget_acct/phase-4b-loops/o-r-pr131.jsonl"
_budget_pending="$_budget_acct/phase-4b-pending/o-r-pr131.json"
rm -rf "$_budget_acct"
rm -f "$_budget_count" "$_budget_reviewer" "$_budget_handoff" "$_budget_issue" \
  "$_budget_issue.headreads" "$_race_adapter"
: >"$_budget_issue"
set +e
out="$(PATH="$WORK/budget-bin:$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
  CODEX_BIN="$BIN/fake-codex-race-approve-p2" \
  P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-budget-reviewer-guard.sh" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_BUDGET_REVIEWER_LOG="$_budget_reviewer" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$_budget_handoff" \
  P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_budget_before" P4B_FAKE_COMMENTS_AFTER="$_budget_after" \
  P4B_FAKE_COMMENTS_COUNT="$_budget_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=4 \
  P4B_ISSUE_LOG="$_budget_issue" P4B_ACCT_STATE_DIR="$_budget_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
    2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = request-generation-changed ] \
   && [ "$(cat "$_budget_count" 2>/dev/null || true)" = 5 ] \
   && grep -q '^ARGV ' "$_budget_issue" \
   && grep -q '^CLOSE #901$' "$_budget_issue" \
   && [ "$(jq -sr 'last.loop.posted' "$_budget_loop" 2>/dev/null)" = not-posted ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_budget_loop" 2>/dev/null)" = true ] \
   && [ ! -e "$_budget_pending" ] \
   && [ ! -e "$_budget_reviewer" ] \
   && [ ! -e "$_budget_handoff" ]; then
  pass "#1305: pre-POST request-generation drift cleans filed issues and provisional accounting before exit 10"
else
  fail "#1305: pre-POST request-generation cleanup failed (rc=$rc reads=$(cat "$_budget_count" 2>/dev/null || true) issue=$(tr '\n' ' ' <"$_budget_issue" 2>/dev/null || true) loop=$(cat "$_budget_loop" 2>/dev/null || true) reviewer=$(cat "$_budget_reviewer" 2>/dev/null || true) handoff=$(cat "$_budget_handoff" 2>/dev/null || true)): $out"
fi

# A request can arrive during the final review-material preparation reads,
# after the early pre-POST check. Arm the PR fake from inside the adapter, then
# flip the comments timeline on the later live-head/body/base sequence. Only
# the writer-boundary snapshot check can observe it before the review POST.
_prep_before="$WORK/budget-preparation-comments-before.json"
_prep_count="$WORK/budget-preparation-comments.count"
_prep_arm="$WORK/budget-preparation.arm"
_prep_flip_log="$WORK/budget-preparation-flip.log"
_prep_adapter="$WORK/budget-preparation-adapter.sh"
_prep_adapter_log="$WORK/budget-preparation-adapter.log"
_prep_reviewer="$WORK/budget-preparation-reviewer.log"
_prep_handoff="$WORK/budget-preparation-handoff.log"
_prep_issue="$WORK/budget-preparation-issue.log"
_prep_acct="$WORK/budget-preparation-acct"
_prep_loop="$_prep_acct/phase-4b-loops/o-r-pr131.jsonl"
_prep_pending="$_prep_acct/phase-4b-pending/o-r-pr131.json"
cp "$_budget_before" "$_prep_before"
cat >"$_prep_adapter" <<EOF
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'adapter-ran\n' >'$_prep_adapter_log'
: >'$_prep_arm'
printf '%s' '{"verdict":"APPROVED","summary":"writer boundary race","findings":[{"severity":"P2","path":"x.js","line":2,"body":"follow-up must be cleaned if authority changes"}]}'
EOF
chmod +x "$_prep_adapter"
rm -rf "$_prep_acct"
rm -f "$_prep_count" "$_prep_arm" "$_prep_flip_log" "$_prep_adapter_log" \
  "$_prep_reviewer" "$_prep_handoff" "$_prep_issue" "$_prep_issue.headreads"
: >"$_prep_issue"
set +e
out="$(PATH="$WORK/budget-bin:$BIN:$PATH" \
  MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
  CODEX_BIN="$_prep_adapter" P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-budget-reviewer-guard.sh" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_BUDGET_REVIEWER_LOG="$_prep_reviewer" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$_prep_handoff" \
  P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_prep_before" P4B_FAKE_COMMENTS_AFTER="$_budget_after" \
  P4B_FAKE_COMMENTS_COUNT="$_prep_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=99 \
  P4B_FAKE_PREP_FLIP_ARM="$_prep_arm" P4B_FAKE_PREP_FLIP_LOG="$_prep_flip_log" \
  P4B_ISSUE_LOG="$_prep_issue" P4B_ACCT_STATE_DIR="$_prep_acct" \
  bash "$ORCH" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
    2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 10 ] \
   && [ "$(printf '%s' "$out" | jq -r '.barrier.request_budget.reason')" = request-generation-changed ] \
   && [ "$(cat "$_prep_count" 2>/dev/null || true)" = 6 ] \
   && [ "$(cat "$_prep_adapter_log" 2>/dev/null || true)" = adapter-ran ] \
   && [ "$(cat "$_prep_flip_log" 2>/dev/null || true)" = preparation-read-flipped-after-comments-5 ] \
   && grep -q '^ARGV ' "$_prep_issue" \
   && grep -q '^CLOSE #901$' "$_prep_issue" \
   && [ "$(jq -sr 'last.loop.posted' "$_prep_loop" 2>/dev/null)" = not-posted ] \
   && [ "$(jq -sr 'last.loop.fail_closed.happened' "$_prep_loop" 2>/dev/null)" = true ] \
   && [ ! -e "$_prep_pending" ] \
   && [ ! -e "$_prep_reviewer" ] \
   && [ ! -e "$_prep_handoff" ]; then
  pass "#1474: final request arriving during review preparation is refused at the writer boundary"
else
  fail "#1474: review-preparation request race leaked (rc=$rc reads=$(cat "$_prep_count" 2>/dev/null || true) flip=$(cat "$_prep_flip_log" 2>/dev/null || true) adapter=$(cat "$_prep_adapter_log" 2>/dev/null || true) issue=$(tr '\n' ' ' <"$_prep_issue" 2>/dev/null || true) loop=$(cat "$_prep_loop" 2>/dev/null || true) reviewer=$(cat "$_prep_reviewer" 2>/dev/null || true)): $out"
fi

# Isolate the original full-budget writer fence from #1598's new redundant
# generation fence in this private mutation: remove the final budget call and
# retain only the pre-accounting snapshot optimization at the added call site.
# The original prepared-request POST assertion still discriminates the full
# authority fence; G2 separately removes only the new generation fence.
_prep_mutant="$WORK/phase-4b-review-no-final-authority.sh"
awk -v actual_root="$ROOT/scripts" '
  /^ROOT=/ { printf "ROOT=\"%s\"\n", actual_root; next }
  /# The timeout\/head\/body\/base reads above prepare/ { final_block=1 }
  /refuse_approval_if_request_generation_moved final$/ {
    sub(/ final$/, "")
    isolated += 1
  }
  final_block && /^  revalidate_codex_request_budget_authority pre-post$/ {
    removed += 1
    next
  }
  { print }
  END { if (removed != 1 || isolated != 1) exit 2 }
' "$ORCH" >"$_prep_mutant"
chmod +x "$_prep_mutant"
cp "$_budget_before" "$_prep_before"
rm -rf "$_prep_acct"
rm -f "$_prep_count" "$_prep_arm" "$_prep_flip_log" "$_prep_adapter_log" \
  "$_prep_reviewer" "$_prep_handoff" "$_prep_issue" "$_prep_issue.headreads"
: >"$_prep_issue"
set +e
out="$(PATH="$WORK/budget-bin:$BIN:$PATH" \
  MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-cap-adapter-race.yml" \
  CODEX_BIN="$_prep_adapter" P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx-blocked.sh" \
  P4B_GH_AS_REVIEWER="$WORK/stub-budget-reviewer-guard.sh" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat \
  P4B_BUDGET_REVIEWER_LOG="$_prep_reviewer" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$_prep_handoff" \
  P4B_FAKE_LIVE_HEAD="$_race_head" \
  P4B_FAKE_COMMENTS_BEFORE="$_prep_before" P4B_FAKE_COMMENTS_AFTER="$_budget_after" \
  P4B_FAKE_COMMENTS_COUNT="$_prep_count" P4B_FAKE_COMMENTS_SWITCH_AFTER=99 \
  P4B_FAKE_PREP_FLIP_ARM="$_prep_arm" P4B_FAKE_PREP_FLIP_LOG="$_prep_flip_log" \
  P4B_ISSUE_LOG="$_prep_issue" P4B_ACCT_STATE_DIR="$_prep_acct" \
  bash "$_prep_mutant" 131 --repo o/r --author claude --head "$_race_head" --diff-file "$DIFF" \
    2>/dev/null)"; rc=$?
set -e
if [ "$rc" != 10 ] \
   && [ "$(cat "$_prep_count" 2>/dev/null || true)" = 5 ] \
   && [ "$(cat "$_prep_adapter_log" 2>/dev/null || true)" = adapter-ran ] \
   && [ "$(cat "$_prep_flip_log" 2>/dev/null || true)" = preparation-read-flipped-after-comments-5 ] \
   && [ "$(cat "$_prep_reviewer" 2>/dev/null || true)" = invoked ]; then
  pass "#1474 mutation: isolated removal of the full authority fence leaks the prepared request change to review POST"
else
  fail "#1474 mutation control did not isolate final writer fence (rc=$rc reads=$(cat "$_prep_count" 2>/dev/null || true) flip=$(cat "$_prep_flip_log" 2>/dev/null || true) adapter=$(cat "$_prep_adapter_log" 2>/dev/null || true) reviewer=$(cat "$_prep_reviewer" 2>/dev/null || true)): $out"
fi


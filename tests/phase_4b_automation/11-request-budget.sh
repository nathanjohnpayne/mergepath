# shellcheck shell=bash
# tests/phase_4b_automation/11-request-budget.sh: part 11 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 7168-7956 follow; concatenated bodies equal the unsplit suite (#3032) ---
# #1305: a spent governing request budget is a human-tiebreaker stop, never
# authority for the Phase 4b adapter. The candidate policy deliberately raises
# its own cap; the separate base fixture must still govern.
cat >"$WORK/cap-candidate.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: false
  max_wait_seconds: 100
codex:
  enabled: true
  max_review_rounds: 100
  reaction_freshness_window_seconds: 1800
EOF
cat >"$WORK/cap-base.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: false
  max_wait_seconds: 100
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 7200
EOF
cat >"$WORK/cap-base-zero-wait.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: false
  max_wait_seconds: 0
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
cat >"$WORK/cap-noauthor.yml" <<'EOF'
coderabbit:
  enabled: false
  max_wait_seconds: 100
codex:
  enabled: true
  max_review_rounds: 0
EOF
_cap_now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
_cap_old='[{"id":5101,"user":{"login":"nathanjohnpayne"},"body":"@codex review","created_at":"2026-08-01T00:00:00Z"},{"id":5102,"user":{"login":"nathanjohnpayne"},"body":"@CODEX REVIEW","created_at":"2026-08-02T00:00:00Z"}]'
_cap_final=$(printf '%s' "$_cap_old" | jq -c --arg now "$_cap_now" '.[1].created_at=$now')
bad=""
# Request selection must use the target branch's governing freshness window,
# not the candidate/trusted checkout's local value.
_governing_budget="$({
  export P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml"
  crqe_governing_budget owner/repo 7 "$WORK/cap-candidate.yml" nathanjohnpayne "$WORK/barrier-bin/resolve-policy"
})" || _governing_budget=''
[ "$(printf '%s' "$_governing_budget" | jq -r '.reaction_freshness_window_seconds // empty')" = 7200 ] \
  || bad="$bad governing-freshness-not-carried"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
# shellcheck disable=SC2154 # p4b-split: _p4a_head set in 09-barrier-machinery.sh
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] || bad="$bad exhausted-not-tiebreak"
printf '%s' "$out" | jq -e '.decision == "human-tiebreaker" and .request_budget.request_attempts == 2 and .request_budget.max_request_attempts == 2 and (.reason | contains("request ceiling spent and a human stop holds (blocking-budget)"))' >/dev/null 2>&1 || bad="$bad exhausted-payload"

out="$(
  export MERGEPATH_REVIEW_POLICY_PATH="$WORK/cap-noauthor.yml"
  export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
  export P4B_TEST_BASE_POLICY_PATH="$WORK/cap-noauthor.yml"
  export P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head"
  export P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' P4B_TEST_TIMELINE_JSON='[]'
  export PATH="$WORK/barrier-bin:$PATH"
  p4b_codex_request_budget_state owner/repo 7 "$_p4a_head"
)" && rc=0 || rc=$?
[ "$rc" = 0 ] \
  && [ "$(printf '%s' "$out" | jq -r .state)" = exhausted ] \
  && [ "$(printf '%s' "$out" | jq -r .max_request_attempts)" = 0 ] \
  || bad="$bad omitted-author-default"

# Even an available request budget has no authority to classify an obsolete
# reviewed head. The live-head fence precedes every successful budget state.
out="$(
  export MERGEPATH_REVIEW_POLICY_PATH="$WORK/cap-candidate.yml"
  export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
  export P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml"
  # shellcheck disable=SC2154 # p4b-split: _p4a_old set in 09-barrier-machinery.sh
  export P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_old"
  export PATH="$WORK/barrier-bin:$PATH"
  p4b_codex_request_budget_state owner/repo 7 "$_p4a_head"
)" && rc=0 || rc=$?
[ "$rc" = 2 ] && [ "$(printf '%s' "$out" | jq -r .state)" = drift ] \
  && [ "$(printf '%s' "$out" | jq -r .live_head)" = "$_p4a_old" ] \
  || bad="$bad available-budget-skipped-head-fence"

# Governing policy authority is bound to the same stable PR tuple as the head.
# A base retarget/advance with an unchanged head invalidates the cap read.
_base_race="$WORK/cap-base-race.count"
rm -f "$_base_race"
out="$(P4B_TEST_BASE_RACE_FILE="$_base_race" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_LIVE_HEAD="$_p4a_head" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  && printf '%s' "$out" | jq -e '.reason | contains("base policy source changed")' >/dev/null 2>&1 \
  || bad="$bad governing-base-race-not-fail-closed"

# A diagnostic report about a newly moved live head cannot open the NEW
# cap-only missing-adapter path for the stale reviewed head.
out="$(P4B_TEST_LIVE_HEAD="$_p4a_old" _barrier 0 0 "{\"head_sha\":\"$_p4a_old\"}" "$WORK/cap-candidate.yml" "$_p4a_head" cap-only)" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  || bad="$bad cap-only-report-head-drift-opened"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad final-request-not-polled"
printf '%s' "$out" | jq -e '.codex_evidence == "request-cap-final-pending"' >/dev/null 2>&1 || bad="$bad final-request-evidence"

# A fresh final request cannot turn a terminal Codex refusal back into a wait.
# At the spent cap, preserve the refusal and stop for the human tiebreaker.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 2 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] || bad="$bad terminal-refusal-reopened-final-wait"
printf '%s' "$out" | jq -e '.decision == "human-tiebreaker" and .codex_evidence == "request-cap"' >/dev/null 2>&1 \
  || bad="$bad terminal-refusal-not-tiebreaker"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-zero-wait.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] || bad="$bad final-wait-exhaustion-not-tiebreak"
printf '%s' "$out" | jq -e '.codex_evidence == "request-cap-final-wait-exhausted"' >/dev/null 2>&1 || bad="$bad final-wait-exhaustion-evidence"

# The final request may report while the zero/expired local wait is being
# evaluated. That terminal result wins over the non-retryable human stop.
cat >"$WORK/stub-cx-report-on-recheck.sh" <<'EOF'
#!/bin/sh
if [ -e "$P4B_TEST_CODEX_RECHECK_MARKER" ]; then
  exit 0
fi
: >"$P4B_TEST_CODEX_RECHECK_MARKER"
exit 1
EOF
chmod +x "$WORK/stub-cx-report-on-recheck.sh"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
rm -f "$WORK/codex-recheck.marker"
out="$(P4B_TEST_CODEX_STUB="$WORK/stub-cx-report-on-recheck.sh" P4B_TEST_CODEX_RECHECK_MARKER="$WORK/codex-recheck.marker" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-zero-wait.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = signal ] \
  || bad="$bad final-wait-report-race-not-rechecked"

# A CodeRabbit terminal cause cannot bypass the authoritative final-request
# wait. Preserve the cause while Codex is still working; if the wait expires
# first, the spent request budget stops for the human. If Codex reports during
# the finishing sample, the retained CodeRabbit cause resumes the existing
# escalation path instead of incorrectly opening the barrier.
cat >"$WORK/cap-final-wait-cr.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: true
  max_wait_seconds: 100
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
cat >"$WORK/cap-final-wait-cr-zero.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: true
  max_wait_seconds: 0
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
for _cr_cause_rc in 2 3; do
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-final-wait-cr.yml" \
    P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
    _barrier 1 "$_cr_cause_rc" "{\"head_sha\":\"$_p4a_head\"}" \
      "$WORK/cap-final-wait-cr.yml" "$_p4a_head")" && rc=0 || rc=$?
  [ "$rc" = 1 ] \
    && [ "$(printf '%s' "$out" | jq -r .decision)" = pending ] \
    && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = request-cap-final-pending ] \
    && [ -n "$(printf '%s' "$out" | jq -r '.coderabbit_cause // empty')" ] \
    || bad="$bad final-request-cr${_cr_cause_rc}-bypassed-wait(rc=$rc,out=$out)"
done

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-final-wait-cr.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_old\"}" \
    "$WORK/cap-final-wait-cr.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  && [ "$(printf '%s' "$out" | jq -r '.request_budget.reason')" = head-moved-during-final-request-wait ] \
  || bad="$bad final-request-head-drift-granted-handoff(rc=$rc,out=$out)"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-final-wait-cr-zero.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 2 "{\"head_sha\":\"$_p4a_head\"}" \
    "$WORK/cap-final-wait-cr-zero.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = human-tiebreaker ] \
  && [ -n "$(printf '%s' "$out" | jq -r '.coderabbit_cause // empty')" ] \
  || bad="$bad final-request-cr-cause-bypassed-exit8(rc=$rc,out=$out)"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
rm -f "$WORK/codex-recheck.marker"
out="$(P4B_TEST_CODEX_STUB="$WORK/stub-cx-report-on-recheck.sh" \
  P4B_TEST_CODEX_RECHECK_MARKER="$WORK/codex-recheck.marker" \
  P4B_TEST_BASE_POLICY_PATH="$WORK/cap-final-wait-cr-zero.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 2 "{\"head_sha\":\"$_p4a_head\"}" \
    "$WORK/cap-final-wait-cr-zero.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = escalate ] \
  && [ -n "$(printf '%s' "$out" | jq -r '.coderabbit_cause // empty')" ] \
  || bad="$bad finishing-report-erased-cr-cause(rc=$rc,out=$out)"

# Unreadable terminal evidence is never equivalent to "no result" at either
# cap stop. It must take the authority-error path instead of exit 8.
for _terminal_case in immediate final-wait; do
  _comments_race="$WORK/${_terminal_case}-comments-race.count"
  rm -f "$_comments_race" "$WORK/codex-recheck.marker" "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_p4a_head.pending"
  if [ "$_terminal_case" = immediate ]; then
    _race_comments="$_cap_old"; _race_policy="$WORK/cap-base.yml"
  else
    _race_comments="$_cap_final"; _race_policy="$WORK/cap-base-zero-wait.yml"
  fi
  out="$(P4B_TEST_COMMENTS_RACE_FILE="$_comments_race" P4B_TEST_COMMENTS_FAIL_AFTER=3 P4B_TEST_BASE_POLICY_PATH="$_race_policy" P4B_TEST_COMMENTS_JSON="$_race_comments" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$_race_policy" "$_p4a_head")" && rc=0 || rc=$?
  [ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
    || bad="$bad ${_terminal_case}-unreadable-terminal-became-exit8"
done

# A head move visible only on the finishing sample invalidates both a newly
# reported diagnostic and an otherwise-empty terminal resample.
_head_race="$WORK/immediate-head-race.count"
rm -f "$_head_race" "$WORK/codex-recheck.marker"
out="$(P4B_TEST_CODEX_STUB="$WORK/stub-cx-report-on-recheck.sh" P4B_TEST_CODEX_RECHECK_MARKER="$WORK/codex-recheck.marker" P4B_TEST_HEAD_RACE_FILE="$_head_race" P4B_TEST_HEAD_RACE_AFTER=4 P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  || bad="$bad reported-finishing-head-drift-opened"
_head_race="$WORK/final-wait-head-race.count"
rm -f "$_head_race" "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_p4a_head.pending"
out="$(P4B_TEST_HEAD_RACE_FILE="$_head_race" P4B_TEST_HEAD_RACE_AFTER=4 P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-zero-wait.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  || bad="$bad empty-finishing-head-drift-became-exit8"

# A finishing Codex report resolves only the Codex arm. Preserve the other
# provider's state: ordinary CodeRabbit not-yet still exhausts to fallback,
# while its terminal rate-limit refusal opens under the existing #1178 rule.
cat >"$WORK/cap-base-zero-wait-cr.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: true
  max_wait_seconds: 0
codex:
  enabled: true
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
for _cr_finish in not-yet rate-limited; do
  rm -f "$WORK/codex-recheck.marker"
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  case "$_cr_finish" in
    not-yet) _cr_json="{\"head_sha\":\"$_p4a_head\",\"probe\":{\"observed\":\"awaiting-summary\"}}" ;;
    rate-limited) _cr_json="{\"head_sha\":\"$_p4a_head\",\"probe\":{\"observed\":\"rate_limit\"}}" ;;
  esac
  out="$(P4B_TEST_CODEX_STUB="$WORK/stub-cx-report-on-recheck.sh" P4B_TEST_CODEX_RECHECK_MARKER="$WORK/codex-recheck.marker" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait-cr.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 7 "$_cr_json" "$WORK/cap-base-zero-wait-cr.yml" "$_p4a_head")" && rc=0 || rc=$?
  case "$_cr_finish" in
    not-yet) [ "$rc" = 2 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = escalate ] || bad="$bad final-report-erased-coderabbit-wait" ;;
    rate-limited) [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = open ] || bad="$bad final-report-did-not-clear-rate-limit" ;;
  esac
done

# A trusted timeout that first appears in the finishing sample still obeys
# allow_phase_4b_substitute=false; it cannot open an unusable Phase 4b review.
cat >"$WORK/cap-base-zero-wait-nosub.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: false
  max_wait_seconds: 0
codex:
  enabled: true
  allow_phase_4b_substitute: false
  max_review_rounds: 2
  reaction_freshness_window_seconds: 1800
EOF
_cap_timeout_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_p4a_head trigger_comment_id=5102 -->"
_cap_final_lower=$(printf '%s' "$_cap_final" | jq -c '.[1].body="@codex review"')
_cap_final_timeout=$(printf '%s' "$_cap_final_lower" | jq -c --arg body "$_cap_timeout_marker" --arg now "$_cap_now" \
  '. + [{id:5199,user:{login:"nathanjohnpayne"},body:$body,created_at:$now}]')
_comments_race="$WORK/final-timeout-nosub-comments.count"
rm -f "$_comments_race" "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_p4a_head.pending"
out="$(P4B_TEST_COMMENTS_RACE_FILE="$_comments_race" P4B_TEST_COMMENTS_CHANGE_AFTER=3 P4B_TEST_COMMENTS_JSON_AFTER="$_cap_final_timeout" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait-nosub.yml" P4B_TEST_COMMENTS_JSON="$_cap_final_lower" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-zero-wait-nosub.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = escalate ] \
  && printf '%s' "$out" | jq -e '.reason | contains("allow_phase_4b_substitute=false")' >/dev/null 2>&1 \
  || bad="$bad final-timeout-bypassed-no-substitute(rc=$rc,out=$out)"

# Current-head provider evidence wins before any budget read, even if that
# read would fail. A trusted pre-existing timeout also keeps its old waiver.
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/does-not-exist" P4B_TEST_COMMENTS_FAIL=true _barrier 0 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad reported-did-not-win"
# shellcheck disable=SC2154 # p4b-split: _current set in 10-barrier-composition.sh
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_current" P4B_TEST_LIVE_HEAD="$_p4a_head" _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = timeout ] || bad="$bad old-timeout-contract"

# A case-insensitive final request supersedes an earlier lowercase timeout,
# whether the final request remains eligible to poll or has expired.
_cap_superseded=$(printf '%s' "$_current" | jq -c --arg now "$_cap_now" \
  '. + [{id:9901,user:{login:"nathanjohnpayne"},body:"@CODEX REVIEW",created_at:$now}]')
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_superseded" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = request-cap-final-pending ] || bad="$bad uppercase-final-timeout-bypass"
_cap_superseded=$(printf '%s' "$_cap_superseded" | jq -c '.[-1].created_at="2026-08-30T00:16:00Z"')
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_superseded" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = human-tiebreaker ] || bad="$bad expired-uppercase-timeout-bypass"
out="$(crqe_select_trigger() { return 9; }; P4B_TEST_COMMENTS_JSON="$_current" _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = latest-request-selector-failed ] \
  || bad="$bad timeout-selector-error-not-fail-closed"

out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/does-not-exist" P4B_TEST_COMMENTS_JSON='[]' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] || bad="$bad unreadable-not-fail-closed"
out="$(crqe_select_trigger() { return 9; }; P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = final-request-selector-failed ] || bad="$bad selector-error-not-fail-closed"

# Diagnostic infrastructure errors cannot bypass the same governing cap. A
# readable exhausted budget stops for a human; unreadable budget evidence has
# no authority and takes the dedicated error path.
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 3 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = human-tiebreaker ] \
  || bad="$bad diagnostic-error-bypassed-cap"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/does-not-exist" P4B_TEST_COMMENTS_JSON='[]' _barrier 3 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  || bad="$bad diagnostic-error-unreadable-budget"

# Budget resolution is multi-read. If Codex reports during it, the terminal
# recheck must observe that report before the non-retryable exit-8 decision.
rm -f "$WORK/codex-recheck.marker"
out="$(P4B_TEST_CODEX_STUB="$WORK/stub-cx-report-on-recheck.sh" P4B_TEST_CODEX_RECHECK_MARKER="$WORK/codex-recheck.marker" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = signal ] \
  || bad="$bad terminal-report-race-not-rechecked"
if [ -z "$bad" ]; then
  pass "#1305: governing request-cap exhaustion stops for a human while final-request polling, old timeout, and current report retain precedence"
else
  fail "#1305: request-cap barrier routing wrong:$bad"
fi

# #1560 slice 3, S3-4: a spent request ceiling is cost exhaustion, not
# non-convergence. With no human stop it waives the Codex arm so the adapter
# reviews the head; a spent blocking-review budget, an untested rebuttal or a
# disagreement stops for the human (exit 8); unreadable human-stop evidence is
# an authority error (exit 10). Condition 2: after the final-request wait the
# stops are re-evaluated before anything is dispatched.
bad=""
for _mode in clear blocking untested disagreement fail garbage other-head; do
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  out="$(P4B_TEST_LEDGER_MODE="$_mode" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
  case "$_mode" in
    clear)
      [ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.decision == "open" and .codex == "waived" and .codex_evidence == "request-ceiling"
          and .human_stops.state == "clear" and .human_stops.blocking_reviews == 1 and .human_stops.max_blocking_reviews == 10' >/dev/null 2>&1 \
        || bad="$bad ceiling-clear-not-waived(rc=$rc,out=$out)" ;;
    blocking|untested|disagreement)
      case "$_mode" in blocking) _stop=blocking-budget ;; untested) _stop=untested-rebuttal ;; *) _stop=disagreement ;; esac
      [ "$rc" = 3 ] && printf '%s' "$out" | jq -e --arg s "$_stop" '.decision == "human-tiebreaker" and .codex_evidence == "request-cap"
          and (.human_stops.stops | index($s)) != null and (.reason | contains($s))' >/dev/null 2>&1 \
        || bad="$bad ceiling-$_mode-not-exit8(rc=$rc,out=$out)" ;;
    *)
      [ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
        || bad="$bad ceiling-$_mode-not-fail-closed(rc=$rc,out=$out)" ;;
  esac
done

# Condition 2: the final-request wait expires with no report; the stops are
# evaluated then, from fresh reads, and decide the route.
for _mode in clear untested fail; do
  rm -rf "$WORK/barrier-state/phase-4b-barrier"
  out="$(P4B_TEST_LEDGER_MODE="$_mode" P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-zero-wait.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-zero-wait.yml" "$_p4a_head")" && rc=0 || rc=$?
  case "$_mode" in
    clear) [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = request-ceiling-final-wait ] \
             || bad="$bad final-wait-clear-not-waived(rc=$rc,out=$out)" ;;
    untested) [ "$rc" = 3 ] && printf '%s' "$out" | jq -e '.codex_evidence == "request-cap-final-wait-exhausted" and .human_stops.stops == ["untested-rebuttal"]' >/dev/null 2>&1 \
             || bad="$bad final-wait-untested-not-exit8(rc=$rc,out=$out)" ;;
    fail) [ "$rc" = 4 ] || bad="$bad final-wait-ledger-failure-not-fail-closed(rc=$rc)" ;;
  esac
done
# While the final request is still pending, the stops are not consulted: the
# wait owns the decision until it ends.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=fail P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_final" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s' "$out" | jq -r .codex_evidence)" = request-cap-final-pending ] \
  || bad="$bad pending-final-request-read-stops(rc=$rc)"

# allow_phase_4b_substitute=false: a waived ceiling could never clear gate (c).
rm -rf "$WORK/barrier-state/phase-4b-barrier"
cp "$WORK/cap-base.yml" "$WORK/cap-base-nosub.yml"
printf '  allow_phase_4b_substitute: false\n' >>"$WORK/cap-base-nosub.yml"
grep -q '^  max_review_rounds: 2$' "$WORK/cap-base-nosub.yml" \
  && [ "$(grep -c 'allow_phase_4b_substitute' "$WORK/cap-base-nosub.yml")" = 1 ] \
  || bad="$bad nosub-fixture-malformed"
out="$(P4B_TEST_LEDGER_MODE=clear P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-nosub.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-base-nosub.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | jq -e '.decision == "escalate" and (.reason | contains("request ceiling is spent"))' >/dev/null 2>&1 \
  || bad="$bad ceiling-waived-without-substitute(rc=$rc,out=$out)"

# Runaway (#1560 canary, finding 1): the request ceiling (cap-base: 2) is
# reached with both requests drawing a blocking review, under the default
# budget of 10. That is non-convergence, not cost exhaustion: exit 8.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=two P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] && printf '%s' "$out" | jq -e '.decision == "human-tiebreaker" and .human_stops.stops == ["runaway"]
    and .human_stops.request_ceiling == 2 and (.reason | contains("runaway"))' >/dev/null 2>&1 \
  || bad="$bad runaway-at-ceiling-waived(rc=$rc,out=$out)"

# A runaway whose first round was fixed (#2534, option B): that round is no
# runaway window, so the spent ceiling waives the Codex arm and the head goes
# to the adapter with no owner marker.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=two-fixed P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.decision == "open" and .codex == "waived" and .codex_evidence == "request-ceiling"
    and .human_stops.stops == [] and .human_stops.fixed_responses == ["r1"] and .human_stops.blocking_windows == 1' >/dev/null 2>&1 \
  || bad="$bad runaway-with-fixed-round-not-waived(rc=$rc,out=$out)"

# The owner's runaway tiebreak (#2534): a well-formed marker newer than the last
# response clears the runaway, so the ceiling waives the Codex arm and the head
# goes to the adapter. It approves nothing itself. A marker older than the
# runaway's last response leaves exit 8.
_rw_marker() { # <created_at> -> comments JSON with _cap_old's requests and one owner marker
  printf '%s' "$_cap_old" | jq -c --arg at "$1" --arg b "TIEBREAK_RUNAWAY_ACCEPTED=https://github.com/owner/repo/pull/7@$_p4a_head" \
    '. + [{id: 5150, user: {login: "nathanjohnpayne"}, body: $b, created_at: $at, updated_at: $at}]'
}
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=two P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$(_rw_marker 2026-08-03T00:00:00Z)" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.decision == "open" and .codex == "waived" and .codex_evidence == "request-ceiling"
    and .human_stops.state == "clear" and .human_stops.stops == [] and .human_stops.owner_tiebreaks == [{kind: "runaway"}]' >/dev/null 2>&1 \
  || bad="$bad runaway-owner-marker-not-waived(rc=$rc,out=$out)"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=two P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$(_rw_marker 2026-08-01T01:05:00Z)" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] && printf '%s' "$out" | jq -e '.decision == "human-tiebreaker" and .human_stops.stops == ["runaway"]
    and (.human_stops.owner_tiebreaks | length) == 0' >/dev/null 2>&1 \
  || bad="$bad runaway-stale-owner-marker-waived(rc=$rc,out=$out)"

# A CodeRabbit failover request spends no ceiling slot (#2534): with the second
# of _cap_old's two requests marked as the failover, the budget of 2 has room,
# so the barrier's budget read reports room instead of a spent ceiling.
_cap_failover=$(printf '%s' "$_cap_old" | jq -c '. + [{id: 5103, user: {login: "nathanjohnpayne"}, created_at: "2026-08-02T00:00:05Z", updated_at: "2026-08-02T00:00:05Z",
  body: "<!-- mergepath-codex-failover:v1 head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa trigger_comment_id=5102 -->"}]')
# A marker naming a head this PR never had exempts nothing (#2553).
_cap_failover_foreign=$(printf '%s' "$_cap_failover" | jq -c 'map(if .id == 5103 then .body |= sub("head=a{40}"; "head=" + ("1" * 40)) else . end)')
# A marker on a head a force-push replaced (#2591): only the GraphQL timeline
# names it, so it exempts its trigger with that read and not without it.
_cap_failover_forced=$(printf '%s' "$_cap_failover" | jq -c 'map(if .id == 5103 then .body |= sub("head=a{40}"; "head=" + ("9" * 40)) else . end)')
_forced_gql='{"data":{"repository":{"pullRequest":{"timelineItems":{"pageInfo":{"hasNextPage":false},"nodes":[{"beforeCommit":{"oid":"9999999999999999999999999999999999999999"},"afterCommit":{"oid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}]}}}}}'
for _fo in "$_cap_failover_forced:exhausted:2" "$_cap_failover_forced:available:1:gql"; do
  _fo_gql=""; case "$_fo" in *:gql) _fo_gql=$_forced_gql; _fo=${_fo%:gql} ;; esac
  _fo_comments=${_fo%:*:*}; _fo_rest=${_fo#"$_fo_comments":}
  out="$(
    export MERGEPATH_REVIEW_POLICY_PATH="$WORK/cap-candidate.yml"
    export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
    export P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml"
    export P4B_TEST_COMMENTS_JSON="$_fo_comments" P4B_TEST_LIVE_HEAD="$_p4a_head"
    export P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' P4B_TEST_TIMELINE_JSON='[]'
    [ -z "$_fo_gql" ] || export P4B_TEST_GRAPHQL_JSON="$_fo_gql"
    export PATH="$WORK/barrier-bin:$PATH"
    p4b_codex_request_budget_state owner/repo 7 "$_p4a_head"
  )" && rc=0 || rc=$?
  [ "$rc" = 0 ] && printf '%s' "$out" | jq -e --arg st "${_fo_rest%:*}" --argjson n "${_fo_rest#*:}" \
      '.state == $st and .request_attempts == $n and .max_request_attempts == 2' >/dev/null 2>&1 \
    || bad="$bad failover-forced-ceiling-read(${_fo_rest}${_fo_gql:+,gql},rc=$rc,out=$out)"
done
for _fo in "$_cap_old:exhausted:2" "$_cap_failover:available:1" "$_cap_failover_foreign:exhausted:2"; do
  _fo_comments=${_fo%:*:*}; _fo_rest=${_fo#"$_fo_comments":}
  out="$(
    export MERGEPATH_REVIEW_POLICY_PATH="$WORK/cap-candidate.yml"
    export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
    export P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml"
    export P4B_TEST_COMMENTS_JSON="$_fo_comments" P4B_TEST_LIVE_HEAD="$_p4a_head"
    export P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' P4B_TEST_TIMELINE_JSON='[]'
    export PATH="$WORK/barrier-bin:$PATH"
    p4b_codex_request_budget_state owner/repo 7 "$_p4a_head"
  )" && rc=0 || rc=$?
  [ "$rc" = 0 ] && printf '%s' "$out" | jq -e --arg st "${_fo_rest%:*}" --argjson n "${_fo_rest#*:}" \
      '.state == $st and .request_attempts == $n and .max_request_attempts == 2' >/dev/null 2>&1 \
    || bad="$bad failover-ceiling-read(${_fo_rest},rc=$rc,out=$out)"
done

# The governed blocking budget is the base policy's, and an invalid one fails
# closed rather than reading as room.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
cp "$WORK/cap-base.yml" "$WORK/cap-base-blocking9.yml"; printf '  max_blocking_reviews: 9\n' >>"$WORK/cap-base-blocking9.yml"
out="$(P4B_TEST_LEDGER_MAX=9 P4B_TEST_LEDGER_MODE=nine P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-blocking9.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 3 ] && printf '%s' "$out" | jq -e '.human_stops.stops == ["blocking-budget"] and .human_stops.max_blocking_reviews == 9' >/dev/null 2>&1 \
  || bad="$bad governing-blocking-budget-ignored(rc=$rc,out=$out)"
cp "$WORK/cap-base.yml" "$WORK/cap-base-blocking-bad.yml"; printf '  max_blocking_reviews: false\n' >>"$WORK/cap-base-blocking-bad.yml"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MODE=clear P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base-blocking-bad.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = blocking-budget-invalid ] \
  || bad="$bad invalid-blocking-budget-read-as-room(rc=$rc,out=$out)"

# A ledger read under a different base-policy snapshot (its budget differs
# from the one the barrier read) is conflicting evidence, never room.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_MAX=7 P4B_TEST_LEDGER_MODE=clear P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = ledger-malformed ] \
  || bad="$bad snapshot-budget-mismatch-read-as-room(rc=$rc,out=$out)"
# Same budget, different snapshot: the fingerprint, not the budget, decides.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_LEDGER_FP=1-1 P4B_TEST_LEDGER_MODE=clear P4B_TEST_BASE_POLICY_PATH="$WORK/cap-base.yml" P4B_TEST_COMMENTS_JSON="$_cap_old" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-candidate.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = ledger-policy-snapshot-mismatch ] \
  || bad="$bad snapshot-fingerprint-mismatch-read-as-room(rc=$rc,out=$out)"

# The spent ceiling and the stops must be judged under one governing tuple
# (#1579): a base that moved between the two reads is an authority error.
# The route reads and sets these through bash dynamic scoping.
# shellcheck disable=SC2034
_route() { # <budget-json> <stops-json> [budget-reread-json]
  (
    cx_budget_json=$1
    _stops_json=$2
    _reread_json=${3:-$1}
    p4b_codex_human_stops() { printf '%s' "$_stops_json"; }
    p4b_codex_request_budget_state() { printf '%s' "$_reread_json"; }
    cls_cx=""; budget_unsafe=false; why=""; human_tiebreaker=false; cx_evidence=""; cx_human_stops_json=null
    p4b_barrier_ceiling_route o/r 7 head request-ceiling request-cap ""
    printf '%s|%s|%s' "$cls_cx" "$budget_unsafe" "$cx_evidence"
  )
}
_t1='{"head_sha":"h","base_ref":"main","base_sha":"1","default_branch":"main"}'
_t2='{"head_sha":"h","base_ref":"main","base_sha":"2","default_branch":"main"}'
_snap() { printf '{"state":"%s","stops":[],"governing_tuple":%s,"policy_fingerprint":"%s","request_generation":%s}' "$1" "$2" "$3" "${4:-[1]}"; }
[ "$(_route "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$_t1" 1-1)")" = "waived|false|request-ceiling" ] \
  || bad="$bad same-snapshot-not-waived($(_route "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$_t1" 1-1)"))"
[ "$(_route "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$_t2" 1-1)")" = "escalate|true|pr-policy-tuple-changed-between-ceiling-and-stops" ] \
  || bad="$bad tuple-drift-between-ceiling-and-stops-read-as-clear"
# Same tuple, different policy: a base without a policy file resolves to the
# mutable default branch, which can change under an unchanged tuple.
[ "$(_route "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$_t1" 2-2)")" = "escalate|true|pr-policy-tuple-changed-between-ceiling-and-stops" ] \
  || bad="$bad fingerprint-drift-under-same-tuple-read-as-clear"
[ "$(_route '{"state":"exhausted"}' "$(_snap clear "$_t1" 1-1)")" = "escalate|true|pr-policy-tuple-changed-between-ceiling-and-stops" ] \
  || bad="$bad missing-ceiling-snapshot-read-as-clear"
# The dispatch boundary (#1580): a request posted during the stop read (a new
# generation in the re-read) refuses the waiver before the adapter runs.
[ "$(_route "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$_t1" 1-1)" "$(_snap final-request-pending "$_t1" 1-1 '[1,2]')")" = "escalate|true|request-generation-or-snapshot-changed-before-dispatch" ] \
  || bad="$bad generation-change-before-dispatch-waived"
p4b_same_governing_tuple "$(_snap exhausted "$_t1" 1-1)" "$(_snap clear "$(printf '%s' "$_t1" | jq -cS .)" 1-1)" \
  && ! p4b_same_governing_tuple "{\"governing_tuple\":$_t1}" "$(_snap clear "$_t1" 1-1)" \
  || bad="$bad same-snapshot-helper"

if [ -z "$bad" ]; then
  pass "#1560 S3-4: a spent ceiling waives Codex only with no human stop; blocking budget, untested rebuttal and disagreement exit 8; unreadable evidence exits 10; the final-request wait re-evaluates before dispatch"
else
  fail "#1560 S3-4: ceiling routing wrong:$bad"
fi

# A below-cap comments snapshot cannot grant fallback authority after its
# request generation changes. The third comments read is the authority fence:
# timeout detection and budget evaluation see no request, then the final
# allowed request appears without changing the PR head/base tuple.
cat >"$WORK/cap-generation-fence.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: false
  max_wait_seconds: 0
codex:
  enabled: true
  max_review_rounds: 1
  reaction_freshness_window_seconds: 1800
EOF
_cap_generation_after=$(jq -nc --arg now "$_cap_now" \
  '[{id:6101,user:{login:"nathanjohnpayne"},body:"@codex review",created_at:$now}]')
bad=""

sed 's/max_review_rounds: 1/max_review_rounds: 2/' \
  "$WORK/cap-generation-fence.yml" >"$WORK/cap-generation-stable.yml"
out="$(P4B_TEST_BASE_POLICY_PATH="$WORK/cap-generation-stable.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_generation_after" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-generation-stable.yml" "$_p4a_head" cap-only)" && rc=0 || rc=$?
[ "$rc" = 0 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = open ] \
  && [ "$(printf '%s' "$out" | jq -r '.request_budget.governing_tuple.base_sha')" = 3333333333333333333333333333333333333333 ] \
  && [ "$(printf '%s' "$out" | jq -r '.request_budget.governing_budget.max_request_attempts')" = 2 ] \
  || bad="$bad stable-nonempty-generation(rc=$rc,out=$out)"

# The initial budget read is coherent, but the base advances before the
# barrier grants it. Request generation remains unchanged; the governing tuple
# alone must revoke the stale authority at this consumer boundary.
_generation_base_race="$WORK/cap-generation-base-race.count"
rm -f "$_generation_base_race"
out="$(P4B_TEST_BASE_RACE_FILE="$_generation_base_race" P4B_TEST_BASE_RACE_AFTER=3 \
  P4B_TEST_BASE_POLICY_PATH="$WORK/cap-generation-stable.yml" \
  P4B_TEST_COMMENTS_JSON="$_cap_generation_after" P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-generation-stable.yml" "$_p4a_head" cap-only)" && rc=0 || rc=$?
[ "$rc" = 4 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = pr-policy-tuple-changed ] \
  && [ "$(cat "$_generation_base_race" 2>/dev/null || true)" = 3 ] \
  || bad="$bad barrier-base-authority-race(rc=$rc,out=$out)"

for _generation_scope in cap-only all; do
  _generation_race="$WORK/cap-generation-${_generation_scope}.count"
  rm -f "$_generation_race" "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_p4a_head.pending"
  out="$(P4B_TEST_COMMENTS_RACE_FILE="$_generation_race" \
    P4B_TEST_COMMENTS_CHANGE_AFTER=3 P4B_TEST_COMMENTS_JSON_AFTER="$_cap_generation_after" \
    P4B_TEST_BASE_POLICY_PATH="$WORK/cap-generation-fence.yml" P4B_TEST_COMMENTS_JSON='[]' \
    P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
    _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-generation-fence.yml" "$_p4a_head" "$_generation_scope")" && rc=0 || rc=$?
  [ "$rc" = 4 ] \
    && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
    && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = request-generation-changed ] \
    && [ "$(cat "$_generation_race" 2>/dev/null || true)" = 3 ] \
    || bad="$bad ${_generation_scope}-generation-race(rc=$rc,out=$out)"
done

_generation_race="$WORK/cap-generation-unreadable.count"
rm -f "$_generation_race"
out="$(P4B_TEST_COMMENTS_RACE_FILE="$_generation_race" P4B_TEST_COMMENTS_FAIL_AFTER=3 \
  P4B_TEST_BASE_POLICY_PATH="$WORK/cap-generation-fence.yml" P4B_TEST_COMMENTS_JSON='[]' \
  P4B_TEST_COMMIT_DATE='2026-08-01T00:00:00Z' \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/cap-generation-fence.yml" "$_p4a_head" cap-only)" && rc=0 || rc=$?
[ "$rc" = 4 ] \
  && [ "$(printf '%s' "$out" | jq -r .decision)" = error ] \
  && [ "$(printf '%s' "$out" | jq -r .request_budget.reason)" = request-generation-reread-failed ] \
  || bad="$bad unreadable-generation-fence(rc=$rc,out=$out)"

if [ -z "$bad" ]; then
  pass "#1305: changed or unreadable request generation cannot grant cap-only or expired full-barrier fallback authority"
else
  fail "#1305: request-generation authority fence wrong:$bad"
fi

# An account-blocked Codex must WAIVE, not hold. Phase 4b is the documented
# fallback for "4a unavailable", so holding the run behind a Codex that cannot
# report meant the automated leg could never serve that role — it waited out
# the whole budget and then paged a human (Codex P1 on #842).
bad=""
[ "$(p4b_barrier_class_codex 2)" = waived ]   || bad="$bad rc2-not-waived"
[ "$(p4b_barrier_class_codex 1)" = not-yet ]  || bad="$bad rc1"
[ "$(p4b_barrier_class_codex 0)" = reported ] || bad="$bad rc0"
[ "$(p4b_barrier_class_codex 3)" = escalate ] || bad="$bad rc3"
# End to end: a blocked Codex opens the barrier so the adapter can run.
out="$(_barrier 2 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad blocked-codex-held"
printf '%s' "$out" | jq -e '.codex == "waived"' >/dev/null 2>&1 || bad="$bad blocked-codex-class"
# ...but only where a Phase 4b APPROVED can actually clear gate (c). With the
# substitute disabled, waiving would let the leg post a review the merge gate
# rejects by design — a green run leaving the PR unmergeable (Codex P2 on #842).
cat >"$WORK/policy-nosub.yml" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: true
  max_wait_seconds: 100
codex:
  enabled: true
  allow_phase_4b_substitute: false
EOF
out="$(_barrier 2 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}' "$WORK/policy-nosub.yml")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad nosub-not-escalated"
printf '%s' "$out" | jq -e '.reason | test("allow_phase_4b_substitute")' >/dev/null 2>&1 \
  || bad="$bad nosub-reason"
if [ -z "$bad" ]; then
  pass "#842: an account-blocked Codex waives rather than holding, so the Phase 4b fallback can still run"
else
  fail "#842: blocked-Codex handling wrong:$bad"
fi

# #839: the routing above is only worth what it SAVES, and the saving is the
# whole `coderabbit.max_wait_seconds` budget (1245s in this repo) that a
# terminal account block used to burn before paging a human. Two properties
# that nothing asserted before — the issue's acceptance criteria 1-3 as
# BEHAVIOUR rather than as classifier arithmetic.
bad=""
_marker="$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.pending"
_cxlog="$WORK/stub-cx-invocation.log"

# A recording stub for the Codex delegate: same exit code, plus its argv and
# the three overrides the barrier is contracted to pass.
_barrier_recording_cx() { # <cx_rc> <cr_rc> <cr_json>
  rm -f "$_cxlog"
  cat >"$WORK/stub-cx.sh" <<EOF
#!/bin/sh
printf 'argv=%s\n' "\$*" >>"$_cxlog"
printf 'skip_ci=%s require_approval=%s allow_sub=%s\n' \\
  "\${CODEX_REVIEW_CHECK_SKIP_CI:-unset}" \\
  "\${CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD:-unset}" \\
  "\${CODEX_REVIEW_CHECK_ALLOW_PHASE_4B_SUBSTITUTE:-unset}" >>"$_cxlog"
exit $1
EOF
  printf "#!/bin/sh\nprintf '%%s' '%s'\nexit %s\n" "$3" "$2" >"$WORK/stub-cr.sh"
  chmod +x "$WORK/stub-cx.sh" "$WORK/stub-cr.sh"
  (
    export MERGEPATH_REVIEW_POLICY_PATH="$WORK/barrier-both.yml"
    export P4B_ACCT_STATE_DIR="$WORK/barrier-state"
    export P4B_CODEX_REVIEW_CHECK="$WORK/stub-cx.sh"
    export P4B_CODERABBIT_WAIT="$WORK/stub-cr.sh"
    export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
    export PATH="$WORK/barrier-bin:$PATH"
    p4b_same_head_barrier owner/repo 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rev-bot true
  )
}

# 1. The rc-2 CANNOT-REPORT contract is only OFFERED under
#    --diagnostic-signal-only, so the barrier has to actually ask for it. A
#    merge-gate caller passes none of this and keeps the unchanged 0/1/3
#    contract; if the barrier stopped passing the flag, the delegate would
#    answer 1 for a blocked account and the budget burn would silently return.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(_barrier_recording_cx 2 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
grep -q -- '--diagnostic-signal-only' "$_cxlog" || bad="$bad no-diagnostic-flag"
grep -q 'argv=.*--diagnostic-signal-only 7 owner/repo' "$_cxlog" || bad="$bad wrong-argv"
grep -q 'skip_ci=1 require_approval=1 allow_sub=false' "$_cxlog" || bad="$bad missing-overrides"

# 2. Criterion 1, as the thing the issue actually complains about: a blocked
#    Codex spends NO budget. The bounded-retry marker is where elapsed time
#    accumulates, so "no marker written for this head" IS "no wait started".
[ "$rc" = 0 ] || bad="$bad blocked-not-open"
[ ! -f "$_marker" ] || bad="$bad blocked-started-the-budget"

# 3. Criterion 2: absence of a Codex signal — no block marker — is still
#    not-yet, and DOES start the bounded wait. Without this the fix could be
#    "waive everything", which would let Phase 4b approve ahead of a Codex
#    round that simply had not landed yet.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(_barrier_recording_cx 1 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad absent-signal-not-pending"
[ "$(printf '%s' "$out" | jq -r .codex)" = "not-yet" ] || bad="$bad absent-signal-class"
[ -f "$_marker" ] || bad="$bad absent-signal-no-marker"
rm -rf "$WORK/barrier-state/phase-4b-barrier"

unset -f _barrier_recording_cx
if [ -z "$bad" ]; then
  pass "#839: the barrier requests the diagnostic contract and a terminal block opens it without starting the retry budget"
else
  fail "#839: blocked-Codex budget routing wrong:$bad"
fi

# Codex round-1 findings on #842, all four in one place.
bad=""
# 1. Head drift is detected BEFORE any trigger. The probe resolves the LIVE
#    head, so a mismatch means a push landed after $HEAD was captured;
#    triggering would spend the one permitted request on an unrelated head and
#    then hold until the whole budget expired.
out="$(_barrier 0 0 '{"head_sha":"pushed99"}')" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad drift-not-escalated"
printf '%s' "$out" | jq -e '.reason | test("head moved")' >/dev/null 2>&1 || bad="$bad drift-reason"
printf '%s' "$out" | jq -e '.trigger == "skipped"' >/dev/null 2>&1 || bad="$bad drift-triggered"

# 2. The request waits for Codex to be terminal. If Codex is still not-yet it
#    may yet force a push that discards this head and the request with it.
out="$(_barrier 1 7 'null')" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad codexnotyet-rc"
printf '%s' "$out" | jq -e '.trigger == "awaiting-codex"' >/dev/null 2>&1 || bad="$bad codexnotyet-trigger"

# 3. Once Codex IS terminal the arm proceeds to the trigger decision.
out="$(_barrier 0 7 'null')" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad codexdone-rc"
printf '%s' "$out" | jq -e '.trigger != "awaiting-codex"' >/dev/null 2>&1 || bad="$bad codexdone-blocked"

if [ -z "$bad" ]; then
  pass "#842: head drift escalates before any trigger, and the request waits for Codex to be terminal"
else
  fail "#842 trigger sequencing wrong:$bad"
fi

# --- #1178: a rate-limited CodeRabbit resolves against the Codex arm --------
#
# The composition half of the classifier assertions above. Every case uses the
# rc-7 probe shape the live #946 stall produced — observed=rate_limit on the
# head under review — and varies only the Codex delegate's exit code, because
# that is the whole decision.
bad=""
_ratelimited='{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"rate_limit"}}'
_marker="$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.pending"

# 1. Codex reported on this head ⇒ OPEN. The barrier's guarantee is that some
#    provider has read the head about to be approved, and Codex reporting is
#    exactly that. This is the rc-5 `waived` trade reached without the #489
#    failover having to have run: cls_cx == reported is strictly better
#    evidence than codex_failover_requested, which only says a request was
#    sent.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(_barrier 0 7 "$_ratelimited")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad codexreported-not-open"
printf '%s' "$out" | jq -e '.decision == "open"' >/dev/null 2>&1 || bad="$bad codexreported-decision"
# Acceptance criterion 2: the barrier's OWN output distinguishes "has not
# reviewed yet" from "cannot review". Before this the same state reported
# `not-yet` and the distinction lived only inside coderabbit-wait.sh.
printf '%s' "$out" | jq -e '.coderabbit == "rate-limited"' >/dev/null 2>&1 || bad="$bad codexreported-class"
# No wait was started, so nothing accumulates toward a budget that had
# nothing to wait for — the #839 routing.
[ ! -f "$_marker" ] || bad="$bad codexreported-started-budget"

# 2. #2120: account-blocked Codex (rc 2 ⇒ waived) permits adapter review.
#    The adapter itself is the external reviewer; corroboration is optional.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(_barrier 2 7 "$_ratelimited")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad codexwaived-not-open"
printf '%s' "$out" | jq -e '.decision == "open"' >/dev/null 2>&1 || bad="$bad codexwaived-decision"
printf '%s' "$out" | jq -e '.coderabbit == "rate-limited"' >/dev/null 2>&1 || bad="$bad codexwaived-class"
[ ! -f "$_marker" ] || bad="$bad codexwaived-started-budget"


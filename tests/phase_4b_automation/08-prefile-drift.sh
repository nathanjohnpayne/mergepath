# shellcheck shell=bash
# tests/phase_4b_automation/08-prefile-drift.sh: part 8 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 4891-5686 follow; concatenated bodies equal the unsplit suite (#3032) ---
# Keep the post-adapter pre-filing fence covered independently of the barrier's
# earlier head read: the barrier sees the reviewed head, then the next read
# observes drift before any post-review issue can be created.
PREFILE_DRIFT_ISSUE_LOG="$WORK/issue-prefile-drift.log"; : > "$PREFILE_DRIFT_ISSUE_LOG"
PREFILE_DRIFT_WRAPPER_LOG="$WORK/p4b674-prefile-drift-wrapper.log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$PREFILE_DRIFT_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$PREFILE_DRIFT_WRAPPER_LOG" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_HEAD2=dddddddddddddddddddddddddddddddddddddddd P4B_FAKE_LIVE_HEAD2_FROM=2 \
  bash "$ORCH" 1371 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "refusing to file post-review issues" \
   && [ "$(cat "$PREFILE_DRIFT_ISSUE_LOG.headreads" 2>/dev/null || printf 0)" -ge 2 ] \
   && ! grep -q '^ARGV ' "$PREFILE_DRIFT_ISSUE_LOG" \
   && ! grep -q 'pulls/.*/reviews' "$PREFILE_DRIFT_WRAPPER_LOG" 2>/dev/null; then
  pass "#674: post-adapter pre-filing fence refuses head drift before any issue or review write"
else fail "#674 post-adapter pre-filing head fence (rc=$rc): $out"; fi

# #674 round 1: a finding whose wording flags a RISK files under the `risk`
# label per policy step 9, not a hard-coded `observation`.
RISK_ISSUE_LOG="$WORK/issue-risk.log"; : > "$RISK_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-risk" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$RISK_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-risk-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 138 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && grep -q -- "--label risk" "$RISK_ISSUE_LOG" && ! grep -q -- "--label observation" "$RISK_ISSUE_LOG"; then
  pass "#674: risk-worded finding files under the risk label"
else fail "#674 risk classification (rc=$rc)"; fi

# #674 round 1: feedback_policy `ignore` tiers are never surfaced — no issue
# is filed for them, and the approval still posts.
POLICY_P3_IGNORE="$WORK/policy-p3-ignore.yml"
cat > "$POLICY_P3_IGNORE" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
feedback_policy:
  mode: by-priority
  priorities:
    p0: required
    p1: required
    p2: discretionary
    p3: ignore
phase_4b_automation:
  enabled: true
  mode: local
YAML
IGNORE_ISSUE_LOG="$WORK/issue-ignore.log"; : > "$IGNORE_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_P3_IGNORE" CODEX_BIN="$BIN/fake-codex-approve-p3" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$IGNORE_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-ignore-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 139 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = "true" ] && [ ! -s "$IGNORE_ISSUE_LOG" ]; then
  pass "#674: ignore-tier findings file nothing and the approval still posts"
else fail "#674 ignore-tier filter (rc=$rc): $out"; fi

# #674: token ownership lives in the identity-verifying author wrapper —
# filing succeeds with an ambient reviewer token in the environment and no
# preflight author PAT, and every write routes through gh-as-author.
KEYRING_ISSUE_LOG="$WORK/issue-keyring.log"; : > "$KEYRING_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  GH_TOKEN=ambient-reviewer-token P4B_ISSUE_LOG="$KEYRING_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$WORK/p4b674-keyring-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 142 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && grep -q "^VIA gh-as-author$" "$KEYRING_ISSUE_LOG" \
   && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = "true" ]; then
  pass "#674: filing under an ambient reviewer token routes through the author wrapper"
else fail "#674 wrapper token ownership (rc=$rc)"; fi

# #674 CodeRabbit Major: a dedup search ERROR fails the filing closed —
# never read as "no existing issue".
SEARCHFAIL_LOG="$WORK/issue-searchfail.log"; : > "$SEARCHFAIL_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$SEARCHFAIL_LOG" P4B_FAKE_SEARCH_FAIL=1 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$WORK/p4b674-searchfail-wrapper.log" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 148 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && printf '%s' "$out" | jq -r '.reason' | grep -q "issue filing failed" \
   && ! grep -q "^ARGV " "$SEARCHFAIL_LOG"; then
  pass "#674: dedup search error fails closed with no issue created"
else fail "#674 search-error fail-closed (rc=$rc): $out"; fi
[ ! -s "$WORK/p4b674-searchfail-wrapper.log" ] \
  && pass "#674: no review POST after a search error" || fail "#674: review POST attempted after search error"

# #674 round 2: a partial filing failure surfaces the already-filed refs in
# the fallback reason (the dedup marker makes a rerun reuse them).
PARTIAL_ISSUE_LOG="$WORK/issue-partial.log"; : > "$PARTIAL_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-2p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$PARTIAL_ISSUE_LOG" P4B_FAKE_ISSUE_FAIL_AFTER_1=1 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-partial-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 143 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && printf '%s' "$out" | jq -r '.reason' | grep -q "partial refs: #901"; then
  pass "#674: partial filing failure surfaces the orphan refs in the fallback"
else fail "#674 partial-orphan surfacing (rc=$rc): $out"; fi
grep -q "^CLOSE #901$" "$PARTIAL_ISSUE_LOG" \
  && pass "#674: partial orphans closed as superseded (round-4 self-cleanup)" || fail "#674: partial orphan not closed"
[ ! -s "$WORK/p4b674-partial-wrapper.log" ] \
  && pass "#674: no review POST after a partial filing failure" || fail "#674: review POST attempted after partial failure"

# #674 round 4: a head that drifts DURING filing refuses at the post-file
# recheck, and the just-filed issues are closed as superseded.
DRIFT2_ISSUE_LOG="$WORK/issue-drift2.log"; : > "$DRIFT2_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$DRIFT2_ISSUE_LOG" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_HEAD2=dddddddddddddddddddddddddddddddddddddddd P4B_FAKE_LIVE_HEAD2_FROM=3 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-drift2-wrapper.log" \
  bash "$ORCH" 145 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "changed while filing post-review issues" \
   && grep -q "^ARGV " "$DRIFT2_ISSUE_LOG" \
   && grep -q "^CLOSE #901$" "$DRIFT2_ISSUE_LOG"; then
  pass "#674: mid-filing head drift refuses and closes the filed issues"
else fail "#674 mid-filing drift cleanup (rc=$rc): $out"; fi
[ ! -s "$WORK/p4b674-drift2-wrapper.log" ] \
  && pass "#674: no review POST after mid-filing drift" || fail "#674: review POST attempted after mid-filing drift"

# #674 round 3: a mixed filed+ignored approval body claims filing only for
# the filed subset and names the suppressed remainder.
MIXED_ISSUE_LOG="$WORK/issue-mixed.log"; : > "$MIXED_ISSUE_LOG"
MIXED_BODY="$WORK/p4b674-mixed-body.txt"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_P3_IGNORE" CODEX_BIN="$BIN/fake-codex-approve-p2p3" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$MIXED_ISSUE_LOG" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-mixed-wrapper.log" \
  P4B_WRAPPER_BODY="$MIXED_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 144 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(grep -c '^ARGV ' "$MIXED_ISSUE_LOG")" = "1" ] \
   && grep -q "1 of the findings above were filed" "$MIXED_BODY" \
   && grep -q "ignore tiers and were deliberately not surfaced" "$MIXED_BODY"; then
  pass "#674: mixed approval body claims filing only for the filed subset"
else fail "#674 mixed filed/ignored body wording (rc=$rc)"; fi

# #674 round 5: a REUSED prior-run issue is never closed by this run's
# failure cleanup — only refs this invocation created are.
REUSE_ISSUE_LOG="$WORK/issue-reuse-fail.log"; : > "$REUSE_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-2p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$REUSE_ISSUE_LOG" \
  P4B_FAKE_EXISTING_ISSUE_ONCE=1 P4B_FAKE_ISSUE_FAIL=1 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-reuse-wrapper.log" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 146 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && ! grep -q "^CLOSE #777$" "$REUSE_ISSUE_LOG"; then
  pass "#674: reused prior-run issue is NOT closed by this run's failure cleanup"
else fail "#674 reused-ref protection (rc=$rc)"; fi

# #674 round 5: drift landing in the render window (after the post-file
# recheck, before the POST) still closes this run's filed issues.
LATE_ISSUE_LOG="$WORK/issue-late-drift.log"; : > "$LATE_ISSUE_LOG"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$LATE_ISSUE_LOG" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_HEAD2=dddddddddddddddddddddddddddddddddddddddd P4B_FAKE_LIVE_HEAD2_FROM=4 \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/p4b674-late-wrapper.log" \
  bash "$ORCH" 147 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "changed during review" \
   && grep -q "^CLOSE #901$" "$LATE_ISSUE_LOG"; then
  pass "#674: render-window drift closes this run's filed issues before refusing"
else fail "#674 late-drift cleanup (rc=$rc): $out"; fi
[ ! -s "$WORK/p4b674-late-wrapper.log" ] \
  && pass "#674: no review POST after render-window drift" || fail "#674: review POST attempted after late drift"

# #672 opt-out: post_review_issues: false restores the pre-#672 refusal.
POLICY_NO_ISSUES="$WORK/policy-no-issues.yml"
cat > "$POLICY_NO_ISSUES" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
phase_4b_automation:
  enabled: true
  mode: local
  post_review_issues: false
YAML
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_NO_ISSUES" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  bash "$ORCH" 136 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ] \
   && printf '%s' "$out" | jq -r '.reason' | grep -q "post_review_issues is false"; then
  pass "#672: post_review_issues: false restores the refusal"
else fail "#672 opt-out (rc=$rc): $out"; fi

# Stale-head guard: a non-dry-run APPROVED must re-read the live head and
# hard-stop before the wrapper writes if the reviewed SHA is no longer live.
echo "orchestrator — optional expected-base fence (#1475)"
P4B_EXPECTED_BASE="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
P4B_MOVED_BASE="cccccccccccccccccccccccccccccccccccccccc"

# A matching captured base preserves the ordinary approval path.
WRAPPER_LOG="$WORK/base-fence-success-wrapper.log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_BASE="$P4B_EXPECTED_BASE" \
  P4B_FAKE_LIVE_PAIR_COUNT="$WORK/base-fence-success.count" \
  bash "$ORCH" 14751 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha "$P4B_EXPECTED_BASE" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ -s "$WRAPPER_LOG" ] && [ "$(cat "$WORK/base-fence-success.count")" -ge 2 ]; then
  pass "expected base fence allows a coherent matching head/base pair"
else fail "expected base matching pair (rc=$rc, out=$out)"; fi

# The base can move while the adapter reasons without moving HEAD. The fence
# must refuse before filing any post-review observation or approval.
BASE_MOVE_EARLY_ISSUES="$WORK/base-fence-early-issues.log"
BASE_MOVE_EARLY_WRAPPER="$WORK/base-fence-early-wrapper.log"
: > "$BASE_MOVE_EARLY_ISSUES"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$BASE_MOVE_EARLY_ISSUES" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$BASE_MOVE_EARLY_WRAPPER" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_BASE="$P4B_EXPECTED_BASE" \
  P4B_FAKE_LIVE_BASE2="$P4B_MOVED_BASE" P4B_FAKE_LIVE_BASE2_FROM=3 P4B_FAKE_LIVE_PAIR_COUNT="$WORK/base-fence-early.count" \
  bash "$ORCH" 14752 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha "$P4B_EXPECTED_BASE" --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "PR base changed during review" \
   && [ ! -s "$BASE_MOVE_EARLY_ISSUES" ] && [ ! -e "$BASE_MOVE_EARLY_WRAPPER" ]; then
  pass "same-head base move during adapter work refuses before post-review filing"
else fail "early expected-base drift (rc=$rc, out=$out)"; fi

# A base move after filing but before the authority POST closes this run's
# just-created follow-up, matching the existing late-head-drift cleanup.
BASE_MOVE_LATE_ISSUES="$WORK/base-fence-late-issues.log"
BASE_MOVE_LATE_WRAPPER="$WORK/base-fence-late-wrapper.log"
: > "$BASE_MOVE_LATE_ISSUES"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve-p2" \
  OP_PREFLIGHT_AUTHOR_PAT=fake-author-pat P4B_ISSUE_LOG="$BASE_MOVE_LATE_ISSUES" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$BASE_MOVE_LATE_WRAPPER" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_BASE="$P4B_EXPECTED_BASE" \
  P4B_FAKE_LIVE_BASE2="$P4B_MOVED_BASE" P4B_FAKE_LIVE_BASE2_FROM=4 P4B_FAKE_LIVE_PAIR_COUNT="$WORK/base-fence-late.count" \
  bash "$ORCH" 14753 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha "$P4B_EXPECTED_BASE" --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "PR base changed during review" \
   && grep -q '^ARGV ' "$BASE_MOVE_LATE_ISSUES" && grep -q '^CLOSE #901$' "$BASE_MOVE_LATE_ISSUES" \
   && [ ! -e "$BASE_MOVE_LATE_WRAPPER" ]; then
  pass "pre-POST base fence closes raced post-review follow-ups before refusing"
else fail "late expected-base drift cleanup (rc=$rc, out=$out)"; fi

for base_case in unreadable malformed; do
  case "$base_case" in
    unreadable) base_env=(P4B_FAKE_LIVE_PAIR_FAIL=1) ;;
    malformed)  base_env=(P4B_FAKE_LIVE_PAIR_MALFORMED='not-a-base-pair') ;;
  esac
  set +e
  out="$(env PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
    "${base_env[@]}" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    bash "$ORCH" 14754 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha "$P4B_EXPECTED_BASE" --diff-file "$DIFF" 2>/dev/null)"; rc=$?
  set -e
  if [ "$rc" = 3 ] && [ -z "$out" ]; then
    pass "expected base fence fails closed when the live pair is $base_case"
  else fail "expected base $base_case pair (rc=$rc, out=$out)"; fi
done

set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  bash "$ORCH" 14756 --repo o/r --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha '' --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && [ -z "$out" ]; then
  pass "explicit empty expected-base argument fails validation instead of disabling the fence"
else fail "empty expected-base validation (rc=$rc, out=$out)"; fi

set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  bash "$ORCH" 14757 --repo o/r --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --expected-base-sha 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && [ -z "$out" ]; then
  pass "missing expected-base argument fails validation instead of a shell shift error"
else fail "missing expected-base validation (rc=$rc, out=$out)"; fi

# Every review now captures a coherent base/head pair, including callers
# that omit the optional expected-base assertion. Unreadable input refuses.
WRAPPER_LOG="$WORK/base-fence-absent-wrapper.log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" \
  P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_PAIR_FAIL=1 \
  bash "$ORCH" 14755 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && [ -z "$out" ] && [ ! -e "$WRAPPER_LOG" ]; then
  pass "absent expected-base flag still requires coherent immutable input"
else fail "absent expected-base compatibility (rc=$rc, out=$out)"; fi

WRAPPER_LOG="$WORK/wrapper.log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_FAKE_LIVE_HEAD=dddddddddddddddddddddddddddddddddddddddd \
  bash "$ORCH" 127 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && [ -z "$out" ] && [ ! -e "$WRAPPER_LOG" ]; then
  pass "live head drift before posting → authority stop, no review write"
else fail "stale-head guard (rc=$rc, out=$out, wrapper_log=$(test -e "$WRAPPER_LOG" && cat "$WRAPPER_LOG" || true))"; fi

# A findings-free approval has no issue-filing reads between the barrier and
# post_review. Make the barrier's first head read succeed, then drift on the
# second read so this case reaches the final pre-POST head fence directly.
NO_FINDINGS_DRIFT_LOG="$WORK/no-findings-prepost-drift.log"; : > "$NO_FINDINGS_DRIFT_LOG"
NO_FINDINGS_DRIFT_WRAPPER="$WORK/no-findings-prepost-drift-wrapper.log"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_ISSUE_LOG="$NO_FINDINGS_DRIFT_LOG" P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" \
  P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$NO_FINDINGS_DRIFT_WRAPPER" \
  P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_LIVE_HEAD2=dddddddddddddddddddddddddddddddddddddddd P4B_FAKE_LIVE_HEAD2_FROM=2 \
  bash "$ORCH" 1271 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>&1)"; rc=$?
set -e
if [ "$rc" = 3 ] \
   && printf '%s' "$out" | grep -q "PR head changed during review" \
   && [ "$(cat "$NO_FINDINGS_DRIFT_LOG.headreads" 2>/dev/null || printf 0)" -ge 2 ] \
   && ! grep -q '^ARGV ' "$NO_FINDINGS_DRIFT_LOG" \
   && ! grep -q 'pulls/.*/reviews' "$NO_FINDINGS_DRIFT_WRAPPER" 2>/dev/null; then
  pass "findings-free post-adapter pre-POST fence refuses head drift before review write"
else fail "findings-free post-adapter pre-POST head fence (rc=$rc): $out"; fi

WRAPPER_LOG="$WORK/wrapper-success.log"
WRAPPER_BODY="$WORK/wrapper-success-body.md"
WRAPPER_PAYLOAD="$WORK/wrapper-success-payload.json"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  OP_PREFLIGHT_REVIEWER_PAT=wrong-current-agent-token P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_WRAPPER_BODY="$WRAPPER_BODY" P4B_WRAPPER_PAYLOAD="$WRAPPER_PAYLOAD" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 129 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = "true" ] \
   && grep -q -- "api repos/o/r/pulls/129/reviews --method POST --input" "$WRAPPER_LOG" \
   && jq -e '.commit_id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .event == "APPROVE"' "$WRAPPER_PAYLOAD" >/dev/null \
   && grep -q -- "OP_PREFLIGHT_REVIEWER_PAT=$" "$WRAPPER_LOG" \
   && grep -q -- "Reviewed head: \`aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\`" "$WRAPPER_BODY" \
   && grep -q -- "Reviewer identity: \`nathanpayne-codex\`" "$WRAPPER_BODY" \
   && grep -q -- "Adapter runs: \`1\`" "$WRAPPER_BODY" \
   && grep -q -- "Token usage: not exposed by adapter/CLI" "$WRAPPER_BODY" \
   && grep -q -- "Model-internal turn count: not exposed" "$WRAPPER_BODY"; then
  pass "posted approval pins reviewed head, unsets stale preferred reviewer PAT, and records review metadata"
else fail "success review metadata (rc=$rc, out=$out, log=$(test -e "$WRAPPER_LOG" && cat "$WRAPPER_LOG" || true), body=$(test -e "$WRAPPER_BODY" && cat "$WRAPPER_BODY" || true))"; fi

WRAPPER_LOG="$WORK/wrapper-mismatch.log"
WRAPPER_BODY="$WORK/wrapper-mismatch-body.md"
WRAPPER_PAYLOAD="$WORK/wrapper-mismatch-payload.json"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_WRAPPER_BODY="$WRAPPER_BODY" P4B_WRAPPER_PAYLOAD="$WRAPPER_PAYLOAD" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa P4B_FAKE_CREATED_REVIEW_HEAD=def456 \
  bash "$ORCH" 132 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 3 ] && jq -e '.commit_id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .event == "APPROVE"' "$WRAPPER_PAYLOAD" >/dev/null; then
  pass "created review commit mismatch fails closed after pinned API post"
else fail "created-review commit mismatch (rc=$rc, out=$out, payload=$(test -e "$WRAPPER_PAYLOAD" && cat "$WRAPPER_PAYLOAD" || true))"; fi

WRAPPER_LOG="$WORK/wrapper-usage.log"
WRAPPER_BODY="$WORK/wrapper-usage-body.md"
WRAPPER_PAYLOAD="$WORK/wrapper-usage-payload.json"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CLAUDE_BIN="$BIN/fake-claude-approve-usage" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WRAPPER_LOG" P4B_WRAPPER_BODY="$WRAPPER_BODY" P4B_WRAPPER_PAYLOAD="$WRAPPER_PAYLOAD" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 130 --repo o/r --author codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.token_count')" = "150" ] \
   && [ "$(printf '%s' "$out" | jq -r '.usage_source')" = "claude-json-envelope" ] \
   && [ "$(printf '%s' "$out" | jq -r 'has("validated_verdict")')" = "false" ] \
   && jq -e '.commit_id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .event == "APPROVE"' "$WRAPPER_PAYLOAD" >/dev/null \
   && grep -q -- "Reviewer identity: \`nathanpayne-claude\`" "$WRAPPER_BODY" \
   && grep -q -- "Token usage: \`150\` tokens (source: \`claude-json-envelope\`)" "$WRAPPER_BODY"; then
  pass "posted approval retains token usage and omits dry-run-only verdict data"
else fail "success review token usage (rc=$rc, out=$out, log=$(test -e "$WRAPPER_LOG" && cat "$WRAPPER_LOG" || true), body=$(test -e "$WRAPPER_BODY" && cat "$WRAPPER_BODY" || true))"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-sleep" \
  P4B_ADAPTER_TIMEOUT_SECONDS=1 P4B_REVIEW_CLI_TIMEOUT_SECONDS=0 \
  bash "$ORCH" 128 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.reason')" = "adapter timed out after 1s" ]; then
  pass "orchestrator times out hung adapter and falls back"
else fail "orchestrator adapter timeout (rc=$rc): $out"; fi

# Forced reviewer override must still preserve the cross-agent invariant.
set +e
MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 133 --repo o/r --author codex --reviewer nathanpayne-codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 3 ] && pass "forced reviewer matching author rejected with exit 3" \
  || fail "forced same-agent reviewer should exit 3 (got $rc)"

# No adapter for the selected reviewer (cursor) → manual fallback, exit 4
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  bash "$ORCH" 126 --repo o/r --author claude --reviewer nathanpayne-cursor --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ]; then
  pass "unsupported reviewer (cursor, no adapter) → manual fallback (exit 4)"
else fail "unsupported-reviewer path (rc=$rc): $out"; fi

# Bad PR# → exit 3
set +e
bash "$ORCH" abc --repo o/r >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 3 ] && pass "non-integer PR# rejected with exit 3" || fail "bad PR# should exit 3 (got $rc)"

# ===========================================================================
echo "lib.sh — timeout/effort resolvers (#589)"
# ===========================================================================
cat > "$WORK/policy-te.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  adapter_timeout_seconds: 1200
  codex_timeout_seconds: 120
  codex_effort: high
  claude_effort: xhigh
YAML
cat > "$WORK/policy-te-defaults.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
YAML
cat > "$WORK/policy-te-t1.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  adapter_timeout_seconds: 1
YAML
cat > "$WORK/policy-te-bad-timeout.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  codex_timeout_seconds: abc
YAML
cat > "$WORK/policy-te-range.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  adapter_timeout_seconds: 99999
YAML
cat > "$WORK/policy-te-bad-effort.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  codex_effort: bogus
YAML

export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-defaults.yml"
r="$(p4b_resolve_adapter_timeout codex)"; [ "$r" = 900 ] && pass "timeout defaults to 900 when unset" || fail "timeout default -> $r"
r="$(p4b_resolve_adapter_effort claude)"; [ "$r" = medium ] && pass "claude effort defaults to medium" || fail "claude effort default -> $r"
r="$(p4b_resolve_adapter_effort codex)"; [ -z "$r" ] && pass "codex effort defaults to empty (CLI default)" || fail "codex effort default -> [$r]"

export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te.yml"
r="$(p4b_resolve_adapter_timeout codex)"; [ "$r" = 120 ] && pass "codex per-adapter timeout override (120)" || fail "codex timeout override -> $r"
r="$(p4b_resolve_adapter_timeout claude)"; [ "$r" = 1200 ] && pass "claude falls back to shared timeout (1200)" || fail "claude shared timeout -> $r"
r="$(p4b_resolve_adapter_effort codex)"; [ "$r" = high ] && pass "codex effort from policy (high)" || fail "codex effort -> $r"
r="$(p4b_resolve_adapter_effort claude)"; [ "$r" = xhigh ] && pass "claude effort from policy (xhigh)" || fail "claude effort -> $r"

export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-bad-timeout.yml"
set +e; p4b_resolve_adapter_timeout codex >/dev/null 2>&1; rc=$?; set -e
[ "$rc" != 0 ] && pass "non-integer timeout rejected (fail closed)" || fail "non-integer timeout accepted"
export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-range.yml"
set +e; p4b_resolve_adapter_timeout codex >/dev/null 2>&1; rc=$?; set -e
[ "$rc" != 0 ] && pass "out-of-range timeout (99999 > 3600) rejected" || fail "out-of-range timeout accepted"
export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-bad-effort.yml"
set +e; p4b_resolve_adapter_effort codex >/dev/null 2>&1; rc=$?; set -e
[ "$rc" != 0 ] && pass "invalid codex effort rejected (fail closed)" || fail "invalid codex effort accepted"
unset MERGEPATH_REVIEW_POLICY_PATH

# ===========================================================================
echo "adapters — configurable effort (#589)"
# ===========================================================================
# These fakes read the effort off their OWN argv (which survives the adapter's
# env -i allowlist, unlike an env var) and echo it back in the verdict summary,
# so the test can assert what the adapter actually passed to the CLI.
mk_fake fake-codex-effort \
  "eff=none; prev=''
for a in \"\$@\"; do
  if [ \"\$prev\" = '-c' ]; then case \"\$a\" in model_reasoning_effort=*) eff=\"\${a#model_reasoning_effort=}\";; esac; fi
  prev=\"\$a\"
done
printf '{\"verdict\":\"APPROVED\",\"summary\":\"effort=%s\",\"findings\":[]}' \"\$eff\""
mk_fake fake-claude-effort \
  "eff=none; prev=''
for a in \"\$@\"; do
  if [ \"\$prev\" = '--effort' ]; then eff=\"\$a\"; fi
  prev=\"\$a\"
done
printf '{\"verdict\":\"APPROVED\",\"summary\":\"effort=%s\",\"findings\":[]}' \"\$eff\""

set +e
out="$(P4B_CODEX_EFFORT=high CODEX_BIN="$BIN/fake-codex-effort" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.summary')" = "effort=high" ]; then
  pass "codex adapter passes -c model_reasoning_effort=<v> when P4B_CODEX_EFFORT set"
else fail "codex effort wiring (rc=$rc, out=$out)"; fi

set +e
out="$(CODEX_BIN="$BIN/fake-codex-effort" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.summary')" = "effort=none" ]; then
  pass "codex adapter omits the effort flag when unset (CLI default / no-op)"
else fail "codex effort default (rc=$rc, out=$out)"; fi

set +e
P4B_CODEX_EFFORT=bogus CODEX_BIN="$BIN/fake-codex-effort" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 3 ] && pass "codex adapter rejects invalid effort with exit 3" || fail "codex invalid effort should exit 3 (got $rc)"

set +e
out="$(P4B_CLAUDE_EFFORT=high CLAUDE_BIN="$BIN/fake-claude-effort" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.summary')" = "effort=high" ]; then
  pass "claude adapter passes --effort <v> when P4B_CLAUDE_EFFORT set (no adapter edit)"
else fail "claude effort wiring (rc=$rc, out=$out)"; fi

# ===========================================================================
echo "orchestrator — policy-driven timeout/effort (#589)"
# ===========================================================================
# End-to-end: a non-dry-run post captures the review body. The codex fake
# echoes the effort it saw (effort=high) into the verdict summary, so the
# posted body proves policy → orchestrator → env → adapter → CLI arg wiring.
EFFORT_BODY="$WORK/orch-effort-body.md"
set +e
out="$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te.yml" CODEX_BIN="$BIN/fake-codex-effort" \
  P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_GH_AS_AUTHOR="$BIN/fake-gh-as-author" P4B_WRAPPER_LOG="$WORK/orch-effort-wrapper.log" P4B_WRAPPER_BODY="$EFFORT_BODY" P4B_FAKE_LIVE_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$ORCH" 140 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.reviewer_effort')" = "high" ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapter_timeout_seconds')" = "120" ] \
   && grep -q "effort=high" "$EFFORT_BODY" \
   && grep -q -- "Reviewer effort: \`high\`" "$EFFORT_BODY"; then
  pass "orchestrator resolves codex effort=high + timeout=120 from policy and wires them end-to-end"
else fail "orchestrator policy codex effort/timeout (rc=$rc, out=$out, body=$(test -e "$EFFORT_BODY" && cat "$EFFORT_BODY" || true))"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te.yml" CLAUDE_BIN="$BIN/fake-claude-effort" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 141 --repo o/r --author codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.reviewer_effort')" = "xhigh" ]; then
  pass "orchestrator resolves claude effort=xhigh from policy (author=codex → reviewer claude)"
else fail "orchestrator policy claude effort (rc=$rc, out=$out)"; fi

# Outer bound is policy-driven: disable the inner CLI timeout (env 0) so only
# the policy-resolved outer bound fires deterministically on the 5s sleep.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-t1.yml" P4B_REVIEW_CLI_TIMEOUT_SECONDS=0 CODEX_BIN="$BIN/fake-codex-sleep" \
  bash "$ORCH" 142 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && [ "$(printf '%s' "$out" | jq -r '.reason')" = "adapter timed out after 1s" ]; then
  pass "orchestrator outer timeout is policy-driven (adapter_timeout_seconds=1 → exit 4)"
else fail "orchestrator policy timeout (rc=$rc, out=$out)"; fi

set +e
MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-bad-timeout.yml" CODEX_BIN="$BIN/fake-codex-approve" \
  bash "$ORCH" 143 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 3 ] && pass "orchestrator fails closed (exit 3) on invalid policy timeout" || fail "invalid policy timeout should exit 3 (got $rc)"

set +e
MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-bad-effort.yml" CODEX_BIN="$BIN/fake-codex-approve" \
  bash "$ORCH" 144 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 3 ] && pass "orchestrator fails closed (exit 3) on invalid policy effort" || fail "invalid policy effort should exit 3 (got $rc)"

# ===========================================================================
echo "collect-enablement-evidence.sh (#586)"
# ===========================================================================
EVI="$ROOT/scripts/phase-4b/collect-enablement-evidence.sh"
[ -x "$EVI" ] && pass "evidence script present and executable" || fail "evidence script missing/not executable: $EVI"
mk_fake fake-codex-evi \
  "if [ \"\${1:-}\" = '--version' ]; then echo 'codex-cli 1.2.3-evi'; exit 0; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
mk_fake fake-claude-evi \
  "if [ \"\${1:-}\" = '--version' ]; then echo 'claude 4.5.6-evi'; exit 0; fi
jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}' '{type:\"result\",result:\$r,session_id:\"t\"}'"

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --no-dry-run)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.ready')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapters.codex.version')" = "codex-cli 1.2.3-evi" ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapters.claude.plan_auth_ok')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.api_key_env.any_set')" = "false" ]; then
  pass "evidence: READY (versions + plan auth + no API keys) → exit 0"
else fail "evidence READY (rc=$rc): $out"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" OPENAI_API_KEY=sk-should-block \
  bash "$EVI" --json --no-dry-run)"; rc=$?
set -e
if [ "$rc" = 1 ] \
   && [ "$(printf '%s' "$out" | jq -r '.ready')" = "false" ] \
   && [ "$(printf '%s' "$out" | jq -r '.api_key_env.OPENAI_API_KEY')" = "SET" ] \
   && ! printf '%s' "$out" | grep -q "sk-should-block"; then
  pass "evidence: a SET API-key env var → BLOCKED (exit 1), value never printed"
else fail "evidence BLOCKED-by-key (rc=$rc): $out"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_API" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_API" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --no-dry-run)"; rc=$?
set -e
if [ "$rc" = 1 ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapters.codex.plan_auth_ok')" = "false" ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapters.claude.plan_auth_ok')" = "false" ]; then
  pass "evidence: no plan-authed CLI (API-key auth) → BLOCKED (exit 1)"
else fail "evidence BLOCKED-by-auth (rc=$rc): $out"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.adapters.codex.dry_run')" = "rc=0 verdict=APPROVED" ]; then
  pass "evidence: dry-run runs the adapter and reports its verdict"
else fail "evidence dry-run (rc=$rc): $out"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --no-dry-run)"; rc=$?
set -e
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q "ENABLEMENT READINESS: READY" && printf '%s' "$out" | grep -q "Phase 4b enablement evidence"; then
  pass "evidence: markdown report renders the readiness verdict"
else fail "evidence markdown (rc=$rc): $out"; fi

# ===========================================================================
echo "phase-4b — #598 Codex review fixes (P2/P3)"
# ===========================================================================
cat > "$WORK/policy-xhigh.yml" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
  codex_effort: xhigh
YAML

# (1) xhigh is a valid Codex model_reasoning_effort (#598 P2). Resolver + adapter.
export MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-xhigh.yml"
r="$(p4b_resolve_adapter_effort codex)"; [ "$r" = xhigh ] && pass "resolver accepts codex effort xhigh" || fail "codex xhigh resolver -> $r"
unset MERGEPATH_REVIEW_POLICY_PATH
set +e
out="$(P4B_CODEX_EFFORT=xhigh CODEX_BIN="$BIN/fake-codex-effort" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.summary')" = "effort=xhigh" ]; then
  pass "codex adapter accepts + passes xhigh effort"
else fail "codex xhigh adapter (rc=$rc, out=$out)"; fi

# (2) A P4B_ADAPTER_TIMEOUT_SECONDS override extends BOTH the outer bound AND the
# adapter's inner CLI timeout (#598 P2). policy=1s would kill a 2s CLI under the
# old bug; override=12s must let it complete, with margin for CLI startup.
mk_fake fake-codex-sleep2 \
  "sleep 2
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-t1.yml" P4B_ADAPTER_TIMEOUT_SECONDS=12 CODEX_BIN="$BIN/fake-codex-sleep2" \
  bash "$ORCH" 150 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.adapter_timeout_seconds')" = "12" ]; then
  pass "P4B_ADAPTER_TIMEOUT_SECONDS override reaches the adapter inner timeout (2s CLI survives policy=1s)"
else fail "timeout override propagation (rc=$rc, out=$out)"; fi

# PR-backed evidence probes capture bytes instead of asking adapters to fetch.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" CLAUDE_BIN="$BIN/fake-claude-approve-p2-usage" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
  bash "$EVI" --repo o/r --pr 150 --json 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.ready == true' >/dev/null; then
  pass "PR-backed enablement evidence supplies immutable diff bytes"
else fail "PR-backed evidence capture (rc=$rc): $out"; fi

# (3) An explicit P4B_CODEX_EFFORT override is what the adapter runs, so the
# recorded reviewer_effort must reflect the override, not the policy (#598 P3).
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te.yml" P4B_CODEX_EFFORT=low CODEX_BIN="$BIN/fake-codex-effort" \
  bash "$ORCH" 151 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.reviewer_effort')" = "low" ]; then
  pass "orchestrator records the effective effort override (low), not policy (high)"
else fail "effective effort recording (rc=$rc, out=$out)"; fi

# (4)+(5) evidence dry-run runs under the resolved settings, and readiness
# blocks on a failed dry-run / invalid config (#598 P2).
mk_fake fake-codex-evi-effort \
  "if [ \"\${1:-}\" = '--version' ]; then echo 'codex-cli 1.2.3-evi'; exit 0; fi
seen=0; prev=''
for a in \"\$@\"; do if [ \"\$prev\" = '-c' ] && [ \"\$a\" = 'model_reasoning_effort=high' ]; then seen=1; fi; prev=\"\$a\"; done
if [ \"\$seen\" = 1 ]; then printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'; else echo MISSING-EFFORT >&2; exit 4; fi"

# With policy codex_effort=high, the evidence dry-run applies it, so the
# effort-requiring fake approves and readiness stays READY.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te.yml" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi-effort" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.ready')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.adapters.codex.dry_run')" = "rc=0 verdict=APPROVED" ]; then
  pass "evidence dry-run applies the resolved codex effort (high) to the adapter"
else fail "evidence dry-run resolved settings (rc=$rc): $out"; fi

# With policy that does NOT set codex_effort, the same fake fails (no high), the
# dry-run fails, and readiness flips to BLOCKED.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi-effort" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 1 ] \
   && [ "$(printf '%s' "$out" | jq -r '.ready')" = "false" ] \
   && printf '%s' "$out" | jq -r '.blockers' | grep -q "codex dry-run failed"; then
  pass "evidence readiness BLOCKS on a failed requested dry-run"
else fail "evidence dry-run failure blocks readiness (rc=$rc): $out"; fi

# An INVALID resolver value for an authed direction blocks readiness even
# without a dry-run.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-te-bad-timeout.yml" P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT" P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN" \
  CODEX_BIN="$BIN/fake-codex-evi" CLAUDE_BIN="$BIN/fake-claude-evi" \
  env -u OPENAI_API_KEY -u CODEX_API_KEY -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN bash "$EVI" --json --no-dry-run)"; rc=$?
set -e
if [ "$rc" = 1 ] \
   && [ "$(printf '%s' "$out" | jq -r '.ready')" = "false" ] \
   && printf '%s' "$out" | jq -r '.blockers' | grep -q "codex config resolves INVALID"; then
  pass "evidence readiness BLOCKS on an INVALID resolved config"
else fail "evidence invalid-config blocks readiness (rc=$rc): $out"; fi

# --- #814 same-head provider barrier machinery -----------------------------
#
# Additive helpers with no callers yet; the barrier itself lands separately.
# These pin the properties that decide whether a barrier built on them can be
# opened wrongly.


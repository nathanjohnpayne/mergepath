# shellcheck shell=bash
# tests/phase_4b_automation/09-barrier-machinery.sh: part 9 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 5687-6379 follow; concatenated bodies equal the unsplit suite (#3032) ---
# shellcheck source=../scripts/phase-4b/lib.sh
. "$LIB"

cat >"$WORK/policy-barrier.yml" <<'EOF'
coderabbit:
  severity_gate:
    enabled: true
  max_wait_seconds: 900
codex:
  p1_gate:
    enabled: true
  enabled: false
phase_4b_automation:
  enabled: true
EOF

# Direct-child scoping. coderabbit has NO top-level `enabled`, only a nested
# severity_gate.enabled: a flat scan returns that nested true and the barrier
# would guard on a sub-gate toggle it was never meant to read. codex has both,
# and the direct child (false) must win over p1_gate.enabled (true).
_bp() { MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-barrier.yml" p4b_policy_block_field "$1" "$2"; }
if [ -z "$(_bp coderabbit enabled)" ] \
   && [ "$(_bp codex enabled)" = "false" ] \
   && [ "$(_bp coderabbit max_wait_seconds)" = "900" ]; then
  pass "#814: block reader matches only DIRECT children — a nested sub-gate enabled never masquerades as the master switch"
else
  fail "#814: block reader leaked a nested key (coderabbit.enabled='$(_bp coderabbit enabled)' codex.enabled='$(_bp codex enabled)')"
fi

if [ "$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-barrier.yml" p4b_automation_field enabled)" = "true" ]; then
  pass "#814: p4b_automation_field still reads its own block through the generalized reader"
else
  fail "#814: p4b_automation_field regressed after generalization"
fi

# #2913: the block reader reads the parsed policy. The line-oriented awk
# reader it replaced matched only an unquoted, block-style `field:` key, so a
# quoted key or a flow mapping read as unset: `allow_phase_4b_substitute:
# false` read as not-false and the barrier treated the substitute as allowed.
# LEGACY_P4B_BLOCK_AWK is that reader, kept as the mutation baseline.
LEGACY_P4B_BLOCK_AWK='
  /^[^[:space:]#]/ {
    if ($0 ~ "^" block ":") { inblk=1; child_indent=-1; next }
    inblk=0
  }
  inblk {
    if ($0 ~ /^[[:space:]]*(#|$)/) next
    indent = match($0, /[^[:space:]]/) - 1
    if (child_indent < 0) child_indent = indent
    if (indent > child_indent) next
    if ($1 == field":") {
      sub(/^[[:space:]]*[^:]+:[[:space:]]*/, "", $0)
      gsub(/^["\047]/, "", $0)
      gsub(/["\047][[:space:]]*(#.*)?$/, "", $0)
      gsub(/[[:space:]]*#.*$/, "", $0)
      sub(/[[:space:]]+$/, "", $0)
      print; exit
    }
  }
'
# _bp2913 <yaml> <block> <field> <kind> -> "rc=<n> val=<value>"
_bp2913() {
  local rc=0 val
  printf '%b\n' "$1" >"$WORK/policy-2913.yml"
  val="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-2913.yml" p4b_policy_block_field "$2" "$3" "$4" 2>/dev/null)" || rc=$?
  printf 'rc=%s val=%s' "$rc" "$val"
}
bad=""
while IFS='|' read -r label yaml block field kind want; do
  got="$(_bp2913 "$yaml" "$block" "$field" "$kind")"
  [ "$got" = "rc=0 val=$want" ] || bad="$bad [$label: $block.$field -> '$got', want '$want']"
  legacy="$(awk -v block="$block" -v field="$field" "$LEGACY_P4B_BLOCK_AWK" "$WORK/policy-2913.yml")"
  [ "$legacy" != "$want" ] || bad="$bad [$label: the legacy reader already reads $block.$field, the case proves nothing]"
done <<'CASES'
quoted key|codex:\n  "allow_phase_4b_substitute": false|codex|allow_phase_4b_substitute|bool|false
single-quoted key|codex:\n  'enabled': false|codex|enabled|bool|false
flow mapping|codex: {allow_phase_4b_substitute: false, enabled: true}|codex|allow_phase_4b_substitute|bool|false
flow mapping|codex: {"enabled": false}|codex|enabled|bool|false
flow mapping|coderabbit: {enabled: false, bot_login: "cr-custom[bot]"}|coderabbit|bot_login|string|cr-custom[bot]
quoted key|coderabbit:\n  "max_wait_seconds": 600|coderabbit|max_wait_seconds|scalar|600
flow mapping|phase_4b_automation: {enabled: true, mode: local}|phase_4b_automation|enabled|bool|true
CASES
if [ -z "$bad" ]; then
  pass "#2913: quoted keys and flow mappings read through p4b_policy_block_field, and the legacy awk reader misreads every case"
else
  fail "#2913: block reader spellings:$bad"
fi

# Direct-child scoping survives in flow style, and absent keys stay empty.
bad=""
[ "$(_bp2913 'codex: {p1_gate: {enabled: true}}' codex enabled bool)" = "rc=0 val=" ] || bad="$bad nested-flow"
[ "$(_bp2913 'codex:' codex enabled bool)" = "rc=0 val=" ] || bad="$bad null-block"
[ "$(_bp2913 'other: 1' codex enabled bool)" = "rc=0 val=" ] || bad="$bad absent-block"
[ -z "$bad" ] && pass "#2913: a nested flow-style enabled never reads as the master switch; an absent key or block stays empty" \
  || fail "#2913: absent/nested reads:$bad"

# Refusals: a policy that cannot be parsed, a non-mapping block, or a value
# of the wrong kind returns 1 instead of the caller's default.
bad=""
while IFS='|' read -r label yaml block field kind; do
  got="$(_bp2913 "$yaml" "$block" "$field" "$kind")"
  [ "$got" = "rc=1 val=" ] || bad="$bad [$label -> '$got']"
done <<'CASES'
unparseable|codex:\n  enabled: [unclosed|codex|enabled|bool
non-mapping block|codex: false|codex|allow_phase_4b_substitute|bool
list value|codex:\n  allow_phase_4b_substitute: [false]|codex|allow_phase_4b_substitute|bool
null value|codex:\n  allow_phase_4b_substitute:|codex|allow_phase_4b_substitute|bool
non-boolean|coderabbit: {enabled: maybe}|coderabbit|enabled|bool
CASES
[ -z "$bad" ] && pass "#2913: unreadable policy values refuse (rc 1) instead of defaulting" \
  || fail "#2913: refusals:$bad"
# No parser loaded: refuse rather than read every field as unset.
got="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-barrier.yml" bash -c '
  . "$1"; unset -f policy_json_field; p4b_policy_block_field codex enabled bool' _ "$LIB" 2>&1)" && rc=0 || rc=$?
if [ "$rc" = 1 ] && grep -q 'feedback-policy-helpers.sh is not loaded' <<<"$got"; then
  pass "#2913: without the policy parser the block reader refuses"
else
  fail "#2913: block reader without a parser: rc=$rc out=$got"
fi

# The barrier itself. A flow-style policy that disables Codex and forbids the
# substitute escalates before any probe (the legacy reader read both as
# unset and ran the Codex arm); an unparseable policy is a barrier error
# (rc 4), so no review authority follows.
printf '%s\n' 'codex: {"enabled": false, allow_phase_4b_substitute: false}' 'coderabbit: {enabled: false}' \
  >"$WORK/policy-2913-barrier.yml"
rc=0
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-2913-barrier.yml" P4B_ACCT_STATE_DIR="$WORK/state-2913" \
  p4b_same_head_barrier owner/repo 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rev-bot true 2>/dev/null)" || rc=$?
if [ "$rc" = 2 ] && printf '%s' "$out" | jq -e '.decision == "escalate" and (.reason | test("Codex is disabled and codex.allow_phase_4b_substitute=false"))' >/dev/null; then
  pass "#2913: a flow-style codex block that forbids the substitute escalates the barrier"
else
  fail "#2913: flow-style substitute=false barrier: rc=$rc out=$out"
fi
legacy="$(awk -v block=codex -v field=allow_phase_4b_substitute "$LEGACY_P4B_BLOCK_AWK" "$WORK/policy-2913-barrier.yml")"
[ -z "$legacy" ] && pass "#2913 mutation: the legacy reader reads that substitute as unset (allowed), so the case detects a regression" \
  || fail "#2913 mutation: the legacy reader already reads the flow-style substitute ('$legacy')"
printf 'codex:\n  enabled: [unclosed\n' >"$WORK/policy-2913-broken.yml"
rc=0
out="$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-2913-broken.yml" P4B_ACCT_STATE_DIR="$WORK/state-2913" \
  p4b_same_head_barrier owner/repo 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rev-bot true 2>/dev/null)" || rc=$?
if [ "$rc" = 4 ] && printf '%s' "$out" | jq -e '.decision == "error" and .codex_evidence == "policy-unreadable"' >/dev/null; then
  pass "#2913: an unparseable policy is a barrier error (rc 4), never the enabled/substitute defaults"
else
  fail "#2913: unparseable-policy barrier: rc=$rc out=$out"
fi

# Terminality. Only reported / will-not-report may open a barrier.
_cr() { p4b_barrier_class_coderabbit aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$1" "$2"; }
bad=""
[ "$(_cr 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" = reported ]        || bad="$bad rc0-match"
# rc 2 is NOT a report. In --probe mode it is the one verdict the probe makes:
# a blocking marker carried solely by the PR-level summary, which #823 emits
# precisely because no required gate dispositions that class. The barrier is
# the only reader of that signal, so it escalates to a human rather than
# opening and letting an approval post over it (Codex P1 on #842).
[ "$(_cr 2 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" = escalate ]        || bad="$bad rc2-summary-only"
[ "$(_cr 2 '{"head_sha":"stale99"}')" = escalate ]       || bad="$bad rc2-stale"
# A terminal rc anchored on an OLDER head is a stale clearance — the #794 shape.
[ "$(_cr 0 '{"head_sha":"old999"}')" = not-yet ]         || bad="$bad rc0-stale"
[ "$(_cr 0 '{}')" = not-yet ]                            || bad="$bad rc0-nohead"
# EVERY exit-6 skip is not-yet. draft and non-base-branch are PR-level states
# that can change WITHOUT the head changing — marking a draft ready or
# retargeting the base makes CodeRabbit review that same head, possibly after
# the Phase 4b approval has posted, which is the ordering race this barrier
# exists to prevent (Codex P1 on #835). paused is the same shape, and an
# unmodelled reason must never open a barrier.
[ "$(_cr 6 '{"skip_reason":"draft"}')" = not-yet ]           || bad="$bad rc6-draft"
[ "$(_cr 6 '{"skip_reason":"non-base-branch"}')" = not-yet ] || bad="$bad rc6-nonbase"
[ "$(_cr 6 '{"skip_reason":"paused"}')" = not-yet ]          || bad="$bad rc6-paused"
[ "$(_cr 6 '{"skip_reason":"unmodelled"}')" = not-yet ]      || bad="$bad rc6-unknown"
[ "$(_cr 7 '{}')" = not-yet ]                            || bad="$bad rc7"
[ "$(_cr 4 '{}')" = not-yet ]                            || bad="$bad rc4"
# #869 review-objects channel (head-anchored, completion-corroborated AND
# temporally correlated — P1s on #875): an rc-7 probe whose evidence is a
# HEAD-pinned review OBJECT (endpoint "reviews") opens the barrier ONLY
# alongside a per-SHA StatusContext success (probe.context_state) whose
# refresh time (probe.context_updated_at) is at-or-after the object's own
# review.submitted_at. The object proves head identity; the status proves
# the run completed; the ordering proves the two belong to the SAME run.
# On #866 a fair-use limit note appended to the finished-review reply masked
# the summary publication while coderabbitai[bot] had two COMMENTED reviews
# on the exact head and a per-SHA success postdating them, and the barrier
# held not-yet until it escalated.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"awaiting-summary","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = reported ] \
                                                         || bad="$bad rc7-review-object-ctx"
# At-or-after is inclusive: a status refreshed the same second as the
# object still corroborates it.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"awaiting-summary","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:06Z"}}')" = reported ] \
                                                         || bad="$bad rc7-review-object-eqctx"
# Observed-state precedence (P1 round 3 on #875): an ACTIVE adverse state
# named by the probe — a pending rate-limit / pause / in-progress notice
# beneath the review object — asserts CodeRabbit is NOT done here, and a
# postdating spurious success (#595) must not outrank it. Otherwise-valid
# evidence with an adverse observed stays not-yet; so does a missing or
# unmodelled observed (fail closed).
#
# `rate_limit` is the one adverse value that no longer says not-yet (#1178).
# It still does not OPEN — which is all the #875 precedence rule ever
# asserted — but it now carries its own class, because a refusal and a delay
# need different handling and only the composer can choose between them.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"rate_limit","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = rate-limited ] \
                                                         || bad="$bad rc7-observed-ratelimit"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"paused","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-observed-paused"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"in_progress","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-observed-inprogress"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-observed-missing"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"someday-new-state","context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-observed-unmodelled"
# A BARE just-posted review object must NOT open the barrier (P1 on #875):
# the PR-level summary still in flight can carry the ONLY blocking marker
# (the #535 summary-only class, e.g. the auto-pause note), and the probe
# returns rc 7 observed=awaiting-summary for that state on purpose. Missing
# context_state — including the trust-opted-out null — and every
# non-success state stay not-yet.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-bare"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"observed":"awaiting-summary","context_state":null,"context_updated_at":null}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-nullctx"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"missing","context_updated_at":null}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-missingctx"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"pending","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-pendingctx"
# The same-SHA rerun shape (#875 round 2): a success whose refresh time
# PREDATES the review object belongs to the PREVIOUS run against this sha —
# the new object's summary and status refresh are still pending, so the
# stale success must not open the barrier past them.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:00Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-stalectx"
# Either half of the correlation missing, or unparseable, fails closed —
# an old probe emission (no submitted_at / no context_updated_at) keeps
# the pre-#869 bounded wait.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-nosubmitted"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-noctxat"
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"not-a-date"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-badts"
# Stale-head evidence must not clear even fully corroborated — the same
# #794 posture as rc 0.
[ "$(_cr 7 '{"head_sha":"old999","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-review-object-stale"
# "issues" evidence on rc 7 is a pending notice or a prior-head summary,
# never head-anchored terminality — a correlated context success cannot
# upgrade it.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9982,"endpoint":"issues","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc7-issues-evidence"
# The channel is probe-only: a polling timeout (rc 4) never carries
# review-object evidence, and unmodelled shapes must not open the barrier.
[ "$(_cr 4 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{"id":9988,"endpoint":"reviews","submitted_at":"2026-06-04T00:00:06Z"},"probe":{"context_state":"success","context_description":"Review completed","context_updated_at":"2026-06-04T00:00:07Z"}}')" = not-yet ] \
                                                         || bad="$bad rc4-no-channel"
# rc 5 is only an escalation when the #489 failover did NOT engage. When it
# did, AGENTS.md step 5 makes the stall a non-blocking note and the Codex arm
# owns terminality; escalating anyway forces a manual fallback on every
# rate-limited run where the failover worked (Codex P2 on #835, raised twice).
[ "$(_cr 5 '{}')" = escalate ]                                    || bad="$bad rc5"
[ "$(_cr 5 '{"codex_failover_requested":false}')" = escalate ]    || bad="$bad rc5-nofailover"
# WAIVED, not not-yet: not-yet still blocks until the budget expires and then
# escalates, which is the manual fallback the failover exists to avoid. The arm
# has to actually open, with the Codex arm carrying the ordering from there.
[ "$(_cr 5 '{"codex_failover_requested":true}')" = waived ]       || bad="$bad rc5-failover"
[ "$(_cr 3 '{}')" = escalate ]                           || bad="$bad rc3"
# #1178. The probe's rate_limit is the PROBE-mode sibling of rc 5, and it must
# reach a decision the same way. Three properties of the classifier half:
#
# 1. It is its own class, never `not-yet`. The barrier can neither trigger on
#    rate_limit (should_trigger declines) nor reach the polling retry from
#    --probe, so the bounded wait it used to buy could not be satisfied by
#    anything the run was allowed to do.
[ "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"rate_limit"}}')" = rate-limited ] \
                                                         || bad="$bad rc7-ratelimit-bare"
# 2. NOT head-anchored, unlike the `reported` conjunction. A rate limit is
#    provider-level state, the same shape as a pause; head identity is the
#    composer's drift check to make, and an old probe payload with no
#    head_sha must not fall back to a wait that cannot end.
[ "$(_cr 7 '{"probe":{"observed":"rate_limit"}}')" = rate-limited ] \
                                                         || bad="$bad rc7-ratelimit-nohead"
[ "$(_cr 7 '{"head_sha":"old999","probe":{"observed":"rate_limit"}}')" = rate-limited ] \
                                                         || bad="$bad rc7-ratelimit-staleheadev"
# 3. It never opens the barrier on its own. `rate-limited` is not in the
#    reported / will-not-report / waived family, so the composition below is
#    the only thing that can turn it into an `open`.
case "$(_cr 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"rate_limit"}}')" in
  reported|will-not-report|waived) bad="$bad rc7-ratelimit-opens" ;;
esac
# The class is probe-shaped and must not leak into the polling rcs, whose own
# rate-limit contract (rc 5) is unchanged and asserted above.
[ "$(_cr 4 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"rate_limit"}}')" = not-yet ] \
                                                         || bad="$bad rc4-ratelimit-leak"
[ "$(p4b_barrier_class_codex 0)" = reported ]            || bad="$bad codex0"
[ "$(p4b_barrier_class_codex 1)" = not-yet ]             || bad="$bad codex1"
[ "$(p4b_barrier_class_codex 3)" = escalate ]            || bad="$bad codex3"
if [ -z "$bad" ]; then
  pass "#814: no rc opens the barrier except a head-matched report; every exit-6 skip and every stale head reads NOT-YET"
else
  fail "#814: terminality misclassified:$bad"
fi

# Bounded not-yet retry. The marker records only "this checkout began waiting
# at T" — terminality never comes from it — so both tamper directions must
# fail safe.
export P4B_ACCT_STATE_DIR="$WORK/barrier-state"
# Claims no longer live under the checkout's state dir (#858) — they live under
# a shared per-user root so two checkouts contend for the same one. Pin it into
# $WORK for the whole barrier section: without this the suite would write into
# the developer's real ~/.local/state, and a stale claim there could make a
# later live run decline.
export P4B_CLAIM_DIR="$WORK/barrier-claims"
_mk() { p4b_barrier_marker_path owner/repo 99 headsha; }
bad=""
[ "$(p4b_barrier_note_pending owner/repo 99 headsha)" = "0" ] || bad="$bad first"
printf '%s\n' "$(( $(date +%s) - 600 ))" >"$(_mk)"
[ "$(p4b_barrier_note_pending owner/repo 99 headsha)" -ge 590 ] || bad="$bad elapsed"
# A future-dated marker must restart the budget, never go negative — which
# would otherwise read as a huge elapsed and escalate immediately.
printf '%s\n' "$(( $(date +%s) + 9000 ))" >"$(_mk)"
[ "$(p4b_barrier_note_pending owner/repo 99 headsha)" = "0" ] || bad="$bad future"
# A garbage marker must not crash — and must be REPAIRED, not merely tolerated.
# Returning 0 without rewriting it means every later one-shot invocation reads
# the same invalid value and reports zero elapsed again, so the bounded retry
# never exhausts and the manual fallback is never reached (Codex P2 on #835).
# The first version of this assertion checked only the return value and so
# pinned the defect as correct.
printf 'not-a-number\n' >"$(_mk)"
[ "$(p4b_barrier_note_pending owner/repo 99 headsha)" = "0" ] || bad="$bad garbage"
case "$(cat "$(_mk)" 2>/dev/null)" in ''|*[!0-9]*) bad="$bad garbage-not-repaired" ;; esac
# Same for a future-dated marker: the clock must be restarted ON DISK.
printf '%s\n' "$(( $(date +%s) + 9000 ))" >"$(_mk)"
[ "$(p4b_barrier_note_pending owner/repo 99 headsha)" = "0" ] || bad="$bad future2"
[ "$(cat "$(_mk)" 2>/dev/null)" -le "$(date +%s)" ] || bad="$bad future-not-repaired"
p4b_barrier_clear_pending owner/repo 99 headsha
[ ! -f "$(_mk)" ] || bad="$bad clear"
# A different head gets its own budget rather than inheriting the last one.
[ "$(p4b_barrier_note_pending owner/repo 99 otherhead)" = "0" ] || bad="$bad perhead"
if [ -z "$bad" ]; then
  pass "#814: pending budget is per-head, restarts on a future/garbage marker, and clears"
else
  fail "#814: pending budget misbehaved:$bad"
fi

# #840: DIGIT-ONLY is not the same as USABLE. The `''|*[!0-9]*` guard above
# passes all three of these, and each then breaks a different way, so each is
# asserted on the value AND on the repair — a return-value-only assertion
# pinned the #835 defect as correct once already.
bad=""
_canon() { p4b_barrier_canon_epoch "$1" 2>/dev/null || printf 'INVALID'; }
# Canonicalisation itself: `[ -gt ]` reads base 10, `$(( ))` reads a leading
# zero as OCTAL, so the two comparisons in note_pending disagreed.
[ "$(_canon 0755)" = "755" ]      || bad="$bad canon-octal"
[ "$(_canon 0899)" = "899" ]      || bad="$bad canon-not-octal"
[ "$(_canon 0000)" = "0" ]        || bad="$bad canon-all-zero"
[ "$(_canon 1786000000)" = "1786000000" ] || bad="$bad canon-plain"
[ "$(_canon '')" = "INVALID" ]    || bad="$bad canon-empty"
[ "$(_canon 12ab)" = "INVALID" ]  || bad="$bad canon-nonnumeric"
# Wider than int64: `[ -gt ]` errors "integer expression expected" and the
# arithmetic wraps NEGATIVE, which reads as "barely started" — unbounded wait.
[ "$(_canon 999999999999999999999999999999)" = "INVALID" ] || bad="$bad canon-oversized"
[ "$(_canon 999999999999999999)" = "999999999999999999" ]  || bad="$bad canon-int64-edge"
# End to end through note_pending. Measured on origin/main: `0755` yielded an
# elapsed of ~1.79e9 (octal 493 subtracted from now) and left the marker
# unrepaired, so EVERY retry exhausted the budget and paged a human; `0899`
# failed the arithmetic outright and returned non-zero with no elapsed; the
# 30-digit value returned a negative elapsed. All three must now read 0 and
# leave a plausible epoch on disk.
for _v in 0755 0899 999999999999999999999999999999 42; do
  printf '%s\n' "$_v" >"$(_mk)"
  _rc=0
  _el="$(p4b_barrier_note_pending owner/repo 99 headsha 2>/dev/null)" || _rc=$?
  [ "$_rc" = 0 ] || bad="$bad rc-$_v"
  [ "$_el" = "0" ] || bad="$bad elapsed-$_v=$_el"
  _on_disk="$(cat "$(_mk)" 2>/dev/null)"
  case "$_on_disk" in
    ''|*[!0-9]*) bad="$bad repair-$_v" ;;
    *) [ "$_on_disk" -ge 1000000000 ] || bad="$bad floor-$_v=$_on_disk" ;;
  esac
done
# The case the plausibility floor CANNOT catch, and the reason the leading-zero
# strip is load-bearing on its own: a genuine recent epoch that acquired a
# leading zero. Base 10 accepts it and it clears the floor, so it is treated as
# a live wait — but as an octal literal it contains an 8, so the SUBTRACTION
# errors out and note_pending returns non-zero with no elapsed at all.
printf '0%s\n' "$(( $(date +%s) - 600 ))" >"$(_mk)"
_rc=0
_el="$(p4b_barrier_note_pending owner/repo 99 headsha 2>/dev/null)" || _rc=$?
[ "$_rc" = 0 ] || bad="$bad rc-leading-zero-recent"
case "$_el" in
  ''|*[!0-9]*) bad="$bad elapsed-leading-zero-recent='$_el'" ;;
  *) { [ "$_el" -ge 590 ] && [ "$_el" -le 700 ]; } || bad="$bad elapsed-leading-zero-recent=$_el" ;;
esac
if [ -z "$bad" ]; then
  pass "#840: a digit-only but unusable marker epoch is canonicalised, range-checked and REPAIRED, never subtracted"
else
  fail "#840: marker epoch canonicalisation wrong:$bad"
fi

# The marker must never land in the working tree when the state dir is set —
# lib.sh must not depend on accounting.sh being loaded for that.
if [ -d "$WORK/barrier-state/phase-4b-barrier" ] && [ ! -d "$ROOT/.mergepath/phase-4b-barrier" ]; then
  pass "#814: markers honour P4B_ACCT_STATE_DIR without accounting.sh loaded (no working-tree writes)"
else
  fail "#814: marker path ignored the state-dir override"
fi

if [ "$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/policy-barrier.yml" p4b_barrier_budget_seconds)" = "900" ] \
   && [ "$(MERGEPATH_REVIEW_POLICY_PATH="$WORK/nonexistent.yml" p4b_barrier_budget_seconds)" = "1245" ]; then
  pass "#814: budget reads coderabbit.max_wait_seconds and defaults rather than failing closed"
else
  fail "#814: budget resolution wrong"
fi

# --- #814 barrier composition and the CodeRabbit trigger --------------------

# Idempotency is anchored on a SHA-bearing marker AND the reviewer identity.
# An unscoped body search is forgeable and cannot establish that automation
# spent the head's one request.
bad=""
_m="$(p4b_barrier_trigger_marker deadbee)"
case "$_m" in *deadbee*) ;; *) bad="$bad marker-lacks-sha" ;; esac
_mine="[{\"user\":{\"login\":\"rev-bot\"},\"body\":\"@coderabbitai review $_m\"}]"
_forged="[{\"user\":{\"login\":\"someone-else\"},\"body\":\"@coderabbitai review $_m\"}]"
_oldhead="[{\"user\":{\"login\":\"rev-bot\"},\"body\":\"$(p4b_barrier_trigger_marker otherhd)\"}]"
p4b_barrier_trigger_posted deadbee rev-bot "$_mine"     || bad="$bad own-marker-missed"
! p4b_barrier_trigger_posted deadbee rev-bot "$_forged" || bad="$bad forged-author-accepted"
! p4b_barrier_trigger_posted deadbee rev-bot "$_oldhead"|| bad="$bad wrong-head-accepted"
! p4b_barrier_trigger_posted deadbee rev-bot '[]'       || bad="$bad empty-accepted"
if [ -z "$bad" ]; then
  pass "#814: trigger idempotency requires this head's marker AND the reviewer identity"
else
  fail "#814: trigger idempotency wrong:$bad"
fi

# #1085: Phase 4a's ordinary timeout must survive process/checkout boundaries
# without making an unrequested head look terminal. The durable evidence is an
# author-owned, exact-head PR comment bound to the author-owned trigger it
# timed out waiting on. This table is pure so malformed/forged/stale evidence
# is pinned independently of the live API reader below.
_p4a_head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
_p4a_old=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
_p4a_author=nathanjohnpayne
_p4a_trigger_id=4101
_p4a_marker_id=4102
_p4a_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_p4a_head trigger_comment_id=$_p4a_trigger_id -->"
_p4a_old_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_p4a_old trigger_comment_id=$_p4a_trigger_id -->"
_p4a_comments() { # marker_body marker_author [include_trigger]
  jq -cn --arg marker "$1" --arg who "$2" --arg author "$_p4a_author" \
    --argjson include "${3:-true}" --argjson tid "$_p4a_trigger_id" \
    --argjson mid "$_p4a_marker_id" '
    ((if $include then [{id:$tid,user:{login:$author},body:"@codex review",created_at:"2026-08-30T00:00:00Z"}] else [] end)
     + [{id:$mid,user:{login:$who},body:$marker,created_at:"2026-08-30T00:15:00Z"}])'
}
_p4a_state() {
  local out
  out="$(codex_phase4a_timeout_marker_state "$1" "$_p4a_author" "$2" 2>/dev/null)" \
    || out='{"state":"missing-helper"}'
  printf '%s' "$out" | jq -r '.state // "invalid-json"' 2>/dev/null || printf 'invalid-json'
}

bad=""
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author")"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad current"
[ "$(_p4a_state "$_p4a_head" '[]')" = none ] || bad="$bad none"
_comments="$(jq -cn --arg who "$_p4a_author" --argjson id "$_p4a_trigger_id" \
  '[{id:$id,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:00:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = none ] || bad="$bad trigger-still-pending"
_comments="$(_p4a_comments "$_p4a_old_marker" "$_p4a_author")"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = stale ] || bad="$bad stale"
_comments="$(_p4a_comments "$_p4a_marker" someone-else)"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = none ] || bad="$bad forged-author"
_comments="$(_p4a_comments '<!-- mergepath-phase-4a-terminal:v2 provider=codex outcome=timeout head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa trigger_comment_id=4101 -->' "$_p4a_author")"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad unknown-version"
_comments="$(_p4a_comments "quoted: $_p4a_marker" "$_p4a_author")"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = none ] || bad="$bad quoted"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" false)"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad missing-trigger"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c '.[0].user.login = "someone-else"')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad wrong-author-trigger"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c '.[0].body = "@codex review please"')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad nonexact-trigger"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c '.[0].created_at = "2026-08-30T00:20:00Z"')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad later-trigger"
_comments="$(jq -cn --argjson one "$(_p4a_comments "$_p4a_marker" "$_p4a_author")" '$one + [$one[1] + {id:4103}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad idempotent-duplicate"
# A later exact author trigger on the same unchanged head starts a new review
# attempt. The old timeout is truthful history, but it may no longer waive the
# provider while that newer attempt is in flight (#1085 follow-up).
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c --arg who "$_p4a_author" \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = superseded ] || bad="$bad later-trigger-did-not-supersede"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c --arg who "$_p4a_author" \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:15:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = superseded ] || bad="$bad same-second-later-trigger"
# A marker posted after trigger B still cannot waive B by referring back to A.
# Comparing only comments with ids greater than the marker misses this shape.
_p4a_late_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_p4a_head trigger_comment_id=4101 -->"
_comments="$(jq -cn --arg who "$_p4a_author" --arg marker "$_p4a_late_marker" '
  [{id:4101,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:00:00Z"},
   {id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"},
   {id:4104,user:{login:$who},body:$marker,created_at:"2026-08-30T00:30:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = superseded ] || bad="$bad earlier-new-trigger-did-not-supersede"
_comments="$(printf '%s' "$_comments" | jq -c 'reverse')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = superseded ] || bad="$bad api-order-changed-latest-trigger"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c \
  '. + [{id:4103,user:{login:"nathanpayne-codex"},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad reviewer-trigger-superseded"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c --arg who "$_p4a_author" \
  '. + [{id:4103,user:{login:$who},body:"@codex review please",created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad nonexact-trigger-superseded"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c --arg who "$_p4a_author" \
  '. + [{id:4103,user:{login:$who},body:"@codex review\n",created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad normalized-nonexact-trigger-superseded"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c --arg who "$_p4a_author" \
  '. + [{id:"bad",user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad malformed-trigger-metadata-ignored"
_p4a_new_marker="<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=$_p4a_head trigger_comment_id=4103 -->"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c \
  --arg who "$_p4a_author" --arg marker "$_p4a_new_marker" \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"},
        {id:4104,user:{login:$who},body:$marker,created_at:"2026-08-30T00:30:00Z"}]')"
_state="$(codex_phase4a_timeout_marker_state "$_p4a_head" "$_p4a_author" "$_comments")"
[ "$(printf '%s' "$_state" | jq -r '.state')" = current ] || bad="$bad replacement-marker-not-current"
[ "$(printf '%s' "$_state" | jq -r '.trigger_comment_id')" = 4103 ] || bad="$bad replacement-marker-wrong-trigger"
# A future-version marker with the same canonical field envelope can be
# scoped to its claimed head without understanding that version's semantics.
# It must remain fail-closed on the head it names, but must not permanently
# wedge every later head or override an independently valid current record.
_p4a_old_v2="<!-- mergepath-phase-4a-terminal:v2 provider=codex outcome=timeout head=$_p4a_old trigger_comment_id=$_p4a_trigger_id -->"
_comments="$(_p4a_comments "$_p4a_old_v2" "$_p4a_author")"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = stale ] || bad="$bad stale-future-version"
_comments="$(jq -cn \
  --argjson current "$(_p4a_comments "$_p4a_marker" "$_p4a_author")" \
  --arg old_v2 "$_p4a_old_v2" --arg who "$_p4a_author" \
  '$current + [{id:4103,user:{login:$who},body:$old_v2,created_at:"2026-08-29T00:15:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad stale-future-overrode-current"
_comments="$(jq -cn \
  --argjson current "$(_p4a_comments "$_p4a_marker" "$_p4a_author")" \
  --arg marker "<!-- mergepath-phase-4a-terminal:damaged -->" --arg who "$_p4a_author" \
  '$current + [{id:4103,user:{login:$who},body:$marker,created_at:"2026-08-29T00:15:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = current ] || bad="$bad damaged-history-overrode-current"
_comments="$(jq -cn \
  --argjson current "$(_p4a_comments "$_p4a_marker" "$_p4a_author")" \
  --arg head "$_p4a_head" --arg who "$_p4a_author" \
  '$current + [{id:4103,user:{login:$who},body:("<!-- mergepath-phase-4a-terminal:v1 provider=codex outcome=timeout head=" + $head + " trigger_comment_id=4999 -->"),created_at:"2026-08-30T00:16:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad bad-binding-lost-to-current"
_comments="$(_p4a_comments "$_p4a_marker" "$_p4a_author" | jq -c \
  --arg who "$_p4a_author" --arg prefix "<!-- mergepath-phase-4a-terminal:" \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"},
        {id:4104,user:{login:$who},body:($prefix + "damaged -->"),created_at:"2026-08-30T00:17:00Z"}]')"
[ "$(_p4a_state "$_p4a_head" "$_comments")" = malformed ] || bad="$bad malformed-current-sibling-lost-to-superseded"
if [ -z "$bad" ]; then
  pass "#1085: Phase 4a timeout evidence is exact-head, author/trigger-bound, and fail-closed on malformed input"
else
  fail "#1085: Phase 4a timeout evidence classification wrong:$bad"
fi
unset -f _p4a_comments _p4a_state

# Never re-ask a provider that is already working or has already refused:
# both spend from the same pool the barrier exists to conserve.
bad=""
for _o in none summary-without-head-review; do
  p4b_barrier_should_trigger "$_o" || bad="$bad missing-$_o"
done
for _o in in_progress rate_limit paused awaiting-summary terminal "" bogus-future-state; do
  ! p4b_barrier_should_trigger "$_o" || bad="$bad triggers-on-${_o:-empty}"
done
if [ -z "$bad" ]; then
  pass "#814: trigger fires only where nobody has asked about this head; never on rate_limit/in_progress/paused"
else
  fail "#814: trigger decision table wrong:$bad"
fi

# Composition. Stubs stand in for both provider CLIs; `gh` is stubbed on PATH
# so nothing reaches the network, and dry=true so no trigger is ever posted.
mkdir -p "$WORK/barrier-bin" "$WORK/barrier-state"
cat >"$WORK/barrier-bin/gh" <<'EOF'
#!/bin/sh
set -eu
[ "${1:-}" = api ] || exit 99
shift
endpoint=${1:-}
[ "$endpoint" = --paginate ] && { shift; endpoint=${1:-}; }
# (#2771) Codex Review Summary edit history: P4B_TEST_SUMMARY_EDITS is the
# userContentEdits connection (default: no edits, so only the live body).
# Only that query: other GraphQL reads (force-push heads, #2591) keep their
# own handling below.
_summary_query=false
for a in "$@"; do case "$a" in *userContentEdits*) _summary_query=true ;; esac; done
# Both GraphQL reads carry userContentEdits; the comment-history one (#2888)
# also names pullRequest. The force-push-heads query (#2591) names
# pullRequest but not userContentEdits, and keeps its own handling below.
_comment_history_query=false
for a in "$@"; do case "$a" in *pullRequest*userContentEdits*|*userContentEdits*pullRequest*) _comment_history_query=true ;; esac; done
[ "$_comment_history_query" != true ] || _summary_query=false
if [ "$endpoint" = graphql ] && [ "$_comment_history_query" = true ]; then
  # The PR comments' edit metadata (p4b_comment_history_snapshot): default
  # the served comments, none ever edited.
  history_default="$(printf '%s' "${P4B_TEST_COMMENTS_JSON-[]}" | jq -c '{data:{repository:{pullRequest:{comments:{pageInfo:{hasNextPage:false,endCursor:null},
    nodes:[ .[] | {fullDatabaseId:(.id|tostring),author:{login:(.user.login // "")},lastEditedAt:null,userContentEdits:{totalCount:0,nodes:[]}} ]}}}}}')"
  printf '%s\n' "${P4B_TEST_COMMENT_HISTORY:-$history_default}"
  exit 0
fi
if [ "$endpoint" = graphql ] && [ "$_summary_query" = true ]; then
  [ "${P4B_TEST_SUMMARY_EDITS_FAIL:-false}" != true ] || exit 1
  # A brace inside ${var:-word} would end the expansion early.
  edits_default='{"totalCount":0,"nodes":[]}'
  printf '{"data":{"node":{"userContentEdits":%s}}}\n' "${P4B_TEST_SUMMARY_EDITS:-$edits_default}"
  exit 0
fi
# (#1143) The orchestrator reads the PR body on every run; the one orchestrator
# case that runs with this bin on PATH needs a contract-valid one. Barrier
# reads never carry a `.body` filter, so this cannot shadow them.
for a in "$@"; do
  case "$a" in
    *'.body'*) printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n'; exit 0 ;;
  esac
done
# `gh api ... --jq EXPR` applies EXPR to the response; emulate that so the
# fixtures below are documents, not per-expression answers.
jqexpr=""
prev=""
for a in "$@"; do
  [ "$prev" = --jq ] && jqexpr=$a
  prev=$a
done
emit() {
  if [ -n "$jqexpr" ]; then printf '%s' "$1" | jq -rc "$jqexpr"; else printf '%s\n' "$1"; fi
}
case "$endpoint" in
  repos/owner/repo/issues/7/comments)
    comments_json=${P4B_TEST_COMMENTS_JSON-[]}
    if [ -n "${P4B_TEST_COMMENTS_RACE_FILE:-}" ]; then
      cn=$(cat "$P4B_TEST_COMMENTS_RACE_FILE" 2>/dev/null || printf 0)
      cn=$((cn + 1)); printf '%s\n' "$cn" >"$P4B_TEST_COMMENTS_RACE_FILE"
      [ "$cn" -lt "${P4B_TEST_COMMENTS_FAIL_AFTER:-999}" ] || exit 42
      if [ "$cn" -ge "${P4B_TEST_COMMENTS_CHANGE_AFTER:-999}" ]; then
        comments_json=${P4B_TEST_COMMENTS_JSON_AFTER-$comments_json}
      fi
    fi
    [ "${P4B_TEST_COMMENTS_FAIL:-false}" != true ] || exit 42
    printf '%s\n' "$comments_json" ;;
  repos/owner/repo/issues/7/timeline)
    printf '%s\n' "${P4B_TEST_TIMELINE_JSON-[]}" ;;
  # #2591: the GraphQL force-push timeline; empty unless a case sets it.
  graphql)
    no_force_push='{"data":{"repository":{"pullRequest":{"timelineItems":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}'
    printf '%s\n' "${P4B_TEST_GRAPHQL_JSON:-$no_force_push}" ;;
  repos/owner/repo/compare/*)
    # #1335: the carry-forward's changed-file set, bound to the head by the
    # compare range. Content never matters (the fingerprint delegate is
    # stubbed); the failure and file-count knobs do.
    [ "${P4B_TEST_FILES_FAIL:-false}" != true ] || exit 42
    emit "$(jq -nc --argjson n "${P4B_TEST_COMPARE_COUNT:-1}" '{files: [range($n) | {filename: "scripts/x\(.).sh"}]}')" ;;
  repos/owner/repo/commits/*)
    # #1335: a commit's tree, for the CodeRabbit-config identity. The tree sha
    # IS the commit sha here, which keeps the per-commit config knob simple.
    [ "${P4B_TEST_CFG_FAIL:-false}" != true ] || exit 42
    sha=${endpoint##*/}
    emit "{\"commit\":{\"committer\":{\"date\":\"${P4B_TEST_COMMIT_DATE:-2026-09-26T00:00:00Z}\"},\"tree\":{\"sha\":\"$sha\"}}}" ;;
  repos/owner/repo/git/trees/*)
    # P4B_TEST_CFG_<tree> is the .coderabbit.yml blob at that commit
    # (default: the same blob everywhere; "none" = no config file).
    # P4B_TEST_CFG_MODE_<tree> is its git mode (default a regular file).
    tree=${endpoint##*/}
    eval "blob=\${P4B_TEST_CFG_$tree:-cfgsame}"
    eval "mode=\${P4B_TEST_CFG_MODE_$tree:-100644}"
    if [ "$blob" = none ]; then
      emit '{"tree":[{"path":"README.md","mode":"100644","type":"blob","sha":"r"}]}'
    else
      emit "{\"tree\":[{\"path\":\"README.md\",\"mode\":\"100644\",\"type\":\"blob\",\"sha\":\"r\"},{\"path\":\".coderabbit.yml\",\"mode\":\"$mode\",\"type\":\"blob\",\"sha\":\"$blob\"}]}"
    fi ;;
  repos/owner/repo/pulls/7|repos/o/r/pulls/814)
    head_sha=${P4B_TEST_LIVE_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}
    if [ -n "${P4B_TEST_HEAD_RACE_FILE:-}" ]; then
      hn=$(cat "$P4B_TEST_HEAD_RACE_FILE" 2>/dev/null || printf 0)
      hn=$((hn + 1)); printf '%s\n' "$hn" >"$P4B_TEST_HEAD_RACE_FILE"
      [ "$hn" -lt "${P4B_TEST_HEAD_RACE_AFTER:-1}" ] || head_sha=${P4B_TEST_LIVE_HEAD_AFTER:-def456}
    fi
    base_sha=${P4B_TEST_BASE_SHA:-3333333333333333333333333333333333333333}
    if [ -n "${P4B_TEST_BASE_RACE_FILE:-}" ]; then
      n=$(cat "$P4B_TEST_BASE_RACE_FILE" 2>/dev/null || printf 0)
      n=$((n + 1)); printf '%s\n' "$n" >"$P4B_TEST_BASE_RACE_FILE"
      [ "$n" -lt "${P4B_TEST_BASE_RACE_AFTER:-2}" ] \
        || base_sha=${P4B_TEST_BASE_SHA_AFTER:-4444444444444444444444444444444444444444}
    fi
    emit "{\"head\":{\"sha\":\"$head_sha\"},\"base\":{\"ref\":\"${P4B_TEST_BASE_REF:-main}\",\"sha\":\"$base_sha\",\"repo\":{\"default_branch\":\"${P4B_TEST_DEFAULT_BRANCH:-main}\"}}}" ;;
  *)
    printf '[]\n' ;;
esac
EOF
chmod +x "$WORK/barrier-bin/gh"



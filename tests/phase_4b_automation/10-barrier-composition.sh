# shellcheck shell=bash
# tests/phase_4b_automation/10-barrier-composition.sh: part 10 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 6380-7167 follow; concatenated bodies equal the unsplit suite (#3032) ---
# #1560 slice 3: the barrier reads the Codex review ledger only when a spent
# request ceiling would dispatch the adapter. This stub prints a ledger for the
# expected head; P4B_TEST_LEDGER_MODE picks its evidence. The suite default,
# `blocking`, spends the default blocking-review budget, so the pre-slice-3
# ceiling cases keep their human-tiebreaker meaning; the S3-4 cases below set
# the other modes.
cat >"$WORK/stub-ledger.sh" <<'EOF'
#!/usr/bin/env bash
head=""
while [ $# -gt 0 ]; do
  case "$1" in --expect-head) head=$2; shift 2 ;; --expect-policy) fp=$2; shift 2 ;; *) shift ;; esac
done
[ -z "${P4B_TEST_LEDGER_FP:-}" ] || fp=$P4B_TEST_LEDGER_FP
mode=${P4B_TEST_LEDGER_MODE:-blocking}
# bump: stays clear, but from its second read on it moves the comments
# counter past the switch point, as if a request landed during that read.
if [ "$mode" = bump ]; then
  n=0
  [ ! -f "$P4B_TEST_LEDGER_COUNT" ] || n=$(cat "$P4B_TEST_LEDGER_COUNT")
  printf '%s\n' "$((n + 1))" >"$P4B_TEST_LEDGER_COUNT"
  [ "$((n + 1))" -ne "${P4B_TEST_LEDGER_BUMP_AT:-2}" ] || printf '1000\n' >"$P4B_TEST_COMMENTS_RACE_FILE"
  mode=clear
fi
if [ "$mode" = flip ]; then
  n=0
  [ ! -f "$P4B_TEST_LEDGER_COUNT" ] || n=$(cat "$P4B_TEST_LEDGER_COUNT")
  printf '%s\n' "$((n + 1))" >"$P4B_TEST_LEDGER_COUNT"
  # Reads before P4B_TEST_LEDGER_FLIP_AT (default 2) are clear, later ones stop.
  if [ "$((n + 1))" -lt "${P4B_TEST_LEDGER_FLIP_AT:-2}" ]; then mode=clear; else mode=untested; fi
fi
resp() { # n class unsolicited path first_at [window]
  jq -nc --argjson n "$1" --arg c "$2" --argjson u "$3" --arg p "$4" --arg t "$5" --argjson w "${6:-1}" \
    '[range($n) | {rid: ("w" + (. | tostring)), window: $w, class: $c, unsolicited: $u, conflicting: false,
      first_at: $t, blocking_paths: (if $c == "blocking" then [$p] else [] end), blocking_unlocated: false}]'
}
# Requests: one before every rebuttal; disagreement adds one after it.
reqs='[{"id":1,"created_at":"2026-08-01T00:00:00Z","outcome":"attributed","responses":["w0"],"counted":true}]'
case "$mode" in
  blocking) r=$(resp 10 blocking false x.sh 2026-08-01T00:10:00Z); rb='[]' ;;
  clear) r=$(resp 1 blocking false x.sh 2026-08-01T00:10:00Z); rb='[]' ;;
  nine) r=$(resp 9 blocking false x.sh 2026-08-01T00:10:00Z); rb='[]' ;;
  two) r=$(jq -nc --argjson a "$(resp 1 blocking false x.sh 2026-08-01T00:10:00Z 1)" \
            --argjson b "$(resp 1 blocking false y.sh 2026-08-01T01:10:00Z 2)" '$a + $b'); rb='[]'
       reqs='[{"id":1,"created_at":"2026-08-01T00:00:00Z","outcome":"attributed","responses":["w0"],"counted":true},{"id":2,"created_at":"2026-08-01T01:00:00Z","outcome":"attributed","responses":["w0"],"counted":true}]' ;;
  untested) r=$(resp 1 blocking false x.sh 2026-08-01T00:10:00Z)
            rb='[{"finding":1,"path":"x.sh","at":"2026-08-01T01:00:00Z","sources":["tag"]}]' ;;
  disagreement) r=$(jq -nc --argjson a "$(resp 1 blocking false x.sh 2026-08-01T00:10:00Z 1)" \
                     --argjson b "$(resp 1 blocking false x.sh 2026-08-01T02:00:00Z 2)" '$a + $b')
                reqs='[{"id":1,"created_at":"2026-08-01T00:00:00Z","outcome":"attributed","responses":["w0"],"counted":true},{"id":2,"created_at":"2026-08-01T01:30:00Z","outcome":"attributed","responses":["w0"],"counted":true}]'
                rb='[{"finding":1,"path":"x.sh","at":"2026-08-01T01:00:00Z","sources":["thumbs-down"]}]' ;;
  # #2534 option B: two_fixed is two's shape with the first round's finding
  # fixed on a later head that Codex re-read without re-raising it.
  two-fixed)
    r='[{"rid":"r1","window":1,"class":"blocking","unsolicited":false,"conflicting":false,"first_at":"2026-08-01T00:10:00Z","last_at":"2026-08-01T00:10:00Z","anchor":"1111111111111111111111111111111111111111","blocking_paths":["x.sh"],"blocking_unlocated":false,"blocking_findings":[{"id":900,"path":"x.sh"}]},
        {"rid":"r2","window":2,"class":"blocking","unsolicited":false,"conflicting":false,"first_at":"2026-08-01T01:10:00Z","last_at":"2026-08-01T01:10:00Z","anchor":"2222222222222222222222222222222222222222","blocking_paths":["y.sh"],"blocking_unlocated":false,"blocking_findings":[{"id":901,"path":"y.sh"}]}]'
    reqs='[{"id":1,"created_at":"2026-08-01T00:00:00Z","outcome":"attributed","responses":["r1"],"counted":true},{"id":2,"created_at":"2026-08-01T01:00:00Z","outcome":"attributed","responses":["r2"],"counted":true}]'
    rb='[]'; fx='[900]'
    hc='[{"base":"1111111111111111111111111111111111111111","head":"2222222222222222222222222222222222222222","status":"ahead","files":["x.sh"]}]' ;;
  fail) exit 3 ;;
  garbage) printf 'not a ledger\n'; exit 0 ;;
  other-head) head=0000000000000000000000000000000000000000; r='[]'; rb='[]' ;;
esac
jq -nc --arg h "$head" --argjson r "$r" --argjson rb "$rb" --argjson m "${P4B_TEST_LEDGER_MAX:-10}" --arg fp "${fp:-}" \
  --argjson q "$reqs" --argjson fx "${fx:-[]}" --argjson hc "${hc:-[]}" \
  '{head_sha: $h, author: "nathanjohnpayne", max_blocking_reviews: $m, policy_fingerprint: $fp, requests: $q, responses: $r, rebuttals: $rb,
    fixes: $fx, head_changes: $hc}'
EOF
chmod +x "$WORK/stub-ledger.sh"
export P4B_CODEX_LEDGER="$WORK/stub-ledger.sh"

_barrier() { # <cx_rc> <cr_rc> <cr_json> [policy] [head]
  printf '#!/bin/sh\nexit %s\n' "$1" >"$WORK/stub-cx.sh"
  printf "#!/bin/sh\nprintf '%%s' '%s'\nexit %s\n" "$3" "$2" >"$WORK/stub-cr.sh"
  chmod +x "$WORK/stub-cx.sh" "$WORK/stub-cr.sh"
  (
    export MERGEPATH_REVIEW_POLICY_PATH="${4:-$WORK/barrier-both.yml}"
    export P4B_ACCT_STATE_DIR="$WORK/barrier-state"
    export P4B_CODEX_REVIEW_CHECK="${P4B_TEST_CODEX_STUB:-$WORK/stub-cx.sh}"
    export P4B_TEST_CODEX_RECHECK_MARKER="${P4B_TEST_CODEX_RECHECK_MARKER:-$WORK/codex-recheck.marker}"
    export P4B_CODERABBIT_WAIT="$WORK/stub-cr.sh"
    export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"
    export P4B_TEST_COMMENTS_JSON="${P4B_TEST_COMMENTS_JSON-[]}" P4B_TEST_LIVE_HEAD="${P4B_TEST_LIVE_HEAD:-${5:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}}"
    export P4B_TEST_COMMENTS_FAIL="${P4B_TEST_COMMENTS_FAIL:-false}"
    export P4B_TEST_COMMENTS_RACE_FILE="${P4B_TEST_COMMENTS_RACE_FILE:-}" P4B_TEST_COMMENTS_FAIL_AFTER="${P4B_TEST_COMMENTS_FAIL_AFTER:-999}"
    export P4B_TEST_COMMENTS_CHANGE_AFTER="${P4B_TEST_COMMENTS_CHANGE_AFTER:-999}" P4B_TEST_COMMENTS_JSON_AFTER="${P4B_TEST_COMMENTS_JSON_AFTER:-}"
    export P4B_TEST_TIMELINE_JSON="${P4B_TEST_TIMELINE_JSON-[]}"
    export P4B_TEST_COMMIT_DATE="${P4B_TEST_COMMIT_DATE:-2026-09-26T00:00:00Z}"
    export P4B_TEST_BASE_REF="${P4B_TEST_BASE_REF:-main}" P4B_TEST_BASE_SHA="${P4B_TEST_BASE_SHA:-3333333333333333333333333333333333333333}"
    export P4B_TEST_DEFAULT_BRANCH="${P4B_TEST_DEFAULT_BRANCH:-main}" P4B_TEST_BASE_RACE_FILE="${P4B_TEST_BASE_RACE_FILE:-}" P4B_TEST_BASE_SHA_AFTER="${P4B_TEST_BASE_SHA_AFTER:-4444444444444444444444444444444444444444}"
    export P4B_TEST_BASE_RACE_AFTER="${P4B_TEST_BASE_RACE_AFTER:-2}"
    export P4B_TEST_HEAD_RACE_FILE="${P4B_TEST_HEAD_RACE_FILE:-}" P4B_TEST_HEAD_RACE_AFTER="${P4B_TEST_HEAD_RACE_AFTER:-1}" P4B_TEST_LIVE_HEAD_AFTER="${P4B_TEST_LIVE_HEAD_AFTER:-def456}"
    export P4B_TEST_BASE_POLICY_PATH="${P4B_TEST_BASE_POLICY_PATH-}"
    export PATH="$WORK/barrier-bin:$PATH"
    p4b_same_head_barrier owner/repo 7 "${5:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" rev-bot true "${6:-all}"
  )
}

cat >"$WORK/barrier-both.yml" <<'EOF'
coderabbit:
  enabled: true
  max_wait_seconds: 100
codex:
  enabled: true
author_identity: nathanjohnpayne
EOF
cat >"$WORK/barrier-off.yml" <<'EOF'
coderabbit:
  enabled: false
codex:
  enabled: false
EOF

bad=""
out="$(_barrier 0 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = open ] || bad="$bad both-reported"
# The marker must be gone once the barrier opens, so a later not-yet on the
# same head starts a fresh budget instead of inheriting this wait.
[ ! -f "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.pending" ] || bad="$bad open-left-marker"

out="$(_barrier 1 0 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}')" && rc=0 || rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = pending ] || bad="$bad codex-notyet"
[ "$(printf '%s' "$out" | jq -r .retry_after)" = 100 ] || bad="$bad retry-after"

# A probe anchored on a different head must never OPEN the barrier. Since the
# #842 drift fix that is escalate (2) rather than pending (1): the probe
# resolves the LIVE head, so a mismatch means a push landed and this run is
# void. p4b_barrier_class_coderabbit still maps the same shape to not-yet in
# isolation — asserted separately above — because it is a pure function over
# one probe result; the drift decision belongs to the composer, which is the
# only layer that knows which head is being reviewed.
out="$(_barrier 0 0 '{"head_sha":"stale99"}')" && rc=0 || rc=$?
[ "$rc" != 0 ] || bad="$bad stale-head-opened"
[ "$rc" = 2 ] || bad="$bad stale-head-not-drift"

# Infra failure escalates to a human rather than guessing.
out="$(_barrier 0 3 'null')" && rc=0 || rc=$?
[ "$rc" = 2 ] && [ "$(printf '%s' "$out" | jq -r .decision)" = escalate ] || bad="$bad cr-infra"

# Both providers disabled: neither CLI is consulted at all. The stubs would
# escalate if they ran, so `open` here also proves they did not.
out="$(_barrier 3 3 'null' "$WORK/barrier-off.yml")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.codex + "/" + .coderabbit')" = disabled/disabled ] \
  || bad="$bad disabled-consulted"

if [ -z "$bad" ]; then
  pass "#814: barrier opens only when every ENABLED provider is terminal on this exact head"
else
  fail "#814: barrier composition wrong:$bad"
fi

# #1085 end to end: only a valid timeout determination for the head under
# review may turn diagnostic rc=1 into a waiver. Ordinary absence/pending,
# stale evidence, malformed evidence, and head drift retain distinct states.
bad=""
# shellcheck disable=SC2154 # p4b-split: _p4a_author, _p4a_trigger_id set in 09-barrier-machinery.sh
_trigger=$(jq -cn --argjson id "$_p4a_trigger_id" --arg who "$_p4a_author" \
  '[{id:$id,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:00:00Z"}]')
# shellcheck disable=SC2154 # p4b-split: _p4a_marker, _p4a_marker_id set in 09-barrier-machinery.sh
_current=$(printf '%s' "$_trigger" | jq -c --arg body "$_p4a_marker" --arg who "$_p4a_author" --argjson id "$_p4a_marker_id" \
  '. + [{id:$id,user:{login:$who},body:$body,created_at:"2026-08-30T00:15:00Z"}]')
_superseded=$(printf '%s' "$_current" | jq -c --arg who "$_p4a_author" \
  '. + [{id:4103,user:{login:$who},body:"@codex review",created_at:"2026-08-30T00:16:00Z"}]')
# shellcheck disable=SC2154 # p4b-split: _p4a_old_marker set in 09-barrier-machinery.sh
_stale=$(printf '%s' "$_trigger" | jq -c --arg body "$_p4a_old_marker" --arg who "$_p4a_author" --argjson id "$_p4a_marker_id" \
  '. + [{id:$id,user:{login:$who},body:$body,created_at:"2026-08-30T00:15:00Z"}]')
_malformed=$(printf '%s' "$_trigger" | jq -c --arg who "$_p4a_author" --argjson id "$_p4a_marker_id" \
  '. + [{id:$id,user:{login:$who},body:"<!-- mergepath-phase-4a-terminal:v9 -->",created_at:"2026-08-30T00:15:00Z"}]')
_p4a_nosub="$WORK/policy-p4a-nosub.yml"
cat >"$_p4a_nosub" <<'EOF'
author_identity: nathanjohnpayne
coderabbit:
  enabled: true
  max_wait_seconds: 100
codex:
  enabled: true
  allow_phase_4b_substitute: false
EOF
_p4a_noauthor="$WORK/policy-p4a-noauthor.yml"
cat >"$_p4a_noauthor" <<'EOF'
coderabbit:
  enabled: true
  max_wait_seconds: 100
codex:
  enabled: true
EOF

rm -rf "$WORK/barrier-state/phase-4b-barrier"
# shellcheck disable=SC2154 # p4b-split: _p4a_head set in 09-barrier-machinery.sh
out="$(P4B_TEST_COMMENTS_JSON="$_current" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad current-timeout-held"
[ "$(printf '%s' "$out" | jq -r '.codex')" = waived ] || bad="$bad current-timeout-class"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = timeout ] || bad="$bad current-timeout-evidence"

# The trusted author identity is policy, not a universal constant. A consumer
# that omits it cannot safely authenticate the marker/trigger pair and must
# escalate rather than silently trusting Mergepath's native author login.
out="$(P4B_TEST_COMMENTS_JSON="$_current" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$_p4a_noauthor" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad missing-author-not-escalated"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = unreadable ] || bad="$bad missing-author-evidence"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_COMMENTS_JSON='[]' P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad no-determination-not-pending"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = none ] || bad="$bad no-determination-evidence"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_COMMENTS_JSON="$_stale" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad stale-not-pending"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = stale ] || bad="$bad stale-evidence"

rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_COMMENTS_JSON="$_superseded" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad superseded-not-pending"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = superseded ] || bad="$bad superseded-evidence"

out="$(P4B_TEST_COMMENTS_JSON="$_malformed" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad malformed-not-escalated"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = malformed ] || bad="$bad malformed-evidence"

out="$(P4B_TEST_COMMENTS_FAIL=true P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] || bad="$bad unreadable-not-fail-closed"
[ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = unreadable ] || bad="$bad unreadable-evidence"

# The canonical paginated-list reader must reject response streams that a
# naive `jq -s 'add // []'` would manufacture into [] or partially accept.
for _stream_case in empty null mixed; do
  case "$_stream_case" in
    empty) _stream='' ;;
    null) _stream='null' ;;
    mixed) _stream="$(printf 'null\n%s' "$_current")" ;;
  esac
  out="$(P4B_TEST_COMMENTS_JSON="$_stream" P4B_TEST_LIVE_HEAD="$_p4a_head" \
    _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
  [ "$rc" = 4 ] || bad="$bad ${_stream_case}-stream-not-fail-closed"
  [ "$(printf '%s' "$out" | jq -r '.codex_evidence')" = unreadable ] \
    || bad="$bad ${_stream_case}-stream-evidence"
done

# shellcheck disable=SC2154 # p4b-split: _p4a_old set in 09-barrier-machinery.sh
out="$(P4B_TEST_COMMENTS_JSON="$_current" P4B_TEST_LIVE_HEAD="$_p4a_old" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$WORK/barrier-both.yml" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 4 ] || bad="$bad drift-not-fail-closed"
printf '%s' "$out" | jq -e '.reason | test("head moved")' >/dev/null 2>&1 || bad="$bad drift-reason"

out="$(P4B_TEST_COMMENTS_JSON="$_current" P4B_TEST_LIVE_HEAD="$_p4a_head" \
  _barrier 1 0 "{\"head_sha\":\"$_p4a_head\"}" "$_p4a_nosub" "$_p4a_head")" && rc=0 || rc=$?
[ "$rc" = 2 ] || bad="$bad timeout-nosub-not-escalated"
if [ -z "$bad" ]; then
  pass "#1085: a durable current-head timeout opens Phase 4b; pending, superseded, stale, malformed, drift, and no-substitute remain distinct"
else
  fail "#1085: Phase 4a timeout handoff routing wrong:$bad"
fi

# #2771: a wave audit binds the barrier's Codex arm to the request it created
# (phase-4b-review.sh --wave-codex-request). Runs are tied to requests by
# order: every Codex-mentioning request on the PR, oldest first, takes the
# earliest "Manual request" run (from the Review Summary's edit history) that
# started at or after it and after the previous request's run. The bound
# request clears only when no request follows it, every older request has its
# own run, and its own run completed on exactly this head. Every window the
# review rounds on #2859/#2868/#2875 and the owner named is a row below; each
# guard is mutation-checked against the window it closes.
bad=""
_wb_H="$_p4a_head"
_wb_req() { # <id> <login> <created_at> [body]
  jq -nc --argjson id "$1" --arg who "$2" --arg t "$3" --arg b "${4:-@codex review}" \
    '{id:$id,user:{login:$who},body:$b,created_at:$t,updated_at:$t}'
}
_wb_ver() { # <status> <trigger> <row-time> <edited-at> [commit] -> one summary version {at, body}
  jq -nc --arg st "$1" --arg tr "$2" --arg rt "$3" --arg at "$4" --arg c "${5:-$_wb_H}" '
    ({running: "🔄 **Running** since ", completed: "✅ **Completed** ", failed: "⚠️ **Failed** "}[$st] // ("**" + $st + "** ")) as $cell
    | {at: $at,
       body: ("<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 {\"code_review\":{\"commit_sha\":\"" + $c + "\",\"status\":\"" + $st + "\"},\"security_review\":{\"commit_sha\":null}} -->\n| 📝 **Code Review** | " + $cell + "<relative-time datetime=\"" + $rt + "\">t</relative-time> | `" + $c[0:7] + "` | " + $tr + " |")}'
}
_vs() { jq -sc '.' ; } # versions from one-per-line
_WB_R="$(_wb_req 501 nathanjohnpayne 2026-10-29T12:00:00Z)"
_WB_C="[$_WB_R]"
_wb_run() { # <start> <end> [trigger] [commit] [terminal-status] -> Running then terminal version lines
  _wb_ver running "${3:-Manual request}" "$1" "$1" "${4:-$_wb_H}"
  _wb_ver "${5:-completed}" "${3:-Manual request}" "$2" "$2" "${4:-$_wb_H}"
}
_WB_ANSWER="$(_wb_run 2026-10-29T12:00:15.5Z 2026-10-29T12:04:00.1Z | _vs)"
_wb_case() { # <label> <want-state> <comments-json> <versions-json> [edited-json]
  local got h="${5:-}"
  [ -n "$h" ] || h='{}'
  got="$(p4b_wave_codex_binding_state "$3" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$4" "$h" | jq -r .state)"
  [ "$got" = "$2" ] || bad="$bad [$1: want $2 got $got]"
}
_wb_fixtures() { # label <TAB> want <TAB> comments <TAB> versions [<TAB> edited map, default {}]
  # Every edit-history finding on #2875/#2888 is kept as a row; under the
  # owner's rule (an edited Codex-mentioning comment makes the binding hold,
  # no reconstruction of mention times) each one holds.
  printf '%s\t%s\t%s\t%s\t%s\n' \
    h-runs-overlap-running-a-running-b-completed hold "[$(_wb_req 500 nathanjohnpayne 2026-10-29T11:59:50Z),$_WB_R]" \
      "$( { _wb_ver running 'Manual request' 2026-10-29T11:59:59Z 2026-10-29T12:00:00Z; _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z; _wb_ver completed 'Manual request' 2026-10-29T12:04:00Z 2026-10-29T12:04:01Z; } | _vs)" '{}' \
    w6-older-request-edited-to-drop-its-mention hold "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z 'thanks' | jq -c '.updated_at = "2026-10-29T08:30:00Z"'),$_WB_R]" "$_WB_ANSWER" '{"400":true}' \
    w6-request-edit-history-unreadable hold "$_WB_C" "$_WB_ANSWER" null \
    w6-mention-added-by-a-later-edit hold "[$(_wb_req 400 someone 2026-10-29T08:00:00Z 'please @codex review' | jq -c '.updated_at = "2026-10-29T12:05:00Z"'),$_WB_R]" \
      "$( { _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z 'Manual request' "$_wb_H" failed; _wb_run 2026-10-29T12:05:15Z 2026-10-29T12:09:00Z; } | _vs)" '{"400":true}' \
    w6-edited-mention-history-says-never hold "[$(_wb_req 402 someone 2026-10-29T08:00:00Z '@codex review' | jq -c '.updated_at = "2026-10-29T09:00:00Z"'),$_WB_R]" "$_WB_ANSWER" '{"402":false}' \
    w6-edited-mention-in-the-bound-request-second hold "[$(_wb_req 400 someone 2026-10-29T08:00:00Z 'please @codex review' | jq -c '.updated_at = "2026-10-29T12:00:00Z"'),$_WB_R]" \
      "$( { _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z 'Manual request' "$_wb_H" failed; _wb_run 2026-10-29T12:05:15Z 2026-10-29T12:09:00Z; } | _vs)" '{"400":true}' \
    w6-same-second-edit-dropped-a-mention hold "[$(_wb_req 403 nathanjohnpayne 2026-10-29T08:00:00Z 'thanks'),$_WB_R]" "$_WB_ANSWER" '{"403":true}' \
    w6-reintroduced-mention-review-5708379983 hold "[$(_wb_req 404 someone 2026-10-29T08:00:00Z 'ok @codex review again' | jq -c '.updated_at = "2026-10-29T12:30:00Z"'),$_WB_R]" \
      "$( { _wb_run 2026-10-29T08:00:12Z 2026-10-29T08:04:00Z; _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; } | _vs)" '{"404":true}' \
    w6-bound-request-itself-edited hold "[$(printf '%s' "$_WB_R" | jq -c '.updated_at = "2026-10-29T12:00:30Z"')]" "$_WB_ANSWER" '{"501":true}' \
    w6-rest-edited-without-metadata hold "[$(_wb_req 405 someone 2026-10-29T08:00:00Z 'thanks' | jq -c '.updated_at = "2026-10-29T08:30:00Z"'),$_WB_R]" "$_WB_ANSWER" '{}' \
    w6-edited-plain-comment-clears clear "[$(_wb_req 406 coderabbitai 2026-10-29T08:00:00Z 'summary' | jq -c '.updated_at = "2026-10-29T12:30:00Z"'),$_WB_R]" "$_WB_ANSWER" '{"406":false}'
  printf '%s\t%s\t%s\t%s\n' \
    answered clear "$_WB_C" "$_WB_ANSWER" \
    w1-app-review-running-at-check hold "$_WB_C" "$(_wb_ver running 'PR opened' 2026-10-29T11:58:00Z 2026-10-29T11:58:01Z | _vs)" \
    w1-that-review-completes-after-request hold "$_WB_C" "$(_wb_run 2026-10-29T11:58:00Z 2026-10-29T12:03:00Z 'PR opened' | _vs)" \
    w1-new-commits-auto-run-after-request hold "$_WB_C" "$(_wb_run 2026-10-29T12:01:00Z 2026-10-29T12:03:00Z 'New commits' | _vs)" \
    w2-our-run-still-running hold "$_WB_C" "$(_wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z | _vs)" \
    w2-completion-overwritten-by-a-later-run clear "$_WB_C" "$( { _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; _wb_ver running 'New commits' 2026-10-29T12:10:00Z 2026-10-29T12:10:01Z; } | _vs)" \
    w2-manual-run-started-before-request hold "$_WB_C" "$(_wb_run 2026-10-29T11:59:00Z 2026-10-29T12:03:00Z | _vs)" \
    w3-unsolicited-appears-after-snapshot hold "$_WB_C" "$(_wb_run 2026-10-29T12:00:30Z 2026-10-29T12:02:00Z 'PR opened' | _vs)" \
    w4-superseded-by-newer-author-request hold "[$_WB_R,$(_wb_req 502 nathanjohnpayne 2026-10-29T12:02:00Z)]" "$_WB_ANSWER" \
    w4-superseded-after-the-run-completed hold "[$_WB_R,$(_wb_req 502 nathanjohnpayne 2026-10-29T12:06:00Z)]" "$_WB_ANSWER" \
    w4-foreign-trigger-after-request hold "[$_WB_R,$(_wb_req 600 someone 2026-10-29T12:01:00Z)]" "$_WB_ANSWER" \
    w4-author-prose-mention-after-request hold "[$_WB_R,$(_wb_req 601 nathanjohnpayne 2026-10-29T12:01:00Z 'please @codex review again')]" "$_WB_ANSWER" \
    w4-same-second-foreign-request-lower-id hold "[$(_wb_req 499 someone 2026-10-29T12:00:00Z),$_WB_R]" "$_WB_ANSWER" \
    w4-same-second-foreign-request-higher-id hold "[$_WB_R,$(_wb_req 602 someone 2026-10-29T12:00:00Z)]" "$_WB_ANSWER" \
    w5-older-request-queued-hours-before hold "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z),$_WB_R]" "$_WB_ANSWER" \
    w5-older-foreign-request-queued hold "[$(_wb_req 401 someone 2026-10-28T08:00:00Z),$_WB_R]" "$_WB_ANSWER" \
    w5-older-request-with-its-own-run clear "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z),$_WB_R]" "$( { _wb_run 2026-10-29T08:00:12Z 2026-10-29T08:04:00Z; _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; } | _vs)" \
    w5-older-request-run-on-older-commit clear "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z),$_WB_R]" "$( { _wb_run 2026-10-29T08:00:12Z 2026-10-29T08:04:00Z 'Manual request' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; } | _vs)" \
    h-running-version-edited-twice clear "$_WB_C" "$( { _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z; _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:01:00Z; _wb_ver completed 'Manual request' 2026-10-29T12:04:00Z 2026-10-29T12:04:01Z; } | _vs)" \
    h-two-running-versions-first-never-completes hold "$_WB_C" "$( { _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z; _wb_run 2026-10-29T12:01:30Z 2026-10-29T12:05:00Z; } | _vs)" \
    h-completed-then-running-again clear "$_WB_C" "$( { _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; _wb_ver running 'PR opened' 2026-10-29T12:06:00Z 2026-10-29T12:06:01Z; } | _vs)" \
    h-terminal-without-a-running-start hold "$_WB_C" "$(_wb_ver completed 'Manual request' 2026-10-29T12:04:00Z 2026-10-29T12:04:01Z | _vs)" \
    h-trigger-changes-inside-a-run hold "$_WB_C" "$( { _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z; _wb_ver completed 'PR opened' 2026-10-29T12:04:00Z 2026-10-29T12:04:01Z; } | _vs)" \
    h-commit-changes-inside-a-run hold "$_WB_C" "$( { _wb_ver running 'Manual request' 2026-10-29T12:00:15Z 2026-10-29T12:00:16Z bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; _wb_ver completed 'Manual request' 2026-10-29T12:04:00Z 2026-10-29T12:04:01Z; } | _vs)" \
    other-commit hold "$_WB_C" "$(_wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z 'Manual request' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb | _vs)" \
    failed-run hold "$_WB_C" "$(_wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z 'Manual request' "$_wb_H" failed | _vs)" \
    unknown-trigger-value hold "$_WB_C" "$(_wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z 'Webhook' | _vs)" \
    a-garbled-version-alongside-an-answer hold "$_WB_C" "$(printf '%s' "$_WB_ANSWER" | jq -c '. + [{at:"2026-10-29T12:05:00Z",body:"<!-- codex-pull-request-review-summary -->\nnot a table"}]')" \
    version-commit-disagrees hold "$_WB_C" "$(printf '%s' "$_WB_ANSWER" | jq -c '.[1].body |= sub("`aaaaaaa`"; "`bbbbbbb`")')" \
    history-unreadable hold "$_WB_C" null \
    no-summary hold "$_WB_C" '[]' \
    request-missing unreadable '[]' "$_WB_ANSWER" \
    request-not-author unreadable "[$(_wb_req 501 someone 2026-10-29T12:00:00Z)]" "$_WB_ANSWER" \
    request-not-exact unreadable "[$(_wb_req 501 nathanjohnpayne 2026-10-29T12:00:00Z 'please @codex review')]" "$_WB_ANSWER" \
    comments-not-array unreadable '{"not":"an array"}' "$_WB_ANSWER"
}
while IFS="$(printf '\t')" read -r _l _w _c _v _h; do _wb_case "$_l" "$_w" "$_c" "$_v" "$_h"; done < <(_wb_fixtures)
# A clear carries the generation it verified; every outcome carries its
# evidence (reason, the requests with the run each took, the runs seen).
_wb_out="$(p4b_wave_codex_binding_state "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z),$_WB_R]" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 \
  "$( { _wb_run 2026-10-29T08:00:12Z 2026-10-29T08:04:00Z; _wb_run 2026-10-29T12:00:15Z 2026-10-29T12:04:00Z; } | _vs)" '{}')"
printf '%s' "$_wb_out" | jq -e '.generation == [400,501] and .bound_request == 501
  and ([.requests[] | "\(.id):\(.run)"] == ["400:0","501:1"]) and (.runs | length) == 2' >/dev/null \
  || bad="$bad [clear-evidence:$_wb_out]"
_wb_out="$(p4b_wave_codex_binding_state "[$(_wb_req 400 nathanjohnpayne 2026-10-29T08:00:00Z),$_WB_R]" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$_WB_ANSWER" '{}')"
printf '%s' "$_wb_out" | jq -e '.state == "hold" and .reason == "no-run-for-bound-request"
  and ([.requests[] | "\(.id):\(.run)"] == ["400:0","501:null"]) and has("generation") == false' >/dev/null \
  || bad="$bad [hold-evidence:$_wb_out]"
# swipewatch#218: CodeRabbit's summary is edited in place on every push and
# quoted "@codex review" from the diff, so the edit hold held the canary to
# exit 4. Review bots named by p4b_wave_binding_skip_logins are left out like
# Codex's own; without the skip list the same evidence still holds, and a
# mutant that drops the skip from `counted` must hold again.
_wb_cr_edited="[$(_wb_req 450 'coderabbitai[bot]' 2026-10-29T11:50:00Z 'Walkthrough: rechecks comments containing `@codex review`' | jq -c '.updated_at = "2026-10-29T12:06:00Z"'),$_WB_R]"
_wb_cr_plain="[$(_wb_req 450 'coderabbitai[bot]' 2026-10-29T11:50:00Z 'mentions @codex review in prose'),$_WB_R]"
_wb_skip='["coderabbitai[bot]"]'
for _wb_cr in "$_wb_cr_edited" "$_wb_cr_plain"; do
  _wb_got="$(p4b_wave_codex_binding_state "$_wb_cr" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$_WB_ANSWER" '{}' "$_wb_skip" | jq -r .state)"
  [ "$_wb_got" = clear ] || bad="$bad [review-bot-comment-skipped: want clear got $_wb_got]"
  _wb_got="$(p4b_wave_codex_binding_state "$_wb_cr" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$_WB_ANSWER" '{}' | jq -r .state)"
  [ "$_wb_got" = hold ] || bad="$bad [review-bot-comment-without-skip: want hold got $_wb_got]"
  _wb_got="$(
    eval "$(python3 -c 'import sys; s=sys.stdin.read(); o="$l != $bot and (any($skip[]; . == $l) | not);"; assert s.count(o)==1; print(s.replace(o,"$l != $bot;").replace("p4b_wave_codex_binding_eval()","_wb_skip_mutant()"))' \
      <<<"$(sed -n '/^p4b_wave_codex_binding_eval() {/,/^}/p' "$LIB")")"
    _wb_skip_mutant "$_wb_cr" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$_WB_ANSWER" '{}' "$_wb_skip" | jq -r .state
  )"
  [ "$_wb_got" = hold ] || bad="$bad [mutant-review-bot-skip-left-at-${_wb_got:-nothing}]"
done
[ "$(p4b_wave_binding_skip_logins)" = '["coderabbitai[bot]"]' ] || bad="$bad [skip-logins-default:$(p4b_wave_binding_skip_logins)]"

# Mutation checks: disable each guard in an extracted copy; the window it
# closes must flip to the named state (default "clear"). A guard whose
# removal flips nothing is not tested by the table above.
_wb_src="$(sed -n '/^p4b_wave_codex_binding_eval() {/,/^}/p' "$LIB")"
[ -n "$_wb_src" ] || bad="$bad [no-binding-eval-source]"
_wb_mutant() { # <label> <replace-old> <replace-new> <window> [flipped-state]
  local m got
  m="$(python3 -c 'import sys; s=sys.stdin.read(); o,n=sys.argv[1],sys.argv[2]; assert s.count(o)==1, o; print(s.replace(o,n))' "$2" "$3" <<<"$_wb_src")" \
    || { bad="$bad [mutant-$1-did-not-apply]"; return; }
  got="$(
    eval "${m/p4b_wave_codex_binding_eval()/_wb_mutant_eval()}"
    _wb_fixtures | while IFS="$(printf '\t')" read -r l _ c v h; do
      [ "$l" = "$4" ] || continue
      [ -n "$h" ] || h='{}'
      _wb_mutant_eval "$c" nathanjohnpayne 'chatgpt-codex-connector[bot]' "$_wb_H" 501 "$v" "$h" | jq -r .state
    done)"
  [ "$got" = "${5:-clear}" ] || bad="$bad [mutant-$1-left-$4-at-${got:-nothing}]"
}
_wb_mutant trigger 'trigger: ($row.trigger | gsub("^[[:space:]]+|[[:space:]]+$"; "") | ascii_downcase),' 'trigger: "manual request",' w1-new-commits-auto-run-after-request
_wb_mutant run-start '| select($manual[$j].start >= $q.t) | $j ] | first) as $j' '| $j ] | first) as $j' w2-manual-run-started-before-request
_wb_mutant completed-status 'elif $run.status == "completed"' 'elif true' failed-run
_wb_mutant run-commit 'if $run.commit != $h then' 'if false then' other-commit
_wb_mutant fifo-pairing '(reduce $reqs[] as $q ({next: 0, out: []};' '(reduce ($reqs[] | select((.id | tostring) == $rid)) as $q ({next: 0, out: []};' w5-older-request-queued-hours-before
_wb_mutant request-after 'elif ($ri + 1) < ($paired | length) then' 'elif false then' w4-superseded-after-the-run-completed
_wb_mutant same-run-merge 'and .cur.commit == $x.commit and .cur.trigger == $x.trigger then .' 'and false then .' h-running-version-edited-twice hold
_wb_mutant run-overlap 'elif $built.overlap then' 'elif false then' h-runs-overlap-running-a-running-b-completed
# The edited-comment hold (owner decision on #2888): removing it lets an
# edited request's run be paired with the bound one; removing the metadata
# half of "edited" misses an edit inside the creation second; removing the
# REST half misses an edit the metadata did not cover.
_wb_mutant edited-request-hold 'elif any($edits[]; .mentioned) then' 'elif false then' w6-older-request-edited-to-drop-its-mention
_wb_mutant edited-request-hold-reintroduced 'elif any($edits[]; .mentioned) then' 'elif false then' w6-reintroduced-mention-review-5708379983
_wb_mutant edited-by-metadata 'select((($edited | type) == "object" and ($edited | has($k))) or ((.updated_at // .created_at) != .created_at))' 'select((.updated_at // .created_at) != .created_at)' w6-same-second-edit-dropped-a-mention
_wb_mutant edited-without-history 'elif any($edits[]; .covered | not) then' 'elif false then' w6-rest-edited-without-metadata

# The comment edit-metadata reader, against a shimmed gh. Whether a comment
# was edited comes from GraphQL edit metadata (lastEditedAt / userContentEdits),
# never from REST timestamps alone, which miss an edit inside the creation
# second (Phase 4b on #2888). For each edited comment it reports only whether
# any readable revision mentions Codex (owner decision on #2888: no
# reconstruction of when a mention appeared); a history with no mention is a
# valid false, and `jq -e` once read such a "no" as a failed read (#2875).
_wbh_page() { # <nodes-json> -> one GraphQL page
  jq -nc --argjson n "$1" '{data:{repository:{pullRequest:{comments:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$n}}}}}'
}
_wbh_node() { # <id> <login> <lastEditedAt|null> <diffs-json> -> one comment node (its history includes the original)
  jq -nc --argjson id "$1" --arg who "$2" --argjson le "$3" --argjson d "$4" \
    '{fullDatabaseId:($id|tostring),author:{login:$who},lastEditedAt:$le,includesCreatedEdit:(($d|length) > 0),
      userContentEdits:{totalCount:($d|length),nodes:[ $d[] | {diff:.} ]}}'
}
_wbh() { # <graphql-output|FAIL> -> the snapshot's edited map
  (
    gh() { [ "$_wbh_reply" != FAIL ] || return 1; printf '%s\n' "$_wbh_reply"; }
    _wbh_reply="$1"
    p4b_comment_history_snapshot owner/repo 7 'chatgpt-codex-connector[bot]' | jq -c 'if type == "object" then .edited else . end'
  )
}
_wbh_n() { _wbh "$(_wbh_page "[$*]")"; }
[ "$(_wbh_n "$(_wbh_node 700 coderabbitai '"2026-10-29T12:05:00Z"' '["summary v1"]')")" = '{"700":false}' ] \
  || bad="$bad [edit-history-no-mention-not-false]"
[ "$(_wbh_n "$(_wbh_node 700 someone '"2026-10-29T12:00:00Z"' '["no mention","ping @codex review","no mention again"]')")" = '{"700":true}' ] \
  || bad="$bad [edit-history-mention-missed]"
# Edited inside its creation second: REST created_at == updated_at, but the
# edit metadata still records it, so its removed mention is found.
[ "$(_wbh_n "$(_wbh_node 701 nathanjohnpayne '"2026-10-29T12:00:00Z"' '["@codex review"]')")" = '{"701":true}' ] \
  || bad="$bad [same-second-edit-missed]"
[ "$(_wbh_n "$(_wbh_node 702 nathanjohnpayne null '[]')")" = '{}' ] || bad="$bad [unedited-comment-misread]"
[ "$(_wbh_n "$(_wbh_node 703 chatgpt-codex-connector '"2026-10-29T12:00:00Z"' '["Comment @codex review to try again"]')")" = '{}' ] \
  || bad="$bad [codex-bot-not-excluded-without-bot-suffix]"
[ "$(_wbh FAIL)" = null ] || bad="$bad [edit-history-failed-read-not-null]"
[ "$(_wbh_n "$(_wbh_node 700 someone '"x"' '["v"]' | jq -c '.userContentEdits.totalCount = 150')")" = null ] \
  || bad="$bad [edit-history-truncated-not-null]"
[ "$(_wbh_n "$(_wbh_node 700 someone '"x"' '["v"]' | jq -c '.userContentEdits.nodes += [{diff:null}] | .userContentEdits.totalCount = 2')")" = null ] \
  || bad="$bad [edit-history-withheld-revision-not-null]"
# Direct Phase 4b review on #2888: a history without the original version
# (includesCreatedEdit false) cannot say the comment never mentioned Codex.
[ "$(_wbh_n "$(_wbh_node 700 someone '"x"' '["thanks"]' | jq -c '.includesCreatedEdit = false')")" = null ] \
  || bad="$bad [edit-history-without-original-not-null]"
# Two pages (paginated output) are read as one map.
[ "$(_wbh "$(_wbh_page "[$(_wbh_node 700 a '"x"' '["@codex review"]')]")
$(_wbh_page "[$(_wbh_node 704 b '"x"' '["please @codex"]')]")")" = '{"700":true,"704":true}' ] || bad="$bad [edit-history-second-page-lost]"
# The real reader also reports every non-bot comment's edit count, edited or not.
[ "$( ( gh() { _wbh_page "[$(_wbh_node 501 nathanjohnpayne null '[]'),$(_wbh_node 800 coderabbitai null '["a","b"]'),$(_wbh_node 900 chatgpt-codex-connector null '[]')]"; }
        p4b_comment_history_snapshot owner/repo 7 'chatgpt-codex-connector[bot]' | jq -c .counts ) )" = '{"501":0,"800":2}' ] \
  || bad="$bad [snapshot-counts-wrong]"
# The skip list leaves review bots out of `edited` but not out of `counts`,
# which stay stability evidence (owner decision on #2888), and ids
# come from fullDatabaseId: a comment id past 2^31 keys as its decimal string,
# and a node carrying only the 32-bit databaseId is an unreadable read.
_wbh_cr="$(_wbh_node 6533283251 coderabbitai '"2026-10-30T21:14:00Z"' '["v1 @codex review","v2"]')"
[ "$( ( gh() { _wbh_page "[$(_wbh_node 6533532355 nathanjohnpayne null '[]'),$_wbh_cr]"; }
        p4b_comment_history_snapshot owner/repo 7 'chatgpt-codex-connector[bot]' '["coderabbitai[bot]"]' | jq -c . ) )" = '{"counts":{"6533532355":0,"6533283251":2},"edited":{}}' ] \
  || bad="$bad [snapshot-skip-or-big-id-wrong]"
[ "$( ( gh() { _wbh_page "[$(_wbh_node 6533532355 nathanjohnpayne null '[]'),$_wbh_cr]"; }
        p4b_comment_history_snapshot owner/repo 7 'chatgpt-codex-connector[bot]' | jq -c .edited ) )" = '{"6533283251":true}' ] \
  || bad="$bad [snapshot-without-skip-lost-review-bot]"
[ "$( ( gh() { _wbh_page "[$(_wbh_node 501 nathanjohnpayne null '[]' | jq -c 'del(.fullDatabaseId) + {databaseId: 501}')]"; }
        p4b_comment_history_snapshot owner/repo 7 'chatgpt-codex-connector[bot]' ) )" = null ] \
  || bad="$bad [snapshot-databaseId-only-not-null]"
# The summary-history reader treats a withheld revision the same way.
[ "$( (
    gh() { printf '%s\n' '{"data":{"node":{"userContentEdits":{"totalCount":1,"nodes":[{"editedAt":"x","diff":null}]}}}}'; }
    p4b_codex_summary_versions "$(jq -nc '[{id:9000,node_id:"IC_s",user:{login:"chatgpt-codex-connector[bot]"},created_at:"2026-10-29T11:00:00Z",updated_at:"2026-10-29T12:00:00Z",body:"<!-- codex-pull-request-review-summary -->"}]')" 'chatgpt-codex-connector[bot]'
  ) )" = null ] || bad="$bad [summary-history-withheld-revision-not-null]"
# Stability (Phase 4b on #2888; owner decision): on a clear, both REST reads
# must hold the same comments with the same updated_at, both GraphQL reads
# the same edit metadata, and the final GraphQL read exactly the final REST
# read's comments. Anything that moved while the reads ran holds.
_wbs() { # <second-comments-json> [edited-1] [edited-2] -> evaluate state/reason
  (
    # Each read runs in a command substitution (a subshell), so the read
    # counts live in files.
    _wbs_count="$(mktemp "${TMPDIR:-/tmp}/wbs-count.XXXXXX")"
    gh_api_array() {
      local n; n=$(( $(cat "$_wbs_count" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" >"$_wbs_count"
      if [ "$n" = 1 ]; then printf '%s' "$_wbs_first"; else printf '%s' "$_wbs_second"; fi
    }
    p4b_codex_summary_versions() { printf '[]\n'; }
    _wbs_hcount="$(mktemp "${TMPDIR:-/tmp}/wbs-hcount.XXXXXX")"
    # Counts cover the comments the second read serves plus every edited
    # one, as the real reader's would (edited is a subset of counts).
    p4b_comment_history_snapshot() {
      local n h; n=$(( $(cat "$_wbs_hcount" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" >"$_wbs_hcount"
      if [ "$n" = 1 ]; then h="$_wbs_history"; else h="$_wbs_history2"; fi
      printf '%s' "$_wbs_second" | jq -c --argjson h "$h" \
        'if $h == null then null else {edited: $h,
           counts: (([ .[] | select(.user.login != "chatgpt-codex-connector[bot]") | {key: (.id | tostring), value: 0} ] | from_entries)
                    + ($h | with_entries(.value = 1)))} end'
    }
    p4b_wave_codex_binding_state() { jq -nc '{state:"clear",reason:"bound-request-answered",generation:[501]}'; }
    _wbs_first="[$_WB_R,$(jq -nc '{id:800,user:{login:"coderabbitai[bot]"},body:"summary",created_at:"2026-10-29T12:00:00Z",updated_at:"2026-10-29T12:00:00Z"}')]"
    _wbs_second="$1"
    _wbs_history="${2:-}"
    [ -n "$_wbs_history" ] || _wbs_history='{}'
    _wbs_history2="${3:-$_wbs_history}"
    p4b_wave_binding_evaluate owner/repo 7 "$_wb_H" 501 | jq -r '"\(.state)/\(.reason)"'
    rm -f "$_wbs_count" "$_wbs_hcount"
  )
}
_wbs_cr800='{"id":800,"user":{"login":"coderabbitai[bot]"},"body":"summary","created_at":"2026-10-29T12:00:00Z","updated_at":"2026-10-29T12:00:00Z"}'
[ "$(_wbs "[$_WB_R,$_wbs_cr800]")" = clear/bound-request-answered ] || bad="$bad [stability-unchanged-held]"
# Owner decision on #2888: any updated_at change between the reads holds,
# a CodeRabbit edit included.
[ "$(_wbs "[$_WB_R,$(printf '%s' "$_wbs_cr800" | jq -c '.body = "summary edited" | .updated_at = "2026-10-29T12:09:00Z"')]")" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-edit-between-reads-cleared]"
[ "$(_wbs "[$_WB_R,$_wbs_cr800,$(_wb_req 900 someone 2026-10-29T12:10:00Z)]")" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-new-request-missed]"
# A new comment with no visible mention may have carried one it no longer
# shows (posted with a mention, edited before the history read).
[ "$(_wbs "[$_WB_R,$_wbs_cr800,$(_wb_req 901 someone 2026-10-29T12:10:00Z 'thanks')]")" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-new-plain-comment-missed]"
# Codex on #2888: a historical request (mention since removed) that is
# edited again between the reads changes the evidence, so the clear holds.
_wbs_hist701='{"id":701,"user":{"login":"someone"},"body":"thanks","created_at":"2026-10-29T11:00:00Z","updated_at":"2026-10-29T11:30:00Z"}'
[ "$( (
    _wbs_count="$(mktemp "${TMPDIR:-/tmp}/wbs-count.XXXXXX")"
    gh_api_array() {
      local n; n=$(( $(cat "$_wbs_count" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" >"$_wbs_count"
      if [ "$n" = 1 ]; then printf '%s' "[$_WB_R,$_wbs_hist701]"
      else printf '%s' "[$_WB_R,$(printf '%s' "$_wbs_hist701" | jq -c '.updated_at = "2026-10-29T12:10:00Z"')]"; fi
    }
    p4b_codex_summary_versions() { printf '[]\n'; }
    p4b_comment_history_snapshot() { printf '%s\n' '{"edited":{"701":false},"counts":{"501":0,"701":1}}'; }
    p4b_wave_codex_binding_state() { jq -nc '{state:"clear",reason:"bound-request-answered",generation:[501]}'; }
    p4b_wave_binding_evaluate owner/repo 7 "$_wb_H" 501 | jq -r '"\(.state)/\(.reason)"'
    rm -f "$_wbs_count"
  ) )" = hold/requests-changed-during-evaluation ] || bad="$bad [stability-historical-request-edit-missed]"
# A comment with a mention history that the first comment read did not
# contain (Phase 4b on #2888: the 600 case).
[ "$(_wbs "[$_WB_R,$_wbs_cr800]" '{"902":true}')" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-historic-request-outside-snapshot]"
# Phase 4b on #2888: a plain comment that gains and then loses a mention
# between the reads shows the same body in both comment reads; the final
# edit-metadata read differs, so the clear holds.
[ "$(_wbs "[$_WB_R,$_wbs_cr800]" '{"800":false}' '{"800":true}')" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-mention-added-and-removed-missed]"
[ "$(_wbs "[$_WB_R,$_wbs_cr800]" '{}' null)" = hold/requests-changed-during-evaluation ] \
  || bad="$bad [stability-final-history-unreadable-cleared]"
# Each stability comparison is load-bearing: removing it lets its window clear.
_wbs_ev_src="$(sed -n '/^p4b_wave_binding_evaluate() {/,/^}/p' "$LIB")"
_wbs_mut() { # <replace-old> <replace-new> <window-args...> -> state/reason under the mutant
  local o="$1" n="$2"; shift 2
  ( eval "$(python3 -c 'import sys; s=sys.stdin.read(); o,n=sys.argv[1],sys.argv[2]; assert s.count(o)==1, o; print(s.replace(o,n))' "$o" "$n" <<<"$_wbs_ev_src")"
    _wbs "$@" )
}
[ "$(_wbs_mut '($b | type) == "object" and $a == $b' true "[$_WB_R,$_wbs_cr800]" '{"800":false}' '{"800":true}')" = clear/bound-request-answered ] \
  || bad="$bad [mutant-final-metadata-not-load-bearing]"
[ "$(_wbs_mut '[ "$(p4b_wave_binding_stamps "$comments" "$bot")" != "$(p4b_wave_binding_stamps "$after" "$bot")" ]' false \
     "[$_WB_R,$(printf '%s' "$_wbs_cr800" | jq -c '.updated_at = "2026-10-29T12:09:00Z"')]")" = clear/bound-request-answered ] \
  || bad="$bad [mutant-stamps-not-load-bearing]"
# A clear carries the edit count of every comment its final read saw;
# p4b_wave_binding_stable compares one later read with it.
_wbs_clear="$( (
    gh_api_array() { printf '%s' "[$_WB_R,$_wbs_cr800]"; }
    p4b_codex_summary_versions() { printf '[]\n'; }
    p4b_comment_history_snapshot() { printf '%s\n' '{"edited":{"800":false},"counts":{"501":0,"800":1}}'; }
    p4b_wave_codex_binding_state() { jq -nc '{state:"clear",reason:"bound-request-answered",generation:[501]}'; }
    p4b_wave_binding_evaluate owner/repo 7 "$_wb_H" 501
  ) )"
_wbs_stab="$(printf '%s' "$_wbs_clear" | jq -c '.stability')"
[ "$_wbs_stab" = '{"counts":{"501":0,"800":1}}' ] || bad="$bad [clear-without-stability:$_wbs_clear]"
# Direct Phase 4b review on #2888: an unedited request that lands between the
# second comment read and the final snapshot is in the snapshot's counts but
# not in anything evaluated; it holds instead of entering the baseline.
_wbs_late_run() {
  gh_api_array() { printf '%s' "[$_WB_R,$_wbs_cr800]"; }
  p4b_codex_summary_versions() { printf '[]\n'; }
  _wbs_lcount="$(mktemp "${TMPDIR:-/tmp}/wbs-lcount.XXXXXX")"
  p4b_comment_history_snapshot() {
    local n; n=$(( $(cat "$_wbs_lcount" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" >"$_wbs_lcount"
    if [ "$n" = 1 ]; then printf '%s\n' '{"edited":{"800":false},"counts":{"501":0,"800":1}}'
    else printf '%s\n' '{"edited":{"800":false},"counts":{"501":0,"800":1,"904":0}}'; fi
  }
  p4b_wave_codex_binding_state() { jq -nc '{state:"clear",reason:"bound-request-answered",generation:[501]}'; }
  p4b_wave_binding_evaluate owner/repo 7 "$_wb_H" 501 | jq -r '"\(.state)/\(.reason)"'
  rm -f "$_wbs_lcount"
}
_wbs_late="$( ( _wbs_late_run ) )"
[ "$_wbs_late" = hold/requests-changed-during-evaluation ] || bad="$bad [stability-late-unedited-request-baselined:$_wbs_late]"
# With the snapshot comparison also removed (else it catches the count
# change first), dropping the id comparison lets the late request through.
[ "$( (
    eval "$(python3 -c 'import sys; s=sys.stdin.read()
for o in ["($b | type) == \"object\" and $a == $b", "([ .[] | select((.user.login // \"\") != $bot) | .id | tostring ] | sort) == ($s.counts | keys | sort)"]:
    assert s.count(o)==1, o; s=s.replace(o,"true")
print(s)' <<<"$_wbs_ev_src")"
    _wbs_late_run
  ) )" = clear/bound-request-answered ] || bad="$bad [mutant-snapshot-ids-not-load-bearing]"
_wbst() { # <snapshot-now-json> <stability-json> -> stable|moved
  ( p4b_comment_history_snapshot() { printf '%s\n' "$_wbst_now"; }; _wbst_now="$1"
    if p4b_wave_binding_stable owner/repo 7 "$2"; then echo stable; else echo moved; fi )
}
[ "$(_wbst '{"edited":{},"counts":{"501":0,"800":1}}' "$_wbs_stab")" = stable ] || bad="$bad [stable-unchanged-moved]"
# Direct Phase 4b review on #2888: a comment that gains and loses a mention
# inside one second keeps its REST updated_at and body; its edit count still
# moves, and the read that sees it is the only one after final accounting.
[ "$(_wbst '{"edited":{},"counts":{"501":0,"800":3}}' "$_wbs_stab")" = moved ] || bad="$bad [stable-same-second-edit-missed]"
# A new comment, edited or not, is new evidence.
[ "$(_wbst '{"edited":{},"counts":{"501":0,"800":1,"903":0}}' "$_wbs_stab")" = moved ] || bad="$bad [stable-new-comment-missed]"
[ "$(_wbst '{"edited":{},"counts":{"501":0,"800":1}}' '')" = moved ] || bad="$bad [stable-without-evidence-passed]"
[ "$(_wbst null "$_wbs_stab")" = moved ] || bad="$bad [stable-unreadable-passed]"
# The mutation that drops the count comparison passes the same-second edit.
[ "$( (
    eval "$(python3 -c 'import sys; s=sys.stdin.read(); o="$b.counts == $a"; assert s.count(o)==1; print(s.replace(o,"true"))' \
      <<<"$(sed -n '/^p4b_wave_binding_stable() {/,/^}/p' "$LIB")")"
    _wbst '{"edited":{},"counts":{"501":0,"800":3}}' "$_wbs_stab"
  ) )" = stable ] || bad="$bad [mutant-stable-counts-not-load-bearing]"

# Barrier integration through the production arm. The diagnostic stub exits
# 0 (Codex spoke on this head) throughout: unbound, that alone opens. The
# summary comment's live body rides in the comments; its earlier versions
# come from the edit-history query (P4B_TEST_SUMMARY_EDITS).
_wb_live() { # <version-json> -> the summary comment carrying it as its live body
  printf '%s' "$1" | jq -c '{id:9000,node_id:"IC_summary",user:{login:"chatgpt-codex-connector[bot]"},
    created_at:"2026-10-29T11:00:00Z",updated_at:.at,body}'
}
_wb_edits() { # <versions-json> -> userContentEdits connection
  printf '%s' "$1" | jq -c '{totalCount:length,nodes:[ .[] | {editedAt:.at,diff:.body} ]}'
}
_wb_auto_v="$( { _wb_ver running 'PR opened' 2026-10-29T11:58:00Z 2026-10-29T11:58:01Z; _wb_ver completed 'PR opened' 2026-10-29T12:03:00Z 2026-10-29T12:03:01Z; } | _vs)"
_wb_auto="[$_WB_R,$(_wb_live "$(printf '%s' "$_wb_auto_v" | jq -c '.[1]')")]"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_TEST_COMMENTS_JSON="$_wb_auto" P4B_TEST_LIVE_HEAD="$_wb_H" \
  _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 0 ] || bad="$bad [unbound-auto-review-no-longer-opens:$rc]"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="$_wb_auto" P4B_TEST_SUMMARY_EDITS="$(_wb_edits "$_wb_auto_v")" \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | jq -e '.codex == "not-yet" and .codex_evidence == "wave-request-no-run-for-bound-request"
    and .wave_binding.reason == "no-run-for-bound-request" and .wave_binding.bound_request == 501' >/dev/null \
  || bad="$bad [bound-auto-review-not-held:$rc:$(printf '%s' "$out" | jq -c '{codex,codex_evidence}' 2>/dev/null)]"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="[$_WB_R,$(_wb_live "$(printf '%s' "$_WB_ANSWER" | jq -c '.[1]')")]" \
  P4B_TEST_SUMMARY_EDITS="$(_wb_edits "$_WB_ANSWER")" \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.codex == "reported" and .codex_evidence == "wave-request-answered"
    and .request_budget.request_generation == [501]' >/dev/null \
  && printf '%s' "$out" | jq -e '.wave_binding.state == "clear" and (.wave_binding | has("stability") | not)' >/dev/null \
  || bad="$bad [bound-answer-not-open-or-no-generation:$rc:$(printf '%s' "$out" | jq -c '{codex,codex_evidence,request_budget}' 2>/dev/null)]"
# The live body alone (Completed) is not enough: without the Running version
# that dates the run's start, the binding holds.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="[$_WB_R,$(_wb_live "$(printf '%s' "$_WB_ANSWER" | jq -c '.[1]')")]" \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad [bound-live-body-only-opened:$rc]"
# An unreadable edit history holds; it never reads as an empty history.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="[$_WB_R,$(_wb_live "$(printf '%s' "$_WB_ANSWER" | jq -c '.[1]')")]" \
  P4B_TEST_SUMMARY_EDITS_FAIL=true \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | jq -e '.codex_evidence == "wave-request-summary-history-unreadable"' >/dev/null \
  || bad="$bad [bound-unreadable-history-not-held:$rc]"
# A truncated history page (more edits than returned) is unreadable too.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="[$_WB_R,$(_wb_live "$(printf '%s' "$_WB_ANSWER" | jq -c '.[1]')")]" \
  P4B_TEST_SUMMARY_EDITS="$(_wb_edits "$_WB_ANSWER" | jq -c '.totalCount = 150')" \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad [bound-truncated-history-opened:$rc]"
# Liveness: a bound hold that outlives the budget does not retry forever. It
# ends in today's escalation (exit 4 at the orchestrator), and that result
# names the binding and carries its evidence for whoever surfaces it.
mkdir -p "$WORK/barrier-state/phase-4b-barrier"
printf '%s\n' "$(( $(date +%s) - 5000 ))" >"$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_wb_H.pending"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="$_wb_auto" P4B_TEST_SUMMARY_EDITS="$(_wb_edits "$_wb_auto_v")" \
  P4B_TEST_LIVE_HEAD="$_wb_H" _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | jq -e '.decision == "escalate"
    and (.reason | test("wave Codex request 501 held: no-run-for-bound-request"))
    and .wave_binding.reason == "no-run-for-bound-request" and (.wave_binding.requests | length) == 1' >/dev/null \
  || bad="$bad [bound-hold-expiry-not-surfaced:$rc:$(printf '%s' "$out" | jq -c '{decision,reason}' 2>/dev/null)]"
[ ! -f "$WORK/barrier-state/phase-4b-barrier/owner-repo-pr7-$_wb_H.pending" ] || bad="$bad [bound-hold-expiry-kept-marker]"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=777 P4B_TEST_COMMENTS_JSON="$_wb_auto" P4B_TEST_LIVE_HEAD="$_wb_H" \
  _barrier 0 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 4 ] && printf '%s' "$out" | jq -e '.decision == "error" and .codex_evidence == "wave-request-bound-request-missing"' >/dev/null \
  || bad="$bad [bound-missing-request-not-fail-closed:$rc]"
# Phase 4b on #2875: the publication fence re-runs the whole binding after the
# adapter and as the last read before the POST, so a foreign or prose request
# that lands during the adapter run (invisible to the author-only generation
# fences) holds instead of being approved over. Exercised as extracted.
grep -q '^  revalidate_wave_binding post-adapter$' "$ORCH" || bad="$bad [fence-unwired-post-adapter]"
# Phase 4b on #2888: the full evaluation runs before the last feedback
# accounting (its reads are slow, and a finding that lands during them must
# still be accounted for); only the one-read stability check is left between
# that accounting and the payload.
_wbf_full=$(grep -n '^  \[ "\$event" != "APPROVE" \] || revalidate_wave_binding pre-post$' "$ORCH" | cut -d: -f1)
_wbf_acct=$(grep -n '^  \[ "\$event" != "APPROVE" \] || refuse_approval_if_feedback_unaccounted$' "$ORCH" | tail -1 | cut -d: -f1)
_wbf_final=$(grep -n '^  \[ "\$event" != "APPROVE" \] || revalidate_wave_binding_stable$' "$ORCH" | cut -d: -f1)
_wbf_payload=$(grep -n '^  payload_file="\$(mktemp ' "$ORCH" | cut -d: -f1)
[ -n "$_wbf_full" ] && [ -n "$_wbf_acct" ] && [ "$_wbf_acct" = "$((_wbf_full + 1))" ] || bad="$bad [fence-full-not-inside-accounting:$_wbf_full/$_wbf_acct]"
[ -n "$_wbf_final" ] && [ "$_wbf_payload" = "$((_wbf_final + 1))" ] || bad="$bad [fence-not-last-before-payload:$_wbf_final/$_wbf_payload]"
_wbf_src="$(sed -n '/^revalidate_wave_binding() {/,/^}/p' "$ORCH")"
_wbf() { # <bound-id> <evaluate-state> <where>
  (
    eval "$_wbf_src"
    # shellcheck disable=SC2034  # read by the eval'd orchestrator function
    REPO=owner/repo PR=7 HEAD="$_wb_H"
    # shellcheck disable=SC2034  # read by the eval'd orchestrator function
    P4B_BARRIER_WAVE_CODEX_REQUEST="$1"
    # shellcheck disable=SC2034  # read by the eval'd orchestrator function
    P4B_PRE_ADAPTER_CODEX_EVIDENCE="${_wbf_evidence:-wave-request-answered}"
    p4b_wave_binding_evaluate() { jq -nc --arg s "$_wbf_state" '{state:$s,reason:"request-after-bound-request",requests:[{id:501},{id:600}]}'; }
    cleanup_pre_post_refusal_side_effects() { echo "cleanup"; }
    hold_for_external_review() { printf 'hold:%s\n' "$(printf '%s' "$1" | jq -c '{codex_evidence,n:(.wave_binding.requests | length)}')"; exit 6; }
    _wbf_state="$2"
    revalidate_wave_binding "$3"
    echo continued
  )
}
[ "$(_wbf 501 clear post-adapter)" = continued ] || bad="$bad [fence-clear-held]"
[ "$(_wbf '' hold post-adapter)" = continued ] || bad="$bad [fence-unbound-consulted]"
_o="$(_wbf 501 hold post-adapter)" && _r=0 || _r=$?
[ "$_r" = 6 ] && [ "$_o" = 'hold:{"codex_evidence":"wave-request-request-after-bound-request","n":2}' ] || bad="$bad [fence-hold-wrong:$_r:$_o]"
_o="$(_wbf 501 hold pre-post)" && _r=0 || _r=$?
[ "$_r" = 6 ] && printf '%s' "$_o" | grep -q '^cleanup$' || bad="$bad [fence-pre-post-no-cleanup:$_r]"
# Codex on #2888: a bound wave whose barrier opened on the account-block
# waiver (no request can be answered) is not fenced; only a dispatch the
# answered binding authorized is.
[ "$(_wbf_evidence=account-or-connection-block _wbf 501 hold post-adapter)" = continued ] \
  || bad="$bad [fence-blocks-account-waiver]"
# The full fence records the clear's stability evidence, and the last check
# before the payload holds (with pre-POST cleanup) when a request moved.
[ "$( (
    eval "$_wbf_src"
    # shellcheck disable=SC2034  # read by the eval'd orchestrator function
    REPO=owner/repo PR=7 HEAD="$_wb_H" P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_PRE_ADAPTER_CODEX_EVIDENCE=wave-request-answered
    p4b_wave_binding_evaluate() { jq -nc '{state:"clear",stability:{counts:{"501":0}}}'; }
    revalidate_wave_binding pre-post
    printf '%s' "$P4B_WAVE_BINDING_STABILITY"
  ) )" = '{"counts":{"501":0}}' ] || bad="$bad [fence-stability-not-recorded]"
_wbf_stable_src="$(sed -n '/^revalidate_wave_binding_stable() {/,/^}/p' "$ORCH")"
_wbfs() { # <stable-rc> [evidence]
  (
    eval "$_wbf_stable_src"
    # shellcheck disable=SC2034  # read by the eval'd orchestrator function
    REPO=owner/repo PR=7 HEAD="$_wb_H" P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_PRE_ADAPTER_CODEX_EVIDENCE="${2:-wave-request-answered}"
    p4b_wave_binding_stable() { return "$_wbfs_rc"; }
    cleanup_pre_post_refusal_side_effects() { echo "cleanup"; }
    hold_for_external_review() { printf 'hold:%s\n' "$(printf '%s' "$1" | jq -r .codex_evidence)"; exit 6; }
    _wbfs_rc="$1"
    revalidate_wave_binding_stable
    echo continued
  )
}
[ "$(_wbfs 0)" = continued ] || bad="$bad [stable-fence-held-on-stable]"
[ "$(_wbfs 1 account-or-connection-block)" = continued ] || bad="$bad [stable-fence-blocks-account-waiver]"
_o="$(_wbfs 1)" && _r=0 || _r=$?
[ "$_r" = 6 ] && [ "$_o" = "$(printf 'cleanup\nhold:wave-request-requests-changed-before-post')" ] || bad="$bad [stable-fence-hold-wrong:$_r:$_o]"
# The account-block waiver is unchanged: no request can be answered.
rm -rf "$WORK/barrier-state/phase-4b-barrier"
out="$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 P4B_TEST_COMMENTS_JSON="[$_WB_R]" P4B_TEST_LIVE_HEAD="$_wb_H" \
  _barrier 2 0 "{\"head_sha\":\"$_wb_H\"}" "$WORK/barrier-both.yml" "$_wb_H")" && rc=0 || rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r .codex)" = waived ] || bad="$bad [bound-account-block-changed:$rc]"
# The posture is the orchestrator's alone: sourcing the library resets it.
[ "$(P4B_BARRIER_WAVE_CODEX_REQUEST=501 bash -c '. "$1"; printf %s "$P4B_BARRIER_WAVE_CODEX_REQUEST"' _ "$LIB")" = "" ] \
  || bad="$bad [posture-inherited]"
# The orchestrator accepts the flag only as a positive id with a wave scope.
_wb_orch_err="$(bash "$ORCH" 7 --repo o/r --wave-codex-request 501 --dry-run 2>&1)" && bad="$bad [flag-without-scope-accepted]"
printf '%s' "$_wb_orch_err" | grep -q -- '--wave-codex-request requires --wave-scope-file' || bad="$bad [flag-without-scope-message]"
_wb_orch_err="$(bash "$ORCH" 7 --repo o/r --wave-scope-file /dev/null --wave-codex-request 5x1 --dry-run 2>&1)" && bad="$bad [non-numeric-flag-accepted]"
printf '%s' "$_wb_orch_err" | grep -q -- '--wave-codex-request must be a positive comment id' || bad="$bad [non-numeric-flag-message]"
rm -rf "$WORK/barrier-state/phase-4b-barrier"
if [ -z "$bad" ]; then
  pass "#2771: the wave audit's Codex arm clears only on the answer to its own request; every named window holds, each guard is mutation-checked"
else
  fail "#2771: wave request binding wrong:$bad"
fi


# shellcheck shell=bash
# tests/phase_4b_automation/15-resume-and-summary.sh: part 15 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 10243-10461 follow; concatenated bodies equal the unsplit suite (#3032) ---
# The resume path (#847): fires only on observed=paused WITH an identified
# pause note, posts `@<bot> resume` through the same wrapper, dedups per pause
# NOTE across heads — never on the head alone.
bad=""
printf '#!/bin/sh\necho "[]"\n' >"$WORK/wp-bin/gh"
chmod +x "$WORK/wp-bin/gh"
_resume() { # <probe_json> [dry] [head]
  (
    export P4B_ACCT_STATE_DIR="$WORK/wp-state"
    export P4B_CLAIM_DIR="$WORK/wp-claims"
    export P4B_GH_AS_REVIEWER="$WORK/wp-wrapper.sh"
    export PATH="$WORK/wp-bin:$PATH"
    p4b_barrier_maybe_resume owner/repo 7 "${3:-rhead1}" rev-bot "$1" "${2:-false}"
  )
}
# Two resume keys (#862 and its regression): the EXACT key is the note id plus
# the head, the FAMILY is every key for that note id. `_pj` defaults the note's
# fresh_at to 12:00:00Z and takes an override, because an in-place edit of one
# pause note is exactly a fresh_at that moves while the id does not.
_ek() { printf 'pause-%s-%s' "$1" "${2:-rhead1}"; }
_pj() { printf '{"probe":{"observed":"%s"},"review":{"id":%s,"fresh_at":"%s"}}' "$1" "$2" "${3:-2026-06-04T12:00:00Z}"; }
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj none 771)")" = "skipped" ]       || bad="$bad none-not-skipped"
[ "$(_resume "$(_pj rate_limit 771)")" = "skipped" ] || bad="$bad ratelimit-not-skipped"
[ "$(_resume '{"probe":{"observed":"paused"}}')" = "resume-unidentified" ]  || bad="$bad no-id-not-declined"
[ "$(_resume "$(_pj paused 771)" true)" = "would-resume" ] || bad="$bad dry-not-would"
[ ! -s "$WORK/wp-writes.log" ] || bad="$bad gated-cases-delivered"
[ "$(_resume "$(_pj paused 771)")" = "resumed" ] || bad="$bad paused-not-resumed"
grep -q 'resume' "$WORK/wp-writes.log" || bad="$bad resume-verb-missing"
grep -q 'review' "$WORK/wp-writes.log" && bad="$bad resume-posted-review"
# #862: a PRIOR episode's marked resume must not spend the current one. A new
# pause episode costs the bot new reviewed commits, so it arrives on a new
# HEAD, and CodeRabbit rewrites its one pause note rather than posting another
# — same comment id, fresh_at bumped past the resume that answered the last
# episode. Keyed on the id alone, that old marker was still on the timeline and
# the new episode returned `already-resumed` (measured on origin/main): a
# paused bot left paused until the bound escalated to a human, the one outcome
# the recovery exists to avoid. The old resume's bare first line does not
# rescue it either — its created_at predates the new note's fresh_at, so the
# interop arm excludes it too.
jq -n --arg m "$(p4b_barrier_marker resume "$(_ek 771 oldhead)")" \
  '[{user:{login:"rev-bot"},created_at:"2026-06-04T11:00:00Z",body:("@coderabbitai resume\n\n"+$m)}]' \
  >"$WORK/wp-comments.json"
printf '#!/bin/sh\ncat "%s"\n' "$WORK/wp-comments.json" >"$WORK/wp-bin/gh"
chmod +x "$WORK/wp-bin/gh"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 771)")" = "resumed" ] || bad="$bad stale-episode-suppressed"
# The cross-head half round 1 asked for, which is what keeps that recovery from
# firing on every Codex-forced push: the SAME standing note, unedited since our
# resume answered it, is still answered from a different head. Note the marker
# below sits on an `oldhead` key and the retry runs on `rhead1`. The command is
# NOT the first line in these two fixtures, deliberately: the bare interop arm
# matches only a first-line command, so putting it lower isolates the marker
# arm — with a realistic body, both arms fire and neither is being measured.
jq -n --arg m "$(p4b_barrier_marker resume "$(_ek 771 oldhead)")" \
  '[{user:{login:"rev-bot"},created_at:"2026-06-04T12:00:30Z",body:($m+"\n\n@coderabbitai resume")}]' \
  >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 771)")" = "already-resumed" ] || bad="$bad standing-note-re-resumed"
[ ! -s "$WORK/wp-writes.log" ] || bad="$bad standing-note-delivered"
# The pre-#862 id-only marker spelling still counts, so the first run after
# this ships does not re-resume a PR that already carries one.
jq -n --arg m "$(p4b_barrier_marker resume pause-771)" \
  '[{user:{login:"rev-bot"},created_at:"2026-06-04T12:00:30Z",body:($m+"\n\n@coderabbitai resume")}]' \
  >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 771)")" = "already-resumed" ] || bad="$bad legacy-marker-missed"
# ...and the OTHER direction, pinned because it is a decision rather than an
# oversight (Codex P2, round 2). A legacy marker OLDER than the note's current
# fresh_at does NOT count, so an in-place edit during the upgrade window buys
# one more resume. Exempting the legacy arm from the floor would suppress that
# resume — but a legacy marker carries no head and no episode, so the exemption
# is at-most-once-per-note-id-forever, which is #862's original defect: a note
# genuinely re-paused after the marker was written would never be answered and
# the bound would page a human. #862 ranks a missed resume above a duplicated
# one, so the floor stays and the duplicate is the priced side. Bounded at one
# per head, and only on a PR that straddles the upgrade.
jq -n --arg m "$(p4b_barrier_marker resume pause-771)" \
  '[{user:{login:"rev-bot"},created_at:"2026-06-04T11:59:00Z",body:($m+"\n\n@coderabbitai resume")}]' \
  >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 771)")" = "resumed" ] || bad="$bad legacy-marker-exempted-from-floor"
# A spent pause note stays spent within its OWN episode — and note this
# marker's created_at TIES the note's fresh_at, which is why the family arm
# compares `>=` and not `>`: GitHub timestamps carry second precision, so our
# own resume can tie the note it answers, and a tie is an answer. A NEW pause
# note is still a fresh recovery, and a bare resume from coderabbit-wait.sh's
# own path INSIDE the episode is recognised (round-2 interop): two paths, one
# spent test.
jq -n --arg m "$(p4b_barrier_marker resume "$(_ek 771)")" --arg t "x $(p4b_barrier_marker trigger rhead1)" \
  '[{user:{login:"rev-bot"},created_at:"2026-06-04T12:00:00Z",body:("@coderabbitai resume\n\n"+$m)},
    {user:{login:"rev-bot"},created_at:"2026-06-04T11:00:00Z",body:$t}]' >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 771)")" = "already-resumed" ] || bad="$bad pause-not-deduped"
[ "$(_resume "$(_pj paused 888)")" = "resumed" ] || bad="$bad new-pause-blocked"
[ -s "$WORK/wp-writes.log" ] || bad="$bad new-pause-not-delivered"
# coderabbit-wait.sh's markerless resume, created after the note's fresh_at.
jq -n '[{user:{login:"rev-bot"},created_at:"2026-06-04T12:30:00Z",body:"@coderabbitai resume"}]' >"$WORK/wp-comments.json"
printf '#!/bin/sh\ncat "%s"\n' "$WORK/wp-comments.json" >"$WORK/wp-bin/gh"
chmod +x "$WORK/wp-bin/gh"
: >"$WORK/wp-writes.log"
[ "$(_resume "$(_pj paused 999)")" = "already-resumed" ] || bad="$bad wait-resume-not-recognised"
[ ! -s "$WORK/wp-writes.log" ] || bad="$bad interop-delivered"
# ...and one posted under a DIFFERENT trusted identity (the authoring
# session's PAT vs this Phase 4b session's) counts too, per
# available_reviewers — while an identity outside the allowlist never does.
cat >"$WORK/wp-policy.yml" <<'EOF2'
available_reviewers:
  - other-rev
EOF2
jq -n '[{user:{login:"other-rev"},created_at:"2026-06-04T12:30:00Z",body:"@coderabbitai resume"}]' >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
_out="$( ( export MERGEPATH_REVIEW_POLICY_PATH="$WORK/wp-policy.yml"; _resume "$(_pj paused 555)" ) )"
[ "$_out" = "already-resumed" ] || bad="$bad other-identity-not-recognised"
jq -n '[{user:{login:"randomer"},created_at:"2026-06-04T12:30:00Z",body:"@coderabbitai resume"}]' >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
_out="$( ( export MERGEPATH_REVIEW_POLICY_PATH="$WORK/wp-policy.yml"; _resume "$(_pj paused 556)" ) )"
[ "$_out" = "resumed" ] || bad="$bad untrusted-identity-counted"
# A trusted reviewer resuming a DIFFERENT bot is not the CodeRabbit recovery.
jq -n '[{user:{login:"other-rev"},created_at:"2026-06-04T12:30:00Z",body:"@renovate resume"}]' >"$WORK/wp-comments.json"
: >"$WORK/wp-writes.log"
_out="$( ( export MERGEPATH_REVIEW_POLICY_PATH="$WORK/wp-policy.yml"; _resume "$(_pj paused 557)" ) )"
[ "$_out" = "resumed" ] || bad="$bad other-bot-counted"
if [ -z "$bad" ]; then
  pass "#847/#862: resume fires only on an identified pause, dedups per pause NOTE across heads, never on the trigger marker"
else
  fail "#847/#862: resume path wrong:$bad"
fi

# The DUAL of the #862 property, and the regression that shipped with this
# branch's first shape. `fresh_at` is max(created_at, updated_at) of the pause
# note — its EDIT time, not an episode identity. CodeRabbit edits ONE pause
# comment in place, and coderabbit-wait.sh documents the same for its summary
# ("a Finishing-Touches checkbox edit bumped it"), so any identity derived from
# fresh_at alone mints a brand-new episode on every such edit: the marker
# written for the previous one goes invisible, the bare arm cannot rescue it
# (our resume necessarily predates the newer edit), and the barrier posts
# again — once per edit, against the five-per-hour allowance the marker exists
# to conserve. Measured on the fresh_at-keyed shape: four retries against ONE
# note, THREE resumes delivered, every one of them reported `resumed` rather
# than `already-resume-duplicate`, so the duplicate surfacing could not see the
# class either.
#
# Real p4b_barrier_maybe_resume, a gh stub serving a timeline that the
# reviewer-wrapper stub APPENDS each posted resume to, one note id, one head,
# fresh_at advancing underneath: exactly one resume is delivered.
bad=""
echo '[]' >"$WORK/wp-comments.json"
printf '#!/bin/sh\ncat "%s"\n' "$WORK/wp-comments.json" >"$WORK/wp-bin/gh"
chmod +x "$WORK/wp-bin/gh"
cat >"$WORK/wp-wrapper.sh" <<EOF
#!/bin/sh
printf 'WRITE: %s\\n' "\$(printf '%s' "\$*" | tr '\\n' ' ')" >>"$WORK/wp-writes.log"
body=""
while [ \$# -gt 0 ]; do
  if [ "\$1" = "--body" ]; then body="\$2"; break; fi
  shift
done
jq --arg b "\$body" '. + [{user:{login:"rev-bot"},created_at:"2026-06-04T12:00:10Z",body:\$b}]' \\
  "$WORK/wp-comments.json" >"$WORK/wp-comments.next" || exit 1
mv "$WORK/wp-comments.next" "$WORK/wp-comments.json"
exit 0
EOF
chmod +x "$WORK/wp-wrapper.sh"
: >"$WORK/wp-writes.log"
_seq=""
for _f in 2026-06-04T12:00:00Z 2026-06-04T12:00:00Z 2026-06-04T12:00:55Z 2026-06-04T12:01:50Z; do
  _seq="$_seq $(_resume "$(_pj paused 771 "$_f")")"
done
[ "$_seq" = " resumed already-resumed already-resumed already-resumed" ] || bad="$bad seq=$_seq"
_n="$(grep -c '^WRITE:' "$WORK/wp-writes.log" 2>/dev/null || true)"
[ "${_n:-0}" = "1" ] || bad="$bad delivered=$_n"
# ...while a genuinely NEW episode is still recovered: re-pausing costs the bot
# new reviewed commits, so the rewritten note arrives on a new head, and
# neither half of the marker arm answers it.
[ "$(_resume "$(_pj paused 771 2026-06-04T13:00:00Z)" false newhead)" = "resumed" ] \
  || bad="$bad new-episode-blocked"
_n="$(grep -c '^WRITE:' "$WORK/wp-writes.log" 2>/dev/null || true)"
[ "${_n:-0}" = "2" ] || bad="$bad new-episode-delivered=$_n"
if [ -z "$bad" ]; then
  pass "#862 dual: in-place edits of one pause note buy no second resume; a note rewritten on a new head still does"
else
  fail "#862 dual: in-episode resume dedup wrong:$bad"
fi
# Restore the non-appending wrapper for anything after this.
printf '#!/bin/sh\nprintf "WRITE: %%s\\n" "$(printf "%%s" "$*" | tr "\\n" " ")" >>"%s"\nexit 0\n' \
  "$WORK/wp-writes.log" >"$WORK/wp-wrapper.sh"
chmod +x "$WORK/wp-wrapper.sh"

# Composition: the barrier surfaces the resume outcome and keeps the trigger
# declined on paused (asking a refusing provider is still forbidden).
cat >"$WORK/barrier-bin/gh" <<'EOF'
#!/bin/sh
if [ "${1:-}" = api ] && [ "${2:-}" = repos/owner/repo/pulls/7 ]; then
  for prev in "$@"; do
    [ "${want_jq:-false}" = true ] && { printf '{"head":{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}' | jq -r "$prev"; exit; }
    [ "$prev" = --jq ] && want_jq=true
  done
  printf '{"head":{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}\n'; exit
fi
printf '[]\n'
EOF
chmod +x "$WORK/barrier-bin/gh"
bad=""
out="$(_barrier 0 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"paused"},"review":{"id":771}}')" && rc=0 || rc=$?
[ "$rc" = 1 ] || bad="$bad paused-rc"
printf '%s' "$out" | jq -e '.resume == "would-resume"' >/dev/null 2>&1 || bad="$bad paused-resume-field"
printf '%s' "$out" | jq -e '.trigger == "declined"' >/dev/null 2>&1 || bad="$bad paused-trigger"
out="$(_barrier 0 7 '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"observed":"none"}}')" && rc=0 || rc=$?
printf '%s' "$out" | jq -e '.resume == "skipped"' >/dev/null 2>&1 || bad="$bad none-resume-field"
if [ -z "$bad" ]; then
  pass "#847: the barrier surfaces resume in its JSON and still declines the trigger on paused"
else
  fail "#847: barrier resume wiring wrong:$bad"
fi

echo
echo "Summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

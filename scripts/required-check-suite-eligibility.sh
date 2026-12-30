#!/usr/bin/env bash
# scripts/required-check-suite-eligibility.sh: which required contexts can
# GitHub count on this PR's head right now? (#1261)
#
# Usage:
#   scripts/required-check-suite-eligibility.sh <owner/repo> <pr-number>
#
# Read-only. It applies the rule GitHub documents in "Troubleshooting
# required status checks" (docs.github.com, section "Check runs created
# with GITHUB_TOKEN stay Expected"):
#
#   Required status checks only evaluate the latest check suite for each
#   workflow. A check run created through the REST API with GITHUB_TOKEN is
#   added to an existing GitHub Actions check suite on the commit, not
#   necessarily the suite of the run that created it. If that suite belongs
#   to an older run of a workflow that has a newer run on the commit, the
#   check run does not count, although it still lists as successful.
#
# Measured on the fleet on 2026-12-30 (#1261), "latest" is chosen per
# workflow AND triggering event: a push run and a pull_request run of one
# workflow on the same head are both current. Only the events that GitHub
# evaluates for pull requests can make a suite current (push, pull_request,
# pull_request_review, pull_request_target, deployment, deployment_status).
# That rule predicted mergeStateStatus correctly for 15 of 15 open fleet PRs,
# 14 of 14 PRs at the moment GitHub merged them, and swipewatch#246 up to
# its admin merge.
#
# Why it matters here. The Checks-API lineage of every Mergepath context
# (the publisher, the sweeps, the relays) coalesces into one shared suite on
# each head: the first GitHub Actions suite created there. When that suite's
# workflow later runs again on the same head with the same event (Auto-clear
# blocking labels does, on every label change), every Checks-API run on the
# head stops counting, green or red. A context with no job-native producer on
# that head, such as "Codex P1 unresolved threads" on a Dependabot PR, then
# reads as "Expected" for as long as the head lives, and an armed auto-merge
# never fires. Republishing cannot help: new Checks-API runs land in the
# same superseded suite.
#
# Output: one line per required context, then a summary. For a context that
# GitHub cannot count, it names the superseded suite, its workflow and event,
# and the newer run that superseded it.
#
# Exit status:
#   0  every required context has a counted run, and the latest counted run
#      in each counted suite is success, neutral or skipped
#   1  at least one required context is not satisfied under the rule
#   2  usage error
#   3  not established: a read failed or an answer was malformed
#
# Limits. It reads the branch's classic protection through the branch
# endpoint (readable without admin) and does not evaluate rulesets. It sees
# what GitHub lists at the moment of the read. It does not decide merges: it
# explains them. Nothing gates on its exit status.

set -euo pipefail

usage() {
  echo "Usage: $0 <owner/repo> <pr-number>" >&2
  exit 2
}
not_established() {
  echo "not established: $*"
  exit 3
}

[ $# -eq 2 ] || usage
REPO=$1
PR=$2
[[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || usage
[[ "$PR" =~ ^[1-9][0-9]*$ ]] || usage

for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || not_established "required tool '$tool' not found on PATH"
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/required-check-suite-eligibility.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

if ! gh api "repos/$REPO/pulls/$PR" >"$WORK/pr.json" 2>/dev/null; then
  not_established "could not read $REPO#$PR"
fi
HEAD_SHA=$(jq -r '.head.sha // empty' "$WORK/pr.json" 2>/dev/null) || HEAD_SHA=""
BASE_REF=$(jq -r '.base.ref // empty' "$WORK/pr.json" 2>/dev/null) || BASE_REF=""
[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || not_established "$REPO#$PR has no readable head SHA"
[ -n "$BASE_REF" ] || not_established "$REPO#$PR has no readable base branch"

# The branch endpoint carries the classic required checks for any reader;
# the protection endpoint needs admin, which a reviewer token lacks.
if ! gh api "repos/$REPO/branches/$BASE_REF" >"$WORK/branch.json" 2>/dev/null; then
  not_established "could not read branch '$BASE_REF' of $REPO"
fi
# A null or shapeless answer is not "no required checks": a protected branch
# must carry its required_status_checks with array fields.
if ! jq -e '
    type == "object" and (.protected | type) == "boolean"
    and (if .protected then
           (.protection.required_status_checks | type) == "object"
           and ((.protection.required_status_checks.contexts // []) | type) == "array"
           and ((.protection.required_status_checks.checks // []) | type) == "array"
           and all(.protection.required_status_checks.checks[]?;
                   (.context | type) == "string"
                   and ((.app_id | type) == "number" or .app_id == null))
         else true end)' "$WORK/branch.json" >/dev/null 2>&1; then
  not_established "the answer for branch '$BASE_REF' of $REPO is malformed"
fi
if ! jq -c '
    (.protection.required_status_checks // {}) as $r
    | ([ $r.checks[]? | {context, app_id} ]) as $checks
    | $checks + [ $r.contexts[]? as $c
                  | select([ $checks[].context ] | index($c) | not)
                  | {context: $c, app_id: null} ]' \
    "$WORK/branch.json" >"$WORK/required.json" 2>/dev/null; then
  not_established "could not parse the required checks of '$BASE_REF'"
fi
if [ "$(jq 'length' "$WORK/required.json")" -eq 0 ]; then
  echo "$REPO#$PR: branch '$BASE_REF' requires no status checks; nothing to evaluate."
  exit 0
fi

if ! gh api --paginate --slurp -X GET "repos/$REPO/actions/runs" \
    -f head_sha="$HEAD_SHA" -f per_page=100 >"$WORK/workflow-runs.json" 2>/dev/null; then
  not_established "could not list the workflow runs on $HEAD_SHA"
fi

# One listing per required context. filter=latest is GitHub's own choice of
# the current run of that name in each check suite.
: >"$WORK/check-runs.jsonl"
while IFS= read -r entry; do
  ctx=$(jq -r '.context' <<<"$entry")
  if ! pages=$(gh api --paginate --slurp -X GET "repos/$REPO/commits/$HEAD_SHA/check-runs" \
      -f check_name="$ctx" -f filter=latest -f per_page=100 2>/dev/null); then
    not_established "could not read the '$ctx' check runs on $HEAD_SHA"
  fi
  if ! jq -c --argjson e "$entry" '{context: $e.context, app_id: $e.app_id, pages: .}' \
      <<<"$pages" >>"$WORK/check-runs.jsonl" 2>/dev/null; then
    not_established "could not parse the '$ctx' check runs on $HEAD_SHA"
  fi
done < <(jq -c '.[]' "$WORK/required.json")

# A commit status can meet or block a required context too: any status for
# an unpinned context, and one from the pinned app for a pinned context.
if ! gh api --paginate --slurp -X GET "repos/$REPO/commits/$HEAD_SHA/statuses" \
    -f per_page=100 >"$WORK/statuses.json" 2>/dev/null; then
  not_established "could not read the commit statuses on $HEAD_SHA"
fi

# Every listing must have the documented shape before it is classified: a
# page without its array, or a run without the fields the rule keys on, would
# otherwise read as missing evidence and could turn into PASS.
SHAPE_JQ=$(cat <<'JQ'
def num($k): (.[$k] | type) == "number";
def str($k): (.[$k] | type) == "string";
($wr | length) == 1 and ($wr[0] | type) == "array"
and all($wr[0][]; type == "object" and (.workflow_runs | type) == "array"
        and all(.workflow_runs[]; type == "object" and num("id") and num("workflow_id")
                and num("check_suite_id") and str("event")))
and all($cr[]; type == "object" and (.pages | type) == "array"
        and all(.pages[]; type == "object" and (.check_runs | type) == "array"
                and all(.check_runs[]; type == "object" and num("id") and str("status")
                        and ((.check_suite.id | type) == "number")
                        and ((.app.id | type) == "number"))))
and ($st | length) == 1 and ($st[0] | type) == "array"
and all($st[0][]; type == "array" and all(.[]; type == "object" and str("context") and str("state")))
JQ
)
if ! jq -n -e --slurpfile wr "$WORK/workflow-runs.json" --slurpfile st "$WORK/statuses.json" \
    --slurpfile cr "$WORK/check-runs.jsonl" "$SHAPE_JQ" >/dev/null 2>&1; then
  not_established "a listing for $HEAD_SHA has an unexpected shape"
fi

# The rule lives in a quoted heredoc: bash 3.2 mis-parses parentheses inside
# a single-quoted argument of $( ).
RULE_JQ=$(cat <<'JQ'
def evaluated_events:
  ["push", "pull_request", "pull_request_review", "pull_request_target",
   "deployment", "deployment_status"];
def green: . as $c | ["success", "neutral", "skipped"] | index($c) != null;
def state: if .status == "completed" then (.conclusion // "unknown") else "pending" end;

([ $wr[0][]?.workflow_runs[]? ]) as $runs
| ($runs | map({key: (.check_suite_id | tostring),
                value: {workflow: .workflow_id, name: .name, event: .event, run: .id}})
          | from_entries) as $suite
| ($runs | map(select(.event as $e | evaluated_events | index($e)))
         | group_by([.workflow_id, .event]) | map(max_by(.id))) as $current
| ($current | map({key: (.check_suite_id | tostring), value: true}) | from_entries) as $is_current
| ($current | map({key: "\(.workflow_id)|\(.event)", value: .id}) | from_entries) as $current_run
| ([ $st[0][]?[]? ]) as $statuses
| [ $cr[]
    | . as $entry
    | [ $entry.pages[]?.check_runs[]?
        | select($entry.app_id == null or .app.id == $entry.app_id) ] as $listed
    | [ $listed[]
        | (.check_suite.id | tostring) as $s
        | if (.app.slug // "") != "github-actions" then . + {class: "counted"}
          elif $suite[$s] == null then . + {class: "unmapped"}
          elif $is_current[$s] then . + {class: "counted"}
          else . + {class: "superseded", origin: $suite[$s],
                    by: $current_run["\($suite[$s].workflow)|\($suite[$s].event)"]}
          end ] as $classified
    | [ $classified[] | select(.class != "superseded") | state ] as $counted
    | ([ $statuses[] | select((.context | ascii_downcase) == ($entry.context | ascii_downcase)) ]
       | first? // null) as $latest_status
    | (if $entry.app_id == null and $latest_status != null
       then [ $latest_status.state ] else [] end) as $status_states
    # A status object does not name the app that posted it, so for a pinned
    # context a non-green same-name status may or may not count: never PASS.
    | (if $entry.app_id != null and $latest_status != null
          and ($latest_status.state | green | not)
       then $latest_status.state else null end) as $unattributed
    | ($counted + $status_states) as $all
    | [ $classified[] | select(.class == "superseded") ] as $ignored
    | {
        context: $entry.context,
        verdict: (if ($all | length) == 0 then
                    (if ($ignored | length) > 0 then "IGNORED" else "EXPECTED" end)
                  elif any($all[]; . == "pending") then "PENDING"
                  elif all($all[]; green) then (if $unattributed then "UNKNOWN" else "PASS" end)
                  else "FAILING" end),
        unattributed: $unattributed,
        counted: ($all | length),
        unmapped: ([ $classified[] | select(.class == "unmapped") ] | length),
        states: ($all | group_by(.) | map("\(.[0])×\(length)") | join(", ")),
        ignored: [ $ignored[] | {id, state: state, suite: .check_suite.id,
                                 workflow: .origin.name, event: .origin.event,
                                 run: .origin.run, by} ]
      } ]
JQ
)

if ! jq -n --slurpfile wr "$WORK/workflow-runs.json" --slurpfile st "$WORK/statuses.json" \
    --slurpfile cr "$WORK/check-runs.jsonl" "$RULE_JQ" >"$WORK/verdicts.json" 2>/dev/null; then
  not_established "could not evaluate the required checks on $HEAD_SHA"
fi

RENDER_JQ=$(cat <<'JQ'
def why:
  "all \(.ignored | length) of its current run(s) sit in superseded check suite(s): "
  + ([ .ignored[]
       | "suite \(.suite) of '\(.workflow)' (run \(.run), \(.event))"
         + (if .by then ", superseded by run \(.by)" else ", an event GitHub does not evaluate for pull requests" end)
     ] | unique | join("; "));
.[]
| "  \(.verdict | . + (" " * (9 - length))) \(.context)"
  + (if .verdict == "IGNORED" then ": " + why
     elif .verdict == "UNKNOWN" then
       ": its counted run(s) are green, but a same-name commit status reads \(.unattributed) and its"
       + " producing app cannot be read, so GitHub may count it against the pinned app"
     elif .verdict == "EXPECTED" then ": no run of this name on the head"
     elif .verdict == "PASS" then
       (if (.ignored | map(select(.state | . == "success" or . == "neutral" or . == "skipped" | not)) | length) > 0
        then " (a non-green run in a superseded suite does not count either way)" else "" end)
     else ": counted run(s) \(.states)" end)
  + (if .unmapped > 0 then " [\(.unmapped) run(s) in a suite with no listed workflow run, counted]" else "" end)
JQ
)

echo "$REPO#$PR head $HEAD_SHA: required contexts under GitHub's latest-suite-per-workflow rule"
jq -r "$RENDER_JQ" "$WORK/verdicts.json"
unsatisfied=$(jq '[ .[] | select(.verdict != "PASS") ] | length' "$WORK/verdicts.json")
if jq -e 'any(.[]; .verdict == "IGNORED")' "$WORK/verdicts.json" >/dev/null; then
  echo "  IGNORED: GitHub counts only the latest check suite of each workflow and event, and every Checks-API"
  echo "  run on this head lands in the same superseded suite, so republishing does not help."
  echo "  The context clears only when a producer GitHub counts reports green: a job-native run in a current"
  echo "  suite, a commit status GitHub counts for the context, a new head commit whose shared suite stays current,"
  echo "  or an owner-authorized admin merge (#1261)."
fi
if [ "$unsatisfied" -eq 0 ]; then
  echo "verdict: every required context counts as green."
  exit 0
fi
echo "verdict: $unsatisfied required context(s) not satisfied."
exit 1

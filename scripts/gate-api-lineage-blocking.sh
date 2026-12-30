#!/usr/bin/env bash
# scripts/gate-api-lineage-blocking.sh — does the Checks-API lineage of a
# required context block this head right now? (#2247)
#
# Usage:
#   scripts/gate-api-lineage-blocking.sh <REPO> <HEAD_SHA> <CHECK_NAME> <RUN_ID>
#
# Read-only. Exit 0 ONLY when all of these hold, read from one paginated
# `GET /commits/<HEAD_SHA>/check-runs?check_name=<CHECK_NAME>&filter=latest`:
#
#   1. The calling workflow run's own job-native run of CHECK_NAME is listed
#      (matched by RUN_ID in its details_url), so its check suite is known.
#   2. At least one Checks-API run of CHECK_NAME is listed: app
#      `github-actions`, empty external_id (Actions stamps a UUID on every
#      job-native run and a Checks-API POST leaves it empty; the same
#      discriminator as gate (a) in scripts/codex-review-check.sh, #1215).
#   3. EVERY listed Checks-API run blocks: not completed, or completed with a
#      conclusion other than success / neutral / skipped.
#   4. No listed Checks-API run shares a check suite with the caller's own
#      job-native run.
#   5. GitHub still counts the check suite of EVERY listed Checks-API run:
#      read from one paginated `GET /actions/runs?head_sha=<HEAD_SHA>`, the
#      suite maps to a workflow run that is the newest run of its workflow
#      and event on the head, for an event GitHub evaluates for pull
#      requests (#3070; the rule is scripts/lib/check-suite-currency.sh,
#      shared with scripts/required-check-suite-eligibility.sh).
#
# Exit status, with the reason on stdout:
#   0  established: all five conditions hold.
#   1  not established: conditions 1-4 (a failed read or malformed answer of
#      the check-run listing, or any of those conditions unmet).
#   2  usage error.
#   3  superseded suite: conditions 1-4 hold, but a blocking Checks-API run
#      sits in a check suite GitHub no longer counts, so it blocks nothing.
#   4  suite eligibility unverifiable: conditions 1-4 hold, but condition 5
#      cannot be checked: the shared rule is missing, the workflow-run
#      listing cannot be read (a read error, a rate limit, a token without
#      `actions: read`), it is malformed or incomplete, or a Checks-API
#      run's suite maps to no listed workflow run.
# Every non-zero exit means "do not conclude non-failing". Callers that only
# test for 0 keep working; 3 and 4 let a caller say why (#3070).
#
# Why each condition is there. The event-driven job of
# merge-clearance-gate.yml concludes its job-native run non-failing while
# clearance is merely pending, and relies on the Checks-API lineage to keep
# the required context blocking (#2247). GitHub reads both lineages of one
# required context, and a red Checks-API run blocks on its own while every
# job-native run is green (measured on #828 and #835, written up in #841).
# That is the property this script confirms is present on the head at the
# moment the job decides:
#
#   - filter=latest is GitHub's own choice of the current run per check
#     suite; the #835 stale Checks-API failure left that listing at the same
#     moment branch protection released the merge, so it is the selection the
#     merge decision uses. All Checks-API POSTs for one head coalesce into one
#     shared suite, so normally exactly one Checks-API run is listed.
#   - Requiring every listed Checks-API run to block, not just one, holds
#     under either reading of how GitHub combines runs: newest per lineage, or
#     newest per suite.
#   - The shared suite is whichever suite was created first on the head. If
#     that were this workflow run's own suite, its job-native run and the
#     Checks-API runs would compete for "latest" in one suite, and a
#     non-failing job-native completion could mask the Checks-API block. The
#     caller then keeps its job-native run failing. Condition 1 is what makes
#     condition 4 checkable: when the shared suite is the caller's own, the
#     listing shows only one of the two, and either way a condition fails.
#   - filter=latest is per suite, not per workflow (#3070). The shared suite
#     belongs to whichever workflow run came first on the head, and once
#     that workflow runs again on the head with the same event (Auto-clear
#     blocking labels does on every label change), GitHub ignores every run
#     in it, the red Checks-API run included. Without condition 5 the
#     caller's non-failing job-native run would then be the only counted run
#     of the context and would satisfy it on its own (nathanpaynedotcom#1641
#     carried such a superseded shared suite). Anything that prevents
#     checking condition 5 is treated as if it failed.
#
# A pass is a statement about this instant. A later Checks-API write can
# still change the lineage; every writer there publishes green only from its
# own evaluation of a cleared head, and the publisher withholds a verdict
# whenever a newer hold was opened after its pass began. A later run of the
# shared suite's workflow can also supersede that suite after this pass,
# which no re-check here can see; moving the Checks-API lineage off
# GITHUB_TOKEN-created check runs (#3070 part 1) is what removes that.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

if [ $# -ne 4 ]; then
  echo "Usage: $0 <REPO> <HEAD_SHA> <CHECK_NAME> <RUN_ID>" >&2
  exit 2
fi
REPO=$1
HEAD_SHA=$2
CHECK_NAME=$3
RUN_ID=$4

case "$REPO" in
  */*) ;;
  *) echo "Usage: REPO must be owner/repo; got '$REPO'" >&2; exit 2 ;;
esac
if ! [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Usage: HEAD_SHA must be a 40-character hex SHA; got '$HEAD_SHA'" >&2
  exit 2
fi
if [ -z "$CHECK_NAME" ]; then
  echo "Usage: CHECK_NAME must be non-empty" >&2
  exit 2
fi
case "$RUN_ID" in
  ''|*[!0-9]*) echo "Usage: RUN_ID must be a positive integer; got '$RUN_ID'" >&2; exit 2 ;;
esac

for tool in gh jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "not established: required tool '$tool' not found on PATH"
    exit 1
  fi
done

if ! runs=$(gh api --paginate -X GET "repos/$REPO/commits/$HEAD_SHA/check-runs" \
    -f check_name="$CHECK_NAME" -f filter=latest -f per_page=100 \
    --jq '.check_runs[] | {id, status, conclusion,
            ext: (.external_id // ""),
            suite: (.check_suite.id // null),
            app: (.app.slug // ""),
            url: (.details_url // "")}' 2>/dev/null); then
  echo "not established: could not read the '$CHECK_NAME' check runs on $HEAD_SHA"
  exit 1
fi

# The verdict program lives in a quoted heredoc rather than inline in the
# command substitution: bash 3.2 mis-parses parentheses inside a
# single-quoted argument of $( ).
VERDICT_JQ=$(cat <<'JQ'
  def blocks:
    (.status != "completed")
    or ((.conclusion // "") as $c | ["success", "neutral", "skipped"] | index($c) | not);
  ([ .[] | select(.app == "github-actions") ]) as $mine
  | ([ $mine[] | select(.ext != "")
       | select(.url | contains("/actions/runs/" + $run + "/job/")) ]) as $own
  | ([ $mine[] | select(.ext == "") ]) as $api
  | ([ $own[] | .suite ]) as $own_suites
  | if ($own | length) == 0 then
      "not established: this run's own job-native run is not in the latest listing"
    elif ($own_suites | map(select(. == null)) | length) > 0 then
      "not established: this run's own job-native run carries no check suite id"
    elif ($api | length) == 0 then
      "not established: no Checks-API run of this context on the head"
    elif ([ $api[] | select(.suite == null or (.suite as $s | $own_suites | index($s))) ] | length) > 0 then
      "not established: a Checks-API run shares this run's check suite, so a job-native completion could mask it"
    elif ([ $api[] | select(blocks | not) ] | length) > 0 then
      "not established: the current Checks-API run is not blocking (" + ([ $api[] | select(blocks | not) | "\(.id) \(.status)/\(.conclusion // "-")" ] | join(", ")) + ")"
    else
      "established: Checks-API run(s) " + ([ $api[] | "\(.id) \(.status)/\(.conclusion // "-") in suite \(.suite)" ] | join(", ")) + " block; this run's job-native suite is " + ($own_suites | map(tostring) | join(", "))
    end
JQ
)

verdict=$(printf '%s\n' "$runs" | jq -rs --arg run "$RUN_ID" "$VERDICT_JQ" 2>/dev/null) || {
  echo "not established: could not parse the '$CHECK_NAME' check runs on $HEAD_SHA"
  exit 1
}

case "$verdict" in
  "established: "*) ;;
  *) echo "$verdict"; exit 1 ;;
esac

# Condition 5 (#3070): GitHub still counts every listed Checks-API run's
# suite. Read only once conditions 1-4 hold, so a run that would fail anyway
# spends no request on it.
unverifiable() {
  echo "suite eligibility unverifiable: $*; the blocking Checks-API run may sit in a suite GitHub ignores, so it is not relied on (#3070)"
  exit 4
}
CHECK_SUITE_CURRENCY_JQ=""
# shellcheck source=scripts/lib/check-suite-currency.sh
. "$SCRIPT_DIR/lib/check-suite-currency.sh" 2>/dev/null || CHECK_SUITE_CURRENCY_JQ=""
[ -n "$CHECK_SUITE_CURRENCY_JQ" ] \
  || unverifiable "scripts/lib/check-suite-currency.sh is missing or unreadable"

# One object per page: the page's total_count and its runs, projected to the
# fields the rule reads. A failed read covers a missing `actions: read`
# scope (403) and a rate limit alike.
if ! wruns=$(gh api --paginate -X GET "repos/$REPO/actions/runs" \
    -f head_sha="$HEAD_SHA" -f per_page=100 \
    --jq '{total: .total_count,
           runs: [.workflow_runs[] | {id, workflow_id, check_suite_id, event, name}]}' 2>/dev/null); then
  unverifiable "could not read the workflow runs on $HEAD_SHA"
fi

SUITE_JQ=$(cat <<'JQ'
  def num($k): (.[$k] | type) == "number";
  (($pages | length) > 0
   and all($pages[]; type == "object" and (.total | type) == "number"
           and (.runs | type) == "array"
           and all(.runs[]; type == "object" and num("id") and num("workflow_id")
                   and num("check_suite_id") and (.event | type) == "string")))
  as $shaped
  | if ($shaped | not) then
      "unverifiable: the workflow-run listing has an unexpected shape"
    else
      ([ $pages[].runs[] ]) as $runs
      | if ([ $pages[].total ] | unique | length) != 1
           or ($runs | map(.id) | unique | length) != $pages[0].total then
          # The listing is capped (GitHub returns at most 1,000 runs for a
          # head_sha search) or moved between pages: a missing newer run
          # would make a superseded suite look current.
          "unverifiable: the workflow-run listing is incomplete (\($runs | length) listed, total_count \([ $pages[].total ] | unique | map(tostring) | join("/")))"
        else
          suite_currency_index($runs) as $idx
          | ([ $api[] | . + {cur: $idx[.suite | tostring]} ]) as $api
          | ([ $api[] | select(.cur == null) ]) as $unmapped
          | ([ $api[] | select(.cur != null and (.cur.current | not)) ]) as $stale
          | if ($unmapped | length) > 0 then
              "unverifiable: Checks-API run(s) " + ([ $unmapped[] | "\(.id) in suite \(.suite)" ] | join(", "))
              + " map to no workflow run listed on the head"
            elif ($stale | length) > 0 then
              "superseded: " + ([ $stale[]
                | "Checks-API run \(.id) sits in suite \(.suite) of '\(.cur.name // "?")' (run \(.cur.run), \(.cur.event)), "
                  + (if .cur.by then "superseded by run \(.cur.by)" else "an event GitHub does not evaluate for pull requests" end)
                ] | join("; "))
            else
              "current: " + ([ $api[] | "suite \(.suite) is run \(.cur.run) of '\(.cur.name // "?")' (\(.cur.event)), the newest of its workflow and event" ] | unique | join("; "))
            end
        end
    end
JQ
)

api_json=$(printf '%s\n' "$runs" | jq -cs '[ .[] | select(.app == "github-actions" and .ext == "") ]' 2>/dev/null) \
  || unverifiable "could not re-read the Checks-API runs"
suite_verdict=$(printf '%s\n' "$wruns" \
    | jq -rs --argjson api "$api_json" ". as \$pages | $CHECK_SUITE_CURRENCY_JQ $SUITE_JQ" 2>/dev/null) \
  || unverifiable "could not parse the workflow runs on $HEAD_SHA"

case "$suite_verdict" in
  "current: "*)
    echo "$verdict; GitHub counts the blocking suite(s): ${suite_verdict#current: }"
    exit 0 ;;
  "superseded: "*)
    echo "blocking check sits in a superseded suite: ${suite_verdict#superseded: }. GitHub ignores every run in that suite, so the Checks-API run does not keep the head blocked and this run must not conclude non-failing (#3070)"
    exit 3 ;;
  "unverifiable: "*)
    unverifiable "${suite_verdict#unverifiable: }" ;;
  *)
    unverifiable "unrecognised suite verdict" ;;
esac

#!/usr/bin/env bash
# scripts/lib/check-suite-currency.sh: which check suites on a head can
# GitHub still count toward a required status check? (#1261, #3070)
#
# Sourced, never executed. It defines one shell variable,
# CHECK_SUITE_CURRENCY_JQ, holding jq definitions that a caller prepends to
# its own jq program. Both readers of the rule use it, so the rule exists
# once:
#
#   scripts/required-check-suite-eligibility.sh  (#1261, the diagnosis)
#   scripts/gate-api-lineage-blocking.sh         (#3070, the #2247 pending
#                                                 arm, which refuses to
#                                                 conclude non-failing on a
#                                                 suite GitHub ignores)
#
# The rule, as GitHub documents it in "Troubleshooting required status
# checks" and as measured on the fleet on 2026-12-30 (#1261): required status
# checks evaluate only the latest check suite of each workflow, chosen per
# workflow AND triggering event, and only for the events GitHub evaluates for
# pull requests (push, pull_request, pull_request_review,
# pull_request_target, deployment, deployment_status). A check run in an
# older suite of a workflow that has a newer run with the same event on the
# head does not count, green or red. A check run created through the REST
# API with GITHUB_TOKEN joins whichever Actions suite came first on the head,
# so the whole Checks-API lineage of a context can sit in such a suite.
#
# Definitions:
#
#   suite_currency_index($runs)
#     $runs is the head's workflow runs, each an object with numeric id,
#     workflow_id and check_suite_id, a string event and a name (the fields
#     of GET /repos/{owner}/{repo}/actions/runs?head_sha=<sha>). Returns an
#     object keyed by check suite id as a string:
#       { workflow, name, event, run, current, by }
#     where current is true when GitHub counts that suite, and by is the id
#     of the newest run of the same workflow and event (null when the event
#     is one GitHub does not evaluate for pull requests). A suite missing
#     from the index maps to no listed workflow run: the caller decides what
#     that means, and a gate must treat it as unverifiable.
#
# Callers validate the listing's shape before applying the rule: a run
# without these fields would otherwise read as missing evidence.

# shellcheck disable=SC2034  # read by the sourcing script
CHECK_SUITE_CURRENCY_JQ=$(cat <<'JQ'
def suite_currency_evaluated_events:
  ["push", "pull_request", "pull_request_review", "pull_request_target",
   "deployment", "deployment_status"];
def suite_currency_index($runs):
  ($runs | map(select(.event as $e | suite_currency_evaluated_events | index($e)))
         | group_by([.workflow_id, .event]) | map(max_by(.id))) as $current
  | ($current | map({key: (.check_suite_id | tostring), value: true}) | from_entries) as $is_current
  | ($current | map({key: "\(.workflow_id)|\(.event)", value: .id}) | from_entries) as $current_run
  | $runs
  | map({key: (.check_suite_id | tostring),
         value: {workflow: .workflow_id, name: .name, event: .event, run: .id,
                 by: $current_run["\(.workflow_id)|\(.event)"]}})
  | from_entries
  | with_entries(.value.current = ($is_current[.key] == true));
JQ
)

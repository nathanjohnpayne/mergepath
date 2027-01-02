#!/usr/bin/env bash
# Owned generations for the three Mergepath Checks-API contexts (#906).
# Sourced by trusted publishers. Does not load credentials or select accounts.

rcg_binding() { # repo pr head context trusted-revision
  jq -nc --arg repo "$1" --argjson pr "$2" --arg head "$3" \
    --arg context "$4" --arg revision "$5" \
    '{repo:$repo,pr:$pr,head:$head,context:$context,trusted_revision:$revision}'
}

rcg_open() { # repo pr full-head context; prints owned check id
  local repo="$1" pr="$2" head="$3" context="$4" revision binding reply
  [[ "$pr" =~ ^[1-9][0-9]*$ && "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  case "$context" in
    'Merge clearance gate'|'Codex P1 unresolved threads'|'CodeRabbit unresolved blocking findings') ;;
    *) return 1 ;;
  esac
  revision=$(git rev-parse HEAD) || return 1
  [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || return 1
  binding=$(rcg_binding "$repo" "$pr" "$head" "$context" "$revision") || return 1
  # Never retry an ambiguous POST: its response may have been lost after the
  # server opened a generation. An incomplete opening remains non-green.
  reply=$(gh api -X POST "repos/$repo/check-runs" -f name="$context" -f head_sha="$head" -f status=in_progress -f "output[title]=$context (evaluation in progress)" -f "output[summary]=<!-- mergepath-generation:v1 $binding -->") || return 1 # NO_BARE_GH_WRITE_EXEMPT: Actions-only owned Checks API generation under workflow GITHUB_TOKEN (checks:write), never interactive author/reviewer PATs.
  printf '%s\n' "$reply" | jq -er --arg head "$head" --arg context "$context" \
    --arg marker "<!-- mergepath-generation:v1 $binding -->" '
    select(.head_sha == $head and .name == $context and .status == "in_progress"
      and ((.external_id // "") == "") and .output.summary == $marker)
    | .id | select(type == "number" and . > 0 and floor == .)'
}

rcg_close() { # repo pr head context id conclusion title summary [text]
  local repo="$1" pr="$2" head="$3" context="$4" id="$5" conclusion="$6" title="$7" summary="$8"
  local text="${9:-}" revision binding owned live tip heads failed=0
  local -a text_args=()
  [[ "$id" =~ ^[1-9][0-9]*$ && "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  revision=$(git rev-parse HEAD) || return 1
  binding=$(rcg_binding "$repo" "$pr" "$head" "$context" "$revision") || return 1
  # An id is not authority on its own. Bind the immutable head/name and the
  # opening's exact trusted-code tuple before PATCHing that id, never another.
  owned=$(gh api "repos/$repo/check-runs/$id") || return 1
  if ! jq -e --argjson id "$id" --arg head "$head" --arg context "$context" \
      --arg marker "<!-- mergepath-generation:v1 $binding -->" '
      .id == $id and .head_sha == $head and .name == $context
      and ((.external_id // "") == "")
      and ((.output.summary // "") | startswith($marker))' <<<"$owned" >/dev/null; then
    echo "::error::Owned check generation $id has an invalid binding; leaving it non-green." >&2
    return 1
  fi
  # Cover every verdict input's trusted revision as well as the PR tuple.
  # A stale checkout can publish a failure, never a success for newer policy.
  tip=$(gh api "repos/$repo/commits/HEAD" --jq .sha) || failed=1
  live=$(gh api "repos/$repo/pulls/$pr" --jq .head.sha) || failed=1
  heads=$(gh api --paginate -X GET "repos/$repo/pulls" -f state=open -f per_page=100 \
    --jq ".[] | select(.head.sha == \"$head\") | .number") || failed=1
  if [ "$failed" -ne 0 ] || [ "$tip" != "$revision" ] || [ "$live" != "$head" ] || [ "$heads" != "$pr" ]; then
    failed=1
    conclusion=failure
    title="$context — generation input changed or unreadable"
    summary="Cannot certify PR #$pr at $head: current head, unique PR ownership or trusted default revision changed or could not be read. Re-evaluate from the current trusted revision."
  fi
  # A failed final fence must still close this owned generation red. Its
  # evaluator may have observed the new head; do not attach or validate that
  # other tuple's report while publishing the already-determined failure.
  if [ "$failed" -eq 0 ] && [ -n "${CR_EVIDENCE_REPORT:-}" ] && [ -s "$CR_EVIDENCE_REPORT" ]; then
    local evidence
    evidence=$(jq -ce --arg repo "$repo" --argjson pr "$pr" --arg head "$head" \
      'select(.repo == $repo and .pr == $pr and .head == $head)' "$CR_EVIDENCE_REPORT") || return 1
    if [ "$(jq -r .state <<<"$evidence")" = recovery ] && [ "$conclusion" = success ]; then
      title="$context — RECOVERY (not a clean provider review)"
    fi
    # A readable evaluator result ends an episode only after the final
    # publication binding fence succeeds. Infrastructure failures cannot.
    summary="<!-- mergepath-coderabbit-evidence:v1 $evidence -->
$summary"
  fi
  # Updating an older owned id cannot change its opening order. In particular,
  # a newer pending/failing generation wins even if it opens after these reads.
  summary="<!-- mergepath-generation:v1 $binding -->
${summary:0:59000}"
  # #2920: output.text carries only the caller's review-input fingerprint
  # marker (scripts/workflow/gate-input-fingerprint.sh), and only on a green
  # that survived the fence above. A red never records one.
  if [ -n "$text" ] && [ "$failed" -eq 0 ] && [ "$conclusion" = success ]; then
    text_args=(-f "output[text]=$text")
  fi
  gh api -X PATCH "repos/$repo/check-runs/$id" -f status=completed -f conclusion="$conclusion" -f "output[title]=$title" -f "output[summary]=$summary" ${text_args[@]+"${text_args[@]}"} >/dev/null || return 1 # NO_BARE_GH_WRITE_EXEMPT: Actions-only owned Checks API generation under workflow GITHUB_TOKEN (checks:write), never interactive author/reviewer PATs.
  [ "$failed" -eq 0 ]
}

# The outage fallback for the check-publisher App (#3073). A check run posted
# with GITHUB_TOKEN can join a superseded suite and not count (#1261); a commit
# status belongs to no suite. GitHub wants a check and a status that share a
# required name both green, so a `failure` status blocks beside an older green.
#
# Only the scheduled sweep calls this, so two writers never race for the newest
# status. It uses the workflow's GITHUB_TOKEN, never the App, so it keeps
# working while the App is down.
#
# app-state is the word merge-clearance-gate.sh left in
# MERGEPATH_GATE_APP_VERDICT_FILE. gate-green is `true` only when that run
# passed AND rcg_close published the pass for this head.
#   stale     `failure`: the App's green on this head has expired.
#   unknown   `error`: the App's verdict could not be read. Never a pass.
#   others    nothing, unless a status of ours already stands on this head.
# A status cannot be deleted, so one that stands must follow the gate from then
# on: `success` when the App is fresh (or no longer configured) and the gate is
# green, `failure` otherwise. A `success` beside a red gate could satisfy the
# context on a head where no check run counts.
#
# Returns 1 when the head may now carry the wrong status; the next sweep retries.
rcg_sync_outage_status() { # repo full-head context app-state gate-green
  local repo="$1" head="$2" context="$3" app="$4" green="$5" want="" text="" raw="" standing="" reply url
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  case "$app" in
    ''|off|none|open|red|fresh) ;;
    stale)
      want=failure
      text='App check publisher outage, not a review finding: its "Codex P1 unresolved threads" verdict on this head has expired.' ;;
    *)
      want=error
      text='App check publisher verdict could not be read, not a review finding. The next scheduled sweep retries.' ;;
  esac
  # Status contexts are case-insensitive, and the newest per context wins,
  # whoever wrote it. Prints "<newest state> <newest is ours> <any is ours>".
  if raw=$(gh api --paginate --slurp "repos/$repo/commits/$head/statuses?per_page=100"); then
    standing=$(jq -er --arg context "$context" '
      if type == "array" and length > 0 and all(.[]; type == "array")
        and all(.[][]; (.id | type) == "number" and (.context | type) == "string" and (.state | type) == "string")
        then . else error("shape") end
      | [ .[][] | select((.context | ascii_downcase) == ($context | ascii_downcase))
          | {id, state, ours: (.creator.login == "github-actions[bot]")} ]
      | "\((max_by(.id) // {}).state // "-") \((max_by(.id) // {}).ours // false) \(any(.[]; .ours))"' <<<"$raw") || standing=""
  fi
  if [ -z "$standing" ] && [ -z "$want" ]; then
    # Without the App there is normally nothing to release, so a repository
    # that never configured it must not fail its sweep here.
    case "$app" in
      ''|off) echo "::warning::Could not read the commit statuses on $head; any leftover App outage status is not refreshed this time."; return 0 ;;
      *) echo "::error::Could not read the commit statuses on $head; an App outage status may be out of date."; return 1 ;;
    esac
  fi
  if [ -z "$want" ]; then
    [ "${standing##* }" = true ] || return 0
    case "$app/$green" in
      fresh/true|off/true)
        want=success
        text='Released: the App check publisher outage is over and the gate is green on this head.' ;;
      */true)
        want=failure
        text='Waiting for a current App check publisher verdict on this head after an outage.' ;;
      *)
        want=failure
        text='The gate is red on this head; see its check run. This status follows the gate since an App check publisher outage.' ;;
    esac
  fi
  [ "${standing% *}" != "$want true" ] || return 0
  url="${GITHUB_SERVER_URL:-https://github.com}/$repo/actions/runs/${GITHUB_RUN_ID:-}"
  reply=$(gh api -X POST "repos/$repo/statuses/$head" -f state="$want" -f context="$context" -f description="$text" -f target_url="$url") || return 1 # NO_BARE_GH_WRITE_EXEMPT: Actions-only outage status under workflow GITHUB_TOKEN (statuses:write), never interactive author/reviewer PATs.
  jq -e --arg state "$want" --arg context "$context" \
    '.state == $state and .context == $context and .creator.login == "github-actions[bot]"' <<<"$reply" >/dev/null || return 1
  echo "Commit status '$context' on $head is now $want: $text"
}

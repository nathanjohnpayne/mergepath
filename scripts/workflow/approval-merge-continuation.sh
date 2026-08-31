#!/usr/bin/env bash
# Re-enter merge readiness from a trusted workflow completion event.

set -euo pipefail

usage() {
  echo "usage: approval-merge-continuation.sh [--retract-unsafe-only|--armed-intent] <PR#> [owner/repo]" >&2
  exit 2
}

MODE="continue"
case "${1:-}" in
  --retract-unsafe-only|--disarm-shared-author-only)
    # APPROVAL_PROTECTIVE_RETRACTION_V2. The old spelling remains accepted for
    # one propagation window; both names select the same disable-only mode.
    MODE="retract-only"
    shift
    ;;
  --armed-intent)
    MODE="armed-intent"
    shift
    ;;
esac
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
PR_NUMBER="$1"
REPO="${2:-${GITHUB_REPOSITORY:-}}"
case "$PR_NUMBER" in *[!0-9]*|'') usage ;; esac
[ -n "$REPO" ] || usage

ROOT="${MERGEPATH_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# shellcheck source=../lib/review-policy-scalar.sh
source "$ROOT/scripts/lib/review-policy-scalar.sh"
# shellcheck source=../lib/gh-api-array.sh
source "$ROOT/scripts/lib/gh-api-array.sh"
# shellcheck source=../lib/merge-queue-protection.sh
source "$ROOT/scripts/lib/merge-queue-protection.sh"

RETRACT_ON_EXIT=0
ARMED_INTENT_HELPER="$ROOT/scripts/workflow/armed-base-freshness.sh"
RETRACTION_MUTATION_ATTEMPTED=0
intent_generation=""
AUTHOR_GH_TOKEN="${GH_TOKEN:-}"

retract_latest_arm_for_exit() {
  local reason="$1"
  retract_latest_arm "$reason"
}

cleanup_on_exit() {
  local exit_rc cleanup_rc retract_rc
  exit_rc="$1"
  cleanup_rc=0
  trap - EXIT
  if [ "$RETRACT_ON_EXIT" = "1" ]; then
    set +e
    retract_latest_arm_for_exit "continuation exit"
    retract_rc=$?
    set -e
    if [ "$retract_rc" -ne 0 ]; then
      echo "approval continuation: ERROR — could not retract the latest arm before exit" >&2
      if [ "$retract_rc" -eq 6 ] || \
        [ "$RETRACTION_MUTATION_ATTEMPTED" = "1" ]; then
        cleanup_rc=6
      else
        cleanup_rc=3
      fi
    fi
  fi
  if [ "$cleanup_rc" -ne 0 ]; then
    exit "$cleanup_rc"
  fi
  exit "$exit_rc"
}
trap 'cleanup_on_exit "$?"' EXIT

not_ready() {
  echo "approval continuation: not ready — $*"
  exit 4
}

infra_error() {
  echo "approval continuation: ERROR — $*" >&2
  exit 3
}

outcome_unknown() {
  echo "approval continuation: ERROR — $*" >&2
  exit 6
}

if [ "$MODE" = "continue" ]; then
  [ "${MERGEPATH_PROTECTIVE_RETRACTION_DONE:-}" = "1" ] || \
    infra_error "normal continuation requires a successful workflow-token protective retraction first"
  [ -n "${MERGEPATH_PROTECTIVE_TOKEN:-}" ] || \
    infra_error "normal continuation requires a separate workflow token for exit cleanup"
  # Install cleanup before the first live read. The token is available solely
  # for disable-only cleanup and is never merge authorization.
  RETRACT_ON_EXIT=1
elif [ "$MODE" = "armed-intent" ]; then
  [ "${MERGEPATH_PROTECTIVE_RETRACTION_DONE:-}" = "1" ] || \
    infra_error "armed-intent continuation requires a successful workflow-token protective pass first"
  [ -n "${MERGEPATH_PROTECTIVE_TOKEN:-}" ] || \
    infra_error "armed-intent continuation requires a separate workflow token for exit cleanup"
  # Keep the independent workflow-token cleanup installed until the captured
  # arm is absent on a claimed or terminal generation.
  RETRACT_ON_EXIT=1
fi

read_pr() {
  local core raw_labels labels
  core=$(gh pr view "$PR_NUMBER" --repo "$REPO" \
    --json state,isDraft,isCrossRepository,headRefOid,baseRefName,baseRefOid,url,body,labels,author,autoMergeRequest,mergeable,mergeStateStatus,mergedBy) \
    || return 1
  # `gh pr view --json labels` is not a complete-label authority. The armed
  # merge path and the narrow authorized-arm defer decision must see every
  # page so a page-two human/policy stop cannot be missed.
  if [ "$MODE" = "armed-intent" ] || {
    [ "$MODE" = "retract-only" ] &&
      [ "${MERGEPATH_DEFER_AUTHORIZED_ARM:-0}" = "1" ]
  }; then
    raw_labels=$(gh api --paginate \
      "repos/$REPO/issues/$PR_NUMBER/labels?per_page=100") || return 1
    labels=$(printf '%s' "$raw_labels" | jq -cse '
      (add // []) as $labels |
      select($labels | type == "array") |
      select(all($labels[]?; .name | type == "string" and length > 0)) |
      [$labels[] | {name:.name}]
    ') || return 1
    printf '%s' "$core" | jq -ce --argjson labels "$labels" '.labels = $labels'
    return
  fi
  printf '%s\n' "$core"
}

valid_pr_shape() {
  jq -e '
    type == "object" and
    (.state | type == "string" and length > 0) and
    (.isDraft | type == "boolean") and
    (.isCrossRepository | type == "boolean") and
    (.author.login | type == "string" and length > 0) and
    (.url | type == "string" and length > 0) and
    (.headRefOid | type == "string" and length > 0) and
    (.baseRefName | type == "string" and length > 0) and
    (.baseRefOid | type == "string" and length > 0) and
    ((.body == null) or (.body | type == "string")) and
    (.labels | type == "array") and
    all(.labels[]; (.name | type == "string" and length > 0)) and
    has("autoMergeRequest") and
    ((.autoMergeRequest == null) or (.autoMergeRequest | type == "object")) and
    ((has("mergeable") | not) or
      (.mergeable == "MERGEABLE" or .mergeable == "CONFLICTING" or .mergeable == "UNKNOWN")) and
    ((has("mergeStateStatus") | not) or
      (.mergeStateStatus == "BEHIND" or .mergeStateStatus == "BLOCKED" or
       .mergeStateStatus == "CLEAN" or .mergeStateStatus == "DIRTY" or
       .mergeStateStatus == "DRAFT" or .mergeStateStatus == "HAS_HOOKS" or
       .mergeStateStatus == "UNKNOWN" or .mergeStateStatus == "UNSTABLE")) and
    ((has("mergedBy") | not) or (.mergedBy == null) or
      (.mergedBy.login | type == "string" and length > 0))
  ' >/dev/null 2>&1 <<<"$1"
}

valid_armed_pr_shape() {
  valid_pr_shape "$1" || return 1
  jq -e '
    has("mergeable") and
    (.mergeable == "MERGEABLE" or .mergeable == "CONFLICTING" or .mergeable == "UNKNOWN") and
    has("mergeStateStatus") and
    (.mergeStateStatus == "BEHIND" or .mergeStateStatus == "BLOCKED" or
     .mergeStateStatus == "CLEAN" or .mergeStateStatus == "DIRTY" or
     .mergeStateStatus == "DRAFT" or .mergeStateStatus == "HAS_HOOKS" or
     .mergeStateStatus == "UNKNOWN" or .mergeStateStatus == "UNSTABLE") and
    ((.autoMergeRequest == null) or
      ((.autoMergeRequest.enabledAt | type == "string" and length > 0) and
       (.autoMergeRequest.enabledBy.login | type == "string" and length > 0) and
       (.autoMergeRequest.mergeMethod == "MERGE" or
        .autoMergeRequest.mergeMethod == "SQUASH" or
        .autoMergeRequest.mergeMethod == "REBASE") and
       ((.autoMergeRequest.commitHeadline == null) or
        (.autoMergeRequest.commitHeadline | type == "string")) and
       ((.autoMergeRequest.commitBody == null) or
        (.autoMergeRequest.commitBody | type == "string"))))
  ' >/dev/null 2>&1 <<<"$1"
}

valid_intent_status() {
  jq -e '
    type == "object" and
    (.active | type == "boolean") and
    (if .active then
       (.generation | type == "string" and length > 0) and
       (.targetHead | type == "string" and length > 0) and
       (.mergeMethod == "MERGE" or .mergeMethod == "SQUASH" or .mergeMethod == "REBASE") and
       (.commitHeadline | type == "string") and
       (.commitBody | type == "string") and
       (.mergeClaimed | type == "boolean") and
       (.queueClaimed | type == "boolean") and
       (.queueReleased | type == "boolean") and
       (.terminal | type == "boolean") and
       (.intent | type == "object") and
       (.intent.source_auto_merge_event_id | type == "string" and length > 0) and
       (.intent.source_auto_merge_event_created_at | type == "string" and length > 0) and
       has("queueClaim") and
       has("queueRelease") and
       ((.queueClaim == null) or (.queueClaim | type == "object")) and
       ((.queueRelease == null) or (.queueRelease | type == "object"))
     else true end)
  ' >/dev/null 2>&1 <<<"$1"
}

readiness_snapshot_signature() {
  jq -c '{
    state,
    draft: .isDraft,
    head: .headRefOid,
    baseRef: .baseRefName,
    baseSha: .baseRefOid,
    author: .author.login,
    crossRepository: .isCrossRepository,
    body: (.body // ""),
    labels: ([.labels[]?.name] | sort)
  }' <<<"$1"
}

policy_snapshot_signature() {
  jq -c '{
    head: .headRefOid,
    baseRef: .baseRefName,
    baseSha: .baseRefOid,
    author: .author.login,
    crossRepository: .isCrossRepository
  }' <<<"$1"
}

arm_snapshot_signature() {
  jq -cS '{
    state,
    draft: .isDraft,
    head: .headRefOid,
    baseRef: .baseRefName,
    baseSha: .baseRefOid,
    author: .author.login,
    crossRepository: .isCrossRepository,
    url,
    autoMergeRequest: (if .autoMergeRequest == null then null else {
      enabledAt: .autoMergeRequest.enabledAt,
      enabledBy: .autoMergeRequest.enabledBy.login,
      mergeMethod: .autoMergeRequest.mergeMethod,
      commitHeadline: .autoMergeRequest.commitHeadline,
      commitBody: .autoMergeRequest.commitBody
    } end)
  }' <<<"$1"
}

read_live_arm_snapshot() {
  gh api graphql \
    -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){state isDraft isCrossRepository url headRefOid baseRefName baseRefOid author{login} autoMergeRequest{enabledAt enabledBy{login} mergeMethod commitHeadline commitBody}}}}' \
    -f owner="${REPO%%/*}" -f name="${REPO#*/}" -F number="$PR_NUMBER" |
    jq -ce '.data.repository.pullRequest |
      select(type == "object") |
      {
        state,
        isDraft,
        isCrossRepository,
        url,
        headRefOid,
        baseRefName,
        baseRefOid,
        author,
        autoMergeRequest
      }
    '
}

valid_arm_snapshot_shape() {
  jq -e '
    type == "object" and
    (.state | type == "string" and length > 0) and
    (.isDraft | type == "boolean") and
    (.isCrossRepository | type == "boolean") and
    (.url | type == "string" and length > 0) and
    (.headRefOid | type == "string" and length > 0) and
    (.baseRefName | type == "string" and length > 0) and
    (.baseRefOid | type == "string" and length > 0) and
    (.author.login | type == "string" and length > 0) and
    has("autoMergeRequest") and
    ((.autoMergeRequest == null) or
      ((.autoMergeRequest.enabledAt | type == "string" and length > 0) and
       (.autoMergeRequest.enabledBy.login | type == "string" and length > 0) and
       (.autoMergeRequest.mergeMethod == "MERGE" or
        .autoMergeRequest.mergeMethod == "SQUASH" or
        .autoMergeRequest.mergeMethod == "REBASE") and
       ((.autoMergeRequest.commitHeadline == null) or
        (.autoMergeRequest.commitHeadline | type == "string")) and
       ((.autoMergeRequest.commitBody == null) or
        (.autoMergeRequest.commitBody | type == "string"))))
  ' >/dev/null 2>&1 <<<"$1"
}

read_live_base_sha() {
  local target_base_ref="$1" encoded_base_ref
  encoded_base_ref=$(jq -rn --arg value "$target_base_ref" '$value | @uri') || return 1
  [ -n "$encoded_base_ref" ] || return 1
  gh api "repos/$REPO/branches/$encoded_base_ref" --jq '.commit.sha'
}

read_live_merge_queue() {
  local branch="$1" after="" out page first="" first_signature="" signature
  local nodes='[]' has_next end_cursor total_count
  local query='query($owner:String!,$name:String!,$branch:String!,$after:String){repository(owner:$owner,name:$name){owner{__typename} mergeQueue(branch:$branch){id configuration{maximumEntriesToBuild maximumEntriesToMerge minimumEntriesToMerge mergeMethod mergingStrategy} entries(first:100,after:$after){totalCount pageInfo{hasNextPage endCursor} nodes{id jump state headCommit{oid} baseCommit{oid} enqueuer{login} pullRequest{id number state isDraft headRefOid baseRefName stack{id} author{login} autoMergeRequest{enabledAt enabledBy{login}}}}}}}}'
  local -a args
  while :; do
    args=(-f query="$query" -f owner="${REPO%%/*}" -f name="${REPO#*/}" -f branch="$branch")
    [ -z "$after" ] || args+=(-f after="$after")
    out=$(gh api graphql "${args[@]}") || return 1
    page=$(printf '%s' "$out" | jq -ce '
      select((.errors // []) | length == 0) |
      .data.repository as $repository |
      select($repository | type == "object" and has("mergeQueue")) |
      {ownerType:($repository.owner.__typename // ""),mergeQueue:$repository.mergeQueue}
    ') || return 1
    if [ "$(printf '%s' "$page" | jq -c .mergeQueue)" = "null" ]; then
      [ -z "$after" ] || return 1
      printf '%s\n' "$page"
      return 0
    fi
    printf '%s' "$page" | jq -e '
      (.ownerType | type == "string" and length > 0) and
      (.mergeQueue | type == "object") and
      (.mergeQueue.entries | type == "object") and
      (.mergeQueue.entries.totalCount | type == "number" and . >= 0 and floor == .) and
      (.mergeQueue.entries.nodes | type == "array") and
      (.mergeQueue.entries.pageInfo.hasNextPage | type == "boolean") and
      ((.mergeQueue.entries.pageInfo.endCursor == null) or
       (.mergeQueue.entries.pageInfo.endCursor | type == "string" and length > 0))
    ' >/dev/null 2>&1 || return 1
    signature=$(printf '%s' "$page" | jq -cS '
      {ownerType,mergeQueue:(.mergeQueue | del(.entries.nodes,.entries.pageInfo))}
    ') || return 1
    if [ -z "$first" ]; then
      first="$page"
      first_signature="$signature"
      total_count=$(printf '%s' "$page" | jq -r .mergeQueue.entries.totalCount)
    else
      [ "$signature" = "$first_signature" ] || return 1
    fi
    nodes=$(jq -cn --argjson prior "$nodes" \
      --argjson current "$(printf '%s' "$page" | jq -c .mergeQueue.entries.nodes)" \
      '$prior + $current') || return 1
    has_next=$(printf '%s' "$page" | jq -r .mergeQueue.entries.pageInfo.hasNextPage)
    [ "$has_next" = "true" ] || break
    end_cursor=$(printf '%s' "$page" | jq -r '.mergeQueue.entries.pageInfo.endCursor // ""')
    [ -n "$end_cursor" ] && [ "$end_cursor" != "$after" ] || return 1
    after="$end_cursor"
  done
  [ "$(printf '%s' "$nodes" | jq 'length')" -eq "$total_count" ] || return 1
  [ "$(printf '%s' "$nodes" | jq '[.[].id] | unique | length')" -eq "$total_count" ] || return 1
  printf '%s' "$first" | jq -ce --argjson nodes "$nodes" \
    '.mergeQueue.entries.nodes = $nodes | .mergeQueue.entries.pageInfo = {hasNextPage:false,endCursor:null}'
}

read_queue_pr_node() {
  gh api graphql \
    -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){id number state isDraft headRefOid baseRefName stack{id} mergeQueueEntry{id jump state headCommit{oid} baseCommit{oid} mergeQueue{id} enqueuer{login} pullRequest{id number}}}}}' \
    -f owner="${REPO%%/*}" -f name="${REPO#*/}" -F number="$PR_NUMBER" |
    jq -ce '.data.repository.pullRequest | select(type == "object")'
}

eligible_merge_queue_configuration() {
  jq -e --arg method "$1" '
    .ownerType == "Organization" and
    (.mergeQueue | type == "object") and
    (.mergeQueue.id | type == "string" and length > 0) and
    (.mergeQueue.configuration | type == "object") and
    .mergeQueue.configuration.maximumEntriesToBuild == 1 and
    .mergeQueue.configuration.maximumEntriesToMerge == 1 and
    .mergeQueue.configuration.minimumEntriesToMerge == 1 and
    .mergeQueue.configuration.mergingStrategy == "ALLGREEN" and
    .mergeQueue.configuration.mergeMethod == $method
  ' >/dev/null 2>&1 <<<"$2"
}

eligible_empty_merge_queue() {
  eligible_merge_queue_configuration "$1" "$2" || return 1
  jq -e '
    .mergeQueue.entries.totalCount == 0 and
    (.mergeQueue.entries.nodes | type == "array" and length == 0)
  ' >/dev/null 2>&1 <<<"$2"
}

eligible_released_merge_queue() {
  [ "$#" -eq 9 ] || return 1
  local method="$1" snapshot="$2" queue_id="$3" entry_id="$4"
  local pr_id="$5" head="$6" base_ref="$7" base_sha="$8" author="$9"
  eligible_merge_queue_configuration "$method" "$snapshot" || return 1
  jq -e --arg queue "$queue_id" --arg entry_id "$entry_id" \
    --arg pr_id "$pr_id" --arg head "$head" --arg base_ref "$base_ref" \
    --arg base_sha "$base_sha" --arg author "$author" --argjson pr "$PR_NUMBER" '
      .mergeQueue.id == $queue and
      .mergeQueue.entries.totalCount == 1 and
      (.mergeQueue.entries.nodes | type == "array" and length == 1) and
      (.mergeQueue.entries.nodes[0] as $entry |
        $entry.id == $entry_id and $entry.jump == false and
        (["QUEUED","AWAITING_CHECKS","MERGEABLE","LOCKED"] | index($entry.state)) != null and
        $entry.headCommit.oid == $head and $entry.baseCommit.oid == $base_sha and
        $entry.enqueuer.login == $author and
        $entry.pullRequest.id == $pr_id and $entry.pullRequest.number == $pr and
        $entry.pullRequest.state == "OPEN" and $entry.pullRequest.isDraft == false and
        $entry.pullRequest.headRefOid == $head and $entry.pullRequest.baseRefName == $base_ref and
        $entry.pullRequest.stack == null and $entry.pullRequest.author.login == $author and
        $entry.pullRequest.autoMergeRequest == null)
    ' >/dev/null 2>&1 <<<"$snapshot"
}

base_contains_capture() {
  local captured="$1" live="$2" state
  [ "$captured" = "$live" ] && return 0
  state=$(gh api "repos/$REPO/compare/$captured...$live" --jq .status 2>/dev/null) || return 1
  [ "$state" = "ahead" ]
}

read_intent_status() {
  bash "$ARMED_INTENT_HELPER" --status "$PR_NUMBER" "$REPO"
}

mark_intent_terminal() {
  local generation="$1" reason="$2"
  bash "$ARMED_INTENT_HELPER" --terminal \
    "$PR_NUMBER" "$generation" "$reason" "$REPO"
}

terminal_after_claim() {
  local disposition="$1" reason="$2" message="$3"
  if ! mark_intent_terminal "$intent_generation" "$reason"; then
    infra_error "could not mark armed base-freshness intent terminal after $message"
  fi
  if [ "$disposition" = "not-ready" ]; then
    not_ready "$message"
  fi
  infra_error "$message"
}

terminal_blocking_not_ready() {
  local reason="$1" message="$2" rc
  if [ "$MODE" != "armed-intent" ] || [ -z "$intent_generation" ]; then
    not_ready "$message"
  fi
  set +e
  mark_intent_terminal "$intent_generation" "$reason"
  rc=$?
  set -e
  case "$rc" in
    0) not_ready "$message; the captured generation is terminal" ;;
    4)
      RETRACT_ON_EXIT=0
      not_ready "$message; a different current generation was left untouched"
      ;;
    *) outcome_unknown "could not persist terminal blocking state for the captured generation" ;;
  esac
}

terminalize_active_intent_for_rearm() {
  local expected_generation="$1" reason="$2" status rc generation
  set +e
  status=$(read_intent_status)
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || return 1
  valid_intent_status "$status" || return 1
  generation=$(jq -r .generation <<<"$status")
  [ "$generation" = "$expected_generation" ] || return 4
  if jq -e '.terminal == true or .active == false' \
    >/dev/null 2>&1 <<<"$status"; then
    return 0
  fi
  jq -e '.active == true and .terminal == false' \
    >/dev/null 2>&1 <<<"$status" || return 1
  mark_intent_terminal "$generation" "$reason"
}

stop_armed_generation_for_rearm() {
  local snapshot="$1" stage="$2" terminal_rc retract_rc
  if jq -e '.autoMergeRequest == null' >/dev/null 2>&1 <<<"$snapshot"; then
    return 0
  fi
  # Consume the old authority before attempting to disable the newly observed
  # arm. If disable succeeds but its response/readback is lost, the old
  # generation must remain terminal and no fallback may repeat the mutation.
  RETRACT_ON_EXIT=0
  set +e
  terminalize_active_intent_for_rearm "$intent_generation" \
    "a newer native auto-merge arm appeared during $stage; the old authority was consumed before protective cleanup, and a fresh explicit arm is required"
  terminal_rc=$?
  set -e
  case "$terminal_rc" in
    0) ;;
    4)
      not_ready "a different armed generation superseded this process during $stage; it was left untouched"
      ;;
    *)
      outcome_unknown "the prior generation's terminal-marker outcome is unknown during $stage; the newer native arm was left intact and no protective retry is permitted"
      ;;
  esac
  set +e
  GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
    retract_snapshot_arm "$snapshot" "$stage-rearm"
  retract_rc=$?
  set -e
  if [ "$retract_rc" -ne 0 ]; then
    if [ "$RETRACTION_MUTATION_ATTEMPTED" = "1" ]; then
      outcome_unknown "newer native-arm cleanup during $stage has an unknown outcome; no retry was attempted and the prior generation is terminal"
    fi
    infra_error "could not retract a newer native arm during $stage; the prior generation is terminal and a fresh owner pass is required"
  fi
  not_ready "newer native auto-merge arm superseded the captured generation; re-arm after this stop is visible"
}

retract_snapshot_arm() {
  local snapshot="$1" reason="$2" target_url target_head target_base_ref
  local target_base_sha target_author readback readback_head readback_base_ref
  local readback_base_sha readback_author pre_mutation
  RETRACTION_MUTATION_ATTEMPTED=0
  valid_pr_shape "$snapshot" || {
    echo "approval continuation: $reason snapshot is malformed" >&2
    return 1
  }
  if jq -e '.autoMergeRequest == null' >/dev/null 2>&1 <<<"$snapshot"; then
    return 0
  fi
  target_url=$(jq -r '.url' <<<"$snapshot")
  target_head=$(jq -r '.headRefOid' <<<"$snapshot")
  target_base_ref=$(jq -r '.baseRefName' <<<"$snapshot")
  target_base_sha=$(jq -r '.baseRefOid' <<<"$snapshot")
  target_author=$(jq -r '.author.login' <<<"$snapshot")
  # The dedicated Dependabot workflow owns its durable arm. Keep this exact
  # native-login boundary at the mutation site as well as at normal entry:
  # EXIT cleanup can reach here after the first PR read failed, before the
  # top-level author classification ever ran.
  if [ "$target_author" = "dependabot[bot]" ]; then
    echo "approval continuation: $reason snapshot belongs to Dependabot's dedicated auto-merge lane; leaving its durable request unchanged"
    return 0
  fi
  # Disable-auto has no compare-and-swap input. A final full arm-tuple read
  # prevents a newer timestamp/method/message request from being silently
  # consumed by a call authorized against the older snapshot.
  pre_mutation=$(read_live_arm_snapshot) || {
    echo "approval continuation: could not bracket the $reason auto-merge request" >&2
    return 1
  }
  valid_arm_snapshot_shape "$pre_mutation" || return 1
  if [ "$(arm_snapshot_signature "$pre_mutation")" != \
    "$(arm_snapshot_signature "$snapshot")" ]; then
    echo "approval continuation: $reason auto-merge tuple changed before disable" >&2
    return 1
  fi
  # Disable-auto has neither compare-and-swap nor an idempotency key. Once the
  # request starts, a transport/readback failure is outcome-unknown and must
  # not be followed by another disable against a possibly newer arm.
  RETRACTION_MUTATION_ATTEMPTED=1
  if ! gh pr merge "$target_url" --repo "$REPO" --disable-auto; then # NO_BARE_GH_WRITE_EXEMPT: disable-only cleanup is intentionally monotone across head drift; tuple readback below fails closed
    echo "approval continuation: could not disable $reason auto-merge request" >&2
    return 1
  fi
  readback=$(read_pr) || {
    echo "approval continuation: could not verify $reason auto-merge retraction" >&2
    return 1
  }
  valid_pr_shape "$readback" || {
    echo "approval continuation: $reason retraction readback is malformed" >&2
    return 1
  }
  readback_head=$(jq -r '.headRefOid' <<<"$readback")
  readback_base_ref=$(jq -r '.baseRefName' <<<"$readback")
  readback_base_sha=$(jq -r '.baseRefOid' <<<"$readback")
  readback_author=$(jq -r '.author.login' <<<"$readback")
  [ "$readback_head" = "$target_head" ] || return 1
  [ "$readback_base_ref" = "$target_base_ref" ] || return 1
  [ "$readback_base_sha" = "$target_base_sha" ] || return 1
  [ "$readback_author" = "$target_author" ] || return 1
  jq -e '.autoMergeRequest == null' >/dev/null 2>&1 <<<"$readback" || return 1
  echo "approval continuation: $reason auto-merge retraction verified"
}

retract_latest_arm() {
  local reason="$1" latest terminal_rc
  if [ -n "${MERGEPATH_PROTECTIVE_TOKEN:-}" ]; then
    latest=$(GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" read_pr) || {
      echo "approval continuation: could not read latest PR state for $reason" >&2
      return 1
    }
  else
    latest=$(read_pr) || {
      echo "approval continuation: could not read latest PR state for $reason" >&2
      return 1
    }
  fi
  if [ "$MODE" = "armed-intent" ] && [ -n "$intent_generation" ] && \
    jq -e '.autoMergeRequest != null' >/dev/null 2>&1 <<<"$latest"; then
    set +e
    GH_TOKEN="$AUTHOR_GH_TOKEN" terminalize_active_intent_for_rearm \
      "$intent_generation" \
      "a newer native auto-merge arm appeared during $reason; the old authority was consumed before protective cleanup, and a fresh explicit arm is required"
    terminal_rc=$?
    set -e
    case "$terminal_rc" in
      0) ;;
      4)
        echo "approval continuation: a different armed generation superseded this process during $reason; leaving its native arm untouched"
        return 0
        ;;
      *) return 6 ;;
    esac
  fi
  if [ -n "${MERGEPATH_PROTECTIVE_TOKEN:-}" ]; then
    if GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
      retract_snapshot_arm "$latest" "$reason"; then
      return 0
    fi
  elif retract_snapshot_arm "$latest" "$reason"; then
    return 0
  fi
  [ "$RETRACTION_MUTATION_ATTEMPTED" = "1" ] && return 6
  return 1
}

initial=$(read_pr) || infra_error "could not read PR #$PR_NUMBER"
valid_pr_shape "$initial" || infra_error "PR response lacks valid safety or auto-merge metadata"
state=$(jq -r '.state // ""' <<<"$initial")
draft=$(jq -r 'if has("isDraft") then .isDraft else true end' <<<"$initial")
head=$(jq -r '.headRefOid // ""' <<<"$initial")
base_ref=$(jq -r '.baseRefName // ""' <<<"$initial")
base_sha=$(jq -r '.baseRefOid // ""' <<<"$initial")
url=$(jq -r '.url // ""' <<<"$initial")
native_author=$(jq -r '.author.login' <<<"$initial")
[ -n "$head" ] && [ -n "$url" ] || infra_error "PR response lacks head or URL"
arm_enabled=$(jq -r 'if .autoMergeRequest == null then "false" else "true" end' <<<"$initial")

# Dependabot owns a separate, purpose-built durable auto-merge lane. The
# workflow-run and scheduled approval sweeps enumerate every approved PR, so
# this helper is the authoritative author-class boundary: neither protective
# mode nor a mistakenly-entered normal continuation may disable Dependabot's
# request. The login comes from the live PR object and cannot be supplied by
# PR-authored content.
if [ "$native_author" = "dependabot[bot]" ]; then
  RETRACT_ON_EXIT=0
  echo "approval continuation: Dependabot PR is owned by the dedicated auto-merge lane; leaving its durable request unchanged"
  exit 0
fi

# Resolve the policy that governs this exact PR base before classifying its
# shared author. The default-branch copy is not an identity authority for a
# non-default base (#788). Retraction-only mode is the bounded workflow-token
# safety pass: if policy is unreadable and an arm exists, it retracts that
# unclassified arm rather than guessing that it belongs to an external author.
default_branch_err=$(mktemp "${TMPDIR:-/tmp}/approval-continuation-default-branch.XXXXXX")
set +e
default_branch=$(gh api "repos/$REPO" --jq .default_branch 2>"$default_branch_err")
default_branch_rc=$?
set -e
default_branch_msg=$(cat "$default_branch_err" 2>/dev/null || true)
rm -f "$default_branch_err"
if [ "$default_branch_rc" -ne 0 ] || [ -z "$default_branch" ]; then
  echo "approval continuation: could not resolve repository default branch; governing policy is unclassified (${default_branch_msg:-empty response})" >&2
fi

set +e
if [ "$default_branch_rc" -eq 0 ] && [ -n "$default_branch" ]; then
  policy=$(bash "$ROOT/scripts/workflow/resolve_base_policy.sh" \
    --repo "$REPO" --base-ref "$base_ref" --base-sha "$base_sha" \
    --default-branch "$default_branch" --materialize-default)
  policy_rc=$?
else
  policy=""
  policy_rc=2
fi
set -e
expected_author=""
if [ "$policy_rc" -eq 0 ] && [ -f "$policy" ]; then
  expected_author=$(review_policy_scalar "$policy" author_identity)
fi
if [ -n "${policy:-}" ] && [ "$policy" != "$ROOT/.github/review-policy.yml" ]; then
  rm -f "$policy"
fi

if [ "$MODE" = "retract-only" ]; then
  # Bracket every policy classification, including an initially unarmed PR.
  # Otherwise another run can add an arm while policy materializes and the
  # protective-only path (used when AUTHOR_MERGE_TOKEN is absent) returns
  # without ever observing it.
  set +e
  protection_snapshot=$(read_pr)
  protection_rc=$?
  set -e
  protection_stable=1
  if [ "$protection_rc" -ne 0 ] || ! valid_pr_shape "$protection_snapshot"; then
    protection_stable=0
    if [ "$arm_enabled" != "true" ]; then
      infra_error "could not bracket the unarmed PR after policy classification"
    fi
    echo "approval continuation: could not stabilize PR state after policy classification; retracting the known arm as unclassified" >&2
    protection_snapshot="$initial"
  elif [ "$(policy_snapshot_signature "$protection_snapshot")" != "$(policy_snapshot_signature "$initial")" ]; then
    protection_stable=0
    echo "approval continuation: PR head/base/author changed during policy classification; treating the latest armed state as unclassified"
  fi

  if jq -e '.autoMergeRequest == null' >/dev/null 2>&1 <<<"$protection_snapshot"; then
    echo "approval continuation: no auto-merge request requires protective retraction"
    exit 0
  fi
  if [ "${MERGEPATH_DEFER_AUTHORIZED_ARM:-0}" = "1" ] && \
    [ "$protection_stable" = "1" ] && [ "$policy_rc" -eq 0 ] && \
    [ -n "$expected_author" ] && \
    jq -e --arg expected "$expected_author" '
      .author.login == $expected and
      .isCrossRepository == false and
      .autoMergeRequest.enabledBy.login == $expected and
      ([.labels[]?.name |
        select(. == "human-hold" or . == "needs-external-review" or
          . == "needs-human-review" or . == "policy-violation")] | length == 0)
    ' >/dev/null 2>&1 <<<"$protection_snapshot"; then
    echo "approval continuation: governing author enabled this arm; leaving it intact for the armed base-freshness owner"
    exit 5
  fi
  RETRACT_ON_EXIT=1
  retract_snapshot_arm "$protection_snapshot" "durable or unclassified" || \
    infra_error "could not retract and verify the protective auto-merge request"
  exit 0
fi

[ "$policy_rc" -eq 0 ] || infra_error "could not resolve the governing base policy"
[ -n "$expected_author" ] || infra_error "governing base policy names no author_identity"

identity_err=$(mktemp "${TMPDIR:-/tmp}/approval-continuation-identity.XXXXXX")
set +e
login=$(gh api user --jq .login 2>"$identity_err")
identity_rc=$?
set -e
identity_msg=$(cat "$identity_err" 2>/dev/null || true)
rm -f "$identity_err"
[ "$identity_rc" -eq 0 ] || infra_error "could not verify merge token identity: ${identity_msg:-unknown API error}"
[ -n "$login" ] || infra_error "merge token identity is empty"
[ "$login" = "$expected_author" ] || infra_error "merge token resolves to $login, expected $expected_author"

# Re-read after the exact-base policy fetch in normal mode too. The preceding
# workflow-token invocation is a separate process; an arm can appear between
# it and this author-token pass, or the base can move while this pass resolves
# policy. A mixed tuple is unclassified and must be disarmed before deferring.
normal_snapshot=$(read_pr) || infra_error "could not bracket normal policy classification"
valid_pr_shape "$normal_snapshot" || infra_error "normal policy readback is malformed"
if [ "$MODE" = "armed-intent" ]; then
  valid_armed_pr_shape "$normal_snapshot" || \
    infra_error "armed-intent policy readback lacks valid merge safety metadata"
fi
if [ "$(policy_snapshot_signature "$normal_snapshot")" != "$(policy_snapshot_signature "$initial")" ]; then
  if [ "$MODE" = "armed-intent" ]; then
    # This helper terminalizes the captured generation before touching a
    # newly observed arm and exits. It is a no-op when drift carried no arm.
    stop_armed_generation_for_rearm "$normal_snapshot" "policy classification"
  else
    GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
      retract_snapshot_arm "$normal_snapshot" "policy-drift" || \
      infra_error "could not retract a policy-drift auto-merge request"
  fi
  not_ready "PR head/base/author changed during policy classification"
fi

initial="$normal_snapshot"
state=$(jq -r '.state // ""' <<<"$initial")
draft=$(jq -r 'if has("isDraft") then .isDraft else true end' <<<"$initial")
head=$(jq -r '.headRefOid' <<<"$initial")
base_ref=$(jq -r '.baseRefName' <<<"$initial")
base_sha=$(jq -r '.baseRefOid' <<<"$initial")
url=$(jq -r '.url' <<<"$initial")
native_author=$(jq -r '.author.login' <<<"$initial")

intent_target_head=""
intent_merge_method=""
intent_commit_headline=""
intent_commit_body=""
intent_captured_base=""
if [ "$MODE" = "armed-intent" ]; then
  set +e
  intent_status=$(read_intent_status)
  intent_status_rc=$?
  set -e
  case "$intent_status_rc" in
    0) ;;
    4) not_ready "no armed base-freshness intent is eligible for continuation" ;;
    *) infra_error "armed base-freshness status returned rc=$intent_status_rc" ;;
  esac
  valid_intent_status "$intent_status" || \
    infra_error "armed base-freshness status is malformed"
  jq -e --arg expected "$expected_author" '
    .intent.pr_author == $expected and .intent.enabled_by == $expected
  ' >/dev/null 2>&1 <<<"$intent_status" || \
    not_ready "armed base-freshness intent is not owned by the exact-base governing author"
  [ "$native_author" = "$expected_author" ] || \
    not_ready "armed queue enrollment is limited to governing-author PRs"
  jq -e '.active == true' >/dev/null 2>&1 <<<"$intent_status" || \
    not_ready "no active armed base-freshness intent exists"
  jq -e '.queueClaimed == false and .queueReleased == false and .terminal == false' \
    >/dev/null 2>&1 <<<"$intent_status" || \
    not_ready "armed base-freshness intent is already claimed or terminal"
  intent_generation=$(jq -r '.generation' <<<"$intent_status")
  intent_target_head=$(jq -r '.targetHead' <<<"$intent_status")
  intent_merge_method=$(jq -r '.mergeMethod' <<<"$intent_status")
  intent_commit_headline=$(jq -r '.commitHeadline' <<<"$intent_status")
  intent_commit_body=$(jq -r '.commitBody' <<<"$intent_status")
  intent_captured_base=$(jq -r '.capturedBase' <<<"$intent_status")
  [ "$intent_target_head" = "$head" ] || \
    not_ready "armed base-freshness target head does not match the live PR head"
  stop_armed_generation_for_rearm "$initial" "initial armed-intent evaluation"
fi

# Reclaim every pre-existing arm before expensive readiness work, even for a
# proven native non-shared author. A later not-ready exit then cannot strand an
# arm whose base-policy classification has gone stale. A fully clean run stays
# unarmed and reports readiness for an ordinary one-shot author merge.
if [ "$MODE" = "armed-intent" ]; then
  GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
    retract_snapshot_arm "$initial" "pre-evaluation" || \
    infra_error "could not retract and verify the pre-evaluation auto-merge request"
else
  GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
    retract_snapshot_arm "$initial" "pre-evaluation" || \
    infra_error "could not retract and verify the pre-evaluation auto-merge request"
fi
initial=$(jq -c '.autoMergeRequest = null' <<<"$initial")

# Every subsequent not-ready exit performs a final live protective pass. This
# includes the shared-author stop immediately below: an older overlapping run
# can create a new arm after the pre-evaluation readback during a first rollout.
# The live pass also catches arms created while this invocation is inside an
# expensive gate.
RETRACT_ON_EXIT=1

# A durable native auto-merge arm is unsafe for every PR whose native author
# is the fleet's shared author identity. The approval remains valid under Phase
# 3, but the merge is a one-shot action after every live gate is clean.
if [ "$native_author" = "$expected_author" ] && [ "$MODE" != "armed-intent" ]; then
  not_ready "shared-author PR requires a one-shot author merge because native auto-merge cannot bind later Phase 4 transitions"
fi

# shellcheck source=../lib/blocking-labels.sh
source "$ROOT/scripts/lib/blocking-labels.sh"

blocking_labels() {
  jq -r '.labels[]?.name' | mergepath_blocking_labels_csv
}

labels=$(blocking_labels <<<"$initial")
[ "$state" = "OPEN" ] || not_ready "PR is $state"
[ -n "$base_ref" ] && [ -n "$base_sha" ] || infra_error "PR response lacks base metadata"
[ "$draft" = "false" ] || not_ready "PR is draft"
[ -z "$labels" ] || terminal_blocking_not_ready \
  "blocking labels were observed after capture: $labels" \
  "blocking labels present: $labels"

armed_gate_base_sha=""
if [ "$MODE" = "armed-intent" ]; then
  set +e
  armed_gate_base_sha=$(read_live_base_sha "$base_ref")
  armed_gate_base_rc=$?
  set -e
  [ "$armed_gate_base_rc" -eq 0 ] && [ -n "$armed_gate_base_sha" ] || \
    infra_error "could not resolve the live base ref before armed-intent gates"
fi

set +e
CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD=1 \
  bash "$ROOT/scripts/codex-review-check.sh" --approval-readiness-only "$PR_NUMBER" "$REPO"
readiness_rc=$?
set -e
case "$readiness_rc" in
  0) ;;
  1) not_ready "registered approval or current-head CI/annex readiness is not satisfied" ;;
  *) infra_error "approval-readiness predicate returned rc=$readiness_rc" ;;
esac

set +e
bash "$ROOT/scripts/merge-clearance-gate.sh" "$PR_NUMBER" "$REPO"
gate_rc=$?
set -e
case "$gate_rc" in
  0) ;;
  1) not_ready "threshold-aware merge-clearance predicate is not satisfied" ;;
  *) infra_error "threshold-aware merge-clearance predicate returned rc=$gate_rc" ;;
esac

set +e
# Prefer ACCOUNTING_GH_TOKEN when the caller sets it (#1101, CodeRabbit on
# PR #1106): every caller of this script runs it under GH_TOKEN=
# AUTHOR_MERGE_TOKEN, an external PAT secret this repo's workflow
# `permissions:` blocks cannot grant Code Scanning alerts access to.
# Accounting is read-only and needs no author attribution, so it runs
# under GITHUB_TOKEN (scoped by the calling workflow's own permissions)
# instead when that's supplied; falls back to the ambient GH_TOKEN
# otherwise, unchanged for CLI/test callers that don't set it.
GH_TOKEN="${ACCOUNTING_GH_TOKEN:-${GH_TOKEN:-}}" \
  bash "$ROOT/scripts/review-feedback-accounting.sh" "$PR_NUMBER" "$REPO"
accounting_rc=$?
set -e
case "$accounting_rc" in
  0) ;;
  1) not_ready "review feedback is not fully accounted" ;;
  *) infra_error "review feedback accounting returned rc=$accounting_rc" ;;
esac

set +e
bash "$ROOT/scripts/resolve-pr-threads.sh" "$PR_NUMBER" --repo "$REPO" --list
threads_rc=$?
set -e
case "$threads_rc" in
  0) ;;
  3) not_ready "unresolved review conversations remain" ;;
  *) infra_error "conversation readback returned rc=$threads_rc" ;;
esac

# Enforce the SAME configured required head-check list the initial readiness
# probe used (#1070). Without this, every continuation re-entry --
# workflow_run completions and the scheduled sweep -- decides readiness from
# codex-review-check.sh, which filters CI by BRANCH-PROTECTION requirements.
# The whole premise of the configured list is that the extra check is NOT
# branch-protected, so a repo-lint completion could otherwise report readiness
# before that check even appears. Pinned to $head, which the final re-read
# below confirms has not moved.
set +e
bash "$ROOT/scripts/required-head-checks.sh" --repo "$REPO" --verify --sha "$head"
required_checks_rc=$?
set -e
case "$required_checks_rc" in
  0) ;;
  1) not_ready "configured required head checks are not all green on $head" ;;
  *) infra_error "required head-check verification returned rc=$required_checks_rc" ;;
esac

# Re-read all mutable safety state after the expensive readiness gates. The
# first read prevents needless gate work; this read anchors independence.
final=$(read_pr) || infra_error "could not re-read PR #$PR_NUMBER"
valid_pr_shape "$final" || infra_error "final PR readback is malformed"
if [ "$MODE" = "armed-intent" ]; then
  valid_armed_pr_shape "$final" || \
    infra_error "final armed-intent PR readback lacks valid merge safety metadata"
  stop_armed_generation_for_rearm "$final" "final gate readback"
fi
final_state=$(jq -r '.state // ""' <<<"$final")
final_draft=$(jq -r 'if has("isDraft") then .isDraft else true end' <<<"$final")
final_head=$(jq -r '.headRefOid // ""' <<<"$final")
final_base_ref=$(jq -r '.baseRefName // ""' <<<"$final")
final_base_sha=$(jq -r '.baseRefOid // ""' <<<"$final")
final_labels=$(blocking_labels <<<"$final")
[ "$final_state" = "OPEN" ] || not_ready "PR changed state to $final_state"
[ "$final_draft" = "false" ] || not_ready "PR became draft"
if [ "$final_head" != "$head" ] || [ "$final_base_ref" != "$base_ref" ] ||
  [ "$final_base_sha" != "$base_sha" ]; then
  if [ "$MODE" = "armed-intent" ]; then
    GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
      retract_snapshot_arm "$final" "final-snapshot-drift" || \
      infra_error "could not retract an arm from the drifted final snapshot"
  else
    GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
      retract_snapshot_arm "$final" "final-snapshot-drift" || \
      infra_error "could not retract an arm from the drifted final snapshot"
  fi
  # The exact drifted snapshot was retracted and read back above. The exit trap
  # performs one more workflow-token pass so a newer overlapping arm cannot
  # appear between this readback and process exit.
  not_ready "head or base changed during evaluation"
fi
[ -z "$final_labels" ] || terminal_blocking_not_ready \
  "blocking labels appeared during gate evaluation: $final_labels" \
  "blocking labels appeared: $final_labels"

# #1094: the approval event's pull_request body is an immutable webhook
# snapshot. An `edited` event can change Authoring-Agent while an older
# approval-triggered run is still evaluating, without changing the head SHA.
# Re-fetch live metadata and paginated latest-state reviews here, after every
# expensive predicate and immediately before the final readiness boundary,
# then classify them with the canonical detector against the same governing
# policy. This shared continuation is used by the immediate, completion, and
# scheduled paths.
independence_err=$(mktemp "${TMPDIR:-/tmp}/approval-continuation-independence.XXXXXX") \
  || infra_error "could not allocate approval-independence diagnostic capture"
set +e
independence_output=$(bash "$ROOT/scripts/workflow/approval-independence-check.sh" \
  --repo "$REPO" --pr "$PR_NUMBER" --head "$final_head" \
  --base-ref "$final_base_ref" --base-sha "$final_base_sha" \
  --merge-login "$login" 2>"$independence_err")
independence_rc=$?
set -e
independence_msg=$(cat "$independence_err" 2>/dev/null || true)
rm -f "$independence_err"
case "$independence_rc" in
  0)
    if ! jq -e '
      type == "object" and
      (.sharedAuthor | type == "boolean") and
      (.requiresExternalReview | type == "boolean")
    ' >/dev/null 2>&1 <<<"$independence_output"; then
      infra_error "live approval-independence predicate returned malformed success output${independence_msg:+: $independence_msg}"
    fi
    ;;
  1) not_ready "live approval independence is not satisfied: ${independence_msg:-$independence_output}" ;;
  *) infra_error "live approval-independence predicate returned rc=$independence_rc: ${independence_msg:-$independence_output}" ;;
esac

# GitHub exposes a head precondition for merge writes but no base-SHA
# precondition. Re-read after independence so observed drift defers. Normal
# continuation remains unarmed; armed-intent continuation adds the strict live
# base and durable claim boundaries below.
post_independence=$(read_pr) || infra_error "could not read PR after approval-independence evaluation"
valid_pr_shape "$post_independence" || infra_error "post-independence PR readback is malformed"
if [ "$MODE" = "armed-intent" ]; then
  valid_armed_pr_shape "$post_independence" || \
    infra_error "post-independence armed-intent metadata is malformed"
  stop_armed_generation_for_rearm "$post_independence" "post-independence readback"
  post_independence_labels=$(blocking_labels <<<"$post_independence")
  [ -z "$post_independence_labels" ] || terminal_blocking_not_ready \
    "blocking labels appeared after approval-independence evaluation: $post_independence_labels" \
    "blocking labels appeared after approval-independence evaluation: $post_independence_labels"
fi
if [ "$(readiness_snapshot_signature "$post_independence")" != "$(readiness_snapshot_signature "$final")" ]; then
  not_ready "mutable PR metadata changed after approval-independence evaluation"
fi

if [ "$MODE" != "armed-intent" ]; then
  GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
    retract_snapshot_arm "$post_independence" "post-independence" || \
    infra_error "could not retract and verify a post-independence auto-merge request"
  echo "approval continuation: merge-ready at $final_head; durable auto-merge remains disabled without an explicit governing-author arm"
  exit 0
fi

# The armed owner spends captured authority only by enrolling the exact PR
# head in an eligible native merge queue. The required merge-group bridge is
# the eventual authorization point; this process never updates or merges the
# pull-request branch.
GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" \
  retract_snapshot_arm "$post_independence" "armed-pre-claim" || \
  infra_error "could not verify an unarmed pre-claim snapshot"
post_independence=$(jq -c '.autoMergeRequest = null' <<<"$post_independence")
jq -e '
  .mergeable == "MERGEABLE" and
  .mergeStateStatus != "DIRTY" and
  .mergeStateStatus != "UNKNOWN"
' >/dev/null 2>&1 <<<"$post_independence" || \
  not_ready "PR is not live-mergeable immediately before queue claim"
[ "$base_ref" = "$default_branch" ] || \
  not_ready "armed queue enrollment is limited to the repository default branch"
[ -z "$intent_commit_headline" ] && [ -z "$intent_commit_body" ] || \
  not_ready "the merge queue cannot preserve captured custom commit messages; arm again without overrides"

set +e
live_base_sha=$(read_live_base_sha "$base_ref")
live_base_rc=$?
set -e
[ "$live_base_rc" -eq 0 ] && [ -n "$live_base_sha" ] || \
  infra_error "could not resolve the live base ref immediately before queue claim"
base_contains_capture "$intent_captured_base" "$live_base_sha" || \
  not_ready "live base is not on the captured base lineage"

set +e
live_merge_queue=$(read_live_merge_queue "$base_ref")
live_merge_queue_rc=$?
set -e
[ "$live_merge_queue_rc" -eq 0 ] || \
  infra_error "could not read live merge-queue topology immediately before claim"
eligible_empty_merge_queue "$intent_merge_method" "$live_merge_queue" || \
  not_ready "merge queue is absent, ineligible, non-singleton, occupied, or incompatible with captured intent"
queue_id=$(jq -r .mergeQueue.id <<<"$live_merge_queue")
queue_configuration=$(jq -c .mergeQueue.configuration <<<"$live_merge_queue")

set +e
live_topology=$(mergepath_merge_queue_read_topology "$REPO" "$base_ref")
live_topology_rc=$?
set -e
[ "$live_topology_rc" -eq 0 ] || \
  infra_error "could not read administrator-authenticated repository queue topology"
mergepath_merge_queue_validate_topology "$live_topology" "$REPO" "$base_ref" \
  "$expected_author" "$live_base_sha" "$queue_id" "$queue_configuration" || \
  not_ready "queue rollout requires one literal default-branch protection rule, matching queue aliases, administrator visibility, and no inherited rulesets"
live_topology_signature=$(mergepath_merge_queue_topology_signature "$live_topology") || \
  infra_error "could not sign live queue topology"

set +e
queue_pr=$(read_queue_pr_node)
queue_pr_rc=$?
set -e
[ "$queue_pr_rc" -eq 0 ] || infra_error "could not read queue-specific PR state"
jq -e --arg head "$head" --arg base "$base_ref" '
  (.id | type == "string" and length > 0) and
  .number == '"$PR_NUMBER"' and .state == "OPEN" and .isDraft == false and
  .headRefOid == $head and .baseRefName == $base and
  .stack == null and .mergeQueueEntry == null
' >/dev/null 2>&1 <<<"$queue_pr" || \
  not_ready "queue-specific PR state is not the exact standalone unqueued target"
pr_node_id=$(jq -r .id <<<"$queue_pr")

set +e
bash "$ARMED_INTENT_HELPER" --claim-queue \
  "$PR_NUMBER" "$intent_generation" "$head" "$queue_id" "$REPO"
claim_rc=$?
set -e
case "$claim_rc" in
  0) ;;
  4) not_ready "armed queue claim was no longer eligible" ;;
  *) infra_error "armed queue claim returned rc=$claim_rc" ;;
esac

# The unique claim is the at-most-once boundary. Every later failure consumes
# this generation; neither a scheduled pass nor a transport-error handler may
# submit another enqueue mutation.
set +e
claimed_intent=$(read_intent_status)
claimed_intent_rc=$?
set -e
[ "$claimed_intent_rc" -eq 0 ] && valid_intent_status "$claimed_intent" || \
  terminal_after_claim infra post-claim-intent-unreadable \
    "could not verify the queue claim"
jq -e --arg generation "$intent_generation" --arg head "$head" --arg queue "$queue_id" '
  .active == true and .generation == $generation and
  .targetHead == $head and .queueClaimed == true and
  .queueReleased == false and .terminal == false and
  .queueClaim.queue_id == $queue and .queueClaim.target_head == $head
' >/dev/null 2>&1 <<<"$claimed_intent" || \
  terminal_after_claim infra post-claim-intent-drift \
    "queue intent changed after its one-shot claim"

set +e
claimed_snapshot=$(read_pr)
claimed_snapshot_rc=$?
set -e
[ "$claimed_snapshot_rc" -eq 0 ] && valid_armed_pr_shape "$claimed_snapshot" || \
  terminal_after_claim infra post-claim-pr-unreadable \
    "could not read valid PR state after queue claim"
jq -e --arg expected "$expected_author" --arg head "$head" --arg base "$base_ref" '
  .state == "OPEN" and .isDraft == false and .isCrossRepository == false and
  .author.login == $expected and .headRefOid == $head and
  .baseRefName == $base and .mergeable == "MERGEABLE" and
  .mergeStateStatus != "DIRTY" and .mergeStateStatus != "UNKNOWN" and
  .autoMergeRequest == null
' >/dev/null 2>&1 <<<"$claimed_snapshot" || \
  terminal_after_claim not-ready post-claim-pr-drift \
    "PR became ineligible after queue claim"
[ -z "$(blocking_labels <<<"$claimed_snapshot")" ] || \
  terminal_after_claim not-ready post-claim-blocking-label \
    "a blocking label appeared after queue claim"

set +e
claimed_base_sha=$(read_live_base_sha "$base_ref")
claimed_base_rc=$?
set -e
[ "$claimed_base_rc" -eq 0 ] && base_contains_capture "$intent_captured_base" "$claimed_base_sha" || \
  terminal_after_claim not-ready post-claim-base-lineage \
    "live base left the captured lineage after queue claim"

set +e
claimed_queue=$(read_live_merge_queue "$base_ref")
claimed_queue_rc=$?
claimed_queue_pr=$(read_queue_pr_node)
claimed_queue_pr_rc=$?
set -e
[ "$claimed_queue_rc" -eq 0 ] && eligible_empty_merge_queue "$intent_merge_method" "$claimed_queue" || \
  terminal_after_claim not-ready post-claim-queue-drift \
    "merge queue became unreadable, occupied, or incompatible after claim"
[ "$(jq -r .mergeQueue.id <<<"$claimed_queue")" = "$queue_id" ] || \
  terminal_after_claim not-ready post-claim-queue-replaced \
    "merge queue identity changed after claim"
set +e
claimed_topology=$(mergepath_merge_queue_read_topology "$REPO" "$base_ref")
claimed_topology_rc=$?
set -e
[ "$claimed_topology_rc" -eq 0 ] && \
  mergepath_merge_queue_validate_topology "$claimed_topology" "$REPO" "$base_ref" \
    "$expected_author" "$claimed_base_sha" "$queue_id" "$queue_configuration" || \
  terminal_after_claim not-ready post-claim-topology-drift \
    "repository-wide queue topology became unreadable or ineligible after claim"
claimed_topology_signature=$(mergepath_merge_queue_topology_signature "$claimed_topology") || \
  terminal_after_claim infra post-claim-topology-signature \
    "could not sign repository-wide queue topology after claim"
[ "$claimed_topology_signature" = "$live_topology_signature" ] || \
  terminal_after_claim not-ready post-claim-topology-change \
    "repository-wide queue topology changed after claim"
[ "$claimed_queue_pr_rc" -eq 0 ] && jq -e --arg id "$pr_node_id" --arg head "$head" --arg base "$base_ref" '
  .id == $id and .headRefOid == $head and .baseRefName == $base and
  .stack == null and .mergeQueueEntry == null
' >/dev/null 2>&1 <<<"$claimed_queue_pr" || \
  terminal_after_claim not-ready post-claim-queue-pr-drift \
    "queue-specific PR state changed after claim"

# Labels, PR body, native arms, and target branch do not have a mutation CAS.
# Make their complete snapshot the final read before the exact-head GraphQL
# enqueue. Any drift consumes the already-written claim without mutation.
set +e
pre_enqueue_snapshot=$(read_pr)
pre_enqueue_snapshot_rc=$?
set -e
[ "$pre_enqueue_snapshot_rc" -eq 0 ] && valid_armed_pr_shape "$pre_enqueue_snapshot" || \
  terminal_after_claim infra pre-enqueue-pr-unreadable \
    "could not perform the final complete-label PR read before enqueue"
[ "$(readiness_snapshot_signature "$pre_enqueue_snapshot")" = \
  "$(readiness_snapshot_signature "$claimed_snapshot")" ] || \
  terminal_after_claim not-ready pre-enqueue-pr-drift \
    "mutable PR metadata changed immediately before enqueue"
jq -e --arg expected "$expected_author" --arg head "$head" --arg base "$base_ref" '
  .state == "OPEN" and .isDraft == false and .isCrossRepository == false and
  .author.login == $expected and .headRefOid == $head and
  .baseRefName == $base and .mergeable == "MERGEABLE" and
  .mergeStateStatus != "DIRTY" and .mergeStateStatus != "UNKNOWN" and
  .autoMergeRequest == null
' >/dev/null 2>&1 <<<"$pre_enqueue_snapshot" || \
  terminal_after_claim not-ready pre-enqueue-pr-ineligible \
    "PR became ineligible or was re-armed immediately before enqueue"
[ -z "$(blocking_labels <<<"$pre_enqueue_snapshot")" ] || \
  terminal_after_claim not-ready pre-enqueue-blocking-label \
    "a blocking label appeared immediately before enqueue"

mutation='mutation($pullRequestId:ID!,$expectedHeadOid:GitObjectID!,$clientMutationId:String!){enqueuePullRequest(input:{pullRequestId:$pullRequestId,expectedHeadOid:$expectedHeadOid,jump:false,clientMutationId:$clientMutationId}){clientMutationId mergeQueueEntry{id jump state headCommit{oid} baseCommit{oid} enqueuer{login} mergeQueue{id} pullRequest{id number}}}}'
set +e
enqueue_out=$(gh api graphql -f query="$mutation" -f pullRequestId="$pr_node_id" -f expectedHeadOid="$head" -f clientMutationId="$intent_generation" 2>&1) # NO_BARE_GH_WRITE_EXEMPT: verified author token, unique durable claim, exact head input, and queue-only mutation form the one enrollment boundary
enqueue_rc=$?
set -e
if [ "$enqueue_rc" -ne 0 ]; then
  mark_intent_terminal "$intent_generation" \
    "queue enrollment transport outcome is unknown after its one-shot claim; it will not be retried" \
    >/dev/null || infra_error "could not terminally record ambiguous queue enrollment"
  outcome_unknown "queue enrollment returned rc=$enqueue_rc after its one-shot claim"
fi

entry=$(jq -ce --arg client "$intent_generation" --arg queue "$queue_id" \
  --arg pr_id "$pr_node_id" --argjson pr "$PR_NUMBER" --arg head "$head" \
  --arg author "$expected_author" '
    select((.errors // []) | length == 0) |
    .data.enqueuePullRequest as $payload |
    $payload.mergeQueueEntry as $entry |
    select($payload.clientMutationId == $client) |
    select(($entry.id | type == "string" and length > 0)) |
    select($entry.jump == false) |
    select($entry.mergeQueue.id == $queue) |
    select($entry.pullRequest.id == $pr_id and $entry.pullRequest.number == $pr) |
    select($entry.headCommit.oid == $head) |
    select(($entry.baseCommit.oid | type == "string" and length > 0)) |
    select($entry.enqueuer.login == $author) |
    $entry
  ' <<<"$enqueue_out") || {
    mark_intent_terminal "$intent_generation" \
      "queue enrollment response was missing exact entry provenance after its one-shot claim; it will not be retried" \
      >/dev/null || infra_error "could not terminally record malformed queue enrollment"
    outcome_unknown "queue enrollment response was malformed or carried GraphQL errors"
  }
entry_id=$(jq -r .id <<<"$entry")
entry_base_sha=$(jq -r .baseCommit.oid <<<"$entry")

# The mutation response proves only what GitHub returned to this request. Before
# publishing release authority, re-read the complete PR, the entire queue, and
# the administrator-visible repository topology. A second entry, hold, native
# arm, policy drift, or unreadable response consumes the claimed generation;
# no existing entry is adopted and no cleanup mutation targets it by PR ID.
set +e
released_snapshot=$(read_pr)
released_snapshot_rc=$?
released_base_sha=$(read_live_base_sha "$base_ref")
released_base_rc=$?
released_queue=$(read_live_merge_queue "$base_ref")
released_queue_rc=$?
released_queue_pr=$(read_queue_pr_node)
released_queue_pr_rc=$?
set -e
[ "$released_snapshot_rc" -eq 0 ] && valid_armed_pr_shape "$released_snapshot" || \
  terminal_after_claim infra post-enqueue-pr-unreadable \
    "could not read complete PR state after queue enrollment"
jq -e --arg expected "$expected_author" --arg head "$head" --arg base "$base_ref" '
  .state == "OPEN" and .isDraft == false and .isCrossRepository == false and
  .author.login == $expected and .headRefOid == $head and .baseRefName == $base and
  .mergeable == "MERGEABLE" and .mergeStateStatus != "DIRTY" and
  .mergeStateStatus != "UNKNOWN" and .autoMergeRequest == null
' >/dev/null 2>&1 <<<"$released_snapshot" || \
  terminal_after_claim not-ready post-enqueue-pr-drift \
    "PR became ineligible after queue enrollment"
[ -z "$(blocking_labels <<<"$released_snapshot")" ] || \
  terminal_after_claim not-ready post-enqueue-blocking-label \
    "a blocking label appeared after queue enrollment"
[ "$released_base_rc" -eq 0 ] && [ -n "$released_base_sha" ] && \
  base_contains_capture "$intent_captured_base" "$entry_base_sha" && \
  base_contains_capture "$entry_base_sha" "$released_base_sha" || \
  terminal_after_claim not-ready post-enqueue-base-lineage \
    "queue entry or live base left the captured base lineage"
[ "$released_queue_rc" -eq 0 ] && \
  eligible_released_merge_queue "$intent_merge_method" "$released_queue" \
    "$queue_id" "$entry_id" "$pr_node_id" "$head" "$base_ref" \
    "$entry_base_sha" "$expected_author" || \
  terminal_after_claim not-ready post-enqueue-queue-drift \
    "live queue is not the exact singleton entry returned by enrollment"
[ "$released_queue_pr_rc" -eq 0 ] && jq -e \
  --arg id "$pr_node_id" --arg entry "$entry_id" --arg queue "$queue_id" \
  --arg head "$head" --arg base "$base_ref" --arg entry_base "$entry_base_sha" \
  --arg author "$expected_author" '
    .id == $id and .number == '"$PR_NUMBER"' and .state == "OPEN" and
    .isDraft == false and .headRefOid == $head and .baseRefName == $base and
    .stack == null and .mergeQueueEntry.id == $entry and
    .mergeQueueEntry.jump == false and
    (.mergeQueueEntry.state as $entry_state |
      (["QUEUED","AWAITING_CHECKS","MERGEABLE","LOCKED"] |
        index($entry_state)) != null) and
    .mergeQueueEntry.headCommit.oid == $head and
    .mergeQueueEntry.baseCommit.oid == $entry_base and
    .mergeQueueEntry.mergeQueue.id == $queue and
    .mergeQueueEntry.enqueuer.login == $author and
    .mergeQueueEntry.pullRequest.id == $id and
    .mergeQueueEntry.pullRequest.number == '"$PR_NUMBER"'
  ' >/dev/null 2>&1 <<<"$released_queue_pr" || \
  terminal_after_claim not-ready post-enqueue-entry-drift \
    "PR queue entry no longer matches the enrollment response"
set +e
released_topology=$(mergepath_merge_queue_read_topology "$REPO" "$base_ref")
released_topology_rc=$?
set -e
[ "$released_topology_rc" -eq 0 ] && \
  mergepath_merge_queue_validate_topology "$released_topology" "$REPO" "$base_ref" \
    "$expected_author" "$released_base_sha" "$queue_id" "$queue_configuration" || \
  terminal_after_claim not-ready post-enqueue-topology-drift \
    "repository-wide queue topology became unreadable or ineligible after enrollment"

set +e
bash "$ARMED_INTENT_HELPER" --release-queue \
  "$PR_NUMBER" "$intent_generation" "$head" "$queue_id" "$entry_id" "$REPO"
release_rc=$?
set -e
if [ "$release_rc" -ne 0 ]; then
  mark_intent_terminal "$intent_generation" \
    "the enrolled entry could not be durably released to merge-group validation; the bridge must fail and this generation will not retry" \
    >/dev/null || infra_error "could not terminally record queue-release failure"
  outcome_unknown "queue entry $entry_id exists but its release marker was not verified"
fi

RETRACT_ON_EXIT=0
echo "approval continuation: enqueued exact head $head as $entry_id; required merge-group validation owns final authorization"
exit 0

#!/usr/bin/env bash
# Re-evaluate the PR-only merge policy on a singleton merge-group commit.

set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: merge-group-required-checks.sh --repo owner/repo --head-sha SHA \
  --head-ref REF --base-sha SHA --base-ref REF --default-branch BRANCH
EOF
  exit 2
}

REPO=""
EVENT_HEAD_SHA=""
EVENT_HEAD_REF=""
EVENT_BASE_SHA=""
EVENT_BASE_REF=""
DEFAULT_BRANCH=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; REPO="$2"; shift 2 ;;
    --head-sha) [ "$#" -ge 2 ] || usage; EVENT_HEAD_SHA="$2"; shift 2 ;;
    --head-ref) [ "$#" -ge 2 ] || usage; EVENT_HEAD_REF="$2"; shift 2 ;;
    --base-sha) [ "$#" -ge 2 ] || usage; EVENT_BASE_SHA="$2"; shift 2 ;;
    --base-ref) [ "$#" -ge 2 ] || usage; EVENT_BASE_REF="$2"; shift 2 ;;
    --default-branch) [ "$#" -ge 2 ] || usage; DEFAULT_BRANCH="$2"; shift 2 ;;
    *) usage ;;
  esac
done

[ -n "$REPO" ] && [ -n "$EVENT_HEAD_SHA" ] && [ -n "$EVENT_HEAD_REF" ] \
  && [ -n "$EVENT_BASE_SHA" ] && [ -n "$EVENT_BASE_REF" ] \
  && [ -n "$DEFAULT_BRANCH" ] || usage
case "$REPO" in */*) ;; *) usage ;; esac
REPO_OWNER=${REPO%%/*}
REPO_NAME=${REPO#*/}
case "$REPO_OWNER:$REPO_NAME" in :*|*:|*:*/*) usage ;; esac
sha_like() { printf '%s' "$1" | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$'; }
if ! sha_like "$EVENT_HEAD_SHA" || ! sha_like "$EVENT_BASE_SHA"; then
  usage
fi

ROOT="${MERGEPATH_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
RELEASE_WAIT_SECONDS="${MERGEPATH_MERGE_GROUP_RELEASE_WAIT_SECONDS:-90}"
RELEASE_POLL_SECONDS="${MERGEPATH_MERGE_GROUP_RELEASE_POLL_SECONDS:-5}"
case "$RELEASE_WAIT_SECONDS:$RELEASE_POLL_SECONDS" in
  *[!0-9:]*) usage ;;
esac
[ "$RELEASE_POLL_SECONDS" -gt 0 ] || usage

die() {
  echo "merge-group-required-checks: FAIL — $*" >&2
  exit 1
}

infra() {
  echo "merge-group-required-checks: ERROR — $*" >&2
  exit 2
}

for tool in gh jq git; do
  command -v "$tool" >/dev/null 2>&1 || infra "required tool '$tool' is unavailable"
done
[ -n "${GH_TOKEN:-}" ] || infra "GH_TOKEN is required"
[ -r "$ROOT/scripts/lib/armed-base-marker-envelope.sh" ] || infra "marker envelope decoder is unavailable"
[ -r "$ROOT/scripts/lib/gh-api-array.sh" ] || infra "paginated API helper is unavailable"
[ -r "$ROOT/scripts/lib/blocking-labels.sh" ] || infra "blocking-label policy is unavailable"
[ -r "$ROOT/scripts/lib/merge-queue-protection.sh" ] || infra "merge-queue protection policy is unavailable"
[ -r "$ROOT/scripts/lib/review-policy-scalar.sh" ] || infra "review-policy reader is unavailable"
[ -r "$ROOT/.github/review-policy.yml" ] || infra "governing review policy is unavailable"

# shellcheck source=../lib/armed-base-marker-envelope.sh
. "$ROOT/scripts/lib/armed-base-marker-envelope.sh"
# shellcheck source=../lib/gh-api-array.sh
. "$ROOT/scripts/lib/gh-api-array.sh"
# shellcheck source=../lib/blocking-labels.sh
. "$ROOT/scripts/lib/blocking-labels.sh"
# shellcheck source=../lib/merge-queue-protection.sh
. "$ROOT/scripts/lib/merge-queue-protection.sh"
# shellcheck source=../lib/review-policy-scalar.sh
. "$ROOT/scripts/lib/review-policy-scalar.sh"

AUTHOR_IDENTITY=$(review_policy_scalar "$ROOT/.github/review-policy.yml" author_identity)
[ -n "$AUTHOR_IDENTITY" ] || infra "governing policy names no author_identity"
TOKEN_LOGIN=$(gh api user --jq .login) || infra "could not verify the bridge read identity"
[ "$TOKEN_LOGIN" = "$AUTHOR_IDENTITY" ] \
  || infra "bridge token identity '$TOKEN_LOGIN' is not governing author '$AUTHOR_IDENTITY'"

# The workflow must check out the event's base SHA, not the merge-group tree.
# That keeps every executable predicate on reviewed default-branch code while
# the native reporter jobs remain attached to the merge-group SHA.
CHECKOUT_SHA=$(git rev-parse HEAD 2>/dev/null) || infra "could not identify the trusted checkout"
[ "$CHECKOUT_SHA" = "$EVENT_BASE_SHA" ] \
  || infra "trusted checkout is $CHECKOUT_SHA, expected event base $EVENT_BASE_SHA"
[ "$DEFAULT_BRANCH" = "main" ] || die "merge-group bridge is enabled only for main"
[ "$EVENT_BASE_REF" = "refs/heads/$DEFAULT_BRANCH" ] \
  || die "event base ref '$EVENT_BASE_REF' is not refs/heads/$DEFAULT_BRANCH"

# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
QUEUE_QUERY='query($owner:String!,$name:String!,$branch:String!,$after:String){
  repository(owner:$owner,name:$name){
    nameWithOwner
    owner{__typename login}
    defaultBranchRef{name target{... on Commit{oid}}}
    mergeQueue(branch:$branch){
      id
      configuration{
        maximumEntriesToBuild maximumEntriesToMerge minimumEntriesToMerge
        mergeMethod mergingStrategy
      }
      entries(first:100,after:$after){
        totalCount pageInfo{hasNextPage endCursor}
        nodes{
          id baseCommit{oid} headCommit{oid} enqueuer{login} jump solo state
          mergeQueue{id}
          pullRequest{
            id number state isDraft headRefOid baseRefName stack{id}
            author{login} autoMergeRequest{enabledAt enabledBy{login}}
          }
        }
      }
    }
  }
}'

# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
GENERATION_TIMELINE_QUERY='query($owner:String!,$name:String!,$number:Int!,$after:String){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      id number
      timelineItems(
        first:100,after:$after,
        itemTypes:[LABELED_EVENT,AUTO_MERGE_ENABLED_EVENT]
      ){
        totalCount pageInfo{hasNextPage endCursor}
        nodes{
          __typename
          ... on LabeledEvent{
            id createdAt actor{login} label{name}
          }
          ... on AutoMergeEnabledEvent{
            id createdAt actor{login} enabler{login}
          }
        }
      }
    }
  }
}'

read_queue_snapshot() {
  local raw page snapshot="" cursor="" next_cursor has_next
  local page_static snapshot_static seen_cursors='[]' page_count=0
  local -a gh_args
  while :; do
    page_count=$((page_count + 1))
    [ "$page_count" -le 100 ] || return 1
    gh_args=(api graphql -f query="$QUEUE_QUERY" \
      -f owner="$REPO_OWNER" -f name="$REPO_NAME" \
      -f branch="$DEFAULT_BRANCH")
    if [ -n "$cursor" ]; then
      gh_args+=(-f after="$cursor")
    fi
    raw=$(gh "${gh_args[@]}") || return 1
    page=$(printf '%s' "$raw" | jq -ce '
      select(((.errors // []) | length) == 0) |
      .data.repository as $repo |
      $repo.mergeQueue as $queue |
      select($repo != null and $queue != null) |
      {
        repository: $repo.nameWithOwner,
        owner_type: $repo.owner.__typename,
        owner_login: $repo.owner.login,
        default_branch: $repo.defaultBranchRef.name,
        live_base: $repo.defaultBranchRef.target.oid,
        queue: {
          id: $queue.id,
          configuration: $queue.configuration,
          total_count: $queue.entries.totalCount,
          has_next: $queue.entries.pageInfo.hasNextPage,
          end_cursor: $queue.entries.pageInfo.endCursor,
          entries: $queue.entries.nodes
        }
      } |
      select(
        (.queue.total_count | type == "number" and floor == . and . >= 0) and
        (.queue.has_next | type == "boolean") and
        (.queue.entries | type == "array")
      )
    ') || return 1

    if [ -z "$snapshot" ]; then
      snapshot="$page"
    else
      page_static=$(printf '%s' "$page" \
        | jq -cS 'del(.queue.has_next,.queue.end_cursor,.queue.entries)') || return 1
      snapshot_static=$(printf '%s' "$snapshot" \
        | jq -cS 'del(.queue.has_next,.queue.end_cursor,.queue.entries)') || return 1
      [ "$page_static" = "$snapshot_static" ] || return 1
      snapshot=$(jq -cn --argjson snapshot "$snapshot" --argjson page "$page" '
        $snapshot |
        .queue.entries += $page.queue.entries |
        .queue.has_next = $page.queue.has_next |
        .queue.end_cursor = $page.queue.end_cursor
      ') || return 1
    fi

    has_next=$(printf '%s' "$page" | jq -r '.queue.has_next') || return 1
    [ "$has_next" = "true" ] || break
    next_cursor=$(printf '%s' "$page" | jq -er '
      .queue.end_cursor |
      select(type == "string" and length > 0)
    ') || return 1
    if printf '%s' "$seen_cursors" \
      | jq -e --arg cursor "$next_cursor" 'index($cursor) != null' >/dev/null 2>&1; then
      return 1
    fi
    seen_cursors=$(printf '%s' "$seen_cursors" \
      | jq -c --arg cursor "$next_cursor" '. + [$cursor]') || return 1
    cursor="$next_cursor"
  done
  printf '%s' "$snapshot" | jq -ce 'del(.queue.end_cursor)'
}

read_generation_timeline() {
  local raw page snapshot="" cursor="" next_cursor has_next
  local page_static snapshot_static seen_cursors='[]' page_count=0
  local -a gh_args
  while :; do
    page_count=$((page_count + 1))
    [ "$page_count" -le 100 ] || return 1
    gh_args=(api graphql -f query="$GENERATION_TIMELINE_QUERY" \
      -f owner="$REPO_OWNER" -f name="$REPO_NAME" -F number="$PR_NUMBER")
    if [ -n "$cursor" ]; then
      gh_args+=(-f after="$cursor")
    fi
    raw=$(gh "${gh_args[@]}") || return 1
    page=$(printf '%s' "$raw" | jq -ce '
      select(((.errors // []) | length) == 0) |
      .data.repository as $repo |
      $repo.pullRequest as $pr |
      select($repo != null and $pr != null) |
      {
        repository: $repo.nameWithOwner,
        pr_id: $pr.id,
        pr_number: $pr.number,
        total_count: $pr.timelineItems.totalCount,
        has_next: $pr.timelineItems.pageInfo.hasNextPage,
        end_cursor: $pr.timelineItems.pageInfo.endCursor,
        items: [$pr.timelineItems.nodes[] |
          if .__typename == "LabeledEvent" then {
            kind: "labeled", id, created_at: .createdAt,
            actor: (.actor.login // ""), label: .label.name
          } elif .__typename == "AutoMergeEnabledEvent" then {
            kind: "auto_merge_enabled", id, created_at: .createdAt,
            actor: (.actor.login // ""), enabler: (.enabler.login // "")
          } else error("unexpected timeline item type") end]
      } |
      select(
        (.total_count | type == "number" and floor == . and . >= 0) and
        (.has_next | type == "boolean") and
        (.items | type == "array")
      )
    ') || return 1

    if [ -z "$snapshot" ]; then
      snapshot="$page"
    else
      page_static=$(printf '%s' "$page" \
        | jq -cS 'del(.has_next,.end_cursor,.items)') || return 1
      snapshot_static=$(printf '%s' "$snapshot" \
        | jq -cS 'del(.has_next,.end_cursor,.items)') || return 1
      [ "$page_static" = "$snapshot_static" ] || return 1
      snapshot=$(jq -cn --argjson snapshot "$snapshot" --argjson page "$page" '
        $snapshot |
        .items += $page.items |
        .has_next = $page.has_next |
        .end_cursor = $page.end_cursor
      ') || return 1
    fi

    has_next=$(printf '%s' "$page" | jq -r '.has_next') || return 1
    [ "$has_next" = "true" ] || break
    next_cursor=$(printf '%s' "$page" | jq -er '
      .end_cursor | select(type == "string" and length > 0)
    ') || return 1
    if printf '%s' "$seen_cursors" \
      | jq -e --arg cursor "$next_cursor" 'index($cursor) != null' >/dev/null 2>&1; then
      return 1
    fi
    seen_cursors=$(printf '%s' "$seen_cursors" \
      | jq -c --arg cursor "$next_cursor" '. + [$cursor]') || return 1
    cursor="$next_cursor"
  done
  printf '%s' "$snapshot" | jq -ce '
    select((.items | length) == .total_count) |
    del(.end_cursor)
  '
}

validate_queue_snapshot() {
  local snapshot="$1"
  printf '%s' "$snapshot" | jq -e \
    --arg repo "$REPO" --arg branch "$DEFAULT_BRANCH" \
    --arg base "$EVENT_BASE_SHA" --arg author "$AUTHOR_IDENTITY" '
      type == "object" and
      .repository == $repo and .owner_type == "Organization" and
      (.owner_login | type == "string" and length > 0) and
      .default_branch == $branch and
      .live_base == $base and
      (.queue.id | type == "string" and length > 0) and
      .queue.total_count == 1 and .queue.has_next == false and
      (.queue.entries | type == "array" and length == 1) and
      (.queue.configuration as $configuration |
        $configuration.maximumEntriesToBuild == 1 and
        $configuration.maximumEntriesToMerge == 1 and
        $configuration.minimumEntriesToMerge == 1 and
        $configuration.mergingStrategy == "ALLGREEN" and
        ((["MERGE","SQUASH","REBASE"] | index($configuration.mergeMethod)) != null)) and
      (.queue.entries[0] as $entry |
        ($entry.id | type == "string" and length > 0) and
        ($entry.baseCommit.oid | type == "string" and length > 0) and
        ($entry.headCommit.oid | type == "string" and length > 0) and
        $entry.enqueuer.login == $author and
        $entry.jump == false and
        ($entry.solo | type == "boolean") and
        ((["QUEUED","AWAITING_CHECKS","MERGEABLE","LOCKED"] |
          index($entry.state)) != null) and
        $entry.mergeQueue.id == .queue.id and
        ($entry.pullRequest.id | type == "string" and length > 0) and
        ($entry.pullRequest.number | type == "number" and floor == .) and
        $entry.pullRequest.state == "OPEN" and
        $entry.pullRequest.isDraft == false and
        $entry.pullRequest.headRefOid == $entry.headCommit.oid and
        $entry.pullRequest.baseRefName == $branch and
        $entry.pullRequest.stack == null and
        $entry.pullRequest.author.login == $author and
        $entry.pullRequest.autoMergeRequest == null)
    ' >/dev/null 2>&1
}

queue_signature() {
  printf '%s' "$1" | jq -cS '{
    repository, owner_type, owner_login, default_branch, live_base,
    queue: {
      id: .queue.id,
      configuration: .queue.configuration,
      total_count: .queue.total_count,
      has_next: .queue.has_next,
      entries: [.queue.entries[] | {
        id, base: .baseCommit.oid, head: .headCommit.oid,
        enqueuer: .enqueuer.login, jump, solo, queue: .mergeQueue.id,
        pr: {
          id: .pullRequest.id, number: .pullRequest.number,
          state: .pullRequest.state, draft: .pullRequest.isDraft,
          head: .pullRequest.headRefOid, base: .pullRequest.baseRefName,
          stack: .pullRequest.stack, author: .pullRequest.author.login,
          auto_merge: .pullRequest.autoMergeRequest
        }
      }]
    }
  }'
}

initial_queue=$(read_queue_snapshot) || infra "could not read the live merge queue"
validate_queue_snapshot "$initial_queue" \
  || die "queue must be organization-owned and contain exactly one standalone PR under singleton ALLGREEN topology at the live main tip"
QUEUE_ID=$(printf '%s' "$initial_queue" | jq -r '.queue.id')
QUEUE_CONFIG=$(printf '%s' "$initial_queue" | jq -c '.queue.configuration')
ENTRY_ID=$(printf '%s' "$initial_queue" | jq -r '.queue.entries[0].id')
ENTRY_BASE=$(printf '%s' "$initial_queue" | jq -r '.queue.entries[0].baseCommit.oid')
QUEUE_MERGE_METHOD=$(printf '%s' "$initial_queue" | jq -r '.queue.configuration.mergeMethod')
PR_HEAD=$(printf '%s' "$initial_queue" | jq -r '.queue.entries[0].headCommit.oid')
PR_NUMBER=$(printf '%s' "$initial_queue" | jq -r '.queue.entries[0].pullRequest.number')
PR_ID=$(printf '%s' "$initial_queue" | jq -r '.queue.entries[0].pullRequest.id')
case "$PR_NUMBER" in *[!0-9]*|'') infra "queue returned an invalid PR number" ;; esac
[ -n "$PR_ID" ] && [ "$PR_ID" != "null" ] || infra "queue returned no PR node id"
if ! sha_like "$ENTRY_BASE" || ! sha_like "$PR_HEAD"; then
  infra "queue returned a malformed commit oid"
fi
initial_protection=$(mergepath_merge_queue_read_topology "$REPO" "$DEFAULT_BRANCH") \
  || infra "could not read the complete merge-queue protection topology"
mergepath_merge_queue_validate_topology "$initial_protection" \
  "$REPO" "$DEFAULT_BRANCH" "$AUTHOR_IDENTITY" "$EVENT_BASE_SHA" \
  "$QUEUE_ID" "$QUEUE_CONFIG" \
  || die "merge queue requires governing-author ADMIN visibility, one exact default rule/ref/queue, no inherited rulesets, and the exact enforced six-check protection contract"
case "$EVENT_HEAD_REF" in
  "refs/heads/gh-readonly-queue/$DEFAULT_BRANCH/pr-$PR_NUMBER-"*) ;;
  *) die "merge-group ref '$EVENT_HEAD_REF' does not identify the singleton queue PR #$PR_NUMBER" ;;
esac

read_group_ref() {
  gh api "repos/$REPO/git/ref/${EVENT_HEAD_REF#refs/}" | jq -ce '
    {
      ref: .ref,
      object_type: .object.type,
      object_sha: .object.sha
    }
  '
}

validate_group_ref() {
  printf '%s' "$1" | jq -e \
    --arg ref "$EVENT_HEAD_REF" --arg sha "$EVENT_HEAD_SHA" '
      type == "object" and .ref == $ref and
      .object_type == "commit" and .object_sha == $sha
    ' >/dev/null 2>&1
}

initial_group_ref=$(read_group_ref) || infra "could not read the live merge-group ref"
validate_group_ref "$initial_group_ref" \
  || die "live merge-group ref does not match the event head"

fetch_comments() {
  gh_api_array "repos/$REPO/issues/$PR_NUMBER/comments?per_page=100" "PR marker comments" || {
    echo "$GH_API_ARRAY_ERROR" >&2
    return 1
  }
}

fetch_labels() {
  gh_api_array "repos/$REPO/issues/$PR_NUMBER/labels?per_page=100" "PR labels" || {
    echo "$GH_API_ARRAY_ERROR" >&2
    return 1
  }
}

decode_markers() {
  local decoded
  decoded=$(mergepath_armed_base_marker_decode_comments "$1") || return 1
  printf '%s' "$decoded" | jq -ce \
    --arg schema "$MERGEPATH_ARMED_BASE_MARKER_SCHEMA" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" '
      [ .[] |
        select(
          .schema == $schema and .repository == $repo and .pr == $pr and
          (.kind | type == "string" and length > 0)
        )
      ] | sort_by(._comment_id)
    '
}

find_release() {
  printf '%s' "$1" | jq -ce \
    --arg author "$AUTHOR_IDENTITY" --arg queue "$QUEUE_ID" \
    --arg entry "$ENTRY_ID" --arg head "$PR_HEAD" \
    --arg base_ref "$DEFAULT_BRANCH" '
      [ .[] | select(
          ._comment_author == $author and .kind == "queue-released" and
          .queue_id == $queue and .entry_id == $entry and
          .target_head == $head and .base_ref == $base_ref
        ) ] as $matches |
      select(($matches | length) == 1) |
      $matches[0] |
      select(
        (.generation | type == "string" and length > 0) and
        (.captured_base | type == "string" and test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$")) and
        (.created_at | type == "string" and
          test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
        (._comment_id | type == "number" and . > 0 and floor == .)
      )
    '
}

validate_lineage() {
  local markers="$1" release="$2"
  printf '%s' "$markers" | jq -e --argjson release "$release" \
    --arg author "$AUTHOR_IDENTITY" --arg bot "github-actions[bot]" \
    --arg queue "$QUEUE_ID" --arg entry "$ENTRY_ID" \
    --arg head "$PR_HEAD" --arg base_ref "$DEFAULT_BRANCH" \
    --arg merge_method "$QUEUE_MERGE_METHOD" '
      $release.generation as $generation |
      [ .[] | select(
          ._comment_author == $author and .kind == "intent" and
          .generation == $generation
        ) ] as $intents |
      [ .[] | select(
          ._comment_author == $author and .kind == "queue-claim" and
          .generation == $generation
        ) ] as $claims |
      [ .[] | select(
          ._comment_author == $author and .kind == "queue-released" and
          .generation == $generation
        ) ] as $releases |
      [ .[] | select(
          .generation == $generation and
          ((._comment_author == $author and .kind == "terminal") or
           (._comment_author == $bot and .kind == "protective-revocation"))
        ) ] as $revocations |
      [ .[] | select(._comment_author == $author and .kind == "intent") ] as $all_intents |
      ($intents | length) == 1 and ($claims | length) == 1 and
      ($releases | length) == 1 and ($revocations | length) == 0 and
      ($intents[0] |
        .original_head == $head and .base_ref == $base_ref and
        .captured_base == $release.captured_base and
        .pr_author == $author and .enabled_by == $author and
        (.source_auto_merge_event_id | type == "string" and length > 0) and
        (.source_auto_merge_event_created_at | type == "string" and
          test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
        .enabled_at == .source_auto_merge_event_created_at and
        .merge_method == $merge_method and
        ((.commit_headline // "") == "") and
        ((.commit_body // "") == "")) and
      ($claims[0] |
        .queue_id == $queue and .target_head == $head and
        .base_ref == $base_ref and
        .captured_base == $release.captured_base) and
      ($releases[0] |
        .queue_id == $queue and .entry_id == $entry and
        .target_head == $head and .base_ref == $base_ref and
        .captured_base == $release.captured_base) and
      $intents[0]._comment_id < $claims[0]._comment_id and
      $claims[0]._comment_id < $releases[0]._comment_id and
      ([ $all_intents[]._comment_id ] | max) == $intents[0]._comment_id
    ' >/dev/null 2>&1
}

wait_started=$(date -u '+%s') || infra "could not read the clock"
while :; do
  comments=$(fetch_comments) || infra "could not read the complete PR marker history"
  markers=$(decode_markers "$comments") || infra "could not decode marker history"
  if release=$(find_release "$markers"); then
    break
  fi
  now=$(date -u '+%s') || infra "could not read the clock"
  [ $((now - wait_started)) -lt "$RELEASE_WAIT_SECONDS" ] \
    || die "no unique author-authored queue-released marker appeared for entry $ENTRY_ID within ${RELEASE_WAIT_SECONDS}s"
  sleep "$RELEASE_POLL_SECONDS"
done
validate_lineage "$markers" "$release" \
  || die "queue release is not backed by one intact intent/claim lineage"
CAPTURED_BASE=$(printf '%s' "$release" | jq -r '.captured_base')
SOURCE_AUTO_EVENT=$(printf '%s' "$markers" | jq -cer \
  --arg generation "$(printf '%s' "$release" | jq -r '.generation')" \
  --arg author "$AUTHOR_IDENTITY" '
    [ .[] | select(
        .kind == "intent" and .generation == $generation and
        ._comment_author == $author
      ) ] |
    select(length == 1) | .[0] | {
      id: .source_auto_merge_event_id,
      created_at: .source_auto_merge_event_created_at
    }
  ') || infra "released generation has no trustworthy source auto-merge event"
SOURCE_AUTO_EVENT_ID=$(printf '%s' "$SOURCE_AUTO_EVENT" | jq -r '.id')
SOURCE_AUTO_EVENT_AT=$(printf '%s' "$SOURCE_AUTO_EVENT" | jq -r '.created_at')

validate_generation_timeline() {
  printf '%s' "$1" | jq -e \
    --arg repo "$REPO" --arg pr_id "$PR_ID" --argjson pr "$PR_NUMBER" \
    --arg source_id "$SOURCE_AUTO_EVENT_ID" \
    --arg source_at "$SOURCE_AUTO_EVENT_AT" --arg author "$AUTHOR_IDENTITY" '
    def timestamp:
      type == "string" and
      test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
    def blocking_label:
      . == "human-hold" or
      . == "needs-external-review" or
      . == "needs-human-review" or
      . == "policy-violation";
    type == "object" and .repository == $repo and
    .pr_id == $pr_id and .pr_number == $pr and
    .total_count == (.items | length) and .has_next == false and
    ([.items[].id] | length) == ([.items[].id] | unique | length) and
    all(.items[];
      (.id | type == "string" and length > 0) and
      (.created_at | timestamp) and
      if .kind == "labeled" then
        (.label | type == "string" and length > 0) and
        (.actor | type == "string")
      elif .kind == "auto_merge_enabled" then
        (.enabler | type == "string" and length > 0) and
        (.actor | type == "string")
      else false end) and
    ([ .items[] | select(.id == $source_id) ] | length) == 1 and
    ([ .items[] | select(
        .kind == "auto_merge_enabled" and .id == $source_id and
        .created_at == $source_at and .enabler == $author
      ) ] | length) == 1 and
    ((.items | map(.id) | index($source_id)) as $source_index |
      $source_index != null and
      all(.items | to_entries[];
        if .key > $source_index then
          ((.value.kind == "labeled" and
            (.value.label | blocking_label)) or
           (.value.kind == "auto_merge_enabled" and
            .value.id != $source_id)) | not
        else true end))
  ' >/dev/null 2>&1
}

generation_timeline=$(read_generation_timeline) \
  || infra "could not read the complete generation timeline"
validate_generation_timeline "$generation_timeline" \
  || die "a blocking label or different auto-merge event superseded the released source arm"

# The captured base is the authorization lineage's origin, not an equality
# CAS. GitHub must prove the live queue entry was built from that lineage and
# the merge-group base was in turn built from the live entry base. This lets
# the queue rebuild on routine main movement without accepting an unrelated
# entry or requiring a fresh arm.
require_ancestor() {
  local ancestor="$1" descendant="$2" relationship="$3" compare
  compare=$(gh api "repos/$REPO/compare/$ancestor...$descendant") \
    || infra "could not compare $relationship"
  printf '%s' "$compare" | jq -e --arg ancestor "$ancestor" '
  (.status == "identical" or .status == "ahead") and
  .base_commit.sha == $ancestor and .merge_base_commit.sha == $ancestor
' >/dev/null 2>&1 || die "$relationship is not an intact ancestor lineage"
}
require_ancestor "$CAPTURED_BASE" "$ENTRY_BASE" \
  "captured base to queue entry base"
require_ancestor "$ENTRY_BASE" "$EVENT_BASE_SHA" \
  "queue entry base to event base"

read_pr_snapshot() {
  local core labels
  core=$(gh api "repos/$REPO/pulls/$PR_NUMBER") || return 1
  labels=$(fetch_labels) || return 1
  jq -cn --argjson pr "$core" --argjson labels "$labels" '
    {
      state: $pr.state, draft: $pr.draft, head: $pr.head.sha,
      head_repository: $pr.head.repo.full_name, base_ref: $pr.base.ref,
      base_sha: $pr.base.sha, default_branch: $pr.base.repo.default_branch,
      author: $pr.user.login, body: ($pr.body // ""),
      auto_merge: $pr.auto_merge,
      labels: [$labels[].name]
    }
  '
}

validate_pr_snapshot() {
  local blockers
  printf '%s' "$1" | jq -e \
    --arg repo "$REPO" --arg head "$PR_HEAD" --arg base "$EVENT_BASE_SHA" \
    --arg branch "$DEFAULT_BRANCH" --arg author "$AUTHOR_IDENTITY" '
      .state == "open" and .draft == false and .head == $head and
      .head_repository == $repo and .base_ref == $branch and
      .base_sha == $base and .default_branch == $branch and
      .author == $author and (.body | type == "string") and
      .auto_merge == null and (.labels | type == "array") and
      all(.labels[]; type == "string" and length > 0)
    ' >/dev/null 2>&1 || return 1
  blockers=$(printf '%s' "$1" | jq -r '.labels[]' | mergepath_blocking_labels_csv)
  [ -z "$blockers" ] || return 1
}

pr_before=$(read_pr_snapshot) || infra "could not read the complete PR snapshot"
validate_pr_snapshot "$pr_before" \
  || die "PR identity, base, native arm, or blocking-label state is not queue-safe"
printf '%s\n' "$(printf '%s' "$pr_before" | jq -r .body)" \
  | "$ROOT/scripts/validate-pr-body.sh" --self-review-only \
  || die "PR body no longer satisfies Self-Review Required"

run_predicate() {
  local label="$1"
  shift
  echo "merge-group-required-checks: evaluating $label"
  "$@" || die "$label did not clear on the released PR head"
}

run_predicate "complete feedback accounting" \
  "$ROOT/scripts/review-feedback-accounting.sh" "$PR_NUMBER" "$REPO"
run_predicate "zero unresolved review conversations" \
  "$ROOT/scripts/resolve-pr-threads.sh" "$PR_NUMBER" --repo "$REPO" --list
run_predicate "CodeRabbit blocking findings" \
  env REQUIRE_REVIEW_SUMMARY=true \
    "$ROOT/scripts/coderabbit-severity-gate.sh" "$PR_NUMBER" "$REPO"
run_predicate "Codex required-tier findings" \
  env CODEX_P1_EXPECTED_HEAD_SHA="$PR_HEAD" \
    "$ROOT/scripts/codex-p1-gate.sh" "$PR_NUMBER" "$REPO"
run_predicate "merge clearance" \
  env MERGE_CLEARANCE_EXPECTED_HEAD_SHA="$PR_HEAD" \
    MERGE_CLEARANCE_EXPECTED_BASE_REF="$DEFAULT_BRANCH" \
    MERGE_CLEARANCE_EXPECTED_BASE_SHA="$EVENT_BASE_SHA" \
    MERGE_CLEARANCE_MATERIALIZE_DEFAULT_POLICY=true \
    "$ROOT/scripts/merge-clearance-gate.sh" "$PR_NUMBER" "$REPO"
run_predicate "approval independence" \
  "$ROOT/scripts/workflow/approval-independence-check.sh" \
    --repo "$REPO" --pr "$PR_NUMBER" --head "$PR_HEAD" \
    --base-ref "$DEFAULT_BRANCH" --base-sha "$EVENT_BASE_SHA" \
    --merge-login "$AUTHOR_IDENTITY"

final_queue=$(read_queue_snapshot) || infra "could not re-read the live merge queue"
validate_queue_snapshot "$final_queue" || die "queue topology or live main changed during evaluation"
[ "$(queue_signature "$final_queue")" = "$(queue_signature "$initial_queue")" ] \
  || die "queue entry, topology, or live main changed during evaluation"
final_protection=$(mergepath_merge_queue_read_topology "$REPO" "$DEFAULT_BRANCH") \
  || infra "could not re-read the complete merge-queue protection topology"
mergepath_merge_queue_validate_topology "$final_protection" \
  "$REPO" "$DEFAULT_BRANCH" "$AUTHOR_IDENTITY" "$EVENT_BASE_SHA" \
  "$QUEUE_ID" "$QUEUE_CONFIG" \
  || die "merge-queue protection topology became unsafe during evaluation"
[ "$(mergepath_merge_queue_topology_signature "$final_protection")" = \
  "$(mergepath_merge_queue_topology_signature "$initial_protection")" ] \
  || die "merge-queue protection topology changed during evaluation"
pr_after=$(read_pr_snapshot) || infra "could not re-read the complete PR snapshot"
validate_pr_snapshot "$pr_after" || die "PR state became unsafe during evaluation"
[ "$(printf '%s' "$pr_after" | jq -cS .)" = "$(printf '%s' "$pr_before" | jq -cS .)" ] \
  || die "mutable PR metadata changed during evaluation"
comments=$(fetch_comments) || infra "could not re-read the complete PR marker history"
markers=$(decode_markers "$comments") || infra "could not decode final marker history"
final_release=$(find_release "$markers") || die "released queue marker disappeared or became ambiguous"
[ "$(printf '%s' "$final_release" | jq -cS .)" = "$(printf '%s' "$release" | jq -cS .)" ] \
  || die "released queue marker changed during evaluation"
validate_lineage "$markers" "$final_release" \
  || die "intent lineage was revoked or superseded during evaluation"
generation_timeline=$(read_generation_timeline) \
  || infra "could not re-read the complete generation timeline"
validate_generation_timeline "$generation_timeline" \
  || die "a blocking label or different auto-merge event superseded the released source arm during evaluation"
final_group_ref=$(read_group_ref) || infra "could not re-read the live merge-group ref"
validate_group_ref "$final_group_ref" \
  || die "live merge-group ref changed during evaluation"
[ "$(printf '%s' "$final_group_ref" | jq -cS .)" = \
  "$(printf '%s' "$initial_group_ref" | jq -cS .)" ] \
  || die "live merge-group ref changed during evaluation"

echo "merge-group-required-checks: PASS — $REPO#$PR_NUMBER entry $ENTRY_ID released generation $(printf '%s' "$release" | jq -r .generation) on merge group $EVENT_HEAD_SHA"

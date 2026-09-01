# shellcheck shell=bash
# Shared, read-only authorization evidence for native merge-queue entries.

MERGEPATH_MERGE_QUEUE_AUTH_SCHEMA="mergepath-merge-queue-authorization/v1"
MERGEPATH_MERGE_QUEUE_AUTH_RE='<!-- mergepath-merge-queue-authorization:v1 (?<payload>[A-Za-z0-9+/=]+) -->'
readonly MERGEPATH_MERGE_QUEUE_AUTH_SCHEMA MERGEPATH_MERGE_QUEUE_AUTH_RE

# GitHub puts label, native auto-merge, and queue-add events in one ordered
# connection. That connection is the only safe ordering source when GitHub's
# DateTime values share one-second precision.
# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
MERGEPATH_MERGE_QUEUE_AUTH_TIMELINE_QUERY='query($owner:String!,$name:String!,$number:Int!,$after:String){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      id number
      timelineItems(
        first:100,after:$after,
        itemTypes:[
          LABELED_EVENT,
          AUTO_MERGE_ENABLED_EVENT,
          AUTO_SQUASH_ENABLED_EVENT,
          AUTO_REBASE_ENABLED_EVENT,
          AUTO_MERGE_DISABLED_EVENT,
          PULL_REQUEST_COMMIT,
          HEAD_REF_DELETED_EVENT,
          HEAD_REF_FORCE_PUSHED_EVENT,
          HEAD_REF_RESTORED_EVENT,
          ADDED_TO_MERGE_QUEUE_EVENT
        ]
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
          ... on AutoSquashEnabledEvent{
            id createdAt actor{login} enabler{login}
          }
          ... on AutoRebaseEnabledEvent{
            id createdAt actor{login} enabler{login}
          }
          ... on AutoMergeDisabledEvent{
            id createdAt actor{login} disabler{login} reason reasonCode
          }
          ... on PullRequestCommit{
            id commit{oid}
          }
          ... on HeadRefForcePushedEvent{
            id createdAt actor{login} beforeCommit{oid} afterCommit{oid}
          }
          ... on HeadRefDeletedEvent{
            id createdAt actor{login} headRefName
          }
          ... on HeadRefRestoredEvent{
            id createdAt actor{login}
          }
          ... on AddedToMergeQueueEvent{
            id createdAt actor{login} enqueuer{login} mergeQueue{id}
          }
        }
      }
    }
  }
}'
readonly MERGEPATH_MERGE_QUEUE_AUTH_TIMELINE_QUERY

# mergepath_merge_queue_read_auth_timeline REPO PR_NUMBER
#
# Prints one complete, connection-ordered timeline snapshot. Every page must
# agree on repository/PR identity and pagination must terminate without cursor
# reuse. `totalCount` describes the unfiltered timeline while `nodes` reflects
# `itemTypes`, so their lengths are deliberately not compared; unique filtered
# node ids plus cursor exhaustion are the completeness boundary available here.
mergepath_merge_queue_read_auth_timeline() {
  [ "$#" -eq 2 ] || return 1
  local repo="$1" pr="$2" owner name raw page snapshot="" cursor=""
  local next_cursor has_next page_static snapshot_static
  local seen_cursors='[]' page_count=0
  local -a gh_args
  case "$repo" in */*) ;; *) return 1 ;; esac
  owner=${repo%%/*}
  name=${repo#*/}
  case "$owner:$name" in :*|*:|*:*/*) return 1 ;; esac
  case "$pr" in *[!0-9]*|'') return 1 ;; esac
  while :; do
    page_count=$((page_count + 1))
    [ "$page_count" -le 100 ] || return 1
    gh_args=(api graphql -f query="$MERGEPATH_MERGE_QUEUE_AUTH_TIMELINE_QUERY" \
      -f owner="$owner" -f name="$name" -F number="$pr")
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
            kind:"labeled",id,created_at:.createdAt,
            actor:(.actor.login // ""),label:.label.name
          } elif .__typename == "AutoMergeEnabledEvent" then {
            kind:"auto_merge_enabled",id,created_at:.createdAt,
            actor:(.actor.login // ""),enabler:(.enabler.login // ""),
            method:"MERGE"
          } elif .__typename == "AutoSquashEnabledEvent" then {
            kind:"auto_merge_enabled",id,created_at:.createdAt,
            actor:(.actor.login // ""),enabler:(.enabler.login // ""),
            method:"SQUASH"
          } elif .__typename == "AutoRebaseEnabledEvent" then {
            kind:"auto_merge_enabled",id,created_at:.createdAt,
            actor:(.actor.login // ""),enabler:(.enabler.login // ""),
            method:"REBASE"
          } elif .__typename == "AutoMergeDisabledEvent" then {
            kind:"auto_merge_disabled",id,created_at:.createdAt,
            actor:(.actor.login // ""),disabler:(.disabler.login // ""),
            reason:(.reason // ""),reason_code:(.reasonCode // "")
          } elif .__typename == "PullRequestCommit" then {
            kind:"head_commit",id,oid:(.commit.oid // "")
          } elif .__typename == "HeadRefForcePushedEvent" then {
            kind:"head_force_pushed",id,created_at:.createdAt,
            actor:(.actor.login // ""),before:(.beforeCommit.oid // ""),
            after:(.afterCommit.oid // "")
          } elif .__typename == "HeadRefDeletedEvent" then {
            kind:"head_deleted",id,created_at:.createdAt,
            actor:(.actor.login // ""),head_ref:(.headRefName // "")
          } elif .__typename == "HeadRefRestoredEvent" then {
            kind:"head_restored",id,created_at:.createdAt,
            actor:(.actor.login // "")
          } elif .__typename == "AddedToMergeQueueEvent" then {
            kind:"added_to_queue",id,created_at:.createdAt,
            actor:(.actor.login // ""),enqueuer:(.enqueuer.login // ""),
            queue_id:(.mergeQueue.id // "")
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
    select(.has_next == false) |
    select((.items | map(.id) | length) == (.items | map(.id) | unique | length)) |
    del(.end_cursor)
  '
}

# mergepath_merge_queue_decode_authorizations COMMENTS_JSON
#
# Malformed/foreign envelopes are ignored. GitHub comment metadata is applied
# after the decoded payload so payload fields cannot spoof the author or id.
mergepath_merge_queue_decode_authorizations() {
  [ "$#" -eq 1 ] || return 1
  printf '%s' "$1" | jq -ce \
    --arg schema "$MERGEPATH_MERGE_QUEUE_AUTH_SCHEMA" \
    --arg marker_re "$MERGEPATH_MERGE_QUEUE_AUTH_RE" '
      select(type == "array") |
      [ .[] as $comment |
        select($comment | type == "object") |
        try (
          (($comment.body // "") | capture($marker_re).payload | @base64d | fromjson)
          + {
              _comment_id:$comment.id,
              _comment_url:($comment.html_url // ""),
              _comment_created_at:($comment.created_at // ""),
              _comment_author:($comment.user.login // "")
            }
        ) catch empty |
        select(type == "object" and .schema == $schema)
      ] | sort_by(._comment_id)
    '
}

# mergepath_merge_queue_select_source_auto_event TIMELINE REPO PR ENABLED_AT
#   AUTHOR MERGE_METHOD
#
# Chooses the latest same-second event because connection order, not timestamp,
# distinguishes repeated native arm actions. It must also be the final arm and
# have no later blocking-label event at the time authorization is recorded.
mergepath_merge_queue_select_source_auto_event() {
  [ "$#" -eq 6 ] || return 1
  local timeline="$1" repo="$2" pr="$3" enabled_at="$4" author="$5"
  local merge_method="$6"
  jq -ecn --argjson timeline "$timeline" --arg repo "$repo" \
    --argjson pr "$pr" --arg enabled_at "$enabled_at" --arg author "$author" \
    --arg method "$merge_method" '
      def blocking_label:
        . == "human-hold" or . == "needs-external-review" or
        . == "needs-human-review" or . == "policy-violation";
      select($timeline.repository == $repo and $timeline.pr_number == $pr and
        $timeline.has_next == false and
        ($timeline.items | type == "array")) |
      [$timeline.items | to_entries[] | select(
        .value.kind == "auto_merge_enabled" and
        .value.created_at == $enabled_at and .value.enabler == $author and
        .value.method == $method
      )] as $matches |
      select(($matches | length) > 0) |
      $matches[-1] as $source |
      select(all($timeline.items | to_entries[];
        if .key > $source.key then
          (((.value.kind == "labeled" and (.value.label | blocking_label)) or
            .value.kind == "auto_merge_enabled" or
            .value.kind == "auto_merge_disabled" or
            .value.kind == "head_commit" or
            .value.kind == "head_force_pushed" or
            .value.kind == "head_deleted" or
            .value.kind == "head_restored") | not)
        else true end)) |
      {
        id:$source.value.id,
        created_at:$source.value.created_at,
        merge_method:$source.value.method,
        index:$source.key
      }
    '
}

# mergepath_merge_queue_select_authorization MARKERS TIMELINE REPO PR HEAD
#   BASE_REF AUTHOR QUEUE_ID ENTRY_ENQUEUED_AT ACTIVATED_AT QUEUE_METHOD
#
# Prints the exact current authorization. A direct queue action is accepted
# when no native arm event precedes it or the latest preceding arm event is a
# disable. If the latest arm state is enabled, that exact event needs one
# exact-head author marker. Any later blocking label invalidates either path
# even if that label was later removed.
mergepath_merge_queue_select_authorization() {
  [ "$#" -eq 11 ] || return 1
  local markers="$1" timeline="$2" repo="$3" pr="$4" head="$5"
  local base_ref="$6" author="$7" queue_id="$8" enqueued_at="$9"
  local activated_at="${10}"
  local queue_method="${11}"
  jq -ecn --argjson markers "$markers" --argjson timeline "$timeline" \
    --arg repo "$repo" --argjson pr "$pr" --arg head "$head" \
    --arg base_ref "$base_ref" --arg author "$author" \
    --arg queue "$queue_id" --arg enqueued_at "$enqueued_at" \
    --arg activated_at "$activated_at" --arg queue_method "$queue_method" '
      def timestamp:
        type == "string" and
        test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
      def blocking_label:
        . == "human-hold" or . == "needs-external-review" or
        . == "needs-human-review" or . == "policy-violation";
      select(($activated_at | timestamp) and ($enqueued_at | timestamp)) |
      select(($enqueued_at | fromdateiso8601) >= ($activated_at | fromdateiso8601)) |
      select($timeline.repository == $repo and $timeline.pr_number == $pr and
        $timeline.has_next == false and
        ($timeline.items | type == "array")) |
      $timeline.items as $items |
      [range(0; $items | length) as $i |
        select($items[$i].kind == "added_to_queue" and
          $items[$i].created_at == $enqueued_at and
          $items[$i].enqueuer == $author and
          $items[$i].queue_id == $queue) | $i] as $added_indexes |
      select(($added_indexes | length) == 1) |
      $added_indexes[0] as $added_index |
      select((["MERGE","SQUASH","REBASE"] | index($queue_method)) != null) |
      [$items | to_entries[] |
        select(.key <= $added_index and
          (.value.kind == "auto_merge_enabled" or
           .value.kind == "auto_merge_disabled"))] as $arm_events |
      if ($arm_events | length) == 0 or
          $arm_events[-1].value.kind == "auto_merge_disabled" then
        # A direct queue authorization must be a fresh action actually
        # performed by the governing author. `enqueuer` alone can retain the
        # original owner across a system replay after an ejection.
        select($items[$added_index].actor == $author) |
        select(all($items | to_entries[];
          if .key > $added_index then
            (((.value.kind == "labeled" and (.value.label | blocking_label)) or
              .value.kind == "auto_merge_enabled" or
              .value.kind == "auto_merge_disabled" or
              .value.kind == "head_commit" or
              .value.kind == "head_force_pushed" or
              .value.kind == "head_deleted" or
              .value.kind == "head_restored" or
              .value.kind == "added_to_queue") | not)
          else true end)) |
        {
          kind:"direct-queue",
          source_event_id:$items[$added_index].id,
          source_event_created_at:$items[$added_index].created_at,
          authorized_base:null,
          merge_method:$queue_method
        }
      else
        $arm_events[-1] as $source |
        select($source.value.kind == "auto_merge_enabled") |
        select(($source.value.created_at | fromdateiso8601) >=
          ($activated_at | fromdateiso8601)) |
        select($source.value.method == $queue_method) |
        [$markers[] | select(
          ._comment_author == $author and .kind == "auto-merge-authorization" and
          .repository == $repo and .pr == $pr and .head == $head and
          .base_ref == $base_ref and .enabled_by == $author and
          .merge_method == $source.value.method and
          .source_event_id == $source.value.id and
          .source_event_created_at == $source.value.created_at and
          (.authorized_base | type == "string" and
            test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$"))
        )] as $matches |
        select(($matches | length) == 1) |
        select(all($items | to_entries[];
          if .key > $source.key and .key < $added_index then
            (((.value.kind == "labeled" and (.value.label | blocking_label)) or
              .value.kind == "auto_merge_enabled" or
              .value.kind == "auto_merge_disabled" or
              .value.kind == "head_commit" or
              .value.kind == "head_force_pushed" or
              .value.kind == "head_deleted" or
              .value.kind == "head_restored" or
              .value.kind == "added_to_queue") | not)
          elif .key > $added_index then
            (((.value.kind == "labeled" and (.value.label | blocking_label)) or
              .value.kind == "auto_merge_enabled" or
              .value.kind == "auto_merge_disabled" or
              .value.kind == "head_commit" or
              .value.kind == "head_force_pushed" or
              .value.kind == "head_deleted" or
              .value.kind == "head_restored" or
              .value.kind == "added_to_queue") | not)
          else true end)) |
        $matches[0] | {
          kind:"auto-merge",
          source_event_id,
          source_event_created_at,
          authorized_base,
          merge_method,
          marker_comment_id:._comment_id,
          marker_comment_url:._comment_url
        }
      end
    '
}

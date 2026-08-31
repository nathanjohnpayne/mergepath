#!/usr/bin/env bash
# Convert one governing-author native auto-merge arm into one queue enrollment.

set -euo pipefail

ROOT="${MERGEPATH_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
MARKER_ENVELOPE_LIB="$ROOT/scripts/lib/armed-base-marker-envelope.sh"

usage() {
  cat >&2 <<'EOF'
usage:
  armed-base-freshness.sh --reconcile PR [owner/repo]
  armed-base-freshness.sh --status PR [owner/repo]
  armed-base-freshness.sh --claim-queue PR GENERATION HEAD QUEUE_ID [owner/repo]
  armed-base-freshness.sh --release-queue PR GENERATION HEAD QUEUE_ID ENTRY_ID [owner/repo]
  armed-base-freshness.sh --protective-revoke PR GENERATION REASON [owner/repo]
  armed-base-freshness.sh --protective-revoke-label PR GENERATION LABEL [owner/repo]
  armed-base-freshness.sh --terminal PR GENERATION REASON [owner/repo]
EOF
  exit 2
}

MODE="${1:-}"
case "$MODE" in
  --reconcile|--status)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage
    PR_NUMBER="$2"
    REPO="${3:-${GITHUB_REPOSITORY:-}}"
    ;;
  --claim-queue)
    [ "$#" -ge 5 ] && [ "$#" -le 6 ] || usage
    PR_NUMBER="$2"
    REQUESTED_GENERATION="$3"
    REQUESTED_HEAD="$4"
    REQUESTED_QUEUE_ID="$5"
    REPO="${6:-${GITHUB_REPOSITORY:-}}"
    ;;
  --release-queue)
    [ "$#" -ge 6 ] && [ "$#" -le 7 ] || usage
    PR_NUMBER="$2"
    REQUESTED_GENERATION="$3"
    REQUESTED_HEAD="$4"
    REQUESTED_QUEUE_ID="$5"
    REQUESTED_ENTRY_ID="$6"
    REPO="${7:-${GITHUB_REPOSITORY:-}}"
    ;;
  --protective-revoke)
    [ "$#" -ge 4 ] && [ "$#" -le 5 ] || usage
    PR_NUMBER="$2"
    REQUESTED_GENERATION="$3"
    TERMINAL_REASON="$4"
    REPO="${5:-${GITHUB_REPOSITORY:-}}"
    ;;
  --protective-revoke-label)
    [ "$#" -ge 4 ] && [ "$#" -le 5 ] || usage
    PR_NUMBER="$2"
    REQUESTED_GENERATION="$3"
    REQUESTED_LABEL="$4"
    REPO="${5:-${GITHUB_REPOSITORY:-}}"
    ;;
  --terminal)
    [ "$#" -ge 4 ] && [ "$#" -le 5 ] || usage
    PR_NUMBER="$2"
    REQUESTED_GENERATION="$3"
    TERMINAL_REASON="$4"
    REPO="${5:-${GITHUB_REPOSITORY:-}}"
    ;;
  *) usage ;;
esac

case "$PR_NUMBER" in *[!0-9]*|'') usage ;; esac
if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || usage
fi
case "$REPO" in */*) ;; *) usage ;; esac
REPO_OWNER=${REPO%%/*}
REPO_NAME=${REPO#*/}
case "$REPO_NAME" in */*|'') usage ;; esac

command -v gh >/dev/null 2>&1 || { echo "armed-base-freshness: gh is required" >&2; exit 3; }
command -v jq >/dev/null 2>&1 || { echo "armed-base-freshness: jq is required" >&2; exit 3; }
[ -n "${GH_TOKEN:-}" ] || { echo "armed-base-freshness: GH_TOKEN is required" >&2; exit 3; }
[ -r "$MARKER_ENVELOPE_LIB" ] || { echo "armed-base-freshness: marker envelope decoder is required" >&2; exit 3; }
# shellcheck source=../lib/armed-base-marker-envelope.sh
. "$MARKER_ENVELOPE_LIB"
MARKER_SCHEMA="$MERGEPATH_ARMED_BASE_MARKER_SCHEMA"
readonly MARKER_SCHEMA

CURRENT_LOGIN=""
ENSURE_MARKER_ACQUIRED=0

die() {
  echo "armed-base-freshness: ERROR: $*" >&2
  exit 3
}

now_utc() {
  date -u '+%Y-%m-%dT%H:%M:%SZ'
}

sha256_text() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 | awk '{print $NF}'
  else
    return 1
  fi
}

base64_one_line() { base64 | tr -d '\r\n'; }
urlencode() { printf '%s' "$1" | jq -sRr @uri; }

current_login() {
  if [ -z "$CURRENT_LOGIN" ]; then
    CURRENT_LOGIN=$(gh api user --jq .login 2>/dev/null) || return 1
    [ -n "$CURRENT_LOGIN" ] || return 1
  fi
  printf '%s' "$CURRENT_LOGIN"
}

read_pr_core() {
  local out
  out=$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){id nameWithOwner defaultBranchRef{name} pullRequest(number:$number){id number state isDraft url headRefOid headRefName baseRefName stack{id} headRepository{id nameWithOwner} author{login} mergeable mergeStateStatus mergeQueueEntry{id headCommit{oid} mergeQueue{id}} autoMergeRequest{enabledAt enabledBy{login} mergeMethod commitHeadline commitBody}}}}' \
    -f owner="$REPO_OWNER" -f name="$REPO_NAME" -F number="$PR_NUMBER") || return 1
  printf '%s' "$out" | jq -ce '
    .data.repository as $repo | $repo.pullRequest as $pr |
    select($repo != null and $pr != null) |
    {
      repo_id:$repo.id,repository:$repo.nameWithOwner,
      default_branch:($repo.defaultBranchRef.name // ""),
      pr_id:$pr.id,pr:$pr.number,state:$pr.state,draft:$pr.isDraft,url:$pr.url,
      head:$pr.headRefOid,head_ref:($pr.headRefName // ""),
      head_repo_id:($pr.headRepository.id // ""),
      head_repository:($pr.headRepository.nameWithOwner // ""),
      base_ref:$pr.baseRefName,stack_id:($pr.stack.id // ""),
      author:($pr.author.login // ""),mergeable:($pr.mergeable // "UNKNOWN"),
      merge_state:($pr.mergeStateStatus // "UNKNOWN"),auto_merge:$pr.autoMergeRequest,
      queue_entry:(if $pr.mergeQueueEntry == null then null else {
        id:$pr.mergeQueueEntry.id,head:($pr.mergeQueueEntry.headCommit.oid // ""),
        queue_id:($pr.mergeQueueEntry.mergeQueue.id // "")
      } end)
    }
  '
}

read_pr() {
  local core raw labels
  core=$(read_pr_core) || return 1
  raw=$(gh api --paginate "repos/$REPO/issues/$PR_NUMBER/labels?per_page=100" 2>/dev/null) || return 1
  labels=$(printf '%s' "$raw" | jq -cse '
    (add // []) as $labels | select($labels | type == "array") |
    select(all($labels[]?; .name | type == "string" and length > 0)) |
    [$labels[].name]
  ') || return 1
  printf '%s' "$core" | jq -ce --argjson labels "$labels" '. + {labels:$labels}'
}

valid_pr() {
  printf '%s' "$1" | jq -e '
    type == "object" and
    (.repo_id | type == "string" and length > 0) and
    (.repository | type == "string" and length > 0) and
    (.default_branch | type == "string" and length > 0) and
    (.pr_id | type == "string" and length > 0) and (.pr | type == "number") and
    (.state | type == "string" and length > 0) and (.draft | type == "boolean") and
    (.url | type == "string" and length > 0) and
    (.head | type == "string" and length > 0) and
    (.head_ref | type == "string" and length > 0) and
    (.head_repo_id | type == "string" and length > 0) and
    (.head_repository | type == "string" and length > 0) and
    (.base_ref | type == "string" and length > 0) and (.stack_id | type == "string") and
    (.author | type == "string" and length > 0) and
    (.mergeable == "MERGEABLE" or .mergeable == "CONFLICTING" or .mergeable == "UNKNOWN") and
    (.merge_state == "BEHIND" or .merge_state == "BLOCKED" or
      .merge_state == "CLEAN" or .merge_state == "DIRTY" or
      .merge_state == "DRAFT" or .merge_state == "HAS_HOOKS" or
      .merge_state == "UNKNOWN" or .merge_state == "UNSTABLE") and
    (.labels | type == "array") and all(.labels[]?; type == "string" and length > 0) and
    ((.auto_merge == null) or
      ((.auto_merge.enabledAt | type == "string" and length > 0) and
       (.auto_merge.enabledBy.login | type == "string" and length > 0) and
       (.auto_merge.mergeMethod == "MERGE" or .auto_merge.mergeMethod == "SQUASH" or .auto_merge.mergeMethod == "REBASE") and
       ((.auto_merge.commitHeadline == null) or (.auto_merge.commitHeadline | type == "string")) and
       ((.auto_merge.commitBody == null) or (.auto_merge.commitBody | type == "string")))) and
    ((.queue_entry == null) or
      ((.queue_entry.id | type == "string" and length > 0) and
       (.queue_entry.head | type == "string" and length > 0) and
       (.queue_entry.queue_id | type == "string" and length > 0)))
  ' >/dev/null 2>&1
}

same_repository() {
  printf '%s' "$1" | jq -e --arg repo "$REPO" '
    (.repository | ascii_downcase) == ($repo | ascii_downcase) and
    (.head_repository | ascii_downcase) == ($repo | ascii_downcase) and
    .head_repo_id == .repo_id
  ' >/dev/null 2>&1
}

fetch_live_base() {
  local encoded
  encoded=$(urlencode "$1") || return 1
  gh api "repos/$REPO/branches/$encoded" --jq '.commit.sha' 2>/dev/null
}

base_contains_capture() {
  local captured="$1" live="$2" state
  [ "$captured" = "$live" ] && return 0
  state=$(gh api "repos/$REPO/compare/$captured...$live" --jq .status 2>/dev/null) || return 1
  [ "$state" = "ahead" ]
}

governing_author() {
  local pr_json="$1" live_base="$2" policy policy_rc author
  # shellcheck source=../lib/review-policy-scalar.sh
  . "$ROOT/scripts/lib/review-policy-scalar.sh"
  set +e
  policy=$(bash "$ROOT/scripts/workflow/resolve_base_policy.sh" \
    --repo "$REPO" --base-ref "$(printf '%s' "$pr_json" | jq -r .base_ref)" \
    --base-sha "$live_base" --default-branch "$(printf '%s' "$pr_json" | jq -r .default_branch)" \
    --materialize-default)
  policy_rc=$?
  set -e
  [ "$policy_rc" -eq 0 ] && [ -f "$policy" ] || return 1
  author=$(review_policy_scalar "$policy" author_identity)
  if [ "$policy" != "$ROOT/.github/review-policy.yml" ]; then rm -f "$policy"; fi
  [ -n "$author" ] || return 1
  printf '%s' "$author"
}

verify_author_and_policy() {
  local pr_json="$1" live_base="$2" expected login
  expected=$(governing_author "$pr_json" "$live_base") || return 1
  login=$(current_login) || return 1
  [ "$login" = "$expected" ] || return 1
  [ "$(printf '%s' "$pr_json" | jq -r .author)" = "$expected" ] || return 1
  if printf '%s' "$pr_json" | jq -e '.auto_merge != null' >/dev/null 2>&1; then
    [ "$(printf '%s' "$pr_json" | jq -r .auto_merge.enabledBy.login)" = "$expected" ] || return 1
  fi
}

blocking_labels() {
  local pr_json="$1"
  # shellcheck source=../lib/blocking-labels.sh
  . "$ROOT/scripts/lib/blocking-labels.sh"
  printf '%s' "$pr_json" | jq -r '.labels[]' | mergepath_blocking_labels_csv
}

fetch_markers() {
  local raw comments decoded
  raw=$(gh api --paginate "repos/$REPO/issues/$PR_NUMBER/comments?per_page=100" 2>/dev/null) || return 1
  comments=$(printf '%s' "$raw" | jq -cs 'add // []') || return 1
  decoded=$(mergepath_armed_base_marker_decode_comments "$comments") || return 1
  printf '%s' "$decoded" | jq -ce --arg repo "$REPO" --argjson pr "$PR_NUMBER" '
    [ .[] |
      select(.repository == $repo and .pr == $pr and
        (.generation | type == "string" and length > 0) and
        (.kind | IN("intent","arm-retract-claim","arm-retracted","queue-claim","queue-released","protective-revocation","terminal")))
    ]
  '
}

fetch_terminal_timeline_events() {
  local cursor="" raw page nodes='[]' has_next next_cursor page_count=0
  local query='query($owner:String!,$name:String!,$number:Int!,$after:String){repository(owner:$owner,name:$name){pullRequest(number:$number){timelineItems(first:100,after:$after,itemTypes:[LABELED_EVENT,AUTO_MERGE_ENABLED_EVENT]){pageInfo{hasNextPage endCursor} nodes{__typename ... on LabeledEvent{id createdAt label{name}} ... on AutoMergeEnabledEvent{id createdAt enabler{login}}}}}}}'
  local -a args
  while :; do
    page_count=$((page_count + 1)); [ "$page_count" -le 100 ] || return 1
    args=(-f query="$query" -f owner="$REPO_OWNER" -f name="$REPO_NAME" -F number="$PR_NUMBER")
    [ -z "$cursor" ] || args+=(-f after="$cursor")
    raw=$(gh api graphql "${args[@]}" 2>/dev/null) || return 1
    page=$(printf '%s' "$raw" | jq -ce '
      select((.errors // []) | length == 0) |
      .data.repository.pullRequest.timelineItems as $timeline |
      select($timeline | type == "object") |
      select(($timeline.nodes | type == "array") and
        ($timeline.pageInfo.hasNextPage | type == "boolean") and
        (($timeline.pageInfo.endCursor == null) or
          ($timeline.pageInfo.endCursor | type == "string" and length > 0))) |
      {
        has_next:$timeline.pageInfo.hasNextPage,
        end_cursor:$timeline.pageInfo.endCursor,
        events:[
          $timeline.nodes[] |
          if .__typename == "LabeledEvent" then
            select((.id | type == "string" and length > 0) and
              (.createdAt | type == "string" and length > 0) and
              (.label.name | type == "string" and length > 0)) |
            {kind:"labeled",id,created_at:.createdAt,label:.label.name}
          elif .__typename == "AutoMergeEnabledEvent" then
            select((.id | type == "string" and length > 0) and
              (.createdAt | type == "string" and length > 0) and
              (.enabler.login | type == "string" and length > 0)) |
            {kind:"auto-merge-enabled",id,created_at:.createdAt,enabler:.enabler.login}
          else error("unexpected timeline node") end
        ]
      }
    ') || return 1
    nodes=$(jq -cn --argjson prior "$nodes" \
      --argjson current "$(printf '%s' "$page" | jq -c .events)" \
      '$prior + $current') || return 1
    has_next=$(printf '%s' "$page" | jq -r .has_next)
    [ "$has_next" = "true" ] || break
    next_cursor=$(printf '%s' "$page" | jq -r '.end_cursor // ""')
    [ -n "$next_cursor" ] && [ "$next_cursor" != "$cursor" ] || return 1
    cursor="$next_cursor"
  done
  [ "$(printf '%s' "$nodes" | jq '[.[].id] | unique | length')" -eq \
    "$(printf '%s' "$nodes" | jq 'length')" ] || return 1
  printf '%s' "$nodes" | jq -ce .
}

source_auto_merge_event() {
  local pr_json="$1" events="$2" markers="$3" enabled_at enabler
  enabled_at=$(printf '%s' "$pr_json" | jq -r '.auto_merge.enabledAt // ""') || return 1
  enabler=$(printf '%s' "$pr_json" | jq -r '.auto_merge.enabledBy.login // ""') || return 1
  [ -n "$enabled_at" ] && [ -n "$enabler" ] || return 1
  printf '%s' "$events" | jq -ce --arg enabled_at "$enabled_at" \
    --arg enabler "$enabler" --argjson markers "$markers" '
    [$markers[] | select(.kind == "intent" and
      (._comment_author | type == "string" and length > 0) and
      ._comment_author == $enabler and
      ._comment_author == .pr_author and ._comment_author == .enabled_by) |
      (.source_auto_merge_event_id // empty)] as $used |
    [.[] | .id as $id | select(.kind == "auto-merge-enabled" and
      .created_at == $enabled_at and .enabler == $enabler and
      ($used | index($id) | not))] |
    select(length > 0) | last
  '
}

terminal_event_for_status() {
  local status="$1" events="$2"
  printf '%s' "$events" | jq -ce --argjson status "$status" '
    ($status.intent.source_auto_merge_event_id // "") as $source_id |
    select($source_id | type == "string" and length > 0) |
    (map(.id) | index($source_id)) as $source_index |
    select($source_index != null) |
    to_entries |
    [.[] | select(
      ((.key > $source_index and .value.kind == "labeled" and
        (.value.label == "needs-external-review" or .value.label == "needs-human-review" or
         .value.label == "policy-violation" or .value.label == "human-hold")) or
       (.value.kind == "auto-merge-enabled" and .key > $source_index))
    ) | .value] | first
  '
}

status_from_markers() {
  local markers="$1" expected_author="$2"
  printf '%s' "$markers" | jq -c --arg expected_author "$expected_author" '
    def author_marker($intent; $kind):
      ([.[] | select(.generation == $intent.generation and .kind == $kind and
        ._comment_author == $intent._comment_author)] |
        sort_by(._comment_id) | first // null);
    ([.[] | select(.kind == "intent" and
      ._comment_author == $expected_author and
      .pr_author == $expected_author and .enabled_by == $expected_author)] |
      sort_by(._comment_id) | last // null) as $intent |
    if $intent == null then {
      active:false,generation:null,targetHead:null,mergeMethod:null,
      commitHeadline:null,commitBody:null,mergeClaimed:false,queueClaimed:false,
      queueReleased:false,terminal:false,terminalMarker:null,sourceHead:null,
      baseRef:null,capturedBase:null,armRetractionClaim:null,armRetracted:null,
      updateClaim:null,updateObserved:null,mergeClaim:null,queueClaim:null,
      queueRelease:null,protectiveRevocation:null,intent:null
    } else
      author_marker($intent; "arm-retract-claim") as $arm_claim |
      author_marker($intent; "arm-retracted") as $arm_retracted |
      author_marker($intent; "queue-claim") as $queue_claim |
      author_marker($intent; "queue-released") as $queue_release |
      author_marker($intent; "terminal") as $terminal |
      ([.[] | select(.generation == $intent.generation and
        .kind == "protective-revocation" and ._comment_author == "github-actions[bot]")] | last // null) as $revocation |
      {
        active:($terminal == null and $revocation == null),generation:$intent.generation,
        targetHead:$intent.original_head,mergeMethod:$intent.merge_method,
        commitHeadline:($intent.commit_headline // ""),commitBody:($intent.commit_body // ""),
        mergeClaimed:false,queueClaimed:($queue_claim != null),queueReleased:($queue_release != null),
        terminal:($terminal != null or $revocation != null),terminalMarker:($terminal // $revocation),
        sourceHead:$intent.original_head,baseRef:$intent.base_ref,capturedBase:$intent.captured_base,
        armRetractionClaim:$arm_claim,armRetracted:$arm_retracted,
        updateClaim:null,updateObserved:null,mergeClaim:null,queueClaim:$queue_claim,
        queueRelease:$queue_release,protectiveRevocation:$revocation,intent:$intent,
        active_generation:(if $terminal == null and $revocation == null then $intent.generation else null end),
        target_head:$intent.original_head,method:$intent.merge_method,
        headline:($intent.commit_headline // ""),body:($intent.commit_body // ""),
        arm_retraction_claim:$arm_claim,arm_retracted:$arm_retracted,
        update_claim:null,update_observed:null,merge_claim:null,
        queue_claim:$queue_claim,queue_release:$queue_release,protective_revocation:$revocation
      }
    end
  '
}

governing_marker_author() {
  local pr_json="${1:-}" expected
  if [ -z "$pr_json" ]; then
    pr_json=$(read_pr) || return 1
    valid_pr "$pr_json" || return 1
  fi
  # Marker reads must remain available to the independent workflow-token
  # cleanup path even when base-policy materialization is unavailable. The
  # capture path separately proves that this same-repository PR author is the
  # exact-base governing author before it may append an intent. Filtering to
  # the live PR author therefore rejects foreign self-consistent marker sets
  # without turning policy availability into a prerequisite for disarming.
  expected=$(printf '%s' "$pr_json" | jq -er '.author | select(type == "string" and length > 0)') \
    || return 1
  [ -n "$expected" ] || return 1
  printf '%s' "$expected"
}

read_status() {
  local markers expected
  expected=$(governing_marker_author) || return 1
  markers=$(fetch_markers) || return 1
  status_from_markers "$markers" "$expected"
}

append_marker() {
  local payload="$1" visible="$2" encoded marker body posted id readback login
  encoded=$(printf '%s' "$payload" | base64_one_line) || return 1
  marker="<!-- mergepath-armed-base-freshness:v1 $encoded -->"
  body="$visible

$marker"
  login=$(current_login) || return 1
  posted=$(gh api "repos/$REPO/issues/$PR_NUMBER/comments" -X POST --raw-field "body=$body") || return 1 # NO_BARE_GH_WRITE_EXEMPT: append-only state uses the verified ambient identity and immutable-id readback
  id=$(printf '%s' "$posted" | jq -r '.id // ""') || return 1
  [ -n "$id" ] || return 1
  readback=$(gh api "repos/$REPO/issues/comments/$id") || return 1
  printf '%s' "$readback" | jq -e --arg login "$login" --arg body "$body" --argjson id "$id" '
    .id == $id and .user.login == $login and .body == $body
  ' >/dev/null 2>&1 || return 1
  printf '%s' "$payload" | jq -c --argjson id "$id" '. + {_comment_id:$id}'
}

payload_exists_once() {
  local payload="$1" markers login
  markers=$(fetch_markers) || return 2
  login=$(current_login) || return 2
  [ "$(printf '%s' "$markers" | jq --argjson payload "$payload" --arg login "$login" '
    [.[] | select(._comment_author == $login and
      (del(._comment_id,._comment_url,._comment_created_at,._comment_author) == $payload))] | length
  ')" -eq 1 ]
}

ensure_marker() {
  local payload="$1" visible="$2" markers count rc kind generation login
  local appended appended_id canonical canonical_id canonical_payload claim_kind=0
  ENSURE_MARKER_ACQUIRED=0
  kind=$(printf '%s' "$payload" | jq -r .kind) || return 1
  generation=$(printf '%s' "$payload" | jq -r .generation) || return 1
  case "$kind" in intent|arm-retract-claim|queue-claim) claim_kind=1 ;; esac
  login=$(current_login) || return 1
  markers=$(fetch_markers) || return 1
  count=$(printf '%s' "$markers" | jq --arg kind "$kind" --arg generation "$generation" --arg login "$login" '
    [.[] | select(.kind == $kind and .generation == $generation and ._comment_author == $login)] | length
  ') || return 1
  if [ "$count" -gt 0 ]; then
    canonical=$(printf '%s' "$markers" | jq -ce --arg kind "$kind" \
      --arg generation "$generation" --arg login "$login" '
        [.[] | select(.kind == $kind and .generation == $generation and
          ._comment_author == $login)] | sort_by(._comment_id) | first
      ') || return 1
    canonical_payload=$(printf '%s' "$canonical" | jq -c \
      'del(._comment_id,._comment_url,._comment_created_at,._comment_author)') || return 1
    [ "$canonical_payload" = "$(printf '%s' "$payload" | jq -c .)" ] || return 1
    [ "$claim_kind" -eq 0 ] || return 4
    return 0
  fi
  set +e
  appended=$(append_marker "$payload" "$visible")
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    appended_id=$(printf '%s' "$appended" | jq -r '._comment_id // ""') || return 1
    [ -n "$appended_id" ] || return 1
    markers=$(fetch_markers) || return 1
    canonical=$(printf '%s' "$markers" | jq -ce --arg kind "$kind" \
      --arg generation "$generation" --arg login "$login" '
        [.[] | select(.kind == $kind and .generation == $generation and
          ._comment_author == $login)] | sort_by(._comment_id) | first
      ') || return 1
    canonical_id=$(printf '%s' "$canonical" | jq -r ._comment_id) || return 1
    canonical_payload=$(printf '%s' "$canonical" | jq -c \
      'del(._comment_id,._comment_url,._comment_created_at,._comment_author)') || return 1
    [ "$canonical_payload" = "$(printf '%s' "$payload" | jq -c .)" ] || return 1
    [ "$canonical_id" = "$appended_id" ] || return 4
    ENSURE_MARKER_ACQUIRED=1
    return 0
  fi
  [ "$claim_kind" -eq 0 ] || return 1
  set +e; payload_exists_once "$payload"; rc=$?; set -e
  [ "$rc" -eq 0 ]
}

generation_for() {
  local pr_json="$1" live_base="$2" rearm_after="${3:-}" source_event_id="${4:-}"
  local canonical digest
  canonical=$(printf '%s' "$pr_json" | jq -cS --arg live_base "$live_base" \
    --arg rearm_after "$rearm_after" --arg source_event_id "$source_event_id" '
    {repo_id,pr_id,enabled_at:.auto_merge.enabledAt,enabled_by:.auto_merge.enabledBy.login,
     merge_method:.auto_merge.mergeMethod,original_head:.head,base_ref,
     captured_base:$live_base,rearm_after:$rearm_after,source_auto_merge_event_id:$source_event_id}
  ') || return 1
  digest=$(printf '%s' "$canonical" | sha256_text) || return 1
  printf 'abf-v1-%s' "$digest"
}

intent_payload() {
  local pr_json="$1" live_base="$2" generation="$3" lineage="$4" rearm_after="$5"
  local source_event="$6"
  printf '%s' "$pr_json" | jq -cS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg lineage "$lineage" --arg rearm_after "$rearm_after" --arg live_base "$live_base" \
    --arg source_event_id "$(printf '%s' "$source_event" | jq -r .id)" \
    --arg source_event_created "$(printf '%s' "$source_event" | jq -r .created_at)" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"intent",generation:$generation,arm_lineage:$lineage,
       rearm_after_comment_id:(if $rearm_after == "" then null else $rearm_after end),
       source_auto_merge_event_id:$source_event_id,
       source_auto_merge_event_created_at:$source_event_created,
       repository,repo_id,pr,pr_id,pr_author:.author,enabled_at:.auto_merge.enabledAt,
       enabled_by:.auto_merge.enabledBy.login,merge_method:.auto_merge.mergeMethod,
       commit_headline:.auto_merge.commitHeadline,commit_body:.auto_merge.commitBody,
       original_head:.head,base_ref,captured_base:$live_base,created_at:$created}
    '
}

append_terminal() {
  local generation="$1" reason="$2" markers status existing payload escaped expected
  expected=$(governing_marker_author) || return 1
  markers=$(fetch_markers) || return 1
  status=$(status_from_markers "$markers" "$expected") || return 1
  [ "$(printf '%s' "$status" | jq -r '.generation // ""')" = "$generation" ] || return 4
  existing=$(printf '%s' "$status" | jq -c '.terminalMarker') || return 1
  [ "$existing" = "null" ] || return 0
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg reason "$reason" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"terminal",generation:$generation,repository:$repo,pr:$pr,reason:$reason,created_at:$created}
    ') || return 1
  escaped=$(printf '%s' "$reason" | jq -sRr @html) || return 1
  ensure_marker "$payload" "**Mergepath queue generation stopped.** $escaped"
}

arm_signature() {
  printf '%s' "$1" | jq -cS --arg live_base "$2" '
    {repo_id,pr_id,author,head,base_ref,live_base:$live_base,
     auto_merge:(if .auto_merge == null then null else {
       enabled_at:.auto_merge.enabledAt,enabled_by:.auto_merge.enabledBy.login,
       merge_method:.auto_merge.mergeMethod,commit_headline:.auto_merge.commitHeadline,
       commit_body:.auto_merge.commitBody
     } end)}
  '
}

retract_captured_arm() {
  local snapshot="$1" live_base="$2" before fresh fresh_base url readback readback_base
  [ -n "${MERGEPATH_PROTECTIVE_TOKEN:-}" ] || return 1
  before=$(arm_signature "$snapshot" "$live_base") || return 1
  fresh=$(read_pr) || return 1; valid_pr "$fresh" || return 1
  fresh_base=$(fetch_live_base "$(printf '%s' "$fresh" | jq -r .base_ref)") || return 1
  [ "$(arm_signature "$fresh" "$fresh_base")" = "$before" ] || return 1
  url=$(printf '%s' "$snapshot" | jq -r .url)
  GH_TOKEN="$MERGEPATH_PROTECTIVE_TOKEN" gh pr merge "$url" --repo "$REPO" --disable-auto >/dev/null || return 6 # NO_BARE_GH_WRITE_EXEMPT: workflow token performs only the claimed native-arm retraction
  readback=$(read_pr) || return 6; valid_pr "$readback" || return 6
  readback_base=$(fetch_live_base "$(printf '%s' "$readback" | jq -r .base_ref)") || return 6
  printf '%s' "$readback" | jq -e '.auto_merge == null' >/dev/null 2>&1 || return 6
  [ "$(arm_signature "$readback" "$readback_base")" = "$(printf '%s' "$before" | jq -cS '.auto_merge = null')" ] || return 6
}

capture_arm() {
  local pr_json="$1" live_base="$2" markers lineage rearm_after generation payload prior retract_rc
  local timeline source_event source_event_id source_event_rc ensure_rc blockers
  same_repository "$pr_json" || die "native queue intent is unsupported for a cross-repository PR"
  [ "$(printf '%s' "$pr_json" | jq -r .stack_id)" = "" ] || die "stacked pull requests are unsupported"
  verify_author_and_policy "$pr_json" "$live_base" || die "governing author identity or exact-base policy is not verified"
  blockers=$(blocking_labels "$pr_json")
  markers=$(fetch_markers) || die "could not read intent markers"
  timeline=$(fetch_terminal_timeline_events) || die "could not read complete arm-event history"
  prior=$(status_from_markers "$markers" "$(printf '%s' "$pr_json" | jq -r .author)") \
    || die "could not classify prior intent"
  set +e
  source_event=$(source_auto_merge_event "$pr_json" "$timeline" "$markers")
  source_event_rc=$?
  set -e
  if [ "$source_event_rc" -ne 0 ]; then
    # A disable request whose response/readback was lost cannot distinguish a
    # still-visible old arm from an identical later arm until GitHub publishes
    # another unique timeline event. Preserve the terminal generation and do
    # not issue a second non-idempotent disable against that tuple.
    if printf '%s' "$prior" | jq -e --argjson pr "$pr_json" '
      .terminal == true and
      (.terminalMarker.reason // "") ==
        "native auto-merge retraction could not be verified; no retry is permitted" and
      .intent.original_head == $pr.head and .intent.base_ref == $pr.base_ref and
      .intent.enabled_at == $pr.auto_merge.enabledAt and
      .intent.enabled_by == $pr.auto_merge.enabledBy.login and
      .intent.merge_method == $pr.auto_merge.mergeMethod and
      (.intent.commit_headline // "") == ($pr.auto_merge.commitHeadline // "") and
      (.intent.commit_body // "") == ($pr.auto_merge.commitBody // "")
    ' >/dev/null 2>&1; then
      printf '%s\n' "$prior"
      exit 6
    fi
    die "native arm has no unused authenticated auto-merge-enabled timeline event yet"
  fi
  source_event_id=$(printf '%s' "$source_event" | jq -r .id) || die "could not read source arm event"
  lineage=$(generation_for "$pr_json" "$live_base" "" "$source_event_id") || die "could not derive arm lineage"
  rearm_after=$(printf '%s' "$markers" | jq -r --arg lineage "$lineage" '
    [.[] | select(.kind == "arm-retracted" and .arm_lineage == $lineage)] | last | (._comment_id // "")
  ') || die "could not classify prior retractions"
  if [ "$(printf '%s' "$prior" | jq -r .active)" = "true" ]; then
    append_terminal "$(printf '%s' "$prior" | jq -r .generation)" \
      "a fresh explicit native arm superseded this generation; the old authority was consumed before cleanup" \
      || die "could not consume the superseded generation"
  fi
  generation=$(generation_for "$pr_json" "$live_base" "$rearm_after" "$source_event_id") || die "could not derive generation"
  payload=$(intent_payload "$pr_json" "$live_base" "$generation" "$lineage" "$rearm_after" "$source_event") || die "could not render intent"
  set +e
  ensure_marker "$payload" "**Mergepath merge queue armed.** Captured one exact-head queue generation before retracting native auto-merge."
  ensure_rc=$?
  set -e
  case "$ensure_rc" in
    0) ;;
    4) print_status_and_exit 4 ;;
    *)
      echo "armed-base-freshness: ERROR: intent append outcome is unknown; native auto-merge was left intact" >&2
      exit 6
      ;;
  esac
  [ "$ENSURE_MARKER_ACQUIRED" = "1" ] || print_status_and_exit 4
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg lineage "$lineage" --arg repo "$REPO" --argjson pr "$PR_NUMBER" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"arm-retract-claim",generation:$generation,arm_lineage:$lineage,repository:$repo,pr:$pr,created_at:$created}
    ') || die "could not render retraction claim"
  set +e
  ensure_marker "$payload" "**Mergepath native-arm retraction claimed.** This generation will make at most one disable request."
  ensure_rc=$?
  set -e
  case "$ensure_rc" in
    0) ;;
    4) print_status_and_exit 4 ;;
    *)
      echo "armed-base-freshness: ERROR: retraction claim outcome is unknown; no disable was attempted" >&2
      exit 6
      ;;
  esac
  [ "$ENSURE_MARKER_ACQUIRED" = "1" ] || print_status_and_exit 4
  set +e; retract_captured_arm "$pr_json" "$live_base"; retract_rc=$?; set -e
  if [ "$retract_rc" -ne 0 ]; then
    append_terminal "$generation" "native auto-merge retraction could not be verified; no retry is permitted" || true
    [ "$retract_rc" -eq 6 ] && exit 6
    die "native auto-merge could not be safely retracted"
  fi
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg lineage "$lineage" --arg repo "$REPO" --argjson pr "$PR_NUMBER" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"arm-retracted",generation:$generation,arm_lineage:$lineage,repository:$repo,pr:$pr,created_at:$created}
    ') || die "could not render retraction completion"
  ensure_marker "$payload" "**Mergepath native arm retracted.** Readback confirmed the captured native request is absent." || die "could not persist retraction completion"
  if [ -n "$blockers" ]; then
    append_terminal "$generation" "blocking labels were present on the captured native arm: $blockers" \
      || die "could not persist captured-arm blocking state"
    print_status_and_exit 4
  fi
}

print_status_and_exit() {
  local rc="$1" status
  status=$(read_status) || die "could not read authenticated queue intent"
  printf '%s\n' "$status"
  exit "$rc"
}

reconcile() {
  local pr_json live_base status intent generation blockers release entry payload lineage
  local timeline terminal_event terminal_event_rc
  pr_json=$(read_pr) || die "could not read PR #$PR_NUMBER"
  valid_pr "$pr_json" || die "PR metadata is malformed"
  if printf '%s' "$pr_json" | jq -e '.auto_merge != null' >/dev/null 2>&1; then
    if [ "$(printf '%s' "$pr_json" | jq -r .author)" = 'dependabot[bot]' ]; then print_status_and_exit 4; fi
    live_base=$(fetch_live_base "$(printf '%s' "$pr_json" | jq -r .base_ref)") || die "could not resolve live base"
    capture_arm "$pr_json" "$live_base"
    pr_json=$(read_pr) || die "could not read PR after native-arm retraction"
    valid_pr "$pr_json" || die "post-retraction PR metadata is malformed"
  fi
  status=$(read_status) || die "could not classify queue intent"
  [ "$(printf '%s' "$status" | jq -r .active)" = "true" ] || print_status_and_exit 4
  intent=$(printf '%s' "$status" | jq -c .intent)
  generation=$(printf '%s' "$status" | jq -r .generation)
  printf '%s' "$intent" | jq -e '
    (.source_auto_merge_event_id | type == "string" and length > 0) and
    (.source_auto_merge_event_created_at | type == "string" and length > 0)
  ' >/dev/null 2>&1 || die "active intent lacks authenticated source-arm event provenance"
  timeline=$(fetch_terminal_timeline_events) || die "could not read complete terminal-event history"
  set +e
  terminal_event=$(terminal_event_for_status "$status" "$timeline")
  terminal_event_rc=$?
  set -e
  case "$terminal_event_rc" in
    0)
      append_terminal "$generation" \
        "a terminal PR event occurred after the source arm: $(printf '%s' "$terminal_event" | jq -cS .)" \
        || die "could not persist timeline-event terminal state"
      print_status_and_exit 4
      ;;
    1) ;;
    *) die "could not classify terminal-event history" ;;
  esac
  if [ "$(printf '%s' "$status" | jq -r '.armRetractionClaim != null and .armRetracted == null')" = "true" ]; then
    if printf '%s' "$pr_json" | jq -e '.auto_merge == null' >/dev/null 2>&1; then
      lineage=$(printf '%s' "$intent" | jq -r '.arm_lineage // .generation')
      payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
        --arg lineage "$lineage" --arg repo "$REPO" --argjson pr "$PR_NUMBER" \
        --arg created "$(now_utc)" '
          {schema:$schema,kind:"arm-retracted",generation:$generation,arm_lineage:$lineage,repository:$repo,pr:$pr,created_at:$created}
        ') || die "could not render recovered retraction"
      ensure_marker "$payload" "**Mergepath native arm retracted.** A later trusted read confirmed the claimed request is absent." || die "could not recover retraction completion"
      status=$(read_status) || die "could not refresh recovered status"
    else
      append_terminal "$generation" "native-arm retraction outcome is unknown while an arm remains visible" || true
      print_status_and_exit 6
    fi
  fi
  [ "$(printf '%s' "$pr_json" | jq -r .repo_id)" = "$(printf '%s' "$intent" | jq -r .repo_id)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .pr_id)" = "$(printf '%s' "$intent" | jq -r .pr_id)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .base_ref)" = "$(printf '%s' "$intent" | jq -r .base_ref)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .author)" = "$(printf '%s' "$intent" | jq -r .pr_author)" ] \
    && same_repository "$pr_json" || {
      append_terminal "$generation" "PR identity, author, repository, or base ref changed" || true; print_status_and_exit 4;
    }
  [ "$(printf '%s' "$pr_json" | jq -r .stack_id)" = "" ] || {
    append_terminal "$generation" "PR entered a stack; stacked queue enrollment is unsupported" || true; print_status_and_exit 4;
  }
  [ "$(printf '%s' "$pr_json" | jq -r .head)" = "$(printf '%s' "$intent" | jq -r .original_head)" ] || {
    append_terminal "$generation" "PR head changed; a fresh explicit arm is required" || true; print_status_and_exit 4;
  }
  release=$(printf '%s' "$status" | jq -c .queueRelease)
  if [ "$(printf '%s' "$status" | jq -r .queueClaimed)" = "true" ] && [ "$release" = "null" ]; then
    append_terminal "$generation" "queue enrollment claim ended without an entry-bound release; its outcome is unknown and it will not be retried" || die "could not terminally record ambiguous enrollment"
    print_status_and_exit 6
  fi
  if [ "$release" != "null" ]; then
    if [ "$(printf '%s' "$pr_json" | jq -r .state)" = "MERGED" ]; then
      append_terminal "$generation" "GitHub merge queue completed this exact-head generation" || die "could not record queue completion"
      print_status_and_exit 0
    fi
    [ "$(printf '%s' "$pr_json" | jq -r .state)" = "OPEN" ] || {
      append_terminal "$generation" "PR closed while its queue generation was active" || true; print_status_and_exit 4;
    }
    entry=$(printf '%s' "$pr_json" | jq -c .queue_entry)
    if [ "$entry" = "null" ]; then
      append_terminal "$generation" "GitHub removed this released queue entry; inspect the PR timeline and arm again after correction" || die "could not record queue removal"
      print_status_and_exit 4
    fi
    printf '%s' "$entry" | jq -e --arg id "$(printf '%s' "$release" | jq -r .entry_id)" \
      --arg queue "$(printf '%s' "$release" | jq -r .queue_id)" \
      --arg head "$(printf '%s' "$release" | jq -r .target_head)" '
        .id == $id and .queue_id == $queue and .head == $head
      ' >/dev/null 2>&1 || {
        append_terminal "$generation" "live queue entry no longer matches the released entry" || true; print_status_and_exit 4;
      }
    blockers=$(blocking_labels "$pr_json")
    if [ -n "$blockers" ]; then append_terminal "$generation" "blocking labels revoked the released queue generation: $blockers" || true; fi
    print_status_and_exit 4
  fi
  [ "$(printf '%s' "$pr_json" | jq -r .state)" = "OPEN" ] && [ "$(printf '%s' "$pr_json" | jq -r .draft)" = "false" ] || {
    append_terminal "$generation" "PR is closed or draft" || true; print_status_and_exit 4;
  }
  blockers=$(blocking_labels "$pr_json")
  [ -z "$blockers" ] || { append_terminal "$generation" "blocking labels revoked this generation: $blockers" || true; print_status_and_exit 4; }
  printf '%s' "$pr_json" | jq -e '.auto_merge == null' >/dev/null 2>&1 || die "native auto-merge reappeared after capture"
  printf '%s' "$pr_json" | jq -e '.queue_entry == null' >/dev/null 2>&1 || {
    append_terminal "$generation" "PR entered the queue outside this generation's claim" || true; print_status_and_exit 4;
  }
  case "$(printf '%s' "$pr_json" | jq -r .mergeable)" in
    CONFLICTING) append_terminal "$generation" "base integration conflicts and requires human resolution" || true; print_status_and_exit 4 ;;
    UNKNOWN) print_status_and_exit 4 ;;
  esac
  case "$(printf '%s' "$pr_json" | jq -r .merge_state)" in
    DIRTY) append_terminal "$generation" "base integration is dirty and requires human resolution" || true; print_status_and_exit 4 ;;
    UNKNOWN) print_status_and_exit 4 ;;
  esac
  print_status_and_exit 0
}

claim_queue() {
  local pr_json live_base status generation target blockers claim payload ensure_rc
  pr_json=$(read_pr) || die "could not read PR #$PR_NUMBER"; valid_pr "$pr_json" || die "PR metadata is malformed"
  status=$(read_status) || die "could not read queue intent"
  generation=$(printf '%s' "$status" | jq -r '.generation // ""'); target=$(printf '%s' "$status" | jq -r '.targetHead // ""')
  claim=$(printf '%s' "$status" | jq -c .queueClaim)
  [ "$(printf '%s' "$status" | jq -r .active)" = "true" ] && [ "$generation" = "$REQUESTED_GENERATION" ] \
    && [ "$target" = "$REQUESTED_HEAD" ] && [ "$claim" = "null" ] \
    && [ "$(printf '%s' "$status" | jq -c .queueRelease)" = "null" ] \
    && [ "$(printf '%s' "$status" | jq -r '.armRetracted != null')" = "true" ] || print_status_and_exit 4
  [ "$(printf '%s' "$pr_json" | jq -r .head)" = "$REQUESTED_HEAD" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .base_ref)" = "$(printf '%s' "$status" | jq -r .baseRef)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .base_ref)" = "$(printf '%s' "$pr_json" | jq -r .default_branch)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .stack_id)" = "" ] && same_repository "$pr_json" || print_status_and_exit 4
  [ "$(printf '%s' "$pr_json" | jq -r .state)" = "OPEN" ] && [ "$(printf '%s' "$pr_json" | jq -r .draft)" = "false" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .mergeable)" = "MERGEABLE" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .merge_state)" != "DIRTY" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .merge_state)" != "UNKNOWN" ] || print_status_and_exit 4
  [ "$(printf '%s' "$pr_json" | jq -c .queue_entry)" = "null" ] || print_status_and_exit 4
  blockers=$(blocking_labels "$pr_json")
  if [ -n "$blockers" ]; then
    append_terminal "$generation" "blocking labels revoked this generation before queue claim: $blockers" \
      || die "could not persist blocking-label terminal state"
    print_status_and_exit 4
  fi
  printf '%s' "$pr_json" | jq -e '.auto_merge == null' >/dev/null 2>&1 || print_status_and_exit 4
  live_base=$(fetch_live_base "$(printf '%s' "$pr_json" | jq -r .base_ref)") || die "could not resolve live base"
  verify_author_and_policy "$pr_json" "$live_base" || die "governing author identity is not verified"
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg queue "$REQUESTED_QUEUE_ID" \
    --arg head "$REQUESTED_HEAD" --arg base "$(printf '%s' "$pr_json" | jq -r .base_ref)" \
    --arg captured "$(printf '%s' "$status" | jq -r .capturedBase)" --arg created "$(now_utc)" '
      {schema:$schema,kind:"queue-claim",generation:$generation,repository:$repo,pr:$pr,
       queue_id:$queue,target_head:$head,base_ref:$base,captured_base:$captured,created_at:$created}
    ') || die "could not render queue claim"
  set +e
  ensure_marker "$payload" "**Mergepath queue enrollment claimed.** This generation will make exactly one exact-head enqueue request."
  ensure_rc=$?
  set -e
  case "$ensure_rc" in
    0) ;;
    4) print_status_and_exit 4 ;;
    *) die "could not append and read back queue claim" ;;
  esac
  [ "$ENSURE_MARKER_ACQUIRED" = "1" ] || print_status_and_exit 4
  print_status_and_exit 0
}

release_queue() {
  local pr_json fresh_pr live_base status claim release payload blockers
  local initial_signature fresh_signature
  pr_json=$(read_pr) || die "could not read PR #$PR_NUMBER"; valid_pr "$pr_json" || die "PR metadata is malformed"
  status=$(read_status) || die "could not read queue intent"; claim=$(printf '%s' "$status" | jq -c .queueClaim); release=$(printf '%s' "$status" | jq -c .queueRelease)
  [ "$(printf '%s' "$status" | jq -r .active)" = "true" ] \
    && [ "$(printf '%s' "$status" | jq -r .generation)" = "$REQUESTED_GENERATION" ] && [ "$release" = "null" ] \
    && printf '%s' "$claim" | jq -e --arg queue "$REQUESTED_QUEUE_ID" --arg head "$REQUESTED_HEAD" '.queue_id == $queue and .target_head == $head' >/dev/null 2>&1 \
    || print_status_and_exit 4
  [ "$(printf '%s' "$pr_json" | jq -r .state)" = "OPEN" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .draft)" = "false" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .head)" = "$REQUESTED_HEAD" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .stack_id)" = "" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .base_ref)" = "$(printf '%s' "$claim" | jq -r .base_ref)" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .base_ref)" = "$(printf '%s' "$pr_json" | jq -r .default_branch)" ] \
    && same_repository "$pr_json" || print_status_and_exit 4
  [ "$(printf '%s' "$pr_json" | jq -r .mergeable)" = "MERGEABLE" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .merge_state)" != "DIRTY" ] \
    && [ "$(printf '%s' "$pr_json" | jq -r .merge_state)" != "UNKNOWN" ] \
    || print_status_and_exit 4
  printf '%s' "$pr_json" | jq -e '.auto_merge == null' >/dev/null 2>&1 \
    || print_status_and_exit 4
  blockers=$(blocking_labels "$pr_json")
  if [ -n "$blockers" ]; then
    append_terminal "$REQUESTED_GENERATION" \
      "blocking labels revoked this generation before queue release: $blockers" \
      || die "could not persist release-time blocking-label terminal state"
    print_status_and_exit 4
  fi
  printf '%s' "$pr_json" | jq -e --arg id "$REQUESTED_ENTRY_ID" --arg queue "$REQUESTED_QUEUE_ID" --arg head "$REQUESTED_HEAD" '
    .queue_entry.id == $id and .queue_entry.queue_id == $queue and .queue_entry.head == $head
  ' >/dev/null 2>&1 || print_status_and_exit 4
  live_base=$(fetch_live_base "$(printf '%s' "$pr_json" | jq -r .base_ref)") || die "could not resolve live base"
  base_contains_capture "$(printf '%s' "$claim" | jq -r .captured_base)" "$live_base" \
    || print_status_and_exit 4
  verify_author_and_policy "$pr_json" "$live_base" || die "governing author identity is not verified"
  initial_signature=$(printf '%s' "$pr_json" | jq -cS '
    {repo_id,repository,default_branch,pr_id,pr,state,draft,head,base_ref,stack_id,
     head_repo_id,head_repository,author,mergeable,merge_state,auto_merge,queue_entry,
     labels:(.labels | sort)}
  ') || die "could not sign the release candidate"
  fresh_pr=$(read_pr) || die "could not perform the final queue-release PR read"
  valid_pr "$fresh_pr" || die "final queue-release PR metadata is malformed"
  fresh_signature=$(printf '%s' "$fresh_pr" | jq -cS '
    {repo_id,repository,default_branch,pr_id,pr,state,draft,head,base_ref,stack_id,
     head_repo_id,head_repository,author,mergeable,merge_state,auto_merge,queue_entry,
     labels:(.labels | sort)}
  ') || die "could not sign the final release candidate"
  [ "$fresh_signature" = "$initial_signature" ] || print_status_and_exit 4
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$REQUESTED_GENERATION" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg queue "$REQUESTED_QUEUE_ID" \
    --arg entry "$REQUESTED_ENTRY_ID" --arg head "$REQUESTED_HEAD" \
    --arg base "$(printf '%s' "$claim" | jq -r .base_ref)" --arg captured "$(printf '%s' "$claim" | jq -r .captured_base)" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"queue-released",generation:$generation,repository:$repo,pr:$pr,
       queue_id:$queue,entry_id:$entry,target_head:$head,base_ref:$base,captured_base:$captured,created_at:$created}
    ') || die "could not render queue release"
  ensure_marker "$payload" "**Mergepath queue entry released to merge-group validation.** Entry $REQUESTED_ENTRY_ID is bound to $REQUESTED_HEAD." || die "could not append and read back queue release"
  print_status_and_exit 0
}

protective_revoke() {
  local login markers status generation payload expected
  login=$(current_login) || die "could not verify protective identity"; [ "$login" = "github-actions[bot]" ] || die "protective revocation requires github-actions[bot]"
  expected=$(governing_marker_author) || die "could not resolve governing marker author"
  markers=$(fetch_markers) || die "could not read queue markers"; status=$(status_from_markers "$markers" "$expected") || die "could not classify queue markers"
  generation=$(printf '%s' "$status" | jq -r '.generation // ""'); [ -n "$generation" ] || print_status_and_exit 4
  [ "$generation" = "$REQUESTED_GENERATION" ] || print_status_and_exit 4
  if [ "$(printf '%s' "$status" | jq -r '.protectiveRevocation != null')" = "true" ]; then print_status_and_exit 0; fi
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg reason "$TERMINAL_REASON" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"protective-revocation",generation:$generation,repository:$repo,pr:$pr,reason:$reason,created_at:$created}
    ') || die "could not render protective revocation"
  ensure_marker "$payload" "**Mergepath protective revocation.** This generation cannot pass merge-group authorization." || {
    echo "armed-base-freshness: ERROR: protective revocation outcome is unknown; no cleanup mutation is safe" >&2; exit 6;
  }
  print_status_and_exit 0
}

protective_revoke_label() {
  local login markers status generation events source_id event payload expected
  login=$(current_login) || die "could not verify protective identity"
  [ "$login" = "github-actions[bot]" ] || die "protective revocation requires github-actions[bot]"
  # shellcheck source=../lib/blocking-labels.sh
  . "$ROOT/scripts/lib/blocking-labels.sh"
  [ "$(printf '%s\n' "$REQUESTED_LABEL" | mergepath_blocking_labels_csv)" = "$REQUESTED_LABEL" ] \
    || die "label-event revocation requires one canonical blocking label"
  expected=$(governing_marker_author) || die "could not resolve governing marker author"
  markers=$(fetch_markers) || die "could not read queue markers"
  status=$(status_from_markers "$markers" "$expected") || die "could not classify queue markers"
  generation=$(printf '%s' "$status" | jq -r '.generation // ""')
  [ "$generation" = "$REQUESTED_GENERATION" ] || print_status_and_exit 4
  if [ "$(printf '%s' "$status" | jq -r '.protectiveRevocation != null')" = "true" ]; then
    print_status_and_exit 0
  fi
  source_id=$(printf '%s' "$status" | jq -r \
    '.intent.source_auto_merge_event_id // ""')
  [ -n "$source_id" ] || die "active intent has no source-arm event ID"
  events=$(fetch_terminal_timeline_events) || die "could not read complete label-event history"
  event=$(printf '%s' "$events" | jq -ce --arg label "$REQUESTED_LABEL" \
    --arg source_id "$source_id" '
      (map(.id) | index($source_id)) as $source_index |
      select($source_index != null) |
      to_entries |
      [.[] | select(.key > $source_index and .value.kind == "labeled" and
        .value.label == $label) | .value] | first
    ') || die "blocking-label event is not indexed for the active generation yet"
  payload=$(jq -cnS --arg schema "$MARKER_SCHEMA" --arg generation "$generation" \
    --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg label "$REQUESTED_LABEL" \
    --argjson event_id "$(printf '%s' "$event" | jq .id)" \
    --arg event_created "$(printf '%s' "$event" | jq -r .created_at)" \
    --arg created "$(now_utc)" '
      {schema:$schema,kind:"protective-revocation",generation:$generation,
       repository:$repo,pr:$pr,reason:("blocking label event: " + $label),
       label:$label,label_event_id:$event_id,label_event_created_at:$event_created,
       created_at:$created}
    ') || die "could not render label-event protective revocation"
  ensure_marker "$payload" "**Mergepath protective revocation.** A blocking-label event consumed this exact queue generation." || {
    echo "armed-base-freshness: ERROR: protective revocation outcome is unknown; no cleanup mutation is safe" >&2
    exit 6
  }
  print_status_and_exit 0
}

terminal_command() {
  local rc=0
  append_terminal "$REQUESTED_GENERATION" "$TERMINAL_REASON" || rc=$?
  case "$rc" in 0) print_status_and_exit 0 ;; 4) print_status_and_exit 4 ;; *) die "could not append and read back terminal marker" ;; esac
}

case "$MODE" in
  --status) status=$(read_status) || die "could not read authenticated queue intent"; printf '%s\n' "$status" ;;
  --reconcile) reconcile ;;
  --claim-queue) claim_queue ;;
  --release-queue) release_queue ;;
  --protective-revoke) protective_revoke ;;
  --protective-revoke-label) protective_revoke_label ;;
  --terminal) terminal_command ;;
esac

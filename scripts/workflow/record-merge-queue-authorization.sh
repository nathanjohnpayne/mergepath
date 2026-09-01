#!/usr/bin/env bash
# Record one exact-head governing-author native auto-merge authorization.

set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: record-merge-queue-authorization.sh --repo owner/repo --pr NUMBER \
  --head-sha SHA --head-repo owner/repo --base-sha SHA --base-ref BRANCH \
  --enabled-by LOGIN --pr-author LOGIN --default-branch BRANCH
EOF
  exit 2
}

REPO=""
PR_NUMBER=""
EVENT_HEAD_SHA=""
EVENT_HEAD_REPO=""
EVENT_BASE_SHA=""
EVENT_BASE_REF=""
EVENT_ENABLED_BY=""
EVENT_PR_AUTHOR=""
DEFAULT_BRANCH=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; REPO="$2"; shift 2 ;;
    --pr) [ "$#" -ge 2 ] || usage; PR_NUMBER="$2"; shift 2 ;;
    --head-sha) [ "$#" -ge 2 ] || usage; EVENT_HEAD_SHA="$2"; shift 2 ;;
    --head-repo) [ "$#" -ge 2 ] || usage; EVENT_HEAD_REPO="$2"; shift 2 ;;
    --base-sha) [ "$#" -ge 2 ] || usage; EVENT_BASE_SHA="$2"; shift 2 ;;
    --base-ref) [ "$#" -ge 2 ] || usage; EVENT_BASE_REF="$2"; shift 2 ;;
    --enabled-by) [ "$#" -ge 2 ] || usage; EVENT_ENABLED_BY="$2"; shift 2 ;;
    --pr-author) [ "$#" -ge 2 ] || usage; EVENT_PR_AUTHOR="$2"; shift 2 ;;
    --default-branch) [ "$#" -ge 2 ] || usage; DEFAULT_BRANCH="$2"; shift 2 ;;
    *) usage ;;
  esac
done

[ -n "$REPO" ] && [ -n "$PR_NUMBER" ] && [ -n "$EVENT_HEAD_SHA" ] \
  && [ -n "$EVENT_HEAD_REPO" ] && [ -n "$EVENT_BASE_SHA" ] \
  && [ -n "$EVENT_BASE_REF" ] && [ -n "$EVENT_ENABLED_BY" ] \
  && [ -n "$EVENT_PR_AUTHOR" ] \
  && [ -n "$DEFAULT_BRANCH" ] || usage
case "$REPO" in */*) ;; *) usage ;; esac
REPO_OWNER=${REPO%%/*}
REPO_NAME=${REPO#*/}
case "$REPO_OWNER:$REPO_NAME" in :*|*:|*:*/*) usage ;; esac
case "$PR_NUMBER" in *[!0-9]*|'') usage ;; esac
sha_like() { printf '%s' "$1" | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$'; }
sha_like "$EVENT_HEAD_SHA" && sha_like "$EVENT_BASE_SHA" || usage

ROOT="${MERGEPATH_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

die() {
  echo "record-merge-queue-authorization: FAIL — $*" >&2
  exit 1
}

skip() {
  echo "record-merge-queue-authorization: SKIP — $*"
  exit 0
}

infra() {
  echo "record-merge-queue-authorization: ERROR — $*" >&2
  exit 2
}

for tool in jq git; do
  command -v "$tool" >/dev/null 2>&1 || infra "required tool '$tool' is unavailable"
done
[ -r "$ROOT/scripts/lib/merge-queue-protection.sh" ] || infra "queue rollout policy is unavailable"
[ -r "$ROOT/scripts/lib/review-policy-scalar.sh" ] || infra "review-policy reader is unavailable"

# shellcheck source=../lib/merge-queue-protection.sh
. "$ROOT/scripts/lib/merge-queue-protection.sh"
# shellcheck source=../lib/review-policy-scalar.sh
. "$ROOT/scripts/lib/review-policy-scalar.sh"

AUTHOR_IDENTITY=$(review_policy_scalar "$ROOT/.github/review-policy.yml" author_identity)
[ -n "$AUTHOR_IDENTITY" ] || infra "governing policy names no author_identity"
[ "$EVENT_ENABLED_BY" = "$AUTHOR_IDENTITY" ] \
  && [ "$EVENT_PR_AUTHOR" = "$AUTHOR_IDENTITY" ] \
  && [ "$EVENT_HEAD_REPO" = "$REPO" ] \
  || skip "event is not a same-repository governing-author arm"
[ "$EVENT_BASE_REF" = "$DEFAULT_BRANCH" ] && [ "$DEFAULT_BRANCH" = "main" ] \
  || skip "event does not target the supported default branch"
CHECKOUT_SHA=$(git rev-parse HEAD 2>/dev/null) || infra "could not identify trusted checkout"
[ "$CHECKOUT_SHA" = "$EVENT_BASE_SHA" ] \
  || infra "trusted checkout is $CHECKOUT_SHA, expected event base $EVENT_BASE_SHA"

ROLLOUT_CONFIG=$(mergepath_merge_queue_rollout_config \
  "$ROOT/.github/review-policy.yml") \
  || infra "merge-queue rollout configuration is malformed"
set +e
ROLLOUT_ROLE=$(mergepath_merge_queue_rollout_role "$ROLLOUT_CONFIG" \
  "$PR_NUMBER" "$EVENT_HEAD_SHA")
rollout_rc=$?
set -e
case "$rollout_rc" in
  0) ;;
  4) skip "auto-merge event is outside the trusted rollout scope" ;;
  *) infra "could not evaluate the trusted rollout scope" ;;
esac

# Disabled consumers intentionally reach the skip above without an author
# secret. Only an in-scope rollout may require the privileged evidence/write
# path below.
command -v gh >/dev/null 2>&1 || infra "required tool 'gh' is unavailable"
[ -n "${GH_TOKEN:-}" ] || infra "GH_TOKEN is required for an active rollout"
[ -r "$ROOT/scripts/lib/gh-api-array.sh" ] \
  || infra "paginated API helper is unavailable"
[ -r "$ROOT/scripts/lib/blocking-labels.sh" ] \
  || infra "blocking-label policy is unavailable"
[ -r "$ROOT/scripts/lib/merge-queue-authorization.sh" ] \
  || infra "queue authorization policy is unavailable"
[ -x "$ROOT/scripts/gh-as-author.sh" ] \
  || infra "identity-checked author wrapper is unavailable"
# shellcheck source=../lib/gh-api-array.sh
. "$ROOT/scripts/lib/gh-api-array.sh"
# shellcheck source=../lib/blocking-labels.sh
. "$ROOT/scripts/lib/blocking-labels.sh"
# shellcheck source=../lib/merge-queue-authorization.sh
. "$ROOT/scripts/lib/merge-queue-authorization.sh"
TOKEN_LOGIN=$(gh api user --jq .login) || infra "could not verify author token"
[ "$TOKEN_LOGIN" = "$AUTHOR_IDENTITY" ] \
  || infra "write token identity '$TOKEN_LOGIN' is not '$AUTHOR_IDENTITY'"

if [ "$ROLLOUT_ROLE" = "promotion" ]; then
  TRANSITION_MODE=$(mergepath_merge_queue_verify_promotion_transition \
    "$ROLLOUT_CONFIG" "$REPO" "$EVENT_HEAD_SHA") \
    || die "predeclared transition head is neither an exact promotion nor rollback"
  if [ "$TRANSITION_MODE" = "enabled" ]; then
    mergepath_merge_queue_verify_promotion_prerequisite "$ROLLOUT_CONFIG" \
      "$REPO" "$DEFAULT_BRANCH" "$AUTHOR_IDENTITY" "$EVENT_BASE_SHA" \
      || die "promotion is unavailable until the exact canary head has merged"
  fi
fi
ACTIVATED_AT=$(printf '%s' "$ROLLOUT_CONFIG" | jq -r .enabled_at)

fetch_labels() {
  gh_api_array "repos/$REPO/issues/$PR_NUMBER/labels?per_page=100" "PR labels" || {
    echo "$GH_API_ARRAY_ERROR" >&2
    return 1
  }
}

fetch_comments() {
  gh_api_array "repos/$REPO/issues/$PR_NUMBER/comments?per_page=100" \
    "queue authorization comments" || {
    echo "$GH_API_ARRAY_ERROR" >&2
    return 1
  }
}

# REST and the pull_request_target payload expose the arm identity and method,
# but not the authoritative enabledAt value. Read the live PullRequest object
# through GraphQL so the exact event can be selected from the ordered timeline.
# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
PR_QUERY='query($owner:String!,$name:String!,$number:Int!){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      state isDraft createdAt headRefOid baseRefName baseRefOid
      headRepository{nameWithOwner}
      baseRepository{nameWithOwner defaultBranchRef{name}}
      author{login}
      autoMergeRequest{enabledAt enabledBy{login} mergeMethod}
    }
  }
}'

read_live_snapshot() {
  local raw pr labels
  raw=$(gh api graphql -f query="$PR_QUERY" -f owner="$REPO_OWNER" \
    -f name="$REPO_NAME" -F number="$PR_NUMBER") || return 1
  pr=$(printf '%s' "$raw" | jq -ce '
    select(((.errors // []) | length) == 0) |
    .data.repository as $repo |
    $repo.pullRequest as $pr |
    select($repo != null and $pr != null) |
    {
      repository:$repo.nameWithOwner,state:$pr.state,draft:$pr.isDraft,
      created_at:$pr.createdAt,
      head:$pr.headRefOid,head_repository:$pr.headRepository.nameWithOwner,
      base_ref:$pr.baseRefName,base_sha:$pr.baseRefOid,
      base_repository:$pr.baseRepository.nameWithOwner,
      default_branch:$pr.baseRepository.defaultBranchRef.name,
      author:$pr.author.login,auto_merge:$pr.autoMergeRequest
    }
  ') || return 1
  labels=$(fetch_labels) || return 1
  jq -cn --argjson pr "$pr" --argjson labels "$labels" \
    '$pr + {labels:[$labels[].name]}'
}

validate_live_snapshot() {
  local blockers
  printf '%s' "$1" | jq -e \
    --arg repo "$REPO" --arg head "$EVENT_HEAD_SHA" \
    --arg branch "$DEFAULT_BRANCH" --arg author "$AUTHOR_IDENTITY" \
    '
      .repository == $repo and .state == "OPEN" and .draft == false and
      (.created_at | type == "string" and
        test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
      .head == $head and .head_repository == $repo and
      .base_repository == $repo and .base_ref == $branch and
      .default_branch == $branch and .author == $author and
      (.base_sha | type == "string" and
        test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$")) and
      .auto_merge.enabledBy.login == $author and
      (.auto_merge.enabledAt | type == "string" and
        test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
      (.auto_merge.mergeMethod == "MERGE" or
        .auto_merge.mergeMethod == "SQUASH" or
        .auto_merge.mergeMethod == "REBASE") and
      (.labels | type == "array") and
      all(.labels[]; type == "string" and length > 0)
    ' >/dev/null 2>&1 || return 1
  blockers=$(printf '%s' "$1" | jq -r '.labels[]' | mergepath_blocking_labels_csv)
  [ -z "$blockers" ]
}

require_base_lineage() {
  local live_base="$1" compare
  [ "$live_base" = "$EVENT_BASE_SHA" ] && return 0
  compare=$(gh api "repos/$REPO/compare/$EVENT_BASE_SHA...$live_base") || return 1
  printf '%s' "$compare" | jq -e --arg base "$EVENT_BASE_SHA" '
    .status == "ahead" and .base_commit.sha == $base and
    .merge_base_commit.sha == $base
  ' >/dev/null 2>&1
}

initial=$(read_live_snapshot) || infra "could not read complete live PR state"
validate_live_snapshot "$initial" \
  || die "live PR no longer matches the exact governing-author arm event"
EVENT_ENABLED_AT=$(printf '%s' "$initial" | jq -er .auto_merge.enabledAt) \
  || infra "live native arm has no enabledAt"
EVENT_MERGE_METHOD=$(printf '%s' "$initial" | jq -er .auto_merge.mergeMethod) \
  || infra "live native arm has no merge method"
jq -en --arg event "$EVENT_ENABLED_AT" --arg activated "$ACTIVATED_AT" '
  try (($event | fromdateiso8601) >= ($activated | fromdateiso8601))
  catch false
' >/dev/null 2>&1 || die "native arm predates the rollout activation epoch"
if [ "$ROLLOUT_ROLE" = "enabled" ]; then
  PR_CREATED_AT=$(printf '%s' "$initial" | jq -er .created_at) \
    || infra "live PR has no creation timestamp"
  jq -en --arg created "$PR_CREATED_AT" --arg activated "$ACTIVATED_AT" '
    try (($created | fromdateiso8601) >= ($activated | fromdateiso8601))
    catch false
  ' >/dev/null 2>&1 || die "PR predates the enabled rollout epoch"
fi
LIVE_BASE=$(printf '%s' "$initial" | jq -r .base_sha)
sha_like "$LIVE_BASE" || infra "live base SHA is malformed"
require_base_lineage "$LIVE_BASE" \
  || die "live base is not descended from the event base"
timeline=$(mergepath_merge_queue_read_auth_timeline "$REPO" "$PR_NUMBER") \
  || infra "could not read complete authorization timeline"
SOURCE=$(mergepath_merge_queue_select_source_auto_event "$timeline" "$REPO" \
  "$PR_NUMBER" "$EVENT_ENABLED_AT" "$AUTHOR_IDENTITY" "$EVENT_MERGE_METHOD") \
  || die "arm event was superseded by a blocker or newer arm"
SOURCE_ID=$(printf '%s' "$SOURCE" | jq -r .id)
SOURCE_AT=$(printf '%s' "$SOURCE" | jq -r .created_at)

comments=$(fetch_comments) || infra "could not read complete authorization comments"
markers=$(mergepath_merge_queue_decode_authorizations "$comments") \
  || infra "could not decode authorization comments"
exact_count=$(printf '%s' "$markers" | jq -r \
  --arg author "$AUTHOR_IDENTITY" --arg repo "$REPO" \
  --argjson pr "$PR_NUMBER" --arg head "$EVENT_HEAD_SHA" \
  --arg base_ref "$DEFAULT_BRANCH" --arg base "$EVENT_BASE_SHA" \
  --arg source "$SOURCE_ID" --arg source_at "$SOURCE_AT" \
  --arg method "$EVENT_MERGE_METHOD" '[.[] | select(
    ._comment_author == $author and .kind == "auto-merge-authorization" and
    .repository == $repo and .pr == $pr and .head == $head and
    .base_ref == $base_ref and .authorized_base == $base and
    .enabled_by == $author and .merge_method == $method and
    .source_event_id == $source and .source_event_created_at == $source_at
  )] | length') || infra "could not classify existing authorizations"
case "$exact_count" in
  1)
    echo "record-merge-queue-authorization: PASS — exact authorization already recorded"
    exit 0
    ;;
  0) ;;
  *) die "exact authorization marker is duplicated" ;;
esac

# Re-read immediately before the only write. Later changes are harmless: the
# merge-group bridge validates this source event and exact head again.
final=$(read_live_snapshot) || infra "could not re-read live PR state"
validate_live_snapshot "$final" \
  || die "live PR changed before authorization could be recorded"
[ "$(printf '%s' "$final" | jq -cS .)" = "$(printf '%s' "$initial" | jq -cS .)" ] \
  || die "mutable PR state changed during authorization"
final_timeline=$(mergepath_merge_queue_read_auth_timeline "$REPO" "$PR_NUMBER") \
  || infra "could not re-read authorization timeline"
FINAL_SOURCE=$(mergepath_merge_queue_select_source_auto_event "$final_timeline" \
  "$REPO" "$PR_NUMBER" "$EVENT_ENABLED_AT" "$AUTHOR_IDENTITY" \
  "$EVENT_MERGE_METHOD") \
  || die "arm event was superseded before authorization could be recorded"
[ "$(printf '%s' "$FINAL_SOURCE" | jq -cS .)" = \
  "$(printf '%s' "$SOURCE" | jq -cS .)" ] \
  || die "source arm event changed during authorization"

CREATED_AT=$(date -u '+%Y-%m-%dT%H:%M:%SZ') \
  || infra "could not read authorization clock"
PAYLOAD=$(jq -cnS --arg schema "$MERGEPATH_MERGE_QUEUE_AUTH_SCHEMA" \
  --arg repo "$REPO" --argjson pr "$PR_NUMBER" --arg head "$EVENT_HEAD_SHA" \
  --arg base_ref "$DEFAULT_BRANCH" --arg base "$EVENT_BASE_SHA" \
  --arg author "$AUTHOR_IDENTITY" --arg method "$EVENT_MERGE_METHOD" \
  --arg source "$SOURCE_ID" \
  --arg source_at "$SOURCE_AT" --arg created "$CREATED_AT" '{
    schema:$schema,kind:"auto-merge-authorization",repository:$repo,pr:$pr,
    head:$head,base_ref:$base_ref,authorized_base:$base,
    enabled_by:$author,merge_method:$method,source_event_id:$source,
    source_event_created_at:$source_at,created_at:$created
  }') || infra "could not build authorization payload"
ENCODED=$(printf '%s' "$PAYLOAD" | jq -Rr '@base64') \
  || infra "could not encode authorization payload"
BODY=$(jq -nr --arg encoded "$ENCODED" --arg head "$EVENT_HEAD_SHA" \
  --arg source "$SOURCE_ID" '
    "<!-- mergepath-merge-queue-authorization:v1 " + $encoded + " -->\n" +
    "**Merge queue authorization recorded.** Exact head `" + $head +
    "` is bound to native auto-merge event `" + $source + "`."
  ') || infra "could not render authorization comment"
REQUEST_FILE=$(mktemp) || infra "could not create authorization request file"
trap 'rm -f "$REQUEST_FILE"' EXIT
jq -cn --arg body "$BODY" '{body:$body}' > "$REQUEST_FILE"
POSTED=$(GH_AS_AUTHOR_IDENTITY="$AUTHOR_IDENTITY" \
  "$ROOT/scripts/gh-as-author.sh" -- gh api --method POST \
    "repos/$REPO/issues/$PR_NUMBER/comments" --input "$REQUEST_FILE") \
  || infra "author-attributed authorization comment failed"
COMMENT_ID=$(printf '%s' "$POSTED" | jq -er '.id | select(type == "number" and . > 0)') \
  || infra "authorization write returned no comment id"
READBACK=$(gh api "repos/$REPO/issues/comments/$COMMENT_ID") \
  || infra "could not read back authorization comment"
printf '%s' "$READBACK" | jq -e --arg author "$AUTHOR_IDENTITY" \
  --arg body "$BODY" '.user.login == $author and .body == $body' \
  >/dev/null 2>&1 || infra "authorization comment readback did not match the write"

echo "record-merge-queue-authorization: PASS — recorded exact head $EVENT_HEAD_SHA"

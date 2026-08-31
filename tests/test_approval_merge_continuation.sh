#!/usr/bin/env bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUBJECT="$ROOT/scripts/workflow/approval-merge-continuation.sh"
FRESHNESS_SUBJECT="$ROOT/scripts/workflow/armed-base-freshness.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/approval-continuation.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/root/.github" "$TMP/root/scripts/lib" "$TMP/root/scripts/workflow"
cp "$SUBJECT" "$TMP/subject.sh"
cp "$ROOT/scripts/lib/blocking-labels.sh" "$TMP/root/scripts/lib/blocking-labels.sh"
cp "$ROOT/scripts/lib/review-policy-scalar.sh" "$TMP/root/scripts/lib/review-policy-scalar.sh"
cp "$ROOT/scripts/lib/armed-base-marker-envelope.sh" "$TMP/root/scripts/lib/armed-base-marker-envelope.sh"
cp "$ROOT/scripts/lib/gh-api-array.sh" "$TMP/root/scripts/lib/gh-api-array.sh"
cp "$ROOT/scripts/lib/merge-queue-protection.sh" "$TMP/root/scripts/lib/merge-queue-protection.sh"

cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
normalize_pr() {
  jq -c '
    if (.autoMergeRequest | type) == "object" then
      .autoMergeRequest.enabledBy //= {"login":"nathanjohnpayne"} |
      .autoMergeRequest.mergeMethod //= "SQUASH" |
      .autoMergeRequest.commitHeadline //= null |
      .autoMergeRequest.commitBody //= null
    else . end
  '
}
if [ "$1" = "api" ] && [ "$2" = "user" ]; then
  if [ "${STUB_LOGIN_RC:-0}" -ne 0 ]; then
    echo "stub identity lookup failed" >&2
    exit "$STUB_LOGIN_RC"
  fi
  echo "${STUB_LOGIN:-nathanjohnpayne}"
  exit 0
fi
if [ "$1" = "api" ] && [ "$2" = "graphql" ]; then
  if [[ "$*" == *"enqueuePullRequest"* ]]; then
    printf '%s\n' "$*" >> "$STUB_DIR/queue-enqueue.log"
    printf '%s\n' "${GH_TOKEN:-}" >> "$STUB_DIR/queue-enqueue-token.log"
    : > "$STUB_DIR/queue-enqueued"
    client='gen-queue'
    for arg in "$@"; do
      case "$arg" in clientMutationId=*) client=${arg#clientMutationId=} ;; esac
    done
    if [ -n "${STUB_QUEUE_ENQUEUE_BODY:-}" ]; then
      printf '%s\n' "$STUB_QUEUE_ENQUEUE_BODY"
    else
      jq -cn --arg client "$client" '{data:{enqueuePullRequest:{clientMutationId:$client,mergeQueueEntry:{id:"ENTRY",jump:false,state:"AWAITING_CHECKS",headCommit:{oid:"abc123"},baseCommit:{oid:"livebase123"},enqueuer:{login:"nathanjohnpayne"},mergeQueue:{id:"QUEUE"},pullRequest:{id:"PRID",number:7}}}}}'
    fi
    exit "${STUB_QUEUE_ENQUEUE_RC:-0}"
  fi
  if [[ "$*" == *"implicitQueue:mergeQueue"* ]]; then
    queue_value="${STUB_MERGE_QUEUE:-null}"
    if [ "$queue_value" != null ]; then
      queue_value=$(jq -c '
        if (.configuration | type) != "object" then
          {id,repository:{nameWithOwner:"owner/repo"},configuration:{
            maximumEntriesToBuild,maximumEntriesToMerge,minimumEntriesToMerge,
            mergeMethod,mergingStrategy
          }}
        else {id,repository:{nameWithOwner:"owner/repo"},configuration} end
      ' <<<"$queue_value")
    fi
    jq -cn --arg login "${STUB_LOGIN:-nathanjohnpayne}" \
      --arg permission "${STUB_VIEWER_PERMISSION:-ADMIN}" \
      --arg owner_type "${STUB_OWNER_TYPE:-Organization}" \
      --arg branch "${STUB_DEFAULT_BRANCH:-main}" \
      --arg base "${STUB_LIVE_BASE_SHA:-livebase123}" \
      --argjson queue "$queue_value" \
      --argjson rule_count "${STUB_PROTECTION_RULE_COUNT:-1}" '
        {data:{viewer:{login:$login},repository:{
          nameWithOwner:"owner/repo",viewerPermission:$permission,
          owner:{__typename:$owner_type,login:"owner"},
          defaultBranchRef:{name:$branch,prefix:"refs/heads/",target:{oid:$base}},
          implicitQueue:$queue,explicitQueue:$queue,
          branchProtectionRules:{
            totalCount:$rule_count,pageInfo:{hasNextPage:false,endCursor:null},
            nodes:(if $rule_count == 1 then [{
              pattern:$branch,
              matchingRefs:{totalCount:1,pageInfo:{hasNextPage:false,endCursor:null},
                nodes:[{id:"REF_MAIN",name:$branch,prefix:"refs/heads/",target:{oid:$base}}]}
            }] else [] end)
          }
        }}}
      '
    exit 0
  fi
  if [[ "$*" == *"pullRequest(number:"* ]]; then
    if [ -n "${STUB_ARM_RACE_PR:-}" ]; then
      arm_pr="$STUB_ARM_RACE_PR"
    else
      arm_pr=$(cat "$STUB_DIR/last-pr.json")
    fi
    arm_pr=$(normalize_pr <<<"$arm_pr")
    if [[ "$*" == *"stack{id}"* ]]; then
      queue_entry=null
      if [ -f "$STUB_DIR/queue-enqueued" ]; then
        queue_entry='{"id":"ENTRY","jump":false,"state":"AWAITING_CHECKS","headCommit":{"oid":"abc123"},"baseCommit":{"oid":"livebase123"},"mergeQueue":{"id":"QUEUE"},"enqueuer":{"login":"nathanjohnpayne"},"pullRequest":{"id":"PRID","number":7}}'
      fi
      jq -cn --argjson pr "$arm_pr" --argjson entry "$queue_entry" '{data:{repository:{pullRequest:{
        id:"PRID",number:7,state:$pr.state,isDraft:$pr.isDraft,
        headRefOid:$pr.headRefOid,baseRefName:$pr.baseRefName,
        stack:null,mergeQueueEntry:$entry
      }}}}'
      exit 0
    fi
    jq -cn --argjson pr "$arm_pr" '{data:{repository:{pullRequest:$pr}}}'
    exit 0
  fi
  if [ "${STUB_MERGE_QUEUE_RC:-0}" -ne 0 ]; then
    echo "stub merge-queue lookup failed" >&2
    exit "$STUB_MERGE_QUEUE_RC"
  fi
  count=$(cat "$STUB_DIR/merge-queue-count")
  count=$((count + 1))
  echo "$count" > "$STUB_DIR/merge-queue-count"
  if [ "$count" -eq "${STUB_LATE_AFTER_QUEUE_AT:-0}" ]; then
    [ -z "${STUB_LATE_PR:-}" ] || printf '%s\n' "$STUB_LATE_PR" > "$STUB_DIR/late-pr.json"
    [ -z "${STUB_LATE_LABEL_PAGES:-}" ] || printf '%s\n' "$STUB_LATE_LABEL_PAGES" > "$STUB_DIR/late-label-pages.jsons"
  fi
  queue_value="${STUB_MERGE_QUEUE:-null}"
  if [[ " $* " == *" after=CURSOR "* ]] && [ -n "${STUB_MERGE_QUEUE_PAGE_TWO:-}" ]; then
    queue_value="$STUB_MERGE_QUEUE_PAGE_TWO"
  fi
  if [ "${STUB_MERGE_QUEUE_PRESENT_AT:-0}" -gt 0 ] \
     && [ "$count" -ge "$STUB_MERGE_QUEUE_PRESENT_AT" ]; then
    queue_value='{"id":"QUEUE"}'
  fi
  if [ -f "$STUB_DIR/queue-enqueued" ]; then
    if [ -n "${STUB_POST_ENQUEUE_QUEUE:-}" ]; then
      queue_value="$STUB_POST_ENQUEUE_QUEUE"
    else
      queue_value=$(printf '%s' "$queue_value" | jq -c '
        .entries = {
          totalCount:1,
          pageInfo:{hasNextPage:false,endCursor:null},
          nodes:[{
            id:"ENTRY",jump:false,state:"AWAITING_CHECKS",
            headCommit:{oid:"abc123"},baseCommit:{oid:"livebase123"},
            enqueuer:{login:"nathanjohnpayne"},
            pullRequest:{
              id:"PRID",number:7,state:"OPEN",isDraft:false,
              headRefOid:"abc123",baseRefName:"main",stack:null,
              author:{login:"nathanjohnpayne"},autoMergeRequest:null
            }
          }]
        }
      ')
    fi
  fi
  if [ "$queue_value" != null ]; then
    queue_value=$(jq -c '
      if (.configuration | type) != "object" and
        has("maximumEntriesToBuild") and has("maximumEntriesToMerge") and
        has("minimumEntriesToMerge") and has("mergeMethod") and
        has("mergingStrategy") then
        .configuration = {
          maximumEntriesToBuild,
          maximumEntriesToMerge,
          minimumEntriesToMerge,
          mergeMethod,
          mergingStrategy
        } |
        del(.maximumEntriesToBuild,.maximumEntriesToMerge,
          .minimumEntriesToMerge,.mergeMethod,.mergingStrategy)
      else . end |
      if (.entries | type) == "object" then
        .entries.pageInfo //= {hasNextPage:false,endCursor:null}
      else . end
    ' <<<"$queue_value")
  fi
  printf '{"data":{"repository":{"owner":{"__typename":"%s"},"mergeQueue":%s}}}\n' "${STUB_OWNER_TYPE:-Organization}" "$queue_value"
  exit 0
fi
if [ "$1" = "api" ] && [ "$2" = "repos/owner/repo" ]; then
  printf 'repo-view\n' >> "$STUB_DIR/events.log"
  if [ "${STUB_DEFAULT_BRANCH_RC:-0}" -ne 0 ]; then
    echo "stub default-branch lookup failed" >&2
    exit "$STUB_DEFAULT_BRANCH_RC"
  fi
  echo "${STUB_DEFAULT_BRANCH:-main}"
  exit 0
fi
if [ "$1" = "api" ] && [ "$2" = "repos/owner/repo/pulls/7/merge" ]; then
  payload=$(cat)
  printf 'api-merge %s\n' "$payload" >> "$STUB_DIR/merge.log"
  printf '%s\n' "${GH_TOKEN:-}" >> "$STUB_DIR/merge-token.log"
  direct_rc="${STUB_DIRECT_MERGE_RC:-${STUB_MERGE_RC:-0}}"
  if [ "$direct_rc" -eq 0 ]; then
    : > "$STUB_DIR/merge-issued"
    printf '{"merged":true,"sha":"merged123","message":"Pull Request successfully merged"}\n'
  else
    echo "stub direct merge rejected" >&2
  fi
  exit "$direct_rc"
fi
if [ "$1" = "api" ] && [ "$2" = "--paginate" ] \
  && [ "$3" = "repos/owner/repo/issues/7/labels?per_page=100" ]; then
  if [ -f "$STUB_DIR/late-label-pages.jsons" ]; then
    cat "$STUB_DIR/late-label-pages.jsons"
  else
    printf '%s\n' "${STUB_LABEL_PAGES:-[]}"
  fi
  exit 0
fi
if [ "$1" = "api" ] && [[ "$2" == repos/owner/repo/branches/*/protection ]]; then
  printf '%s\n' "$2" >> "$STUB_DIR/base-api.log"
  count=$(cat "$STUB_DIR/protection-count")
  count=$((count + 1))
  echo "$count" > "$STUB_DIR/protection-count"
  if [ "${STUB_PROTECTION_DRIFT_AT:-0}" -gt 0 ] \
     && [ "$count" -ge "$STUB_PROTECTION_DRIFT_AT" ]; then
    drift_value="${STUB_PROTECTION_DRIFT_VALUE:-}"
    [ -n "$drift_value" ] || \
      drift_value='{"required_status_checks":{"strict":false},"enforce_admins":{"enabled":true},"required_pull_request_reviews":null}'
    printf '%s\n' "$drift_value"
  else
    printf '%s\n' "${STUB_PROTECTION:?}"
  fi
  exit 0
fi
if [ "$1" = "api" ] && [[ "$2" == repos/owner/repo/branches/* ]]; then
  printf '%s\n' "$2" >> "$STUB_DIR/base-api.log"
  printf '%s\n' "${STUB_LIVE_BASE_SHA:-livebase123}"
  exit 0
fi
if [ "$1" = "api" ] && { [[ "$2" == repos/owner/repo/rulesets* ]] \
  || { [ "$2" = "--paginate" ] && [[ "$3" == repos/owner/repo/rulesets* ]]; }; }; then
  count=$(cat "$STUB_DIR/ruleset-count")
  count=$((count + 1))
  echo "$count" > "$STUB_DIR/ruleset-count"
  if [ "$count" -eq "${STUB_LATE_AFTER_RULESETS_AT:-0}" ]; then
    [ -z "${STUB_LATE_PR:-}" ] || printf '%s\n' "$STUB_LATE_PR" > "$STUB_DIR/late-pr.json"
    [ -z "${STUB_LATE_LABEL_PAGES:-}" ] || printf '%s\n' "$STUB_LATE_LABEL_PAGES" > "$STUB_DIR/late-label-pages.jsons"
  fi
  if [ "${STUB_RULESETS_PRESENT_AT:-0}" -gt 0 ] \
     && [ "$count" -ge "$STUB_RULESETS_PRESENT_AT" ]; then
    printf '%s\n' '[{"id":99}]'
  else
    printf '%s\n' "${STUB_RULESETS:-[]}"
  fi
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  if [ -f "$STUB_DIR/arm-disabled" ] \
     && [ "${STUB_READ_AFTER_DISABLE_RC:-0}" -ne 0 ]; then
    echo "stub post-disable PR read failed" >&2
    exit "$STUB_READ_AFTER_DISABLE_RC"
  fi
  count=$(cat "$STUB_DIR/read-count")
  count=$((count + 1))
  echo "$count" > "$STUB_DIR/read-count"
  printf 'pr-view-%s\n' "$count" >> "$STUB_DIR/events.log"
  response=""
  if [ -f "$STUB_DIR/late-pr.json" ] && [ ! -f "$STUB_DIR/merge-issued" ]; then
    if [ -f "$STUB_DIR/arm-disabled" ]; then
      response=$(jq -c '.autoMergeRequest = null' "$STUB_DIR/late-pr.json")
    else
      response=$(cat "$STUB_DIR/late-pr.json")
    fi
  elif [ -f "$STUB_DIR/merge-issued" ]; then
    response="${STUB_MERGED:-$STUB_FINAL}"
  elif [ "$count" -eq 1 ]; then
    if [ "${STUB_INITIAL_RC:-0}" -ne 0 ]; then
      echo "stub initial PR read failed" >&2
      exit "$STUB_INITIAL_RC"
    fi
    response="$STUB_INITIAL"
  elif [ "$count" -eq 2 ]; then
    response="${STUB_SECOND:-$STUB_INITIAL}"
  elif [ "$count" -eq 3 ]; then
    response="${STUB_THIRD:-${STUB_FINAL:-$STUB_INITIAL}}"
  elif [ "$count" -eq 4 ]; then
    response="${STUB_FOURTH:-${STUB_FINAL:-$STUB_INITIAL}}"
  else
    response="${STUB_FINAL:-$STUB_INITIAL}"
  fi
  response=$(normalize_pr <<<"$response")
  printf '%s\n' "$response" > "$STUB_DIR/last-pr.json"
  printf '%s\n' "$response"
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "merge" ]; then
  if [[ " $* " == *" --disable-auto "* ]] && [[ " $* " == *" --match-head-commit "* ]]; then
    echo "unexpected ineffective --match-head-commit on disable-auto" >&2
    exit 91
  fi
  printf 'merge\n' >> "$STUB_DIR/events.log"
  printf '%s\n' "$*" >> "$STUB_DIR/merge.log"
  printf '%s\n' "${GH_TOKEN:-}" >> "$STUB_DIR/merge-token.log"
  if [[ " $* " != *" --disable-auto "* ]]; then
    echo "unexpected gh pr merge; direct merges must use the non-enqueueing REST endpoint" >&2
    exit 92
  fi
  if [[ " $* " == *" --disable-auto "* ]] && [ "${STUB_MERGE_RC:-0}" -eq 0 ]; then
    : > "$STUB_DIR/arm-disabled"
  fi
  exit "${STUB_MERGE_RC:-0}"
fi
echo "unexpected gh call: $*" >&2
exit 90
STUB
chmod +x "$TMP/bin/gh"

for script in codex-review-check.sh merge-clearance-gate.sh review-feedback-accounting.sh resolve-pr-threads.sh required-head-checks.sh; do
  cat > "$TMP/root/scripts/$script" <<'STUB'
#!/usr/bin/env bash
name="${0##*/}"
case "$name" in
  codex-review-check.sh)
    printf 'head_pin=%s args=[%s]\n' "${CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD:-unset}" "$*" >> "${STUB_DIR:?}/readiness.log"
    exit "${STUB_READINESS_RC:-0}"
    ;;
  merge-clearance-gate.sh) exit "${STUB_GATE_RC:-0}" ;;
  review-feedback-accounting.sh)
    printf '%s\n' "${GH_TOKEN:-unset}" >> "${STUB_DIR:?}/accounting-token.log"
    exit "${STUB_ACCOUNTING_RC:-0}"
    ;;
  resolve-pr-threads.sh) exit "${STUB_THREADS_RC:-0}" ;;
  required-head-checks.sh)
    printf '%s\n' "$*" >> "${STUB_DIR:?}/required-checks.log"
    exit "${STUB_REQUIRED_CHECKS_RC:-0}"
    ;;
esac
STUB
  chmod +x "$TMP/root/scripts/$script"
done

cat > "$TMP/root/scripts/workflow/approval-independence-check.sh" <<'STUB'
#!/usr/bin/env bash
printf 'independence\n' >> "${STUB_DIR:?}/events.log"
printf 'read_count=%s args=[%s]\n' "$(cat "${STUB_DIR:?}/read-count")" "$*" >> "$STUB_DIR/independence.log"
printf '{"sharedAuthor":%s,"requiresExternalReview":%s}\n' \
  "${STUB_SHARED_AUTHOR:-false}" "${STUB_REQUIRES_EXTERNAL:-false}"
if [ -n "${STUB_INDEPENDENCE_STDERR:-}" ]; then
  printf '%s\n' "$STUB_INDEPENDENCE_STDERR" >&2
fi
exit "${STUB_INDEPENDENCE_RC:-0}"
STUB
chmod +x "$TMP/root/scripts/workflow/approval-independence-check.sh"

cat > "$TMP/root/scripts/workflow/resolve_base_policy.sh" <<'STUB'
#!/usr/bin/env bash
printf 'policy\n' >> "${STUB_DIR:?}/events.log"
printf '%s\n' "$*" >> "$STUB_DIR/policy.log"
if [ "${STUB_POLICY_RC:-0}" -ne 0 ]; then
  echo "stub policy resolution failed" >&2
  exit "$STUB_POLICY_RC"
fi
printf '%s\n' "$MERGEPATH_REPO_ROOT/policy.yml"
STUB
chmod +x "$TMP/root/scripts/workflow/resolve_base_policy.sh"

cat > "$TMP/root/scripts/workflow/armed-base-freshness.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  --status)
    printf '%s\n' "${GH_TOKEN:-}" >> "${STUB_DIR:?}/armed-status-token.log"
    status="${STUB_ARMED_STATUS-}"
    [ -n "$status" ] || status='{"active":false}'
    if [ -f "${STUB_DIR:?}/merge-claimed" ]; then
      status=$(jq -c '.mergeClaimed = true' <<<"$status")
    fi
    if [ -f "${STUB_DIR:?}/queue-claimed" ]; then
      status=$(jq -c '.queueClaimed = true | .queueClaim = {queue_id:"QUEUE",target_head:"abc123"}' <<<"$status")
    fi
    if [ -f "${STUB_DIR:?}/queue-released" ]; then
      status=$(jq -c '.queueReleased = true | .queueRelease = {queue_id:"QUEUE",entry_id:"ENTRY",target_head:"abc123"}' <<<"$status")
    fi
    printf '%s\n' "$status"
    ;;
  --claim-merge)
    printf '%s\n' "$*" >> "${STUB_DIR:?}/armed-claims.log"
    claim_rc="${STUB_ARMED_CLAIM_RC:-0}"
    if [ "$claim_rc" -eq 0 ]; then
      : > "$STUB_DIR/merge-claimed"
    fi
    exit "$claim_rc"
    ;;
  --claim-queue)
    printf '%s\n' "$*" >> "${STUB_DIR:?}/armed-claims.log"
    claim_rc="${STUB_ARMED_CLAIM_RC:-0}"
    if [ "$claim_rc" -eq 0 ]; then
      : > "$STUB_DIR/queue-claimed"
    fi
    exit "$claim_rc"
    ;;
  --release-queue)
    printf '%s\n' "$*" >> "${STUB_DIR:?}/armed-releases.log"
    release_rc="${STUB_ARMED_RELEASE_RC:-0}"
    if [ "$release_rc" -eq 0 ]; then
      : > "$STUB_DIR/queue-released"
    fi
    exit "$release_rc"
    ;;
  --terminal)
    printf '%s\n' "$*" >> "${STUB_DIR:?}/armed-terminals.log"
    printf '%s\n' "${GH_TOKEN:-}" >> "$STUB_DIR/armed-terminal-token.log"
    printf 'terminal\n' >> "$STUB_DIR/events.log"
    exit 0
    ;;
  *)
    echo "unexpected armed-base-freshness stub call: $*" >&2
    exit 90
    ;;
esac
STUB
chmod +x "$TMP/root/scripts/workflow/armed-base-freshness.sh"

# Execute the shipping workflow step itself rather than only grepping its
# shape. The extraction is bounded by the next job separator and dedents the
# literal run block exactly as Actions will hand it to bash.
WORKFLOW_RETRACTION="$TMP/workflow-retraction.sh"
awk '
  /- name: Retract durable auto-merge/ {in_step=1}
  in_step && /^        run: \|/ {in_run=1; next}
  in_run && /^  # ─/ {exit}
  in_run && /^          / {sub(/^          /, ""); print; next}
  in_run && /^[[:space:]]*$/ {print; next}
  in_run {exit}
' "$ROOT/.github/workflows/agent-review.yml" > "$WORKFLOW_RETRACTION"
[ -s "$WORKFLOW_RETRACTION" ] || {
  echo "FAIL: could not extract durable workflow retraction step" >&2
  exit 1
}
chmod +x "$WORKFLOW_RETRACTION"

# Execute the literal workflow block from a checkout that deliberately carries
# an old/poison continuation helper. The first-rollout test must fail if the
# self-contained retraction ever starts depending on the new helper again.
mkdir -p "$TMP/old-trusted-checkout/scripts/workflow"
cat > "$TMP/old-trusted-checkout/scripts/workflow/approval-merge-continuation.sh" <<'STUB'
#!/usr/bin/env bash
echo "poison old helper invoked" >&2
exit 99
STUB
chmod +x "$TMP/old-trusted-checkout/scripts/workflow/approval-merge-continuation.sh"

PASS=0
FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

BASE='{"state":"OPEN","isDraft":false,"isCrossRepository":false,"headRefOid":"abc123","baseRefName":"main","baseRefOid":"base123","url":"https://example.test/pr/7","body":"Authoring-Agent: codex","labels":[],"author":{"login":"outside-contributor"},"autoMergeRequest":null,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE"}'
QUEUE_PROTECTION='{"required_status_checks":{"strict":true,"contexts":["Label Gate","Self-Review Required","CodeRabbit unresolved blocking findings","Codex P1 unresolved threads","Merge clearance gate","lint"],"checks":[{"context":"Label Gate","app_id":15368},{"context":"Self-Review Required","app_id":15368},{"context":"CodeRabbit unresolved blocking findings","app_id":15368},{"context":"Codex P1 unresolved threads","app_id":15368},{"context":"Merge clearance gate","app_id":15368},{"context":"lint","app_id":15368}]},"enforce_admins":{"enabled":true},"required_pull_request_reviews":{"dismiss_stale_reviews":true,"bypass_pull_request_allowances":null},"required_conversation_resolution":{"enabled":true}}'
SHARED_BASE=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
DEPENDABOT_BASE=$(jq -c '
  .author.login = "dependabot[bot]" |
  .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}
' <<<"$BASE")

run_case() {
  local -a subject_args=(7 owner/repo)
  local stub_initial stub_second stub_third stub_fourth stub_final
  local stub_armed_status stub_protection
  case "${STUB_SUBJECT_MODE:-}" in
    disarm) subject_args=(--disarm-shared-author-only 7 owner/repo) ;;
    armed) subject_args=(--armed-intent 7 owner/repo) ;;
  esac
  stub_initial="${STUB_INITIAL:-$BASE}"
  stub_final="${STUB_FINAL:-$stub_initial}"
  stub_second="${STUB_SECOND:-$stub_initial}"
  stub_third="${STUB_THIRD:-$stub_final}"
  stub_fourth="${STUB_FOURTH:-$stub_final}"
  stub_armed_status="${STUB_ARMED_STATUS:-}"
  [ -n "$stub_armed_status" ] || stub_armed_status='{"active":false}'
  stub_armed_status=$(printf '%s' "$stub_armed_status" | jq -c '
    if .active == true and ((.intent | type) != "object") then
      .intent = {
        source_auto_merge_event_id:"AME_SOURCE",
        source_auto_merge_event_created_at:"2026-08-30T00:00:00Z",
        pr_author:"nathanjohnpayne",
        enabled_by:"nathanjohnpayne"
      }
    else . end
  ')
  stub_protection="${STUB_PROTECTION:-}"
  [ -n "$stub_protection" ] || \
    stub_protection="$QUEUE_PROTECTION"
  : > "$TMP/read-count"
  echo 0 > "$TMP/read-count"
  : > "$TMP/merge.log"
  : > "$TMP/merge-token.log"
  : > "$TMP/queue-enqueue.log"
  : > "$TMP/queue-enqueue-token.log"
  : > "$TMP/readiness.log"
  : > "$TMP/required-checks.log"
  : > "$TMP/independence.log"
  : > "$TMP/policy.log"
  : > "$TMP/events.log"
  : > "$TMP/accounting-token.log"
  : > "$TMP/armed-claims.log"
  : > "$TMP/armed-releases.log"
  : > "$TMP/armed-terminals.log"
  : > "$TMP/armed-status-token.log"
  : > "$TMP/armed-terminal-token.log"
  : > "$TMP/base-api.log"
  echo 0 > "$TMP/ruleset-count"
  echo 0 > "$TMP/protection-count"
  echo 0 > "$TMP/merge-queue-count"
  rm -f "$TMP/merge-issued" "$TMP/merge-issued.previous" "$TMP/merge-claimed" \
    "$TMP/queue-claimed" "$TMP/queue-enqueued" \
    "$TMP/queue-released" \
    "$TMP/late-pr.json" "$TMP/late-label-pages.jsons" "$TMP/arm-disabled" \
    "$TMP/last-pr.json"
  printf 'author_identity: %s\n' "${STUB_EXPECTED_AUTHOR:-nathanjohnpayne}" > "$TMP/root/policy.yml"
  printf 'author_identity: %s\n' "${STUB_TRUSTED_AUTHOR:-${STUB_EXPECTED_AUTHOR:-nathanjohnpayne}}" > "$TMP/root/.github/review-policy.yml"
  PATH="$TMP/bin:$PATH" STUB_DIR="$TMP" MERGEPATH_REPO_ROOT="$TMP/root" \
    GH_TOKEN="${TEST_AMBIENT_GH_TOKEN:-${STUB_SUBJECT_TOKEN:-author-token}}" \
    ACCOUNTING_GH_TOKEN="${TEST_ACCOUNTING_GH_TOKEN:-}" \
    MERGEPATH_PROTECTIVE_TOKEN="${STUB_PROTECTIVE_TOKEN-workflow-token}" \
    MERGEPATH_PROTECTIVE_RETRACTION_DONE="${STUB_PROTECTIVE_DONE:-1}" \
    MERGEPATH_DEFER_AUTHORIZED_ARM="${STUB_DEFER_AUTHORIZED_ARM:-0}" \
    STUB_INITIAL="$stub_initial" STUB_SECOND="$stub_second" \
    STUB_THIRD="$stub_third" STUB_FOURTH="$stub_fourth" STUB_FINAL="$stub_final" \
    STUB_INITIAL_RC="${STUB_INITIAL_RC:-0}" \
    STUB_READINESS_RC="${STUB_READINESS_RC:-0}" STUB_GATE_RC="${STUB_GATE_RC:-0}" \
    STUB_ACCOUNTING_RC="${STUB_ACCOUNTING_RC:-0}" \
    STUB_THREADS_RC="${STUB_THREADS_RC:-0}" STUB_LOGIN="${STUB_LOGIN:-nathanjohnpayne}" \
    STUB_REQUIRED_CHECKS_RC="${STUB_REQUIRED_CHECKS_RC:-0}" \
    STUB_INDEPENDENCE_RC="${STUB_INDEPENDENCE_RC:-0}" \
    STUB_INDEPENDENCE_STDERR="${STUB_INDEPENDENCE_STDERR:-}" \
    STUB_SHARED_AUTHOR="${STUB_SHARED_AUTHOR:-false}" \
    STUB_REQUIRES_EXTERNAL="${STUB_REQUIRES_EXTERNAL:-false}" \
    STUB_POLICY_RC="${STUB_POLICY_RC:-0}" \
    STUB_DEFAULT_BRANCH="${STUB_DEFAULT_BRANCH:-main}" \
    STUB_DEFAULT_BRANCH_RC="${STUB_DEFAULT_BRANCH_RC:-0}" \
    STUB_LOGIN_RC="${STUB_LOGIN_RC:-0}" STUB_MERGE_RC="${STUB_MERGE_RC:-0}" \
    STUB_LIVE_BASE_SHA="${STUB_LIVE_BASE_SHA:-livebase123}" \
    STUB_PROTECTION="$stub_protection" \
    STUB_PROTECTION_DRIFT_AT="${STUB_PROTECTION_DRIFT_AT:-0}" \
    STUB_PROTECTION_DRIFT_VALUE="${STUB_PROTECTION_DRIFT_VALUE:-}" \
    STUB_RULESETS="${STUB_RULESETS:-[]}" \
    STUB_RULESETS_PRESENT_AT="${STUB_RULESETS_PRESENT_AT:-0}" \
    STUB_MERGE_QUEUE="${STUB_MERGE_QUEUE:-null}" \
    STUB_MERGE_QUEUE_PAGE_TWO="${STUB_MERGE_QUEUE_PAGE_TWO:-}" \
    STUB_MERGE_QUEUE_RC="${STUB_MERGE_QUEUE_RC:-0}" \
    STUB_MERGE_QUEUE_PRESENT_AT="${STUB_MERGE_QUEUE_PRESENT_AT:-0}" \
    STUB_POST_ENQUEUE_QUEUE="${STUB_POST_ENQUEUE_QUEUE:-}" \
    STUB_OWNER_TYPE="${STUB_OWNER_TYPE:-Organization}" \
    STUB_VIEWER_PERMISSION="${STUB_VIEWER_PERMISSION:-ADMIN}" \
    STUB_PROTECTION_RULE_COUNT="${STUB_PROTECTION_RULE_COUNT:-1}" \
    STUB_DIRECT_MERGE_RC="${STUB_DIRECT_MERGE_RC:-${STUB_MERGE_RC:-0}}" \
    STUB_READ_AFTER_DISABLE_RC="${STUB_READ_AFTER_DISABLE_RC:-0}" \
    STUB_LABEL_PAGES="${STUB_LABEL_PAGES:-[]}" \
    STUB_LATE_AFTER_RULESETS_AT="${STUB_LATE_AFTER_RULESETS_AT:-0}" \
    STUB_LATE_AFTER_QUEUE_AT="${STUB_LATE_AFTER_QUEUE_AT:-0}" \
    STUB_LATE_PR="${STUB_LATE_PR:-}" \
    STUB_LATE_LABEL_PAGES="${STUB_LATE_LABEL_PAGES:-}" \
    STUB_ARM_RACE_PR="${STUB_ARM_RACE_PR:-}" \
    STUB_ARMED_STATUS="$stub_armed_status" \
    STUB_ARMED_CLAIM_RC="${STUB_ARMED_CLAIM_RC:-0}" \
    STUB_ARMED_RELEASE_RC="${STUB_ARMED_RELEASE_RC:-0}" \
    STUB_QUEUE_ENQUEUE_RC="${STUB_QUEUE_ENQUEUE_RC:-0}" \
    STUB_QUEUE_ENQUEUE_BODY="${STUB_QUEUE_ENQUEUE_BODY:-}" \
    STUB_MERGED="${STUB_MERGED:-$stub_final}" \
    bash "$TMP/subject.sh" "${subject_args[@]}" >"$TMP/subject.out" 2>&1
}

run_workflow_retraction_case() {
  local stub_initial stub_final
  stub_initial="${STUB_INITIAL:-$BASE}"
  stub_final="${STUB_FINAL:-$stub_initial}"
  echo 0 > "$TMP/read-count"
  : > "$TMP/merge.log"
  : > "$TMP/events.log"
  : > "$TMP/workflow-output"
  (
    cd "$TMP/old-trusted-checkout"
    PATH="$TMP/bin:$PATH" STUB_DIR="$TMP" \
      STUB_INITIAL="$stub_initial" STUB_FINAL="$stub_final" \
      STUB_SECOND="${STUB_SECOND:-$stub_initial}" \
      STUB_MERGE_RC="${STUB_MERGE_RC:-0}" \
      STUB_LABEL_PAGES="${STUB_LABEL_PAGES:-[]}" \
      AUTHOR_IDENTITY="${STUB_WORKFLOW_AUTHOR_IDENTITY-}" \
      SNAPSHOT_CURRENT="${STUB_WORKFLOW_SNAPSHOT_CURRENT:-true}" \
      EVENT_HEAD="${STUB_WORKFLOW_EVENT_HEAD:-abc123}" \
      EVENT_BASE_REF="${STUB_WORKFLOW_EVENT_BASE_REF:-main}" \
      EVENT_BASE_SHA="${STUB_WORKFLOW_EVENT_BASE_SHA:-base123}" \
      GITHUB_OUTPUT="$TMP/workflow-output" \
      PR_NUMBER=7 REPO=owner/repo \
      bash "$WORKFLOW_RETRACTION" >"$TMP/workflow.out" 2>&1
  )
}

assert_not_ready() {
  local label="$1"
  set +e
  run_case
  rc=$?
  set -e
  if [ "$rc" -eq 4 ] && [ ! -s "$TMP/merge.log" ]; then pass "$label"; else fail "$label (rc=$rc)"; fi
}

reset_fixtures() {
  unset STUB_INITIAL STUB_FINAL STUB_INITIAL_RC STUB_READINESS_RC STUB_GATE_RC
  unset STUB_ACCOUNTING_RC STUB_THREADS_RC STUB_LOGIN STUB_LOGIN_RC
  unset STUB_MERGE_RC STUB_EXPECTED_AUTHOR STUB_REQUIRED_CHECKS_RC
  unset STUB_INDEPENDENCE_RC STUB_SHARED_AUTHOR STUB_REQUIRES_EXTERNAL
  unset STUB_INDEPENDENCE_STDERR
  unset STUB_SUBJECT_MODE STUB_POLICY_RC STUB_WORKFLOW_AUTHOR_IDENTITY
  unset STUB_SECOND STUB_THIRD STUB_FOURTH STUB_DEFAULT_BRANCH STUB_DEFAULT_BRANCH_RC
  unset STUB_WORKFLOW_SNAPSHOT_CURRENT STUB_WORKFLOW_EVENT_HEAD
  unset STUB_WORKFLOW_EVENT_BASE_REF STUB_WORKFLOW_EVENT_BASE_SHA STUB_TRUSTED_AUTHOR
  unset STUB_SUBJECT_TOKEN STUB_PROTECTIVE_TOKEN
  unset STUB_PROTECTIVE_DONE
  unset STUB_DEFER_AUTHORIZED_ARM STUB_LIVE_BASE_SHA STUB_PROTECTION
  unset STUB_PROTECTION_DRIFT_AT STUB_PROTECTION_DRIFT_VALUE
  unset STUB_RULESETS STUB_RULESETS_PRESENT_AT STUB_MERGE_QUEUE STUB_MERGE_QUEUE_PAGE_TWO STUB_MERGE_QUEUE_RC STUB_MERGE_QUEUE_PRESENT_AT
  unset STUB_POST_ENQUEUE_QUEUE
  unset STUB_OWNER_TYPE STUB_QUEUE_ENQUEUE_RC STUB_QUEUE_ENQUEUE_BODY STUB_ARMED_RELEASE_RC
  unset STUB_VIEWER_PERMISSION STUB_PROTECTION_RULE_COUNT
  unset STUB_DIRECT_MERGE_RC STUB_READ_AFTER_DISABLE_RC STUB_LABEL_PAGES
  unset STUB_LATE_AFTER_RULESETS_AT STUB_LATE_PR STUB_LATE_LABEL_PAGES
  unset STUB_LATE_AFTER_QUEUE_AT STUB_ARM_RACE_PR
  unset STUB_ARMED_STATUS STUB_ARMED_CLAIM_RC STUB_MERGED
  unset TEST_AMBIENT_GH_TOKEN TEST_ACCOUNTING_GH_TOKEN
}

reset_fixtures
STUB_PROTECTIVE_TOKEN=""
set +e
run_case
missing_protective_token_rc=$?
set -e
if [ "$missing_protective_token_rc" -eq 3 ] \
   && [ "$(cat "$TMP/read-count")" -eq 0 ] \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'requires a separate workflow token for exit cleanup' "$TMP/subject.out"; then
  pass "normal continuation rejects a missing protective token before live work"
else
  fail "normal continuation ran without guaranteed workflow-token cleanup (rc=$missing_protective_token_rc)"
fi

reset_fixtures
STUB_PROTECTIVE_DONE=0
set +e
run_case
missing_protective_pass_rc=$?
set -e
if [ "$missing_protective_pass_rc" -eq 3 ] \
   && [ "$(cat "$TMP/read-count")" -eq 0 ] \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'requires a successful workflow-token protective retraction first' "$TMP/subject.out"; then
  pass "normal continuation rejects a missing protective pass before live work"
else
  fail "normal continuation ran without its prerequisite protective pass (rc=$missing_protective_pass_rc)"
fi

# #1094 / Codex round 4: approval continuation is the non-Dependabot lane.
# Its scheduled and workflow-run callers enumerate every approved PR, so the
# helper itself must preserve Dependabot's dedicated durable auto-merge request
# even when a caller forgets to pre-filter the author class.
reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL="$DEPENDABOT_BASE"
STUB_FINAL="$DEPENDABOT_BASE"
if run_case \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'Dependabot PR is owned by the dedicated auto-merge lane' "$TMP/subject.out"; then
  pass "protective-only continuation preserves Dependabot's dedicated durable arm"
else
  fail "protective-only continuation disabled or reclassified Dependabot auto-merge"
fi

reset_fixtures
STUB_INITIAL="$DEPENDABOT_BASE"
STUB_FINAL="$DEPENDABOT_BASE"
if run_case \
   && [ ! -s "$TMP/merge.log" ] \
   && [ ! -s "$TMP/readiness.log" ] \
   && grep -Fq 'Dependabot PR is owned by the dedicated auto-merge lane' "$TMP/subject.out"; then
  pass "normal approval continuation defers Dependabot to its dedicated lane"
else
  fail "normal approval continuation interfered with Dependabot's dedicated lane"
fi

reset_fixtures
STUB_INITIAL_RC=1
STUB_SECOND="$DEPENDABOT_BASE"
set +e
run_case
dependabot_failed_read_rc=$?
set -e
if [ "$dependabot_failed_read_rc" -eq 3 ] \
   && [ "$(cat "$TMP/read-count")" -eq 2 ] \
   && [ ! -s "$TMP/merge.log" ]; then
  pass "failed initial read cannot make exit cleanup disable a later Dependabot snapshot"
else
  fail "exit cleanup disabled Dependabot after an initial read failure (rc=$dependabot_failed_read_rc)"
fi

reset_fixtures
STUB_INITIAL='{}'
STUB_SECOND="$DEPENDABOT_BASE"
set +e
run_case
dependabot_malformed_read_rc=$?
set -e
if [ "$dependabot_malformed_read_rc" -eq 3 ] \
   && [ "$(cat "$TMP/read-count")" -eq 2 ] \
   && [ ! -s "$TMP/merge.log" ]; then
  pass "malformed initial metadata cannot make exit cleanup disable Dependabot"
else
  fail "exit cleanup disabled Dependabot after malformed initial metadata (rc=$dependabot_malformed_read_rc)"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL=$(jq -c '
  .author.login = "dependabot[bot]-lookalike" |
  .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}
' <<<"$BASE")
STUB_SECOND="$STUB_INITIAL"
STUB_THIRD=$(jq -c '.autoMergeRequest = null' <<<"$STUB_INITIAL")
STUB_FINAL="$STUB_THIRD"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out"; then
  pass "Dependabot lookalike logins remain inside protective retraction"
else
  fail "Dependabot exemption matched more than the exact native bot login"
fi

reset_fixtures
STUB_READINESS_RC=1
assert_not_ready "missing registered approval or incomplete current-head CI/annex defers without arming"

# #1070: every continuation re-entry must enforce the CONFIGURED required
# head-check list, not just the branch-protection-derived readiness above.
# The premise of that list is that the extra check is NOT branch-protected,
# so without this a repo-lint completion could arm auto-merge before the
# configured check appears or completes.
reset_fixtures
STUB_REQUIRED_CHECKS_RC=1
assert_not_ready "a configured required head check that is not green defers without arming"

reset_fixtures
STUB_REQUIRED_CHECKS_RC=3
set +e
run_case
rhc_rc=$?
set -e
if [ "$rhc_rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "an indeterminate required-head-check read is an infra error, not a pass"
else
  fail "indeterminate required-head-check read must exit 3 without arming (rc=$rhc_rc)"
fi

reset_fixtures
if run_case && grep -q -- "--verify --sha abc123" "$TMP/required-checks.log"; then
  pass "the configured list is verified against the pinned head sha"
else
  fail "continuation must verify the configured list against the evaluated head (log: $(cat "$TMP/required-checks.log" 2>/dev/null))"
fi

reset_fixtures
STUB_GATE_RC=1
assert_not_ready "pending threshold-aware external gate defers without arming"

reset_fixtures
STUB_INITIAL=$(jq -c '.labels = [{"name":"human-hold"}]' <<<"$BASE")
assert_not_ready "blocking label defers before gate work"

reset_fixtures
STUB_INITIAL=$(jq -c '.labels = [{"name":"documentation"}]' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
if run_case \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out"; then
  pass "non-blocking labels remain merge-eligible"
else
  fail "shared blocking-label policy must not reject unrelated labels"
fi

reset_fixtures
STUB_ACCOUNTING_RC=1
assert_not_ready "unaccounted feedback defers without arming"

reset_fixtures
STUB_ACCOUNTING_RC=2
set +e
run_case
rc=$?
set -e
if [ "$rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "feedback-accounting infrastructure failure surfaces as an error"
else
  fail "feedback-accounting infrastructure failure must exit 3 (rc=$rc)"
fi

reset_fixtures
STUB_THREADS_RC=3
assert_not_ready "unresolved conversations defer without arming"

reset_fixtures
STUB_FINAL=$(jq -c '.headRefOid = "def456"' <<<"$BASE")
assert_not_ready "head drift during evaluation defers without arming"

reset_fixtures
STUB_FINAL=$(jq -c '.baseRefName = "release" | .baseRefOid = "base456"' <<<"$BASE")
assert_not_ready "same-head base retarget during evaluation defers without arming"

reset_fixtures
STUB_FINAL=$(jq -c '.baseRefOid = "base456"' <<<"$BASE")
assert_not_ready "same-head base advance during evaluation defers without arming"

reset_fixtures
STUB_THIRD=$(jq -c 'del(.labels)' <<<"$BASE")
STUB_FINAL="$BASE"
set +e
run_case
malformed_final_rc=$?
set -e
if [ "$malformed_final_rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'final PR readback is malformed' "$TMP/subject.out"; then
  pass "malformed final readiness metadata fails closed before independence"
else
  fail "malformed final readiness metadata escaped validation (rc=$malformed_final_rc)"
fi

# #1094: the final continuation must not trust the approval event's immutable
# body snapshot. Revalidate live approval independence after the authoritative
# PR re-read, and distinguish a definitive ineligible approval from an
# indeterminate API/config result.
reset_fixtures
STUB_INDEPENDENCE_RC=1
assert_not_ready "a live same-agent approval after a PR-body edit defers without arming"

reset_fixtures
STUB_INDEPENDENCE_STDERR="benign independence diagnostic"
if run_case \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out"; then
  pass "benign approval-independence stderr cannot corrupt successful JSON"
else
  fail "approval-independence stderr contaminated successful JSON"
fi

reset_fixtures
STUB_INDEPENDENCE_RC=1
STUB_INDEPENDENCE_STDERR="independence failure diagnostic sentinel"
set +e
run_case
independence_diagnostic_rc=$?
set -e
if [ "$independence_diagnostic_rc" -eq 4 ] \
   && grep -Fq 'independence failure diagnostic sentinel' "$TMP/subject.out"; then
  pass "approval-independence failures preserve their stderr diagnostic"
else
  fail "approval-independence failure stderr was lost (rc=$independence_diagnostic_rc)"
fi

reset_fixtures
STUB_INDEPENDENCE_RC=3
set +e
run_case
independence_rc=$?
set -e
if [ "$independence_rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "an indeterminate live approval-independence read fails closed"
else
  fail "indeterminate approval independence must exit 3 without arming (rc=$independence_rc)"
fi

reset_fixtures
STUB_FINAL="$BASE"
if run_case \
   && grep -Fq 'head_pin=1 args=[--approval-readiness-only 7 owner/repo]' "$TMP/readiness.log" \
   && grep -Fq 'read_count=3 args=[--repo owner/repo --pr 7 --head abc123 --base-ref main --base-sha base123 --merge-login nathanjohnpayne]' "$TMP/independence.log" \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 pr-view-3 independence pr-view-4 pr-view-5 " ]; then
  pass "final metadata and pinned live independence end in stable unarmed readiness"
else
  fail "continuation safety order drifted (events: $(tr '\n' ' ' < "$TMP/events.log"); readiness: $(cat "$TMP/readiness.log" 2>/dev/null || true); independence: $(cat "$TMP/independence.log" 2>/dev/null || true); merge: $(cat "$TMP/merge.log" 2>/dev/null || true); output: $(cat "$TMP/subject.out" 2>/dev/null || true))"
fi

reset_fixtures
STUB_FOURTH=$(jq -c '.body = 7' <<<"$BASE")
STUB_FINAL="$BASE"
set +e
run_case
malformed_post_independence_rc=$?
set -e
if [ "$malformed_post_independence_rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'post-independence PR readback is malformed' "$TMP/subject.out"; then
  pass "malformed post-independence metadata fails closed and stays unarmed"
else
  fail "malformed post-independence metadata escaped validation (rc=$malformed_post_independence_rc)"
fi

reset_fixtures
STUB_INITIAL="$BASE"
STUB_SECOND="$BASE"
STUB_THIRD="$BASE"
STUB_FOURTH=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:06Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(cat "$TMP/merge-token.log")" = "workflow-token" ] \
   && grep -Fq 'post-independence auto-merge retraction verified' "$TMP/subject.out" \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out"; then
  pass "stable readiness scrubs an arm that appears after independence"
else
  fail "stable readiness preserved a late durable arm or used the author token"
fi

# The post-independence snapshot can be clear while an overlapping rollout
# arms auto-merge immediately afterward. The EXIT pass is the last independent
# observation and must turn ambiguous cleanup into a fail-closed error.
reset_fixtures
STUB_FOURTH="$BASE"
STUB_FINAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:07Z"}' <<<"$BASE")
set +e
run_case
post_snapshot_arm_rc=$?
set -e
if [ "$post_snapshot_arm_rc" -eq 6 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(cat "$TMP/merge-token.log")" = "workflow-token" ] \
   && grep -Fq 'could not retract the latest arm before exit' "$TMP/subject.out"; then
  pass "EXIT cleanup catches an arm created after the post-independence snapshot"
else
  fail "EXIT cleanup stranded or silently accepted a post-snapshot arm (rc=$post_snapshot_arm_rc)"
fi

# The head-only merge precondition cannot bind a same-head base transition.
# Observe it after the independence helper returns and stay unarmed; a trailing
# workflow-token pass protects against an overlapping legacy arm.
for post_independence_drift in state draft head base-advance retarget author labels body; do
  reset_fixtures
  STUB_INITIAL="$BASE"
  STUB_SECOND="$BASE"
  STUB_THIRD="$BASE"
  case "$post_independence_drift" in
    state)
      drifted=$(jq -c '.state = "CLOSED"' <<<"$BASE")
      ;;
    draft)
      drifted=$(jq -c '.isDraft = true' <<<"$BASE")
      ;;
    head)
      drifted=$(jq -c '.headRefOid = "def456"' <<<"$BASE")
      ;;
    base-advance)
      drifted=$(jq -c '.baseRefOid = "base456"' <<<"$BASE")
      ;;
    retarget)
      drifted=$(jq -c '.baseRefName = "release" | .baseRefOid = "base999"' <<<"$BASE")
      ;;
    author)
      drifted=$(jq -c '.author.login = "changed-contributor"' <<<"$BASE")
      ;;
    labels)
      drifted=$(jq -c '.labels = [{"name":"human-hold"}]' <<<"$BASE")
      ;;
    body)
      drifted=$(jq -c '.body = "Authoring-Agent: cursor"' <<<"$BASE")
      ;;
  esac
  STUB_FOURTH="$drifted"
  STUB_FINAL="$drifted"
  set +e
  run_case
  post_independence_rc=$?
  set -e
  if [ "$post_independence_rc" -eq 4 ] \
     && [ ! -s "$TMP/merge.log" ] \
     && grep -Fq 'mutable PR metadata changed after approval-independence evaluation' "$TMP/subject.out"; then
    pass "post-independence $post_independence_drift defers without a durable arm"
  else
    fail "post-independence $post_independence_drift escaped the base-policy boundary (rc=$post_independence_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
  fi
done

reset_fixtures
STUB_INITIAL="$SHARED_BASE"
set +e
run_case
shared_phase4_rc=$?
set -e
if [ "$shared_phase4_rc" -eq 4 ] && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'shared-author PR requires a one-shot author merge' "$TMP/subject.out"; then
  pass "shared-author approval cannot leave mutable-state auto-merge armed"
else
  fail "shared-author path must stop before gh pr merge (rc=$shared_phase4_rc)"
fi

reset_fixtures
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
set +e
run_case
armed_shared_phase4_rc=$?
set -e
if [ "$armed_shared_phase4_rc" -eq 4 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 pr-view-4 " ] \
   && [ ! -s "$TMP/readiness.log" ]; then
  pass "shared-author re-entry retracts a pre-existing arm before readiness work"
else
  fail "pre-existing shared-author auto-merge arm was not retracted first (rc=$armed_shared_phase4_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

reset_fixtures
STUB_INITIAL="$SHARED_BASE"
set +e
run_case
shared_under_threshold_rc=$?
set -e
if [ "$shared_under_threshold_rc" -eq 4 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "under-threshold shared-author approval remains valid but uses a one-shot merge"
else
  fail "under-threshold shared-author PR left a durable auto-merge path (rc=$shared_under_threshold_rc)"
fi

reset_fixtures
STUB_SHARED_AUTHOR=false
STUB_REQUIRES_EXTERNAL=true
if run_case \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out"; then
  pass "native non-shared Phase 4 readiness also stays unarmed without a base CAS"
else
  fail "native non-shared Phase 4 readiness created a head-only durable arm"
fi

# An invalidated shared-author run must retract an old arm before any early
# readiness exit. This is the same-head under-threshold -> Phase 4 transition
# that an approval-triggered auto-merge job otherwise skips as ineligible.
for early_failure in draft readiness independence; do
  reset_fixtures
  STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
  STUB_FINAL="$SHARED_BASE"
  case "$early_failure" in
    draft) STUB_INITIAL=$(jq -c '.isDraft = true' <<<"$STUB_INITIAL") ;;
    readiness) STUB_READINESS_RC=1 ;;
    independence) STUB_INDEPENDENCE_RC=1 ;;
  esac
  set +e
  run_case
  early_failure_rc=$?
  set -e
  if [ "$early_failure_rc" -eq 4 ] \
     && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
     && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 pr-view-4 " ]; then
    pass "shared-author $early_failure invalidation retracts the existing arm before exiting"
  else
    fail "shared-author $early_failure invalidation did not retract first (rc=$early_failure_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
  fi
done

# A shared-author run must also perform the last-moment protective pass. This
# covers an older first-rollout invocation that arms after this invocation's
# pre-evaluation readback but before the shared-author stop.
reset_fixtures
STUB_INITIAL="$SHARED_BASE"
STUB_SECOND="$SHARED_BASE"
STUB_THIRD=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:02Z"}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
set +e
run_case
shared_late_arm_rc=$?
set -e
if [ "$shared_late_arm_rc" -eq 4 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 pr-view-3 merge pr-view-4 " ]; then
  pass "a shared-author stop retracts an arm created after pre-evaluation"
else
  fail "shared-author final cleanup stranded a late arm (rc=$shared_late_arm_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

# An overlapping continuation can create an arm while this invocation is
# inside an expensive readiness gate. Every normal-mode not-ready exit performs
# one final live protective pass, so a base-policy transition cannot inherit
# that arm without reclassification.
reset_fixtures
STUB_READINESS_RC=1
STUB_INITIAL="$BASE"
STUB_SECOND="$BASE"
STUB_THIRD=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:02Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
set +e
run_case
late_arm_not_ready_rc=$?
set -e
if [ "$late_arm_not_ready_rc" -eq 4 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 pr-view-3 merge pr-view-4 " ]; then
  pass "a late arm is retracted before an early normal-mode not-ready exit"
else
  fail "normal-mode not-ready cleanup stranded a late arm (rc=$late_arm_not_ready_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

# Infrastructure failures use the same trailing workflow-token pass. The
# author token remains untrusted for protective writes, and no unexpected gate
# rc may strand an arm created by an older overlapping continuation.
for infra_gate in readiness clearance accounting threads required-checks independence; do
  reset_fixtures
  STUB_INITIAL="$BASE"
  STUB_SECOND="$BASE"
  STUB_FINAL="$BASE"
  late_arm=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:04Z"}' <<<"$BASE")
  case "$infra_gate" in
    readiness) STUB_READINESS_RC=2; STUB_THIRD="$late_arm" ;;
    clearance) STUB_GATE_RC=2; STUB_THIRD="$late_arm" ;;
    accounting) STUB_ACCOUNTING_RC=2; STUB_THIRD="$late_arm" ;;
    threads) STUB_THREADS_RC=2; STUB_THIRD="$late_arm" ;;
    required-checks) STUB_REQUIRED_CHECKS_RC=2; STUB_THIRD="$late_arm" ;;
    independence)
      STUB_INDEPENDENCE_RC=2
      STUB_THIRD="$BASE"
      STUB_FOURTH="$late_arm"
      ;;
  esac
  set +e
  run_case
  late_arm_infra_rc=$?
  set -e
  if [ "$late_arm_infra_rc" -eq 3 ] \
     && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
     && [ "$(cat "$TMP/merge-token.log")" = "workflow-token" ]; then
    pass "$infra_gate infrastructure exit retracts a late arm with the workflow token"
  else
    fail "$infra_gate infrastructure cleanup stranded a late arm or used the wrong token (rc=$late_arm_infra_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
  fi
done

# The final live snapshot is itself the authority when it reveals base drift.
# Retract its arm directly before deferring; a second free-floating read could
# otherwise miss the exact tuple that was just found unsafe.
reset_fixtures
STUB_INITIAL="$BASE"
STUB_SECOND="$BASE"
STUB_THIRD=$(jq -c '.baseRefOid = "base456" | .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:03Z"}' <<<"$BASE")
STUB_FINAL=$(jq -c '.baseRefOid = "base456" | .autoMergeRequest = null' <<<"$BASE")
set +e
run_case
final_drift_arm_rc=$?
set -e
if [ "$final_drift_arm_rc" -eq 4 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'final-snapshot-drift auto-merge retraction verified' "$TMP/subject.out" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 pr-view-3 merge pr-view-4 pr-view-5 " ]; then
  pass "a final base-drift snapshot is disarmed before the continuation defers"
else
  fail "final base drift left its exact armed tuple standing (rc=$final_drift_arm_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

reset_fixtures
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
STUB_POLICY_RC=9
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$SHARED_BASE")
set +e
run_case
armed_policy_failure_rc=$?
set -e
if [ "$armed_policy_failure_rc" -eq 3 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(cat "$TMP/merge-token.log")" = "workflow-token" ] \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 " ]; then
  pass "unreadable governing policy exits through workflow-token protective cleanup"
else
  fail "unreadable governing policy did not use bounded protective cleanup (rc=$armed_policy_failure_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
STUB_POLICY_RC=9
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out"; then
  pass "workflow-token protection retracts an armed PR when governing policy is unreadable"
else
  fail "workflow-token protection stranded an unclassified arm"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL="$SHARED_BASE"
STUB_SECOND=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:01Z"}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 pr-view-4 " ]; then
  pass "protective mode retracts a shared-author arm that appears during policy materialization"
else
  fail "protective mode trusted the stale initially-unarmed bit"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out"; then
  pass "the approval guard can invoke the bounded protective retraction mode"
else
  fail "protective retraction mode did not verify the disarm"
fi

for failed_readback in still_armed moved_head moved_base; do
  reset_fixtures
  STUB_SUBJECT_MODE=disarm
  STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$SHARED_BASE")
  case "$failed_readback" in
    still_armed) STUB_FINAL="$STUB_INITIAL" ;;
    moved_head) STUB_FINAL=$(jq -c '.headRefOid = "def456"' <<<"$SHARED_BASE") ;;
    moved_base) STUB_FINAL=$(jq -c '.baseRefOid = "base456"' <<<"$SHARED_BASE") ;;
  esac
  set +e
  run_case
  failed_readback_rc=$?
  set -e
  expected_failed_readback_rc=3
  [ "$failed_readback" != still_armed ] || expected_failed_readback_rc=6
  if [ "$failed_readback_rc" -eq "$expected_failed_readback_rc" ] \
     && grep -Fq -- '--disable-auto' "$TMP/merge.log"; then
    pass "a $failed_readback disarm readback fails closed after the retraction write"
  else
    fail "a $failed_readback disarm readback was accepted (rc=$failed_readback_rc)"
  fi
done

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 pr-view-4 " ] \
   && grep -Fq -- '--base-ref main --base-sha base123 --default-branch main --materialize-default' "$TMP/policy.log" \
   && ! grep -Fq -- '--pr' "$TMP/policy.log"; then
  pass "protective mode retracts a native non-shared durable arm"
else
  fail "protective mode preserved a native non-shared durable arm"
fi

# #1094 adversarial race: policy was pinned to the first main/base123 tuple,
# but the PR retargeted after that materialization. The old implementation
# preserved this external-author arm as "proven non-shared" even though its
# policy and live base no longer described the same state. The latest armed
# tuple must instead be treated as unclassified and retracted with its own head
# CAS, then verified against that same base tuple.
reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_SECOND=$(jq -c '
  .headRefOid = "def456" |
  .baseRefName = "release/1.x" |
  .baseRefOid = "base456" |
  .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:01Z"}
' <<<"$BASE")
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$STUB_SECOND")
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'changed during policy classification; treating the latest armed state as unclassified' "$TMP/subject.out" \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 pr-view-4 " ]; then
  pass "base/head drift during non-shared preservation retracts the latest arm as unclassified"
else
  fail "policy/PR drift preserved or retracted the wrong armed snapshot (events=$(tr '\n' ' ' < "$TMP/events.log"); merge=$(cat "$TMP/merge.log" 2>/dev/null); output=$(cat "$TMP/subject.out" 2>/dev/null))"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_DEFAULT_BRANCH_RC=7
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'governing policy is unclassified' "$TMP/subject.out"; then
  pass "an unreadable default branch retracts an armed PR instead of guessing its policy identity"
else
  fail "default-branch lookup failure preserved an unclassified arm"
fi

reset_fixtures
STUB_LOGIN=outside-contributor
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
set +e
run_case
misconfigured_contributor_token_rc=$?
set -e
if [ "$misconfigured_contributor_token_rc" -eq 3 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && [ "$(cat "$TMP/merge-token.log")" = "workflow-token" ] \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 merge pr-view-3 " ] \
   && grep -Fq 'expected nathanjohnpayne' "$TMP/subject.out"; then
  pass "a misconfigured author token cannot block workflow-token exit cleanup"
else
  fail "misconfigured author-token exit stranded an arm or used the wrong token (rc=$misconfigured_contributor_token_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

reset_fixtures
STUB_POLICY_RC=9
set +e
run_case
nonshared_policy_failure_rc=$?
set -e
if [ "$nonshared_policy_failure_rc" -eq 3 ] \
   && [ "$(tr '\n' ' ' < "$TMP/events.log")" = "pr-view-1 repo-view policy pr-view-2 " ] \
   && [ ! -s "$TMP/merge.log" ]; then
  pass "native non-shared readiness fails closed and stays unarmed on an unreadable governing policy"
else
  fail "native non-shared path bypassed its policy authorization (rc=$nonshared_policy_failure_rc; events=$(tr '\n' ' ' < "$TMP/events.log"))"
fi

# Run the inline workflow implementation through the rollout states that a
# structural grep cannot prove: optional-token repos, an old trusted helper,
# non-shared arms, shared arms, and a failed retraction readback.
reset_fixtures
if run_workflow_retraction_case && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'readiness continuation remains disabled' "$TMP/workflow.out" \
   && grep -Fxq 'auto_arm_allowed=false' "$TMP/workflow-output"; then
  pass "workflow retraction leaves an unarmed no-token repository green"
else
  fail "workflow retraction made an unarmed no-token repository fail"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
WORKFLOW_AUTHORIZED_ARM=$(jq -c '
  .autoMergeRequest = {
    "enabledAt":"2026-08-30T00:00:00Z",
    "enabledBy":{"login":"nathanjohnpayne"},
    "mergeMethod":"SQUASH"
  }
' <<<"$SHARED_BASE")
STUB_INITIAL="$WORKFLOW_AUTHORIZED_ARM"
STUB_FINAL="$WORKFLOW_AUTHORIZED_ARM"
if run_workflow_retraction_case \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'deferred intact to the #1058 armed base-freshness owner' "$TMP/workflow.out" \
   && grep -Fxq 'auto_arm_allowed=false' "$TMP/workflow-output"; then
  pass "first-rollout invalidation defers an exact governing-author arm to the #1058 owner"
else
  fail "first-rollout invalidation destroyed or consumed an authorized owner arm"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
WORKFLOW_HELD_ARM=$(jq -c '
  .labels = [{"name":"human-hold"}] |
  .autoMergeRequest = {
    "enabledAt":"2026-08-30T00:00:00Z",
    "enabledBy":{"login":"nathanjohnpayne"},
    "mergeMethod":"SQUASH"
  }
' <<<"$SHARED_BASE")
STUB_INITIAL="$WORKFLOW_HELD_ARM"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$WORKFLOW_HELD_ARM")
STUB_LABEL_PAGES='[{"name":"human-hold"}]'
if run_workflow_retraction_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && ! grep -Fq 'deferred intact to the #1058 armed base-freshness owner' "$TMP/workflow.out"; then
  pass "first-rollout invalidation retracts an owner arm under human-hold"
else
  fail "human-hold owner arm escaped first-rollout protective retraction"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_INITIAL="$WORKFLOW_AUTHORIZED_ARM"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$WORKFLOW_AUTHORIZED_ARM")
STUB_LABEL_PAGES=$'[]\n[{"name":"human-hold"}]'
if run_workflow_retraction_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && ! grep -Fq 'deferred intact to the #1058 armed base-freshness owner' "$TMP/workflow.out"; then
  pass "first-rollout invalidation sees a page-two human-hold before preserving an arm"
else
  fail "page-two human-hold escaped first-rollout protective retraction"
fi

for workflow_defer_mismatch in foreign_author cross_repository; do
  reset_fixtures
  STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
  STUB_INITIAL="$WORKFLOW_AUTHORIZED_ARM"
  case "$workflow_defer_mismatch" in
    foreign_author) STUB_INITIAL=$(jq -c '.author.login = "outside-contributor"' <<<"$STUB_INITIAL") ;;
    cross_repository) STUB_INITIAL=$(jq -c '.isCrossRepository = true' <<<"$STUB_INITIAL") ;;
  esac
  STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$STUB_INITIAL")
  if run_workflow_retraction_case \
     && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
     && ! grep -Fq 'deferred intact to the #1058 armed base-freshness owner' "$TMP/workflow.out"; then
    pass "first-rollout invalidation rejects a $workflow_defer_mismatch owner-arm mismatch"
  else
    fail "first-rollout invalidation preserved a $workflow_defer_mismatch arm"
  fi
done

# disable-auto has no CAS. If an old blocked arm is replaced by a fresh owner
# arm after label classification, this stale invalidation pass must stop before
# mutating rather than consume the new request.
reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_INITIAL="$WORKFLOW_HELD_ARM"
STUB_SECOND=$(jq -c '
  .labels = [] |
  .autoMergeRequest.enabledAt = "2026-08-30T00:00:01Z" |
  .autoMergeRequest.commitHeadline = "fresh owner request"
' <<<"$WORKFLOW_AUTHORIZED_ARM")
STUB_FINAL="$STUB_SECOND"
STUB_LABEL_PAGES='[{"name":"human-hold"}]'
set +e
run_workflow_retraction_case
workflow_rearm_race_rc=$?
set -e
if [ "$workflow_rearm_race_rc" -eq 1 ] \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'auto-merge tuple changed before retraction' "$TMP/workflow.out"; then
  pass "first-rollout invalidation leaves a raced fresh owner arm untouched"
else
  fail "first-rollout invalidation consumed a raced fresh owner arm (rc=$workflow_rearm_race_rc)"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
if run_workflow_retraction_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'Durable or unclassified auto-merge retraction verified' "$TMP/workflow.out" \
   && grep -Fxq 'auto_arm_allowed=true' "$TMP/workflow-output"; then
  pass "workflow-token retraction removes a native non-shared arm without an author token"
else
  fail "workflow-token retraction preserved a native non-shared arm"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_WORKFLOW_SNAPSHOT_CURRENT=false
STUB_INITIAL=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_FINAL="$BASE"
if run_workflow_retraction_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'event head/base is stale or unclassified' "$TMP/workflow.out" \
   && ! grep -Fxq 'auto_arm_allowed=true' "$TMP/workflow-output"; then
  pass "a stale event snapshot retracts an armed PR as unclassified instead of trusting its old base identity"
else
  fail "stale event identity was trusted to preserve an unclassified live arm"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_INITIAL=$(jq -c '.autoMergeRequest = {
  "enabledAt":"2026-01-09T00:00:00Z",
  "enabledBy":{"login":"some-other-writer"},
  "mergeMethod":"SQUASH",
  "commitHeadline":null,
  "commitBody":null
}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
if run_workflow_retraction_case \
   && grep -Fq 'pr merge https://example.test/pr/7 --repo owner/repo --disable-auto' "$TMP/merge.log" \
   && grep -Fq 'Durable or unclassified auto-merge retraction verified' "$TMP/workflow.out" \
   && ! grep -Fxq 'auto_arm_allowed=true' "$TMP/workflow-output"; then
  pass "workflow retraction is self-contained for the first consumer rollout"
else
  fail "workflow retraction could not disable and verify a shared-author arm"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=release-author
WORKFLOW_RELEASE_SHARED=$(jq -c '.author.login = "release-author" | .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_INITIAL="$WORKFLOW_RELEASE_SHARED"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$WORKFLOW_RELEASE_SHARED")
if run_workflow_retraction_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'Durable or unclassified auto-merge retraction verified' "$TMP/workflow.out"; then
  pass "workflow retraction consumes the exact governing identity even when it diverges from the default checkout"
else
  fail "workflow retraction preserved an arm under a stale default-checkout identity"
fi

reset_fixtures
STUB_INITIAL=$(jq -c '.autoMergeRequest = {
  "enabledAt":"2026-01-09T00:00:00Z",
  "enabledBy":{"login":"some-other-writer"},
  "mergeMethod":"SQUASH",
  "commitHeadline":null,
  "commitBody":null
}' <<<"$SHARED_BASE")
STUB_FINAL="$SHARED_BASE"
set +e
run_workflow_retraction_case
workflow_missing_identity_rc=$?
set -e
if [ "$workflow_missing_identity_rc" -eq 0 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'retracting the existing unclassified auto-merge request fail closed' "$TMP/workflow.out" \
   && ! grep -Fxq 'auto_arm_allowed=true' "$TMP/workflow-output"; then
  pass "workflow retraction removes an existing arm even when policy identity is unavailable"
else
  fail "workflow retraction stranded an unclassified existing arm (rc=$workflow_missing_identity_rc)"
fi

reset_fixtures
STUB_WORKFLOW_AUTHOR_IDENTITY=nathanjohnpayne
STUB_INITIAL=$(jq -c '.autoMergeRequest = {
  "enabledAt":"2026-01-09T00:00:00Z",
  "enabledBy":{"login":"some-other-writer"},
  "mergeMethod":"SQUASH",
  "commitHeadline":null,
  "commitBody":null
}' <<<"$SHARED_BASE")
STUB_FINAL="$STUB_INITIAL"
set +e
run_workflow_retraction_case
workflow_still_armed_rc=$?
set -e
if [ "$workflow_still_armed_rc" -eq 1 ] \
   && grep -Fq 'retraction did not persist' "$TMP/workflow.out"; then
  pass "workflow retraction rejects a still-armed readback"
else
  fail "workflow retraction accepted a still-armed readback (rc=$workflow_still_armed_rc)"
fi

for invalid_field in author auto_merge_absent auto_merge_scalar; do
  reset_fixtures
  case "$invalid_field" in
    author) STUB_INITIAL=$(jq -c 'del(.author)' <<<"$BASE") ;;
    auto_merge_absent) STUB_INITIAL=$(jq -c 'del(.autoMergeRequest)' <<<"$BASE") ;;
    auto_merge_scalar) STUB_INITIAL=$(jq -c '.autoMergeRequest = true' <<<"$BASE") ;;
  esac
  set +e
  run_case
  invalid_shape_rc=$?
  set -e
  if [ "$invalid_shape_rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ]; then
    pass "$invalid_field PR metadata fails closed before any merge write"
  else
    fail "$invalid_field PR metadata passed or wrote (rc=$invalid_shape_rc)"
  fi
done

reset_fixtures
STUB_EXPECTED_AUTHOR=consumer-author
STUB_LOGIN=consumer-author
if run_case \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'durable auto-merge remains disabled without an explicit governing-author arm' "$TMP/subject.out"; then
  pass "governing base policy supplies the authorized merge identity"
else
  fail "continuation must accept the author identity from the governing base policy"
fi

reset_fixtures
STUB_TRUSTED_AUTHOR=nathanjohnpayne
STUB_EXPECTED_AUTHOR=release-author
STUB_LOGIN=release-author
RELEASE_SHARED=$(jq -c '.author.login = "release-author" | .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_INITIAL="$RELEASE_SHARED"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$RELEASE_SHARED")
set +e
run_case
divergent_base_rc=$?
set -e
if [ "$divergent_base_rc" -eq 4 ] \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'shared-author PR requires a one-shot author merge' "$TMP/subject.out"; then
  pass "non-default governing identity overrides the divergent default policy for retraction"
else
  fail "divergent default policy masked the governing shared author (rc=$divergent_base_rc)"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_TRUSTED_AUTHOR=nathanjohnpayne
STUB_EXPECTED_AUTHOR=release-author
RELEASE_SHARED=$(jq -c '.author.login = "release-author" | .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_INITIAL="$RELEASE_SHARED"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$RELEASE_SHARED")
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out"; then
  pass "protective mode uses the divergent governing base identity to retract its shared author"
else
  fail "protective mode trusted the divergent default identity instead of the governing base"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_TRUSTED_AUTHOR=nathanjohnpayne
STUB_EXPECTED_AUTHOR=release-author
DEFAULT_SHARED=$(jq -c '.author.login = "nathanjohnpayne" | .autoMergeRequest = {"enabledAt":"2026-01-09T00:00:00Z"}' <<<"$BASE")
STUB_INITIAL="$DEFAULT_SHARED"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$DEFAULT_SHARED")
if run_case \
   && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
   && grep -Fq 'durable or unclassified auto-merge retraction verified' "$TMP/subject.out"; then
  pass "protective mode retracts a governing-base non-shared durable arm despite the divergent default identity"
else
  fail "protective mode preserved a governing-base non-shared durable arm"
fi

reset_fixtures
STUB_MERGE_RC=1
STUB_FOURTH=$(jq -c '.autoMergeRequest = {"enabledAt":"2026-01-09T00:00:05Z"}' <<<"$BASE")
set +e
run_case
rc=$?
set -e
if [ "$rc" -eq 3 ] && [ -s "$TMP/merge.log" ]; then
  pass "failed post-independence protective retraction surfaces as an infrastructure error"
else
  fail "failed post-independence protective retraction must exit 3 (rc=$rc)"
fi

reset_fixtures
STUB_LOGIN_RC=7
set +e
run_case
rc=$?
set -e
if [ "$rc" -eq 3 ] && grep -Fq 'stub identity lookup failed' "$TMP/subject.out"; then
  pass "merge-token identity API failure preserves its diagnostic"
else
  fail "identity API failure must exit 3 with its diagnostic (rc=$rc)"
fi

reset_fixtures
STUB_LOGIN=wrong
set +e
run_case
rc=$?
set -e
if [ "$rc" -eq 3 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "non-author token fails closed before merge"
else
  fail "non-author token must fail closed (rc=$rc)"
fi

# #1101 (CodeRabbit on PR #1106): every caller of this script runs it under
# GH_TOKEN=AUTHOR_MERGE_TOKEN, an external PAT this repo's workflow
# `permissions:` blocks cannot grant Code Scanning alerts access to.
# review-feedback-accounting.sh must run under the caller-supplied
# ACCOUNTING_GH_TOKEN instead when one is set, so a workflow can route just
# that read-only call through GITHUB_TOKEN (whose scope its `permissions:`
# block DOES control) without touching the ambient author-attributed token
# used for the merge itself.
reset_fixtures
TEST_AMBIENT_GH_TOKEN="author-merge-token"
TEST_ACCOUNTING_GH_TOKEN="github-actions-token"
if run_case && [ "$(cat "$TMP/accounting-token.log" 2>/dev/null)" = "github-actions-token" ]; then
  pass "review-feedback-accounting.sh runs under ACCOUNTING_GH_TOKEN when the caller supplies one"
else
  fail "expected accounting to run under ACCOUNTING_GH_TOKEN (got: $(cat "$TMP/accounting-token.log" 2>/dev/null || echo '<missing>'))"
fi

reset_fixtures
TEST_AMBIENT_GH_TOKEN="author-merge-token"
if run_case && [ "$(cat "$TMP/accounting-token.log" 2>/dev/null)" = "author-merge-token" ]; then
  pass "review-feedback-accounting.sh falls back to the ambient GH_TOKEN when ACCOUNTING_GH_TOKEN is unset"
else
  fail "expected accounting to fall back to the ambient GH_TOKEN (got: $(cat "$TMP/accounting-token.log" 2>/dev/null || echo '<missing>'))"
fi

# #1058: an owner-authenticated native arm is handed to the single freshness
# owner instead of being destroyed by a competing readiness path. Every other
# arm still follows the #1099 fail-closed retraction contract.
reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_DEFER_AUTHORIZED_ARM=1
AUTHORIZED_ARM=$(jq -c '
  .author.login = "nathanjohnpayne" |
  .autoMergeRequest = {
    "enabledAt":"2026-08-30T00:00:00Z",
    "enabledBy":{"login":"nathanjohnpayne"},
    "mergeMethod":"SQUASH",
    "commitHeadline":"safe title",
    "commitBody":"safe body"
  }
' <<<"$BASE")
STUB_INITIAL="$AUTHORIZED_ARM"
STUB_FINAL="$AUTHORIZED_ARM"
set +e
run_case
authorized_defer_rc=$?
set -e
if [ "$authorized_defer_rc" -eq 5 ] \
   && [ ! -s "$TMP/merge.log" ] \
   && grep -Fq 'armed base-freshness owner' "$TMP/subject.out"; then
  pass "authorized native arm is deferred intact to the #1058 freshness owner"
else
  fail "authorized native arm was not deferred intact (rc=$authorized_defer_rc)"
fi

# A blocking-label delivery can win before the arm owner captures any marker.
# The independent live tuple is still unsafe and must be disabled once.
reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_DEFER_AUTHORIZED_ARM=1
STUB_INITIAL=$(jq -c '.labels = [{name:"needs-external-review"}]' <<<"$AUTHORIZED_ARM")
STUB_LABEL_PAGES='[{"name":"needs-external-review"}]'
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$STUB_INITIAL")
STUB_THIRD="$STUB_FINAL"
if run_case \
   && [ "$(grep -cF -- '--disable-auto' "$TMP/merge.log")" -eq 1 ]; then
  pass "a no-generation live blocking label still retracts the native arm exactly once"
else
  fail "a pre-capture blocking label left native merge authority live"
fi

# Conversely, a delayed label job must not consume a newer eligible arm after
# the event label was removed. The full live-label read owns this decision.
reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_DEFER_AUTHORIZED_ARM=1
STUB_INITIAL="$AUTHORIZED_ARM"
STUB_FINAL="$AUTHORIZED_ARM"
set +e
run_case
stale_label_arm_rc=$?
set -e
if [ "$stale_label_arm_rc" -eq 5 ] && [ ! -s "$TMP/merge.log" ]; then
  pass "a stale removed-label delivery preserves a newer eligible native arm"
else
  fail "stale label processing retracted a later eligible arm (rc=$stale_label_arm_rc)"
fi

reset_fixtures
STUB_SUBJECT_MODE=disarm
STUB_DEFER_AUTHORIZED_ARM=1
UNAUTHORIZED_ARM=$(jq -c '
  .autoMergeRequest = {
    "enabledAt":"2026-08-30T00:00:00Z",
    "enabledBy":{"login":"some-other-writer"},
    "mergeMethod":"SQUASH",
    "commitHeadline":"unsafe title",
    "commitBody":""
  }
' <<<"$BASE")
STUB_INITIAL="$UNAUTHORIZED_ARM"
STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$UNAUTHORIZED_ARM")
STUB_THIRD="$STUB_FINAL"
if run_case && grep -Fq -- '--disable-auto' "$TMP/merge.log"; then
  pass "arm from a non-governing enabler still retracts fail closed"
else
  fail "non-governing arm escaped protective retraction"
fi

for defer_mismatch in foreign_author cross_repository; do
  reset_fixtures
  STUB_SUBJECT_MODE=disarm
  STUB_DEFER_AUTHORIZED_ARM=1
  STUB_INITIAL="$AUTHORIZED_ARM"
  case "$defer_mismatch" in
    foreign_author) STUB_INITIAL=$(jq -c '.author.login = "outside-contributor"' <<<"$STUB_INITIAL") ;;
    cross_repository) STUB_INITIAL=$(jq -c '.isCrossRepository = true' <<<"$STUB_INITIAL") ;;
  esac
  STUB_FINAL=$(jq -c '.autoMergeRequest = null' <<<"$STUB_INITIAL")
  if run_case && grep -Fq -- '--disable-auto' "$TMP/merge.log" \
     && ! grep -Fq 'leaving it intact for the armed base-freshness owner' "$TMP/subject.out"; then
    pass "$defer_mismatch arm cannot enter the same-repository governing-author defer lane"
  else
    fail "$defer_mismatch arm escaped protective retraction"
  fi
done

# #1058 queue direction: the controller spends captured authority by
# enqueueing the exact PR head. It must never call the direct merge endpoint.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
STUB_ARMED_STATUS='{"active":true,"generation":"gen-queue","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
set +e
run_case
queue_direction_rc=$?
set -e
if [ "$queue_direction_rc" -eq 0 ] \
   && grep -Fq -- '--claim-queue 7 gen-queue abc123 QUEUE owner/repo' "$TMP/armed-claims.log" \
   && grep -Fq -- '--release-queue 7 gen-queue abc123 QUEUE ENTRY owner/repo' "$TMP/armed-releases.log" \
   && grep -Fq 'expectedHeadOid' "$TMP/queue-enqueue.log" \
   && grep -Fq 'abc123' "$TMP/queue-enqueue.log" \
   && [ ! -s "$TMP/merge.log" ]; then
  pass "armed intent enqueues the exact captured head without a direct merge"
else
  fail "armed intent did not use the exact-head merge-queue boundary (rc=$queue_direction_rc)"
fi

# Queue admission accepts a behind head without rewriting it. GitHub's
# synthetic merge group owns integration with the latest base.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne" | .mergeStateStatus = "BEHIND"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
STUB_ARMED_STATUS='{"active":true,"generation":"gen-queue","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
if run_case && [ "$(wc -l < "$TMP/queue-enqueue.log" | tr -d ' ')" -eq 1 ] \
   && grep -Fq 'expectedHeadOid=abc123' "$TMP/queue-enqueue.log" \
   && [ ! -s "$TMP/merge.log" ]; then
  pass "behind armed head is enqueued once without a synchronize or direct merge"
else
  fail "behind armed head was rewritten, merged directly, or not enqueued"
fi

# The queue has one global merge method and no per-entry commit-message fields.
# Refuse to silently discard captured overrides.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
STUB_ARMED_STATUS='{"active":true,"generation":"gen-custom-message","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"custom title","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
set +e
run_case
custom_message_rc=$?
set -e
if [ "$custom_message_rc" -eq 4 ] && [ ! -s "$TMP/armed-claims.log" ] \
   && [ ! -s "$TMP/queue-enqueue.log" ]; then
  pass "custom native merge messages fail closed before queue claim"
else
  fail "custom native merge message was silently discarded (rc=$custom_message_rc)"
fi

# Every rollout/topology prerequisite is live and fail closed before the
# at-most-once marker: organization ownership, queue presence/configuration,
# vacancy, exact required bridge contexts, protection, bypass, method, and
# ruleset absence.
for queue_ineligible in personal-owner absent occupied wrong-method non-allgreen \
  admins-off bypass missing-bridge wrong-check-app conversations-off stale-reviews-off ruleset; do
  reset_fixtures
  STUB_SUBJECT_MODE=armed
  STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
  STUB_FINAL="$STUB_INITIAL"
  STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
  STUB_ARMED_STATUS='{"active":true,"generation":"gen-ineligible","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
  case "$queue_ineligible" in
    personal-owner) STUB_OWNER_TYPE=User ;;
    absent) STUB_MERGE_QUEUE=null ;;
    occupied) STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":1,"nodes":[{"id":"OTHER"}]}}' ;;
    wrong-method) STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"REBASE","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}' ;;
    non-allgreen) STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"HEADGREEN","entries":{"totalCount":0,"nodes":[]}}' ;;
    admins-off) STUB_PROTECTION=$(jq -c '.enforce_admins.enabled = false' <<<"$QUEUE_PROTECTION") ;;
    bypass) STUB_PROTECTION=$(jq -c '.required_pull_request_reviews.bypass_pull_request_allowances = {users:[{login:"nathanjohnpayne"}],teams:[],apps:[]}' <<<"$QUEUE_PROTECTION") ;;
    missing-bridge) STUB_PROTECTION=$(jq -c '.required_status_checks.contexts -= ["Merge clearance gate"] | .required_status_checks.checks = [.required_status_checks.checks[] | select(.context != "Merge clearance gate")]' <<<"$QUEUE_PROTECTION") ;;
    wrong-check-app) STUB_PROTECTION=$(jq -c '(.required_status_checks.checks[] | select(.context == "Label Gate").app_id) = 999' <<<"$QUEUE_PROTECTION") ;;
    conversations-off) STUB_PROTECTION=$(jq -c '.required_conversation_resolution.enabled = false' <<<"$QUEUE_PROTECTION") ;;
    stale-reviews-off) STUB_PROTECTION=$(jq -c '.required_pull_request_reviews.dismiss_stale_reviews = false' <<<"$QUEUE_PROTECTION") ;;
    ruleset) STUB_RULESETS='[{"id":99}]' ;;
  esac
  set +e
  run_case
  queue_ineligible_rc=$?
  set -e
  if [ "$queue_ineligible_rc" -eq 4 ] && [ ! -s "$TMP/armed-claims.log" ] \
     && [ ! -s "$TMP/queue-enqueue.log" ]; then
    pass "$queue_ineligible topology stops before queue claim"
  else
    fail "$queue_ineligible topology reached queue authority (rc=$queue_ineligible_rc)"
  fi
done

# Queue inventory is a complete Relay walk, not a first-page inference. An
# entry present only on page two still makes enrollment ineligible.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":1,"pageInfo":{"hasNextPage":true,"endCursor":"CURSOR"},"nodes":[]}}'
STUB_MERGE_QUEUE_PAGE_TWO='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":1,"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"id":"OTHER"}]}}'
STUB_ARMED_STATUS='{"active":true,"generation":"gen-page-two-queue","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
set +e
run_case
page_two_queue_rc=$?
set -e
if [ "$page_two_queue_rc" -eq 4 ] && [ "$(cat "$TMP/merge-queue-count")" -eq 2 ] \
   && [ ! -s "$TMP/armed-claims.log" ] && [ ! -s "$TMP/queue-enqueue.log" ]; then
  pass "page-two queue entry prevents enrollment after complete cursor walk"
else
  fail "queue eligibility inferred vacancy from an incomplete connection (rc=$page_two_queue_rc)"
fi

# A topology change after the durable claim consumes the generation without
# enqueueing. The author cannot reuse that claim when the queue becomes safe.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
STUB_MERGE_QUEUE_PRESENT_AT=2
STUB_ARMED_STATUS='{"active":true,"generation":"gen-queue-drift","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
set +e
run_case
queue_drift_rc=$?
set -e
if [ "$queue_drift_rc" -eq 4 ] && [ -s "$TMP/armed-claims.log" ] \
   && [ -s "$TMP/armed-terminals.log" ] && [ ! -s "$TMP/queue-enqueue.log" ]; then
  pass "post-claim queue drift terminalizes without enqueue"
else
  fail "post-claim queue drift retained or spent authority (rc=$queue_drift_rc)"
fi

# Complete labels are read after the last topology query. A page-two hold
# arriving in that final window prevents the enqueue.
reset_fixtures
STUB_SUBJECT_MODE=armed
STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
STUB_FINAL="$STUB_INITIAL"
STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
STUB_LATE_AFTER_QUEUE_AT=2
STUB_LATE_LABEL_PAGES=$'[]\n[{"name":"human-hold"}]'
STUB_ARMED_STATUS='{"active":true,"generation":"gen-late-hold","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
set +e
run_case
late_hold_rc=$?
set -e
if [ "$late_hold_rc" -eq 4 ] && [ -s "$TMP/armed-claims.log" ] \
   && [ -s "$TMP/armed-terminals.log" ] && [ ! -s "$TMP/queue-enqueue.log" ]; then
  pass "page-two hold in the final admission window prevents enqueue"
else
  fail "late page-two hold escaped the queue boundary (rc=$late_hold_rc)"
fi

# The enqueue call is never retried or adopted after an ambiguous transport,
# malformed GraphQL result, or release-marker failure. The terminal marker
# makes the required bridge fail if GitHub nevertheless created an entry.
for queue_failure in transport malformed release; do
  reset_fixtures
  STUB_SUBJECT_MODE=armed
  STUB_INITIAL=$(jq -c '.author.login = "nathanjohnpayne"' <<<"$BASE")
  STUB_FINAL="$STUB_INITIAL"
  STUB_MERGE_QUEUE='{"id":"QUEUE","maximumEntriesToBuild":1,"maximumEntriesToMerge":1,"minimumEntriesToMerge":1,"mergeMethod":"SQUASH","mergingStrategy":"ALLGREEN","entries":{"totalCount":0,"nodes":[]}}'
  STUB_ARMED_STATUS='{"active":true,"generation":"gen-queue","targetHead":"abc123","capturedBase":"livebase123","mergeMethod":"SQUASH","commitHeadline":"","commitBody":"","mergeClaimed":false,"queueClaimed":false,"queueReleased":false,"terminal":false,"queueClaim":null,"queueRelease":null}'
  case "$queue_failure" in
    transport) STUB_QUEUE_ENQUEUE_RC=9 ;;
    malformed) STUB_QUEUE_ENQUEUE_BODY='{"data":{"enqueuePullRequest":{"clientMutationId":"gen-queue","mergeQueueEntry":{"id":"ENTRY","jump":false,"headCommit":{"oid":"wrong-head"}}}}}' ;;
    release) STUB_ARMED_RELEASE_RC=4 ;;
  esac
  set +e
  run_case
  queue_failure_rc=$?
  set -e
  release_count=$(wc -l < "$TMP/armed-releases.log" | tr -d ' ')
  if [ "$queue_failure_rc" -eq 6 ] \
     && [ "$(wc -l < "$TMP/queue-enqueue.log" | tr -d ' ')" -eq 1 ] \
     && [ -s "$TMP/armed-terminals.log" ] \
     && [ ! -s "$TMP/merge.log" ] \
     && { [ "$queue_failure" = release ] || [ "$release_count" -eq 0 ]; }; then
    pass "$queue_failure queue outcome is terminal and never retried or merged directly"
  else
    fail "$queue_failure queue outcome retained retry/direct-merge authority (rc=$queue_failure_rc)"
  fi
done


# Exercise the real #1058 helper behind an API-shaped stateful gh stub. This
# is deliberately in the existing continuation suite: the append-only intent
# and its final continuation are one contract, and either side changing must
# break the same focused gate.
FRESH_TMP="$TMP/freshness"
mkdir -p "$FRESH_TMP/bin" "$FRESH_TMP/state"
cat > "$FRESH_TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail

state=${FRESH_STATE:?}

emit_json() {
  local value="$1" filter=""
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --jq) filter="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  if [ -n "$filter" ]; then
    printf '%s' "$value" | jq -r "$filter"
  else
    printf '%s\n' "$value"
  fi
}

if [ "$1" = pr ] && [ "${2:-}" = merge ]; then
  if [[ " $* " == *" --disable-auto "* ]]; then
    [ "${GH_TOKEN:-}" = workflow-token ] || {
      echo "disable-auto did not use the protective token" >&2
      exit 93
    }
    printf 'disable-auto\n' >> "$state/events.log"
    printf '%s\n' "${GH_TOKEN:-}" >> "$state/disable-tokens.log"
    if [ -f "$state/disable-outcome-unknown-live" ] \
       && [ ! -f "$state/disable-outcome-unknown-spent" ]; then
      : > "$state/disable-outcome-unknown-spent"
      : > "$state/graphql-unreadable-once"
      # Model a server/transport ambiguity: the caller cannot know whether the
      # accepted request affected this still-live arm.
      exit 0
    fi
    cp "$state/pr.json" "$state/pre-disable-arm.json"
    jq '.autoMergeRequest = null' "$state/pr.json" > "$state/pr.next"
    mv "$state/pr.next" "$state/pr.json"
    if [ -f "$state/signal-after-disable" ] \
       && [ ! -f "$state/signal-after-disable-spent" ]; then
      : > "$state/signal-after-disable-spent"
      # Reproduce the same-timestamp arm before the parent can set its
      # post-readback phase flag, then terminate the parent into EXIT cleanup.
      cp "$state/pre-disable-arm.json" "$state/pr.json"
      kill -TERM "$PPID"
    fi
    exit 0
  fi
  printf '%s\n' "$*" >> "$state/merge-mutations.log"
  echo "the freshness helper must not perform a merge" >&2
  exit 94
fi
if [ "$1" = repo ] && [ "${2:-}" = view ]; then
  printf '%s\n' owner/repo
  exit 0
fi
[ "$1" = api ] || { echo "unexpected gh command: $*" >&2; exit 90; }
shift

if [ "${1:-}" = --paginate ]; then shift; fi
if [ "${1:-}" = graphql ]; then
  if [ -f "$state/graphql-unreadable-once" ]; then
    rm -f "$state/graphql-unreadable-once"
    exit 104
  fi
  printf 'graphql\n' >> "$state/events.log"
  if [[ "$*" == *"timelineItems("* ]]; then
    jq -n --slurpfile events "$state/timeline.json" '{
      data:{repository:{pullRequest:{timelineItems:{
        pageInfo:{hasNextPage:false,endCursor:null},nodes:$events[0]
      }}}}
    }'
    exit 0
  fi
  jq -n --slurpfile pr "$state/pr.json" '{
    data:{repository:{
      id:"RID",nameWithOwner:"owner/repo",defaultBranchRef:{name:"main"},
      pullRequest:$pr[0]
    }}
  }'
  exit 0
fi

endpoint=${1:-}
shift || true
case "$endpoint" in
  user)
    [ ! -f "$state/user-unreadable" ] || exit 95
    case "${GH_TOKEN:-}" in
      author-token) emit_json '{"login":"nathanjohnpayne"}' "$@" ;;
      workflow-token) emit_json '{"login":"github-actions[bot]"}' "$@" ;;
      wrong-token) emit_json '{"login":"wrong-writer"}' "$@" ;;
      *) emit_json '{"login":"unknown-writer"}' "$@" ;;
    esac
    ;;
  repos/owner/repo/issues/7/labels\?per_page=100)
    printf 'labels-read\n' >> "$state/events.log"
    [ ! -f "$state/labels-unreadable" ] || exit 96
    cat "$state/label-pages.jsons"
    ;;
  repos/owner/repo/branches/*/protection)
    printf 'protection-read\n' >> "$state/events.log"
    mode=$(cat "$state/protection-mode")
    case "$mode" in
      strict) emit_json '{"required_status_checks":{"strict":true},"enforce_admins":{"enabled":true}}' "$@" ;;
      false) emit_json '{"required_status_checks":{"strict":false},"enforce_admins":{"enabled":true}}' "$@" ;;
      unreadable) exit 97 ;;
      *) exit 98 ;;
    esac
    ;;
  repos/owner/repo/branches/*)
    printf 'base-read\n' >> "$state/events.log"
    sha=$(cat "$state/base")
    emit_json "{\"commit\":{\"sha\":\"$sha\"}}" "$@"
    ;;
  repos/owner/repo/contents/.github/review-policy.yml*)
    printf '%s\n' 'author_identity: nathanjohnpayne'
    ;;
  repos/owner/repo/issues/7/comments\?per_page=100)
    cat "$state/comments.json"
    ;;
  repos/owner/repo/issues/7/comments)
    method="" body=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -X) method="$2"; shift 2 ;;
        --raw-field)
          case "$2" in body=*) body=${2#body=} ;; esac
          shift 2
          ;;
        *) shift ;;
      esac
    done
    [ "$method" = POST ] || exit 99
    case "${GH_TOKEN:-}" in author-token|workflow-token) ;; *) exit 100 ;; esac
    case "${GH_TOKEN:-}" in
      author-token) comment_author=nathanjohnpayne ;;
      workflow-token) comment_author='github-actions[bot]' ;;
    esac
    next_id=$(jq '([.[].id] | max // 0) + 1' "$state/comments.json")
    comment=$(jq -cn --argjson id "$next_id" --arg body "$body" --arg author "$comment_author" \
      --arg created "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" '{
      id:$id,user:{login:$author},body:$body,
      html_url:("https://example.test/comments/"+($id|tostring)),
      created_at:$created
    }')
    jq --argjson comment "$comment" '. + [$comment]' "$state/comments.json" > "$state/comments.next"
    mv "$state/comments.next" "$state/comments.json"
    marker_kind=$(printf '%s' "$body" | jq -Rr '
      try (capture("<!-- mergepath-armed-base-freshness:v1 (?<payload>[A-Za-z0-9+/=]+) -->").payload | @base64d | fromjson | .kind) catch "unknown"
    ')
    printf 'marker-post:%s:%s\n' "$next_id" "$marker_kind" >> "$state/events.log"
    if [ "$marker_kind" = update-claim ]; then
      printf '%s\n' "$next_id" > "$state/update-claim-id"
    fi
    printf '%s\n' "$comment"
    ;;
  repos/owner/repo/issues/comments/*)
    id=${endpoint##*/}
    printf 'marker-readback:%s\n' "$id" >> "$state/events.log"
    jq -c --argjson id "$id" '.[] | select(.id == $id)' "$state/comments.json"
    if [ -f "$state/update-claim-id" ] \
       && [ "$id" = "$(cat "$state/update-claim-id")" ] \
       && [ ! -f "$state/post-claim-applied" ]; then
      [ ! -f "$state/post-claim-pr.json" ] || cp "$state/post-claim-pr.json" "$state/pr.json"
      [ ! -f "$state/post-claim-label-pages.jsons" ] || cp "$state/post-claim-label-pages.jsons" "$state/label-pages.jsons"
      [ ! -f "$state/post-claim-base" ] || cp "$state/post-claim-base" "$state/base"
      [ ! -f "$state/post-claim-protection-mode" ] || cp "$state/post-claim-protection-mode" "$state/protection-mode"
      : > "$state/post-claim-applied"
    fi
    ;;
  repos/owner/repo/pulls/7/update-branch)
    [ "${GH_TOKEN:-}" = author-token ] || exit 101
    printf '%s\n' "$*" >> "$state/update-calls.log"
    printf '%s\n' "${GH_TOKEN:-}" >> "$state/update-tokens.log"
    printf 'update-branch\n' >> "$state/events.log"
    case "$(cat "$state/update-mode")" in
      accepted) printf 'HTTP/2.0 202 Accepted\n\n{"message":"Updating"}\n' ;;
      ambiguous) echo "transport outcome unknown" >&2; exit 1 ;;
      rejected) printf 'HTTP/2.0 422 Unprocessable Entity\n\n'; exit 1 ;;
      *) exit 102 ;;
    esac
    ;;
  repos/owner/repo/commits/*)
    sha=${endpoint##*/}
    jq -c --arg sha "$sha" '.[$sha]' "$state/commits.json"
    ;;
  repos/owner/repo/compare/*)
    pair=${endpoint##*/compare/}
    ancestor=${pair%%...*}
    descendant=${pair#*...}
    comparison=$(jq -r --arg key "$ancestor...$descendant" '.[$key] // "diverged"' "$state/compares.json")
    emit_json "{\"status\":\"$comparison\"}" "$@"
    ;;
  *)
    echo "unexpected gh api endpoint: $endpoint $*" >&2
    exit 103
    ;;
esac
STUB
chmod +x "$FRESH_TMP/bin/gh"

fresh_reset() {
  local state="$FRESH_TMP/state"
  printf '%s\n' base111 > "$state/base"
  printf '%s\n' strict > "$state/protection-mode"
  printf '%s\n' accepted > "$state/update-mode"
  printf '%s\n' '[]' > "$state/label-pages.jsons"
  printf '%s\n' '[]' > "$state/comments.json"
  printf '%s\n' '{}' > "$state/commits.json"
  printf '%s\n' '{}' > "$state/compares.json"
  jq -n '[{
    __typename:"AutoMergeEnabledEvent",id:"AME_SOURCE_1",
    createdAt:"2026-08-30T00:00:00Z",enabler:{login:"nathanjohnpayne"}
  }]' > "$state/timeline.json"
  : > "$state/events.log"
  : > "$state/disable-tokens.log"
  : > "$state/update-calls.log"
  : > "$state/update-tokens.log"
  : > "$state/merge-mutations.log"
  rm -f "$state/user-unreadable" "$state/labels-unreadable" \
    "$state/update-claim-id" "$state/post-claim-applied" \
    "$state/post-claim-pr.json" "$state/post-claim-label-pages.jsons" \
    "$state/post-claim-base" "$state/post-claim-protection-mode" \
    "$state/disable-outcome-unknown-live" "$state/disable-outcome-unknown-spent" \
    "$state/graphql-unreadable-once" "$state/signal-after-disable" \
    "$state/signal-after-disable-spent" "$state/pre-disable-arm.json"
  jq -n '{
    id:"PRID",number:7,state:"OPEN",isDraft:false,
    url:"https://example.test/pr/7",headRefOid:"head111",
    headRefName:"feature",baseRefName:"main",baseRefOid:"stale-baseRefOid",
    headRepository:{id:"RID",nameWithOwner:"owner/repo"},stack:null,
    author:{login:"nathanjohnpayne"},mergeable:"MERGEABLE",
    mergeStateStatus:"CLEAN",mergeQueueEntry:null,
    autoMergeRequest:{
      enabledAt:"2026-08-30T00:00:00Z",
      enabledBy:{login:"nathanjohnpayne"},mergeMethod:"SQUASH",
      commitHeadline:null,commitBody:null
    }
  }' > "$state/pr.json"
}

fresh_run() {
  local token=${FRESH_TOKEN_MODE:-author-token}
  set +e
  if [ "$token" = missing ]; then
    env -u GH_TOKEN PATH="$FRESH_TMP/bin:$PATH" FRESH_STATE="$FRESH_TMP/state" \
      MERGEPATH_REPO_ROOT="$ROOT" MERGEPATH_PROTECTIVE_TOKEN=workflow-token \
      bash "$FRESHNESS_SUBJECT" "$@" > "$FRESH_TMP/out" 2> "$FRESH_TMP/err"
  else
    PATH="$FRESH_TMP/bin:$PATH" FRESH_STATE="$FRESH_TMP/state" \
      MERGEPATH_REPO_ROOT="$ROOT" GH_TOKEN="$token" \
      MERGEPATH_PROTECTIVE_TOKEN=workflow-token \
      bash "$FRESHNESS_SUBJECT" "$@" > "$FRESH_TMP/out" 2> "$FRESH_TMP/err"
  fi
  FRESH_RC=$?
  set -e
}

fresh_marker_payloads() {
  jq -c '[.[] |
    (.body | capture("<!-- mergepath-armed-base-freshness:v1 (?<payload>[A-Za-z0-9+/=]+) -->").payload | @base64d | fromjson)
  ]' "$FRESH_TMP/state/comments.json"
}

fresh_append_marker_as() {
  local author="$1" payload="$2" state="$FRESH_TMP/state"
  local encoded body next_id comment
  encoded=$(printf '%s' "$payload" | base64 | tr -d '\r\n')
  body="adversarial marker

<!-- mergepath-armed-base-freshness:v1 $encoded -->"
  next_id=$(jq '([.[].id] | max // 0) + 1' "$state/comments.json")
  comment=$(jq -cn --argjson id "$next_id" --arg body "$body" \
    --arg author "$author" '{
      id:$id,user:{login:$author},body:$body,
      html_url:("https://example.test/comments/"+($id|tostring)),
      created_at:"2026-08-30T00:00:01Z"
    }')
  jq --argjson comment "$comment" '. + [$comment]' \
    "$state/comments.json" > "$state/comments.next"
  mv "$state/comments.next" "$state/comments.json"
}

fresh_age_update_claim() {
  local id
  id=$(jq -r '.[] | select(.body | contains("update claimed")) | .id' \
    "$FRESH_TMP/state/comments.json")
  jq --argjson id "$id" '
    map(if .id == $id then .created_at = "2000-01-01T00:00:00Z" else . end)
  ' "$FRESH_TMP/state/comments.json" > "$FRESH_TMP/state/comments.next"
  mv "$FRESH_TMP/state/comments.next" "$FRESH_TMP/state/comments.json"
}

fresh_future_date_update_claim_payload() {
  local id body marker encoded rewritten
  id=$(jq -r '.[] | select(.body | contains("update claimed")) | .id' \
    "$FRESH_TMP/state/comments.json")
  body=$(jq -r --argjson id "$id" '.[] | select(.id == $id) | .body' \
    "$FRESH_TMP/state/comments.json")
  marker=$(printf '%s' "$body" | sed -n \
    's/.*<!-- mergepath-armed-base-freshness:v1 \([A-Za-z0-9+\/=]*\) -->.*/\1/p')
  encoded=$(jq -rn --arg marker "$marker" '
    $marker | @base64d | fromjson |
    .created_at = "2999-01-01T00:00:00Z" |
    tojson | @base64
  ')
  rewritten=$(printf '%s' "$body" | sed \
    "s#<!-- mergepath-armed-base-freshness:v1 [A-Za-z0-9+\/=]* -->#<!-- mergepath-armed-base-freshness:v1 $encoded -->#")
  jq --argjson id "$id" --arg body "$rewritten" '
    map(if .id == $id then .body = $body else . end)
  ' "$FRESH_TMP/state/comments.json" > "$FRESH_TMP/state/comments.next"
  mv "$FRESH_TMP/state/comments.next" "$FRESH_TMP/state/comments.json"
}

# Capture is durable before the protective disable, preserves the reviewed head,
# and never rewrites or merges the pull-request branch.
fresh_reset
fresh_run --reconcile 7 owner/repo
fresh_payloads=$(fresh_marker_payloads)
if [ "$FRESH_RC" -eq 0 ] \
   && jq -e '.autoMergeRequest == null and .headRefOid == "head111"' "$FRESH_TMP/state/pr.json" >/dev/null \
   && jq -e '.active == true and .targetHead == "head111" and .queueClaimed == false and .terminal == false' "$FRESH_TMP/out" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "intent")] | length' <<<"$fresh_payloads")" -eq 1 ] \
   && [ "$(jq '[.[] | select(.kind == "arm-retract-claim")] | length' <<<"$fresh_payloads")" -eq 1 ] \
   && [ "$(jq '[.[] | select(.kind == "arm-retracted")] | length' <<<"$fresh_payloads")" -eq 1 ] \
   && [ ! -s "$FRESH_TMP/state/update-calls.log" ] \
   && [ ! -s "$FRESH_TMP/state/merge-mutations.log" ]; then
  pass "queue intent is captured and native auto-merge retracted without head mutation"
else
  fail "queue capture mutated the reviewed head or missed its durable custody markers (rc=$FRESH_RC)"
fi

# A contributor can post a syntactically self-consistent marker after the
# governing author. Marker ordering must not let that foreign comment shadow
# or replace the authenticated generation.
fresh_reset
fresh_run --reconcile 7 owner/repo
authenticated_generation=$(jq -r .generation "$FRESH_TMP/out")
forged_intent=$(jq -cnS --arg schema "mergepath-armed-base-freshness/v1" '{
  schema:$schema,kind:"intent",generation:"forged-generation",
  repository:"owner/repo",pr:7,pr_author:"outside-contributor",
  enabled_by:"outside-contributor",original_head:"forged-head",
  base_ref:"main",captured_base:"base111",merge_method:"SQUASH",
  commit_headline:"",commit_body:"",source_auto_merge_event_id:"FORGED",
  source_auto_merge_event_created_at:"2026-08-30T00:00:01Z"
}')
fresh_append_marker_as outside-contributor "$forged_intent"
fresh_run --status 7 owner/repo
if [ "$FRESH_RC" -eq 0 ] \
   && jq -e --arg generation "$authenticated_generation" '
     .active == true and .generation == $generation and .targetHead == "head111"
   ' "$FRESH_TMP/out" >/dev/null; then
  pass "foreign self-consistent intent cannot shadow the governing-author generation"
else
  fail "foreign marker ordering replaced authenticated queue authority"
fi

# The original auto_merge_enabled delivery can arrive after a scheduled pass
# already captured it, or GitHub can redeliver it. With no new timeline event,
# reconciliation must preserve the same generation instead of revoking itself.
fresh_reset
fresh_run --reconcile 7 owner/repo
replayed_source_generation=$(jq -r .generation "$FRESH_TMP/out")
fresh_run --reconcile 7 owner/repo
replayed_source_payloads=$(fresh_marker_payloads)
if [ "$FRESH_RC" -eq 0 ] \
   && jq -e --arg generation "$replayed_source_generation" '
     .active == true and .generation == $generation and .terminal == false
   ' "$FRESH_TMP/out" >/dev/null \
   && [ "$(grep -c '^disable-auto$' "$FRESH_TMP/state/events.log")" -eq 1 ] \
   && [ "$(jq '[.[] | select(.kind == "intent")] | length' <<<"$replayed_source_payloads")" -eq 1 ]; then
  pass "delayed or replayed source arm event cannot revoke its own captured generation"
else
  fail "source-event replay duplicated cleanup or revoked its own generation"
fi

# GitHub event timestamps have one-second precision. Only connection order
# relative to the unique source event can distinguish a preceding label from a
# later same-second label that consumes the generation.
fresh_reset
jq -n '[
  {__typename:"LabeledEvent",id:"LABEL_BEFORE",createdAt:"2026-08-30T00:00:00Z",label:{name:"human-hold"}},
  {__typename:"AutoMergeEnabledEvent",id:"AME_SOURCE_1",createdAt:"2026-08-30T00:00:00Z",enabler:{login:"nathanjohnpayne"}}
]' > "$FRESH_TMP/state/timeline.json"
fresh_run --reconcile 7 owner/repo
same_second_before_rc=$FRESH_RC
jq '. + [{
  __typename:"LabeledEvent",id:"LABEL_AFTER",
  createdAt:"2026-08-30T00:00:00Z",label:{name:"human-hold"}
}]' "$FRESH_TMP/state/timeline.json" > "$FRESH_TMP/state/timeline.next"
mv "$FRESH_TMP/state/timeline.next" "$FRESH_TMP/state/timeline.json"
fresh_run --reconcile 7 owner/repo
same_second_after_rc=$FRESH_RC
if [ "$same_second_before_rc" -eq 0 ] && [ "$same_second_after_rc" -eq 4 ] \
   && jq -e '.terminal == true and .active == false' "$FRESH_TMP/out" >/dev/null; then
  pass "same-second labels are classified by source-event ordinal, not timestamp"
else
  fail "same-second event ordering misclassified pre-arm or post-arm label history"
fi

# A behind arm follows the same capture path. Behindness is delegated to the
# merge queue rather than converted into a synchronize event.
fresh_reset
jq '.mergeStateStatus = "BEHIND"' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"
mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json"
fresh_run --reconcile 7 owner/repo
if [ "$FRESH_RC" -eq 0 ] \
   && jq -e '.active == true and .targetHead == "head111" and .queueClaimed == false' "$FRESH_TMP/out" >/dev/null \
   && jq -e '.headRefOid == "head111" and .autoMergeRequest == null' "$FRESH_TMP/state/pr.json" >/dev/null \
   && [ ! -s "$FRESH_TMP/state/update-calls.log" ]; then
  pass "behind native arm becomes queue intent without branch update"
else
  fail "behind queue intent rewrote the PR or failed to remain eligible"
fi

# GitHub timestamp precision can reproduce the same arm tuple. A confirmed
# disable followed by that exact tuple is still a fresh owner action and gets a
# distinct generation; the predecessor becomes terminal first.
fresh_reset
cp "$FRESH_TMP/state/pr.json" "$FRESH_TMP/state/original-arm.json"
fresh_run --reconcile 7 owner/repo
same_arm_gen1=$(jq -r .generation "$FRESH_TMP/out")
cp "$FRESH_TMP/state/original-arm.json" "$FRESH_TMP/state/pr.json"
jq '. + [{
  __typename:"AutoMergeEnabledEvent",id:"AME_SOURCE_2",
  createdAt:"2026-08-30T00:00:00Z",enabler:{login:"nathanjohnpayne"}
}]' "$FRESH_TMP/state/timeline.json" > "$FRESH_TMP/state/timeline.next"
mv "$FRESH_TMP/state/timeline.next" "$FRESH_TMP/state/timeline.json"
fresh_run --reconcile 7 owner/repo
same_arm_gen2=$(jq -r .generation "$FRESH_TMP/out")
same_arm_payloads=$(fresh_marker_payloads)
if [ "$FRESH_RC" -eq 0 ] && [ "$same_arm_gen1" != "$same_arm_gen2" ] \
   && [ "$(jq '[.[] | select(.kind == "intent")] | length' <<<"$same_arm_payloads")" -eq 2 ] \
   && jq -e --arg old "$same_arm_gen1" 'any(.[]; .kind == "terminal" and .generation == $old)' <<<"$same_arm_payloads" >/dev/null; then
  pass "identical native re-arms receive distinct one-shot queue generations"
else
  fail "identical re-arm collapsed into predecessor authority"
fi

# An outcome-unknown disable is terminal and never replayed. A still-visible
# arm cannot be mistaken for either the old authority or a proven new re-arm.
fresh_reset
: > "$FRESH_TMP/state/disable-outcome-unknown-live"
fresh_run --reconcile 7 owner/repo
unknown_disable_first_rc=$FRESH_RC
fresh_run --reconcile 7 owner/repo
unknown_disable_second_rc=$FRESH_RC
unknown_disable_payloads=$(fresh_marker_payloads)
if [ "$unknown_disable_first_rc" -eq 6 ] && [ "$unknown_disable_second_rc" -eq 6 ] \
   && [ "$(grep -c '^disable-auto$' "$FRESH_TMP/state/events.log")" -eq 1 ] \
   && jq -e '.autoMergeRequest != null' "$FRESH_TMP/state/pr.json" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "terminal")] | length' <<<"$unknown_disable_payloads")" -eq 1 ]; then
  pass "ambiguous native-arm retraction is terminal and never retried"
else
  fail "ambiguous native-arm retraction replayed or retained resumable authority"
fi

# Queue claim is first-writer-only. The helper records authorization but makes
# no enqueue/merge mutation itself.
fresh_reset
fresh_run --reconcile 7 owner/repo
claim_generation=$(jq -r .generation "$FRESH_TMP/out")
fresh_run --claim-queue 7 "$claim_generation" head111 QUEUE owner/repo
queue_claim_first_rc=$FRESH_RC
fresh_run --claim-queue 7 "$claim_generation" head111 QUEUE owner/repo
queue_claim_second_rc=$FRESH_RC
queue_claim_payloads=$(fresh_marker_payloads)
if [ "$queue_claim_first_rc" -eq 0 ] && [ "$queue_claim_second_rc" -eq 4 ] \
   && [ "$(jq '[.[] | select(.kind == "queue-claim")] | length' <<<"$queue_claim_payloads")" -eq 1 ] \
   && [ ! -s "$FRESH_TMP/state/merge-mutations.log" ]; then
  pass "queue claim is first-writer-only and helper performs no merge mutation"
else
  fail "queue claim replay retained authority or helper mutated merge state"
fi

# A crash after claim but before an entry-bound release is outcome-unknown.
# Reconciliation consumes it and never permits a second enqueue attempt.
fresh_run --reconcile 7 owner/repo
claim_without_release_payloads=$(fresh_marker_payloads)
if [ "$FRESH_RC" -eq 6 ] \
   && jq -e '.active == false and .terminal == true and .queueClaimed == true and .queueReleased == false' "$FRESH_TMP/out" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "queue-claim")] | length' <<<"$claim_without_release_payloads")" -eq 1 ]; then
  pass "unreleased queue claim terminalizes without retry authority"
else
  fail "unreleased queue claim remained resumable"
fi

# A successful enqueue must be released against the exact live entry. While
# that entry remains it waits; ejection/removal is terminal and requires re-arm.
fresh_reset
fresh_run --reconcile 7 owner/repo
release_generation=$(jq -r .generation "$FRESH_TMP/out")
fresh_run --claim-queue 7 "$release_generation" head111 QUEUE owner/repo
jq '.mergeQueueEntry = {
  id:"ENTRY",headCommit:{oid:"head111"},mergeQueue:{id:"QUEUE"}
}' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"
mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json"
fresh_run --release-queue 7 "$release_generation" head111 QUEUE ENTRY owner/repo
release_rc=$FRESH_RC
fresh_run --reconcile 7 owner/repo
released_wait_rc=$FRESH_RC
released_wait_status=$(cat "$FRESH_TMP/out")
jq '.mergeQueueEntry = null' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"
mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json"
fresh_run --reconcile 7 owner/repo
released_removed_rc=$FRESH_RC
released_payloads=$(fresh_marker_payloads)
if [ "$release_rc" -eq 0 ] && [ "$released_wait_rc" -eq 4 ] && [ "$released_removed_rc" -eq 4 ] \
   && jq -e '.active == true and .queueReleased == true and .terminal == false' <<<"$released_wait_status" >/dev/null \
   && jq -e '.active == false and .terminal == true' "$FRESH_TMP/out" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "queue-released")] | length' <<<"$released_payloads")" -eq 1 ]; then
  pass "entry-bound release waits while live and terminalizes after queue removal"
else
  fail "released queue entry was not reconciled exactly (release=$release_rc wait=$released_wait_rc removed=$released_removed_rc)"
fi

# Mutable authority loss never updates the branch or silently follows a new
# head. Holds, conflicts, and head changes consume the captured generation.
for revocation_case in hold conflict head-change; do
  fresh_reset
  fresh_run --reconcile 7 owner/repo
  case "$revocation_case" in
    hold) printf '%s\n' '[{"name":"human-hold"}]' > "$FRESH_TMP/state/label-pages.jsons" ;;
    conflict) jq '.mergeable = "CONFLICTING" | .mergeStateStatus = "DIRTY"' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"; mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json" ;;
    head-change) jq '.headRefOid = "head222"' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"; mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json" ;;
  esac
  fresh_run --reconcile 7 owner/repo
  if [ "$FRESH_RC" -eq 4 ] \
     && jq -e '.active == false and .terminal == true' "$FRESH_TMP/out" >/dev/null \
     && [ ! -s "$FRESH_TMP/state/update-calls.log" ]; then
    pass "$revocation_case consumes queue generation without branch update"
  else
    fail "$revocation_case did not fail closed"
  fi
done

# UNKNOWN mergeability is a wait, not a mutation or terminal guess.
fresh_reset
jq '.mergeable = "UNKNOWN" | .mergeStateStatus = "UNKNOWN"' "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"
mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json"
fresh_run --reconcile 7 owner/repo
if [ "$FRESH_RC" -eq 4 ] && jq -e '.active == true and .terminal == false' "$FRESH_TMP/out" >/dev/null \
   && [ ! -s "$FRESH_TMP/state/update-calls.log" ]; then
  pass "unknown mergeability waits without head mutation"
else
  fail "unknown mergeability was guessed or terminalized"
fi

# Workflow-token revocation is authority-losing only. It is accepted solely
# from github-actions[bot], is idempotent, and makes the author generation
# terminal before any later cleanup can touch a newer native arm.
fresh_reset
fresh_run --reconcile 7 owner/repo
protective_generation=$(jq -r .generation "$FRESH_TMP/out")
FRESH_TOKEN_MODE=workflow-token
fresh_run --protective-revoke 7 "$protective_generation" "test protective stop" owner/repo
protective_first_rc=$FRESH_RC
fresh_run --protective-revoke 7 "$protective_generation" "test protective stop" owner/repo
protective_second_rc=$FRESH_RC
unset FRESH_TOKEN_MODE
fresh_run --status 7 owner/repo
protective_payloads=$(fresh_marker_payloads)
if [ "$protective_first_rc" -eq 0 ] && [ "$protective_second_rc" -eq 0 ] \
   && jq -e '.active == false and .terminal == true and .protectiveRevocation != null' "$FRESH_TMP/out" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "protective-revocation")] | length' <<<"$protective_payloads")" -eq 1 ] \
   && [ "$(jq '[.[] | select(.body | contains("**Mergepath protective revocation.**")) | .user.login] | unique | . == ["github-actions[bot]"]' "$FRESH_TMP/state/comments.json")" = true ]; then
  pass "protective bot revocation is durable, identity-bound, and idempotent"
else
  fail "protective revocation was forgeable, duplicated, or non-terminal"
fi

# A released entry is never dequeued by PR ID: that API cannot bind the
# entry generation and could remove a later requeue. The exact-generation
# revocation remains durable while the required bridge fails the old group and
# GitHub owns its ejection.
fresh_reset
fresh_run --reconcile 7 owner/repo
released_revoke_generation=$(jq -r .generation "$FRESH_TMP/out")
fresh_run --claim-queue 7 "$released_revoke_generation" head111 QUEUE owner/repo
jq '.mergeQueueEntry = {id:"ENTRY",headCommit:{oid:"head111"},mergeQueue:{id:"QUEUE"}}' \
  "$FRESH_TMP/state/pr.json" > "$FRESH_TMP/state/pr.next"
mv "$FRESH_TMP/state/pr.next" "$FRESH_TMP/state/pr.json"
fresh_run --release-queue 7 "$released_revoke_generation" head111 QUEUE ENTRY owner/repo
released_revoke_release_rc=$FRESH_RC
FRESH_TOKEN_MODE=workflow-token
fresh_run --protective-revoke 7 "$released_revoke_generation" "test released-entry stop" owner/repo
released_revoke_rc=$FRESH_RC
unset FRESH_TOKEN_MODE
released_revoke_payloads=$(fresh_marker_payloads)
if [ "$released_revoke_release_rc" -eq 0 ] && [ "$released_revoke_rc" -eq 0 ] \
   && jq -e '.mergeQueueEntry.id == "ENTRY"' "$FRESH_TMP/state/pr.json" >/dev/null \
   && [ "$(jq '[.[] | select(.kind == "protective-revocation")] | length' <<<"$released_revoke_payloads")" -eq 1 ] \
   && ! grep -Fq 'dequeuePullRequest' "$FRESHNESS_SUBJECT"; then
  pass "released generation is revoked without a cross-generation dequeue mutation"
else
  fail "released revocation mutated the queue entry or lost its durable stop"
fi

# A stale cleanup invocation cannot revoke the current owner generation.
fresh_reset
fresh_run --reconcile 7 owner/repo
fresh_generation=$(jq -r .generation "$FRESH_TMP/out")
FRESH_TOKEN_MODE=workflow-token
fresh_run --protective-revoke 7 stale-generation "stale cleanup" owner/repo
stale_revoke_rc=$FRESH_RC
unset FRESH_TOKEN_MODE
stale_revoke_payloads=$(fresh_marker_payloads)
if [ "$stale_revoke_rc" -eq 4 ] \
   && [ "$(jq '[.[] | select(.kind == "protective-revocation")] | length' <<<"$stale_revoke_payloads")" -eq 0 ]; then
  pass "stale cleanup cannot revoke a current generation"
else
  fail "protective cleanup crossed a generation boundary"
fi

# Label pagination is complete before queue admission. A page-two hold consumes
# the captured generation; no update or merge helper path exists.
fresh_reset
jq -n '[range(0;100) | {name:("label-" + tostring)}]' > "$FRESH_TMP/state/labels-page-one"
printf '%s\n' '[{"name":"human-hold"}]' > "$FRESH_TMP/state/labels-page-two"
cat "$FRESH_TMP/state/labels-page-one" "$FRESH_TMP/state/labels-page-two" > "$FRESH_TMP/state/label-pages.jsons"
fresh_run --reconcile 7 owner/repo
if [ "$FRESH_RC" -eq 4 ] && jq -e '.active == false and .terminal == true' "$FRESH_TMP/out" >/dev/null \
   && jq -e '.autoMergeRequest == null' "$FRESH_TMP/state/pr.json" >/dev/null \
   && [ ! -s "$FRESH_TMP/state/update-calls.log" ]; then
  pass "complete label pagination sees page-two hold before queue claim"
else
  fail "page-two hold escaped queue generation revocation"
fi

if [ -x "$FRESHNESS_SUBJECT" ] \
   && grep -Fq 'queue-claim' "$FRESHNESS_SUBJECT" \
   && grep -Fq 'queue-released' "$FRESHNESS_SUBJECT" \
   && grep -Fq 'protective-revocation' "$FRESHNESS_SUBJECT" \
   && ! grep -Fq 'update-branch' "$FRESHNESS_SUBJECT" \
   && ! grep -Fq 'claim-merge' "$FRESHNESS_SUBJECT" \
   && ! grep -Eq 'pulls/.*/merge|merge-async' "$FRESHNESS_SUBJECT"; then
  pass "queue helper has no branch-update or direct-merge fallback"
else
  fail "queue helper retained a branch-update or direct-merge path"
fi


echo "test_approval_merge_continuation: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

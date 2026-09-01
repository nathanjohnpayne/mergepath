# shellcheck shell=bash
# scripts/lib/merge-queue-protection.sh
#
# Side-effect-free rollout reader plus administrative topology proof for
# Mergepath's initial singleton merge queue. Trusted default-branch admission
# callers use the topology proof before preserving a native arm. The final
# merge-group authorization is an organization-ruleset required workflow and
# deliberately uses only a read-only token, so it validates live queue/group
# bindings without performing administrator-only inventory reads.

MERGEPATH_MERGE_QUEUE_ACTIONS_APP_ID=15368
readonly MERGEPATH_MERGE_QUEUE_ACTIONS_APP_ID

# mergepath_merge_queue_rollout_config POLICY_FILE
#
# Reads the trusted default-branch rollout fence. Missing keys are disabled.
# Canary mode binds one PR and one exact head; enabled mode deliberately
# rejects a leftover canary selector. Both live modes require an activation
# timestamp so a queue entry created before the audited rollout cannot be
# adopted after the fact.
mergepath_merge_queue_rollout_config() {
  [ "$#" -eq 1 ] || return 1
  local policy="$1" mode canary_pr canary_head promotion_pr
  local enabled_at ruleset_id target_repository_id workflow_repository
  local workflow_repository_id workflow_ref workflow_sha
  type review_policy_scalar >/dev/null 2>&1 || return 1
  [ -r "$policy" ] || return 1
  mode=$(review_policy_scalar "$policy" merge_queue_rollout_mode)
  canary_pr=$(review_policy_scalar "$policy" merge_queue_canary_pr)
  canary_head=$(review_policy_scalar "$policy" merge_queue_canary_head)
  promotion_pr=$(review_policy_scalar "$policy" merge_queue_promotion_pr)
  enabled_at=$(review_policy_scalar "$policy" merge_queue_enabled_at)
  ruleset_id=$(review_policy_scalar "$policy" merge_queue_ruleset_id)
  target_repository_id=$(review_policy_scalar "$policy" \
    merge_queue_target_repository_id)
  workflow_repository=$(review_policy_scalar "$policy" \
    merge_queue_required_workflow_repository)
  workflow_repository_id=$(review_policy_scalar "$policy" \
    merge_queue_required_workflow_repository_id)
  workflow_ref=$(review_policy_scalar "$policy" \
    merge_queue_required_workflow_ref)
  workflow_sha=$(review_policy_scalar "$policy" \
    merge_queue_required_workflow_sha)
  [ -n "$mode" ] || mode=disabled
  [ -n "$canary_pr" ] || canary_pr=0
  [ -n "$promotion_pr" ] || promotion_pr=0
  [ -n "$ruleset_id" ] || ruleset_id=0
  [ -n "$target_repository_id" ] || target_repository_id=0
  [ -n "$workflow_repository_id" ] || workflow_repository_id=0
  case "$canary_pr" in *[!0-9]*|'') return 1 ;; esac
  case "$promotion_pr" in *[!0-9]*|'') return 1 ;; esac
  case "$ruleset_id" in *[!0-9]*|'') return 1 ;; esac
  case "$target_repository_id" in *[!0-9]*|'') return 1 ;; esac
  case "$workflow_repository_id" in *[!0-9]*|'') return 1 ;; esac
  case "$mode" in
    disabled)
      [ "$canary_pr" -eq 0 ] && [ -z "$canary_head" ] \
        && [ "$promotion_pr" -eq 0 ] \
        && [ -z "$enabled_at" ] && [ "$ruleset_id" -eq 0 ] \
        && [ "$target_repository_id" -eq 0 ] \
        && [ -z "$workflow_repository" ] \
        && [ "$workflow_repository_id" -eq 0 ] \
        && [ -z "$workflow_ref" ] && [ -z "$workflow_sha" ] || return 1
      ;;
    canary)
      [ "$canary_pr" -gt 0 ] && [ "$promotion_pr" -gt 0 ] \
        && [ "$canary_pr" -ne "$promotion_pr" ] \
        && [ "$ruleset_id" -gt 0 ] \
        && [ "$target_repository_id" -gt 0 ] \
        && [ "$workflow_repository_id" -gt 0 ] || return 1
      case "$workflow_repository" in */*) ;; *) return 1 ;; esac
      [ "${workflow_repository#*/}" = "${workflow_repository##*/}" ] \
        || return 1
      printf '%s' "$canary_head" \
        | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$' || return 1
      printf '%s' "$enabled_at" \
        | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
        || return 1
      printf '%s' "$workflow_ref" \
        | grep -Eq '^[^[:space:]]+$' || return 1
      printf '%s' "$workflow_sha" \
        | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$' || return 1
      ;;
    enabled)
      [ "$canary_pr" -eq 0 ] && [ -z "$canary_head" ] \
        && [ "$promotion_pr" -eq 0 ] && [ "$ruleset_id" -gt 0 ] \
        && [ "$target_repository_id" -gt 0 ] \
        && [ "$workflow_repository_id" -gt 0 ] || return 1
      case "$workflow_repository" in */*) ;; *) return 1 ;; esac
      [ "${workflow_repository#*/}" = "${workflow_repository##*/}" ] \
        || return 1
      printf '%s' "$enabled_at" \
        | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
        || return 1
      printf '%s' "$workflow_ref" \
        | grep -Eq '^[^[:space:]]+$' || return 1
      printf '%s' "$workflow_sha" \
        | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$' || return 1
      ;;
    *) return 1 ;;
  esac
  jq -cnS --arg mode "$mode" --argjson canary_pr "$canary_pr" \
    --arg canary_head "$canary_head" --argjson promotion_pr "$promotion_pr" \
    --arg enabled_at "$enabled_at" --argjson ruleset_id "$ruleset_id" \
    --argjson target_repository_id "$target_repository_id" \
    --arg workflow_repository "$workflow_repository" \
    --argjson workflow_repository_id "$workflow_repository_id" \
    --arg workflow_ref "$workflow_ref" --arg workflow_sha "$workflow_sha" \
    '{mode:$mode,canary_pr:$canary_pr,canary_head:$canary_head,
      promotion_pr:$promotion_pr,enabled_at:$enabled_at,
      ruleset_id:$ruleset_id,
      target_repository_id:$target_repository_id,
      workflow_repository:$workflow_repository,
      workflow_repository_id:$workflow_repository_id,
      workflow_ref:$workflow_ref,workflow_sha:$workflow_sha}'
}

# mergepath_merge_queue_validate_required_workflow CONFIG TARGET_REPO
#   WORKFLOW_REPOSITORY WORKFLOW_FILE_PATH WORKFLOW_REF WORKFLOW_SHA
#
# Binds the runtime job identity exposed by GitHub Actions to the source
# repository/path/ref/SHA that the target base predeclares. The source must be
# a distinct, non-fork repository in the same organization. Both repository
# ids are read back through the public metadata endpoint; no administrator
# credential is needed.
mergepath_merge_queue_validate_required_workflow() {
  [ "$#" -eq 6 ] || return 1
  local config="$1" target="$2" workflow_repository="$3"
  local workflow_file_path="$4" workflow_ref="$5" workflow_sha="$6"
  local expected_repository expected_path expected_ref expected_sha
  local expected_target_id expected_source_id target_snapshot source_snapshot
  expected_repository=$(printf '%s' "$config" | jq -er '
    .workflow_repository | select(type == "string" and length > 0)
  ') || return 1
  expected_target_id=$(printf '%s' "$config" | jq -er '
    .target_repository_id | select(type == "number" and floor == . and . > 0)
  ') || return 1
  expected_source_id=$(printf '%s' "$config" | jq -er '
    .workflow_repository_id |
    select(type == "number" and floor == . and . > 0)
  ') || return 1
  expected_ref=$(printf '%s' "$config" | jq -er '
    .workflow_ref | select(type == "string" and length > 0)
  ') || return 1
  expected_sha=$(printf '%s' "$config" | jq -er '
    .workflow_sha |
    select(type == "string" and test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$"))
  ') || return 1
  expected_path='.github/workflows/mergepath-merge-queue-authorization.yml'
  [ "$workflow_repository" = "$expected_repository" ] \
    && [ "$workflow_repository" != "$target" ] \
    && [ "$workflow_file_path" = "$expected_path" ] \
    && [ "$workflow_sha" = "$expected_sha" ] \
    && [ "$workflow_ref" = \
      "$workflow_repository/$workflow_file_path@$expected_ref" ] \
    || return 1
  target_snapshot=$(gh api "repos/$target") || return 1
  source_snapshot=$(gh api "repos/$workflow_repository") || return 1
  jq -en --argjson target "$target_snapshot" --argjson source "$source_snapshot" \
    --arg target_name "$target" --arg source_name "$workflow_repository" \
    --argjson target_id "$expected_target_id" \
    --argjson source_id "$expected_source_id" '
      $target.id == $target_id and $target.full_name == $target_name and
      $target.owner.type == "Organization" and
      $source.id == $source_id and $source.full_name == $source_name and
      $source.owner.type == "Organization" and
      $source.owner.login == $target.owner.login and
      $source.fork == false and $source.archived == false and
      $source.disabled == false and
      (if $target.visibility == "public" then $source.visibility == "public"
       elif $target.visibility == "internal" then
         ($source.visibility == "public" or $source.visibility == "internal")
       else true end)
    ' >/dev/null 2>&1
}

# mergepath_merge_queue_validate_effective_rules RULES_JSON CONFIG REPO
#   [MERGE_METHOD]
#
# The effective-rules endpoint returns active rules only and needs metadata
# read permission. It cannot prove the private bypass list, so this runtime
# proof supplements rather than replaces the administrator rollout audit.
mergepath_merge_queue_validate_effective_rules() {
  [ "$#" -ge 3 ] && [ "$#" -le 4 ] || return 1
  local rules="$1" config="$2" repo="$3" merge_method="${4:-}"
  local owner=${repo%%/*}
  case "$repo" in */*) ;; *) return 1 ;; esac
  case "$merge_method" in ''|MERGE|SQUASH|REBASE) ;; *) return 1 ;; esac
  printf '%s' "$rules" | jq -e \
    --arg owner "$owner" --arg method "$merge_method" \
    --argjson rollout "$config" '
      type == "array" and
      ([.[] | select(.type == "merge_queue")] | length) == 1 and
      ([.[] | select(.type == "workflows")] | length) == 1 and
      ([.[] | select(.type == "merge_queue")][0] as $rule |
        $rule.ruleset_id == $rollout.ruleset_id and
        $rule.ruleset_source_type == "Organization" and
        $rule.ruleset_source == $owner and
        ($rule.parameters as $mq |
          $mq.grouping_strategy == "ALLGREEN" and
          $mq.max_entries_to_build == 1 and
          $mq.max_entries_to_merge == 1 and
          $mq.min_entries_to_merge == 1 and
          (($method == "" and
            (["MERGE","SQUASH","REBASE"] | index($mq.merge_method)) != null) or
           ($method != "" and $mq.merge_method == $method)) and
          ($mq.check_response_timeout_minutes | type == "number" and
            floor == . and . > 0) and
          ($mq.min_entries_to_merge_wait_minutes | type == "number" and
            floor == . and . >= 0))) and
      ([.[] | select(.type == "workflows")][0] as $rule |
        $rule.ruleset_id == $rollout.ruleset_id and
        $rule.ruleset_source_type == "Organization" and
        $rule.ruleset_source == $owner and
        ($rule.parameters as $wf |
          $wf.do_not_enforce_on_create == false and
          ($wf.workflows | type == "array" and length == 2) and
          all($wf.workflows[];
            .repository_id == $rollout.workflow_repository_id and
            .ref == $rollout.workflow_ref and .sha == $rollout.workflow_sha) and
          ([$wf.workflows[].path] | sort) == [
            ".github/workflows/mergepath-merge-queue-authorization.yml",
            ".github/workflows/mergepath-repo-lint.yml"
          ]))
    ' >/dev/null 2>&1
}

# mergepath_merge_queue_rollout_is_active CONFIG NOW
#
# rc 0: canary/enabled rollout whose activation instant has arrived.
# rc 4: valid disabled rollout.
# rc 5: valid canary/enabled rollout scheduled in the future. Cleanup callers
#       must not mutate across that activation boundary because disable has no
#       compare-and-swap precondition.
# rc 1: malformed config or clock. Cleanup callers use this distinction so an
#       active rollout can never fall through to an unconditional disable.
mergepath_merge_queue_rollout_is_active() {
  [ "$#" -eq 2 ] || return 1
  local config="$1" now="$2" mode enabled_at
  mode=$(printf '%s' "$config" \
    | jq -er '.mode | select(type == "string")') || return 1
  case "$mode" in
    disabled) return 4 ;;
    canary|enabled) ;;
    *) return 1 ;;
  esac
  enabled_at=$(printf '%s' "$config" \
    | jq -er '.enabled_at | select(type == "string")') || return 1
  printf '%s' "$now" | grep -Eq \
    '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
    || return 1
  printf '%s' "$enabled_at" | grep -Eq \
    '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
    || return 1
  jq -en --arg value "$now" '$value | fromdateiso8601' >/dev/null 2>&1 \
    || return 1
  jq -en --arg value "$enabled_at" '$value | fromdateiso8601' \
    >/dev/null 2>&1 || return 1
  jq -en --arg now "$now" --arg enabled "$enabled_at" '
    ($now | fromdateiso8601) >= ($enabled | fromdateiso8601)
  ' >/dev/null 2>&1 || return 5
}

# mergepath_merge_queue_rollout_role CONFIG PR HEAD
#
# Prints canary, promotion, or enabled. rc 4 is valid but disabled/out of scope.
mergepath_merge_queue_rollout_role() {
  [ "$#" -eq 3 ] || return 1
  local config="$1" pr="$2" head="$3"
  local mode canary_pr canary_head promotion_pr
  case "$pr" in *[!0-9]*|'') return 1 ;; esac
  printf '%s' "$head" \
    | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$' || return 1
  mode=$(printf '%s' "$config" | jq -er '.mode | select(type == "string")') \
    || return 1
  canary_pr=$(printf '%s' "$config" \
    | jq -er '.canary_pr | select(type == "number" and floor == . and . >= 0)') \
    || return 1
  canary_head=$(printf '%s' "$config" \
    | jq -er '.canary_head | select(type == "string")') || return 1
  promotion_pr=$(printf '%s' "$config" \
    | jq -er '.promotion_pr | select(type == "number" and floor == . and . >= 0)') \
    || return 1
  case "$mode" in
    disabled) return 4 ;;
    canary)
      if [ "$pr" -eq "$canary_pr" ] && [ "$head" = "$canary_head" ]; then
        printf '%s\n' canary
      # The trusted base predeclares the promotion PR, while the later native
      # owner action binds its then-current exact head. Requiring the future
      # promotion commit hash here would make the canary base contain a hash
      # whose value depends on that same base commit.
      elif [ "$pr" -eq "$promotion_pr" ]; then
        printf '%s\n' promotion
      else
        return 4
      fi
      ;;
    enabled)
      [ "$canary_pr" -eq 0 ] && [ -z "$canary_head" ] \
        && [ "$promotion_pr" -eq 0 ] || return 1
      printf '%s\n' enabled
      ;;
    *) return 1 ;;
  esac
}

# mergepath_merge_queue_rollout_entry_scope CONFIG PR HEAD ENQUEUED_AT CREATED_AT
#
# Adds the activation-epoch check to rollout_role and prints the same role.
# Enabled mode also excludes PRs created before activation; the predeclared
# canary and transition slots are intentional exceptions.
mergepath_merge_queue_rollout_entry_scope() {
  [ "$#" -eq 5 ] || return 1
  local config="$1" pr="$2" head="$3" enqueued_at="$4" created_at="$5"
  local enabled_at role
  role=$(mergepath_merge_queue_rollout_role "$config" "$pr" "$head") || return $?
  enabled_at=$(printf '%s' "$config" \
    | jq -er '.enabled_at | select(type == "string")') || return 1
  jq -en --arg enabled "$enabled_at" --arg enqueued "$enqueued_at" '
    try (($enqueued | fromdateiso8601) >= ($enabled | fromdateiso8601))
    catch false
  ' >/dev/null 2>&1 || return 1
  if [ "$role" = "enabled" ]; then
    jq -en --arg enabled "$enabled_at" --arg created "$created_at" '
      try (($created | fromdateiso8601) >= ($enabled | fromdateiso8601))
      catch false
    ' >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$role"
}

# mergepath_merge_queue_verify_promotion_prerequisite CONFIG REPO BRANCH
#   AUTHOR LIVE_BASE_SHA
#
# Promotion is predeclared before queue activation, but it is not eligible
# until the exact configured canary head has merged into this live base. This
# makes the later owner enqueue the explicit canary-to-enabled decision.
mergepath_merge_queue_verify_promotion_prerequisite() {
  [ "$#" -eq 5 ] || return 1
  local config="$1" repo="$2" branch="$3" author="$4" live_base="$5"
  local canary_pr canary_head snapshot merge_sha compare
  canary_pr=$(printf '%s' "$config" | jq -er '
    .canary_pr | select(type == "number" and floor == . and . > 0)
  ') || return 1
  canary_head=$(printf '%s' "$config" | jq -er '
    .canary_head |
    select(type == "string" and test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$"))
  ') || return 1
  snapshot=$(gh api "repos/$repo/pulls/$canary_pr") || return 1
  printf '%s' "$snapshot" | jq -e \
    --arg repo "$repo" --arg branch "$branch" --arg author "$author" \
    --arg head "$canary_head" '
      .merged == true and .state == "closed" and
      .head.sha == $head and .head.repo.full_name == $repo and
      .base.ref == $branch and .base.repo.full_name == $repo and
      .user.login == $author and
      (.merged_at | type == "string" and length > 0) and
      (.merge_commit_sha | type == "string" and
        test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$"))
    ' >/dev/null 2>&1 || return 1
  merge_sha=$(printf '%s' "$snapshot" | jq -r .merge_commit_sha) || return 1
  compare=$(gh api "repos/$repo/compare/$merge_sha...$live_base") || return 1
  printf '%s' "$compare" | jq -e --arg merge "$merge_sha" '
    (.status == "identical" or .status == "ahead") and
    .base_commit.sha == $merge and .merge_base_commit.sha == $merge
  ' >/dev/null 2>&1
}

# mergepath_merge_queue_verify_promotion_transition CONFIG REPO HEAD_SHA
#
# Reads the predeclared transition head as inert data and prints `enabled` or
# `disabled` only when it clears the canary selectors exactly. Promotion keeps
# the original activation instant; rollback clears it. The content is never
# executed. This lets the same predeclared slot finish or abort the canary.
mergepath_merge_queue_verify_promotion_transition() {
  [ "$#" -eq 3 ] || return 1
  local config="$1" repo="$2" head="$3" policy_file candidate rc=0
  case "$repo" in */*) ;; *) return 1 ;; esac
  printf '%s' "$head" \
    | grep -Eq '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$' || return 1
  printf '%s' "$config" | jq -e '.mode == "canary"' >/dev/null 2>&1 \
    || return 1
  type review_policy_scalar >/dev/null 2>&1 || return 1
  policy_file=$(mktemp) || return 1
  if ! gh api -H 'Accept: application/vnd.github.raw+json' \
    "repos/$repo/contents/.github/review-policy.yml?ref=$head" \
    > "$policy_file"; then
    rm -f "$policy_file"
    return 1
  fi
  candidate=$(mergepath_merge_queue_rollout_config "$policy_file") || rc=1
  rm -f "$policy_file"
  [ "$rc" -eq 0 ] || return 1
  jq -ern --argjson base "$config" --argjson candidate "$candidate" '
    if $base.mode != "canary" or
      $candidate.canary_pr != 0 or $candidate.canary_head != "" or
      $candidate.promotion_pr != 0
    then empty
    elif $candidate.mode == "enabled" and
      $candidate.enabled_at == $base.enabled_at and
      $candidate.ruleset_id == $base.ruleset_id and
      $candidate.target_repository_id == $base.target_repository_id and
      $candidate.workflow_repository == $base.workflow_repository and
      $candidate.workflow_repository_id == $base.workflow_repository_id and
      $candidate.workflow_ref == $base.workflow_ref and
      $candidate.workflow_sha == $base.workflow_sha
    then "enabled"
    elif $candidate.mode == "disabled" and $candidate.enabled_at == ""
    then "disabled"
    else empty
    end
  '
}

# GitHub's live schema does not expose BranchProtectionRule.requiresMergeQueue.
# The administrative audit therefore binds the live queue twice (implicit and
# explicit branch lookup), the exact classic protection, and one active
# organization ruleset. That ruleset requires both the singleton queue and the
# SHA-pinned required workflow. Runtime merge-group authorization does not use
# this admin-only reader; GitHub's required-workflow rule is its native gate.
# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
MERGEPATH_MERGE_QUEUE_TOPOLOGY_QUERY='query($owner:String!,$name:String!,$branch:String!){
  viewer{login}
  repository(owner:$owner,name:$name){
    databaseId nameWithOwner viewerPermission visibility
    owner{__typename login}
    defaultBranchRef{name prefix target{... on Commit{oid}}}
    implicitQueue:mergeQueue{
      id repository{nameWithOwner}
      configuration{
        maximumEntriesToBuild maximumEntriesToMerge minimumEntriesToMerge
        mergeMethod mergingStrategy
      }
    }
    explicitQueue:mergeQueue(branch:$branch){
      id repository{nameWithOwner}
      configuration{
        maximumEntriesToBuild maximumEntriesToMerge minimumEntriesToMerge
        mergeMethod mergingStrategy
      }
    }
    branchProtectionRules(first:2){
      totalCount pageInfo{hasNextPage endCursor}
      nodes{
        pattern
        matchingRefs(first:2){
          totalCount pageInfo{hasNextPage endCursor}
          nodes{id name prefix target{... on Commit{oid}}}
        }
      }
    }
  }
}'
readonly MERGEPATH_MERGE_QUEUE_TOPOLOGY_QUERY

# mergepath_merge_queue_validate_classic_protection PROTECTION_JSON
#
# rc 0: the complete classic protection object requires exactly the six
#       reviewed queue contexts, all pinned to GitHub Actions, with strict
#       base freshness, administrator enforcement, stale-review dismissal,
#       conversation resolution, and no pull-request-review bypass actors.
# rc 1: any field is missing, malformed, permissive, or different.
mergepath_merge_queue_validate_classic_protection() {
  [ "$#" -eq 1 ] || return 1
  printf '%s' "$1" | jq -e \
    --argjson actions_app_id "$MERGEPATH_MERGE_QUEUE_ACTIONS_APP_ID" '
      def queue_contexts: [
        "Label Gate",
        "Self-Review Required",
        "CodeRabbit unresolved blocking findings",
        "Codex P1 unresolved threads",
        "Merge clearance gate",
        "lint"
      ] | sort;
      type == "object" and
      (.required_status_checks | type == "object") and
      .required_status_checks.strict == true and
      (.required_status_checks.contexts | type == "array") and
      all(.required_status_checks.contexts[]; type == "string" and length > 0) and
      ([.required_status_checks.contexts[]] | sort) == queue_contexts and
      (.required_status_checks.checks | type == "array") and
      all(.required_status_checks.checks[];
        (.context | type == "string" and length > 0) and
        .app_id == $actions_app_id) and
      ([.required_status_checks.checks[].context] | sort) == queue_contexts and
      (.enforce_admins | type == "object") and
      .enforce_admins.enabled == true and
      (.required_pull_request_reviews | type == "object") and
      .required_pull_request_reviews.dismiss_stale_reviews == true and
      (.required_pull_request_reviews | has("bypass_pull_request_allowances")) and
      ((.required_pull_request_reviews.bypass_pull_request_allowances == null) or
        ((.required_pull_request_reviews.bypass_pull_request_allowances | type) == "object" and
         (.required_pull_request_reviews.bypass_pull_request_allowances.users | type) == "array" and
         (.required_pull_request_reviews.bypass_pull_request_allowances.users | length) == 0 and
         (.required_pull_request_reviews.bypass_pull_request_allowances.teams | type) == "array" and
         (.required_pull_request_reviews.bypass_pull_request_allowances.teams | length) == 0 and
         (.required_pull_request_reviews.bypass_pull_request_allowances.apps | type) == "array" and
         (.required_pull_request_reviews.bypass_pull_request_allowances.apps | length) == 0)) and
      (.required_conversation_resolution | type == "object") and
      .required_conversation_resolution.enabled == true
    ' >/dev/null 2>&1
}

# mergepath_merge_queue_read_topology REPO DEFAULT_BRANCH RULESET_ID
#   WORKFLOW_REPOSITORY_ID
#
# rc 0: stdout is one JSON snapshot containing the same-response GraphQL
#       identity/queue/rule proof plus complete inherited rulesets, source
#       workflow state, and the classic branch-protection object.
# rc 1: any read, pagination, encoding, or JSON-shape step failed.
#
# Prerequisite: callers source scripts/lib/gh-api-array.sh first.
mergepath_merge_queue_read_topology() {
  [ "$#" -eq 4 ] || return 1
  local repo="$1" branch="$2" ruleset_id="$3" workflow_repository_id="$4"
  local owner name raw graph rulesets ruleset source_repo source_repo_name
  local source_authorization_workflow source_repo_lint_workflow
  local encoded protection
  case "$repo" in */*) ;; *) return 1 ;; esac
  owner=${repo%%/*}
  name=${repo#*/}
  case "$owner:$name" in :*|*:|*:*/*) return 1 ;; esac
  [ -n "$branch" ] || return 1
  case "$ruleset_id" in *[!0-9]*|'') return 1 ;; esac
  [ "$ruleset_id" -gt 0 ] || return 1
  case "$workflow_repository_id" in *[!0-9]*|'') return 1 ;; esac
  [ "$workflow_repository_id" -gt 0 ] || return 1
  type gh_api_array >/dev/null 2>&1 || return 1

  raw=$(gh api graphql -f query="$MERGEPATH_MERGE_QUEUE_TOPOLOGY_QUERY" \
    -f owner="$owner" -f name="$name" -f branch="$branch") || return 1
  graph=$(printf '%s' "$raw" | jq -ce '
    select(((.errors // []) | length) == 0) |
    .data.repository as $repo |
    select($repo != null) |
    {
      viewer_login: .data.viewer.login,
      repository_id: $repo.databaseId,
      repository: $repo.nameWithOwner,
      viewer_permission: $repo.viewerPermission,
      visibility: $repo.visibility,
      owner_type: $repo.owner.__typename,
      owner_login: $repo.owner.login,
      default_branch: {
        name: $repo.defaultBranchRef.name,
        prefix: $repo.defaultBranchRef.prefix,
        oid: $repo.defaultBranchRef.target.oid
      },
      implicit_queue: (if $repo.implicitQueue == null then null else {
        id: $repo.implicitQueue.id,
        repository: $repo.implicitQueue.repository.nameWithOwner,
        configuration: $repo.implicitQueue.configuration
      } end),
      explicit_queue: (if $repo.explicitQueue == null then null else {
        id: $repo.explicitQueue.id,
        repository: $repo.explicitQueue.repository.nameWithOwner,
        configuration: $repo.explicitQueue.configuration
      } end),
      protection_rules: {
        total_count: $repo.branchProtectionRules.totalCount,
        has_next: $repo.branchProtectionRules.pageInfo.hasNextPage,
        end_cursor: $repo.branchProtectionRules.pageInfo.endCursor,
        nodes: [$repo.branchProtectionRules.nodes[] | {
          pattern,
          matching_refs: {
            total_count: .matchingRefs.totalCount,
            has_next: .matchingRefs.pageInfo.hasNextPage,
            end_cursor: .matchingRefs.pageInfo.endCursor,
            nodes: [.matchingRefs.nodes[] | {
              id, name, prefix, oid: .target.oid
            }]
          }
        }]
      }
    }
  ') || return 1

  rulesets=$(gh_api_array \
    "repos/$repo/rulesets?includes_parents=true&per_page=100" \
    "repository and inherited rulesets") || {
      echo "$GH_API_ARRAY_ERROR" >&2
      return 1
  }
  ruleset=$(gh api "orgs/$owner/rulesets/$ruleset_id") || return 1
  source_repo=$(gh api "repositories/$workflow_repository_id") || return 1
  source_repo_name=$(printf '%s' "$source_repo" | jq -er '
    .full_name | select(type == "string" and test("^[^/]+/[^/]+$"))
  ') || return 1
  source_authorization_workflow=$(gh api \
    "repos/$source_repo_name/actions/workflows/mergepath-merge-queue-authorization.yml") \
    || return 1
  source_repo_lint_workflow=$(gh api \
    "repos/$source_repo_name/actions/workflows/mergepath-repo-lint.yml") \
    || return 1
  encoded=$(jq -rn --arg branch "$branch" '$branch | @uri') || return 1
  [ -n "$encoded" ] || return 1
  protection=$(gh api "repos/$repo/branches/$encoded/protection") || return 1
  jq -cn --argjson graph "$graph" --argjson rulesets "$rulesets" \
    --argjson ruleset "$ruleset" --argjson source_repo "$source_repo" \
    --argjson source_authorization_workflow "$source_authorization_workflow" \
    --argjson source_repo_lint_workflow "$source_repo_lint_workflow" \
    --argjson protection "$protection" \
    '{graph:$graph,rulesets:$rulesets,ruleset:$ruleset,
      source_repository:$source_repo,
      source_authorization_workflow:$source_authorization_workflow,
      source_repo_lint_workflow:$source_repo_lint_workflow,
      protection:$protection}'
}

# mergepath_merge_queue_validate_topology SNAPSHOT REPO DEFAULT_BRANCH AUTHOR
#   BASE_SHA QUEUE_ID QUEUE_CONFIG_JSON ROLLOUT_CONFIG_JSON
#
# Validates identity/permission before trusting a possibly permission-filtered
# rule inventory, then binds both queue aliases and the single matching ref to
# the caller's independently read live queue and event base.
mergepath_merge_queue_validate_topology() {
  [ "$#" -eq 8 ] || return 1
  local snapshot="$1" repo="$2" branch="$3" author="$4"
  local base_sha="$5" queue_id="$6" queue_config="$7" rollout="$8"
  local protection
  printf '%s' "$snapshot" | jq -e \
    --arg repo "$repo" --arg branch "$branch" --arg author "$author" \
    --arg base "$base_sha" --arg queue "$queue_id" \
    --argjson expected_config "$queue_config" --argjson rollout "$rollout" '
      type == "object" and
      .graph.viewer_login == $author and
      .graph.repository == $repo and
      (.graph.repository_id | type == "number" and floor == . and . > 0) and
      .graph.repository_id == $rollout.target_repository_id and
      .graph.viewer_permission == "ADMIN" and
      .graph.owner_type == "Organization" and
      (.graph.owner_login | type == "string" and length > 0) and
      .graph.default_branch.name == $branch and
      .graph.default_branch.prefix == "refs/heads/" and
      .graph.default_branch.oid == $base and
      (.graph.implicit_queue | type == "object") and
      (.graph.explicit_queue | type == "object") and
      .graph.implicit_queue.id == $queue and
      .graph.explicit_queue.id == $queue and
      .graph.implicit_queue.repository == $repo and
      .graph.explicit_queue.repository == $repo and
      .graph.implicit_queue.configuration == $expected_config and
      .graph.explicit_queue.configuration == $expected_config and
      .graph.implicit_queue == .graph.explicit_queue and
      .graph.protection_rules.total_count == 1 and
      .graph.protection_rules.has_next == false and
      (.graph.protection_rules.nodes | type == "array" and length == 1) and
      .graph.protection_rules.nodes[0].pattern == $branch and
      (.graph.protection_rules.nodes[0].pattern |
        ((contains("*") or contains("?") or contains("[")) | not)) and
      .graph.protection_rules.nodes[0].matching_refs.total_count == 1 and
      .graph.protection_rules.nodes[0].matching_refs.has_next == false and
      (.graph.protection_rules.nodes[0].matching_refs.nodes |
        type == "array" and length == 1) and
      .graph.protection_rules.nodes[0].matching_refs.nodes[0].name == $branch and
      .graph.protection_rules.nodes[0].matching_refs.nodes[0].prefix == "refs/heads/" and
      .graph.protection_rules.nodes[0].matching_refs.nodes[0].oid == $base and
      (.graph.protection_rules.nodes[0].matching_refs.nodes[0].id |
        type == "string" and length > 0) and
      (.rulesets | type == "array" and length == 1) and
      .rulesets[0].id == $rollout.ruleset_id and
      .rulesets[0].source_type == "Organization" and
      .rulesets[0].source == .graph.owner_login and
      .rulesets[0].enforcement == "active" and
      (.ruleset | type == "object") and
      .ruleset.id == $rollout.ruleset_id and
      .ruleset.source_type == "Organization" and
      .ruleset.source == .graph.owner_login and
      .ruleset.target == "branch" and .ruleset.enforcement == "active" and
      (.ruleset.bypass_actors | type == "array" and length == 0) and
      (.ruleset.conditions | type == "object") and
      (.ruleset.conditions | keys | sort) == ["ref_name","repository_id"] and
      .ruleset.conditions.ref_name.include == ["~DEFAULT_BRANCH"] and
      .ruleset.conditions.ref_name.exclude == [] and
      .ruleset.conditions.repository_id.repository_ids ==
        [$rollout.target_repository_id] and
      (.ruleset.rules | type == "array" and length == 2) and
      ([.ruleset.rules[].type] | sort) == ["merge_queue","workflows"] and
      ([.ruleset.rules[] | select(.type == "merge_queue")] | length) == 1 and
      ([.ruleset.rules[] | select(.type == "merge_queue")][0].parameters as $mq |
        $mq.grouping_strategy == "ALLGREEN" and
        $mq.max_entries_to_build == 1 and
        $mq.max_entries_to_merge == 1 and
        $mq.min_entries_to_merge == 1 and
        $mq.merge_method == $expected_config.mergeMethod and
        ($mq.check_response_timeout_minutes | type == "number" and floor == . and . > 0) and
        ($mq.min_entries_to_merge_wait_minutes | type == "number" and floor == . and . >= 0)) and
      ([.ruleset.rules[] | select(.type == "workflows")] | length) == 1 and
      ([.ruleset.rules[] | select(.type == "workflows")][0].parameters as $wf |
        $wf.do_not_enforce_on_create == false and
        ($wf.workflows | type == "array" and length == 2) and
        all($wf.workflows[];
          .repository_id == $rollout.workflow_repository_id and
          .ref == $rollout.workflow_ref and .sha == $rollout.workflow_sha) and
        ([$wf.workflows[].path] | sort) == [
          ".github/workflows/mergepath-merge-queue-authorization.yml",
          ".github/workflows/mergepath-repo-lint.yml"
        ]) and
      .source_repository.id == $rollout.workflow_repository_id and
      .source_repository.full_name == $rollout.workflow_repository and
      .source_repository.owner.login == .graph.owner_login and
      .source_repository.owner.type == "Organization" and
      .source_repository.fork == false and
      .source_repository.archived == false and
      .source_repository.disabled == false and
      (if .graph.visibility == "PUBLIC" then
         .source_repository.visibility == "public"
       elif .graph.visibility == "INTERNAL" then
         (.source_repository.visibility == "public" or
          .source_repository.visibility == "internal")
       elif .graph.visibility == "PRIVATE" then true
       else false end) and
      .source_authorization_workflow.path ==
        ".github/workflows/mergepath-merge-queue-authorization.yml" and
      .source_authorization_workflow.state == "disabled_manually" and
      .source_repo_lint_workflow.path ==
        ".github/workflows/mergepath-repo-lint.yml" and
      .source_repo_lint_workflow.state == "disabled_manually" and
      (.protection | type == "object")
    ' >/dev/null 2>&1 || return 1
  protection=$(printf '%s' "$snapshot" | jq -c '.protection') || return 1
  mergepath_merge_queue_validate_classic_protection "$protection"
}

# mergepath_merge_queue_topology_signature SNAPSHOT
mergepath_merge_queue_topology_signature() {
  [ "$#" -eq 1 ] || return 1
  printf '%s' "$1" | jq -ceS '.'
}

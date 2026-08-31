# shellcheck shell=bash
# scripts/lib/merge-queue-protection.sh
#
# Side-effect-free topology reader, validator, and signature for Mergepath's
# initial singleton merge-queue rollout. Admission and merge-group
# authorization share this exact proof so neither can silently weaken the
# other. The library reads only: it never mutates repository or queue state.

MERGEPATH_MERGE_QUEUE_ACTIONS_APP_ID=15368
readonly MERGEPATH_MERGE_QUEUE_ACTIONS_APP_ID

# GitHub's live schema does not expose BranchProtectionRule.requiresMergeQueue.
# The initial rollout therefore uses a stricter compensating invariant: one
# classic rule total, whose literal pattern and sole matching ref are the
# default branch. Querying both the omitted default queue and the explicit
# default-branch queue in the same response proves GitHub resolves that one
# eligible branch to one queue identity/configuration.
# shellcheck disable=SC2016 # GraphQL variables are intentionally literal.
MERGEPATH_MERGE_QUEUE_TOPOLOGY_QUERY='query($owner:String!,$name:String!,$branch:String!){
  viewer{login}
  repository(owner:$owner,name:$name){
    nameWithOwner viewerPermission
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

# mergepath_merge_queue_read_topology REPO DEFAULT_BRANCH
#
# rc 0: stdout is one JSON snapshot containing the same-response GraphQL
#       identity/queue/rule proof plus complete inherited rulesets and the
#       classic branch-protection object.
# rc 1: any read, pagination, encoding, or JSON-shape step failed.
#
# Prerequisite: callers source scripts/lib/gh-api-array.sh first.
mergepath_merge_queue_read_topology() {
  [ "$#" -eq 2 ] || return 1
  local repo="$1" branch="$2" owner name raw graph rulesets encoded protection
  case "$repo" in */*) ;; *) return 1 ;; esac
  owner=${repo%%/*}
  name=${repo#*/}
  case "$owner:$name" in :*|*:|*:*/*) return 1 ;; esac
  [ -n "$branch" ] || return 1
  type gh_api_array >/dev/null 2>&1 || return 1

  raw=$(gh api graphql -f query="$MERGEPATH_MERGE_QUEUE_TOPOLOGY_QUERY" \
    -f owner="$owner" -f name="$name" -f branch="$branch") || return 1
  graph=$(printf '%s' "$raw" | jq -ce '
    select(((.errors // []) | length) == 0) |
    .data.repository as $repo |
    select($repo != null) |
    {
      viewer_login: .data.viewer.login,
      repository: $repo.nameWithOwner,
      viewer_permission: $repo.viewerPermission,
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
  encoded=$(jq -rn --arg branch "$branch" '$branch | @uri') || return 1
  [ -n "$encoded" ] || return 1
  protection=$(gh api "repos/$repo/branches/$encoded/protection") || return 1
  jq -cn --argjson graph "$graph" --argjson rulesets "$rulesets" \
    --argjson protection "$protection" \
    '{graph:$graph,rulesets:$rulesets,protection:$protection}'
}

# mergepath_merge_queue_validate_topology SNAPSHOT REPO DEFAULT_BRANCH AUTHOR
#   BASE_SHA QUEUE_ID QUEUE_CONFIG_JSON
#
# Validates identity/permission before trusting a possibly permission-filtered
# rule inventory, then binds both queue aliases and the single matching ref to
# the caller's independently read live queue and event base.
mergepath_merge_queue_validate_topology() {
  [ "$#" -eq 7 ] || return 1
  local snapshot="$1" repo="$2" branch="$3" author="$4"
  local base_sha="$5" queue_id="$6" queue_config="$7" protection
  printf '%s' "$snapshot" | jq -e \
    --arg repo "$repo" --arg branch "$branch" --arg author "$author" \
    --arg base "$base_sha" --arg queue "$queue_id" \
    --argjson expected_config "$queue_config" '
      type == "object" and
      .graph.viewer_login == $author and
      .graph.repository == $repo and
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
      (.rulesets | type == "array" and length == 0) and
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

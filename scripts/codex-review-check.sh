#!/usr/bin/env bash
# scripts/codex-review-check.sh — Phase 4 external-review merge gate
#
# Runtime prerequisite: one working structured YAML parser, selected by
# policy_yaml_to_json: mikefarah yq v4, Python3 with PyYAML, or Ruby YAML/JSON.
# This applies to direct callers as well as the merge-clearance dispatcher.
# Missing/broken parsers remain configuration errors (exit3), never clearance.
# Caller inventory and an environment probe: docs/agents/testing-requirements.md
# section "Direct checker runtime prerequisites" (#2314).
#
# Verifies that a pull request is ready to merge under the Phase 4
# external-review flow. Read-only. Never merges, labels, or comments
# on the PR.
#
# Usage:
#   scripts/codex-review-check.sh <PR_NUMBER> [REPO]
#   scripts/codex-review-check.sh --approval-readiness-only <PR_NUMBER> [REPO]
#   scripts/codex-review-check.sh --require-codex-on-head <PR_NUMBER> [REPO]
#     Full checks, but no older-content carry-forward or Phase 4b substitute
#     may stand in for Codex on this exact head (#2139).
#
# Arguments:
#   PR_NUMBER  Required. The pull request number (integer).
#   REPO       Optional. "owner/repo". Defaults to the current repo.
#
# Environment:
#   GH_TOKEN   Required. Needs pull_requests:read + checks:read.
#
# Merge gate (all three must pass):
#
#   (a) Required CI checks are green.
#       `gh pr checks` reports no failing or pending required checks.
#
#   (b) At least one APPROVED review from a reviewer identity in
#       codex.available_reviewers (e.g., nathanpayne-claude,
#       nathanpayne-cursor, nathanpayne-codex) is present on the PR,
#       from an account != the PR author.
#
#   (c) Codex (when codex.enabled=true) or a Phase 4b substitute
#       reviewer has cleared on or after the current HEAD commit via
#       one of four anchored signals:
#
#         - A COMMENTED review from the Codex bot on the current HEAD
#           with NO unaddressed P0/P1 inline findings, OR
#         - **Issue-comment verdict (#600/#567):** a Codex-bot PR issue
#           comment carrying its stable affirmative verdict phrasing
#           ("Didn't find any major issues") AND a `Reviewed commit:
#           <sha>` line whose complete 40-character SHA equals HEAD_SHA
#           (HEAD-anchored), with NO unaddressed P0/P1 inline findings
#           on HEAD. Codex routes its verdict here rather than to a
#           review object. PR reactions have no commit identity and
#           carry no clearance authority. Fail-closed: a
#           stale-HEAD, findings-bearing, changes-requested, or
#           unrecognized verdict does not match. OR
#         - **Same-content carry-forward (#705):** when the current HEAD
#           has no Codex signal of its own, an older affirmative Codex
#           issue-comment verdict whose `Reviewed commit` has the same
#           external-review fingerprint as the current head. The
#           fingerprint hashes the tree object IDs for the files that
#           triggered external review, so a pure update-branch/base-only
#           sync does not force a redundant Codex re-review. Any current
#           HEAD Codex signal still wins and can fail closed. OR
#         - **Phase 4b substitute (#218):** an APPROVED review on the
#           current HEAD (`commit_id == HEAD_SHA`) from a non-author
#           identity in `available_reviewers`, gated on
#           `codex.allow_phase_4b_substitute` (default true). This
#           handles the case where the Codex App is unavailable
#           (not review-ready, timeout, agent usage limits) and an
#           external CLI reviewer (e.g., nathanpayne-cursor or
#           nathanpayne-codex) carries the cross-agent merge gate
#           per REVIEW_POLICY.md § Phase 4b. Set the knob to false
#           for repos that genuinely require Codex bot clearance and
#           not a substitute Phase 4b reviewer. Mirrors gate (b)
#           branch 1's filter shape, scoped to HEAD via commit_id.
#           A Codex request by the configured author outside the
#           request generation an automated approval recorded (or, with
#           no record, not older than the approval) supersedes it until
#           Codex answers (#1598).
#
#       The merge gate explicitly does NOT require an APPROVED review
#       state from the Codex bot. The ChatGPT Codex Connector GitHub
#       App never emits APPROVED — it uses COMMENTED with inline
#       findings, or an affirmative issue-comment verdict. Unanchored
#       PR reactions are observations rather than review clearance.
#       When codex.enabled=false, this script ignores Codex bot
#       review signals entirely and gate (c) can clear only through
#       the Phase 4b substitute branch when enabled.
#
# "Unaddressed" heuristic for v1:
#   A P0/P1 finding is considered unaddressed if it exists on the
#   current HEAD (original_commit_id == HEAD or commit_id == HEAD) in
#   Codex's LATEST review round. Findings from earlier rounds that
#   are not re-raised by Codex on the current HEAD are considered
#   implicitly addressed — the agent either fixed them or Codex
#   accepted a rebuttal. This is the simpler end of the two options
#   discussed in the #35 refinement; see #35 comment thread for the
#   reply-matching version if false-negatives become a problem.
#
# Exit codes:
#   0   All three Phase 4 POLICY gate conditions pass. This does NOT mean
#       GitHub will accept the merge: branch protection is evaluated
#       separately and can still refuse. Most often it wants an APPROVED
#       review OBJECT, and a Codex issue-comment verdict is not a review
#       object — so a verdict-cleared PR can stay BLOCKED / REVIEW_REQUIRED on
#       any repo whose branch protection sets required_approving_review_count
#       >= 1. That count is per-repo and changes over time, so read the target
#       repo's protection rather than assuming one (#2552). See mergepath#1059.
#   1   At least one gate condition fails. A one-line reason is
#       printed to stderr.
#   2   Diagnostic or strict substitution probe: Codex cannot report because
#       a fresh account/connection block prevents current-request clearance.
#   3   API / infrastructure error. Error message on stderr.
#
# Design notes:
#   - Read-only. The only API calls are GETs: pulls, reviews, comments,
#     timeline, commits, checks. No POSTs, no PATCHes, no DELETEs.
#   - Uses jq for all JSON parsing. No ad-hoc string extraction.
#   - The available_reviewers list is read from .github/review-policy.yml
#     at runtime via the same state-machine awk parser used in
#     agent-review.yml post-#54.
#
# References:
#   - Project #2 — External Review (Phase 4 Review)
#   - #35 — this script
#   - #29 — live observations
#   - REVIEW_POLICY.md § Phase 4a merge gate (canonical policy)
#   - #37 — scripts/hooks/gh-pr-guard.sh extension that will call this
#     script before allowing `gh pr merge` on a labeled PR

set -euo pipefail

# --- preflight auto-source (#282) ------------------------------------------
# Auto-source the op-preflight cache when GH_TOKEN is unset and a fresh
# cache exists for this agent. codex-review-check.sh is read-only, so
# reviewer scope is the right PAT — but the auto-source picks whatever
# is in the cache, both PATs are available, and we only need one for
# the API calls below.
__CODEX_CHECK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -r "$__CODEX_CHECK_DIR/lib/preflight-helpers.sh" ]; then
  # shellcheck source=lib/preflight-helpers.sh
  . "$__CODEX_CHECK_DIR/lib/preflight-helpers.sh"
  preflight_require_token reviewer || true
fi

# --- gh retry helper (#324) ------------------------------------------------
# Wrap gh calls (statusCheckRollup read in particular) in 3×30s retry on
# transient failures (HTTP 5xx, rate-limit, "Resource not accessible by
# integration"). Permanent 4xx errors break out immediately. The
# canonical helper lives at scripts/lib/gh-retry-helpers.sh and is
# declared as a `requires:` dep of this script in .mergepath-sync.yml,
# so propagated consumers always carry it. The existence-guarded
# fallback below means a hand-built or partial install still runs
# (without retry) rather than aborting with "with_gh_retry: command
# not found" at the call site.
if [ -r "$__CODEX_CHECK_DIR/lib/gh-retry-helpers.sh" ]; then
  # shellcheck source=lib/gh-retry-helpers.sh
  . "$__CODEX_CHECK_DIR/lib/gh-retry-helpers.sh"
else
  with_gh_retry() { "$@"; }
fi

# --- shared Codex request/summary selectors (#1276, #1550) ------------------
# Read-only jq selectors shared with codex-review-request.sh, declared as a
# `requires:` of this script. Sourced existence-guarded so a Codex-disabled
# run never needs it; crc_select_codex_review_summary fails closed (exit 3)
# when the gate actually needs the Review Summary selector and it is absent.
if [ -r "$__CODEX_CHECK_DIR/lib/codex-request-evidence.sh" ]; then
  # shellcheck source=lib/codex-request-evidence.sh
  . "$__CODEX_CHECK_DIR/lib/codex-request-evidence.sh"
fi

# Governing author authority uses the same YAML parser as Phase 4b capture,
# including valid flow-style/quoted keys. A missing parser is unknown authority.
if [ ! -r "$__CODEX_CHECK_DIR/lib/feedback-policy-helpers.sh" ]; then
  echo "ERROR: governing-policy parser missing: $__CODEX_CHECK_DIR/lib/feedback-policy-helpers.sh" >&2
  exit 3
fi
# shellcheck source=lib/feedback-policy-helpers.sh
. "$__CODEX_CHECK_DIR/lib/feedback-policy-helpers.sh"

# --- Codex failure-marker regexes (#722) ------------------------------------
# Source the shared usage-limit / not-connected marker patterns so gate (c)'s
# failure message can name an account-level quota or app-not-connected block
# as the real cause when Codex has not cleared — instead of the generic "no
# Codex signal" text that reads as review latency. Diagnostic only: it never
# changes the merge decision (the gate still fails closed). Existence-guarded
# / flag-gated so a consumer mid-sync-skew degrades to the old message rather
# than hard-erroring; declared as a `requires:` of this script.
CODEX_FAILURE_MARKERS_OK=false
if [ -r "$__CODEX_CHECK_DIR/lib/codex-failure-markers.sh" ]; then
  # shellcheck source=lib/codex-failure-markers.sh
  . "$__CODEX_CHECK_DIR/lib/codex-failure-markers.sh"
  CODEX_FAILURE_MARKERS_OK=true
fi

# Shared available_reviewers reader (#453) — replaces the local
# double-quote-only parser so coderabbit-wait.sh and this script parse the
# allow-list identically (dash + inline comment + BOTH quote styles +
# whitespace). Hard-require it: REVIEWERS below is a fail-closed gate input
# (an empty list exits 3), so a missing helper must error, not degrade.
if [ ! -r "$__CODEX_CHECK_DIR/lib/reviewers-helpers.sh" ]; then
  echo "ERROR: reviewers-helpers missing: $__CODEX_CHECK_DIR/lib/reviewers-helpers.sh" >&2
  exit 3
fi
# shellcheck source=lib/reviewers-helpers.sh
. "$__CODEX_CHECK_DIR/lib/reviewers-helpers.sh"

# Shared paginated-list reader (#1008) — the fetch → capture → flatten
# algorithm fetch_api_array below used to carry inline, alongside seven other
# copies. Hard-required for the same reason reviewers-helpers is: the changed-
# files, reviews and reactions reads are fail-closed gate inputs, and an
# undefined reader would surface as `command not found` rather than as a
# decision.
if [ ! -r "$__CODEX_CHECK_DIR/lib/gh-api-array.sh" ]; then
  echo "ERROR: gh-api-array helper missing: $__CODEX_CHECK_DIR/lib/gh-api-array.sh" >&2
  exit 3
fi
# shellcheck source=lib/gh-api-array.sh
. "$__CODEX_CHECK_DIR/lib/gh-api-array.sh"

# Shared branch-requirement resolver (#1064, subsuming #1063). Gate (a)'s
# required-check filter is a fail-closed gate input in the same sense as the
# two above: without it the gate cannot tell "this branch requires nothing"
# from "this token may not read the branch's rules", and it is exactly that
# conflation that made gate (a) pass without examining a single check run.
# Hard-require it — a degraded mode here IS the defect.
if [ ! -r "$__CODEX_CHECK_DIR/lib/branch-requirements.sh" ]; then
  echo "ERROR: branch-requirements helper missing: $__CODEX_CHECK_DIR/lib/branch-requirements.sh" >&2
  exit 3
fi
# shellcheck source=lib/branch-requirements.sh
. "$__CODEX_CHECK_DIR/lib/branch-requirements.sh"

# Shared PR-body identity parser (#1121). Every consumer that reads
# `Authoring-Agent:` MUST go through this, because the answer decides which
# reviewer identity may clear gate (b) and whether the same-agent Codex-signal
# fallback is even eligible. A local regex here and a stricter parser in the
# guard can disagree on the same body -- a marker inside an HTML comment is not
# a declaration, and only a markdown-aware parser can tell. Hard-required for
# the same reason as the two helpers above: this is a fail-closed gate input.
if [ ! -r "$__CODEX_CHECK_DIR/lib/pr-body-contract.sh" ]; then
  echo "ERROR: pr-body-contract helper missing: $__CODEX_CHECK_DIR/lib/pr-body-contract.sh" >&2
  exit 3
fi
# shellcheck source=lib/pr-body-contract.sh
. "$__CODEX_CHECK_DIR/lib/pr-body-contract.sh"

# Automated Phase 4b review provenance (#2968). Gates (b) and (c) count a
# review that claims automated Phase 4b provenance only when the round ledger
# reserved it, or reserved it under a valid owner authorization. Hard-required:
# without the classifier a hand-posted header-bearing approval would clear.
if [ ! -r "$__CODEX_CHECK_DIR/lib/p4b-review-provenance.sh" ]; then
  echo "ERROR: Phase 4b provenance helper missing: $__CODEX_CHECK_DIR/lib/p4b-review-provenance.sh" >&2
  exit 3
fi
# shellcheck source=lib/p4b-review-provenance.sh
. "$__CODEX_CHECK_DIR/lib/p4b-review-provenance.sh"

# --- argument parsing -------------------------------------------------------

# --diagnostic-signal-only (#814) and --approval-readiness-only (#1062) are
# FLAGS, deliberately not environment variables (CodeRabbit Major on #835).
#
# It skips gate (b) and disables the #705 carry-forward so the run reports
# purely on "did Codex speak on THIS head", which is what the same-head
# barrier needs. That WEAKENS a gate, and this script is the delegate of a
# REQUIRED status check invoked by scripts/merge-clearance-gate.sh, by
# .github/workflows/agent-review.yml and by the auto-clear workflow. An
# environment variable is inherited by every child process, so any of those
# callers would silently pick it up from a runner env, an exported shell
# variable, or a workflow-level `env:` block, and the required gate would stop
# checking for reviewer approval without anyone asking it to.
#
# A flag cannot be inherited. Callers that want a narrowed read-only answer
# pass it explicitly; callers that do not, cannot get it by accident.
#
# The three pre-existing env knobs are left as-is on purpose: SKIP_CI narrows
# scope, and REQUIRE_APPROVAL_ON_HEAD=1 / ALLOW_PHASE_4B_SUBSTITUTE=false both
# make the gate STRICTER. Inheriting those is safe in a way inheriting this
# one is not.
DIAGNOSTIC_SIGNAL_ONLY=0
APPROVAL_READINESS_ONLY=0
REQUIRE_CODEX_ON_HEAD=0
_crc_positional=()
for _arg in "$@"; do
  case "$_arg" in
    --diagnostic-signal-only) DIAGNOSTIC_SIGNAL_ONLY=1 ;;
    --approval-readiness-only) APPROVAL_READINESS_ONLY=1 ;;
    --require-codex-on-head) REQUIRE_CODEX_ON_HEAD=1 ;;
    *) _crc_positional+=("$_arg") ;;
  esac
done
set -- ${_crc_positional[@]+"${_crc_positional[@]}"}

if [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ] && [ "$APPROVAL_READINESS_ONLY" = "1" ]; then
  echo "ERROR: choose only one diagnostic mode" >&2
  exit 3
fi

if [ "$REQUIRE_CODEX_ON_HEAD" = 1 ] && { [ "$DIAGNOSTIC_SIGNAL_ONLY" = 1 ] || [ "$APPROVAL_READINESS_ONLY" = 1 ]; }; then
  echo "ERROR: --require-codex-on-head requires the full clearance check" >&2
  exit 3
fi

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "Usage: $0 [--diagnostic-signal-only|--approval-readiness-only|--require-codex-on-head] <PR_NUMBER> [REPO]" >&2
  exit 3
fi

PR_NUMBER=$1
if ! [[ "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "ERROR: PR_NUMBER must be an integer; got '$PR_NUMBER'" >&2
  exit 3
fi

REPO=${2:-}
if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)
  if [ -z "$REPO" ]; then
    echo "ERROR: could not detect current repo via 'gh repo view'. Pass REPO explicitly." >&2
    exit 3
  fi
fi

if [ -z "${GH_TOKEN:-}" ]; then
  echo "ERROR: GH_TOKEN is required. Either:" >&2
  echo "  - Run: eval \"\$(scripts/op-preflight.sh --agent <agent> --mode review)\"" >&2
  echo "    so this helper auto-sources OP_PREFLIGHT_REVIEWER_PAT, OR" >&2
  echo "  - Set GH_TOKEN inline per REVIEW_POLICY.md § PAT lookup table." >&2
  exit 3
fi

# --- config readers ---------------------------------------------------------

# The policy that governs a PR is the policy of the branch it TARGETS, not
# this trusted default-branch checkout (#769). Callers that have already
# resolved it (merge-clearance-gate.sh) pass it in via
# MERGEPATH_REVIEW_POLICY_PATH to avoid a second API round-trip; callers that
# have not (the auto-clear workflow, direct invocations) get it resolved below
# by the same shared helper, so every consumer of this predicate reads ONE
# policy. Same env-override idiom as scripts/wave-audit.sh.
CONFIG="${MERGEPATH_REVIEW_POLICY_PATH:-.github/review-policy.yml}"
if [ -z "${MERGEPATH_REVIEW_POLICY_PATH:-}" ]; then
  __RESOLVE_POLICY_BIN="$__CODEX_CHECK_DIR/workflow/resolve_base_policy.sh"
  if [ ! -f "$__RESOLVE_POLICY_BIN" ]; then
    # FAIL CLOSED, not warn-and-continue (Codex P1 on #768). Without the
    # resolver this script cannot prove the PR targets the default branch, so
    # continuing would silently check a non-default-base PR against the
    # default-branch policy — the downgrade this whole change removes.
    #
    # Safe to be strict: the resolver travels in the SAME scripts/workflow/ kit
    # entry as this script, so they arrive together in one sync PR. A checkout
    # holding this version of codex-review-check.sh without the resolver is a
    # broken install, not a mid-sync state.
    echo "ERROR: policy resolver missing ($__RESOLVE_POLICY_BIN); cannot determine the governing review policy" >&2
    exit 3
  fi
  if [ -f "$__RESOLVE_POLICY_BIN" ]; then
    # Capture stdout and stderr SEPARATELY: the resolver prints the policy
    # PATH on stdout and warnings on stderr, so merging them (2>&1) would
    # concatenate a warning into the path. Same failure class as #715/#716.
    __resolve_err=$(mktemp "${TMPDIR:-/tmp}/resolve-policy-err.XXXXXX")
    set +e
    __resolved=$(bash "$__RESOLVE_POLICY_BIN" --repo "$REPO" --pr "$PR_NUMBER" \
      --default-config "$CONFIG" 2>"$__resolve_err")
    __resolve_rc=$?
    set -e
    __resolved_msg=$(cat "$__resolve_err" 2>/dev/null || true)
    rm -f "$__resolve_err"
    if [ "$__resolve_rc" -ne 0 ]; then
      # Unknown governing policy — fail closed (exit 3 is this script's
      # config/infrastructure code; callers already fail closed on nonzero).
      echo "ERROR: could not resolve the governing review policy: $__resolved_msg" >&2
      exit 3
    fi
    CONFIG="$__resolved"
    if [ "$CONFIG" != ".github/review-policy.yml" ]; then
      # Capture the temp path in its own variable so cleanup cannot be
      # affected by any later reassignment of CONFIG.
      __POLICY_TMP="$CONFIG"
      trap 'rm -f "$__POLICY_TMP"' EXIT
    fi
  fi
fi

# BEGIN codex_policy_field
# Read one codex.* field from the parsed governing policy (#2901). The earlier
# line-oriented awk reader matched only an unquoted, block-style `field:` key,
# so a quoted key or a flow mapping (`codex: {enabled: false}`) read as unset
# and took the default -- permissive for enabled and allow_phase_4b_substitute.
# The default applies only when the key, or the whole codex block, is absent.
# A present value of the wrong kind, a non-mapping codex block, or a policy
# that could not be parsed returns 1 with a reason on stderr; callers refuse.
# A quoted scalar keeps working ("false", "1800") as the awk reader allowed.
# The shared policy_json_field does the walk (#2913).
codex_field() { # field kind(bool|int|string); reads $AUTHOR_POLICY_JSON
  policy_json_field "${AUTHOR_POLICY_JSON:-}" "codex.$1" "$2"
}
# END codex_policy_field

# Parse the governing policy once, before any codex.* read (#2901). A policy
# that cannot be parsed refuses here instead of every field silently taking
# its default. The resolver above already selected the governing CONFIG.
AUTHOR_POLICY_JSON=$(policy_yaml_to_json "$CONFIG") && [ -n "$AUTHOR_POLICY_JSON" ] || {
  echo "ERROR: governing policy $CONFIG could not be parsed; author_identity and codex.* settings are unknown" >&2
  exit 3
}

# phase_4b_default — controls when Phase 4b fires proactively. Validated
# against the three known values; reject unknowns with a clear error
# pointing at REVIEW_POLICY.md § Phase 4b Triggers. Missing field defaults
# to "fallback-only" (existing-consumer migration semantics per #188).
# From the parsed policy (#2913): the old line-oriented reader missed a quoted
# key or a flow mapping and fell back to fallback-only.
PHASE_4B_DEFAULT=$(policy_json_field "$AUTHOR_POLICY_JSON" phase_4b_default string) || exit 3
PHASE_4B_DEFAULT=${PHASE_4B_DEFAULT:-fallback-only}
case "$PHASE_4B_DEFAULT" in
  fallback-only|complex-changes|always) ;;
  *)
    echo "ERROR: phase_4b_default must be one of: fallback-only, complex-changes, always — got '$PHASE_4B_DEFAULT'" >&2
    echo "       See REVIEW_POLICY.md § Phase 4b Triggers." >&2
    exit 3
    ;;
esac
export PHASE_4B_DEFAULT

BOT_LOGIN=$(codex_field bot_login string) || exit 3
BOT_LOGIN=${BOT_LOGIN:-"chatgpt-codex-connector[bot]"}

CODEX_ENABLED=$(codex_field enabled bool) || exit 3
CODEX_ENABLED=${CODEX_ENABLED:-true}
case "$CODEX_ENABLED" in
  true|false) ;;
  *)
    echo "ERROR: codex.enabled must be true|false; got '$CODEX_ENABLED'" >&2
    exit 3
    ;;
esac

REACTION_FRESHNESS_SECONDS=$(codex_field reaction_freshness_window_seconds int) || exit 3
REACTION_FRESHNESS_SECONDS=${REACTION_FRESHNESS_SECONDS:-1800}
if ! [[ "$REACTION_FRESHNESS_SECONDS" =~ ^[0-9]+$ ]]; then
  echo "ERROR: codex.reaction_freshness_window_seconds must be an integer; got '$REACTION_FRESHNESS_SECONDS'" >&2
  exit 3
fi

# Honor codex.require_ci_green. When true (default), gate (a) runs
# and any non-passing required check blocks merge. When false, gate
# (a) is skipped — useful for emergency or manual flows where CI
# is intentionally bypassed. Codex caught the missing wire-up on
# the nathanpaynedotcom propagation PR #180 (the field was read by
# the policy parser and documented in the codex: block but never
# actually consulted by this script).
REQUIRE_CI_GREEN=$(codex_field require_ci_green bool) || exit 3
REQUIRE_CI_GREEN=${REQUIRE_CI_GREEN:-true}
# Validate strictly (consistent with codex.enabled /
# allow_phase_4b_substitute above) so a config typo can't silently skip
# gate (a) by being treated as "not true" (CodeRabbit ⚠️ Major on PR #429).
case "$REQUIRE_CI_GREEN" in
  true|false) ;;
  *)
    echo "ERROR: codex.require_ci_green must be true|false; got '$REQUIRE_CI_GREEN'" >&2
    exit 3
    ;;
esac

# Per-invocation CI-skip override (#427/#428). scripts/merge-clearance-gate.sh
# delegates the external-review clearance check to THIS script, but it is
# itself a REQUIRED status check (`Merge clearance gate`). Having gate (a)
# wait on the full required-check rollup — which now INCLUDES the
# merge-clearance gate — would deadlock: the gate can never go green
# because it would be blocking on itself. This override forces gate (a) to
# skip for the current invocation ONLY; it does not change config or the
# auto-clear path's behavior, and CI green is still enforced independently
# by the other required checks in branch protection. Honored only when set
# to the literal "1" so a stray empty/other value can't silently weaken CI
# enforcement on the normal path.
if [ "${CODEX_REVIEW_CHECK_SKIP_CI:-}" = "1" ]; then
  REQUIRE_CI_GREEN=false
fi

# Per-invocation gate-(b) HEAD-pin override (#435, the #427/#428 class one
# layer deeper). By default gate (b) branch 1 accepts each reviewer's
# latest-state APPROVED on ANY commit — so a reviewer's approval of an
# earlier head can survive a later push and clear gate (b) while gate (c)
# clears via a fresh on-HEAD Codex signal, merging a HEAD the reviewer never
# approved. When this is "1", gate (b) branch 1 additionally requires the
# APPROVED to be on the current HEAD (commit_id == HEAD_SHA), matching the
# gate-(c) Phase-4b-substitute's HEAD pinning. scripts/merge-clearance-gate.sh
# sets it so its REQUIRED check is fully HEAD-pinned (reviewer + Codex/Phase-4b
# both on HEAD). Unset (default) preserves the auto-clear path's behavior,
# where branch-protection dismiss_stale_reviews is the intended control.
REQUIRE_APPROVAL_ON_HEAD=0
if [ "${CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD:-}" = "1" ]; then
  REQUIRE_APPROVAL_ON_HEAD=1
fi

# Gate (b) bypass, driven by --diagnostic-signal-only (#814).
# Treat gate (b) as satisfied so the run reports purely on gate (c): does a
# Codex signal exist on this head?
#
# The same-head barrier needs that question answered BEFORE it runs a
# reviewer, and gate (b) is evaluated first and hard-fails when no non-author
# APPROVED exists on HEAD — which is precisely the state at the barrier's
# first evaluation, since no Phase 4b approval has been posted yet. Without
# this the composite returns 1 for a gate-(b) reason on essentially every
# first evaluation, the barrier reads permanent NOT-YET, and it can never
# open. Where it happens to return 0, that is gate (b) branch 2 clearing on a
# Codex verdict or carry-forward, which answers a different question.
#
# Default behaviour is byte-identical: without the flag, nothing changes.
# Deliberately NOT combinable with a merge decision — a caller passing it is
# asking a diagnostic question, not clearing a merge.
SKIP_REVIEWER_APPROVAL="$DIAGNOSTIC_SIGNAL_ONLY"

# Carry-forward suppression, driven by the same --diagnostic-signal-only flag.
# Disable the #705 same-content carry-forward so gate (c) can clear ONLY on a
# Codex signal anchored to this exact head.
#
# The carry-forward is consulted precisely when the current head has no Codex
# signal of its own, so without this a caller asking "has Codex spoken on THIS
# head?" gets exit 0 for a verdict on an older commit. That is correct for a
# merge gate — the reviewed content is identical, which is the whole point of
# #705 and #763 — and wrong for a same-head ordering barrier, whose contract
# is head identity, not content identity. Conflating the two would let the
# barrier open before Codex has spoken on the head about to be approved.
#
# Bound to the same flag rather than a separate one: both express the single
# question "did Codex speak on this head", and splitting them would let a
# caller ask half of it.
REQUIRE_HEAD_SIGNAL="$DIAGNOSTIC_SIGNAL_ONLY"
[ "$REQUIRE_CODEX_ON_HEAD" != 1 ] || REQUIRE_HEAD_SIGNAL=1

# Honor codex.allow_phase_4b_substitute. When true (default), gate (c)
# also accepts an APPROVED review on the current HEAD from an
# available_reviewers identity != the PR author as a Codex-equivalent
# clearance signal. This is the merge gate's understanding of Phase 4b
# clearance per REVIEW_POLICY.md § Phase 4b — without it, PRs that
# clear via Phase 4b (Codex App not review-ready, App timeout, agent
# usage limits) leave gate (c) failing forever and the auto-clear
# workflow stops working until a human removes the
# `needs-external-review` label by hand. Set to false for repos that
# genuinely require Codex clearance and not a substitute Phase 4b
# reviewer. See nathanjohnpayne/mergepath#218.
#
# CODEX_REVIEW_CHECK_ALLOW_PHASE_4B_SUBSTITUTE overrides the policy value for a
# single invocation (#727, Codex P2 on #729). The post-clearance fast-path probe
# sets it to `false` so gate (c) requires a HEAD-anchored Codex bot signal
# (affirmative verdict / clean review) and is NOT satisfied by the same
# reviewer APPROVED that already clears gate (b) — otherwise an ordinary
# under-threshold approval with no Codex review would arm the shortened
# CodeRabbit wait and reopen the pre-review merge race. Unset ⇒ policy value.
# The env override skips the policy read entirely; otherwise a refused read
# is the assignment's status, so it exits rather than defaulting to true.
ALLOW_PHASE_4B_SUBSTITUTE=${CODEX_REVIEW_CHECK_ALLOW_PHASE_4B_SUBSTITUTE:-$(codex_field allow_phase_4b_substitute bool)} || exit 3
ALLOW_PHASE_4B_SUBSTITUTE=${ALLOW_PHASE_4B_SUBSTITUTE:-true}
# #2139 under-threshold substitution needs Codex itself on this head, with
# ordinary finding disposition and approval checks still active.
[ "$REQUIRE_CODEX_ON_HEAD" != 1 ] || ALLOW_PHASE_4B_SUBSTITUTE=false
case "$ALLOW_PHASE_4B_SUBSTITUTE" in
  true|false) ;;
  *)
    echo "ERROR: codex.allow_phase_4b_substitute must be true|false; got '$ALLOW_PHASE_4B_SUBSTITUTE'" >&2
    exit 3
    ;;
esac

# read_available_reviewers (and login_is_available_reviewer) now live in
# scripts/lib/reviewers-helpers.sh (sourced above, #453). They default to
# $CONFIG, so this call site is unchanged — but the allow-list now parses
# with the strongest normalization (quoted/commented entries included).
REVIEWERS=$(read_available_reviewers)
if [ -z "$REVIEWERS" ]; then
  echo "ERROR: no available_reviewers found in $CONFIG" >&2
  exit 3
fi
# Read from the policy parsed above rather than guessing authority from line
# shape. Malformed present identities never use the default.
AUTHOR_IDENTITY=$(crqe_policy_author "$AUTHOR_POLICY_JSON") || {
    echo "ERROR: governing policy author_identity could not be read" >&2
    exit 3
  }

# --- logging helpers --------------------------------------------------------

log() {
  echo "[codex-review-check] $*" >&2
}

fail_gate() {
  # #2968: a failing gate names any header-bearing Phase 4b review it refused
  # to count, so the reason the approval did not clear is visible.
  if [ -n "${P4B_PROVENANCE_FLAGS:-}" ]; then
    echo "[codex-review-check] FAIL: $* (not counted, unverified Phase 4b review provenance: $P4B_PROVENANCE_FLAGS; #2968)" >&2
  else
    echo "[codex-review-check] FAIL: $*" >&2
  fi
  exit 1
}

die() {
  local code=$1
  shift
  echo "[codex-review-check] ERROR: $*" >&2
  exit "$code"
}

# Fetch a paginated GitHub REST API endpoint and return the flattened JSON
# array on stdout. The algorithm lives in scripts/lib/gh-api-array.sh (#1008);
# what stays here is this checker's failure ACTION — `die 3`, the infra status
# every caller of this script reads as "could not decide".
fetch_api_array() {
  gh_api_array "$1" "$2" || die 3 "$GH_API_ARRAY_ERROR"
}

# --- fetch PR metadata ------------------------------------------------------

log "PR $REPO#$PR_NUMBER — fetching metadata"

PR_JSON=$(gh api "repos/$REPO/pulls/$PR_NUMBER" 2>&1) || die 3 "failed to fetch PR metadata: $PR_JSON"

HEAD_SHA=$(echo "$PR_JSON" | jq -r '.head.sha')
PR_AUTHOR=$(echo "$PR_JSON" | jq -r '.user.login')
PR_BODY=$(echo "$PR_JSON" | jq -r '.body // ""')
if [ -z "$HEAD_SHA" ] || [ "$HEAD_SHA" = "null" ]; then
  die 3 "could not determine HEAD sha for PR #$PR_NUMBER"
fi

# Extract the Authoring-Agent line and resolve it to the matching reviewer
# identity (e.g., `Authoring-Agent: claude` → `nathanpayne-claude`). Used
# by gate (b) branch 2 (#170) to detect the same-agent author/reviewer
# case where a HEAD-anchored Codex signal can substitute for an APPROVED review.
#
# Pipefail-safe header parse, iteration history:
#
#   r1 (#283 initial): used `echo "$PR_BODY" | grep ... | sed ... | tr ...`
#   assigned to AUTHORING_AGENT. On a PR with no `Authoring-Agent:` line
#   the `grep` step returned rc=1; under `set -eo pipefail` that rc=1
#   bubbled up as the pipeline's exit status and `set -e` aborted the
#   script before `SAME_AGENT_REVIEWER=""` ran on the next line — so any
#   PR missing the header (UI-created, external-contributor, or
#   predating the `gh-pr-guard.sh` Authoring-Agent enforcement on
#   `gh pr create`) blew up the merge gate with an opaque trace.
#
#   r2 (codex CHANGES_REQUESTED): gated extraction on a prior
#   `if printf ... | grep -qiE ...`. The if-test context suppresses
#   `set -e` on the test command, so no-header bodies now took the
#   intended "skip extraction, leave SAME_AGENT_REVIEWER empty" path
#   without aborting.
#
#   r3 (codex CHANGES_REQUESTED): r2 still had a silent failure on
#   LARGE bodies. `printf '%s\n' "$PR_BODY" | grep` is a producer
#   pipe; once the body crosses the 64KB pipe buffer AND the
#   `Authoring-Agent:` header is near the top of the body, grep -q
#   matches and exits early, printf gets SIGPIPE (rc=141), pipefail
#   bubbles the 141 as the pipeline's exit. In the guard `if` test,
#   141 is non-zero → the `if` evaluates false → AUTHORING_AGENT and
#   SAME_AGENT_REVIEWER stay empty even though the header IS present.
#   THE EXACT HOLE r1+r2 set out to close, reopened by a different
#   mechanism. Fix: replace producer pipe with bash herestring
#   `<<<"$PR_BODY"` — no producer process, no SIGPIPE.
#
#   r4 (codex CHANGES_REQUESTED — THIS iteration): r3 still failed
#   case-coverage. The guard's `grep -i` matched any case of the
#   header (e.g. `AUTHORING-AGENT: Claude`), but the extraction
#   `sed -E 's/^[Aa]uthoring-[Aa]gent:[[:space:]]*([A-Za-z0-9_-]+).*/\1/'`
#   only character-classed the FIRST letter of each word — fully-
#   uppercase keys fell through sed unchanged, and the trailing `tr`
#   then lowercased the WHOLE line (`AUTHORING-AGENT: Claude` →
#   `authoring-agent: claude`), so AUTHORING_AGENT was set to the
#   string "authoring-agent: claude" rather than just "claude". The
#   awk suffix match on `-authoring-agent: claude` against
#   `nathanpayne-claude` then failed → SAME_AGENT_REVIEWER="" →
#   same-agent exclusion no-op'd → self-approval hole reopened.
#   GNU sed's `I` regex flag would be the natural fix but BSD/macOS
#   sed doesn't support it, so we can't rely on it.
#
#   Fix: reorder the pipeline so `tr` lowercases BEFORE sed. sed
#   then sees a canonical-lowercase line and uses a strict-lowercase
#   pattern — no character classes needed. Order is grep -i (still
#   case-insensitive on detection) → tr (canonicalize) → sed
#   (extract from canonical). Works for every case-permutation of
#   the header without per-letter character classing.
#   (nathanpayne-codex Phase 4b r4 on PR #283.)
#   SUPERSEDED by the shared parser (#1121). The pipeline described above was
#   correct about case but still read the first RAW line, so a marker inside an
#   HTML comment counted as a declaration here while the guard ignored it. The
#   two then disagreed on the same body, and this side decides gate (b). The
#   shared parser is markdown-aware and returns only a visible marker; it also
#   returns empty when the body carries anything other than exactly one, which
#   leaves SAME_AGENT_REVIEWER empty and keeps the same-agent exclusion armed.
#   FAIL CLOSED on parser trouble. An empty SAME_AGENT_REVIEWER does not mean
#   "no same-agent risk" -- downstream it DISABLES the authoring-agent
#   exclusion, so a parser that cannot run (missing node, absent or broken
#   .mjs) would silently permit exactly the same-agent APPROVED this gate
#   exists to refuse. Distinguish "parsed, and there is no marker" from "could
#   not parse", and treat the latter as a gate error.
AUTHORING_AGENT=""
SAME_AGENT_REVIEWER=""
if [ "$DIAGNOSTIC_SIGNAL_ONLY" != "1" ] && [ "$PR_AUTHOR" = "$AUTHOR_IDENTITY" ]; then
if ! AGENT_COUNT="$(pr_body_authoring_agent_count "$PR_BODY")"; then
  die 3 "shared PR-body parser failed while counting Authoring-Agent markers; refusing to evaluate gate (b) with an unknown authoring agent"
fi
case "$AGENT_COUNT" in
  ''|*[!0-9]*)
    die 3 "shared PR-body parser returned a non-numeric Authoring-Agent count (${AGENT_COUNT:-empty}); refusing to evaluate gate (b)"
    ;;
esac
if [ "$AGENT_COUNT" -ne 1 ]; then
  # NOT a fall-through: an ambiguous or absent marker leaves
  # SAME_AGENT_REVIEWER empty, which the gate-(b) and Phase-4b filters read as
  # "any registered reviewer is acceptable". That is precisely the fail-open
  # this gate exists to prevent, so an unknown authoring agent must abort.
  die 3 "PR body declares $AGENT_COUNT visible Authoring-Agent markers, expected exactly 1; refusing to evaluate gate (b) with an ambiguous authoring agent (an empty same-agent reviewer is read downstream as 'accept any reviewer')"
fi
if [ "$AGENT_COUNT" -eq 1 ]; then
  if ! AUTHORING_AGENT="$(pr_body_authoring_agent "$PR_BODY")"; then
    die 3 "shared PR-body parser failed while reading the Authoring-Agent value; refusing to evaluate gate (b)"
  fi
  if [ -z "$AUTHORING_AGENT" ]; then
    die 3 "shared PR-body parser reported exactly one Authoring-Agent marker but returned an empty value; refusing to evaluate gate (b)"
  fi
  if [ -n "$AUTHORING_AGENT" ]; then
    # Match against available_reviewers via suffix (e.g., "claude"
    # matches "nathanpayne-claude"). Empty if no match — also
    # pipefail-safe: REVIEWERS is small (~3 lines) so SIGPIPE on the
    # `echo` producer cannot fire here, and awk always exits 0 even
    # when no record matched.
    MATCHING_REVIEWERS=$(echo "$REVIEWERS" | awk -v agent="-$AUTHORING_AGENT" '$0 ~ agent"$" { print }')
    MATCHING_REVIEWER_COUNT=$(printf '%s\n' "$MATCHING_REVIEWERS" | awk 'NF { count++ } END { print count + 0 }')
    if [ "$MATCHING_REVIEWER_COUNT" -ne 1 ]; then
      die 3 "Authoring-Agent '$AUTHORING_AGENT' does not map to exactly one configured reviewer; refusing to evaluate gate (b)"
    fi
    SAME_AGENT_REVIEWER="$MATCHING_REVIEWERS"
  fi
fi
elif [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ]; then
  log "diagnostic-signal-only: skipping Authoring-Agent validation; gate (b) is outside this probe"
else
  log "non-shared-author PR: skipping Authoring-Agent validation (PR author $PR_AUTHOR; configured author $AUTHOR_IDENTITY)"
fi

# The trusted completed-workflow continuation needs the shared answers to
# gates (a) and (b) without imposing Phase 4 on an under-threshold PR. In this
# mode, a registered reviewer approval is the durable readiness signal, so the
# authoring agent's own reviewer identity is allowed exactly as it is on the
# normal under-threshold path. No Codex reaction/verdict may substitute for
# that APPROVED review. The continuation separately invokes the threshold-aware
# merge-clearance gate immediately after this check; this mode alone is not an
# external-review clearance decision.
GATE_B_SAME_AGENT_REVIEWER="$SAME_AGENT_REVIEWER"
if [ "$APPROVAL_READINESS_ONLY" = "1" ]; then
  GATE_B_SAME_AGENT_REVIEWER=""
fi

REACTION_THRESHOLD=""
if [ "$APPROVAL_READINESS_ONLY" != "1" ]; then
HEAD_COMMITTER_DATE=$(gh api "repos/$REPO/commits/$HEAD_SHA" --jq '.commit.committer.date' 2>&1) \
  || die 3 "failed to fetch commit date for $HEAD_SHA: $HEAD_COMMITTER_DATE"

# Preserve the shared timestamp anchor for request/provider diagnostics and
# carry-forward ordering. Force-push events can advance the committer date.
# These timestamps never make an unanchored PR reaction authoritative:
# clearance requires a review commit_id or an explicit reviewed-commit anchor.
HEAD_PUSHED_AT="$HEAD_COMMITTER_DATE"

TIMELINE_JSON=$(fetch_api_array "repos/$REPO/issues/$PR_NUMBER/timeline" "PR timeline")

LATEST_FORCE_PUSH_TIME=$(echo "$TIMELINE_JSON" | jq -r '
  [ .[] | select(.event == "head_ref_force_pushed") | .created_at ]
  | max // ""
')

if [ -n "$LATEST_FORCE_PUSH_TIME" ] && [[ "$LATEST_FORCE_PUSH_TIME" > "$HEAD_PUSHED_AT" ]]; then
  HEAD_PUSHED_AT="$LATEST_FORCE_PUSH_TIME"
  ANCHOR_SOURCE="head_ref_force_pushed @ $LATEST_FORCE_PUSH_TIME"
else
  ANCHOR_SOURCE="HEAD committer date"
fi

# Compute freshness floor = NOW - reaction_freshness_window_seconds.
# ISO 8601 UTC so it sorts lexicographically against reaction
# created_at values. Cross-platform epoch→ISO conversion: try BSD
# `date -r` first (macOS), fall back to GNU `date -d @...` (Linux).
EPOCH_NOW=$(date +%s)
EPOCH_FLOOR=$((EPOCH_NOW - REACTION_FRESHNESS_SECONDS))
if REACTION_FLOOR_ISO=$(date -u -r "$EPOCH_FLOOR" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null); then
  :
else
  REACTION_FLOOR_ISO=$(date -u -d "@$EPOCH_FLOOR" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) \
    || die 3 "could not compute reaction freshness floor from epoch $EPOCH_FLOOR"
fi

# Effective threshold a 👍 reaction must satisfy = max(HEAD_PUSHED_AT,
# REACTION_FLOOR_ISO). Both are ISO 8601 UTC; lexicographic comparison
# is chronological.
if [[ "$REACTION_FLOOR_ISO" > "$HEAD_PUSHED_AT" ]]; then
  REACTION_THRESHOLD="$REACTION_FLOOR_ISO"
  REACTION_THRESHOLD_SOURCE="freshness floor (NOW - ${REACTION_FRESHNESS_SECONDS}s = $REACTION_FLOOR_ISO)"
else
  REACTION_THRESHOLD="$HEAD_PUSHED_AT"
  REACTION_THRESHOLD_SOURCE="HEAD pushed-at anchor ($HEAD_PUSHED_AT, source: $ANCHOR_SOURCE)"
fi

log "HEAD = $HEAD_SHA    author = $PR_AUTHOR"
log "committer_date = $HEAD_COMMITTER_DATE"
log "anchor = $HEAD_PUSHED_AT (source: $ANCHOR_SOURCE)"
log "reaction_threshold = $REACTION_THRESHOLD (source: $REACTION_THRESHOLD_SOURCE)"

fi

# --- preflight: blocking labels --------------------------------------------
#
# `needs-human-review` is applied by the detect-disagreement job in
# agent-review.yml when two reviewers have opposing opinionated states —
# a human must resolve it. `policy-violation` is applied by
# block-self-approval when a reviewer bot tries to approve its own PR.
# `human-hold` is a manual hard freeze. All three block merge
# categorically and are not resolvable by Phase 4a flow.
#
# Note: `needs-external-review` is NOT a blocking label from this script's
# perspective — it's the signal that this script should run, not a block.
# Gate (c) resolves whether the external review is actually complete.
pr_has_label() {
  local label="$1"
  echo "$PR_JSON" | jq -e --arg label "$label" 'any(.labels[].name; . == $label)' >/dev/null
}

if pr_has_label "needs-human-review"; then
  fail_gate "blocking label 'needs-human-review' present — human disagreement resolution required"
fi
if pr_has_label "policy-violation"; then
  fail_gate "blocking label 'policy-violation' present — policy violation must be resolved"
fi
if pr_has_label "human-hold"; then
  fail_gate "blocking label 'human-hold' present — human hard hold must be released"
fi

# --- gate (a): CI checks green ---------------------------------------------

if [ "$REQUIRE_CI_GREEN" != "true" ]; then
  log "gate (a): SKIPPED (codex.require_ci_green=$REQUIRE_CI_GREEN)"
else

log "gate (a): checking CI state"

# Use the structured statusCheckRollup instead of `gh pr checks` so we can
# filter out checks that are EXPECTED to be failing during Phase 4a flow:
#
#   - "Label Gate" (from the "PR Review Policy" workflow) fails by design
#     whenever `needs-external-review`, `needs-human-review`,
#     `policy-violation`, or `human-hold` is present on the PR. During Phase 4a, the first
#     of those labels is always set by pr-review-policy.yml, so Label Gate
#     will fail. It's the enforcement mechanism for "don't merge until
#     external review clears" — NOT a code-quality signal. We verify
#     external review clearance separately in gate (b) below.
#
# All OTHER checks must be in a successful or explicitly skipped terminal
# state. A check still running (no conclusion yet) is treated as not-green
# — the caller should wait or retry. SKIPPED is treated as success because
# many Agent Review Pipeline jobs skip by design when the label is set.
# Drop `2>&1`: with_gh_retry emits per-attempt diagnostics to stderr on
# transient failures, and merging those lines into ROLLUP_JSON would
# corrupt the jq parse below — a transient 5xx + successful retry would
# look like an infra error (gate (a) fail) when the retry actually
# recovered. Caught by codex P1 on PR #328 round 1. The retry diagnostics
# still surface in the workflow log via stderr, so the visibility cost
# is zero.
#
# #655 Codex P1 round 13 ("page the rollup before scanning annex
# checks"): `gh pr view --json statusCheckRollup` only requests the first
# 100 contexts with no pagination, exactly the bug already found and
# fixed in agent-review.yml's wait loop (#655 round 12, verified live
# against this PR's own 160+ contexts) -- this script has the identical
# gap and was missed when that fix landed. Switched to the same
# Relay-cursor-paginated graphql query, each page wrapped in
# with_gh_retry individually so a transient failure on page 2 does not
# discard page 1's already-fetched data. Also adds workflowPath (#655
# round 13, "disambiguate annex workflows beyond display name" -- see
# below) alongside the existing workflowName, since the annex contract
# does not guarantee a unique display name across a consumer's workflows.
REPO_OWNER="${REPO%%/*}"
REPO_NAME="${REPO#*/}"
ROLLUP_CONTEXTS="[]"
ROLLUP_CURSOR=""
while :; do
  ROLLUP_CURSOR_ARGS=(-F cursor=null)
  if [ -n "$ROLLUP_CURSOR" ]; then
    ROLLUP_CURSOR_ARGS=(-f cursor="$ROLLUP_CURSOR")
  fi
  ROLLUP_PAGE=$(with_gh_retry gh api graphql -f query='
    query($owner: String!, $name: String!, $number: Int!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          commits(last: 1) {
            nodes {
              commit {
                statusCheckRollup {
                  contexts(first: 100, after: $cursor) {
                    pageInfo { hasNextPage endCursor }
                    nodes {
                      __typename
                      ... on CheckRun {
                        databaseId
                        name
                        status
                        conclusion
                        startedAt
                        completedAt
                        externalId
                        isRequired(pullRequestNumber: $number)
                        checkSuite {
                          app { databaseId }
                          workflowRun {
                            databaseId
                            workflow { name resourcePath }
                          }
                        }
                      }
                      ... on StatusContext {
                        context
                        state
                        createdAt
                        isRequired(pullRequestNumber: $number)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }' -f owner="$REPO_OWNER" -f name="$REPO_NAME" -F number="$PR_NUMBER" "${ROLLUP_CURSOR_ARGS[@]}") \
    || die 3 "failed to fetch statusCheckRollup page (see stderr above for retry diagnostics)"
  ROLLUP_PAGE_NODES=$(echo "$ROLLUP_PAGE" | jq -c '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.nodes // [])')
  # #497: concatenate via stdin, not argv. ROLLUP_CONTEXTS accumulates
  # every check-run across all pages, and a Phase 4 PR's check-run set
  # (many workflow jobs / matrix runs) is large enough that the running
  # total, passed as a --argjson VALUE, exceeds the ubuntu-runner
  # single-argument length ceiling (MAX_ARG_STRLEN, ~128KB) on a later
  # page — jq then dies rc=126 "Argument list too long" (observed
  # deterministically on PR #495; macOS's much larger ARG_MAX masked it
  # locally). `jq -s` slurps both JSON arrays from stdin instead, which
  # has no such ceiling.
  ROLLUP_CONTEXTS=$(printf '%s\n%s\n' "$ROLLUP_CONTEXTS" "$ROLLUP_PAGE_NODES" | jq -c -s 'add')
  ROLLUP_HAS_NEXT=$(echo "$ROLLUP_PAGE" | jq -r '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.hasNextPage // false)')
  ROLLUP_CURSOR=$(echo "$ROLLUP_PAGE" | jq -r '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.endCursor // "")')
  [ "$ROLLUP_HAS_NEXT" = "true" ] || break
done
ROLLUP_JSON=$(echo "$ROLLUP_CONTEXTS" | jq '{
  statusCheckRollup: (map({
      name: .name,
      context: .context,
      workflowName: (.checkSuite.workflowRun.workflow.name // null),
      workflowPath: (((.checkSuite.workflowRun.workflow.resourcePath // "") | split("/") | last) // ""),
      runId: ((.checkSuite.workflowRun.databaseId // "") | tostring),
      status: .status,
      conclusion: .conclusion,
      state: .state,
      # The GitHub-side answer to whether this run counts toward the required
      # checks for THIS pull request (#1064). A required context is a bare
      # name, so a same-named run from a different producer cannot be told
      # apart by name alone — and branch protection pins each context to a
      # producing app, so that foreign run does NOT satisfy the requirement.
      # Carried here so the per-name collapse below can drop entries GitHub
      # says do not count, instead of letting a foreign SUCCESS mask the
      # required producer FAILURE. Null on any entry GitHub does not answer
      # for, which the filter treats as no-opinion and falls back to name
      # matching.
      isRequired: .isRequired,
      # Which GraphQL union member this entry came from (#1193). A required
      # context is satisfiable by a CheckRun and by a legacy StatusContext,
      # and GitHub evaluates each surface as its own row rather than as two
      # reports of one thing. Carried so winner-selection below can keep the
      # two timelines apart instead of letting whichever reported LAST speak
      # for both surfaces — which is how a passing commit status masked a
      # failing check run under the same required name. This separates the
      # SURFACES only; ranking WITHIN a surface is still by recency, which is
      # what #655 round 13 settled and what #1064 left unresolved for an
      # any-producer rule.
      kind: (.__typename // ""),
      # Which PRODUCER LINEAGE this check run came from (#1215). A required
      # context is published twice under one app: the job-native check run
      # Actions materialises, and a Checks-API run POSTed by a gate workflow.
      # GitHub resolves the two independently and requires the newest of each
      # to be green -- measured on nathanjohnpayne/mergepath#828 (auto-merge
      # withheld 35 minutes with every native run green, released 2 seconds
      # after the API entry turned green) and #835 (withheld 13 minutes,
      # released 1 second after), with #1119 as the control proving the
      # partition is NOT the check suite.
      #
      # `externalId` is the discriminator: Actions stamps a UUID on every job
      # run, and an API POST leaves it empty. Measured on this repo own heads,
      # where one required context appears under both lineages within app
      # 15368. Deliberately NOT workflowName: API POSTs coalesce into whichever
      # suite was created first on the head, so that field reports a workflow
      # that published nothing -- which is how the #1064 comment came to
      # describe these two lineages as "two workflows". Deliberately NOT the
      # check suite id either: that is finer than the rule and reintroduces the
      # #1076 permanent deadlock, refuted by #1119.
      #
      # ASSUMPTION, and it is enforced by a test rather than left implicit
      # (#1215 review round 1, Codex P1): `external_id` is an OPTIONAL field on
      # the Checks API, so a synthetic producer that set it would be classified
      # native and the two timelines would silently re-merge. The gate
      # workflows that publish the affected contexts do not set it, and
      # tests/test_codex_review_check_required_checks.sh asserts that none
      # starts. GitHub exposes no field that names the lineage directly, so a
      # discriminator plus a guarded assumption is the honest shape here — and
      # the assumption is only ever relied on for the Actions app, which is the
      # only producer this repository controls. See the app scoping below.
      #
      # An entry with no externalId at all collapses to one lineage, which is
      # exactly the pre-#1215 single winner rather than an empty partition.
      lineage: (if .__typename == "CheckRun"
                then (if ((.externalId // "") == "") then "api" else "native" end)
                else "" end),
      # The PRODUCING app (#1064). Branch protection requires a context from a
      # specific app — `required_status_checks.checks[] = {context, app_id}` —
      # so (context, app) is the right key for SELECTING which runs a
      # requirement applies to. It is NOT the right key for collapsing them to
      # one verdict: within a single app the same context is published by two
      # independent lineages, and GitHub requires the newest of each to be
      # green. That is what `lineage` above partitions on.
      #
      # CORRECTED (#1215). This comment used to justify the collapse with
      # nathanpaynedotcom#908, "three required contexts each emitted by TWO
      # different workflows under the SAME app 15368 (agent-review.yml
      # republishes what the dedicated gate workflows publish)". Both halves
      # are wrong. agent-review.yml publishes no check runs at all; the entries
      # attributed to it are Checks-API POSTs, which coalesce into whichever
      # suite was created first on the head and inherit its workflow name. And
      # that pull request merged with the context red on BOTH lineages, so it
      # is a merge over a red required check rather than evidence about what
      # GitHub permits. Keying on workflow is still wrong, but for the reason
      # above rather than the one recorded here.
      #
      # Deliberately NOT the workflow, and deliberately NOT the check suite:
      # the suite is finer than the rule and reintroduces the #1076 permanent
      # deadlock, refuted by #1119.
      appId: ((.checkSuite.app.databaseId // "") | tostring),
      databaseId: .databaseId,
      startedAt: .startedAt,
      completedAt: .completedAt,
      # A StatusContext (legacy commit status) has NO startedAt/completedAt —
      # only createdAt, which the query already selects. Carried so the
      # per-name winner selection has a real ordering key for those entries
      # instead of comparing empty strings and taking whichever node happened
      # to sort last (#1064).
      createdAt: .createdAt
    }))
}')
# #655 Codex P1 round 7 ("keep rollup when annex only has matrix jobs"): a
# frozen copy taken BEFORE any branch-protection-driven scoping/wiping below
# can touch $ROLLUP_JSON. The annex workflow-wide scan intentionally bypasses
# the required-name filter entirely (see its own comment further down), so it
# must never be starved by logic that clears $ROLLUP_JSON for OTHER reasons --
# e.g. the empty-required-checks branch below always wipes it (branch
# protection configured nothing, so the required-name filter has nothing to
# enforce), which would otherwise silently hide the annex from that filter
# too; ANNEX_SCAN_ROLLUP_JSON keeps the workflow-wide scan working regardless.
ANNEX_SCAN_ROLLUP_JSON="$ROLLUP_JSON"

# #655 (Codex P2 round 2): a consumer's repo_lint_local.yml annex's check
# name may not be "repo-lint-local" (check_ci_scripts_wired's annex contract
# does not require that literal), and if the annex workflow has not yet
# started for this PR (a job/path conditional the PR happens to skip, or
# simply not run yet), it never appears in ROLLUP_JSON at all -- a
# rollup-presence-only check can neither find a custom-named check nor
# notice a required annex check that is silently missing. Proactively probe
# the annex file at the PR HEAD (mirrors agent-review.yml's #655 probe) and
# derive its job name(s) for logging/observability, so a human reading gate
# (a)'s log can see what was derived from the annex.
#
# ANNEX_CHECKS_JSON carries { name, workflow } pairs, not bare names (#655
# round 3 P2): the annex contract does not require unique job names, so a
# consumer whose local job happens to share a name with an unrelated check
# (e.g. "lint") would otherwise let that unrelated check's success silently
# satisfy the annex requirement, or (round 10) let an unrelated check's
# FAILURE wrongly block gate (a). workflow is the annex's own top-level
# `name:` (statusCheckRollup's .workflowName for CheckRun entries).
# ANNEX_CHECKS_JSON is NOT merged into the required-name filter below (#655
# round 10, "preserve workflow identity for annex checks") -- that merge
# used to be how the annex got force-checked, but it is name-only (like
# every other required-check match in this script), so a same-named
# unrelated check could wrongly become "required" too. The workflow-wide
# scan (ANNEX_WORKFLOW_BAD, further down) now independently and safely
# enforces the annex by workflow identity instead, so no merge is needed.
#
# Matrix-strategy jobs are skipped during NAME derivation (#655 round 3 P2):
# GitHub expands a matrix job into one check run per combination with a name
# this static YAML read cannot reproduce, so treating the unexpanded job
# id/name as "the" check would force-require a name that will never exist.
# ANNEX_WORKFLOW_NAME is still captured separately (#655 round 5) so the
# workflow-wide scan below can catch a REPORTED matrix-leg failure by
# workflow identity, without needing to know its expanded name in advance.
# ruby's own stderr (not redirected here, unlike the base64 decode)
# surfaces the matrix-skip notice in the workflow log.
HEAD_SHA_FOR_ANNEX=$(echo "$PR_JSON" | jq -r '.head.sha')
# #655 Codex P2 round 9 ("wait for valid push-only annex workflows"): a
# push-only annex trigger (no pull_request key at all) is a VALID wiring
# per check_ci_scripts_wired's contract (push OR pull_request suffices),
# but only fires "push" events IN THIS REPO for a same-repo PR -- a
# fork-based PR's pushes land in the fork, never registering a push event
# here. Compare head/base repo full_name (REST PR object fields) rather
# than adding another API call.
ANNEX_SAME_REPO_PR=$(echo "$PR_JSON" | jq -r '(.head.repo.full_name // "head-unknown") == (.base.repo.full_name // "base-unknown")')
# #655 Codex P2 round 11 ("evaluate base-branch filters before passing"): a
# pull_request branches/branches-ignore filter is matched against the PRs
# BASE ref (the target branch, e.g. "main"); a push branches/branches-ignore
# filter is matched against the ref actually being pushed, which for a
# same-repo PRs synchronize event is the PRs own HEAD ref (the feature
# branch), not the base. Both are already on PR_JSON with no extra API call.
ANNEX_BASE_BRANCH=$(echo "$PR_JSON" | jq -r '.base.ref // ""')
ANNEX_HEAD_BRANCH=$(echo "$PR_JSON" | jq -r '.head.ref // ""')
# #655 Codex P2 round 16 ("wait for path-matched annex workflows",
# narrowed in round 17 -- "use the event diff when emulating path
# filters"): a pull_request trigger scoped by paths/paths-ignore was
# previously treated as unconditionally filtered on mere key presence,
# even when the PR's actual changed files match the filter (GitHub
# schedules the workflow in that case). Fetching the real changed-file
# list lets the ruby probe evaluate the filter for real instead of
# guessing (scoped to pull_request only -- see the ruby-side comment for
# why push does not get the same treatment). Paginated like TIMELINE_JSON
# above, since a large PR can have more than one page of files;
# fetch_api_array dies on a genuine fetch failure (#655 Codex P2 round
# 17, "fail closed when the changed-file lookup fails" / CodeRabbit,
# "don't silently treat changed-files API failures as filtered out") so
# ANNEX_CHANGED_FILES_JSON is never silently wrong here -- either a valid
# array, or the whole script has already aborted.
ANNEX_CHANGED_FILES_JSON=$(fetch_api_array "repos/$REPO/pulls/$PR_NUMBER/files" "PR changed files" | jq -c '[.[].filename]')
ANNEX_CHECKS_JSON='[]'
ANNEX_WORKFLOW_NAME=""
ANNEX_UNFILTERED="false"
ANNEX_CONFIRMED_ABSENT=0
if [ -n "$HEAD_SHA_FOR_ANNEX" ] && [ "$HEAD_SHA_FOR_ANNEX" != "null" ]; then
  annex_probe_err=$(mktemp)
  if annex_content=$(gh api "repos/$REPO/contents/.github/workflows/repo_lint_local.yml?ref=$HEAD_SHA_FOR_ANNEX" --jq .content 2>"$annex_probe_err"); then
    annex_probe_raw=$(printf '%s' "$annex_content" | base64 -d 2>/dev/null | ANNEX_SAME_REPO_PR="$ANNEX_SAME_REPO_PR" ANNEX_BASE_BRANCH="$ANNEX_BASE_BRANCH" ANNEX_HEAD_BRANCH="$ANNEX_HEAD_BRANCH" ANNEX_CHANGED_FILES_JSON="$ANNEX_CHANGED_FILES_JSON" ruby -ryaml -rjson -e '
      raw = STDIN.read
      # #655 Codex P1 round 7 ("parse valid annex workflows that use YAML
      # aliases"): GitHub Actions supports anchors/aliases in workflow
      # files, but Psych safe_load defaults to aliases:false specifically
      # to block the "billion laughs" DoS (a small file whose nested
      # aliases expand exponentially at parse time). This parses a PRs
      # OWN branch content, so any repo accepting external contributions
      # is exposed to a crafted repo_lint_local.yml exhausting CI runner
      # memory/CPU. Allow aliases, but bound the attack surface first: a
      # byte-size cap (legitimate CI configs are a few KB) plus a raw
      # anchor/alias token count cap (the exploit needs many alias
      # references to achieve exponential blowup; a legitimate DRY job
      # template reuses one or two) -- counted on the RAW text before
      # parsing, since the danger is in the expansion itself, not the
      # input size.
      if raw.bytesize > 100_000
        STDERR.puts "repo_lint_local.yml exceeds 100000 bytes -- refusing to parse (defensive cap, not a realistic legitimate size, #655)"
        exit
      end
      # #655 Codex P2 round 8 ("avoid treating path globs as YAML aliases"):
      # a naive `[&*]word` scan over-counts, since an ordinary glob like
      # `**/*.ts` in a paths:/paths-ignore: list starts with `*` too --
      # inflating the count on a perfectly legitimate annex with a longer
      # filter list past the cap, disabling the workflow-wide scan for a
      # real, currently-failing local check. A real YAML anchor/alias can
      # ONLY appear immediately after a structural position: start of
      # text; a block-sequence dash (which requires being the first
      # non-whitespace character on its line, with a MANDATORY space
      # before the value -- narrowed in round 9, see below); or `:`, `,`,
      # `[`, `{` anywhere, optionally followed by whitespace. A glob
      # string value is never in that position unquoted (a bare scalar
      # starting with `*` is itself a YAML syntax error, confirmed
      # empirically: Psych raises "did not find expected alphabetic or
      # numeric character while scanning an alias"), and a QUOTED glob has
      # a leading quote character that breaks the match.
      #
      # #655 Codex P2 round 9 ("do not count glob hyphens as YAML
      # aliases"): the round 8 version accepted a bare `-` ANYWHERE in the
      # text (with optional trailing whitespace) as a structural position,
      # which also matched an internal hyphen inside a glob directly before a
      # `*` (e.g. "src/component-*.ts") with no space between them --
      # inflating the count on a filter list using hyphenated names, a
      # false positive round 8 did not catch. A real block-sequence dash
      # is anchored to the start of its line (`^[ \t]*-`, i.e. only
      # preceded by indentation) and REQUIRES at least one space before
      # its value, unlike a mid-string hyphen. Verified against the exact
      # round-9 false-positive case (0 matches now), a real block-sequence
      # alias and a mapping alias (both still counted), a 20-entry
      # hyphenated quoted glob list (0 matches), and the round-7 synthetic
      # billion-laughs payload (91 matches, still caught).
      if raw.scan(/(?:\A|^[ \t]*-\s+|[:,\[{]\s*)[&*][A-Za-z0-9_.-]+/).length > 40
        STDERR.puts "repo_lint_local.yml has an unusually high anchor/alias token count -- refusing to parse (defensive cap against a YAML alias-expansion DoS, #655)"
        exit
      end
      begin
        doc = YAML.safe_load(raw, aliases: true)
      rescue Psych::Exception
        exit
      end
      exit unless doc.is_a?(Hash) && doc["jobs"].is_a?(Hash)
      # #655 Codex P2 round 6: when the annex omits a top-level `name:`,
      # GitHub displays (and reports into statusCheckRollup .workflowName
      # as) the workflow FILE PATH, not an empty string -- an empty
      # workflow_name would disable the entire workflow-wide scan below,
      # even for a valid annex with reported job failures.
      workflow_name = doc["name"] ? doc["name"].to_s : ".github/workflows/repo_lint_local.yml"
      jobs = []
      doc["jobs"].each do |id, job|
        if job.is_a?(Hash) && job["strategy"].is_a?(Hash) && job["strategy"]["matrix"]
          STDERR.puts "skipping matrix-strategy job #{id} -- its expanded check-run name(s) cannot be derived from the static job definition (#655)"
          next
        end
        name = (job.is_a?(Hash) && job["name"]) ? job["name"] : id
        jobs << { "name" => name.to_s, "workflow" => workflow_name }
      end
      # #655 Codex P2 round 8 ("wait for unreported unfiltered annex
      # checks" on gate (a), mirroring agent-review.yml round 7/8): an
      # annex whose pull_request trigger has NO restricting filter is
      # GUARANTEED to eventually produce a check run for this PR, so zero
      # reported entries means "not scheduled yet", not "will never run"
      # -- unlike a genuinely filtered annex. YAML 1.1 coerces the
      # bareword `on:` key to the boolean true (the "Norway problem"), so
      # doc["on"] is nil for the overwhelmingly common unquoted `on:`.
      #
      # #655 Codex P2 round 9 ("honor non-path pull_request filters
      # before waiting"): round 8 checked only paths/paths-ignore on the
      # pull_request config. GitHub Actions pull_request triggers also
      # support branches, branches-ignore, and types -- a types list that
      # excludes synchronize (e.g. types: [opened] only) means this
      # workflow will NEVER run for a resynchronized PRs current HEAD, so
      # treating that as unfiltered would inject a synthetic PENDING entry
      # that can never clear: the exact permanent-deadlock class rounds
      # 2-5 already fought to eliminate for the paths case.
      #
      # #655 Codex P1 round 10 ("treat synchronize-enabled types as
      # runnable"): round 9 disqualified "unfiltered" on the MERE presence
      # of a types key, but types is not a narrowing filter the way
      # paths/branches are -- it selects WHICH pull_request activities
      # trigger this workflow at all, and the GitHub default (when types
      # is omitted) is [opened, synchronize, reopened]. An explicit types
      # list that STILL includes synchronize (the activity that fires for
      # a resynchronized PRs current HEAD) is therefore just as unfiltered
      # as omitting types entirely -- the common explicit form
      # `types: [opened, synchronize, reopened]` was being wrongly
      # disqualified. Only a types list that EXCLUDES synchronize actually
      # means this workflow never runs for that HEAD, so types gets its
      # own check below rather than joining the generic filter-key list.
      #
      # #655 Codex P2 round 9 ("wait for valid push-only annex
      # workflows"): check_ci_scripts_wired accepts push OR pull_request
      # as valid wiring, but a push-only annex was never classified as
      # unfiltered at all (no pull_request trigger present), so gate (a)
      # never waited for it. A push trigger only fires IN THIS REPO for a
      # same-repo PR (a fork PRs push lands in the fork, never here), so
      # ANNEX_SAME_REPO_PR (computed in bash from the PR REST objects
      # head/base repo full_name, passed in via env since this ruby
      # invocation only reads the YAML over stdin) gates whether an
      # unfiltered push trigger counts.
      #
      # #655 Codex P2 round 11 ("evaluate base-branch filters before
      # passing"): rounds 9-10 blanket-disqualified "unfiltered" on the
      # MERE PRESENCE of branches/branches-ignore, but GitHub schedules
      # the workflow whenever the actual ref matches -- e.g.
      # `pull_request: {branches: [main]}` still runs for every PR
      # targeting main, so blanket-disqualifying it for THIS PR (which
      # may well target main) wrongly treats a genuinely-unfiltered-for-
      # this-PR annex as filtered. Evaluated against the real ref instead:
      # pull_request compares the PRs BASE ref (ANNEX_BASE_BRANCH); push
      # compares the ref actually being pushed, which for a same-repo PRs
      # synchronize is the PRs own HEAD ref (ANNEX_HEAD_BRANCH), not base.
      # Matching translates each pattern into an equivalent Ruby Regexp
      # rather than using File.fnmatch, refined per #655 round 13 ("use
      # an Actions-compatible branch glob matcher") to correct a gap
      # found in the round-12 fnmatch version: GitHub documented branch
      # patterns support a `+` repetition quantifier on a preceding
      # character/class (e.g. `v[12].[0-9]+.[0-9]+`, matching semver
      # branches) -- a real regex feature fnmatch has no equivalent for
      # (it always treats `+` as a literal character and returns false).
      # Regexp natively supports quantifiers AND character classes, so
      # translating once and matching via Regexp#match? handles the full
      # documented syntax (*, **, ?, [...], +) with one mechanism instead
      # of patching fnmatch further. `**` crosses `/` (translated to
      # `.*`); a lone `*` does not (translated to `[^/]*`); `[...]` and a
      # following `+` are copied through verbatim, since Ruby regex
      # character-class and quantifier syntax already matches the GitHub
      # semantics. A backslash escapes the next special character into a
      # literal match, as GitHub documents for branch/tag names that contain
      # glob metacharacters. Everything else is regex-escaped. Verified
      # against the GitHub-documented single-star/double-star examples, the
      # semver example above, an escaped literal-* case, and (round 12) an
      # ordered `!`-negation case.
      #
      # #655 Codex P2 round 11 ("treat tag-only push annexes as
      # filtered", narrowed in round 13 -- "do not treat tag filters as
      # excluding branch pushes"): a push trigger scoped ONLY by tags/
      # tags-ignore (no branches/branches-ignore at all) only fires for
      # TAG ref pushes, never an ordinary branch push. But GitHub
      # documents branches and tags as combinable on the SAME push
      # trigger (runs for a matching branch push OR a matching tag
      # push), so a trigger with BOTH keys must still be evaluated by
      # its branches filter -- the round-11 version disqualified on tags
      # presence alone, before branches ever got a chance to match, which
      # wrongly filtered an annex GitHub would actually run for a
      # matching branch push. Tags now only disqualifies when there is
      # no branches/branches-ignore key at all to independently evaluate.
      on = doc.key?("on") ? doc["on"] : doc[true]
      def branch_pattern_to_regex(pattern)
        # #655 Codex P2 round 16 ("honor ? as an optional-character
        # filter"): GitHub documents `?` as matching zero or one of the
        # PRECEDING character (e.g. `release?` matches base branch
        # `release` itself), not "exactly one arbitrary character" the way
        # POSIX glob/fnmatch define it. Building a TOKEN LIST (one entry
        # per translated glob unit) instead of one flat string lets `?`
        # wrap the LAST token in `(?:...)?` -- correctly quantifying
        # whatever unit came before it (a literal char, an escaped char, or
        # a whole `[...]` class), not just a single output character. A
        # leading `?` (no preceding token) is a no-op: "zero or one of
        # nothing" contributes nothing to the match either way. `tokens.
        # join` reconstructs the exact same concatenation the old flat-
        # string version produced for every other case, including `+`
        # (still a bare postfix quantifier on whatever token precedes it).
        tokens = []
        chars = pattern.chars
        i = 0
        while i < chars.length
          c = chars[i]
          if c == "\\" && chars[i + 1]
            tokens << Regexp.escape(chars[i + 1])
            i += 2
          elsif c == "*" && chars[i + 1] == "*"
            tokens << ".*"
            i += 2
          elsif c == "*"
            tokens << "[^/]*"
            i += 1
          elsif c == "?"
            tokens[-1] = "(?:#{tokens[-1]})?" if tokens.any?
            i += 1
          elsif c == "["
            j = i + 1
            j += 1 while j < chars.length && chars[j] != "]"
            tokens << chars[i..j].join
            i = j + 1
          elsif c == "+"
            tokens << "+"
            i += 1
          else
            tokens << Regexp.escape(c)
            i += 1
          end
        end
        Regexp.new("\\A#{tokens.join}\\z")
      end
      def branch_matches?(pattern, branch)
        return false unless pattern.is_a?(String) && branch.is_a?(String)
        branch_pattern_to_regex(pattern).match?(branch)
      rescue RegexpError, ArgumentError
        false
      end
      def push_tag_only_excludes?(cfg)
        (cfg.key?("tags") || cfg.key?("tags-ignore")) && !(cfg.key?("branches") || cfg.key?("branches-ignore"))
      end
      def branch_matches_list?(patterns, branch)
        return false unless patterns.is_a?(Array)
        included = false
        patterns.each do |raw|
          next unless raw.is_a?(String)
          if raw.start_with?("!")
            included = false if branch_matches?(raw[1..], branch)
          else
            included = true if branch_matches?(raw, branch)
          end
        end
        included
      end
      def branch_filter_excludes?(cfg, branch)
        return true if (cfg.key?("branches") || cfg.key?("branches-ignore")) && !(branch.is_a?(String) && !branch.empty?)
        if cfg.key?("branches")
          return true unless branch_matches_list?(cfg["branches"], branch)
        end
        if cfg.key?("branches-ignore")
          return true if branch_matches_list?(cfg["branches-ignore"], branch)
        end
        false
      end
      # #655 Codex P2 round 16 ("wait for path-matched annex workflows",
      # narrowed in round 17 -- "use the event diff when emulating path
      # filters"): a paths/paths-ignore key was previously treated as
      # unconditionally filtered on mere presence, even when the PRs
      # actual changed files match the filter. Path glob syntax documents
      # the SAME tokens (*, **, ?, [...], +, \) as branch/tag patterns, so
      # branch_matches_list? is reused rather than reimplementing path
      # matching. `paths` requires at least one changed file to match (in
      # order, with `!` negation); `paths-ignore` excludes only when EVERY
      # changed file matches the ignore patterns. GitHub evaluates a PUSH
      # triggers path filter against the two-dot diff of JUST that push,
      # not the whole-PR three-dot diff this fetch provides -- an earlier
      # commit already in the PR could have touched a matching path while
      # the CURRENT push does not, wrongly keeping this "unfiltered" and
      # injecting a PENDING entry that never resolves. The three-dot
      # PR-wide diff genuinely matches what GitHub documents for the
      # pull_request event, so only that event gets the real evaluation;
      # push keeps the round-16-era always-filtered default rather than
      # risk a diff-scope mismatch. GitHub also only considers the first
      # 300 changed files for path-filter evaluation, so the list is
      # capped the same way before matching.
      def paths_filter_excludes?(event, cfg, changed_files, changed_files_known)
        return false unless cfg.key?("paths") || cfg.key?("paths-ignore")
        return true if event == "push"
        return false unless changed_files_known
        capped_files = changed_files.first(300)
        if cfg.key?("paths")
          return true unless capped_files.any? { |f| branch_matches_list?(cfg["paths"], f) }
        end
        if cfg.key?("paths-ignore")
          return true if capped_files.all? { |f| branch_matches_list?(cfg["paths-ignore"], f) }
        end
        false
      end
      # #655 Codex P2 round 17 (do not silently treat changed-files API
      # failures as filtered out, CodeRabbit; "fail closed when the
      # changed-file lookup fails", Codex): ANNEX_CHANGED_FILES_JSON is
      # only ever empty here because fetch_api_array (bash layer above)
      # dies on a genuine fetch failure -- but the ENV var is unset (not
      # merely "[]") in that dead-script case, so an EXPLICITLY empty
      # string still distinguishes "never got this far" from "genuinely
      # parsed to []" for the (unlikely but not impossible) zero-file
      # case. changed_files_known gates the real evaluation above:
      # unknown data must not silently read as "paths definitely do not
      # match" (which would wrongly filter out an annex that could
      # actually run).
      changed_files_known = !(ENV["ANNEX_CHANGED_FILES_JSON"] || "").empty?
      changed_files = begin
        changed_files_known ? JSON.parse(ENV["ANNEX_CHANGED_FILES_JSON"]) : []
      rescue JSON::ParserError
        []
      end
      trigger_unfiltered = lambda do |event, relevant_branch|
        case on
        when String then on == event
        when Array then on.include?(event)
        when Hash
          next false unless on.key?(event)
          cfg = on[event]
          next true unless cfg.is_a?(Hash)
          next false if paths_filter_excludes?(event, cfg, changed_files, changed_files_known)
          next false if event == "push" && push_tag_only_excludes?(cfg)
          next false if branch_filter_excludes?(cfg, relevant_branch)
          # #655 Codex P2 round 16 (do not skip opened-only annex runs),
          # REVERTED in round 17 ("do not infer opened-only runs from
          # committer date"): round 16 tried to distinguish "still on the
          # PRs opening commit" (types: [opened] would still fire) from
          # "synchronized since" (opened will never fire again) by
          # comparing the HEAD committer date against the PRs created_at.
          # Confirmed live: a genuinely-new synchronize push whose commit
          # preserves an OLDER committer date (a rebase/cherry-pick of a
          # stale commit) still satisfies committer_date <= created_at,
          # so the heuristic can say "unfiltered" for a trigger that will
          # NEVER report again on this HEAD -- injecting a permanent
          # PENDING entry via the zero-match branch below, a real
          # deadlock. No reliable, non-spoofable signal for "has
          # synchronize happened since open" is available from the data
          # this script already has, and a permanent deadlock is strictly
          # worse than the narrower gap being reopened (a brand-new PRs
          # opened-only annex not being waited for before its first
          # report) -- reverted to the simple, safe round-10 rule: only a
          # types list that explicitly includes synchronize counts as
          # unfiltered.
          next (cfg["types"].is_a?(Array) && cfg["types"].include?("synchronize")) if cfg.key?("types")
          true
        else
          false
        end
      end
      pr_unfiltered = trigger_unfiltered.call("pull_request", ENV["ANNEX_BASE_BRANCH"])
      push_unfiltered = trigger_unfiltered.call("push", ENV["ANNEX_HEAD_BRANCH"])
      same_repo_pr = ENV["ANNEX_SAME_REPO_PR"] == "true"
      unfiltered = pr_unfiltered || (push_unfiltered && same_repo_pr)
      puts JSON.generate({ "workflow" => workflow_name, "jobs" => jobs, "unfiltered" => unfiltered })
    ' || true)
    if [ -z "$annex_probe_raw" ]; then
      # ruby never reached its `puts` line at all: the YAML itself did not
      # parse (Psych exception) or had no `jobs:` hash -- genuinely
      # unparseable, not just empty. The workflow name is unknown too
      # (parsing never got that far), so the workflow-wide scan below has
      # nothing to key on for this case; the conventional-name fallback
      # scan further down (#655 round 10) covers it instead, without
      # forcing a requirement that name ever exist.
      log "gate (a): repo_lint_local.yml annex present at $HEAD_SHA_FOR_ANNEX but could not be parsed as a workflow (invalid YAML or no jobs) — falling back to scanning for the conventional repo-lint-local check name (#655)."
    else
      ANNEX_WORKFLOW_NAME=$(echo "$annex_probe_raw" | jq -r '.workflow')
      ANNEX_UNFILTERED=$(echo "$annex_probe_raw" | jq -r '.unfiltered')
      annex_jobs=$(echo "$annex_probe_raw" | jq -c '.jobs')
      if [ "$(echo "$annex_jobs" | jq 'length')" -eq 0 ]; then
        # ruby parsed a valid jobs hash but every job was matrix-strategy and
        # skipped: the annex genuinely exists and has jobs, we simply cannot
        # derive any of their expanded check-run names. Do not force any
        # specific name-based requirement -- ANNEX_WORKFLOW_NAME (still
        # captured above) covers it via the workflow-wide scan below instead.
        log "gate (a): repo_lint_local.yml annex present at $HEAD_SHA_FOR_ANNEX but every job is matrix-strategy (skipped) — its expanded check-run name(s) cannot be derived, so no specific check is force-required for it; its workflow ($ANNEX_WORKFLOW_NAME) is still scanned for any reported failure (#655)."
      else
        ANNEX_CHECKS_JSON="$annex_jobs"
        log "gate (a): repo_lint_local.yml annex present at $HEAD_SHA_FOR_ANNEX (#655) — check run(s): $(echo "$ANNEX_CHECKS_JSON" | jq -r '[.[].name] | join(" ")')"
      fi
    fi
  elif grep -q 'HTTP 404' "$annex_probe_err"; then
    ANNEX_CONFIRMED_ABSENT=1 # genuinely absent (confirmed 404) — no annex, ANNEX_CHECKS_JSON stays [].
  elif grep -q 'HTTP 403' "$annex_probe_err"; then
    # #655 Codex P2 round 4: a 403 (token lacks Contents: read) is USUALLY a
    # persistent, systemic condition, not a transient blip -- unlike the
    # other-error branch below. Forcing a synthetic repo-lint-local
    # REQUIREMENT here would inject a check name that can NEVER exist on
    # THIS repo (the same 403 recurs on every future evaluation too),
    # permanently blocking Phase 4 label-clearing and merge-gate checks on
    # every PR, not just ones with an actual annex. Do not force a
    # requirement; warn loudly so the token's scope gets fixed instead of
    # masking the gap.
    #
    # #655 Codex P1 round 10 ("fail closed when the annex probe is
    # unauthorized"): a 403 previously left BOTH the required-name filter
    # and the workflow-wide scan blind to a red repo-lint-local outside
    # branch protection, silently passing gate (a) regardless of the
    # annex's real state. ANNEX_WORKFLOW_NAME stays empty here (we still
    # cannot know the real workflow identity without Contents: read), but
    # the conventional-name fallback scan further down now still catches a
    # REPORTED bad conclusion under the literal name "repo-lint-local" --
    # without requiring its presence, so a persistent 403 still cannot
    # deadlock the gate the way a forced requirement would.
    log "gate (a): WARNING — repo_lint_local.yml probe at $HEAD_SHA_FOR_ANNEX got HTTP 403 (token likely lacks Contents: read) — not forcing a requirement (a persistent 403 would make it unresolvable on every future PR too), but still scanning for a reported repo-lint-local failure by conventional name (#655). Grant the merge-gate token Contents: read to restore full annex enforcement."
  else
    # An indeterminate but plausibly-transient read failure (rate limit,
    # 5xx, network) must not be treated the same as a confirmed absence --
    # this is likely to resolve on the next gate evaluation (this script
    # runs on every relevant event plus a 5-minute sweep). The
    # conventional-name fallback scan further down covers this case too.
    log "gate (a): WARNING — could not determine whether repo_lint_local.yml exists at $HEAD_SHA_FOR_ANNEX (API error, not a confirmed 404) — scanning for a reported repo-lint-local failure by conventional name in the meantime (#655)."
  fi
  rm -f "$annex_probe_err"
fi

# statusCheckRollup mixes two entry types:
#   - CheckRun (GitHub Actions jobs): uses .name, .workflowName,
#     .status, .conclusion (SUCCESS/SKIPPED/FAILURE/NEUTRAL/CANCELLED/
#     TIMED_OUT/ACTION_REQUIRED).
#   - StatusContext (commit statuses, e.g. CodeRabbit): uses .context
#     (as the label) and .state (SUCCESS/FAILURE/PENDING/ERROR/EXPECTED).
#     No .workflowName, .name, .status, or .conclusion.
#
# Normalize both into {label, workflow, result}, then accept only
# SUCCESS / SKIPPED / NEUTRAL as non-blocking.
# Determine which checks are REQUIRED via branch protection. Without
# this filter, gate (a) blocks on any non-passing check in the
# rollup including optional / informational ones that branch
# protection wouldn't actually require for merge. nathanpayne-codex
# caught the over-strict behavior on swipewatch propagation PR #33
# round 4.
#
# The base branch is read from PR_JSON. When the branch requires no status
# checks, no required-name filter applies. When it requires some, only those
# names block the gate. When the requirement list cannot be resolved at all,
# gate (a) falls back to scrutinising the whole rollup (#465). Which of the
# three applies is decided by the resolver below, not inferred from an empty
# list — inferring it is what #1064 fixed.
BASE_BRANCH=$(echo "$PR_JSON" | jq -r '.base.ref')
# Resolve the required-check list through the shared tri-state resolver
# (#1064, subsuming #1063). The full rationale lives in
# scripts/lib/branch-requirements.sh; the short version:
#
# This used to read `branches/$BASE_BRANCH/protection/required_status_checks`.
# That endpoint needs `Administration:read`, and GitHub HIDES the resource
# rather than admitting a permission denial, so an unprivileged token gets
# **404, not 403** — and the 404 arm treated it as "no required checks are
# configured". Every path gate (a) actually runs on is unprivileged: agents
# invoke it under a reviewer PAT, and auto-clear-blocking-labels.yml runs it
# with `secrets.REVIEWER_ASSIGNMENT_TOKEN` while NOT skipping gate (a). So the
# gate evaluated an empty required set and passed without examining a single
# check run. The #465 fail-closed arm below never fired for the common cause,
# because the common cause is a 404 and that arm only sees 403/5xx.
#
# The fix is a different READ, not a different decision. Two other surfaces
# carry the same data and are readable by a plain WRITE-scoped token — the
# same pair scripts/merge-clearance-gate.sh already reads from CI — so the
# resolver returns the real list on exactly the tokens that used to see
# nothing. Measured live with a reviewer PAT that 404s on the REST endpoint:
# nathanpaynedotcom@main resolved all 7 contexts, mergepath@main all 6.
#
# `state` is what keeps the original conflation from returning, and the rule is
# BOTH surfaces, not either: `known` means both answered — its list may then
# legitimately be empty, because an approvals-only branch really does require
# no status checks — while `unknown` means at least one surface did not answer,
# so the union could not be established and nothing usable was learned. A
# one-surface read is `unknown` carrying `partial: true`, which is a diagnostic
# for the operator and never a list to act on: one surface answering `[]` says
# nothing about what the other would have said, and treating that as
# "nothing required" is the fail-open this change exists to remove.
BRANCH_REQUIREMENTS_JSON=$(br_required_checks "$REPO" "$BASE_BRANCH")
BRANCH_REQUIREMENTS_STATE=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -r '.state // "unknown"')
BRANCH_REQUIREMENTS_PARTIAL=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -r 'if .partial then "1" else "0" end')
BRANCH_REQUIREMENTS_SURFACES=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -r '(.surfaces // []) | join("+")')
BRANCH_REQUIREMENTS_ERRORS=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -r '(.errors // []) | join("; ")')
REQUIRED_CHECK_NAMES=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -r '(.contexts // []) | .[]')
# Requirements whose producing app is knowable (ruleset-sourced only — see the
# missing-check scan below for why classic cannot contribute here).
# The rules gate (a) will evaluate, one entry per rule rather than one per
# name. A context can carry several at once — pinned to an app by a ruleset and
# required from any producer by classic protection — and each is satisfied
# independently, so the uncollapsed list is what the filter iterates.
REQUIREMENTS_JSON=$(printf '%s' "$BRANCH_REQUIREMENTS_JSON" | jq -c '(.requirements // [])')

if [ "$BRANCH_REQUIREMENTS_STATE" = "known" ]; then
  protection_readable=1
else
  protection_readable=0
fi

if [ "$BRANCH_REQUIREMENTS_PARTIAL" = "1" ]; then
  # Diagnostic only — a half-read is `unknown`, not a usable list, because the
  # requirement is the UNION of the two surfaces and one of them answering
  # says nothing about the other. Distinguishing a half-outage from a total
  # one is what an operator needs to act, so it is logged separately from the
  # fail-closed warning below rather than folded into it.
  log "gate (a): only one of the two rule surfaces answered for $BASE_BRANCH ($BRANCH_REQUIREMENTS_SURFACES); the union could not be established, so the requirement list is UNKNOWN rather than partial. Details: $BRANCH_REQUIREMENTS_ERRORS"
fi

if [ "$protection_readable" -eq 0 ]; then
  # FAIL CLOSED (#465): the required-check list is UNKNOWN (token lacks
  # Administration:read, or the API errored). Do NOT optimistically treat
  # this as "no required checks = pass". Keep the FULL rollup and leave
  # REQUIRED_JSON empty — the BAD_CHECKS filter below treats an empty
  # required list as "all checks required", so every non-skipped check must
  # be green. SKIPPED/NEUTRAL still pass (optional jobs that skip by design
  # do not block), so this closes the fail-open hole while only blocking on
  # ACTUAL failures (a narrower reversal of the swipewatch #33 skip than a
  # blanket exit-3).
  #
  # #1064 made this arm both RARER and more meaningful. It used to be
  # unreachable for the overwhelmingly common cause — an unprivileged token —
  # because that presents as 404 and the 404 arm passed instead. Now `unknown`
  # means BOTH viewer-readable rule surfaces failed, which is a genuine API or
  # network fault rather than a permission shape. That class of fault would
  # normally have already exited 3 at the retry-wrapped statusCheckRollup read
  # above, so reaching here at all is a strong signal something is actually
  # wrong — and #465's fail-closed answer is the right one for it.
  # The warning must match which surfaces actually failed. A partial read
  # reaches this same arm — the union cannot be established from one surface —
  # so asserting that neither answered, and that the cause cannot be
  # permission-related, would contradict the partial diagnostic logged above
  # and point an operator at the wrong remediation. A single unreadable surface
  # CAN be an authorization failure (a rulesets read denied while the classic
  # read succeeds); only the both-failed case rules that out, because both
  # surfaces are readable by a plain write-scoped token.
  if [ "$BRANCH_REQUIREMENTS_PARTIAL" = "1" ]; then
    log "gate (a): WARNING — could not resolve the required-check list for $BASE_BRANCH: one rule surface answered ($BRANCH_REQUIREMENTS_SURFACES) and the other did not, so the union of classic protection and rulesets is unknown. A single unreadable surface can be an authorization failure as well as a transient one — check the detail below before assuming either. Failing closed: every non-skipped rollup check must be green (#465). Details: $BRANCH_REQUIREMENTS_ERRORS"
  else
    log "gate (a): WARNING — could not resolve the required-check list for $BASE_BRANCH from EITHER rule surface (classic protection via GraphQL, or rulesets via REST). Both are readable by a plain write-scoped token, so a total failure is not a permission shape — it is an API or network fault, usually transient and worth retrying before touching credentials. Failing closed: every non-skipped rollup check must be green (#465). Details: $BRANCH_REQUIREMENTS_ERRORS"
  fi
  REQUIRED_JSON='[]'
elif [ -z "$REQUIRED_CHECK_NAMES" ]; then
  # Read SUCCEEDED and the branch genuinely requires no status checks (an
  # approvals-only branch, or an unprotected one). Nothing to enforce for any
  # OTHER check — gate (a) imposes no required-check filter (the other gates
  # still run). The repo_lint_local.yml annex (#601), when present, is enforced
  # independently below via the workflow-wide ANNEX_WORKFLOW_BAD scan reading
  # ANNEX_SCAN_ROLLUP_JSON (a copy frozen BEFORE this branch's own wipe, #655
  # round 7) -- so wiping ROLLUP_JSON here unconditionally does NOT hide the
  # annex the way it used to before that scan existed (#655 round 1's original
  # problem).
  #
  # This branch is now only reached on POSITIVE evidence of an empty
  # requirement list. Before #1064 it also absorbed every unreadable config,
  # which is what let gate (a) pass without examining anything.
  log "gate (a): $BASE_BRANCH requires no status checks according to its rule surfaces ($BRANCH_REQUIREMENTS_SURFACES); gate (a) imposes no required-check filter beyond the independent annex workflow-wide scan."
  ROLLUP_JSON='{"statusCheckRollup":[]}'
  REQUIRED_JSON='[]'
else
  # #655 Codex P2 round 10 ("preserve workflow identity for annex
  # checks"): earlier rounds merged the annex's derived bare NAME(s) into
  # this required-name list so a red or missing annex check would not be
  # silently excluded from gate (a) when branch protection already
  # requires some other checks. That merge is name-only (no workflow
  # disambiguation), so a consumer whose annex job happens to share a bare
  # name with an unrelated, non-required check from a DIFFERENT workflow
  # (e.g. both are called "test") would make that unrelated check
  # mandatory too -- a failing unrelated "test" could block gate (a) even
  # with a fully green annex. The annex is independently and safely
  # enforced below via ANNEX_WORKFLOW_BAD, which matches by .workflowName
  # rather than by name, so it cannot be confused by a same-named
  # unrelated check. No annex-name merge is needed here any more; only
  # branch protection's own required names apply to this filter.
  REQUIRED_JSON=$(echo "$REQUIRED_CHECK_NAMES" | jq -R . | jq -s .)
  log "gate (a): $BASE_BRANCH requires $(printf '%s' "$REQUIRED_JSON" | jq -r 'length') status check(s) per its rule surfaces ($BRANCH_REQUIREMENTS_SURFACES): $(printf '%s' "$REQUIRED_JSON" | jq -r 'join(", ")')"
fi

# The required contexts this repository publishes through the Checks API as
# well as natively, and therefore the ONLY ones for which the two-lineage split
# below applies (#1215 review round 2/3). Derived by inspection of every
# workflow that POSTs a check run: merge-clearance-gate.yml, codex-p1-gate.yml,
# coderabbit-severity-gate.yml, codex-feedback-archive-relay.yml and
# required-check-publisher.yml, which between them publish exactly these three
# names. auto-clear-blocking-labels.yml also POSTs, under its own name, which
# is not a required context; dependabot-auto-merge.yml only reads.
#
# Naming them is the point rather than a shortcut. The split rests on a
# heuristic — `externalId` empty means Checks-API — that is only sound for
# publishers this repository controls and can hold to it. Restricting the split
# to those contexts means a context published by anyone else, including a
# consumer-owned workflow using the same Actions token, keeps the single
# recency winner it had before and cannot be split on a field its producer was
# never asked to leave empty.
#
# tests/test_codex_review_check_required_checks.sh holds this list to the
# workflows: it fails when a publisher starts emitting a name that is not here.
LINEAGE_SPLIT_CONTEXTS_JSON='["Merge clearance gate","Codex P1 unresolved threads","CodeRabbit unresolved blocking findings"]'

CURRENT_RUN_ID=""
if [ "$APPROVAL_READINESS_ONLY" = "1" ] && [[ "${GITHUB_RUN_ID:-}" =~ ^[0-9]+$ ]]; then
  CURRENT_RUN_ID="$GITHUB_RUN_ID"
  log "gate (a): approval readiness will ignore only non-completed checks from its own trusted workflow run $CURRENT_RUN_ID"
fi

BAD_CHECKS=$(echo "$ROLLUP_JSON" | jq \
  --argjson requirements "${REQUIREMENTS_JSON:-[]}" \
  --arg requirements_state "$BRANCH_REQUIREMENTS_STATE" \
  --arg approval_readiness_only "$APPROVAL_READINESS_ONLY" \
  --arg current_run_id "$CURRENT_RUN_ID" \
  --argjson lineage_contexts "$LINEAGE_SPLIT_CONTEXTS_JSON" '
  # Pick the entry that REPRESENTS a set of runs: a still-non-terminal entry
  # always wins over any completed sibling (a freshly-queued rerun has no
  # usable timestamp and must not be outranked by an older completed one), and
  # only when every entry is terminal does the latest-completed one win. This
  # is the rule #655 round 13 already blessed for the annex scan.
  #
  # `.result` is bound BEFORE the `["PENDING","EXPECTED"] | …` sub-pipeline,
  # because inside it `.` rebinds to the literal array and a bare `.result`
  # would index an array with a string and hard-error the whole filter.
  #
  # `//` is deliberately NOT used to fall back from completedAt to startedAt:
  # the projection emits "" rather than null for a missing timestamp, and "" is
  # truthy in jq, so `.completedAt // .startedAt` would keep the empty string
  # and sort every terminal entry as equal.
  def current_entry:
    (map(select(
        if .status != ""
        then .status != "COMPLETED"
        else ((.result) as $r | ["PENDING", "EXPECTED"] | index($r)) != null
        end
      ))) as $pending
    | if ($pending | length) > 0
      then
        # A non-terminal entry wins over any completed sibling. That
        # precedence is #655 round 6 deliberately: once a run for a required
        # context has appeared in the rollup, gate (a) must not report clean
        # until it finishes, so a fast sibling cannot clear the label while a
        # slower run of the same context is still in flight.
        #
        # Among SEVERAL pending entries, prefer one with no timestamp at all —
        # a freshly-queued rerun, which is by construction the newest and is
        # why the precedence above is unconditional — and otherwise take the
        # latest-started, so the choice is by recency rather than by whichever
        # node happened to sort first.
        (($pending | map(select(.startedAt == ""))) as $untimed
         | if ($untimed | length) > 0
           then $untimed[0]
           else ($pending | sort_by(.startedAt) | last)
           end)
      else (sort_by(if .completedAt != "" then .completedAt else .startedAt end) | last)
      end;

  # Controlled API generations are ordered by opening, never by completion.
  # databaseId is server-assigned, monotonic and breaks whole-second ties.
  # An incomplete older opening is retired by a newer generation; native
  # Actions and foreign-app/legacy status contracts remain unchanged.
  def current_api_entry:
    if all(.[]; (.databaseId | type == "number") and .databaseId > 0
        and .databaseId <= 9007199254740991 and (.databaseId | floor) == .databaseId)
    then sort_by(.databaseId) | last
    else {label:(.[0].label),result:"ERROR",status:"COMPLETED"}
    end;

  # One required context, TWO surfaces. GitHub satisfies a required context
  # from a check run OR a legacy commit status, and when a head carries both
  # under one name it evaluates each as its own row and holds the merge until
  # every row is green. `current_entry` above answers "which run represents
  # this set", which is the right question WITHIN a surface and the wrong one
  # across two: it ranks by recency, so the later-reporting surface decides for
  # both and a passing StatusContext masks a failing CheckRun (#1193). The
  # direction is what makes it urgent — the gate reports green, GitHub still
  # blocks, and the disagreement reads as an infrastructure flake.
  #
  # Partition by the union member and take the current entry of each surface, so
  # neither can speak for the other. Grouping on the OBSERVED `kind` values
  # rather than a hard-coded CheckRun/StatusContext pair keeps this total: an
  # entry carrying no type at all falls into a single "" partition and the
  # result is exactly the pre-#1193 single winner, rather than an empty set
  # that would drop the requirement out of scrutiny entirely — a fail-open
  # strictly worse than the one being fixed.
  # The lineage split is scoped to a SINGLE producing app, deliberately
  # (#1215 review round 1, Codex P1 "preserve any-producer semantics across
  # apps"). What was measured is two lineages under ONE app: the job-native
  # check run and the Checks-API run a gate workflow POSTs. Applying the same
  # split across apps would make a native run from one app and an API-style run
  # from another INDEPENDENTLY mandatory, so an unrelated same-named failure
  # could block a requirement its real producer satisfies — a false block, and
  # on exactly the cross-app question that is still unmeasured in #1213.
  #
  # So: when a surface partition draws on more than one app, fall back to the
  # single recency winner this filter used before. Cross-app selection is
  # unchanged by this commit; only the one-app case gains the lineage split.
  def current_entries:
    ([.[] | (.kind // "")] | unique) as $kinds
    | [ $kinds[] as $k
        | (map(select((.kind // "") == $k))) as $of_kind
        | ([$of_kind[] | (.appId // "")] | unique) as $apps
        | ([$of_kind[] | (.label // "")] | unique) as $labels
        # Split ONLY for the GitHub Actions app (#1215 review round 2, Codex
        # P2 "restrict lineage splitting to controlled check producers").
        # The two lineages exist because this repository gate workflows POST
        # check runs with the Actions GITHUB_TOKEN, so the synthetic runs carry
        # the SAME app as the job-native ones. No other app has that duality: a
        # third-party app publishes through the Checks API only.
        #
        # Applying the heuristic to a third-party app would be worse than the
        # bug. `external_id` is optional, so an app that sets it on one run and
        # omits it on the next would have a stale failure and its own recovery
        # land in different partitions, and the stale failure would block gate
        # (a) indefinitely. That is a PERMANENT block, the failure class the
        # #655 rounds and #1076 already produced once each, and it is strictly
        # worse than the fail-open being closed here.
        | (if ($apps | length) == 1 and ($apps[0] == "15368")
              and ($labels | length) == 1
              and (($labels[0]) as $ctx | ($lineage_contexts | index($ctx)) != null)
           then (([$of_kind[] | (.lineage // "")] | unique)) as $lineages
                | ($lineages[] as $l
                   | ($of_kind | map(select((.lineage // "") == $l))
                    | if $l == "api" then current_api_entry else current_entry end))
           else ($of_kind | current_entry)
           end) ];

  # A check passes iff SUCCESS, SKIPPED, or NEUTRAL. Everything else —
  # FAILURE, CANCELLED, TIMED_OUT, ACTION_REQUIRED, PENDING, EXPECTED, ERROR,
  # MISSING, or unknown — blocks.
  def blocks:
    (.result != "SUCCESS") and (.result != "SKIPPED") and (.result != "NEUTRAL");

  [.statusCheckRollup[]
    | {
        label: (.name // .context // "?"),
        workflow: (.workflowName // ""),
        workflowPath: (.workflowPath // ""),
        runId: (.runId // ""),
        status: (.status // ""),
        result: (.conclusion // .state // ""),
        # A CheckRun has startedAt/completedAt; a StatusContext has only
        # createdAt, so it falls back to that rather than to an empty string —
        # otherwise every legacy status compares equal and the winner is
        # whichever node sorted last, letting an older SUCCESS hide the current
        # FAILURE.
        databaseId: (.databaseId // null),
        startedAt: (.startedAt // .createdAt // ""),
        completedAt: (.completedAt // .createdAt // ""),
        isRequired: .isRequired,
        appId: (.appId // ""),
        # #1193 / #1215 — see the projection above and current_entries below.
        kind: (.kind // ""),
        lineage: (.lineage // "")
      }
    # Runs GitHub does not count toward THIS PR requirements are not evidence
    # about them. Only an explicit `false` drops one: a null means GitHub
    # returned no opinion, and treating that as not-required would silently
    # empty the gate.
    | select(.isRequired != false)
  ] as $counted_all
  # TWO exclusions, both applying to VERDICT SELECTION only. PRESENCE is judged
  # against $counted_all above, because an entry excluded here HAS reported —
  # calling its requirement MISSING would manufacture a blocking requirement
  # out of a check the exclusion exists to permit.
  #
  # 1. Label Gate lives in the "PR Review Policy" workflow and fails by design
  #    whenever needs-external-review / needs-human-review / policy-violation /
  #    human-hold is set. That enforcement is what Phase 4a is trying to
  #    unblock; clearance is verified separately in gate (c).
  #
  #    The workflow is matched by its file as well as its display name. GitHub
  #    reports the display name from its workflow registry, and a push of a
  #    branch carrying an unparseable copy of the file re-registers the name as
  #    the file path (".github/workflows/pr-review-policy.yml"). Matching the
  #    name alone then counted the by-design Label Gate failure as blocking, and
  #    every needs-external-review PR deadlocked: gate (a) waits on Label Gate,
  #    and Label Gate waits on the label gate (a) clears (#3045, #3047).
  #
  #    This exclusion used to drop the entry from the projection outright,
  #    which was correct while the filter judged rollup entries and became a
  #    hard deadlock the moment it started iterating requirements: Label Gate
  #    is one of the five canonical required contexts, so its requirement found
  #    no entry and was synthesized as MISSING on EVERY evaluation, and gate
  #    (a) could never clear on any consumer. Keeping the entry visible to the
  #    presence test and hiding it only from the verdict is what the original
  #    exclusion actually meant.
  #
  # 2. Approval readiness runs inside a check on the same HEAD, so the caller
  #    own in-flight run must not decide its own verdict. Exclude only
  #    non-completed checks from that exact trusted run; completed failures in
  #    this run and active checks in every other run remain blocking.
  | ($counted_all
     | map(select(
         ((.workflow != "PR Review Policy")
          and (.workflowPath != "pr-review-policy.yml")) or
         (.label != "Label Gate")
       ))
     | map(select(
         ($approval_readiness_only != "1")
         or ($current_run_id == "")
         or (.runId != $current_run_id)
         or (.status == "COMPLETED")
       ))) as $counted
  | if ($requirements | length) == 0
    then
      # No requirement list. Two very different reasons reach here, and they
      # are told apart by $requirements_state rather than by the empty list —
      # which is the whole point of the tri-state.
      #
      # `known`: the branch genuinely requires nothing. The rollup was already
      # emptied upstream, so this judges nothing and gate (a) imposes no filter.
      #
      # `unknown`: the list could not be RESOLVED. Judging the rollup alone is
      # not enough here, because it can only see checks that reported: a
      # required context whose workflow has not been scheduled produces no
      # entry, so an otherwise-green rollup would clear gate (a) while GitHub
      # is still waiting for that context. Scrutinising every counted check
      # (#465) catches a red one but cannot catch an absent one, and on this
      # path there is no list to notice the absence from. So an unresolved
      # requirement list is itself blocking: gate (a) reports that it could not
      # determine the requirements rather than reporting clean.
      #
      # Blocking via a synthetic entry rather than a hard exit is deliberate.
      # An infrastructure exit would take the whole script down fleet-wide on
      # any anomaly in one endpoint, which is the shape of the regression that
      # caused the #1061 revert; a blocking entry declines to clear, keeps the
      # genuinely-red checks visible alongside it, and resolves on its own when
      # the surfaces answer again.
      (([ ($counted | group_by(.label))[] | current_entries[] ] | map(select(blocks)))
       + (if $requirements_state == "known" then []
          else [ { label: "(requirement list unresolved)",
                   workflow: "(gate (a) could not read the branch rules)",
                   result: "UNKNOWN" } ]
          end))
    else
      # REQUIREMENT-DRIVEN. Iterate the rules GitHub will evaluate, not the
      # runs that happen to exist, and ask of each whether it is satisfied.
      #
      # This replaced a "collapse the rollup by some key, then judge" shape
      # that had to guess a grouping key, and guessing it produced a new
      # unmodelled configuration every review round: by name it hid a second
      # required app failure; by workflow it blocked PRs GitHub merges (three
      # contexts on nathanpaynedotcom#908 are published by two workflows under
      # one app); by app it made every producer of an any-producer context
      # separately mandatory; by app-when-any-rule-pins-the-name it did the
      # same wherever a pinned and an any-producer rule share a context.
      #
      # Iterating requirements has no such key. Each rule selects its own
      # candidate runs — every run of the context for an any-producer rule,
      # that app runs for a pinned one — and is satisfied by the current entry
      # among them. A context carrying several rules at once is simply several
      # requirements, each judged on its own terms, which is what GitHub does.
      #
      # A requirement with NO candidate run is MISSING and blocks: GitHub holds
      # the PR for an unreported required context, so gate (a) does too. This
      # is not the synthetic-MISSING approach #655 rounds 2-4 removed — those
      # names were DERIVED from a consumer annex and could legitimately never
      # report, while these come from the branch rules themselves.
      ([ $requirements[]
         | . as $req
         # PRESENCE from the pre-exclusion set, VERDICT from the post-exclusion
         # one. A requirement whose only run is the caller own in-flight check
         # has reported — it just has no entry eligible to decide the verdict —
         # so it is neither MISSING nor judged, and drops out via `empty`.
         | ($counted_all
            | map(select(
                (.label == $req.context)
                and (($req.app_id == null) or (.appId == $req.app_id))
              ))) as $reported
         | ($counted
            | map(select(
                (.label == $req.context)
                and (($req.app_id == null) or (.appId == $req.app_id))
              ))) as $candidates
         | if ($reported | length) == 0
           then { label: $req.context,
                  workflow: (if $req.app_id == null
                             then "(not reported)"
                             else "(not reported by app \($req.app_id))"
                             end),
                  result: "MISSING" }
           elif ($candidates | length) == 0
           then empty
           else ($candidates | current_entries[])
           end
       ]
       | map(select(blocks))
       | unique)
    end
')


# #655 (Codex P2 round 5): rather than inventing a synthetic MISSING
# requirement for a derived check name that has not reported (rounds 2-4's
# approach, removed above), which repeated review rounds found ways to turn
# into a permanent deadlock (a 403 that recurs on every future PR, an
# all-matrix annex whose unexpanded name will never exist, a path-filtered
# annex that legitimately never runs for a given PR's diff), scan the
# rollup for any REPORTED entry belonging to the annex's own workflow
# (matched by .workflowName, not by a specific check name) and union any
# non-green one into BAD_CHECKS directly, bypassing the required-name
# filter above entirely. This also catches a failing matrix-expanded leg
# (#655 round 5) without needing to reconstruct its expanded name: matrix
# jobs are excluded from the name-based requirement above, but their
# REPORTED check-runs still carry the annex's own workflow name. An annex
# that has not reported ANYTHING yet for this workflow is NOT treated as
# blocking -- narrower than the removed MISSING-injection, but this gate
# re-evaluates on every relevant event plus a 5-minute sweep, so a brief
# "hasn't started yet" window self-resolves on the next evaluation; unlike
# the failure modes above, it never turns into a permanent block.
#
# A still-IN_PROGRESS entry is deliberately INCLUDED, not filtered out: its
# .conclusion is empty (result=="" falls through to "not SUCCESS/SKIPPED/
# NEUTRAL"), so a running-but-unfinished annex job counts as not-yet-clear
# here, same as the canonical required-check filter above already treats an
# in-progress entry. This is intentional (#655 Codex P1 round 6, "wait for
# annex checks before clearing the label"): once the annex workflow has
# actually appeared in the rollup (queued or running), gate (a) must not
# report clean until it finishes, so a fast-completing sibling workflow
# (e.g. the canonical lint/review-policy checks) cannot let
# auto-clear-blocking-labels.yml clear needs-external-review while the
# slower local annex is still in flight and might yet fail.
#
# #655 Codex P2 round 8 ("wait for unreported unfiltered annex checks"):
# the gap the paragraph above does NOT close is zero rollup entries at
# all (the annex workflow has not been SCHEDULED yet) -- previously
# indistinguishable from a path-filtered annex that will never run for
# this diff. ANNEX_UNFILTERED (derived from the annex's pull_request
# trigger having no paths/paths-ignore filter) now resolves that
# ambiguity: when unfiltered, the annex is GUARANTEED to eventually
# report, so zero entries means "not yet", not "never" -- treated as not
# yet clean via a synthetic PENDING entry, exactly like an in-progress
# one above. A path-filtered (or classification-unknown) annex with zero
# entries is still non-blocking, preserving round 5/6's fix for that case.
if [ -n "$ANNEX_WORKFLOW_NAME" ]; then
  # #655 Codex P2 round 13 ("disambiguate annex workflows beyond display
  # name"): the annex contract lets a consumer set any top-level workflow
  # `name:`, so matching on .workflowName risks either masking the real
  # annex behind an unrelated same-named workflow (false clean) or blocking
  # on an unrelated same-named workflow's failure (false red). .workflowPath
  # (added to ROLLUP_JSON above, round 13) is derived from the
  # GraphQL-reported resourcePath of the workflow FILE itself, not its
  # freely-editable display name, so match on the known, fixed annex
  # filename instead. A StatusContext (no checkSuite at all) safely
  # resolves workflowPath to "" and can never collide with this literal.
  #
  # #2563: match the annex's JOBS, not everything GitHub filed under its suite.
  # A check run POSTed through the Checks API with the Actions token coalesces
  # into whichever Actions suite was created first on the head (the #1215
  # projection comment above), so the Codex P1 gate's lease runs ("Codex P1
  # unresolved threads", still in progress) can carry this workflowPath on a
  # head where the annex itself is green. Read as annex results, an in-flight
  # lease is a non-passing entry, and the FAIL line names the wrong workflow
  # (nathanjohnpayne/fiveacross#1953, head ab17bfa2). The annex's own jobs are
  # job-native runs, which Actions stamps with an externalId; the projection
  # already classifies the API-POSTed ones as lineage "api". Drop those here
  # and leave them to the required-check path, which judges them under their
  # own context. `!= "api"` rather than `== "native"` so an entry the
  # projection could not classify stays in the scan: the degraded shape is the
  # pre-#2563 false red, not a blind scan.
  ANNEX_WORKFLOW_SUITE_MATCHES=$(echo "$ANNEX_SCAN_ROLLUP_JSON" | jq --arg workflow_path "repo_lint_local.yml" '
    [.statusCheckRollup[] | select((.workflowPath // "") == $workflow_path)]
  ')
  ANNEX_WORKFLOW_MATCHES=$(echo "$ANNEX_WORKFLOW_SUITE_MATCHES" | jq '
    [.[] | select((.lineage // "") != "api")]
  ')
  ANNEX_WORKFLOW_MATCH_COUNT=$(echo "$ANNEX_WORKFLOW_MATCHES" | jq 'length')
  ANNEX_WORKFLOW_FOREIGN=$(echo "$ANNEX_WORKFLOW_SUITE_MATCHES" | jq -c '
    [.[] | select((.lineage // "") == "api") | "\(.name // .context // "?")=\(.conclusion // .state // "")"] | unique
  ')
  ANNEX_WORKFLOW_FOREIGN_COUNT=$(echo "$ANNEX_WORKFLOW_FOREIGN" | jq 'length')
  if [ "$ANNEX_WORKFLOW_FOREIGN_COUNT" -gt 0 ]; then
    log "gate (a): $ANNEX_WORKFLOW_FOREIGN_COUNT Checks-API check run(s) filed under the repo_lint_local.yml annex workflow's suite were not produced by an annex job (no externalId) and are left to the required-check path rather than read as annex results (#2563): $(echo "$ANNEX_WORKFLOW_FOREIGN" | jq -r 'join(", ")')"
  fi
  if [ "$ANNEX_WORKFLOW_MATCH_COUNT" -eq 0 ] && [ "$ANNEX_UNFILTERED" = "true" ]; then
    log "gate (a): repo_lint_local.yml annex workflow ($ANNEX_WORKFLOW_NAME) has an unfiltered pull_request trigger but has not reported anything yet for $HEAD_SHA_FOR_ANNEX (#655 round 8) — treating as not-yet-clean rather than silently passing, since it is guaranteed to eventually run."
    BAD_CHECKS=$(echo "$BAD_CHECKS" | jq --arg workflow "$ANNEX_WORKFLOW_NAME" '(. + [{label: "(not yet reported)", workflow: $workflow, result: "PENDING"}]) | unique')
  else
    # #655 Codex P2 round 13 ("ignore stale annex runs after a green
    # rerun"): the annex's own workflow can legitimately report more than
    # one entry per job name for the same head SHA -- a failed
    # push-triggered attempt followed by a successful pull_request
    # attempt, or a failed job manually rerun to a later success. Without
    # grouping, an old superseded FAILURE never leaves the rollup and
    # would block gate (a) forever even after the same-named job goes
    # green. Group matches by check name and pick one winner per name
    # before judging bad-ness, mirroring the exact pending-preferred /
    # else-latest-completed rule agent-review.yml's required-check wait
    # loop already uses (#655 round 5) -- a still-non-terminal entry in a
    # name's group always wins over any completed sibling regardless of
    # timestamps (an empty startedAt/completedAt on a freshly-queued rerun
    # must not be outranked by an older completed one), and only when
    # every entry in the group is terminal does the latest-completed one
    # (by completedAt, falling back to startedAt) win.
    ANNEX_WORKFLOW_BAD=$(echo "$ANNEX_WORKFLOW_MATCHES" | jq '
      group_by(.name // .context // "?")
      | [
          .[]
          | (map(select(if (.status != null) then (.status != "COMPLETED") else ((.state // "") as $ann_state | ["PENDING","EXPECTED"] | index($ann_state)) end))) as $pending
          | if ($pending | length) > 0
            then $pending[0]
            else (sort_by(.completedAt // .startedAt // "") | last)
            end
        ] as $winners
      | [$winners[]
          | {
              label: (.name // .context // "?"),
              workflow: (.workflowName // ""),
              result: (.conclusion // .state // "")
            }
          | select((.result != "SUCCESS") and (.result != "SKIPPED") and (.result != "NEUTRAL"))
        ]
    ')
    ANNEX_WORKFLOW_BAD_COUNT=$(echo "$ANNEX_WORKFLOW_BAD" | jq 'length')
    if [ "$ANNEX_WORKFLOW_BAD_COUNT" -gt 0 ]; then
      log "gate (a): repo_lint_local.yml annex workflow ($ANNEX_WORKFLOW_NAME) has $ANNEX_WORKFLOW_BAD_COUNT non-passing reported check-run(s) after winner-selection (#655) — included below regardless of required-name scoping."
      BAD_CHECKS=$(echo "$BAD_CHECKS" | jq --argjson extra "$ANNEX_WORKFLOW_BAD" '(. + $extra) | unique')
    fi
  fi
else
  if [ "$ANNEX_CONFIRMED_ABSENT" -eq 1 ]; then
    log "gate (a): repo_lint_local.yml annex is confirmed absent at $HEAD_SHA_FOR_ANNEX; skipping the conventional repo-lint-local fallback scan (#655)."
  else
    # #655 Codex P1 round 10 ("fail closed when the annex probe is
    # unauthorized"): ANNEX_WORKFLOW_NAME is empty here -- the probe
    # either got a 403 (no Contents: read), a genuinely-unparseable annex,
    # or an indeterminate error, so the REAL workflow identity is unknown
    # and the workflow-wide scan above cannot run. Fall back to scanning
    # for the conventional job/check name #601 documents by default
    # ("repo-lint-local") directly by NAME rather than by workflow, since
    # that is the only identity we can guess in these cases. Never blocks
    # on absence (only a REPORTED bad conclusion), so a persistent 403 or
    # a permanently-unparseable annex still cannot deadlock this gate the
    # way requiring its presence would -- this only closes the narrower
    # gap of an annex that already reports under the exact conventional
    # name while we cannot confirm anything more precise.
    #
    # #655 Codex P2 round 13: this fallback has the same stale-vs-fresh
    # rerun exposure the workflow-wide scan above just fixed (a name match
    # alone doesn't dedupe multiple reported attempts), so apply the same
    # group-by-name, pending-preferred-else-latest-completed winner
    # selection here too -- there is exactly one possible name group
    # ("repo-lint-local", enforced by the select() below) but group_by
    # still resolves the zero-matches case to an empty array with no extra
    # branching.
    #
    # #1214: group by (name, SURFACE), not by name alone. This arm is already
    # guessing by NAME -- it exists precisely because the annex real workflow
    # identity could not be determined -- so a legacy commit status reported
    # under that name is exactly as plausible an annex report as a check run,
    # and the fail-closed reading is the one consistent with that premise.
    # Collapsing them let a green check run drop a same-named red status: the
    # sort key here is completedAt/startedAt, which a StatusContext does not
    # carry at all in this projection, so it sorted first and lost every tie.
    # That asymmetry was an accident of the sort key rather than a decision,
    # and it is the same masking #1193 removed from the required-context path.
    ANNEX_NAME_FALLBACK_BAD=$(echo "$ANNEX_SCAN_ROLLUP_JSON" | jq '
      [.statusCheckRollup[] | select((.name // .context // "") == "repo-lint-local")]
      | group_by([(.name // .context // "?"), (.kind // "")])
      | [
          .[]
          | (map(select(if (.status != null) then (.status != "COMPLETED") else ((.state // "") as $ann_state | ["PENDING","EXPECTED"] | index($ann_state)) end))) as $pending
          | if ($pending | length) > 0
            then $pending[0]
            else (sort_by(.completedAt // .startedAt // .createdAt // "") | last)
            end
        ] as $winners
      | [$winners[]
          | {
              label: (.name // .context // "?"),
              workflow: (.workflowName // ""),
              result: (.conclusion // .state // "")
            }
          | select((.result != "SUCCESS") and (.result != "SKIPPED") and (.result != "NEUTRAL"))
        ]
    ')
    ANNEX_NAME_FALLBACK_BAD_COUNT=$(echo "$ANNEX_NAME_FALLBACK_BAD" | jq 'length')
    if [ "$ANNEX_NAME_FALLBACK_BAD_COUNT" -gt 0 ]; then
      log "gate (a): a check named repo-lint-local has $ANNEX_NAME_FALLBACK_BAD_COUNT non-passing reported result(s), and the annex probe could not confirm a workflow identity to scan more precisely (403/unparseable/error) — included below as a conventional-name fallback (#655 round 10)."
      BAD_CHECKS=$(echo "$BAD_CHECKS" | jq --argjson extra "$ANNEX_NAME_FALLBACK_BAD" '(. + $extra) | unique')
    fi
  fi
fi
# #2563: count the lines the FAIL message prints, not the entries behind them.
# BAD_CHECKS keeps one winner per surface and, for the guarded contexts, per
# lineage (#1193, #1215), so one red required context can stand there twice, a
# job-native FAILURE and a Checks-API FAILURE of the same name, and the two
# render as one identical line that `unique` below then collapses. Taking the
# count from BAD_CHECKS announced "3 non-passing check(s)" over a list of two.
BAD_SUMMARY_LINES=$(echo "$BAD_CHECKS" | jq -c '
  # Name the surface for a legacy commit status (#1193). Splitting the two
  # surfaces creates a blocking cause an operator has no other way to see: a
  # red commit status under a required name whose same-named check run is
  # green. Unannotated, that reads as the gate contradicting a check run
  # everyone can see is passing. CheckRun stays unannotated because it is
  # what every pre-existing entry in this summary already was.
  [.[] | (if .workflow == "" then .label else "\(.workflow)/\(.label)" end)
       + (if (.kind // "") == "StatusContext" then " (commit status)" else "" end)
       + "=" + .result]
  | unique
')
BAD_COUNT=$(echo "$BAD_SUMMARY_LINES" | jq 'length')

if [ "$BAD_COUNT" -gt 0 ]; then
  SUMMARY=$(echo "$BAD_SUMMARY_LINES" | jq -r 'join(", ")')
  fail_gate "CI not green: $BAD_COUNT non-passing check(s): $SUMMARY"
fi

log "gate (a): CI is green (Label Gate failure, if present, is expected during Phase 4a)"

fi  # end REQUIRE_CI_GREEN

# --- Codex issue-comment verdict signal (#600 / #567) ----------------------
#
# Codex can post its verdict as a PR issue comment rather than a review
# object. An affirmative Reviewed commit verdict supplies commit-anchored
# evidence for gate (b) branch 2 and gate (c). PR-level reactions have no
# reviewed commit and never supply clearance (#1751).
#
# Fail-closed matching — a comment qualifies as CODEX_HEAD_VERDICT_TIME
# ONLY when ALL hold:
#   1. author == BOT_LOGIN (the Codex connector bot);
#   2. body matches Codex's STABLE affirmative phrasing
#      ("Didn't find any major issues") — a structured shape, not
#      open-ended NLP;
#   3. body carries a `Reviewed commit: <sha>` line whose <sha> is a
#      complete 40-character SHA equal to HEAD_SHA (HEAD-anchored).
# A findings-bearing verdict, a changes-requested verdict, a stale-HEAD
# verdict (Reviewed commit != HEAD), or unrecognized text does NOT match —
# the signal stays empty and the gate falls through to its other
# (fail-closed) paths. Gate (c) additionally cross-checks that there are
# zero unaddressed P0/P1 inline findings on HEAD before honoring it, so a
# verdict comment can never override a live required-tier finding.
#
# Only a Codex-bot signal, so compute it only when codex.enabled=true;
# leaves disabled repos byte-identical in behavior.

# BEGIN codex_review_summary_selector
# Select the newest marker-tagged Codex Review Summary whose Code Review row
# names the current head, as `{status, commit, observed_at, trigger,
# comment_id}` or `null` (#1157). The selector itself lives in
# scripts/lib/codex-request-evidence.sh (crqe_select_codex_review_summary) so
# codex-review-request.sh's resume check (#1550) reads the same row grammar
# instead of a second copy of it. Without the lib this fails closed rather
# than reporting `null`: in diagnostic mode a newer Running summary is what
# keeps a stale same-head review from clearing (#1157), so "no summary" is
# not a safe default.
#
# crc_select_codex_review_summary <issue-comments-json> <bot-login> <head-sha>
crc_select_codex_review_summary() {
  if ! declare -F crqe_select_codex_review_summary >/dev/null 2>&1; then
    echo "ERROR: codex-request-evidence helper missing: $__CODEX_CHECK_DIR/lib/codex-request-evidence.sh (Codex Review Summary selector, #1550)" >&2
    exit 3
  fi
  crqe_select_codex_review_summary "$@"
}
# END codex_review_summary_selector

# BEGIN codex_block_marker_selector
# Select the newest account-/connection-level BLOCK marker on this head, as
# `{reason, created_at, comment_id}` or `null` (#722).
#
# Extracted verbatim from its single call site so the selection is assertable
# without driving the whole gate (#839): the barrier's escalate-instead-of-wait
# routing is only as good as this predicate, and until now nothing exercised it
# — the coverage was a structural grep for the `exit 2` guard, which cannot
# tell whether the marker that reaches it is ever found. Same
# extract-by-sentinel pattern as crw_select_head_pinned_review_run in
# scripts/coderabbit-wait.sh.
#
# Pure: jq over the passed strings only, no globals and no I/O.
#
# Three filters, each load-bearing:
#   author        only the Codex connector bot's own comments say anything
#                 about the Codex account.
#   freshness     at-or-after the caller's threshold, so a marker from a prior
#                 head cannot resurface as a live block.
#   non-verdict   a comment leading with the `Codex Review:` header is a
#                 REVIEW; Codex quoting its own limits inside one is not a
#                 block. Mirrors audit-codex-latency.sh's precedence.
#
# crc_select_codex_block_marker <issue-comments-json> <bot-login> <after-iso> <usage-re> <not-connected-re>
crc_select_codex_block_marker() {
  echo "${1:-[]}" | jq -c \
    --arg bot "${2:-}" --arg after "${3:-}" \
    --arg usage_re "${4:-}" --arg nc_re "${5:-}" '
    [ .[]
      | select(.user.login == $bot)
      | select(.created_at >= $after)
      | select(((.body // "") | test("(?im)^\\s*codex review:")) | not)
      | ( if ((.body // "") | test($usage_re; "i")) then "usage_limit"
          elif ((.body // "") | test($nc_re; "i")) then "not_connected"
          else null end ) as $reason
      | select($reason != null)
      | { reason: $reason, created_at: .created_at, id: .id }
    ]
    | max_by([.created_at, .id]) // null
    | if . != null then .comment_id = .id | del(.id) else . end
  '
}
# END codex_block_marker_selector

CODEX_HEAD_VERDICT_TIME=""
CODEX_HEAD_VERDICT_ANY_TIME=""
CODEX_CARRYFORWARD_VERDICT_TIME=""
CODEX_CARRYFORWARD_COMMIT=""
CODEX_CARRYFORWARD_FINGERPRINT=""
CODEX_BLOCKED_REASON=""
CODEX_BLOCKED_TIME=""
CODEX_SUMMARY_JSON='null'
CODEX_SUMMARY_STATUS=""
CODEX_SUMMARY_TIME=""
CODEX_SUMMARY_COMMIT=""
CODEX_SUMMARY_TRIGGER=""
if [ "$CODEX_ENABLED" = "true" ]; then
  ISSUE_COMMENTS_JSON=$(fetch_api_array "repos/$REPO/issues/$PR_NUMBER/comments" "issue comments")
  CODEX_SUMMARY_JSON=$(crc_select_codex_review_summary "$ISSUE_COMMENTS_JSON" "$BOT_LOGIN" "$HEAD_SHA")
  CODEX_SUMMARY_STATUS=$(echo "$CODEX_SUMMARY_JSON" | jq -r 'if . == null then "" else .status end')
  CODEX_SUMMARY_TIME=$(echo "$CODEX_SUMMARY_JSON" | jq -r 'if . == null then "" else .observed_at end')
  CODEX_SUMMARY_COMMIT=$(echo "$CODEX_SUMMARY_JSON" | jq -r 'if . == null then "" else .commit end')
  CODEX_SUMMARY_TRIGGER=$(echo "$CODEX_SUMMARY_JSON" | jq -r 'if . == null then "" else .trigger end')
  if [ -n "$CODEX_SUMMARY_STATUS" ]; then
    log "codex summary: Code Review is $CODEX_SUMMARY_STATUS on current HEAD prefix $CODEX_SUMMARY_COMMIT @ $CODEX_SUMMARY_TIME (trigger: ${CODEX_SUMMARY_TRIGGER:-unknown}; #1157)"
  fi
  # Select the LATEST HEAD-anchored Codex verdict comment FIRST (any
  # disposition), THEN decide whether that latest one is affirmative. Filtering
  # to affirmative-only BEFORE taking max() would let an older clean "Didn't
  # find any major issues" keep the signal non-empty even when a NEWER
  # "Codex Review: Found …" / changes-requested verdict for the same HEAD was
  # posted after it — a false clear (Codex P1 on #608). A "HEAD-anchored
  # verdict" is any Codex-bot comment carrying a `Reviewed commit: <sha>` line
  # whose full SHA equals HEAD; keeping the non-affirmative timestamp too lets the
  # Phase 4b substitute freshness guard reject a stale approval over a newer
  # negative verdict (Codex P2 on #608).
  ISSUE_COMMENTS_JSON=$(crqe_resolve_verdict_anchors "$ISSUE_COMMENTS_JSON" "$REPO" "$BOT_LOGIN") || exit 3
  CODEX_VERDICT_JSON=$(echo "$ISSUE_COMMENTS_JSON" | jq -c \
    --arg bot "$BOT_LOGIN" --arg sha "$HEAD_SHA" '
    ($sha | ascii_downcase) as $head
    | [ .[]
        | select(.user.login == $bot)
        | . as $c
        # HEAD anchor — extract every "Reviewed commit: <sha>" hex token
        # (lowercased; tolerate ":", "**", backticks, whitespace between the
        # label and the sha) and require every anchor to equal the full HEAD SHA. This
        # keeps verdicts of ANY disposition so latest-wins can see a newer
        # negative verdict.
        | ( [ $c.body
              | ascii_downcase
              | scan("reviewed commit[^0-9a-z_\\r\\n]{0,6}([^\\r\\n]*)")
              | .[0] | sub("^[`*[:space:]]+"; "") | sub("[`*[:space:]]+$"; "")
            ] ) as $shas
        | ([$c.body | ascii_downcase | scan("reviewed commit")] | length) as $fields
        | (($shas | length) > 0 and ($shas | length) == $fields
           and ($head | test("^[0-9a-f]{40}$"))
           and ($shas | all(. == $head))) as $exact
        | ($c.body | test("(?im)^\\s*codex review:\\s*didn.?t find any major issues\\b")) as $affirmative
        # A newer negative verdict with an ambiguous anchor must invalidate
        # older clearance. It never grants clearance or names another head.
        # Only complete, valid anchors exclusively naming other heads can be
        # safely excluded from the latest-signal ordering for this head.
        | select($exact or (($affirmative | not)
            and ($c.body | test("(?im)^\\s*codex review:"))
            and ($fields == 0 or ($shas | unique | length) > 1
                 or ($shas | length) != $fields or ($shas | any(. == $head))
                 or ($shas | any(test("^[0-9a-f]{40}$") | not)))))
        # affirmative ONLY when the Codex verdict HEADER line is the clean
        # verdict — anchored to a line starting with "codex review:" then the
        # no-major-issues phrase (multiline, case-insensitive; .? tolerates a
        # straight, absent, or typographic apostrophe). Matching the phrase
        # ANYWHERE would let a NEGATIVE or unrecognized verdict that QUOTES
        # prior affirmative text (e.g. a blockquote of an earlier clean
        # verdict) read as affirmative and break fail-closed (CodeRabbit Major
        # on #608). Real Codex verdicts always lead with that header line.
        | { created_at: .created_at, exact: $exact,
            affirmative: ($exact and $affirmative) }
      ]
    | max_by(.created_at) // null
  ')
  CODEX_HEAD_VERDICT_ANY_TIME=$(echo "$CODEX_VERDICT_JSON" | jq -r 'if . == null then "" else .created_at end')
  if [ "$(echo "$CODEX_VERDICT_JSON" | jq -r 'if . == null then "false" else (.affirmative | tostring) end')" = "true" ]; then
    CODEX_HEAD_VERDICT_TIME="$CODEX_HEAD_VERDICT_ANY_TIME"
    log "codex verdict: latest HEAD-anchored verdict @ $CODEX_HEAD_VERDICT_TIME is AFFIRMATIVE (Reviewed commit equals $HEAD_SHA)"
  elif [ -n "$CODEX_HEAD_VERDICT_ANY_TIME" ]; then
    log "codex verdict: latest HEAD-anchored verdict @ $CODEX_HEAD_VERDICT_ANY_TIME is NON-affirmative — not a clearance signal (fail closed); carried into the Phase 4b freshness guard"
  fi

  # Account-/connection-level failure marker (#722). When Codex answers a
  # trigger with a quota-exhaustion ("usage_limit") or app-not-connected
  # ("not_connected") comment, gate (c) will fail closed for lack of a
  # clearance signal — same outcome as a slow/absent review — but the real
  # cause is an account block a human must resolve, not review latency. Detect
  # the LATEST such marker on or after REACTION_THRESHOLD (the same freshness
  # anchor the reaction path uses, so a stale marker from a prior head is not
  # surfaced) and, mirroring audit-codex-latency.sh's precedence, only on a
  # NON-verdict bot comment. Diagnostic only — folded into the gate (c)
  # failure message, never into the clearance decision. Shares the regexes
  # with the live trigger script via scripts/lib/codex-failure-markers.sh.
  # The shared filter then binds it to the latest exact author request and
  # retains any newer Running/unknown observation instead of declaring a block.
  if [ "$CODEX_FAILURE_MARKERS_OK" = "true" ]; then
    CODEX_BLOCKED_JSON=$(crc_select_codex_block_marker "$ISSUE_COMMENTS_JSON" "$BOT_LOGIN" \
      "$REACTION_THRESHOLD" "$CODEX_USAGE_LIMIT_MARKER_RE" "$CODEX_NOT_CONNECTED_MARKER_RE")
    CODEX_BLOCK_REQUEST=$(crqe_select_trigger "$ISSUE_COMMENTS_JSON" "$AUTHOR_IDENTITY" "") \
      || die 3 "cannot select the author request for provider-block diagnostics"
    CODEX_BLOCKED_JSON=$(crqe_filter_provider_block "$CODEX_BLOCKED_JSON" "$CODEX_BLOCK_REQUEST" "$CODEX_SUMMARY_JSON") \
      || die 3 "cannot order the provider refusal against the current request"
    CODEX_BLOCKED_REASON=$(echo "$CODEX_BLOCKED_JSON" | jq -r 'if . == null then "" else .reason end')
    CODEX_BLOCKED_TIME=$(echo "$CODEX_BLOCKED_JSON" | jq -r 'if . == null then "" else .created_at end')
    if [ -n "$CODEX_BLOCKED_REASON" ]; then
      log "codex block: Codex reported '$CODEX_BLOCKED_REASON' @ $CODEX_BLOCKED_TIME (≥ threshold $REACTION_THRESHOLD) — an account/connection block, not review latency; a human must resolve it before Codex can clear (#722)"
    fi
  fi

  # Same-content carry-forward (#705): a base-only update branch produces a new
  # HEAD SHA even when the protected/threshold-triggering content is unchanged.
  # If a prior affirmative Codex verdict reviewed that exact content
  # fingerprint, treat it as a fallback Codex signal for this head. This is only
  # consulted when there is NO current-head Codex signal; the latest-signal-wins
  # block below still lets a current-head review or verdict override it.
  CARRY_BIN="$__CODEX_CHECK_DIR/workflow/external_review_carryforward.sh"
  if [ "$REQUIRE_HEAD_SIGNAL" = "1" ]; then
    # #814: the caller is asking whether Codex spoke on THIS head. A
    # same-content verdict on an older commit is not that answer.
    if [ "$DIAGNOSTIC_SIGNAL_ONLY" = 1 ]; then
      log "codex verdict carry-forward: SKIPPED (--diagnostic-signal-only — current-head signal required)"
    else
      log "codex verdict carry-forward: SKIPPED (--require-codex-on-head)"
    fi
  elif [ -x "$CARRY_BIN" ]; then
    # #1092: capture the helper's stderr instead of discarding it. Sending it
    # to /dev/null is why an rc=126 ("Argument list too long") went unnoticed
    # for so long: the gate fails closed and only logs, so the one line that
    # named the defect was thrown away on every run. No EXIT trap here -- this
    # script already registers one for __POLICY_TMP, and a second would REPLACE
    # rather than extend it; the explicit rm below mirrors the resolver capture
    # above.
    __carry_err=$(mktemp "${TMPDIR:-/tmp}/carryforward-err.XXXXXX")
    set +e
    CARRY_JSON=$(bash "$CARRY_BIN" \
      --repo "$REPO" \
      --pr "$PR_NUMBER" \
      --head "$HEAD_SHA" \
      --config "$CONFIG" \
      --bot-login "$BOT_LOGIN" 2>"$__carry_err")
    carry_rc=$?
    set -e
    # Collapse to one line and truncate: this stderr can carry a gh error body,
    # the same handling scripts/lib/gh-api-scalar.sh already applies.
    __carry_err_msg=$(tr '\n' ' ' < "$__carry_err" 2>/dev/null | cut -c1-500)
    rm -f "$__carry_err"
    if [ "$carry_rc" -eq 0 ] && [ "$(echo "$CARRY_JSON" | jq -r '.carried // false')" = "true" ]; then
      CODEX_CARRYFORWARD_VERDICT_TIME=$(echo "$CARRY_JSON" | jq -r '.source_time // ""')
      CODEX_CARRYFORWARD_COMMIT=$(echo "$CARRY_JSON" | jq -r '.source_commit // ""')
      CODEX_CARRYFORWARD_FINGERPRINT=$(echo "$CARRY_JSON" | jq -r '.fingerprint // ""')
      log "codex verdict carry-forward: prior affirmative verdict on $CODEX_CARRYFORWARD_COMMIT @ $CODEX_CARRYFORWARD_VERDICT_TIME matches current external-review fingerprint $CODEX_CARRYFORWARD_FINGERPRINT (#705)"
    elif [ "$carry_rc" -ne 0 ]; then
      log "codex verdict carry-forward: helper failed rc=$carry_rc — ignoring carry-forward and requiring a current-head signal (fail closed)${__carry_err_msg:+ — stderr: $__carry_err_msg}"
    fi
  else
    log "codex verdict carry-forward: helper missing at $CARRY_BIN — requiring a current-head signal"
  fi
fi

# BEGIN codex_request_diagnostics
crc_select_head_review() { # reviews-json bot head comments-json
  crqe_select_head_review "$1" "${4:-[]}" "$2" "$3"
}

# Called only after an ordinary opted-in external gate has already blocked.
# It reports observations, never clearance or an active waiter's remaining time.
crc_request_evidence() {
  [ "${CODEX_REVIEW_CHECK_REPORT_REQUEST_EVIDENCE:-0}" = 1 ] || return 0
  [ "$DIAGNOSTIC_SIGNAL_ONLY" = 0 ] && [ "$APPROVAL_READINESS_ONLY" = 0 ] || return 0
  [ "$CODEX_ENABLED" = true ] || return 0
  if ! ( crc_render_request_evidence ); then
    log "request evidence: unknown (diagnostic evidence could not be read); BLOCKED is unchanged"
  fi
}

crc_render_request_evidence() {
  # Optional during propagation skew. Failure cannot change the blocked verdict.
  [ -r "$__CODEX_CHECK_DIR/lib/codex-request-evidence.sh" ] || return 1
  # shellcheck source=lib/codex-request-evidence.sh
  . "$__CODEX_CHECK_DIR/lib/codex-request-evidence.sh" || return 1
  local trigger id posted age reactions ack=unknown review budget ack_budget summary_advice
  # Share the case-insensitive complete-command, author, freshness and ordering
  # contract with requester deduplication, without narrowing its input first.
  trigger=$(crqe_select_trigger "$ISSUE_COMMENTS_JSON" "$AUTHOR_IDENTITY" "$REACTION_THRESHOLD") || return 1
  review=$(crc_select_head_review "$REVIEWS_JSON" "$BOT_LOGIN" "$HEAD_SHA" "$COMMENTS_JSON") || return 1
  log "request evidence (informational; BLOCKED unchanged):"
  # Independent observations: an older terminal artifact must not hide a newer run.
  if [ -n "$CODEX_BLOCKED_REASON" ]; then
    log "request evidence: account block observed: $CODEX_BLOCKED_REASON; inspect the provider block"
  fi
  if [ "$review" != null ] || [ -n "$CODEX_HEAD_VERDICT_ANY_TIME" ]; then
    log "request evidence: current-head terminal artifact observed; inspect the unmet clearance requirement"
  fi
  if [ -n "$CODEX_SUMMARY_STATUS" ]; then
    summary_advice='inspect the unmet clearance requirement'
    [ "$CODEX_SUMMARY_STATUS" != running ] || summary_advice='monitor provider progress'
    log "request evidence: current-head $CODEX_SUMMARY_STATUS summary observed at $CODEX_SUMMARY_TIME; $summary_advice"
  fi
  if [ "$trigger" = null ]; then
    log "request evidence: no freshness-qualified author trigger since $REACTION_THRESHOLD (not proof that no review is in flight)"
    return 0
  fi
  id=$(printf '%s' "$trigger" | jq -r '.id // empty') || return 1
  posted=$(printf '%s' "$trigger" | jq -r '.created_at') || return 1
  age=$(jq -nr --arg t "$posted" 'now - ($t | fromdateiso8601) | floor | if . < 0 then error("future request") else . end' 2>/dev/null) || age=unknown
  if [[ "$id" =~ ^[0-9]+$ ]] && reactions=$(gh_api_array "repos/$REPO/issues/comments/$id/reactions" "trigger acknowledgements"); then
    ack=$(crqe_ack_present "$reactions" "$BOT_LOGIN" "$posted") || ack=unknown
  fi
  # Optional policy fields have the same defaults as codex-review-request.sh.
  # Diagnostics only: a refused read reports unknown rather than a default.
  budget=$(codex_field review_timeout_seconds int 2>/dev/null) && budget=${budget:-1800} || budget=unknown
  ack_budget=$(codex_field ack_wait_seconds int 2>/dev/null) && ack_budget=${ack_budget:-30} || ack_budget=unknown
  [[ "$budget" =~ ^[0-9]+$ ]] || budget=unknown
  [[ "$ack_budget" =~ ^[0-9]+$ ]] || ack_budget=unknown
  log "request evidence: freshness-qualified author trigger #${id:-unknown} at $posted (anchor $REACTION_THRESHOLD; not immutable SHA attribution)"
  log "request evidence: linked eyes acknowledgement=$ack; age=${age}s; configured ack_wait_seconds=$ack_budget; review_timeout_seconds=$budget"
  log "request evidence: age is not an active waiter or remaining retry budget; inspect the configured timeout/fallback if exhausted"
}
# END codex_request_diagnostics

# --- gate (b): reviewer identity approval ----------------------------------

log "gate (b): checking for latest-state APPROVED review from a reviewer identity"

REVIEWS_JSON=$(fetch_api_array "repos/$REPO/pulls/$PR_NUMBER/reviews" "reviews")

# --- #2968: automated Phase 4b review provenance -----------------------------
# Where the governing policy caps automated Phase 4b rounds, the round ledger
# (refs/mergepath/p4b-rounds/pr-<N>) is the record of every automated round. A
# review that claims automated provenance (the automated or direct Phase 4b
# heading, the run marker, the owner-authorization record or the orchestrator
# footer) counts as a reviewer opinion only when it is (1) ledger-reserved, or
# (2) reserved under a valid owner authorization it cites. A manual handoff
# review (3) claims none of this and is untouched. Anything else (4) is
# flagged below and, when APPROVED, read as DISMISSED: it clears neither gate
# (b) nor gate (c), and an earlier approval by the same reviewer does not
# stand in for it. Unreadable evidence exits 3. Without a governing cap there
# is no ledger, and header-bearing reviews keep their earlier reading.
P4B_PROVENANCE_FLAGS=""
if ! __p4b_claims=$(p4b_prov_claim_count "$REVIEWS_JSON"); then
  die 3 "cannot read the PR's reviews for Phase 4b provenance (#2968)"
fi
if [ "$__p4b_claims" -gt 0 ]; then
  if ! __p4b_cap=$(p4b_prov_round_cap_enforced "$AUTHOR_POLICY_JSON"); then
    die 3 "governing phase_4b_automation.max_review_rounds is malformed; Phase 4b review provenance is unknown (#2968)"
  fi
  if [ "$__p4b_cap" = true ]; then
    if ! __p4b_ledger=$(p4b_prov_read_ledger "$REPO" "$PR_NUMBER"); then
      die 3 "the Phase 4b round ledger refs/mergepath/p4b-rounds/pr-$PR_NUMBER is unreadable or malformed; Phase 4b review provenance is unknown (#2968)"
    fi
    __p4b_comments=null
    if p4b_prov_cites_authorization "$REVIEWS_JSON"; then
      __p4b_comments=$(fetch_api_array "repos/$REPO/issues/$PR_NUMBER/comments" "issue comments (Phase 4b owner authorization)")
    fi
    # Only the reviewer identities' header-bearing reviews count as carriers
    # of a run id, so a quoted trailer cannot neutralize an approval.
    __p4b_trusted=$(printf '%s\n' "$REVIEWERS" | jq -R . | jq -sc 'map(select(length > 0))')
    if ! __p4b_class=$(p4b_prov_classify "$REVIEWS_JSON" "$__p4b_ledger" "$__p4b_comments" "$AUTHOR_IDENTITY" "$(p4b_prov_pr_url "$REPO" "$PR_NUMBER")" "$__p4b_trusted") \
       || ! REVIEWS_JSON=$(p4b_prov_neutralize "$REVIEWS_JSON" "$__p4b_class"); then
      die 3 "cannot classify Phase 4b review provenance (#2968)"
    fi
    while IFS= read -r __p4b_line; do
      [ -n "$__p4b_line" ] || continue
      log "Phase 4b provenance: $__p4b_line"
    done < <(printf '%s' "$__p4b_class" | jq -r '.[] | select(.class != "unverified")
      | "review \(.id) by \(.login // "unknown") (\(.state)) is \(.class)\(if .authorization then " under owner authorization \(.authorization)" else "" end) (run \(.run))"')
    P4B_PROVENANCE_FLAGS=$(printf '%s' "$__p4b_class" | jq -r '[.[] | select(.class == "unverified")
      | "review \(.id) by \(.login // "unknown") (\(.state) on \(.commit_id // "unknown")): \(.reason)"] | join("; ")')
    if [ -n "$P4B_PROVENANCE_FLAGS" ]; then
      log "FLAG: UNVERIFIED Phase 4b review provenance, not clearance (#2968): $P4B_PROVENANCE_FLAGS"
      echo "::warning title=Unverified Phase 4b review (#2968)::$P4B_PROVENANCE_FLAGS" >&2
    fi
  fi
fi

COMMENTS_JSON='[]'
if [ "$CODEX_ENABLED" = "true" ] && [ "$APPROVAL_READINESS_ONLY" != "1" ]; then
  COMMENTS_JSON=$(fetch_api_array "repos/$REPO/pulls/$PR_NUMBER/comments" "inline comments")
fi

# A refusal may arrive after trigger-only returned. Route it before the
# approval gate, so the substitution caller does not poll an unavailable
# provider while also waiting for an approval. Existing exact-head responses
# retain their ordinary grading; this branch never grants clearance.
if [ "$REQUIRE_CODEX_ON_HEAD" = 1 ] && [ -n "$CODEX_BLOCKED_REASON" ] \
   && [ -z "$CODEX_HEAD_VERDICT_ANY_TIME" ]; then
  BLOCKED_HEAD_REVIEW=$(crc_select_head_review "$REVIEWS_JSON" "$BOT_LOGIN" "$HEAD_SHA" "$COMMENTS_JSON") \
    || die 3 "cannot inspect exact-head review evidence for the substitution refusal"
  if [ "$BLOCKED_HEAD_REVIEW" = null ]; then
    die 2 "human_attention_required: Codex reported '$CODEX_BLOCKED_REASON' @ $CODEX_BLOCKED_TIME; it cannot report on $HEAD_SHA"
  fi
fi

# #2874: on a provenance-verified Dependabot PR, the Dependabot-only approver
# identities (dependabot_reviewer_identities) count as reviewers too, so the
# automated approval clears a `needs-external-review` label the way the general
# reviewer PAT it replaced did. The Merge clearance gate already judges such a
# PR by its Dependabot arm first. Any other PR, a "not Dependabot-only" verdict
# (rc 1), an unreadable one (rc 3) or a missing helper keeps
# available_reviewers alone: the extra standing is granted only on proof.
if [ "$PR_AUTHOR" = "dependabot[bot]" ] && [ -n "$(read_dependabot_reviewer_identities)" ] \
   && [ -r "$__CODEX_CHECK_DIR/lib/dependabot-commit-provenance.sh" ]; then
  # shellcheck source=lib/dependabot-commit-provenance.sh
  . "$__CODEX_CHECK_DIR/lib/dependabot-commit-provenance.sh"
  __dep_rc=0
  dependabot_commit_provenance "$REPO" "$PR_NUMBER" "$HEAD_SHA" || __dep_rc=$?
  if [ "$__dep_rc" = 0 ]; then
    REVIEWERS=$(read_dependabot_approvers)
    log "Dependabot provenance verified: Dependabot-only approvers count as reviewers on this PR"
  else
    log "Dependabot provenance not established (rc $__dep_rc): Dependabot-only approvers do not count"
  fi
fi

# Build a JSON array of reviewer logins for the filter.
REVIEWERS_JSON=$(echo "$REVIEWERS" | jq -R . | jq -s .)

# Take each reviewer identity's LATEST OPINIONATED review state — where
# "opinionated" means APPROVED, CHANGES_REQUESTED, or DISMISSED. COMMENTED
# reviews are informational and do not change a reviewer's position. The
# gate passes iff at least one reviewer identity's latest opinionated
# state is APPROVED.
#
# Note (#64 review finding 1): the previous implementation matched any
# historical APPROVED review, which meant a reviewer who approved at t=0
# and later submitted CHANGES_REQUESTED at t=5 still cleared the gate.
# The group_by + max_by pattern below fixes that by collapsing each
# reviewer's review history down to their latest opinionated state.
#
# Multi-reviewer disagreement (one reviewer approves, another requests
# changes) is caught by the preflight blocking-label check above: the
# Agent Review Pipeline's detect-disagreement job applies
# `needs-human-review`, which the preflight rejects before this gate runs.
# Self-approval guard: exclude BOTH the GitHub PR-author login
# (`$author`, typically nathanjohnpayne) AND the authoring-agent's
# reviewer identity (`$same_agent_reviewer`, e.g.
# nathanpayne-claude for a claude-authored PR). GitHub-native
# branch protection only blocks reviewer == PR-author, but per
# REVIEW_POLICY.md § No-self-approve scoping the authoring agent's
# OWN reviewer identity is also disqualified for Phase 4 (over-
# threshold) gate-(b) clearance — that's the exact case branch 2
# below (same-agent + anchored Codex) is designed to handle. Without
# the second exclusion, a claude-authored PR could be cleared by
# nathanpayne-claude posting APPROVED, since nathanpayne-claude
# is different from nathanjohnpayne and thus passes the bare
# `.user.login != $author` filter. (nathanpayne-codex Phase 4b
# finding on the 263caf3 sync wave.)
APPROVING_REVIEWER=$(echo "$REVIEWS_JSON" | jq -r \
  --argjson reviewers "$REVIEWERS_JSON" \
  --arg author "$PR_AUTHOR" \
  --arg same_agent_reviewer "$GATE_B_SAME_AGENT_REVIEWER" \
  --arg sha "$HEAD_SHA" \
  --arg require_head "$REQUIRE_APPROVAL_ON_HEAD" '
    [ .[]
      | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")
      | select(.user.login as $u | $reviewers | index($u))
      | select(.user.login != $author)
      | select($same_agent_reviewer == "" or .user.login != $same_agent_reviewer)
    ]
    | group_by(.user.login)
    | map(max_by(.submitted_at))
    # Collapse to each reviewer'\''s LATEST opinionated state FIRST, then require
    # that latest state to be APPROVED — and, when HEAD-pinned (#435), to be on
    # the current HEAD. Filtering non-HEAD reviews BEFORE this collapse would
    # discard a later blocking CHANGES_REQUESTED/DISMISSED on an outdated/pending
    # commit and let a stale earlier APPROVED still clear gate (b). (Codex P1 on
    # PR #436.)
    | map(select(.state == "APPROVED" and ($require_head != "1" or .commit_id == $sha)))
    | first
    | if . == null then empty else .user.login end
')

if [ -z "$APPROVING_REVIEWER" ]; then
  if [ "$APPROVAL_READINESS_ONLY" != "1" ]; then
  # Branch 2 (#170): same-agent author/reviewer fallback. For Phase 4
  # PRs, the no-self-approve scoping rule (REVIEW_POLICY.md § No-self-
  # approve scoping; #220) prohibits the agent that authored the PR from
  # also approving under its own reviewer identity — that's the case
  # this branch handles. (Under-threshold PRs don't reach this script;
  # they self-approve via the reviewer identity per the same scoping
  # rule.) Same-agent PRs at Phase 4 would otherwise be unable to clear
  # gate (b) by branch 1 unless a second agent (cursor / codex CLI)
  # reviews independently. In a single-agent session that's friction
  # with no policy benefit when Codex is enabled — Codex's external
  # review IS the cross-agent signal. Accept an exact-head review with no
  # root P0/P1 findings (even resolved ones do not make it affirmative), or an
  # affirmative anchored verdict only when codex.enabled=true and the
  # Authoring-Agent matches an available reviewer identity. Gate (c)
  # independently checks required findings from that substantive run.
  #
  # If a cross-agent reviewer COULD review (e.g., another agent is in
  # available_reviewers with no opinionated state on this PR), that's
  # still permitted — branch 2 is opt-in via the matching Authoring-
  # Agent header. If you want strict cross-agent enforcement, omit the
  # Authoring-Agent line; gate (b) then falls back to branch 1 only.
  if [ -n "$SAME_AGENT_REVIEWER" ] && [ "$CODEX_ENABLED" != "true" ]; then
    log "gate (b): same-agent anchored Codex fallback unavailable because codex.enabled=false"
  elif [ -n "$SAME_AGENT_REVIEWER" ]; then
    log "gate (b): no reviewer-identity APPROVED, but same-agent author/reviewer detected (Authoring-Agent: $AUTHORING_AGENT → $SAME_AGENT_REVIEWER); checking for anchored Codex fallback per #170"
    GATE_B_SELECTED_REVIEW=$(crc_select_head_review "$REVIEWS_JSON" "$BOT_LOGIN" "$HEAD_SHA" "$COMMENTS_JSON") \
      || die 3 "shared Codex head-review selector failed"
    GATE_B_CODEX_REVIEW=$(crqe_review_approval_time "$GATE_B_SELECTED_REVIEW" "$COMMENTS_JSON" "$BOT_LOGIN" "$HEAD_SHA") \
      || die 3 "shared Codex approval predicate failed"
    if [ -n "$GATE_B_CODEX_REVIEW" ]; then
      log "gate (b): same-agent + exact-head Codex review @ $GATE_B_CODEX_REVIEW — branch 2 cleared (#1751)"
      APPROVING_REVIEWER="(branch 2: same-agent + exact-head Codex review)"
    elif [ -n "$CODEX_HEAD_VERDICT_TIME" ]; then
      # The affirmative verdict's reviewed-commit anchor supplies the
      # same-agent cross-review signal. Gate (c) still enforces findings;
      # this branch substitutes only for the reviewer approval state.
      log "gate (b): same-agent + Codex HEAD-anchored verdict comment @ $CODEX_HEAD_VERDICT_TIME — branch 2 cleared (#600)"
      APPROVING_REVIEWER="(branch 2: same-agent + Codex verdict comment)"
    elif [ -n "$CODEX_CARRYFORWARD_VERDICT_TIME" ]; then
      # #705: a pure update-branch/base-only sync can move HEAD without
      # changing the external-review-triggering content. In the same-agent
      # path, the prior clean Codex verdict on the identical fingerprint is
      # still the cross-agent signal; gate (c) below separately ensures no
      # current-head Codex signal overrides it.
      log "gate (b): same-agent + Codex same-content verdict carry-forward @ $CODEX_CARRYFORWARD_VERDICT_TIME from $CODEX_CARRYFORWARD_COMMIT — branch 2 cleared (#705)"
      APPROVING_REVIEWER="(branch 2: same-agent + Codex same-content verdict)"
    fi
  fi

  if [ -z "$APPROVING_REVIEWER" ] && [ "$SKIP_REVIEWER_APPROVAL" = "1" ]; then
    # #814: the caller is asking whether Codex has spoken on this head, not
    # whether the PR may merge. Gate (b) is skipped for this invocation only;
    # gate (c) below still has to pass on its own evidence.
    log "gate (b): SKIPPED (--diagnostic-signal-only — diagnostic invocation, not a merge decision)"
    APPROVING_REVIEWER="(skipped: reviewer-approval check disabled for this invocation)"
  fi
  fi

  if [ -z "$APPROVING_REVIEWER" ]; then
    if [ "$APPROVAL_READINESS_ONLY" = "1" ]; then
      fail_gate "no reviewer identity in available_reviewers has a latest-state APPROVED review on current HEAD $HEAD_SHA"
    fi
    crc_request_evidence
    # #2550: say so when an approval exists but was discounted as
    # same-agent. That approval is the intended clearance on a PR outside
    # Phase 4, which this gate does not judge; point at the gate that does.
    # Message only: the decision and exit code are unchanged.
    DISCOUNTED_SAME_AGENT_APPROVAL=""
    if [ -n "$GATE_B_SAME_AGENT_REVIEWER" ]; then
      DISCOUNTED_SAME_AGENT_APPROVAL=$(echo "$REVIEWS_JSON" | jq -r \
        --arg reviewer "$GATE_B_SAME_AGENT_REVIEWER" \
        --arg sha "$HEAD_SHA" \
        --arg require_head "$REQUIRE_APPROVAL_ON_HEAD" '
          [ .[]
            | select(.user.login == $reviewer)
            | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")
          ]
          | max_by(.submitted_at)
          | if . != null and .state == "APPROVED" and ($require_head != "1" or .commit_id == $sha)
            then $reviewer else empty end
      ' 2>/dev/null || true)
    fi
    if [ -n "$DISCOUNTED_SAME_AGENT_APPROVAL" ]; then
      fail_gate "no qualifying reviewer approval cleared gate (b): the latest-state APPROVED review from the authoring agent's own reviewer identity ($DISCOUNTED_SAME_AGENT_APPROVAL) is discounted by this Phase 4 gate under the no-self-approve rule, and the same-agent anchored Codex review/verdict fallback (branch 2) did not apply (codex.enabled=$CODEX_ENABLED; Authoring-Agent: ${AUTHORING_AGENT:-not set}; threshold: $REACTION_THRESHOLD). On a PR under external_review_threshold with no external_review_paths match and no needs-external-review label, that approval is the intended clearance and this gate does not apply: run scripts/merge-clearance-gate.sh <PR#> for the threshold-aware decision, and when CodeRabbit was rate-limited also require exact-head Codex clearance with scripts/codex-review-check.sh --require-codex-on-head <PR#> before approving"
    fi
    fail_gate "no reviewer identity in available_reviewers has a latest-state APPROVED review, and same-agent + anchored Codex review/verdict fallback (branch 2) did not apply (codex.enabled=$CODEX_ENABLED; Authoring-Agent: ${AUTHORING_AGENT:-not set}; matched reviewer: ${SAME_AGENT_REVIEWER:-none}; threshold: $REACTION_THRESHOLD)"
  fi
else
  log "gate (b): latest-state APPROVED by $APPROVING_REVIEWER"
fi

if [ "$APPROVAL_READINESS_ONLY" = "1" ]; then
  log "approval readiness: gates (a) and (b) cleared; external clearance intentionally delegated to the threshold-aware merge-clearance gate"
  exit 0
fi

# --- gate (c): Codex / Phase 4b cleared on current HEAD --------------------

log "gate (c): checking external clearance on $HEAD_SHA (codex.enabled=$CODEX_ENABLED)"

CLEARED=false
CLEARANCE_REASON=""
CODEX_REVIEW='null'
CODEX_REVIEW_ID=""
UNADDRESSED_P01='[]'
UNADDRESSED_COUNT=0
CODEX_REVIEW_TIME=""

if [ "$CODEX_ENABLED" = "true" ]; then

# Latest Codex review on the current HEAD commit (if any). Codex always
# uses COMMENTED state regardless of findings — do NOT filter on state.
CODEX_REVIEW=$(crc_select_head_review "$REVIEWS_JSON" "$BOT_LOGIN" "$HEAD_SHA" "$COMMENTS_JSON")

# If a Codex review on HEAD exists, extract its id for filtering inline
# comments down to THAT REVIEW ONLY. Older reviews on the same HEAD
# (same-HEAD rebuttal flow) must not count, per #64 review finding 2:
# if Codex posted a review with P1 findings, the agent replied with a
# rebuttal, and Codex's next review on the same HEAD cleared the
# finding, the earlier P1 comments are still visible in the API but
# tied to the older review's id. Filtering by pull_request_review_id
# scopes the findings to the latest round only.
CODEX_REVIEW_ID=$(echo "$CODEX_REVIEW" | jq -r 'if . == null then "" else .id end')


# P0/P1 inline findings from the LATEST Codex review round on HEAD only.
# P2/P3 don't block clearance per REVIEW_POLICY.md § Phase 4a step 15a.
# If there's no Codex review on HEAD, UNADDRESSED_P01 is [] — the
# anchored verdict or Phase 4b substitute must supply clearance.
#
# Filter MUST include user.login == BOT_LOGIN. Review-thread replies
# (e.g., a human quoting a P1 badge from a Codex finding while
# debugging) share the same pull_request_review_id as the original
# Codex comments, so a quote-only reply containing `![P1 Badge]`
# would otherwise be misclassified as an unaddressed Codex finding
# and incorrectly block merge. nathanpayne-codex caught this on
# nathanpaynedotcom propagation PR #180 round 3.
if [ -n "$CODEX_REVIEW_ID" ] && [ "$CODEX_REVIEW_ID" != "null" ]; then
  UNADDRESSED_P01=$(echo "$COMMENTS_JSON" | jq \
    --arg bot "$BOT_LOGIN" \
    --argjson review_id "$CODEX_REVIEW_ID" '
    [ .[]
      | select(.user.login == $bot)
      | select(.pull_request_review_id == $review_id)
      | select(.body | test("!\\[P[01] Badge\\]"))
      | { path, line, comment_id: .id }
    ]
  ')
else
  UNADDRESSED_P01='[]'
fi

# Resolution-aware filter (Option B on #460 / aligns gate (c) with
# codex-p1-gate.sh and the weekly audit). Thread resolution is the
# sanctioned override in codex-p1-gate.sh, so gate (c) must honor it too —
# otherwise the two required checks contradict (codex-p1-gate clears a
# resolved P0/P1 thread while gate (c) still blocks it, so a legitimately
# resolved finding can never satisfy both). A P0/P1 finding counts as
# unaddressed only when its review thread is NOT resolved.
#
# This runs at MERGE time (live), so isResolved is the state AT merge — no
# retrospective staleness applies here (that is the weekly audit's concern,
# which bounds resolution by merge time). Mirrors codex-p1-gate.sh's
# GraphQL reviewThreads → comment-databaseId → isResolved join.
#
# Fail CLOSED on lookup failure: leave UNADDRESSED_P01 unfiltered (every
# finding treated as unresolved), so a GraphQL hiccup or a >100-thread PR
# can't clear a real P0/P1. Only fetched when there is at least one finding.
if [ "$(echo "$UNADDRESSED_P01" | jq 'length')" -gt 0 ]; then
  RES_OWNER=${REPO%/*}
  RES_NAME=${REPO#*/}
  RES_QUERY='query($owner:String!,$name:String!,$pr:Int!){repository(owner:$owner,name:$name){pullRequest(number:$pr){reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved comments(first:100){nodes{databaseId}}}}}}}'
  # 2>/dev/null (not 2>&1): with_gh_retry emits retry diagnostics to stderr;
  # merging them into THREADS_JSON would make a transient-retry-then-success
  # look like malformed JSON and force a needless fail-closed block
  # (CodeRabbit Major + Codex P2 on #464). Keep only stdout (the JSON).
  THREADS_JSON=$(with_gh_retry gh api graphql -F owner="$RES_OWNER" -F name="$RES_NAME" -F pr="$PR_NUMBER" -f query="$RES_QUERY" 2>/dev/null) || THREADS_JSON=""
  if ! echo "$THREADS_JSON" | jq -e '.data.repository.pullRequest.reviewThreads' >/dev/null 2>&1; then
    log "gate (c): WARNING reviewThreads resolution lookup failed — failing closed (treating all P0/P1 findings as unresolved)"
  elif [ "$(echo "$THREADS_JSON" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage')" = "true" ]; then
    log "gate (c): WARNING PR has >100 review threads; resolution pagination unsupported — failing closed (treating all P0/P1 findings as unresolved)"
  else
    RESOLUTION_MAP=$(echo "$THREADS_JSON" | jq '
      .data.repository.pullRequest.reviewThreads.nodes
      | map((.isResolved) as $r | .comments.nodes | map({ key: (.databaseId | tostring), value: $r }))
      | flatten | from_entries')
    UNADDRESSED_P01=$(echo "$UNADDRESSED_P01" | jq --argjson map "$RESOLUTION_MAP" '
      [ .[] | . as $c | ($map[($c.comment_id | tostring)] // false) as $resolved | select($resolved != true) ]')
    log "gate (c): resolution-aware — $(echo "$UNADDRESSED_P01" | jq 'length') unresolved P0/P1 finding(s) after honoring thread resolution"
  fi
fi

UNADDRESSED_COUNT=$(echo "$UNADDRESSED_P01" | jq 'length')

# #1751: a reaction has no reviewed SHA. Do not read it or let its
# timestamp influence either clearance or Phase 4b substitute freshness.

# Latest Codex review submission time on HEAD (empty if none).
CODEX_REVIEW_TIME=$(echo "$CODEX_REVIEW" | jq -r 'if . == null then "" else .submitted_at end')

# The latest commit-anchored Codex review or verdict controls clearance.
# A clean COMMENTED review clears only without unaddressed required findings;
# a verdict additionally needs an affirmative disposition. A newer negative
# verdict supersedes an older clean review and wins timestamp ties (#608).
# PR reactions never supply a reviewed SHA or enter this ordering (#1751).
LATEST_SIGNAL_KIND=""
LATEST_SIGNAL_TIME=""
for __sig in "review|$CODEX_REVIEW_TIME" "verdict|$CODEX_HEAD_VERDICT_ANY_TIME"; do
  __k=${__sig%%|*}
  __t=${__sig#*|}
  [ -n "$__t" ] || continue
  # Replace on equal timestamps so a negative verdict wins a review tie.
  if [ -z "$LATEST_SIGNAL_TIME" ] || [[ "$__t" > "$LATEST_SIGNAL_TIME" ]] \
     || [ "$__t" = "$LATEST_SIGNAL_TIME" ]; then
    LATEST_SIGNAL_TIME="$__t"
    LATEST_SIGNAL_KIND="$__k"
  fi
done

# #1157: the mutable summary's Completed row is an additional exact-head
# terminal signal only for diagnostic callers. It does not say whether the run
# was clean, so the merge gate must continue to require a review or
# affirmative legacy verdict. Use updated_at for ordering because Codex edits
# the one summary comment in place from Running to Completed.
if [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ] \
   && [ -n "$CODEX_SUMMARY_STATUS" ] \
   && { [ -z "$LATEST_SIGNAL_TIME" ] || [[ "$CODEX_SUMMARY_TIME" > "$LATEST_SIGNAL_TIME" ]] \
        || [ "$CODEX_SUMMARY_TIME" = "$LATEST_SIGNAL_TIME" ]; }; then
  LATEST_SIGNAL_KIND="summary"
  LATEST_SIGNAL_TIME="$CODEX_SUMMARY_TIME"
fi

if [ -z "$LATEST_SIGNAL_KIND" ] && [ -n "$CODEX_CARRYFORWARD_VERDICT_TIME" ]; then
  LATEST_SIGNAL_KIND="carry_verdict"
  LATEST_SIGNAL_TIME="$CODEX_CARRYFORWARD_VERDICT_TIME"
fi

case "$LATEST_SIGNAL_KIND" in
  review)
    if [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ]; then
      # #814 (Codex P2 on #835, raised twice): diagnostic mode asks whether
      # Codex has SPOKEN on this head, not whether its verdict clears. A
      # current-head review carrying findings is Codex having spoken — the
      # ordering the barrier protects is satisfied, and the P1 gate plus the
      # conversation-resolution gate own the verdict. Mapping it to "not
      # reported" made the barrier exhaust its budget and escalate on a PR
      # Codex had actively reviewed, and the exit code could not change
      # without author action, so the wait was guaranteed wasted.
      CLEARED=true
      CLEARANCE_REASON="head-anchored COMMENTED review @ $LATEST_SIGNAL_TIME on $HEAD_SHA (presence only; findings not evaluated under --diagnostic-signal-only)"
    elif [ "$UNADDRESSED_COUNT" -eq 0 ]; then
      CLEARED=true
      CLEARANCE_REASON="latest Codex signal is COMMENTED review @ $LATEST_SIGNAL_TIME on $HEAD_SHA with no unaddressed P0/P1 findings"
    fi
    ;;
  verdict)
    if [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ]; then
      # Same as the review arm: a non-affirmative or findings-bearing verdict
      # on THIS head still means Codex reported on it.
      if [ "$(printf '%s' "$CODEX_VERDICT_JSON" | jq -r '.exact // false')" = true ]; then
        CLEARED=true
        CLEARANCE_REASON="head-anchored verdict comment @ $LATEST_SIGNAL_TIME (presence only; disposition not evaluated under --diagnostic-signal-only)"
      else
        log "gate (c): ambiguous verdict is an ordering observation, not a same-head report"
      fi
    elif [ -n "$CODEX_HEAD_VERDICT_TIME" ] && [ "$UNADDRESSED_COUNT" -eq 0 ]; then
      CLEARED=true
      CLEARANCE_REASON="latest Codex signal is a HEAD-anchored AFFIRMATIVE verdict comment @ $LATEST_SIGNAL_TIME (Reviewed commit equals $HEAD_SHA; no unaddressed P0/P1) (#600)"
    else
      log "gate (c): latest Codex signal is a non-affirmative or findings-bearing verdict comment @ $LATEST_SIGNAL_TIME — fail closed, does not clear (#608 P1)"
    fi
    ;;
  summary)
    # This kind is selected only in diagnostic mode above. A newer Running
    # row must outrank stale same-head reviews/verdicts without clearing; a
    # Completed row says the head was reviewed but still does not claim a
    # clean disposition or enter the ordinary merge-clearance path.
    if [ "$CODEX_SUMMARY_STATUS" = "completed" ]; then
      CLEARED=true
      CLEARANCE_REASON="head-anchored Completed Codex review summary @ $LATEST_SIGNAL_TIME for $CODEX_SUMMARY_COMMIT (presence only; disposition not evaluated under --diagnostic-signal-only; #1157)"
    else
      log "gate (c): head-anchored Codex review summary is $CODEX_SUMMARY_STATUS @ $LATEST_SIGNAL_TIME — terminal delivery not yet proven (#1157)"
    fi
    ;;
  carry_verdict)
    CLEARED=true
    CLEARANCE_REASON="no current-head Codex signal; prior affirmative verdict @ $LATEST_SIGNAL_TIME on $CODEX_CARRYFORWARD_COMMIT carries forward because the external-review fingerprint is unchanged ($CODEX_CARRYFORWARD_FINGERPRINT) (#705)"
    ;;
esac

# #1598 (Codex round 6 on #1599): a Codex clearance answers only the
# requests made before it. When the configured author has an exact Codex
# request in or after the clearance signal's second, Codex has not answered
# it and the earlier clearance is superseded: gate (c) falls through to the
# Phase 4b substitute, whose recorded request generation must then cover the
# request. Otherwise an earlier clean signal plus a stale Phase 4b approval
# would clear a request that landed during the run's final accounting read.
# Codex answering the newer request is a newer signal and clears again. The
# comments are re-read now, and unreadable evidence fails closed. Diagnostic
# mode asks only whether Codex has spoken on HEAD, so it is unaffected.
if [ "$CLEARED" = "true" ] && [ "$DIAGNOSTIC_SIGNAL_ONLY" != "1" ]; then
  CODEX_CLEARANCE_SUPERSEDED=""
  if ! declare -F crqe_latest_trigger_time >/dev/null 2>&1; then
    CODEX_CLEARANCE_SUPERSEDED="request evidence helper unavailable"
  elif ! CLEARANCE_REQUEST_COMMENTS=$(gh_api_array "repos/$REPO/issues/$PR_NUMBER/comments" "issue comments (Codex clearance request freshness)" 2>/dev/null); then
    CODEX_CLEARANCE_SUPERSEDED="Codex request evidence could not be re-read"
  elif ! CLEARANCE_LATEST_REQUEST=$(crqe_latest_trigger_time "$CLEARANCE_REQUEST_COMMENTS" "$AUTHOR_IDENTITY" 2>/dev/null); then
    CODEX_CLEARANCE_SUPERSEDED="Codex request evidence unreadable"
  elif [ -n "$CLEARANCE_LATEST_REQUEST" ] && ! [[ "$LATEST_SIGNAL_TIME" > "$CLEARANCE_LATEST_REQUEST" ]]; then
    CODEX_CLEARANCE_SUPERSEDED="a Codex request by $AUTHOR_IDENTITY @ $CLEARANCE_LATEST_REQUEST is not older than it"
  fi
  if [ -n "$CODEX_CLEARANCE_SUPERSEDED" ]; then
    log "gate (c): Codex clearance @ $LATEST_SIGNAL_TIME is superseded: $CODEX_CLEARANCE_SUPERSEDED (#1598)"
    CLEARED=false
    CLEARANCE_REASON=""
  fi
fi

else
  log "gate (c): codex.enabled=false — ignoring Codex bot review/reaction signals; requiring Phase 4b substitute clearance when allowed"
fi

# Phase 4b substitute (#218): if Codex has not cleared via an anchored
# affirmative verdict or COMMENTED-on-HEAD review, and the knob is on, accept a fresh APPROVED
# review on the current HEAD from an available_reviewers identity that
# is NOT the PR author. This is the merge gate's understanding of
# Phase 4b clearance per REVIEW_POLICY.md § Phase 4b: when the Codex
# App is unavailable / times out / hits usage limits, an external CLI
# reviewer (e.g., nathanpayne-cursor or nathanpayne-codex) is the
# cross-agent signal. The freshness anchor is a strict commit_id ==
# HEAD_SHA match — no time-window approximation needed since the
# review API returns the exact SHA the review was submitted on.
#
# Latest-state-per-reviewer filter (Codex P1 round 1 on PR #225):
# group reviews on HEAD by reviewer identity, take each reviewer's
# most-recent review on this SHA, then accept ONLY if that latest
# state is APPROVED. Without this guard, a reviewer who first APPROVED
# then later submitted CHANGES_REQUESTED on the same HEAD would still
# satisfy the substitute via the stale APPROVED. Mirrors gate (b)
# branch 1's same-shaped filter (line 547 above).
#
# When this branch fires, the auto-clear-blocking-labels workflow
# correctly removes `needs-external-review` on the next event-driven
# trigger or scheduled sweep, instead of stalling on a permanently-
# failing gate (c) until a human clears the label by hand.
if [ "$CLEARED" != "true" ] && [ "$ALLOW_PHASE_4B_SUBSTITUTE" = "true" ]; then
  # Same self-approval guard as gate (b) branch 1 above: exclude
  # the authoring-agent's reviewer identity in addition to the
  # GitHub PR-author login. Without this, a claude-authored
  # over-threshold PR could clear the Phase 4b substitute via
  # nathanpayne-claude posting APPROVED on HEAD — collapsing the
  # cross-agent guarantee Phase 4b is meant to provide. (Same
  # nathanpayne-codex Phase 4b finding on the 263caf3 sync wave.)
  PHASE_4B_APPROVER=$(echo "$REVIEWS_JSON" | jq -r \
    --argjson reviewers "$REVIEWERS_JSON" \
    --arg author "$PR_AUTHOR" \
    --arg same_agent_reviewer "$SAME_AGENT_REVIEWER" \
    --arg sha "$HEAD_SHA" '
      [ .[]
        | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")
        | select(.commit_id == $sha)
        | select(.user.login as $u | $reviewers | index($u))
        | select(.user.login != $author)
        | select($same_agent_reviewer == "" or .user.login != $same_agent_reviewer)
      ]
      | group_by(.user.login)
      | map(max_by(.submitted_at))
      | map(select(.state == "APPROVED"))
      | max_by(.submitted_at)
      | if . == null then "" else .user.login + "|" + .submitted_at end
  ')
  if [ -n "$PHASE_4B_APPROVER" ]; then
    PHASE_4B_LOGIN="${PHASE_4B_APPROVER%|*}"
    PHASE_4B_TIME="${PHASE_4B_APPROVER#*|}"

    # Latest-signal-wins guard (codex CHANGES_REQUESTED + CodeRabbit ⚠️
    # Major @ scripts/codex-review-check.sh:811 on PR #225 round 3):
    # accept the Phase 4b substitute ONLY when its APPROVED is the
    # newest external clearance signal on HEAD. If a Codex bot review
    # or verdict on HEAD is newer than the Phase 4b APPROVED, the
    # Codex signal carries the verdict — and since the Codex paths
    # above already failed to clear (CLEARED != true at this point),
    # that means Codex's newer signal indicated unresolved P0/P1
    # findings or had no qualifying clearance, and the older Phase 4b
    # APPROVED must NOT override.
    #
    # Edge cases:
    # - No Codex signals on HEAD (`LATEST_CODEX_SIGNAL_TIME` empty):
    #   Phase 4b APPROVED is the only external-clearance evidence on
    #   HEAD; accept it. This is the bare Phase 4b path (Codex App
    #   not review-ready / timed out / etc.).
    # - Phase 4b APPROVED newer than Codex review timestamp: the
    #   reviewer saw Codex's findings and approved anyway (or the
    #   findings were addressed and Codex's review captured them
    #   without an affirmative verdict). Treat as deliberate; accept.
    LATEST_CODEX_SIGNAL_TIME=""
    if [ -n "$CODEX_REVIEW_TIME" ] && { [ -z "$LATEST_CODEX_SIGNAL_TIME" ] || [[ "$CODEX_REVIEW_TIME" > "$LATEST_CODEX_SIGNAL_TIME" ]]; }; then
      LATEST_CODEX_SIGNAL_TIME="$CODEX_REVIEW_TIME"
    fi
    # #608 P2: a HEAD-anchored Codex verdict COMMENT (affirmative OR not) is
    # also a Codex signal on HEAD. Fold its timestamp in so a stale Phase 4b
    # APPROVED cannot clear over a NEWER negative verdict comment — the
    # affirmative-only CODEX_HEAD_VERDICT_TIME would drop a newer negative
    # verdict and let the stale approval through. CODEX_HEAD_VERDICT_ANY_TIME
    # is the latest HEAD-anchored verdict regardless of disposition.
    if [ -n "$CODEX_HEAD_VERDICT_ANY_TIME" ] && { [ -z "$LATEST_CODEX_SIGNAL_TIME" ] || [[ "$CODEX_HEAD_VERDICT_ANY_TIME" > "$LATEST_CODEX_SIGNAL_TIME" ]]; }; then
      LATEST_CODEX_SIGNAL_TIME="$CODEX_HEAD_VERDICT_ANY_TIME"
    fi
    # #1598: a Phase 4b approval covers only the Codex requests it was
    # authorized under. An automated approval records that request generation
    # (`<!-- mergepath-p4b-request-generation: [ids] -->`); once the configured
    # author's live generation holds a request outside it, the approval does
    # not clear until Codex answers (its newer signal then decides under
    # latest-signal-wins above) or a Phase 4b rerun posts a newer approval.
    # This catches a request that lands during the run's final accounting read,
    # which PREDATES the approval, so no timestamp comparison can. An approval
    # without the record (a manual Phase 4b reviewer) falls back to time: a
    # request in or after the approval's second supersedes it. Unreadable
    # evidence fails closed; with Codex disabled a request supersedes nothing.
    PHASE_4B_SUPERSEDED=""
    if [ "$CODEX_ENABLED" = "true" ]; then
      # Re-read the comments now, after the reviews: the earlier read predates
      # the reviews read, so a request posted between the two would be missed.
      # A failed re-read rejects the candidate.
      if ! REQUEST_COMMENTS_JSON=$(gh_api_array "repos/$REPO/issues/$PR_NUMBER/comments" "issue comments (Phase 4b request freshness)" 2>/dev/null); then
        REQUEST_COMMENTS_JSON=""
      fi
      PHASE_4B_RECORD=$(echo "$REVIEWS_JSON" | jq -r \
        --arg login "$PHASE_4B_LOGIN" --arg at "$PHASE_4B_TIME" --arg sha "$HEAD_SHA" '
          [ .[] | select(.user.login == $login and .submitted_at == $at and .commit_id == $sha) ]
          | last
          | (.body // "") as $body
          # #1619: count prefixes independently: a damaged/unterminated
          # record is unreadable evidence, never an absent manual record.
          | [ $body | scan("<!-- mergepath-p4b-request-generation") ] as $prefixes
          | [ $body | scan("<!-- mergepath-p4b-request-generation: ([^>]*) -->") | .[0] ] as $records
          | if ($prefixes | length) == 0 then "none"
            elif ($prefixes | length) != 1 or ($records | length) != 1 then "invalid"
            else ($records[0] | try (fromjson | select(type == "array" and all(.[]; type == "number")) | tojson) catch "invalid")
                 // "invalid"
            end' 2>/dev/null || printf invalid)
      if ! declare -F crqe_trigger_generation >/dev/null 2>&1 || ! declare -F crqe_latest_trigger_time >/dev/null 2>&1; then
        PHASE_4B_SUPERSEDED="request evidence helper unavailable"
      elif [ -z "$REQUEST_COMMENTS_JSON" ]; then
        PHASE_4B_SUPERSEDED="Codex request evidence could not be re-read"
      elif [ "$PHASE_4B_RECORD" = invalid ]; then
        PHASE_4B_SUPERSEDED="its recorded request generation is unreadable or not exactly one record"
      elif [ "$PHASE_4B_RECORD" != none ]; then
        if ! LIVE_REQUEST_GENERATION=$(crqe_trigger_generation "$REQUEST_COMMENTS_JSON" "$AUTHOR_IDENTITY" 2>/dev/null); then
          PHASE_4B_SUPERSEDED="Codex request evidence unreadable"
        else
          UNREVIEWED_REQUESTS=$(jq -nc --argjson live "$LIVE_REQUEST_GENERATION" --argjson rec "$PHASE_4B_RECORD" '$live - $rec')
          if [ "$UNREVIEWED_REQUESTS" != "[]" ]; then
            PHASE_4B_SUPERSEDED="Codex request(s) $UNREVIEWED_REQUESTS by $AUTHOR_IDENTITY are outside the request generation the approval reviewed ($PHASE_4B_RECORD)"
          fi
        fi
      elif ! LATEST_AUTHOR_REQUEST_TIME=$(crqe_latest_trigger_time "$REQUEST_COMMENTS_JSON" "$AUTHOR_IDENTITY" 2>/dev/null); then
        PHASE_4B_SUPERSEDED="Codex request evidence unreadable"
      elif [ -n "$LATEST_AUTHOR_REQUEST_TIME" ] && ! [[ "$PHASE_4B_TIME" > "$LATEST_AUTHOR_REQUEST_TIME" ]]; then
        PHASE_4B_SUPERSEDED="a Codex request by $AUTHOR_IDENTITY @ $LATEST_AUTHOR_REQUEST_TIME is not older than it (no recorded request generation)"
      fi
    fi
    # #2881 option (c): the approval also waits while Codex still owes this
    # head a review, meaning the configured author's latest request has no
    # exact-head Codex outcome after it, or a Code Review run on HEAD started
    # after the last outcome (crqe_codex_pending_state). The wait is bounded
    # by codex.review_timeout_seconds from the request's server created_at, or
    # from the run's own start time, so a rerun can neither reset nor extend
    # it. Past the bound the approval is accepted as an explicit
    # `timed-out/substitute-used` fallback: Codex may still be running and may
    # post findings after merge (the late-finding detector, #2898, surfaces
    # those). The approval, accounting and every other gate still apply.
    # Requests, outcomes, reviews, inline comments and the latest Codex signal
    # all come from one fresh read (Phase 4b on #2886): the comments re-read
    # above, with its verdict anchors resolved again, plus fresh reviews and
    # inline comments. An earlier snapshot must not win, or a Summary that went
    # from Completed to Running between the reads would read as answered (Codex
    # P1 on #2886). Unreadable evidence refuses.
    PHASE_4B_CODEX_OWED=""
    PHASE_4B_TIMEOUT_NOTE=""
    if [ -z "$PHASE_4B_SUPERSEDED" ] && [ "$CODEX_ENABLED" = "true" ]; then
      # From the parsed governing policy (direct Phase 4b on #2886): the
      # old line-oriented codex_field reader missed a quoted key, which would
      # silently shorten a configured wait to the default. The default
      # applies only when the key is absent; any other non-integer refuses.
      PENDING_WINDOW=$(printf '%s' "$AUTHOR_POLICY_JSON" | jq -r '
        if (.codex | type) == "object" and (.codex | has("review_timeout_seconds"))
        then (.codex.review_timeout_seconds
              | if type == "number" and . >= 0 and floor == . then tostring else "invalid:\(tojson)" end)
        else "1800" end' 2>/dev/null) || PENDING_WINDOW="unreadable"
      if ! declare -F crqe_codex_pending_state >/dev/null 2>&1; then
        PHASE_4B_CODEX_OWED="the Codex pending-review helper is unavailable"
      elif ! [[ "$PENDING_WINDOW" =~ ^[0-9]+$ ]]; then
        PHASE_4B_CODEX_OWED="codex.review_timeout_seconds is not a whole number of seconds ('$PENDING_WINDOW')"
      elif ! declare -F crqe_latest_codex_signal_time >/dev/null 2>&1; then
        PHASE_4B_CODEX_OWED="the Codex signal-ordering helper is unavailable"
      elif ! PENDING_COMMENTS=$(crqe_resolve_verdict_anchors "$REQUEST_COMMENTS_JSON" "$REPO" "$BOT_LOGIN" 2>/dev/null) \
           || ! printf '%s' "$PENDING_COMMENTS" | jq -e 'type == "array"' >/dev/null 2>&1 \
           || ! PENDING_REVIEWS=$(gh_api_array "repos/$REPO/pulls/$PR_NUMBER/reviews" "reviews (Phase 4b owed-review re-read)" 2>/dev/null) \
           || ! PENDING_INLINE=$(gh_api_array "repos/$REPO/pulls/$PR_NUMBER/comments" "inline comments (Phase 4b owed-review re-read)" 2>/dev/null) \
           || ! FRESH_SIGNAL_TIME=$(crqe_latest_codex_signal_time "$PENDING_COMMENTS" "$PENDING_REVIEWS" "$PENDING_INLINE" "$BOT_LOGIN" "$HEAD_SHA" 2>/dev/null) \
           || ! PENDING_REVIEW_INPUT=$(printf '%s\n%s\n' "$PENDING_REVIEWS" "$PENDING_INLINE" | jq -sc '{reviews: .[0], inline: .[1]}' 2>/dev/null) \
           || ! PENDING_JSON=$(crqe_codex_pending_state "$PENDING_COMMENTS" "$PENDING_REVIEW_INPUT" "$AUTHOR_IDENTITY" \
               "$BOT_LOGIN" "$HEAD_SHA" "$PENDING_WINDOW" "$(date -u +%s)" \
               "${CODEX_USAGE_LIMIT_MARKER_RE:-}" "${CODEX_NOT_CONNECTED_MARKER_RE:-}" 2>/dev/null); then
        PHASE_4B_CODEX_OWED="Codex pending-review evidence is unreadable"
      else
        # The freshness guard below uses this same snapshot, so a findings
        # comment or review that arrived since the first read outranks an
        # older approval here too, rather than only answering the request.
        if [ -n "$FRESH_SIGNAL_TIME" ] && { [ -z "$LATEST_CODEX_SIGNAL_TIME" ] || ! [[ "$LATEST_CODEX_SIGNAL_TIME" > "$FRESH_SIGNAL_TIME" ]]; }; then
          LATEST_CODEX_SIGNAL_TIME="$FRESH_SIGNAL_TIME"
        fi
        # The candidate must still be its reviewer's latest opinionated state
        # on HEAD in the fresh read.
        PHASE_4B_STILL_APPROVED=$(printf '%s' "$PENDING_REVIEWS" | jq -r --arg login "$PHASE_4B_LOGIN" --arg at "$PHASE_4B_TIME" --arg sha "$HEAD_SHA" '
          [ .[] | select(.user.login == $login and .commit_id == $sha)
            | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED") ]
          | max_by(.submitted_at) // null
          | if . != null and .state == "APPROVED" and .submitted_at == $at then "yes" else "no" end' 2>/dev/null || printf no)
        PENDING_STATE=$(printf '%s' "$PENDING_JSON" | jq -r '.state // "unreadable"')
        [ "$PHASE_4B_STILL_APPROVED" = yes ] || PENDING_STATE=superseded-approval
        PENDING_DETAIL=$(printf '%s' "$PENDING_JSON" | jq -r '"\(.reason // "unknown"); request \(.request.id // "none") @ \(.request.created_at // "none"); last exact-head Codex outcome \(.terminal_at // "none"); run in flight since \(.running_since // "none"); anchor \(.anchor_at // "none"); bound \(.expires_at // "none")"')
        case "$PENDING_STATE" in
          none|answered) log "gate (c): Codex owes HEAD no review ($PENDING_STATE: $PENDING_DETAIL) (#2881)" ;;
          pending) PHASE_4B_CODEX_OWED="Codex still owes $HEAD_SHA a review ($PENDING_DETAIL); the approval waits for Codex or for the bound" ;;
          timed-out)
            # Diagnostic only: the outcome marker is published with the
            # clearance below, never on a path that then rejects the
            # substitute (direct Phase 4b on #2886).
            PHASE_4B_TIMEOUT_NOTE="; codex-review-outcome: timed-out/substitute-used — no Codex outcome within codex.review_timeout_seconds=${PENDING_WINDOW}s ($PENDING_DETAIL); this is a fallback, not a Codex result, and a running review may still report after merge (#2881)"
            log "gate (c): the bounded Codex wait has expired ($PENDING_DETAIL); a substitute may proceed if every other check accepts it (#2881)"
            ;;
          superseded-approval) PHASE_4B_CODEX_OWED="the approval is no longer $PHASE_4B_LOGIN's latest opinionated review on HEAD in the fresh read" ;;
          *) PHASE_4B_CODEX_OWED="Codex pending-review evidence is unreadable ($PENDING_DETAIL)" ;;
        esac
      fi
    fi
    if [ -n "$PHASE_4B_SUPERSEDED" ]; then
      log "gate (c): Phase 4b substitute candidate $PHASE_4B_LOGIN @ $PHASE_4B_TIME is not accepted: $PHASE_4B_SUPERSEDED (#1598)"
    elif [ -n "$PHASE_4B_CODEX_OWED" ]; then
      log "gate (c): Phase 4b substitute candidate $PHASE_4B_LOGIN @ $PHASE_4B_TIME is not accepted: $PHASE_4B_CODEX_OWED (#2881)"
    elif [ -z "$LATEST_CODEX_SIGNAL_TIME" ] || [[ "$PHASE_4B_TIME" > "$LATEST_CODEX_SIGNAL_TIME" ]]; then
      CLEARED=true
      CLEARANCE_REASON="Phase 4b substitute: latest-state APPROVED on HEAD from $PHASE_4B_LOGIN @ $PHASE_4B_TIME (codex.allow_phase_4b_substitute=true; newer than any Codex bot signal on HEAD: ${LATEST_CODEX_SIGNAL_TIME:-none})$PHASE_4B_TIMEOUT_NOTE"
    else
      log "gate (c): Phase 4b substitute candidate $PHASE_4B_LOGIN @ $PHASE_4B_TIME is older than newest Codex bot signal @ $LATEST_CODEX_SIGNAL_TIME; latest-signal-wins guard rejects substitute"
    fi
  fi
fi

if [ "$CLEARED" != "true" ]; then
  crc_request_evidence
  # #722: when a fresh account-/connection-level block was detected above,
  # name it in the failure message so the human/agent reads the real cause
  # (quota exhausted / App not connected → a human must act) instead of
  # inferring review latency and waiting or re-triggering.
  BLOCKED_SUFFIX=""
  if [ -n "$CODEX_BLOCKED_REASON" ] \
     && { [ "$REQUIRE_CODEX_ON_HEAD" != 1 ] || [ -z "$LATEST_SIGNAL_TIME" ] \
          || ! [[ "$LATEST_SIGNAL_TIME" > "$CODEX_BLOCKED_TIME" ]]; }; then
    BLOCKED_SUFFIX=" — NOTE: Codex reported '$CODEX_BLOCKED_REASON' @ $CODEX_BLOCKED_TIME; this is an account/connection block a human must resolve (upgrade / add credits / connect the App), not review latency — route to Phase 4b (#722)"
    # Preserve the diagnostic cannot-report result. Strict substitution also
    # needs it after the existing request-freshness check supersedes an older
    # head response. A newer response outranks an older resolved block above.
    # Ordinary merge-gate callers retain their 0/1/3 contract.
    if [ "$DIAGNOSTIC_SIGNAL_ONLY" = 1 ] || [ "$REQUIRE_CODEX_ON_HEAD" = 1 ]; then
      echo "[codex-review-check] human_attention_required: Codex is account-blocked ('$CODEX_BLOCKED_REASON') — reporting CANNOT-REPORT (exit 2), not merely absent" >&2
      exit 2
    fi
  fi
  if [ "$CODEX_ENABLED" != "true" ]; then
    if [ "$ALLOW_PHASE_4B_SUBSTITUTE" = "true" ]; then
      fail_gate "codex.enabled=false and no Phase 4b substitute APPROVED on $HEAD_SHA from a non-author identity in available_reviewers"
    else
      fail_gate "codex.enabled=false and codex.allow_phase_4b_substitute=false, so no gate (c) clearance path is available"
    fi
  elif [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ] && [ "$CODEX_SUMMARY_STATUS" = "running" ]; then
    fail_gate "Codex review summary is Running on current HEAD $HEAD_SHA (updated $CODEX_SUMMARY_TIME; trigger: ${CODEX_SUMMARY_TRIGGER:-unknown}) — liveness is confirmed, but the review has not completed (#1157)"
  elif [ -z "$LATEST_SIGNAL_KIND" ]; then
    if [ "$DIAGNOSTIC_SIGNAL_ONLY" = "1" ]; then
      fail_gate "Codex has not produced an eligible current-head review or affirmative verdict$BLOCKED_SUFFIX"
    elif [ "$ALLOW_PHASE_4B_SUBSTITUTE" = "true" ]; then
      fail_gate "Codex has not cleared current HEAD and no Phase 4b substitute APPROVED on $HEAD_SHA from a non-author identity in available_reviewers (no eligible current-head review or verdict)$BLOCKED_SUFFIX"
    else
      fail_gate "Codex has not cleared current HEAD (no eligible current-head review or verdict)$BLOCKED_SUFFIX"
    fi
  elif [ "$LATEST_SIGNAL_KIND" = "review" ]; then
    PATHS=$(echo "$UNADDRESSED_P01" | jq -r '[.[] | "\(.path):\(.line)"] | join(", ")')
    fail_gate "latest Codex signal is a review on HEAD with $UNADDRESSED_COUNT unaddressed P0/P1 finding(s): $PATHS"
  elif [ "$LATEST_SIGNAL_KIND" = "verdict" ]; then
    fail_gate "latest Codex signal is a non-affirmative or findings-bearing verdict on current HEAD @ $LATEST_SIGNAL_TIME"
  else
    fail_gate "latest Codex signal kind '$LATEST_SIGNAL_KIND' @ $LATEST_SIGNAL_TIME did not satisfy merge clearance"
  fi
fi

log "gate (c): cleared — $CLEARANCE_REASON"

# The substitution auto-merge caller combines these existing strict modes.
# Its earlier approval cannot carry a review that arrived afterward. The
# agent's pre-approval probe omits REQUIRE_APPROVAL_ON_HEAD and then approves.
if [ "$REQUIRE_CODEX_ON_HEAD" = 1 ] && [ "$REQUIRE_APPROVAL_ON_HEAD" = 1 ]; then
  AUDITED_REVIEWER=$(printf '%s' "$REVIEWS_JSON" | jq -r \
    --argjson reviewers "$REVIEWERS_JSON" --arg author "$PR_AUTHOR" \
    --arg sha "$HEAD_SHA" --arg cleared "$LATEST_SIGNAL_TIME" '
      def epoch: try fromdateiso8601 catch null;
      ($cleared | epoch) as $floor
      | [ .[]
          | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")
          | select(.user.login != $author and (.user.login as $u | $reviewers | index($u)))
        ] as $opinions
      | if all($opinions[]; (.submitted_at | epoch) != null) then $opinions
        else error("unreadable reviewer approval timestamp") end
      | group_by(.user.login) | map(max_by(.submitted_at))
      | map(select(.state == "APPROVED" and .commit_id == $sha)
          | select((.submitted_at | epoch) as $when | $floor != null and $when != null and $when > $floor)
          | select((.body // "") | test("CodeRabbit rate-limited; cleared by Codex on `?" + $sha + "`?([.[:space:]]|$)"; "i")))
      | first | if . == null then empty else .user.login end
    ') || die 3 "cannot read the substitution approval audit"
  [ -n "$AUDITED_REVIEWER" ] \
    || fail_gate "Codex cleared this commit at $LATEST_SIGNAL_TIME; a later reviewer approval must record CodeRabbit rate-limited; cleared by Codex on $HEAD_SHA."
  log "substitution approval: audited approval for the current commit by $AUDITED_REVIEWER after $LATEST_SIGNAL_TIME"
fi

# --- all gates pass ---------------------------------------------------------

# Policy clearance and GitHub approval requirements are separate. The
# same-agent fallback can accept a commit-anchored COMMENTED review or
# verdict, while GitHub counts APPROVED review objects. Name an outstanding
# GitHub approval requirement instead of suggesting repeated gate dispatches.
# See mergepath#1059.
#
# Advisory only: this is a policy gate and must not start failing on a
# branch-protection condition it does not own. An unreadable reviewDecision
# (GraphQL denied, gh absent) simply prints nothing.
REVIEW_DECISION=$(gh api graphql -f query='
  query($owner:String!,$name:String!,$number:Int!){
    repository(owner:$owner,name:$name){
      pullRequest(number:$number){ reviewDecision }
    }
  }' -F owner="${REPO%%/*}" -F name="${REPO##*/}" -F number="$PR_NUMBER" \
  --jq '.data.repository.pullRequest.reviewDecision' 2>/dev/null || true)

log "all Phase 4 POLICY gates pass for PR $REPO#$PR_NUMBER — GitHub's own merge requirements are evaluated separately"
if [ "$REVIEW_DECISION" = "REVIEW_REQUIRED" ]; then
  # REVIEW_REQUIRED has two very different causes and prescribing Phase 4b for
  # both sends the operator into a futile loop. The ordinary cause is that no
  # APPROVED review OBJECT exists (a Codex 👍 is a reaction and never
  # satisfies branch protection). The other is the CODEOWNERS deadlock, where
  # a qualifying approval DOES exist and reviewDecision stays REVIEW_REQUIRED
  # anyway — documented in scripts/admin-merge-codeowners-blocked.sh, which
  # evaluates the reviews directly for exactly this reason. Another 4b round
  # cannot clear that one. Distinguish them by looking for the approval
  # (#1061 Codex P1).
  # Lead with the remedy that almost always applies, and count nothing.
  # REVIEW_REQUIRED does not have two neat causes: no APPROVED
  # review OBJECT exists (a Codex 👍 is a reaction and never satisfies branch
  # protection), or the CODEOWNERS deadlock, where a qualifying approval DOES
  # exist and reviewDecision stays REVIEW_REQUIRED anyway — documented in
  # scripts/admin-merge-codeowners-blocked.sh, which evaluates the reviews
  # directly for exactly that reason.
  #
  # An earlier revision tried to distinguish them here by counting approvals.
  # That was wrong three separate ways (#1061 Codex P2, rounds 4 and 5): a bare
  # count conflates an approval's presence with its qualification, `gh api
  # --paginate` with `| length` emits one count PER PAGE so the value becomes
  # "0\n1" and the integer test silently fails, and a failed read degraded to
  # "" which then read as a definite zero. Every one of those sends the
  # operator to the wrong remedy with full confidence.
  #
  # Naming both remedies costs one line and cannot be wrong. The script that
  # actually checks qualification is one command away, and it does the
  # permission / latest-per-author / CHANGES_REQUESTED work properly.
  log "NOTE: GitHub reports reviewDecision=REVIEW_REQUIRED, so this PR will not merge yet — branch protection wants an APPROVED review OBJECT, which a Codex 👍 reaction does not provide. Usual remedy: scripts/phase-4b-review.sh $PR_NUMBER --repo $REPO from a trusted main-ref checkout. That also applies when an approval already exists but protection wants MORE of them, or one from a specific CODEOWNER — another round from a different eligible identity clears those. Only if a qualifying approval exists AND no further eligible reviewer can satisfy the rule is this the self-author CODEOWNERS deadlock, which no Phase 4b round can clear; scripts/admin-merge-codeowners-blocked.sh verifies that case directly rather than inferring it (mergepath#1059)."
fi
exit 0

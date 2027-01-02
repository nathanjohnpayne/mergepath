#!/usr/bin/env bash
# tests/test_merge_clearance_gate.sh
#
# Unit tests for scripts/merge-clearance-gate.sh — the HEAD-pinned
# merge-clearance gate (nathanjohnpayne/mergepath#427 + #428).
#
# Strategy: PATH-shim `gh` so the script's REST calls return canned
# fixtures, and stub the codex-review-check.sh delegate via
# MERGE_CLEARANCE_CODEX_CHECK_BIN so the external-review dispatch +
# exit-code mapping can be exercised without re-deriving that script's
# behavior. Same shape as tests/test_codex_p1_gate.sh.
#
# Cases:
#   Dependabot path
#     1.  reviewer_gate disabled → exit 0, no API calls.
#     2.  enabled + latest-state APPROVED on HEAD by a reviewer → exit 0.
#     3.  enabled + APPROVED only on a STALE sha (not HEAD) → exit 1.
#         [#427 repro: matchline#245 — approval dismissed/absent on HEAD]
#     4.  enabled + APPROVED then later CHANGES_REQUESTED on HEAD → exit 1.
#     5.  enabled + APPROVED on HEAD by a non-reviewer login → exit 1.
#   External-review path
#     6.  external_review_gate disabled → exit 0.
#     7.  enabled + delegate returns 0 → exit 0.
#     8.  enabled + delegate returns 1 → exit 1.
#         [#428 repro: nathanpaynedotcom#405 — not cleared on merge HEAD]
#     9.  enabled + delegate returns 3 (infra) → exit 2.
#   Dispatch / misc
#     10. Dependabot precedence: dependabot author + needs-external-review
#         label → judged by the Dependabot rule (not the external path).
#     11. neither Dependabot nor external-review → exit 0 (not applicable).
#     12. malformed PR_NUMBER → exit 2.
#     13. missing GH_TOKEN → exit 2.
#     14. env-only PR_NUMBER + REPO → same behavior as positional.
#   Query modes (--derive-external-requiredness, --derive-rate-limit-protection)
#     Query 1–8 / Protection 1–6, at the bottom of this file. The Protection
#     block carries the #772 enforcement cases: arm 1 now demands positive
#     proof that `Merge clearance gate` is a REQUIRED status check on the PR's
#     base branch, not just `codex.external_review_gate.enabled: true`.
#     Protection 1q–1s2 cover #781 item 1 (the bypass-actor lookup follows the
#     ruleset's OWNING scope, so an inherited org ruleset is readable) and
#     1t–1z2 cover #781 item 11 (bypass actors are evaluated against the
#     merging identity rather than counted, allowlist-style, with every
#     unresolvable actor still disqualifying the ruleset).
#
# Bash 3.2 portable.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/merge-clearance-gate.sh"

[[ -x "$SCRIPT" ]] || { echo "missing or non-executable $SCRIPT" >&2; exit 1; }

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not available (merge-clearance-gate.sh requires jq)" >&2
  exit 0
fi

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/merge-clearance-gate-test.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT
# #2918: the check reads the auto-clear listener beside the workflow under
# test, to match the nomination's event type against it. Fixtures written to
# $WORKDIR get the real one beside them.
cp "$ROOT/.github/workflows/auto-clear-blocking-labels.yml" "$WORKDIR/"

# Model the trusted live-byte-verifier boundary separately from the gate's
# policy/dispatch decisions. Its actual Git/provenance implementation is
# exercised by test_marker_provenance.py, including workflow tampering.
GATE_FIXTURE="$WORKDIR/gate-scripts"
mkdir -p "$GATE_FIXTURE/lib" "$GATE_FIXTURE/workflow"
cp "$SCRIPT" "$GATE_FIXTURE/merge-clearance-gate.sh"
cp -R "$ROOT/scripts/lib/." "$GATE_FIXTURE/lib/"
cp -R "$ROOT/scripts/workflow/." "$GATE_FIXTURE/workflow/"
SCRIPT="$GATE_FIXTURE/merge-clearance-gate.sh"
cat >"$GATE_FIXTURE/workflow/verify-live-propagation.sh" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
[[ "$3" =~ ^[0-9a-f]{40}$ && "$4" =~ ^[0-9a-f]{40}$ ]] || exit 2
[ "${FIXTURE_COMMENTS_FAIL:-0}" != 1 ] || exit 2
exit "${FIXTURE_LIVE_PROPAGATION_RC:-1}"
SH
chmod +x "$GATE_FIXTURE/workflow/verify-live-propagation.sh"

PASS=0
FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# ---------------------------------------------------------------------------
# PATH-shim gh: log calls, route pulls/N/reviews and pulls/N to fixtures.
# ---------------------------------------------------------------------------
STUB_DIR="$WORKDIR/stub-bin"
mkdir -p "$STUB_DIR"

# Defined before the gh stub heredoc: the stub interpolates it when emitting
# per-check producer data for the #772 r5 producer verification.
GATE_CHECK_NAME="Merge clearance gate"
export GATE_CHECK_NAME  # the gh stub interpolates it at RUN time (quoted heredoc)

cat >"$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
LOG="${GH_CALLS_LOG:-/dev/null}"
{
  printf 'gh'
  for a in "$@"; do printf '\t%s' "$a"; done
  printf '\n'
} >> "$LOG"

if [ "$1" = "api" ]; then
  shift
  paginate=0
  if [ "${1:-}" = "--paginate" ]; then paginate=1; shift; fi
  endpoint="${1:-}"
  case "$endpoint" in
    repos/*/pulls/*/reviews)
      cat "${FIXTURE_REVIEWS:-/dev/null}"
      exit 0
      ;;
    repos/*/pulls/*/files)
      cat "${FIXTURE_FILES:-/dev/null}"
      exit 0
      ;;
    repos/*/pulls/*/commits*)
      # Dependabot commit provenance. FIXTURE_COMMITS_FAIL=1 simulates an
      # unreadable commits read. With no FIXTURE_COMMITS, synthesize the
      # ordinary Dependabot shape (one commit on the PR head, authored by
      # dependabot[bot], committed and signed by GitHub/web-flow) so the
      # pre-existing Dependabot cases keep exercising the Dependabot rule.
      if [ "${FIXTURE_COMMITS_FAIL:-0}" = "1" ]; then
        echo "STUB gh: simulated PR commits API failure" >&2
        exit 1
      fi
      if [ -n "${FIXTURE_COMMITS:-}" ]; then
        cat "$FIXTURE_COMMITS"
      else
        jq -c '[{ sha: .head.sha,
                  author: { login: "dependabot[bot]" },
                  committer: { login: "web-flow" },
                  commit: { verification: { verified: true, reason: "valid" } } }]' \
          "${FIXTURE_PR:-/dev/null}"
      fi
      exit 0
      ;;
    repos/*/issues/*/comments)
      # FIXTURE_COMMENTS_FAIL=1 simulates a transient comments-API failure
      # (the indeterminate marker-read case, automated-4b round-5 P1).
      if [ "${FIXTURE_COMMENTS_FAIL:-0}" = "1" ]; then
        echo "STUB gh: simulated comments API failure" >&2
        exit 1
      fi
      cat "${FIXTURE_COMMENTS:-/dev/null}"
      exit 0
      ;;
    graphql)
      # #772 enforcement probe, surface 1 (classic branch protection via
      # ref.refUpdateRule). FIXTURE_PROTECTION_FAIL=1 simulates an API failure
      # so the "enforcement undeterminable" path can be exercised. Unset
      # FIXTURE_PROTECTION means "no observable protection" — the fleet-wide
      # reality today, where `Merge clearance gate` is required nowhere.
      if [ "${FIXTURE_PROTECTION_FAIL:-0}" = "1" ]; then
        echo "STUB gh: simulated branch-protection GraphQL failure" >&2
        exit 1
      fi
      cat "${FIXTURE_PROTECTION:-/dev/null}"
      exit 0
      ;;
    repos/*/branches/*/protection)
      # #772 r3 P1: enforce_admins lookup. Absent fixture == the CI reality
      # (admin-only endpoint, 404 for the reviewer PAT), which must make the
      # classic surface contribute nothing.
      if [ -z "${FIXTURE_ADMIN_ENFORCE:-}" ]; then
        echo "gh: Not Found (HTTP 404)" >&2
        exit 1
      fi
      # #772 r5: the same response carries per-check producer data. Default to
      # the trusted Actions app id; FIXTURE_CLASSIC_APP_ID overrides it so a
      # foreign-producer case can be exercised.
      if [ "${FIXTURE_CLASSIC_DUP_FIRST:-0}" = "1" ]; then
        # Same context listed twice, foreign producer FIRST — the ordering that
        # a `.[0]`-based match would misread as not-enforced (#772 r6 P2).
        printf '{"enforce_admins":{"enabled":%s},"required_status_checks":{"checks":[{"context":"%s","app_id":99999},{"context":"%s","app_id":15368}]}}\n' \
          "$FIXTURE_ADMIN_ENFORCE" "$GATE_CHECK_NAME" "$GATE_CHECK_NAME"
      else
        printf '{"enforce_admins":{"enabled":%s},"required_status_checks":{"checks":[{"context":"%s","app_id":%s}]}}\n' \
          "$FIXTURE_ADMIN_ENFORCE" "$GATE_CHECK_NAME" "${FIXTURE_CLASSIC_APP_ID:-15368}"
      fi
      exit 0
      ;;
    repos/*/rulesets/*)
      # #772 r2 P1: bypass-actor lookup for a candidate REPOSITORY ruleset.
      if [ "${FIXTURE_RULESET_OBJ_FAIL:-0}" = "1" ]; then
        echo "STUB gh: simulated ruleset object read failure" >&2
        exit 1
      fi
      cat "${FIXTURE_RULESET_OBJ:-/dev/null}"
      exit 0
      ;;
    orgs/*/rulesets/*)
      # #781 item 1: an ORG-level ruleset inherited by the repo lives only
      # here. Absent fixture == the real 404 an org ruleset produces when a
      # caller looks for it under the repository path.
      if [ -z "${FIXTURE_ORG_RULESET_OBJ:-}" ]; then
        echo "gh: Not Found (HTTP 404)" >&2
        exit 1
      fi
      cat "$FIXTURE_ORG_RULESET_OBJ"
      exit 0
      ;;
    repos/*/rules/branches/*)
      # #772 enforcement probe, surface 2 (repository rulesets).
      if [ "${FIXTURE_RULESETS_FAIL:-0}" = "1" ]; then
        echo "STUB gh: simulated rulesets API failure" >&2
        exit 1
      fi
      cat "${FIXTURE_RULESETS:-/dev/null}"
      # Page 2 is emitted ONLY for a caller that actually passed --paginate,
      # mirroring the real endpoint's 30-rule page cap. This is what makes
      # Protection 1g a genuine regression test for the truncation finding:
      # without --paginate the gate sees page 1 only, exactly as in production.
      if [ "$paginate" = "1" ] && [ -n "${FIXTURE_RULESETS_PAGE2:-}" ]; then
        cat "$FIXTURE_RULESETS_PAGE2"
      fi
      exit 0
      ;;
    repos/*/contents/*)
      # #763: PR-base review policy. Served only when a fixture sets it;
      # otherwise emit a 404 shape so the script takes its documented
      # "base predates the policy file" fallback.
      if [ -n "${FIXTURE_BASE_POLICY:-}" ]; then
        cat "$FIXTURE_BASE_POLICY"
        exit 0
      fi
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
      ;;
    repos/*/pulls/*)
      cat "${FIXTURE_PR:-/dev/null}"
      exit 0
      ;;
    *)
      # Fail (don't silently succeed) on an unhandled endpoint so a future
      # gate change that calls a new endpoint surfaces as a test failure
      # rather than a false green (CodeRabbit ⚠️ on PR #429).
      echo "STUB gh: unhandled api endpoint: $endpoint" >&2
      exit 1
      ;;
  esac
fi
# Any non-`gh api` invocation is unexpected for this gate.
echo "STUB gh: unhandled invocation: $*" >&2
exit 1
STUB
chmod +x "$STUB_DIR/gh"

# A stub codex-review-check.sh that exits with $CODEX_STUB_RC (inherited
# from the gate's environment). Default 0. Tests can set
# CODEX_STUB_REQUIRE_HEAD_PIN=1 to assert the caller passed the real
# delegate's HEAD-pinning override.
cat >"$STUB_DIR/codex-check-stub" <<'STUB'
#!/usr/bin/env bash
if [ "${CODEX_STUB_REQUIRE_HEAD_PIN:-0}" = "1" ] && [ "${CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD:-}" != "1" ]; then
  echo "codex-check-stub: expected CODEX_REVIEW_CHECK_REQUIRE_APPROVAL_ON_HEAD=1" >&2
  exit 42
fi
if [ -n "${CODEX_STUB_EXPECT_EVIDENCE:-}" ] && [ "${CODEX_REVIEW_CHECK_REPORT_REQUEST_EVIDENCE:-0}" != "$CODEX_STUB_EXPECT_EVIDENCE" ]; then
  echo "unexpected request evidence opt-in" >&2; exit 42
fi
[ -z "${CODEX_STUB_STDOUT:-}" ] || printf '%s\n' "$CODEX_STUB_STDOUT"
exit "${CODEX_STUB_RC:-0}"
STUB
chmod +x "$STUB_DIR/codex-check-stub"

# ---------------------------------------------------------------------------
# Scratch repo dir with a review-policy.yml controlling both knobs +
# the available_reviewers list.
# ---------------------------------------------------------------------------
make_scratch() {
  # <dependabot_enabled> <external_enabled> [author_identity]
  # Pass "" as the third argument to OMIT author_identity entirely — the
  # "merging identity unknown" case, in which the #781 probe must rule no
  # bypass actor out.
  local dependabot_enabled=$1 external_enabled=$2
  local author_identity=${3-nathanjohnpayne}
  local dir
  dir=$(mktemp -d "$WORKDIR/scratch.XXXXXX")
  mkdir -p "$dir/.github"
  [ -z "$author_identity" ] \
    || printf 'author_identity: %s\n' "$author_identity" >"$dir/.github/review-policy.yml"
  cat >>"$dir/.github/review-policy.yml" <<EOF
external_review_threshold: 300
external_review_paths:
  - ".github/**"
  - "src/auth/**"

available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex

codex:
  bot_login: "chatgpt-codex-connector[bot]"
  external_review_gate:
    enabled: $external_enabled

dependabot:
  reviewer_gate:
    enabled: $dependabot_enabled
EOF
  echo "$dir"
}

make_files_fixture() {  # <json_array_literal>   e.g. '[{"filename":"x","additions":5,"deletions":0}]'
  local content=$1
  local file
  file=$(mktemp "$WORKDIR/files.XXXXXX") || return 1
  echo "$content" >"$file"
  echo "$file"
}

# Retained fixtures must survive another allocation even when filename
# entropy repeats. A 16-bit $RANDOM pathname could overwrite the older file
# and silently change Query 7b from over-threshold to under-threshold.
if (
  unset RANDOM
  RANDOM=42
  first_files=$(make_files_fixture '[{"filename":"src/big.js","additions":400,"deletions":0}]')
  second_files=$(make_files_fixture '[{"filename":"package.json","additions":1,"deletions":1}]')
  [ "$first_files" != "$second_files" ] &&
    jq -e '.[0].additions == 400' "$first_files" >/dev/null &&
    jq -e '.[0].additions == 1' "$second_files" >/dev/null
); then
  pass "files fixture allocation preserves retained data when entropy repeats"
else
  fail "files fixture allocation reused a path or overwrote retained data"
fi

make_comments_fixture() {  # <json_array_literal>  issue comments
  local content=$1
  local file="$WORKDIR/comments.$$.$RANDOM.json"
  echo "$content" >"$file"
  echo "$file"
}

make_pr_fixture() {  # <sha> <author> <labels_json_array> [base_ref] [default_branch] [base_sha]
  local sha=$1 author=$2 labels=${3:-'[]'}
  # Default to base_ref == default_branch: the ordinary case, in which the
  # #763 base-policy fetch is deliberately skipped entirely.
  local base_ref=${4:-main} default_branch=${5:-main} base_sha=${6:-$BASE_SHA}
  local file="$WORKDIR/pr.$$.$RANDOM.json"
  jq -n --arg sha "$sha" --arg author "$author" --argjson labels "$labels" \
        --arg base_ref "$base_ref" --arg default_branch "$default_branch" \
        --arg base_sha "$base_sha" '
    { number: 99,
      auto_merge: null,
      head: { sha: $sha },
      user: { login: $author },
      labels: $labels,
      base: { sha: $base_sha, ref: $base_ref,
              repo: { default_branch: $default_branch } } }
  ' >"$file"
  echo "$file"
}

make_protection_fixture() {  # <contexts_json_array>  GraphQL refUpdateRule shape
  local contexts=$1
  local file="$WORKDIR/protection.$$.$RANDOM.json"
  jq -n --argjson contexts "$contexts" '
    { data: { repository: { ref: { refUpdateRule: {
        requiredStatusCheckContexts: $contexts } } } } }
  ' >"$file"
  echo "$file"
}

make_rulesets_fixture() {  # <contexts_json_array> [ruleset_id] [source_type] [source]
  # rules/branches/<branch> shape. The real endpoint always reports the OWNING
  # scope of each rule via ruleset_source_type / ruleset_source, and the #781
  # probe selects the repository vs organization ruleset endpoint from it, so
  # the fixture carries them. Defaults to a repository-owned ruleset.
  local contexts=$1 rs_id=${2:-101} src_type=${3:-Repository} src=${4:-owner/repo}
  local file="$WORKDIR/rulesets.$$.$RANDOM.json"
  jq -n --argjson contexts "$contexts" --argjson rs_id "$rs_id" \
        --arg src_type "$src_type" --arg src "$src" \
        --argjson app "${FIXTURE_RULESET_APP_ID:-15368}" '
    [ { type: "required_status_checks",
        ruleset_id: $rs_id,
        ruleset_source_type: $src_type,
        ruleset_source: $src,
        parameters: { required_status_checks: [ $contexts[] | { context: ., integration_id: $app } ] } } ]
  ' >"$file"
  echo "$file"
}

# The ruleset OBJECT behind a rules/branches entry. `rules/branches` does not
# return bypass_actors, so the #772 probe fetches this to prove the ruleset
# actually constrains the merging identity.
make_ruleset_object_fixture() {  # <bypass_actors_json_array>
  local bypass=$1
  local file="$WORKDIR/ruleset-obj.$$.$RANDOM.json"
  jq -n --argjson bypass "$bypass" '{ id: 101, name: "test-ruleset", bypass_actors: $bypass }' >"$file"
  echo "$file"
}

make_reviews_fixture() {  # <json_array_literal>
  local content=$1
  local file="$WORKDIR/reviews.$$.$RANDOM.json"
  echo "$content" >"$file"
  echo "$file"
}

run_gate() {  # <scratch> [args...]   (env: FIXTURE_PR, FIXTURE_REVIEWS, CODEX_STUB_RC, MERGE_CLEARANCE_CODEX_CHECK_BIN)
  local scratch=$1; shift
  (
    cd "$scratch"
    PATH="$STUB_DIR:$PATH" \
      GH_TOKEN="dummy-token" \
      GH_CALLS_LOG="$WORKDIR/gh-calls.log" \
      "$SCRIPT" "$@"
  )
}

# Default ruleset OBJECT for the #772 bypass-actor probe: a ruleset with NO
# bypass actors, i.e. one that genuinely constrains every identity. Exported
# so every stub invocation sees it; a test that needs bypass actors overrides
# it with its own prefix assignment.
FIXTURE_RULESET_OBJ=$(make_ruleset_object_fixture "[]")
export FIXTURE_RULESET_OBJ

# Default for the #772 classic-protection arm: enforce_admins ON, so a
# required context genuinely binds every merger. Tests override to "false" or
# unset it to exercise the unprovable/CI case.
FIXTURE_ADMIN_ENFORCE=true
export FIXTURE_ADMIN_ENFORCE

HEAD_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
OLD_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
BASE_SHA="cccccccccccccccccccccccccccccccccccccccc"
OLD_BASE_SHA="dddddddddddddddddddddddddddddddddddddddd"
DEPENDABOT='dependabot[bot]'
EXT_LABEL='[{"name":"needs-external-review"}]'

# ---------------------------------------------------------------------------
# Test 1: Dependabot, reviewer_gate disabled → exit 0, no reviews API call.
# ---------------------------------------------------------------------------
echo; echo "--- Test 1: Dependabot, gate disabled"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
: > "$WORKDIR/gh-calls.log"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS" \
    && ! grep -q "reviews" "$WORKDIR/gh-calls.log"; then
  pass "Dependabot + gate disabled → exit 0, no reviews fetch"
else
  fail "expected rc=0 + no reviews fetch; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 2: Dependabot, enabled, latest-state APPROVED on HEAD → exit 0.
# ---------------------------------------------------------------------------
echo; echo "--- Test 2: Dependabot, APPROVED on HEAD"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS" && echo "$OUT" | grep -q "nathanpayne-claude"; then
  pass "Dependabot + APPROVED on HEAD → exit 0"
else
  fail "expected rc=0 PASS with approver; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 3 (#427 repro): APPROVED only on a STALE sha (not HEAD) → exit 1.
# ---------------------------------------------------------------------------
echo; echo "--- Test 3: Dependabot, APPROVED only on stale sha (#427)"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg old "$OLD_SHA" '
  [{ user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$old, submitted_at:"2026-06-01T09:00:00Z" }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "Dependabot + stale-sha approval → exit 1 (HEAD-pinned)"
else
  fail "expected rc=1 BLOCKED; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 4: APPROVED then later CHANGES_REQUESTED on HEAD → exit 1.
# ---------------------------------------------------------------------------
echo; echo "--- Test 4: Dependabot, latest-state CHANGES_REQUESTED on HEAD"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [
    { user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" },
    { user:{login:"nathanpayne-claude"}, state:"CHANGES_REQUESTED", commit_id:$sha, submitted_at:"2026-06-01T11:00:00Z" }
  ]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "Dependabot + stale APPROVED behind CHANGES_REQUESTED → exit 1"
else
  fail "expected rc=1 BLOCKED; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 5: APPROVED on HEAD by a login NOT in available_reviewers → exit 1.
# ---------------------------------------------------------------------------
echo; echo "--- Test 5: Dependabot, APPROVED by non-reviewer login"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"some-random-collaborator"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "Dependabot + non-reviewer approval → exit 1"
else
  fail "expected rc=1 BLOCKED; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 5a–5d (#817): the reviewer allow-list is parsed by the shared
# scripts/lib/reviewers-helpers.sh reader, so every YAML spelling of a
# reviewer entry resolves to the same login. The reader this script used to
# carry was a single sed with a double-quote-only capture; on this same
# 4-entry fixture it returned two clean logins, one with its single quotes
# intact, and one whole raw line with its inline comment unparsed. Each
# mangled entry drops a real reviewer out of the fail-closed allow-list, so
# the APPROVED review below stops matching and the Dependabot gate BLOCKS a
# correctly-approved PR.
# ---------------------------------------------------------------------------
make_scratch_reviewers() {  # <reviewers_block_body>
  local reviewers=$1 dir
  dir=$(mktemp -d "$WORKDIR/scratch.XXXXXX")
  mkdir -p "$dir/.github"
  cat >"$dir/.github/review-policy.yml" <<EOF
author_identity: nathanjohnpayne
external_review_threshold: 300

available_reviewers:
$reviewers

codex:
  bot_login: "chatgpt-codex-connector[bot]"
  external_review_gate:
    enabled: false

dependabot:
  reviewer_gate:
    enabled: true
EOF
  echo "$dir"
}

# The four shapes from the #817 reproduction: unquoted, single-quoted,
# trailing inline comment, double-quoted and padded.
QUOTED_REVIEWERS='  - nathanpayne-claude
  - '"'"'nathanpayne-cursor'"'"'
  - nathanpayne-codex   # the codex identity
  - "nathanpayne-fixture"   '

for _rv in nathanpayne-claude nathanpayne-cursor nathanpayne-codex nathanpayne-fixture; do
  echo; echo "--- Test 5* (#817): allow-list entry '$_rv' survives its YAML spelling"
  SCRATCH=$(make_scratch_reviewers "$QUOTED_REVIEWERS")
  FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
  FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg who "$_rv" '
    [{ user:{login:$who}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
  ')")
  set +e
  OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
  RC=$?
  set -e
  if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS" && echo "$OUT" | grep -q "$_rv"; then
    pass "#817: quoted/commented/padded allow-list entry '$_rv' still matches its approval"
  else
    fail "#817: expected rc=0 PASS naming '$_rv'; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
  fi
done

# ---------------------------------------------------------------------------
# Test 5e (#817): the helper is a HARD dependency, not a soft one. An
# unreadable scripts/lib/reviewers-helpers.sh must abort with the config
# exit code rather than leaving read_available_reviewers undefined — an
# undefined reader would produce an empty allow-list, which on this path is
# the difference between "block" and "crash", but on the codex-review-check
# path is the fail-OPEN direction #453 exists to prevent.
# ---------------------------------------------------------------------------
echo; echo "--- Test 5e (#817): missing reviewers-helpers.sh → exit 2"
SANDBOX_SCRIPTS="$WORKDIR/no-lib/scripts"
mkdir -p "$SANDBOX_SCRIPTS/lib"
cp "$SCRIPT" "$SANDBOX_SCRIPTS/merge-clearance-gate.sh"
chmod +x "$SANDBOX_SCRIPTS/merge-clearance-gate.sh"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
set +e
OUT=$(cd "$SCRATCH" && PATH="$STUB_DIR:$PATH" GH_TOKEN="dummy-token" \
  GH_CALLS_LOG="$WORKDIR/gh-calls.log" FIXTURE_PR="$FIXTURE_PR" \
  "$SANDBOX_SCRIPTS/merge-clearance-gate.sh" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "reviewers-helpers missing"; then
  pass "#817: absent reviewers-helpers.sh → exit 2 with a naming error"
else
  fail "#817: expected rc=2 'reviewers-helpers missing'; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 5f–5i (#2874): dependabot_reviewer_identities is honoured on the
# Dependabot arm only. An approval from a listed identity clears a
# Dependabot PR; the general allow-list never includes it; a flow list,
# which the block reader cannot parse, exits 2 instead of looking absent.
# ---------------------------------------------------------------------------
make_scratch_dependabot_ids() {  # <dependabot_reviewer_identities line(s), verbatim>
  local dir
  dir=$(make_scratch true false)
  printf '\n%s\n' "$1" >>"$dir/.github/review-policy.yml"
  echo "$dir"
}
DEPS_APPROVAL=$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-deps"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')

echo; echo "--- Test 5f (#2874): Dependabot-only approver clears a Dependabot PR"
SCRATCH=$(make_scratch_dependabot_ids 'dependabot_reviewer_identities:
  - nathanpayne-deps')
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$DEPS_APPROVAL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS" && echo "$OUT" | grep -q "nathanpayne-deps"; then
  pass "#2874: listed Dependabot-only approver clears a Dependabot PR"
else
  fail "#2874: expected rc=0 PASS naming nathanpayne-deps; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

echo; echo "--- Test 5g (#2874): the same approval without the key still blocks"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$DEPS_APPROVAL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "#2874: an unlisted identity's approval does not clear a Dependabot PR"
else
  fail "#2874: expected rc=1 BLOCKED; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

echo; echo "--- Test 5h (#2874): flow-list dependabot_reviewer_identities → exit 2"
SCRATCH=$(make_scratch_dependabot_ids 'dependabot_reviewer_identities: [nathanpayne-deps]')
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$DEPS_APPROVAL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "dependabot_reviewer_identities"; then
  pass "#2874: unparseable dependabot_reviewer_identities → exit 2 naming the key"
else
  fail "#2874: expected rc=2 naming the key; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

echo; echo "--- Test 5i (#2874): the general allow-list never includes the Dependabot-only identity"
SCRATCH=$(make_scratch_dependabot_ids 'dependabot_reviewer_identities:
  - nathanpayne-deps')
HELPERS="$ROOT/scripts/lib/reviewers-helpers.sh"
POLICY_FILE="$SCRATCH/.github/review-policy.yml"
# shellcheck source=/dev/null
general=$( . "$HELPERS" && read_available_reviewers "$POLICY_FILE" )
# shellcheck source=/dev/null
lane=$( . "$HELPERS" && read_dependabot_approvers "$POLICY_FILE" )
# shellcheck source=/dev/null
if ! printf '%s\n' "$general" | grep -Fxq nathanpayne-deps \
   && ! ( . "$HELPERS" && login_is_available_reviewer nathanpayne-deps "$POLICY_FILE" ) \
   && printf '%s\n' "$lane" | grep -Fxq nathanpayne-deps \
   && printf '%s\n' "$lane" | grep -Fxq nathanpayne-claude; then
  pass "#2874: read_available_reviewers excludes it; read_dependabot_approvers is the union"
else
  fail "#2874: general='$(echo $general)' lane='$(echo $lane)'"
fi

# Test 5j/5k (#2874, Codex P1 on #2877): outside the Dependabot lane the
# Dependabot-only approver is a non-reviewer. Its standing approval blocks an
# ordinary PR (GitHub's native required-review count would otherwise accept
# it); the identical PR without that approval still passes.
echo; echo "--- Test 5j (#2874): Dependabot-only approval on an ordinary PR → BLOCKED"
SCRATCH=$(make_scratch_dependabot_ids 'dependabot_reviewer_identities:
  - nathanpayne-deps')
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
FIXTURE_REVIEWS=$(make_reviews_fixture "$DEPS_APPROVAL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED" && echo "$OUT" | grep -q "Dependabot-only approver"; then
  pass "#2874: a Dependabot-only approval blocks a non-Dependabot PR"
else
  fail "#2874: expected rc=1 BLOCKED naming the Dependabot-only approver; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

echo; echo "--- Test 5k (#2874): same ordinary PR, no such approval → PASS"
FIXTURE_REVIEWS=$(make_reviews_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "#2874: the deny check is inert without a Dependabot-only approval"
else
  fail "#2874: expected rc=0 PASS; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Test 5l (#2874, Codex P2 on #2877): an identity in BOTH lists keeps its
# general standing. With it as the last (here only) entry, filtering it out
# must not end the gate under set -e: the ordinary PR it approved passes.
echo; echo "--- Test 5l (#2874): overlapping identity keeps general standing, gate survives"
SCRATCH=$(make_scratch_dependabot_ids 'dependabot_reviewer_identities:
  - nathanpayne-claude')
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "#2874: an identity also in available_reviewers is filtered without ending the gate"
else
  fail "#2874: expected rc=0 PASS for an overlapping identity; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 6: External-review, gate disabled → exit 0.
# ---------------------------------------------------------------------------
echo; echo "--- Test 6: external-review, gate disabled"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "external-review + gate disabled → exit 0"
else
  fail "expected rc=0 PASS; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 7: External-review, enabled, delegate returns 0 → exit 0.
# ---------------------------------------------------------------------------
echo; echo "--- Test 7: external-review, delegate clears"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
FIXTURE_REVIEWS=$(make_reviews_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_REQUIRE_HEAD_PIN=1 \
      CODEX_STUB_STDOUT='same-agent + Codex HEAD-anchored verdict cleared; no reviewer-identity APPROVED' \
      CODEX_STUB_RC=0 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "external-review + delegate rc=0 → exit 0"
else
  fail "expected rc=0 PASS; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi
# The delegate can legitimately clear without a formal reviewer approval
# (#923). Assert only on the gate summary: delegate diagnostics may name the
# absence of APPROVED, and must remain free to explain their own branch.
SUMMARY_LINE=$(grep '^Merge clearance:' <<<"$OUT" || true)
if [ "$RC" = 0 ] && [[ "$SUMMARY_LINE" == "Merge clearance: PASS — external review cleared on HEAD $HEAD_SHA (needs-external-review label present"* ]]; then
  pass "#923: successful external summary retains the head and applicability reason"
else
  fail "#923: successful external summary lost head/reason: $SUMMARY_LINE"
fi
if [ "$RC" = 0 ] && [ "$(jq 'length' "$FIXTURE_REVIEWS")" = 0 ] && [[ "$SUMMARY_LINE" != *APPROVED* ]]; then
  pass "#923: successful Codex-only delegation does not claim a formal approval"
else
  fail "#923: successful Codex-only summary claims a formal approval: $SUMMARY_LINE"
fi

# ---------------------------------------------------------------------------
# Test 8 (#428 repro): delegate returns 1 (not cleared on HEAD) → exit 1.
# ---------------------------------------------------------------------------
echo; echo "--- Test 8: external-review, delegate blocks (#428)"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_EXPECT_EVIDENCE=1 \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "external-review + delegate rc=1 → exit 1"
else
  fail "expected rc=1 BLOCKED; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 9: delegate returns 3 (infra) → mapped to exit 2.
# ---------------------------------------------------------------------------
echo; echo "--- Test 9: external-review, delegate infra error"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=3 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -qi "rc=3"; then
  pass "external-review + delegate rc=3 → exit 2 (infra)"
else
  fail "expected rc=2; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 10: Dependabot precedence — dependabot author + needs-external-review
#          → judged by the Dependabot rule (no APPROVED on HEAD → exit 1),
#          NOT routed to the external delegate.
# ---------------------------------------------------------------------------
echo; echo "--- Test 10: Dependabot precedence over external label"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT" "$EXT_LABEL")
FIXTURE_REVIEWS=$(make_reviews_fixture '[]')
set +e
# If it wrongly took the external path, the delegate stub (rc=0) would
# clear it. Point the delegate at a stub that would PASS so a precedence
# bug surfaces as a wrong exit 0.
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=0 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED" && echo "$OUT" | grep -qi "Dependabot"; then
  pass "Dependabot + external label → judged by Dependabot rule → exit 1"
else
  fail "expected rc=1 via Dependabot rule; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 10a–10h: Dependabot commit provenance. The Dependabot rule is earned by
# the COMMITS the PR would merge, not by its opener. A Dependabot-opened PR
# carrying any commit that is not Dependabot-authored, GitHub-committed and
# signature-verified is judged as an ORDINARY PR (external-review / Phase 4
# derivation); an unreadable commit list fails closed (exit 2).
# ---------------------------------------------------------------------------
make_commits_fixture() {  # <json_array_literal>
  local file="$WORKDIR/commits.$$.$RANDOM.json"
  echo "$1" >"$file"
  echo "$file"
}
# dep_commit <sha> [author] [committer] [verified]
dep_commit() {
  jq -nc --arg sha "$1" --arg a "${2:-dependabot[bot]}" --arg c "${3:-web-flow}" \
        --argjson v "${4:-true}" '
    { sha: $sha, author: { login: $a }, committer: { login: $c },
      commit: { verification: { verified: $v, reason: (if $v then "valid" else "unsigned" end) } } }'
}
APPROVED_ON_HEAD=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
OVER_THRESHOLD_FILES=$(make_files_fixture '[{"filename":"src/big.js","additions":400,"deletions":0}]')
UNDER_THRESHOLD_FILES=$(make_files_fixture '[{"filename":"package.json","additions":1,"deletions":1}]')

# provenance_case <label> <commits_json> <files_fixture> <codex_stub_rc> <expect_rc> <expect_grep> [gate_enabled]
provenance_case() {
  local label=$1 commits=$2 files=$3 codex_rc=$4 expect_rc=$5 expect=$6 dep_enabled=${7:-true}
  echo; echo "--- Test 10*: Dependabot provenance — $label"
  SCRATCH=$(make_scratch "$dep_enabled" true)
  FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
  : > "$WORKDIR/gh-calls.log"
  set +e
  OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$APPROVED_ON_HEAD" \
        FIXTURE_COMMITS="$(make_commits_fixture "$commits")" \
        FIXTURE_FILES="$files" \
        MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
        CODEX_STUB_RC="$codex_rc" \
        run_gate "$SCRATCH" 99 owner/repo 2>&1)
  RC=$?
  set -e
  if [ "$RC" = "$expect_rc" ] && echo "$OUT" | grep -qiE -- "$expect"; then
    pass "Dependabot provenance: $label → rc=$expect_rc"
  else
    fail "Dependabot provenance: $label expected rc=$expect_rc matching /$expect/; got rc=$RC"
    echo "$OUT" | sed 's/^/      /' >&2
  fi
}

# 10a — control: every commit is Dependabot's → Dependabot rule, approval clears.
provenance_case "all commits Dependabot-produced (control)" \
  "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA")]" \
  "$OVER_THRESHOLD_FILES" 1 0 "latest-state APPROVED review on HEAD"

# 10b — an extra commit by another author on top of the Dependabot commit, on
# an over-threshold diff: the reviewer approval that clears the Dependabot rule
# must NOT clear it; the external arm applies and its delegate (rc=1) blocks.
provenance_case "extra non-Dependabot commit + over threshold → external arm blocks" \
  "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA" someone-with-push someone-with-push false)]" \
  "$OVER_THRESHOLD_FILES" 1 1 "BLOCKED"

# 10c — the same extra commit on an UNDER-threshold diff is judged like any
# ordinary PR: not applicable, exit 0 (no Dependabot shortcut, no Phase 4).
provenance_case "extra non-Dependabot commit + under threshold → ordinary PR" \
  "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA" someone-with-push someone-with-push false)]" \
  "$UNDER_THRESHOLD_FILES" 1 0 "not applicable"

# 10d — the gate-disabled shortcut must not apply to a mixed PR either: with
# dependabot.reviewer_gate.enabled=false the ordinary derivation still runs.
provenance_case "extra commit + Dependabot gate disabled → still external arm" \
  "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA" someone-with-push someone-with-push false)]" \
  "$OVER_THRESHOLD_FILES" 1 1 "BLOCKED" false

# 10c2 — the SAME under-threshold mixed PR while a native auto-merge request
# armed for an earlier (Dependabot-only) head still stands: BLOCK, because the
# withdrawing workflow job is not ordered before this gate.
echo; echo "--- Test 10*: Dependabot provenance — mixed + auto-merge still armed → blocked"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
jq '.auto_merge = {merge_method:"squash", enabled_by:{login:"nathanjohnpayne"}}' "$FIXTURE_PR" >"$FIXTURE_PR.armed"
MIXED_ARMED_COMMITS=$(make_commits_fixture "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA" someone-with-push someone-with-push false)]")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR.armed" FIXTURE_REVIEWS="$APPROVED_ON_HEAD" FIXTURE_COMMITS="$MIXED_ARMED_COMMITS" \
      FIXTURE_FILES="$UNDER_THRESHOLD_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
QOUT=$(FIXTURE_PR="$FIXTURE_PR.armed" FIXTURE_COMMITS="$MIXED_ARMED_COMMITS" FIXTURE_FILES="$UNDER_THRESHOLD_FILES" \
      run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
QRC=$?
jq 'del(.auto_merge)' "$FIXTURE_PR" >"$FIXTURE_PR.noam"
OUT_NOAM=$(FIXTURE_PR="$FIXTURE_PR.noam" FIXTURE_REVIEWS="$APPROVED_ON_HEAD" FIXTURE_COMMITS="$MIXED_ARMED_COMMITS" \
      FIXTURE_FILES="$UNDER_THRESHOLD_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC_NOAM=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "still carries a native auto-merge request" \
   && [ "$QRC" = 0 ] && [ "$QOUT" = "false" ] \
   && [ "$RC_NOAM" = 2 ]; then
  pass "Dependabot provenance: mixed + armed auto-merge blocks the full gate; query mode keeps ordinary derivation; unreadable auto-merge state → exit 2"
else
  fail "mixed + armed expected rc=1 block, query false/0, missing auto_merge rc=2; got rc=$RC q=$QRC/$QOUT noam=$RC_NOAM"
  echo "$OUT" | sed 's/^/      /' >&2
fi

# 10e — Dependabot-authored but committed by someone else (e.g. an amended or
# rebased commit keeping the author) is not Dependabot-produced.
provenance_case "Dependabot author, foreign committer → ordinary PR" \
  "[$(dep_commit "$HEAD_SHA" 'dependabot[bot]' someone-with-push true)]" \
  "$OVER_THRESHOLD_FILES" 1 1 "committer=someone-with-push"

# 10f — Dependabot author + GitHub committer but an unverified signature.
provenance_case "unverified signature → ordinary PR" \
  "[$(dep_commit "$HEAD_SHA" 'dependabot[bot]' web-flow false)]" \
  "$OVER_THRESHOLD_FILES" 1 1 "signature=unsigned"

# 10g — the listed commits do not include the PR head (the branch moved under
# the read): no verdict, fail closed.
provenance_case "head not among listed commits → exit 2" \
  "[$(dep_commit "$OLD_SHA")]" \
  "$OVER_THRESHOLD_FILES" 0 2 "is not among the listed commits"

# 10h — 250 commits is the endpoint's ceiling: cannot enumerate → not trusted.
BIG_COMMITS=$(jq -nc --arg head "$HEAD_SHA" '
  [ range(0; 249) as $i
    | { sha: ("f" * 30 + ($i | tostring | ("0" * (10 - length)) + .)),
        author: { login: "dependabot[bot]" }, committer: { login: "web-flow" },
        commit: { verification: { verified: true } } } ]
  + [ { sha: $head, author: { login: "dependabot[bot]" }, committer: { login: "web-flow" },
        commit: { verification: { verified: true } } } ]')
provenance_case "250-commit ceiling → ordinary PR" \
  "$BIG_COMMITS" "$OVER_THRESHOLD_FILES" 1 1 "stops at 250"

# 10i — unreadable commit list fails closed (exit 2), never a lane choice.
echo; echo "--- Test 10*: Dependabot provenance — commits read failure → exit 2"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$APPROVED_ON_HEAD" FIXTURE_COMMITS_FAIL=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "could not verify Dependabot commit provenance"; then
  pass "Dependabot provenance: unreadable commits → exit 2"
else
  fail "Dependabot provenance: unreadable commits expected rc=2; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# 10j — a non-Dependabot PR never pays for the commits read.
echo; echo "--- Test 10*: Dependabot provenance — ordinary author makes no commits read"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
: > "$WORKDIR/gh-calls.log"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$UNDER_THRESHOLD_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && ! grep -q "/commits" "$WORKDIR/gh-calls.log"; then
  pass "Dependabot provenance: non-Dependabot author → no commits read"
else
  fail "Dependabot provenance: non-Dependabot author expected rc=0 and no commits read; got rc=$RC"
  echo "$OUT" | sed 's/^/      /' >&2
fi

# 10k — the helper is a hard dependency.
echo; echo "--- Test 10*: missing dependabot-commit-provenance.sh → exit 2"
SANDBOX2="$WORKDIR/no-prov-lib/scripts"
mkdir -p "$SANDBOX2/lib"
cp "$SCRIPT" "$SANDBOX2/merge-clearance-gate.sh"
chmod +x "$SANDBOX2/merge-clearance-gate.sh"
for _lib in reviewers-helpers.sh blocking-labels.sh gh-api-array.sh; do
  cp "$ROOT/scripts/lib/$_lib" "$SANDBOX2/lib/$_lib"
done
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
set +e
OUT=$(cd "$SCRATCH" && PATH="$STUB_DIR:$PATH" GH_TOKEN="dummy-token" \
  GH_CALLS_LOG="$WORKDIR/gh-calls.log" FIXTURE_PR="$FIXTURE_PR" \
  "$SANDBOX2/merge-clearance-gate.sh" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "dependabot-commit-provenance helper missing"; then
  pass "absent dependabot-commit-provenance.sh → exit 2 with a naming error"
else
  fail "expected rc=2 'dependabot-commit-provenance helper missing'; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 11: neither Dependabot nor external-review → exit 0 (not applicable).
# ---------------------------------------------------------------------------
echo; echo "--- Test 11: normal under-threshold PR → not applicable"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":3,"deletions":1}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -qi "not applicable"; then
  pass "normal PR → exit 0 (not applicable)"
else
  fail "expected rc=0 not-applicable; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# #1277: human-controlled holds apply before every full-gate class dispatch.
# The disabled knobs and propagation exemption must not turn a hold green.
for hold_label in human-hold needs-human-review policy-violation; do
  for hold_lane in ordinary disabled dependabot propagation; do
    SCRATCH=$(make_scratch true true)
    hold_author=nathanjohnpayne
    FIXTURE_COMMENTS=$(make_comments_fixture '[]')
    FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":3,"deletions":1}]')
    case "$hold_lane" in
      disabled) SCRATCH=$(make_scratch false false) ;;
      dependabot) hold_author="$DEPENDABOT"; SCRATCH=$(make_scratch false false) ;;
      propagation)
        FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":400,"deletions":50}]')
        FIXTURE_COMMENTS=$(make_comments_fixture "[{\"user\":{\"login\":\"github-actions[bot]\"},\"body\":\"<!-- mergepath-propagation-lane:v2 verified-head=$HEAD_SHA verified-base=$BASE_SHA -->\"}]") ;;
    esac
    FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$hold_author" "[{\"name\":\"$hold_label\"}]")
    set +e
    OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
    RC=$?
    set -e
    if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED.*$hold_label"; then
      pass "#1277: $hold_label blocks $hold_lane lane"
    else
      fail "#1277: $hold_label/$hold_lane expected block/1; got rc=$RC: $OUT"
    fi
  done
done

# These queries describe external-review applicability/coverage, not permission
# to merge. Pin a baseline-true answer first, then prove each human hold leaves
# that answer unchanged. An under-threshold fixture would make false pass even
# if the query accidentally treated a hold as an applicability exemption.
SCRATCH=$(make_scratch true true)
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_PROTECTION=$(make_protection_fixture '[]')
for hold_query in --derive-external-requiredness --derive-phase-4-requiredness --derive-rate-limit-protection; do
  for hold_label in baseline human-hold needs-human-review policy-violation; do
    if [ "$hold_label" = baseline ]; then
      hold_labels='[]'
    else
      hold_labels="[{\"name\":\"$hold_label\"}]"
    fi
    FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" nathanjohnpayne "$hold_labels")
    if [ "$hold_query" = --derive-rate-limit-protection ]; then
      set +e
      OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
        FIXTURE_PROTECTION="$FIXTURE_PROTECTION" \
        MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
        CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=0 \
        run_gate "$SCRATCH" "$hold_query" 99 owner/repo 2>/dev/null)
      RC=$?
      set -e
    else
      set +e
      OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
        run_gate "$SCRATCH" "$hold_query" 99 owner/repo 2>/dev/null)
      RC=$?
      set -e
    fi
    if [ "$RC" = 0 ] && [ "$OUT" = true ]; then
      pass "#1418: $hold_query remains true with $hold_label"
    else
      fail "#1418: $hold_query with $hold_label expected true/0; got '$OUT'/$RC"
    fi
  done
done

# Restore the ordinary under-threshold context used by the following exact-
# label control; the positive fixtures above intentionally cross threshold.
SCRATCH=$(make_scratch true true)
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":3,"deletions":1}]')

# Exact-label control: issue-triage labels and similar names are not holds.
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" nathanjohnpayne '[{"name":"decision-needed"},{"name":"human-hold-extra"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ]; then
  pass "#1277: unrelated labels preserve ordinary clearance"
else
  fail "#1277: unrelated labels expected pass/0; got $RC: $OUT"
fi

# Test 11e (#763 Codex P1): NON-DEFAULT base whose policy ENABLES the external
# gate, while the default-branch policy DISABLES it. Parsing the switch from
# the default-branch checkout made the whole external arm vacuous, so the
# required check passed a PR the base policy requires it to gate — the
# non-default-base bypass. The gate must read the switch (and the threshold)
# from the PR BASE policy and therefore delegate.
# ---------------------------------------------------------------------------
echo; echo "--- Test 11e: non-default base enables the gate the default branch disables (#763)"
SCRATCH=$(make_scratch true false)          # default-branch policy: gate OFF
BASE_POLICY="$WORKDIR/base-policy-on.yml"
cat >"$BASE_POLICY" <<'YAML'
external_review_threshold: 1
external_review_paths:
  - ".github/**"
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
codex:
  bot_login: "chatgpt-codex-connector[bot]"
  external_review_gate:
    enabled: true
dependabot:
  reviewer_gate:
    enabled: false
YAML
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]' release/1.x main)
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/app.ts","additions":5,"deletions":1}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      FIXTURE_BASE_POLICY="$BASE_POLICY" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -qi "external review applies"; then
  pass "non-default base policy enables the gate the default branch disables (#763)"
else
  fail "expected rc=1 via base-policy gate-enable; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 11f (#763): a PR onto the DEFAULT branch must not consult the contents
# API at all — the base policy IS the checked-out default-branch policy. This
# pins the scoping that keeps a new contents-API dependency off the path every
# consumer PR takes.
# ---------------------------------------------------------------------------
echo; echo "--- Test 11f: default-base PR does not fetch the base policy (#763)"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]' main main)
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":3,"deletions":1}]')
: > "$WORKDIR/gh-calls.log"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && ! grep -q "contents/" "$WORKDIR/gh-calls.log"; then
  pass "default-base PR skips the base-policy contents fetch entirely (#763)"
else
  fail "expected rc=0 with no contents API call; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 11b (#429 Codex P1): NO needs-external-review label, but the PR is
# intrinsically OVER THRESHOLD. The gate must DERIVE applicability (not
# trust the label) and delegate — so a delegate that blocks → exit 1. This
# is the stale-label race regression net: a label-only check would have
# fallen through to "not applicable" green here.
# ---------------------------------------------------------------------------
echo; echo "--- Test 11b: no label + over-threshold → derives applicability (#429)"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/big.ts","additions":250,"deletions":120}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED" && echo "$OUT" | grep -qi "lines changed"; then
  pass "no label + over-threshold → external arm derived → delegate blocks → exit 1"
else
  fail "expected rc=1 BLOCKED via derived threshold; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 11c: NO label, UNDER threshold, but touches a protected path
# (.github/**) → external arm applies via paths → delegate blocks → exit 1.
# ---------------------------------------------------------------------------
echo; echo "--- Test 11c: no label + protected path → derives applicability"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":4,"deletions":0}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED" && echo "$OUT" | grep -qi "protected paths"; then
  pass "no label + protected path → external arm derived → delegate blocks → exit 1"
else
  fail "expected rc=1 BLOCKED via protected paths; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 11d: external gate DISABLED + over-threshold no-label → exit 0
# (knob off short-circuits the whole arm; never reaches the delegate).
# ---------------------------------------------------------------------------
echo; echo "--- Test 11d: external gate disabled + over-threshold → not applicable"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/big.ts","additions":250,"deletions":120}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -qi "not applicable"; then
  pass "external gate disabled → over-threshold no-label still exit 0"
else
  fail "expected rc=0 not-applicable; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 12: malformed PR_NUMBER → exit 2.
# ---------------------------------------------------------------------------
echo; echo "--- Test 12: malformed PR_NUMBER"
SCRATCH=$(make_scratch true true)
set +e
OUT=$(run_gate "$SCRATCH" "not-a-number" owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -qi "PR_NUMBER must be an integer"; then
  pass "malformed PR_NUMBER → exit 2"
else
  fail "expected rc=2; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 13: missing GH_TOKEN → exit 2.
# ---------------------------------------------------------------------------
echo; echo "--- Test 13: missing GH_TOKEN"
SCRATCH=$(make_scratch true true)
set +e
OUT=$(cd "$SCRATCH" && env -u GH_TOKEN -u GITHUB_TOKEN PATH="$STUB_DIR:$PATH" "$SCRIPT" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "GH_TOKEN is required"; then
  pass "missing GH_TOKEN → exit 2"
else
  fail "expected rc=2; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 14: env-only PR_NUMBER + REPO → same behavior as positional.
# ---------------------------------------------------------------------------
echo; echo "--- Test 14: env-only PR_NUMBER + REPO"
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-codex"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
set +e
OUT=$(
  cd "$SCRATCH" && \
    PATH="$STUB_DIR:$PATH" \
    GH_TOKEN="dummy-token" \
    PR_NUMBER=99 REPO=owner/repo \
    FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" \
    "$SCRIPT" 2>&1
)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "env-only PR_NUMBER + REPO → exit 0"
else
  fail "expected rc=0 PASS; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 15 (CodeRabbit ⚠️ #429): external_review_threshold ABSENT from config
# → defaults to 300 without crashing under set -euo pipefail. A small PR
# stays "not applicable" (exit 0); the grep|awk no-match must not abort.
# ---------------------------------------------------------------------------
echo; echo "--- Test 15: threshold key absent → default 300, no crash"
SCRATCH=$(mktemp -d "$WORKDIR/scratch.XXXXXX"); mkdir -p "$SCRATCH/.github"
cat >"$SCRATCH/.github/review-policy.yml" <<EOF
external_review_paths:
  - ".github/**"
available_reviewers:
  - nathanpayne-claude
codex:
  external_review_gate:
    enabled: true
dependabot:
  reviewer_gate:
    enabled: false
EOF
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":10,"deletions":2}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -qi "not applicable"; then
  pass "threshold absent → default 300 applied, small PR not applicable (no crash)"
else
  fail "expected rc=0 not-applicable; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 16 (CodeRabbit ⚠️ Major #429): protected-paths matcher UNAVAILABLE →
# the gate must FAIL CLOSED (require external review), not skip to
# threshold-only. Point the helper dir at an empty location; an
# under-threshold PR must then still delegate (→ delegate blocks → exit 1).
# ---------------------------------------------------------------------------
echo; echo "--- Test 16: missing protected-paths helpers → fail closed"
SCRATCH=$(make_scratch false true)
EMPTY_WF=$(mktemp -d "$WORKDIR/emptywf.XXXXXX")
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":5,"deletions":1}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_WORKFLOW_DIR="$EMPTY_WF" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED" && echo "$OUT" | grep -qi "failing closed"; then
  pass "missing matcher → fail closed → external arm applies → delegate blocks → exit 1"
else
  fail "expected rc=1 BLOCKED via fail-closed; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 16b (#768 Codex P1): a MISSING policy resolver must fail CLOSED when the
# PR targets a NON-DEFAULT base. Test 16 covers the mirror case — on a default
# base the same absence is provably a no-op (the checked-out config already IS
# the governing policy) and must NOT hard-fail, or a mid-sync consumer becomes
# a red required check. The two together pin the asymmetry.
# ---------------------------------------------------------------------------
echo; echo "--- Test 16b: missing resolver + non-default base -> fail closed (#768)"
SCRATCH=$(make_scratch true true)
EMPTY_WF_16B=$(mktemp -d "$WORKDIR/emptywf16b.XXXXXX")
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]' release/1.x main)
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/app.ts","additions":5,"deletions":1}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_WORKFLOW_DIR="$EMPTY_WF_16B" \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "refusing to evaluate it against the default-branch policy"; then
  pass "missing resolver + non-default base -> exit 2 (no silent policy downgrade)"
else
  fail "expected rc=2 fail-closed; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi


# ---------------------------------------------------------------------------
# Test 16c (#768 CodeRabbit Major): missing resolver + UNDETERMINABLE base must
# also fail closed. Test 16b covers a known non-default base; this covers the
# case where the base cannot be established at all. Degrading there is an
# assumption, not proof — the same "unknown is not proof" rule the resolver
# applies.
# ---------------------------------------------------------------------------
echo; echo "--- Test 16c: missing resolver + undeterminable base -> fail closed (#768)"
SCRATCH=$(make_scratch true true)
EMPTY_WF_16C=$(mktemp -d "$WORKDIR/emptywf16c.XXXXXX")
FIXTURE_PR_16C="$WORKDIR/pr-nobase.json"
jq -n --arg sha "$HEAD_SHA" '{number:99, head:{sha:$sha}, user:{login:"nathanjohnpayne"}, labels:[]}' >"$FIXTURE_PR_16C"
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/app.ts","additions":5,"deletions":1}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR_16C" FIXTURE_FILES="$FIXTURE_FILES" \
      MERGE_CLEARANCE_WORKFLOW_DIR="$EMPTY_WF_16C" \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && echo "$OUT" | grep -q "not provably against the default branch"; then
  pass "missing resolver + undeterminable base -> exit 2 (unknown is not proof)"
else
  fail "expected rc=2 fail-closed; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi


# ---------------------------------------------------------------------------
# Test 17 (#429): verified propagation PR — over-threshold, NO
# needs-external-review label, with a github-actions[bot] lane marker scoped
# to the CURRENT head → EXEMPT (not applicable), must NOT delegate.
# ---------------------------------------------------------------------------
echo; echo "--- Test 17: verified propagation lane (fresh byte proof) → exempt"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":400,"deletions":50}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$HEAD_SHA" --arg b "$BASE_SHA" '
  [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $h + " verified-base=" + $b + " -->\nverified faithful mirror ✅")}]')")
set +e
OUT=$(FIXTURE_LIVE_PROPAGATION_RC=0 FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -qi "not applicable"; then
  pass "verified propagation lane (fresh byte verification) → exempt (exit 0, no delegate)"
else
  fail "expected rc=0 not-applicable (exempt); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 17b (#429 Codex round-3 P1 / nathanpayne-codex CHANGES_REQUESTED): a
# STALE lane marker — bot-authored but scoped to an OLD head — must NOT exempt
# a diverged current head. This is the head-pinning regression: an unscoped
# "was-ever-a-mirror" marker would have false-exempted here. Over-threshold +
# stale marker → still requires external → delegate blocks.
# ---------------------------------------------------------------------------
echo; echo "--- Test 17b: STALE bot marker (old head) + diverged head → NOT exempt"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":400,"deletions":50}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg old "$OLD_SHA" --arg b "$BASE_SHA" '
  [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $old + " verified-base=" + $b + " -->\nverified faithful mirror ✅")}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "stale marker (old head) → NOT exempt → delegate blocks → exit 1 (head-pinned)"
else
  fail "expected rc=1 BLOCKED (stale marker ignored); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Same head with a marker bound to the former base must not exempt a retarget.
echo; echo "--- Test 17c: same-head marker for old base after retarget → NOT exempt"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":400,"deletions":50}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$HEAD_SHA" --arg old "$OLD_BASE_SHA" '
  [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $h + " verified-base=" + $old + " -->")}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "same-head marker for old base → NOT exempt → delegate blocks"
else
  fail "wrong-base marker unexpectedly exempted the retarget; got rc=$RC: $OUT"
fi

# Legacy head-only markers cannot prove a base and grant no v2 exemption.
echo; echo "--- Test 17d: legacy head-only marker → NOT exempt"
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$HEAD_SHA" '
  [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane verified-head=" + $h + " -->")}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "legacy head-only marker → NOT exempt → delegate blocks"
else
  fail "legacy marker unexpectedly granted the v2 exemption; got rc=$RC: $OUT"
fi

# A bot-authored marker with extra material inside the machine envelope is not
# the exact v2 pair marker.
echo; echo "--- Test 17e: malformed v2 marker → NOT exempt"
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$HEAD_SHA" --arg b "$BASE_SHA" '
  [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $h + " verified-base=" + $b + " malformed -->")}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "malformed v2 marker → NOT exempt → delegate blocks"
else
  fail "malformed marker unexpectedly granted the v2 exemption; got rc=$RC: $OUT"
fi

# ---------------------------------------------------------------------------
# Test 18: SPOOFED lane marker — current-head marker but authored by a NON-bot
# login → must NOT exempt (a PR author can't forge github-actions[bot]).
# Over-threshold + spoofed marker → still requires external → delegate blocks.
# ---------------------------------------------------------------------------
echo; echo "--- Test 18: spoofed (non-bot) lane marker → NOT exempt"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/big.ts","additions":250,"deletions":120}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$HEAD_SHA" --arg b "$BASE_SHA" '
  [{user:{login:"nathanjohnpayne"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $h + " verified-base=" + $b + " --> nice try")}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
      CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 1 ] && echo "$OUT" | grep -q "BLOCKED"; then
  pass "spoofed non-bot marker → NOT exempt → delegate blocks → exit 1"
else
  fail "expected rc=1 BLOCKED (spoof ignored); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 19 (#536): a SINGLE-QUOTED boolean — `enabled: 'true'` — must be
# parsed as the bare `true`, not the literal `'true'` that trips the
# true|false validator (exit 2). Before the nested_field quote-strip fix,
# this aborted with rc=2; now it reads `true` and the gate evaluates
# normally (APPROVED on HEAD → exit 0 PASS).
# ---------------------------------------------------------------------------
echo; echo "--- Test 19: single-quoted enabled: 'true' parses (no validator trip) (#536)"
SCRATCH=$(mktemp -d "$WORKDIR/scratch.XXXXXX"); mkdir -p "$SCRATCH/.github"
cat >"$SCRATCH/.github/review-policy.yml" <<EOF
external_review_threshold: 300
external_review_paths:
  - ".github/**"

available_reviewers:
  - nathanpayne-claude

codex:
  external_review_gate:
    enabled: 'false'

dependabot:
  reviewer_gate:
    enabled: 'true'
EOF
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" '
  [{ user:{login:"nathanpayne-claude"}, state:"APPROVED", commit_id:$sha, submitted_at:"2026-06-01T10:00:00Z" }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 0 ] && echo "$OUT" | grep -q "PASS"; then
  pass "single-quoted enabled: 'true' parsed as true → gate evaluates (exit 0)"
else
  fail "expected rc=0 PASS (single-quote stripped); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 20 (#533): the check_merge_clearance_gate workflow-shape pre-flight
# must require the required-check name to be a JOB name, not just any
# indented name:. A step-level `name: Merge clearance gate` under a
# differently-named job MUST fail the check — otherwise a coincidentally
# named step could satisfy the branch-protection required-check contract
# while the actual job name silently drifted and de-wired the gate.
#
# These point the check's WORKFLOW at a fixture via MERGE_CLEARANCE_WORKFLOW.
# A failing workflow-shape pre-flight exits 1 BEFORE the check runs its
# fixture test suite, so this stays cheap (no recursion into this file).
# ---------------------------------------------------------------------------
# Re-entrancy guard: Case C below invokes check_merge_clearance_gate, which
# (on a clean pre-flight) runs THIS test file as its fixture suite. Skip the
# Test 20 block in that nested run to avoid infinite recursion — the nested
# run still exercises Tests 1-18.
if [ -z "${MCG_SKIP_FIX3_SELFTEST:-}" ]; then
echo; echo "--- Test 20: check_merge_clearance_gate job-name scope (#533)"
CHECK_BIN="$ROOT/scripts/ci/check_merge_clearance_gate"

# A minimal workflow that is otherwise shape-valid (all required triggers, a
# schedule cron, AND the #658 repository_dispatch trigger + dispatch-recheck
# job) so ONLY the job-name assertion is under test. Each Case appends the job
# under test after this header.
write_wf_header() {
  cat <<'WF'
name: Merge Clearance Gate
on:
  pull_request:
    types: [opened, synchronize]
  pull_request_review:
    types: [submitted]
  pull_request_review_comment:
    types: [created]
  repository_dispatch:
    types: [merge-clearance-recheck]
  issue_comment:
    types: [created, edited, deleted]
  schedule:
    - cron: "*/15 * * * *"
permissions:
  contents: read
jobs:
WF
  # The auxiliary producers come from the REAL workflow, not from a
  # hand-written stand-in (#849). Hand-maintained positive controls drifted
  # behind the check on five consecutive review rounds — each new assertion
  # left them non-compliant — and a control weaker than its subject accepts
  # workflows the real check rejects, which is a false pass in the direction
  # that hides regressions. Extracting them means the control cannot lag.
  mcg_real_job scheduled-sweep
  mcg_real_job dispatch-recheck
  # #2918: dispatch-recheck's auto-clear hand-off, pinned with it.
  mcg_real_job nominate-auto-clear
}

# Print one job block verbatim from the canonical workflow.
mcg_real_job() {  # <job-key>
  awk -v key="$1" '
    $0 ~ "^  " key ":[[:space:]]*$" { inblk = 1; print; next }
    inblk && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { exit }
    inblk { print }
  ' "$ROOT/.github/workflows/merge-clearance-gate.yml"
}

# The compliant event job, likewise taken from the canonical workflow.
write_wf_gate_job() {
  mcg_real_job merge-clearance-gate
}

# Case A (negative): the required name appears ONLY as a non-first step key
# (deeper indent, no leading dash) under a differently-named job. Must FAIL.
WF_STEP_NAME="$WORKDIR/wf-step-name.yml"
{
  write_wf_header
  cat <<'WF'
  some-other-job:
    name: A completely different job
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        name: Merge clearance gate
WF
} > "$WF_STEP_NAME"
set +e
OUT=$(MERGE_CLEARANCE_WORKFLOW="$WF_STEP_NAME" "$CHECK_BIN" 2>&1)
RC=$?
set -e
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "must define a JOB named"; then
  pass "step-level name: Merge clearance gate under a differently-named job → check FAILS (#533)"
else
  fail "expected check FAIL on step-level name (#533); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Case B (negative): job name DRIFTED, but a step is named like the required
# check. The drifted job + correctly-named step must still FAIL.
WF_DRIFT="$WORKDIR/wf-job-drift.yml"
{
  write_wf_header
  cat <<'WF'
  merge-clearance-gate:
    name: Merge clearance gate DRIFTED
    runs-on: ubuntu-latest
    steps:
      - name: Merge clearance gate
        run: echo step named like the required check
WF
} > "$WF_DRIFT"
set +e
OUT=$(MERGE_CLEARANCE_WORKFLOW="$WF_DRIFT" "$CHECK_BIN" 2>&1)
RC=$?
set -e
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "must define a JOB named"; then
  pass "drifted job name + correctly-named step → check FAILS (#533)"
else
  fail "expected check FAIL on drifted job name (#533); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Case C (positive control): a correctly-named JOB satisfies the job-name
# assertion. We only assert the job-name FAIL line was NOT emitted — we do
# not assert RC=0 here because the check also runs its own fixture suite,
# and a pre-existing unrelated failure there would couple this test to the
# state of unrelated fixtures (#556). The job-name assertion is structural;
# the RC of the nested fixture run is a separate concern.
WF_OK="$WORKDIR/wf-ok.yml"
{
  write_wf_header
  cat <<'WF'
  merge-clearance-gate:
    name: Merge clearance gate
    runs-on: ubuntu-latest
    steps:
      - name: Run gate
        run: echo ok
WF
} > "$WF_OK"
set +e
OUT=$(MCG_SKIP_FIX3_SELFTEST=1 MCG_PREFLIGHT_ONLY=1 MERGE_CLEARANCE_WORKFLOW="$WF_OK" "$CHECK_BIN" 2>&1)
RC=$?
set -e
if ! echo "$OUT" | grep -q "must define a JOB named" \
   && echo "$OUT" | grep -q "check_merge_clearance_gate:"; then
  pass "correctly-named JOB → job-name assertion passes (#533)"
else
  fail "expected job-name assertion to pass on a correct job name (#533); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 21 (#658): the check must require the repository_dispatch marker
# re-trigger + its dispatch wiring. The propagation-lane verified-head marker
# is a GITHUB_TOKEN issue comment (creates no workflow run), so the lane sends
# a merge-clearance-recheck repository_dispatch instead; without the trigger a
# verified sync PR rides a fail-closed spurious-red gate until the */15 sweep.
# The dispatch-recheck job must accept the merge-clearance-recheck type AND
# resolve the PR from github.event.client_payload.pr.
# ---------------------------------------------------------------------------
echo; echo "--- Test 21: check requires the repository_dispatch marker re-trigger (#658)"

# Case A (negative): repository_dispatch trigger absent → check FAILS.
WF_NO_RD="$WORKDIR/wf-no-repo-dispatch.yml"
cat > "$WF_NO_RD" <<'WF'
name: Merge Clearance Gate
on:
  pull_request:
    types: [opened, synchronize]
  pull_request_review:
    types: [submitted]
  pull_request_review_comment:
    types: [created]
  schedule:
    - cron: "*/15 * * * *"
permissions:
  contents: read
jobs:
  merge-clearance-gate:
    name: Merge clearance gate
    runs-on: ubuntu-latest
    steps:
      - name: Run gate
        run: echo ok
WF
set +e
OUT=$(MERGE_CLEARANCE_WORKFLOW="$WF_NO_RD" "$CHECK_BIN" 2>&1)
RC=$?
set -e
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "missing the repository_dispatch trigger"; then
  pass "workflow missing the repository_dispatch trigger → check FAILS (#658)"
else
  fail "expected check FAIL on missing repository_dispatch trigger (#658); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Case B (negative): repository_dispatch present but the dispatch wiring absent
# (no merge-clearance-recheck type / no client_payload.pr resolution) → the
# re-trigger silently degrades to the sweep, so the check FAILS.
WF_NO_WIRING="$WORKDIR/wf-no-dispatch-wiring.yml"
cat > "$WF_NO_WIRING" <<'WF'
name: Merge Clearance Gate
on:
  pull_request:
    types: [opened, synchronize]
  pull_request_review:
    types: [submitted]
  pull_request_review_comment:
    types: [created]
  repository_dispatch:
    types: [some-other-event]
  schedule:
    - cron: "*/15 * * * *"
permissions:
  contents: read
jobs:
  merge-clearance-gate:
    name: Merge clearance gate
    runs-on: ubuntu-latest
    steps:
      - name: Run gate
        run: echo ok
WF
set +e
OUT=$(MERGE_CLEARANCE_WORKFLOW="$WF_NO_WIRING" "$CHECK_BIN" 2>&1)
RC=$?
set -e
if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "not wired for the marker re-trigger"; then
  pass "repository_dispatch without the merge-clearance-recheck wiring → check FAILS (#658)"
else
  fail "expected check FAIL on unwired repository_dispatch (#658); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# Case B2/B3 (#2881, negative): the canonical header without the
# issue_comment trigger, or with one activity type dropped, FAILS: a new Codex
# request or an issue-comment-only Codex answer would otherwise wait for the
# scheduled sweep to move the required check.
for mcg_ic_case in absent no-deleted; do
  WF_IC="$WORKDIR/wf-ic-$mcg_ic_case.yml"
  { write_wf_header; write_wf_gate_job; } > "$WF_IC"
  if [ "$mcg_ic_case" = absent ]; then
    perl -0pi -e 's{^  issue_comment:\n    types: \[created, edited, deleted\]\n}{}m' "$WF_IC"
  else
    perl -0pi -e 's{^(  issue_comment:\n    types: )\[created, edited, deleted\]}{$1\[created, edited\]}m' "$WF_IC"
  fi
  if grep -q 'types: \[created, edited, deleted\]' "$WF_IC"; then
    fail "#2881 issue_comment case $mcg_ic_case: the mutation changed nothing"
    continue
  fi
  set +e
  OUT=$(MCG_SKIP_FIX3_SELFTEST=1 MCG_PREFLIGHT_ONLY=1 MERGE_CLEARANCE_WORKFLOW="$WF_IC" "$CHECK_BIN" 2>&1)
  RC=$?
  set -e
  if [ "$RC" -ne 0 ] && echo "$OUT" | grep -q "missing the issue_comment trigger"; then
    pass "issue_comment trigger $mcg_ic_case → check FAILS (#2881)"
  else
    fail "expected check FAIL on issue_comment trigger $mcg_ic_case (#2881); got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
  fi
done

# Case C (positive): the canonical header (repository_dispatch trigger +
# merge-clearance-recheck type + client_payload.pr wiring) plus a correctly-
# named job satisfies the #658 assertions — neither the missing-trigger nor the
# unwired FAIL line is emitted.
WF_RD_OK="$WORKDIR/wf-rd-ok.yml"
{
  write_wf_header
  write_wf_gate_job
} > "$WF_RD_OK"
set +e
OUT=$(MCG_SKIP_FIX3_SELFTEST=1 MCG_PREFLIGHT_ONLY=1 MERGE_CLEARANCE_WORKFLOW="$WF_RD_OK" "$CHECK_BIN" 2>&1)
RC=$?
set -e
# Assert the check RAN to completion AND its pre-flight PASSED. A pre-flight
# failure for ANY reason (the #658 assertions or otherwise) emits
# "FAIL (pre-flight)", so this catches a checker that fails for a different
# reason (CodeRabbit) — stronger than only checking the two #658 lines are
# absent. RC is deliberately NOT asserted: the check also runs the nested
# fixture suite, whose unrelated failures must not couple this positive control
# (#556, same rationale as the job-name Case C above).
if echo "$OUT" | grep -q "check_merge_clearance_gate:" \
   && ! echo "$OUT" | grep -q "FAIL (pre-flight)"; then
  pass "repository_dispatch trigger + merge-clearance-recheck wiring present → check pre-flight (incl. #658 assertions) passes"
else
  fail "expected the check pre-flight to pass on the wired header; got rc=$RC"; echo "$OUT" | sed 's/^/      /' >&2
fi

# ---------------------------------------------------------------------------
# Test 23 (#841): the two-phase Checks-API publish in the event-driven job.
#
# BEHAVIOURAL, not structural. The real `run:` bodies are extracted from the
# live workflow and executed against a stub `gh`, so these cases fail if the
# published shape stops matching what the workflow actually does — a grep for
# the POST would keep passing while the mapping underneath it rotted.
#
# Why the job publishes at all: a job-native completion cannot retire a
# Checks-API entry, so before #841 a stale synthetic FAILURE outlived ten
# job-native successes on an unchanged head and blocked the PR indefinitely.
# The event job now writes the same slot the sweep writes.
# ---------------------------------------------------------------------------
WF_841="$ROOT/.github/workflows/merge-clearance-gate.yml"
if [ -f "$WF_841" ]; then
  echo; echo "--- Test 23 (#841): two-phase Checks-API publish"
  # Every case below deliberately runs commands that are EXPECTED to fail
  # (a stub gh returning 1, a grep that must not match), and several are
  # written as `cmd && bad=...`, whose status is non-zero when cmd fails.
  # Under the suite's errexit that exits the whole run, so drop it for the
  # duration and restore it at the end of the block — the same idiom the
  # older cases in this file use around run_gate.
  set +e

  # Extract one step's run: body and dedent it. Body lines sit at 10 spaces;
  # the first non-blank line shallower than that ends the block.
  mcg_step_body() {  # <workflow> <step name>
    awk -v want="$2" '
      index($0, "- name: " want) { instep = 1; next }
      instep && !inrun && /^        run: \|/ { inrun = 1; next }
      inrun {
        if ($0 ~ /^[[:space:]]*$/) { print ""; next }
        if ($0 !~ /^          /) exit
        sub(/^          /, "")
        print
      }
    ' "$1"
  }

  P1_BODY="$(mcg_step_body "$WF_841" 'Open the required check_run (#841 phase 1)')"
  P2_BODY="$(mcg_step_body "$WF_841" 'Close the required check_run (#841 phase 2)')"
  RV_BODY="$(mcg_step_body "$WF_841" 'Report gate verdict')"

  T23="$(mktemp -d "${TMPDIR:-/tmp}/mcg841.XXXXXX")"
  mkdir -p "$T23/bin"
  # Stub gh: logs argv, behaviour driven by env.
  cat > "$T23/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
if [ "$1" = api ]; then
  case "$*" in
    *"-X POST"*)
      [ "${GH_POST_FAIL:-0}" = 1 ] && exit 1
      printf '%s\n' "${GH_POST_ID:-42}"; exit 0 ;;
    *"/commits/HEAD"*) printf '%s\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; exit 0 ;;
    *"-X PATCH"*)
      [ "${GH_PATCH_FAIL:-0}" = 1 ] && exit 1
      exit 0 ;;
  esac
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  [ "${GH_PRVIEW_FAIL:-0}" = 1 ] && exit 1
  printf '%s\n' "${GH_PRVIEW_SHA:-deadbeefdeadbeefdeadbeefdeadbeefdeadbeef}"; exit 0
fi
exit 0
STUB
  printf '#!/bin/sh\necho bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n' > "$T23/bin/git"
  chmod +x "$T23/bin/git"
  # No-op sleep: the retry loops would otherwise burn ~2 minutes of real time.
  printf '#!/bin/sh\nexit 0\n' > "$T23/bin/sleep"
  chmod +x "$T23/bin/gh" "$T23/bin/sleep"

  SHA1=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
  run23() {  # <body> ; env supplied by caller
    GH_LOG="$T23/gh.log" PATH="$T23/bin:$PATH" \
    GITHUB_OUTPUT="$T23/out.txt" RUNNER_TEMP="$T23" \
      bash -c "$1" 2>&1
  }
  reset23() { : > "$T23/gh.log"; : > "$T23/out.txt"; }

  bad=""
  # -- phase 1 -------------------------------------------------------------
  reset23
  OUT=$(REPO=o/r HEAD_SHA="$SHA1" IS_FORK=false CHECK_NAME="Merge clearance gate" \
        run23 "$P1_BODY"); RC=$?
  posts=$(grep -c -- "-X POST" "$T23/gh.log" || true)
  [ "$RC" = 0 ] || bad="$bad p1-ok-rc"
  [ "$posts" = 1 ] || bad="$bad p1-ok-postcount"
  grep -q "id=42" "$T23/out.txt" || bad="$bad p1-ok-id"
  grep -q "status=in_progress" "$T23/gh.log" || bad="$bad p1-ok-inprogress"
  grep -q "head_sha=$SHA1" "$T23/gh.log" || bad="$bad p1-ok-headsha"
  grep -q "name=Merge clearance gate" "$T23/gh.log" || bad="$bad p1-ok-name"

  reset23
  OUT=$(REPO=o/r HEAD_SHA="$SHA1" IS_FORK=true CHECK_NAME=X GH_POST_FAIL=1 \
        run23 "$P1_BODY"); RC=$?
  [ "$RC" = 0 ] || bad="$bad p1-fork-rc"
  printf '%s' "$OUT" | grep -q "::warning::" || bad="$bad p1-fork-warn"
  grep -q "^id=" "$T23/out.txt" && bad="$bad p1-fork-idleak"

  reset23
  OUT=$(REPO=o/r HEAD_SHA="$SHA1" IS_FORK=false PR_ACTOR=someone CHECK_NAME=X \
        GH_POST_FAIL=1 run23 "$P1_BODY"); RC=$?
  [ "$RC" = 1 ] || bad="$bad p1-samerepo-rc"
  printf '%s' "$OUT" | grep -q "::error::" || bad="$bad p1-samerepo-err"

  # Dependabot PRs are SAME-REPO (IS_FORK=false) but carry a read-only token.
  # Without this branch the publish fails every retry and fails the required
  # check on every Dependabot PR, which run weekly here (Codex P1 on #843).
  reset23
  OUT=$(REPO=o/r HEAD_SHA="$SHA1" IS_FORK=false PR_ACTOR="dependabot[bot]" \
        CHECK_NAME=X GH_POST_FAIL=1 run23 "$P1_BODY"); RC=$?
  [ "$RC" = 0 ] || bad="$bad p1-dependabot-rc"
  printf '%s' "$OUT" | grep -q "::warning::" || bad="$bad p1-dependabot-warn"

  # "dependabot[bot]" is a glob character class in a case arm, so a case-based
  # match would also accept "dependabott" and let a spoofable actor name take
  # the degrade path. Pin that it does not.
  reset23
  OUT=$(REPO=o/r HEAD_SHA="$SHA1" IS_FORK=false PR_ACTOR="dependabott" \
        CHECK_NAME=X GH_POST_FAIL=1 run23 "$P1_BODY"); RC=$?
  [ "$RC" = 1 ] || bad="$bad p1-dependabot-globtrap"

  reset23
  OUT=$(REPO=o/r HEAD_SHA="" IS_FORK=false CHECK_NAME=X run23 "$P1_BODY"); RC=$?
  [ "$RC" = 1 ] || bad="$bad p1-nohead-rc"
  [ -s "$T23/gh.log" ] && bad="$bad p1-nohead-posted"

  if [ -z "$bad" ]; then
    pass "#841 phase 1: opens an in_progress run on the PR head, tolerates a fork, and refuses to proceed when it cannot publish"
  else
    fail "#841 phase 1 wrong:$bad"
  fi

  # -- phase 2 -------------------------------------------------------------
  bad=""
  p2() {  # <rc> <verdict> ; extra env via caller prefix
    reset23
    printf 'gate said things\n' > "$T23/mcg-summary.txt"
    REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA1" RC="$1" VERDICT="$2" \
      run23 "$P2_BODY"
  }
  OUT=$(p2 0 pass); RC=$?
  grep -q -- "-X PATCH" "$T23/gh.log" || bad="$bad p2-pass-nopatch"
  grep -q "check-runs/42" "$T23/gh.log" || bad="$bad p2-pass-target"
  grep -q "conclusion=success" "$T23/gh.log" || bad="$bad p2-pass-conclusion"

  OUT=$(p2 1 blocked)
  grep -q "conclusion=failure" "$T23/gh.log" || bad="$bad p2-blocked"
  grep -q "infra/config" "$T23/gh.log" && bad="$bad p2-blocked-mislabelled"

  OUT=$(p2 0 absent)
  grep -q "conclusion=failure" "$T23/gh.log" || bad="$bad p2-absent"
  grep -q "rc=0 with no PASS verdict" "$T23/gh.log" || bad="$bad p2-absent-title"

  OUT=$(p2 7 absent)
  grep -q "infra/config error (rc=7)" "$T23/gh.log" || bad="$bad p2-rc7"

  # Head moved, and head unreadable: both must publish a red pinned to the
  # head we bound to, never a silent skip that leaves a stale green standing.
  reset23; printf 'x\n' > "$T23/mcg-summary.txt"
  OUT=$(REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA1" RC=0 VERDICT=pass \
        GH_PRVIEW_SHA=cafebabecafebabecafebabecafebabecafebabe run23 "$P2_BODY")
  grep -q "conclusion=failure" "$T23/gh.log" || bad="$bad p2-drift-conclusion"
  grep -q "head moved" "$T23/gh.log" || bad="$bad p2-drift-title"
  grep -q "check-runs/42" "$T23/gh.log" || bad="$bad p2-drift-target"

  reset23; printf 'x\n' > "$T23/mcg-summary.txt"
  OUT=$(REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA1" RC=0 VERDICT=pass \
        GH_PRVIEW_FAIL=1 run23 "$P2_BODY")
  grep -q "conclusion=failure" "$T23/gh.log" || bad="$bad p2-unreadable"

  reset23; printf 'x\n' > "$T23/mcg-summary.txt"
  OUT=$(REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA1" RC=0 VERDICT=pass \
        GH_PATCH_FAIL=1 run23 "$P2_BODY"); RC=$?
  patches=$(grep -c -- "-X PATCH" "$T23/gh.log" || true)
  [ "$RC" = 0 ] || bad="$bad p2-patchfail-rc"
  [ "$patches" = 3 ] || bad="$bad p2-patchfail-attempts($patches)"
  printf '%s' "$OUT" | grep -q "::warning::" || bad="$bad p2-patchfail-warn"

  if [ -z "$bad" ]; then
    pass "#841 phase 2: maps rc/verdict to a conclusion, publishes a red on head drift rather than skipping, and never fails the job"
  else
    fail "#841 phase 2 wrong:$bad"
  fi

  # -- native conclusion mapping is unchanged ------------------------------
  bad=""
  rv() { RC="$1" VERDICT="$2" run23 "$RV_BODY" >/dev/null 2>&1; }
  rv 0 pass   || bad="$bad rv-pass"
  rv 0 absent && bad="$bad rv-absent-should-fail"
  rv 1 blocked && bad="$bad rv-blocked-should-fail"
  rv 2 absent && bad="$bad rv-rc2-should-fail"
  if [ -z "$bad" ]; then
    pass "#841: the job's NATIVE conclusion mapping is unchanged apart from the rc-0-without-PASS sentinel"
  else
    fail "#841 native mapping changed:$bad"
  fi

  rm -rf "$T23"
  set -e
else
  echo "SKIP: Test 23 (#841) — merge-clearance-gate.yml absent"
fi


# ---------------------------------------------------------------------------
# Test 22 (#845): the two-phase Checks-API publish assertions must actually
# reject a workflow that lost the property they name.
#
# Each case appends a deliberately-broken variant of write_wf_gate_job to a
# shape-valid header and asserts the check FAILS. Case I is the positive
# control. Two of these are worth more than the rest:
#
#   B proves COMMENT STRIPPING. #843 documents this design in prose right next
#     to the code, so an unstripped grep matches the explanation after the
#     implementation is gone.
#   D proves BLOCK SCOPING. The header's sweep job POSTs under the same
#     CHECK_NAME, so a whole-file grep passes even with the event job's
#     publish deleted — which is exactly the pre-#843 workflow.
#
# Without B and D the other assertions are decorative: they would pass on the
# very shape they exist to reject.
# ---------------------------------------------------------------------------
echo; echo "--- Test 22 (#845): two-phase publish assertions reject each broken shape"

mcg22_run() {  # <fixture-path> -> echoes rc
  local out rc
  set +e
  out=$(MCG_SKIP_FIX3_SELFTEST=1 MCG_PREFLIGHT_ONLY=1 MERGE_CLEARANCE_WORKFLOW="$1" "$CHECK_BIN" 2>&1)
  rc=$?
  set -e
  printf '%s' "$out" > "$1.out"
  echo "$rc"
}

# The expected-message argument is what makes these cases mean anything. A
# broken fixture can fail the check for an unrelated reason — a mangled
# substitution, a tripped older assertion — and a bare rc!=0 assertion would
# call that a pass while proving nothing about the property under test.
mcg22_case() {  # <name> <perl-program-or-empty> <expect: fail|pass> [expected-FAIL-substring]
  local name="$1" prog="$2" expect="$3" want="${4:-}" f rc
  f="$WORKDIR/wf-22-$name.yml"
  { write_wf_header; write_wf_gate_job; } > "$f.raw"
  if [ -n "$prog" ]; then perl -0777 -pe "$prog" "$f.raw" > "$f"; else cp "$f.raw" "$f"; fi
  # A no-op substitution means the case is testing nothing.
  if [ -n "$prog" ] && cmp -s "$f.raw" "$f"; then
    fail "${MCG_TAG:-#845} case $name: the mutation changed nothing — anchor drifted"
    return
  fi
  rc=$(mcg22_run "$f")
  if [ "$expect" = pass ]; then
    if [ "$rc" -eq 0 ]; then
      pass "${MCG_TAG:-#845} case $name: positive control — a compliant job is accepted"
    else
      fail "${MCG_TAG:-#845} case $name: expected pass, got rc=$rc"
      sed 's/^/      /' "$f.out" | head -4 >&2
    fi
    return
  fi
  if [ "$rc" -eq 0 ]; then
    fail "${MCG_TAG:-#845} case $name: expected the check to reject this shape, got rc=0"
  elif [ -n "$want" ] && ! grep -qF -- "$want" "$f.out"; then
    fail "${MCG_TAG:-#845} case $name: rejected, but not for its own reason (wanted: $want)"
    grep '^FAIL' "$f.out" | sed 's/^/      /' | head -3 >&2
  else
    pass "${MCG_TAG:-#845} case $name: the check rejects it, naming the right cause"
  fi
}

# A — no POST at all.
mcg22_case A 's{(  merge-clearance-gate:.*?)gh api -X POST "repos/\$REPO/check-runs" \\}{$1true \\}s' fail "must open the required check_run"
# B — the POST survives only as a full-line comment.
mcg22_case B 's{^(\s*)id=\$\(gh api -X POST}{$1# id=\$(gh api -X POST}m' fail "must open the required check_run"
# C — no job-scoped checks: write.
mcg22_case C 's{^\s*checks: write\n}{}m' fail "checks: write"
# D — the event job loses its publish; the header sweep still POSTs.
mcg22_case D 's{  merge-clearance-gate:}{  merge-clearance-renamed:}' fail 'the #845'
# E — bound to the merge commit instead of the PR head.
mcg22_case E 's{HEAD_SHA: \$\{\{ github.event.pull_request.head.sha \}\}}{HEAD_SHA: head_sha="\$\{\{ github.sha \}\}"}' fail "must NOT bind to github.sha"
# F — opens the run but never closes it.
mcg22_case F 's{gh api -X PATCH "repos/\$REPO/check-runs/\$CHECK_ID"}{true}' fail "must close the check_run it opened"
# G — no verdict sentinel, so a query-mode rc 0 could publish green.
mcg22_case G 's{\*"Merge clearance: PASS"\*\)}{*"nope"*)}' fail "verdict sentinel"
# H — always() instead of !cancelled(): publishes on a cancelled run.
mcg22_case H 's{if: \$\{\{ !cancelled\(\) && steps.open.outputs.id != .. \}\}}{if: always()}' fail "guarded by !cancelled()"
# J — valid YAML that DISABLES the permission while an inline comment still
#     carries the string. Stripping only full-line comments accepts this
#     (Codex P2 on #849), which would have made every assertion bypassable by
#     leaving the old code behind a `#`.
mcg22_case J 's{^(\s*)checks: write}{$1checks: read # checks: write}m' fail 'checks: write'
# K — rebind phase 1 to the merge commit WITHOUT the one literal spelling the
#     first version of this assertion forbade. Phase 2's unchanged line kept
#     satisfying the positive grep, so the mutation slipped through (Codex P2).
mcg22_case K 's{HEAD_SHA: \$\{\{ github.event.pull_request.head.sha \}\}}{HEAD_SHA: \$\{\{ github.sha \}\}}' fail 'must NOT bind to github.sha'
# #3073 — the sweep's App outage commit status: the scope, the verdict file and
#     the call each stop both the block and the release when they go missing.
MCG_TAG='#3073' mcg22_case outage-scope 's{^(\s*)statuses: write}{$1statuses: read # statuses: write}m' fail 'App outage status wired'
MCG_TAG='#3073' mcg22_case outage-file 's{MERGEPATH_GATE_APP_VERDICT_FILE="\$app_verdict_file" }{}' fail 'App outage status wired'
MCG_TAG='#3073' mcg22_case outage-call 's{rcg_sync_outage_status "\$REPO"}{true "\$REPO"}' fail 'App outage status wired'
# L and M are the two halves of the same assertion, and they fail in OPPOSITE
# directions — which is why the producer check has to be a conjunction, per
# scope, rather than a count of either half.
# L — delete a producer's POST but keep its CHECK_NAME env. A name-count
#     assertion still sees three and passes (Codex P2 on #849).
mcg22_case L 's{(  scheduled-sweep:.*?)gh api -X POST "repos/\$REPO/check-runs"}{$1true #}s' fail 'must POST a check_run under CHECK_NAME'
# M — keep a POST but publish a DIFFERENT check name. A POST-count assertion
#     still sees three and passes, while that trigger path has stopped
#     refreshing this required context (CodeRabbit Major on #849).
mcg22_case M 's{(.*)-f name="\$CHECK_NAME"}{$1-f name="Some Other Check"}s' fail 'must POST a check_run under CHECK_NAME'
# I — positive control.
mcg22_case I '' pass

# #2918: dispatch-recheck nominates a PR whose green verdict a Codex comment
# published to auto-clear, through a separate contents: write job. Each case
# breaks one part of that hand-off and must be named as the cause. Every pin
# is structural, so the cases are gated on PyYAML like Test 24: the check
# soft-skips that layer without it.
if python3 -c "import yaml" >/dev/null 2>&1; then
MCG_TAG='#2918'
mcg22_case nominate-job-removed \
  's{\n  nominate-auto-clear:\n.*?(?=\n  [A-Za-z0-9_-]+:\n)}{}s' \
  fail "has no 'nominate-auto-clear' job mapping"
mcg22_case nominate-uses-step \
  's{^(      - name: Dispatch auto-clear evaluation\n)}{      - uses: actions/checkout\@v4\n$1}m' \
  fail 'must carry exactly one step'
mcg22_case nominate-wider-permissions \
  's{(  nominate-auto-clear:.*?\n      contents: write\n)}{$1      issues: write\n}s' \
  fail 'permissions are'
mcg22_case nominate-event-type-renamed \
  's{event_type=auto-clear-evaluate}{event_type=auto-clear-eval}' \
  fail 'auto-clear-blocking-labels.yml listens to'
mcg22_case nominate-pat \
  's{(  nominate-auto-clear:.*?GH_TOKEN: )\$\{\{ secrets.GITHUB_TOKEN \}\}}{$1\$\{\{ secrets.CI_ACTOR_TOKEN \}\}}s' \
  fail 'step env is'
mcg22_case nominate-unvalidated \
  's{\[\[ "\$AUTOCLEAR_PR" =~ \^\[1-9\]\[0-9\]\{0,9\}\$ \]\]}{[[ -n "\$AUTOCLEAR_PR" ]]}' \
  fail 'must validate AUTOCLEAR_PR'
mcg22_case nominate-red-verdict \
  's{ && \[ "\$conclusion" = success \]}{}' \
  fail 'dispatch-recheck must write'
mcg22_case nominate-label-unread \
  's{PR_LABELED: \$\{\{ github.event_name == .issue_comment. && contains\(github.event.issue.labels.\*.name, .needs-external-review.\) \}\}}{PR_LABELED: true}' \
  fail 'must bind PR_LABELED'
mcg22_case nominate-step-id-dropped \
  's{^        id: recheck\n}{}m' \
  fail "step's id is"
unset MCG_TAG
else
  echo; echo "SKIP: #2918 nomination cases — PyYAML unavailable (the check soft-skips them too)"
fi

# ---------------------------------------------------------------------------
# Test 24 (#850): the STRUCTURAL layer — assertions over the PARSED document.
#
# Position and eligibility have no text reformulation available: they are
# statements about which step comes FIRST and whether a job's if: can ever be
# true. Every case below breaks exactly ONE of them in a fixture derived from
# the canonical workflow (never hand-written — a hand-maintained control drifted
# behind the check on five consecutive rounds in #849, and a control weaker than
# its subject is a false pass in the direction that hides regressions) and
# asserts the check names THAT property rather than merely going red.
#
# Reuses the Test 22 harness verbatim, retagged: its no-op guard (a mutation
# that changed nothing means the anchor drifted) matters more here, because
# these anchors are step names and indents in a file that keeps being edited.
#
# Gated on PyYAML: the check soft-skips the structural layer without it (the
# scripts/ci/check_workflow_parsers posture), so there is nothing to test.
# ---------------------------------------------------------------------------
if python3 -c "import yaml" >/dev/null 2>&1; then
echo; echo "--- Test 24 (#850): structural assertions over the parsed workflow"
MCG_TAG='#850'

# a — phase 1 demoted below the checkout. Every string assertion still passes:
#     the POST and status=in_progress are present, just no longer first, so a
#     checkout failure now happens before anything retires the stale verdict.
mcg22_case a 's{(      - name: Open the required check_run.*?)(      - name: Checkout repo.*?)(      - name: Resolve PR number)}{$2$1$3}s' \
  fail '[#850 phase-1 position]'
# b — phase 1 made conditional. success() is TRUTHY on purpose: the property is
#     that phase 1 carries no step-level if: AT ALL, not that its if is falsy.
mcg22_case b 's{(      - name: Open the required check_run[^\n]*\n        id: open\n)        if: [^\n]*\n}{$1        if: success()\n}' \
  fail '[#850 phase-1 unconditional]'
# c — the sweep can never run. Trigger, CHECK_NAME, POST, permissions all
#     intact; only the parse sees that the job is unreachable.
mcg22_case c 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: false}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# d — #849 hole 1: phase 2 loses its own HEAD_SHA. A job-scoped grep for the
#     binding is satisfied by phase 1's.
mcg22_case d 's{(      - name: Close the required check_run.*?)^          HEAD_SHA: [^\n]*\n}{$1}sm' \
  fail '[#850 phase-2 head binding]'
# e — #849 hole 2: a gh-invoking step loses its token, so gh falls back to
#     unauthenticated and the sweep cannot list PRs at all.
mcg22_case e 's{(      - name: Find open PRs.*?)^          GH_TOKEN: [^\n]*\n}{$1}sm' \
  fail "[#850 gh token binding] step 'Find open PRs' in job 'scheduled-sweep'"
# f — truncated mid-document, leaving an unterminated quoted scalar. Must fail
#     LOUDLY naming the parse error; a parser that silently matches nothing
#     turns every assertion above into a no-op.
mcg22_case f 's{(    - cron: "\*/15).*}{$1}s' fail 'does not parse as YAML'
# h — a DUPLICATE job key. yaml.safe_load would keep the last while the text
#     layer reads the first, so the two layers would inspect different
#     definitions; the strict loader makes it a parse error, exactly as
#     Actions' own workflow parser treats it.
mcg22_case h 's{\z}{  merge-clearance-gate: ["not-a-mapping"]\n}' \
  fail 'duplicate mapping key'
# h2 — the event job parses to a NON-mapping (its body re-homed under another
#      key, no duplicate). Must fail with the named not-a-mapping cause, never
#      an unhandled traceback (which prints no FAIL line at all because
#      failures are buffered until the end).
mcg22_case h2 's{^  merge-clearance-gate:\n}{  merge-clearance-gate: ["not-a-mapping"]\n  relocated-original:\n}m' \
  fail "[#850 producer eligibility] job 'merge-clearance-gate'"
# a2 — a preliminary first step whose run body merely MENTIONS the phase-1
#      strings. Substrings alone accept it (the real publisher still satisfies
#      the text layer later in the job); only the step-identity conjunct sees
#      that the first step is not the publisher.
mcg22_case a2 's{(\n)(      - name: Open the required check_run)}{$1      - name: Preliminary\n        run: echo check-runs in_progress\n$2}' \
  fail '[#850 phase-1 position]'
# c2 — the same unreachable sweep spelled as an expression-wrapped literal,
#      which GitHub evaluates exactly like the bare one.
mcg22_case c2 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: \$\{\{ 0 \}\}}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# c3 — a bare null condition. PyYAML yields None, whose str() is outside the
#      literal tuple; the explicit None arm must fail it closed rather than
#      pass a condition nobody can prove eligible.
mcg22_case c3 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: null}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# c4 — numeric-zero spellings inside the expression wrapper. GitHub evaluates
#      -0 falsy; numeric normalisation must catch every zero spelling, not an
#      enumerated literal list.
mcg22_case c4 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: \$\{\{ -0 \}\}}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# i — a complex (sequence) mapping key. Unhashable in Python; must surface as
#     a NAMED parse error, not an incidental TypeError, and Actions rejects
#     complex keys in workflows anyway.
mcg22_case i 's{^  scheduled-sweep:$}{  ? [scheduled-sweep]\n  :}m' \
  fail 'does not parse as YAML'
# c5 — a BARE numeric-zero condition, no expression wrapper. YAML hands the
#      float over directly; the normalisation must not live only inside the
#      wrapped branch.
mcg22_case c5 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: 0.0}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# j — a steps entry that parses to a bare string. .get on it would raise; the
#     first-step property must fail with its own named cause instead.
mcg22_case j 's{(\n)(      - name: Open the required check_run)}{$1      - just-a-string\n$2}' \
  fail '[#850 phase-1 position]'
# fp1–fp5 (#2920) — the review-input fingerprint preamble ahead of phase 1 is
#     pinned whole: a PR-head checkout of the library would let a PR make
#     every run skip; a conditional or non-review comparison would skip on a
#     push; phase 1 may carry the skip condition and nothing else.
mcg22_case fp1 's{(path: \.gate-input-fingerprint\n)}{$1}; s{(          ref: )\$\{\{ github\.event\.repository\.default_branch \}\}(\n          path: \.gate-input-fingerprint)}{$1\$\{\{ github.event.pull_request.head.sha \}\}$2}' \
  fail '[#2920 fingerprint preamble]'
mcg22_case fp6 's{(      - name: Checkout the input-fingerprint library \(#2920\)\n)        continue-on-error: true\n}{$1}' \
  fail '[#2920 fingerprint preamble]'
mcg22_case fp2 's{(        id: fp\n)}{$1        if: always()\n}' \
  fail '[#2920 fingerprint preamble]'
mcg22_case fp3 's{            pull_request_review\|pull_request_review_comment\)\n              if gif_decide}{            *)\n              if gif_decide}' \
  fail '[#2920 fingerprint preamble]'
mcg22_case fp4 's{(      - name: Open the required check_run[^\n]*\n        id: open\n        if: )[^\n]*}{$1\$\{\{ steps.fp.outputs.skip == \x27true\x27 \}\}}' \
  fail '[#850 phase-1 unconditional]'
mcg22_case fp5 's{(      - name: Run scripts/merge-clearance-gate\.sh\n        id: gate\n        if: )[^\n]*}{$1\$\{\{ steps.fp.outputs.skip != \x27true\x27 \}\}}' \
  fail '[#850 producer eligibility] step'
# c7 — the EMPTY quoted literal is the one falsy quoted form.
mcg22_case c7 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: \$\{\{ \x27\x27 \}\}}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# c8 — hexadecimal zero: GitHub's expression numerics accept 0x0 and it
#      evaluates falsy; float() alone never sees it.
mcg22_case c8 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: \$\{\{ 0x0 \}\}}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# k — a falsy if: on a producer STEP: the job-level condition stays truthy and
#     every string survives, but the publishing path is dead.
mcg22_case k 's{(      - name: Re-evaluate gate per PR and post check_run\n)(        if: )steps.find.outputs.prs[^\n]*}{$1$2\x27\x27}sm' \
  fail "[#850 producer eligibility] step"
# n — POSITIVE control for YAML key semantics: job ids `on` and `true` are
#     distinct strings to Actions, but PyYAML 1.1 resolution coerces BOTH
#     unquoted keys to the boolean True. A duplicate detector comparing
#     constructed values would report a collision here and reject a workflow
#     Actions accepts; raw-scalar-text comparison must pass it (cross-agent
#     P2, round 4: a quoted "true" constructed the string and proved nothing).
mcg22_case n 's{\z}{  on:\n    name: on-shaped job id\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n  true:\n    name: true-shaped job id\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n}' pass
# o — the close step's condition extended with a falsy conjunct: both required
#     substrings survive, the step never runs, phase 1's pending entry is
#     never closed.
mcg22_case o 's{(        if: )\$\{\{ !cancelled\(\) && steps.open.outputs.id != \x27\x27 \}\}}{$1\$\{\{ !cancelled\(\) && steps.open.outputs.id != \x27\x27 && false \}\}}' \
  fail "[#850 producer eligibility] step"
# p — the sweep's publish step on a NON-literal condition false on schedule.
mcg22_case p 's{(      - name: Re-evaluate gate per PR and post check_run\n)(        if: )steps.find.outputs.prs[^\n]*}{$1$2github.event_name == \x27push\x27}sm' \
  fail "[#850 producer eligibility] step"
# m — an always-false NON-literal condition: never true on the sweep's only
#     trigger, invisible to any falsy test, caught only by the exact
#     per-producer condition allowlist.
mcg22_case m 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: github.event_name == \x27push\x27}sm' \
  fail "[#850 producer eligibility] job 'scheduled-sweep'"
# l — a path-qualified gh invocation must still demand its token binding.
mcg22_case l 's{(      - name: Open the required check_run.*?\n        run: \|\n)}{$1          /usr/bin/gh api /rate_limit >/dev/null\n}s && s{^          GH_TOKEN: [^\n]*\n(          REPO: \$\{\{ github.repository \}\}\n          # Bind to the PR HEAD)}{$1}m' \
  fail "[#850 gh token binding]"
# q — a first step with the canonical NAME and env whose body merely echoes
#     the strings: the exact POST command set is what distinguishes a
#     publisher from a decoy that satisfies name, env and substrings.
mcg22_case q 's{(id: open\n(?:(?!gh api -X POST).)*?)gh api -X POST "repos/\$REPO/check-runs"}{$1echo posted-nothing}s' \
  fail '[#850 phase-1 position]'
# r — the close step wearing the SWEEP's guard: valid in the allowlist
#     globally, falsy in a job with no find step — pins are per (job, step).
mcg22_case r 's{(        if: )\$\{\{ !cancelled\(\) && steps.open.outputs.id != \x27\x27 \}\}}{$1steps.find.outputs.prs != \x27\x27}' \
  fail "[#850 producer eligibility] step"
# s — a DECOY sharing the exact close-step name ahead of the real one: two
#     steps may legally share a name, so first-match selection is forgeable.
mcg22_case s 's{(      - name: Close the required check_run \(#841 phase 2\)\n)}{      - name: Close the required check_run (#841 phase 2)\n        env:\n          HEAD_SHA: \$\{\{ github.event.pull_request.head.sha \}\}\n        run: echo decoy\n$1}s' \
  fail '[#850 phase-2 head binding]'
# t — a needs: dependency on a producer job: GitHub skips the producer when
#     the dependency fails or is skipped, BEFORE its own condition is even
#     evaluated — trigger, condition pins and every string stay intact while
#     that path stops refreshing the required context (cross-agent P1, r4).
mcg22_case t 's{^(  merge-clearance-gate:\n)}{$1    needs: preflight\n}m' \
  fail "declares needs"
# u — continue-on-error on the phase-1 publisher: its failed POST is
#     tolerated, the job runs on with no pending entry, phase 2 skips on its
#     empty open id, and the previous synthetic verdict is never retired
#     (cross-agent P1, round 4).
mcg22_case u 's{^(      - name: Open the required check_run \(#841 phase 1\)\n)}{$1        continue-on-error: true\n}m' \
  fail "continue-on-error"
# u2 — an EXPRESSION continue-on-error is not provably disabled either.
mcg22_case u2 's{^(      - name: Open the required check_run \(#841 phase 1\)\n)}{$1        continue-on-error: \$\{\{ always() \}\}\n}m' \
  fail "continue-on-error"
# v — the phase-1 POST drops head_sha: GitHub rejects a check-run create
#     without it, so nothing pending opens; the command must carry head_sha
#     on the SAME step the position assertion pins (App P2 on #852).
mcg22_case v 's{(id: open\n.*?)[ ]*-f head_sha="\$HEAD_SHA" \\\n}{$1}s' \
  fail "[#850 phase-1 position]"
# w — the close step's CHECK_ID rebound to another output: set -u no longer
#     saves it (the value exists) and the PATCH hits a different run id,
#     leaving the entry phase 1 opened PENDING (App P2 on #852).
mcg22_case w 's{^(          CHECK_ID: )\$\{\{ steps.open.outputs.id \}\}$}{$1\$\{\{ steps.gate.outputs.rc \}\}}m' \
  fail "binds CHECK_ID"
# x — a concurrency group on the event producer: a queued second member
#     cancels the pending one and the cancelled NATIVE run of this required
#     lineage blocks the PR permanently (measured on #843; App P2 on #852).
mcg22_case x 's{^(  merge-clearance-gate:\n)}{$1    concurrency:\n      group: mcg-gate\n      cancel-in-progress: false\n}m' \
  fail "concurrency"
# y — a producer's pinned condition DELETED outright: validating the
#     allowlist only when the key is supplied lets the strongest mutation —
#     removing the condition — pass untested, and dispatch-recheck then runs
#     red on every pull_request event (App P2 on #852).
mcg22_case y 's{^    if: >-\n      github.event_name == \x27repository_dispatch\x27\n(?:      .*\n)*}{}m' \
  fail "has no job-level if"
# x2/x3 — concurrency on the NON-event producers: not the permanent native
#     block of case x, but a cancelled member silently drops a refresh that
#     nothing re-fires until the next scheduled pass (CodeRabbit on #852).
mcg22_case x2 's{^(  scheduled-sweep:\n)}{$1    concurrency:\n      group: mcg-sweep\n      cancel-in-progress: false\n}m' \
  fail "declares a concurrency"
mcg22_case x3 's{^(  dispatch-recheck:\n)}{$1    concurrency:\n      group: mcg-dispatch\n      cancel-in-progress: false\n}m' \
  fail "declares a concurrency"
# z — continue-on-error on a LATER producer step, in YAML 1.1 alias form:
#     a tolerated find failure yields no PR list and the sweep publish step
#     skips green; and `no` constructs to False under PyYAML, so any
#     value-reading acceptance would wave it through (two App P2s on #852).
mcg22_case z 's{^(      - name: Find open PRs\n)}{$1        continue-on-error: no\n}m' \
  fail "continue-on-error"

# --- #854 robustness completions -------------------------------------------
#
# Three properties, each a completion of a #850 tier rather than a new tier.
# Every case below is non-vacuous against the PRE-#854 check: aa/ab exercise a
# gh spelling its regex detector never matched, ac the exemption that replaced
# that detector, ad/ae the two needs: shapes it reported under one cause, and
# af/ag/ah the normalisation pass that replaced its falsy-literal list.
#
# aa — a COMMAND-SUBSTITUTED gh invocation in a step that binds no token. The
#      detector asked "does this body invoke gh?"; `"$(command -v gh)" api` is
#      the same call with no matchable `gh` token, so the step exempted itself
#      and its unauthenticated POST would 401. The inverted rule — every
#      producer step that runs a shell binds the token unless pinned token-free
#      — has no spelling to escape through (#854 item 1).
mcg22_case aa 's{^(      - name: Re-evaluate gate per PR and post check_run\n)}{      - name: Refresh the rate limit\n        run: |\n          "\$(command -v gh)" api /rate_limit >/dev/null\n$1}m' \
  fail "[#850 gh token binding] step 'Refresh the rate limit' in job 'scheduled-sweep'"
# ab — the SAME step with the binding present must pass. Without this control
#      aa would also be satisfied by a rule that rejects every added step, and
#      the universal form would be indistinguishable from an unsatisfiable one.
mcg22_case ab 's{^(      - name: Re-evaluate gate per PR and post check_run\n)}{      - name: Refresh the rate limit\n        env:\n          GH_TOKEN: \$\{\{ secrets.GITHUB_TOKEN \}\}\n        run: |\n          "\$(command -v gh)" api /rate_limit >/dev/null\n$1}m' \
  pass
# ac — a pinned token-free step that grows a gh call. The exemption exists for
#      steps making no authenticated call at all, so the retained regex still
#      serves as a belt over exactly that set: an exemption that outgrows its
#      justification must go red rather than inherit silence.
mcg22_case ac 's{(      - name: Report gate verdict.*?        run: \|\n)}{$1          gh api /rate_limit >/dev/null\n}s' \
  fail "[#850 gh token binding] step 'Report gate verdict' in job 'merge-clearance-gate' is pinned as"
# ad — an EMPTY needs:. Still rejected (key absence over value interpretation,
#      this tier's standing posture) but reported as its own cause: an empty
#      edge set skips nothing, so calling it the skipped-producer defect
#      misnames what the workflow does (#854 item 3).
mcg22_case ad 's{^(  merge-clearance-gate:\n)}{$1    needs: []\n}m' \
  fail "declares an empty needs:"
# ae — a needs: MAPPING. Not a shape Actions accepts at all, so it is neither
#      an edge nor the absence of one and must fail on the malformed cause
#      instead of being described as a dependency on a job named after a dict.
mcg22_case ae 's{^(  merge-clearance-gate:\n)}{$1    needs:\n      preflight: true\n}m' \
  fail "declares a malformed"
# af — a negative-zero float with internal whitespace inside the wrapper. The
#      enumerated tuple missed `-0`, `0.0` and the whitespace variants one
#      review round at a time; one normalisation pass (unwrap, unquote, parse
#      in any base, parse as float) names them all, and the case asserts the
#      CLASSIFICATION rather than a bare rejection — off-allowlist alone was
#      already red, which is what made the ladder invisible (#854 item 2).
mcg22_case af 's{(  scheduled-sweep:.*?)^    if: [^\n]*$}{$1    if: \$\{\{   -0.0   \}\}}sm' \
  fail 'that is a FALSY LITERAL'
# ag — the same pass at STEP level, on a base-prefixed integer: float() never
#      sees 0b0, so the classification has to read integers with base
#      auto-detection rather than one more literal in a list.
mcg22_case ag 's{(      - name: Re-evaluate gate per PR and post check_run\n)(        if: )steps.find.outputs.prs[^\n]*}{$1$2\$\{\{ 0b0 \}\}}sm' \
  fail 'that is a FALSY LITERAL'
# ah — the pinned condition RESPELLED inside an expression wrapper. `if: X` and
#      `if: ${{ X }}` are the same condition to Actions, so a spelling-exact
#      pin reds a workflow that changed nothing; normalising the wrapper is
#      what makes the pin a claim about the condition instead of its typography.
#      Semantics-preserving by construction: only a whole-value wrapper whose
#      interior opens no second one is stripped.
mcg22_case ah 's{(  scheduled-sweep:.*?)^    if: github.event_name == \x27schedule\x27$}{$1    if: \$\{\{ github.event_name == \x27schedule\x27 \}\}}sm' \
  pass
unset MCG_TAG

# g — positive control on the REAL file. Case I uses a synthesized header; this
#     asserts the canonical workflow passes the whole check unmodified.
set +e
OUT=$(MCG_SKIP_FIX3_SELFTEST=1 \
  MERGE_CLEARANCE_WORKFLOW="$ROOT/.github/workflows/merge-clearance-gate.yml" \
  "$CHECK_BIN" 2>&1)
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  pass "#850 case g: the unmodified canonical workflow passes the whole check"
else
  fail "#850 case g: the canonical workflow must pass the check; got rc=$RC"
  grep '^FAIL' <<<"$OUT" | sed 's/^/      /' | head -4 >&2
fi
else
  echo; echo "SKIP: Test 24 (#850) — PyYAML unavailable (the check soft-skips it too)"
fi

fi  # end re-entrancy guard (MCG_SKIP_FIX3_SELFTEST)

# ---------------------------------------------------------------------------
# --derive-external-requiredness query mode (#620/#630): prints exactly
# true/false on stdout, exit 0; errors keep the die() exit codes so the
# consumer (agent-review.yml rc=5) fails closed. Semantics: true iff a
# NON-vacuous downstream review gate protects the current head.
# ---------------------------------------------------------------------------

echo; echo "--- Query 1: label present forces requiredness true"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "query: label present → prints exactly 'true'"
else
  fail "query: label present expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 2: under threshold, no label, no marker → false"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":3,"deletions":1}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "query: under-threshold plain PR → prints exactly 'false'"
else
  fail "query: under-threshold expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 3: over threshold → true"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "query: over-threshold → prints exactly 'true'"
else
  fail "query: over-threshold expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 4: protected path under threshold → true"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "query: protected path → prints exactly 'true'"
else
  fail "query: protected path expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 5: live byte verification, label absent → false"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg base "$BASE_SHA" '
  [{ user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $sha + " verified-base=" + $base + " -->") }]
')")
set +e
OUT=$(FIXTURE_LIVE_PROPAGATION_RC=0 FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "query: lane-exempt verified head → prints exactly 'false' (vacuous downstream)"
else
  fail "query: lane-exempt expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 5b: indeterminate marker read → nonzero, NOT 'true' (automated-4b r5 P1)"
# An over-threshold PR (would derive true from threshold if it fell through)
# whose comments API fails: query mode must fail closed (nonzero) rather than
# print the unsafe 'true' that would authorize the rc=5 CodeRabbit downgrade.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS_FAIL=1 \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" != 0 ] && [ "$OUT" != "true" ]; then
  pass "query: indeterminate marker read → nonzero exit and no 'true' (caller fails closed → rc=5 blocks)"
else
  fail "query: indeterminate marker read expected nonzero and not 'true'; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 5c: malformed live marker pair → nonzero, NOT 'true'"
for malformed_part in head base; do
  malformed_head=$HEAD_SHA
  malformed_base=$BASE_SHA
  case "$malformed_part" in
    head) malformed_head=not-a-sha ;;
    base) malformed_base=not-a-sha ;;
  esac
  SCRATCH=$(make_scratch false true)
  FIXTURE_PR=$(make_pr_fixture "$malformed_head" "someone" '[]' main main "$malformed_base")
  FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
  FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg h "$malformed_head" --arg b "$malformed_base" '
    [{user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $h + " verified-base=" + $b + " -->")}]')")
  set +e
  OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
    run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
  RC=$?
  set -e
  if [ "$RC" != 0 ] && [ "$OUT" != "true" ]; then
    pass "query: malformed live $malformed_part cannot grant propagation authority"
  else
    fail "query: malformed live $malformed_part expected nonzero/no true; got rc=$RC out='$OUT'"
  fi
done

echo; echo "--- Query 6: external gate disabled → false"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "query: external gate disabled → prints exactly 'false' (even with the label present)"
else
  fail "query: gate-disabled expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Query 7: Dependabot author → always false (reviewer gate is not a Codex gate; automated-4b P1)"
# The Dependabot reviewer gate blocks on a reviewer-identity APPROVED, not on
# Codex, and Codex does not review Dependabot PRs — so for the rc=5 branch's
# Codex-requiredness question the answer is false regardless of the knob.
# (The FULL gate still enforces the reviewer-APPROVED requirement; that is
# covered by the non-query Dependabot tests above.)
SCRATCH=$(make_scratch true false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
SCRATCH2=$(make_scratch false false)
set +e
OUT2=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH2" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC2=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ] && [ "$RC2" = 0 ] && [ "$OUT2" = "false" ]; then
  pass "query: dependabot → false whether the reviewer gate is enabled or disabled (not a Codex gate)"
else
  fail "query: dependabot expected false/0 both ways; got rc=$RC out='$OUT' rc2=$RC2 out2='$OUT2'"
fi

echo; echo "--- Query 7b: Dependabot-opened PR with a foreign commit → derived like any PR"
# The query modes must not grant the Dependabot `false` to a PR whose commits
# are not all Dependabot's: over threshold, the external arm applies → true.
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT")
MIXED_COMMITS=$(make_commits_fixture "[$(dep_commit "$OLD_SHA"),$(dep_commit "$HEAD_SHA" someone-with-push someone-with-push false)]")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_COMMITS="$MIXED_COMMITS" FIXTURE_FILES="$OVER_THRESHOLD_FILES" \
      run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
OUT_P4=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_COMMITS="$MIXED_COMMITS" FIXTURE_FILES="$OVER_THRESHOLD_FILES" \
      run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC_P4=$?
OUT_FAIL=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_COMMITS_FAIL=1 FIXTURE_FILES="$OVER_THRESHOLD_FILES" \
      run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC_FAIL=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ] && [ "$RC_P4" = 0 ] && [ "$OUT_P4" = "true" ] \
   && [ "$RC_FAIL" = 2 ] && [ "$OUT_FAIL" != "true" ] && [ "$OUT_FAIL" != "false" ]; then
  pass "query: mixed-commit Dependabot PR derives true (external + Phase 4); unreadable commits → exit 2"
else
  fail "query: mixed-commit Dependabot PR expected true/true and rc=2 on read failure; got rc=$RC out='$OUT' p4rc=$RC_P4 p4='$OUT_P4' failrc=$RC_FAIL fail='$OUT_FAIL'"
fi

echo; echo "--- Query 8: PR fetch failure → nonzero (caller fails closed)"
SCRATCH=$(make_scratch false true)
set +e
OUT=$(FIXTURE_PR="/nonexistent-fixture" run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" != 0 ]; then
  pass "query: unfetchable PR metadata → nonzero exit (fail-closed contract)"
else
  fail "query: expected nonzero on PR fetch failure; got rc=0 out='$OUT'"
fi

# ---------------------------------------------------------------------------
# --derive-phase-4-requiredness query mode (#1094): the policy scope used by
# final approval independence. Unlike --derive-external-requiredness, this is
# intentionally independent of the optional merge-gate enablement knob.
# ---------------------------------------------------------------------------

echo; echo "--- Phase 4 Query 1: disabled external gate + over threshold → true"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "Phase 4 query: threshold policy remains active when the optional external gate is disabled"
else
  fail "Phase 4 query: disabled-gate over-threshold expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Phase 4 Query 2: exact-pair verified propagation lane → false"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg base "$BASE_SHA" '
  [{ user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $sha + " verified-base=" + $base + " -->") }]
')")
set +e
OUT=$(FIXTURE_LIVE_PROPAGATION_RC=0 FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "Phase 4 query: exact-pair verified propagation keeps under-threshold-equivalent standing"
else
  fail "Phase 4 query: verified propagation expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Phase 4 Query 2b: force-on label outranks exact-pair propagation lane"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone" "$EXT_LABEL")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"small.txt","additions":1,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg base "$BASE_SHA" '
  [{ user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $sha + " verified-base=" + $base + " -->") }]
')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "Phase 4 query: needs-external-review remains force-on despite a propagation marker"
else
  fail "Phase 4 query: force-on label plus propagation marker expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Phase 4 Query 3: indeterminate lane read fails closed"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS_FAIL=1 \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" != 0 ] && [ "$OUT" != "false" ]; then
  pass "Phase 4 query: an unreadable propagation marker cannot grant exemption"
else
  fail "Phase 4 query: indeterminate marker expected nonzero/no false; got rc=$RC out='$OUT'"
fi

echo; echo "--- Phase 4 Query 4: expected head/base pins bind requiredness to one PR snapshot"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(MERGE_CLEARANCE_EXPECTED_HEAD_SHA="$HEAD_SHA" \
  MERGE_CLEARANCE_EXPECTED_BASE_REF=main \
  MERGE_CLEARANCE_EXPECTED_BASE_SHA="$BASE_SHA" \
  MERGE_CLEARANCE_MATERIALIZE_DEFAULT_POLICY=true \
  FIXTURE_BASE_POLICY="$SCRATCH/.github/review-policy.yml" \
  FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "Phase 4 query: matching expected head/base pins preserve the requiredness result"
else
  fail "Phase 4 query: matching expected pins should pass; got rc=$RC out='$OUT'"
fi

for pin_case in head base-ref base-sha; do
  expected_head=$HEAD_SHA
  expected_base_ref=main
  expected_base_sha="$BASE_SHA"
  case "$pin_case" in
    head) expected_head=unexpected-head ;;
    base-ref) expected_base_ref=release ;;
    base-sha) expected_base_sha=unexpected-base ;;
  esac
  set +e
  OUT=$(MERGE_CLEARANCE_EXPECTED_HEAD_SHA="$expected_head" \
    MERGE_CLEARANCE_EXPECTED_BASE_REF="$expected_base_ref" \
    MERGE_CLEARANCE_EXPECTED_BASE_SHA="$expected_base_sha" \
    MERGE_CLEARANCE_MATERIALIZE_DEFAULT_POLICY=true \
    FIXTURE_BASE_POLICY="$SCRATCH/.github/review-policy.yml" \
    FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
    run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
  RC=$?
  set -e
  if [ "$RC" != 0 ]; then
    pass "Phase 4 query: mismatched expected $pin_case fails closed"
  else
    fail "Phase 4 query: mismatched expected $pin_case unexpectedly passed with '$OUT'"
  fi
done

# GitHub caps the PR files listing at 3000 entries. AT the cap the inventory may
# be truncated, so both the lines total and the protected-path match below are
# reading an incomplete list. scripts/workflow/external_review_fingerprint.sh has
# forced requires_review at this bound since #427; this derivation did not, so
# two implementations of the same question disagreed FAIL-OPEN on exactly the
# largest PRs. Both directions are pinned: at the cap the answer must be true
# even when every entry is tiny and excluded, and one entry below the cap the
# ordinary rules must still apply so the guard cannot mask a genuine `false`.
lockfile_inventory() {  # <count>  excluded, zero-line entries: ordinary rules say false
  jq -nc --argjson n "$1" '[range($n) | {filename:"p\(.)/yarn.lock", additions:0, deletions:0}]'
}

echo; echo "--- Phase 4 Query 9: files listing AT the 3000-entry cap → true (fail closed)"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture "$(lockfile_inventory 3000)")
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "Phase 4 query: a possibly-capped files inventory fails closed to true"
else
  fail "Phase 4 query: at the 3000-entry cap expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Phase 4 Query 10: one entry BELOW the cap → false (the guard must not over-fire)"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture "$(lockfile_inventory 2999)")
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
  run_gate "$SCRATCH" --derive-phase-4-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "Phase 4 query: 2999 excluded zero-line entries stay false — the cap guard does not over-fire"
else
  fail "Phase 4 query: one entry below the cap expected false/0; got rc=$RC out='$OUT'"
fi

# ---------------------------------------------------------------------------
# --derive-rate-limit-protection query mode (#713, tightened by #772): prints
# exactly true/false. `true` means the auto-merge rc=5 path is protected either
# by an ENFORCED merge-clearance external gate — enabled in policy AND observably
# a required status check on the PR's base branch — or by already-satisfied
# current-head Codex/Phase-4b clearance. Config-enabled alone is not enforcement
# (#772): mergepath itself runs with the switch on while `Merge clearance gate`
# is absent from base-branch protection.
# ---------------------------------------------------------------------------


echo; echo "--- Protection 1 (#772): enforced required check (classic protection) + protected path → true"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '["lint", $n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: enforced required check + protected path → true (arm 1)"
else
  fail "protection: enforced gate expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1b (#772): enforced via a repository RULESET (no classic protection) → true"
# Classic protection does not surface on repos/{o}/{r}/rules/branches/{branch}
# and rulesets do not surface on ref.refUpdateRule, so the probe unions both.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: ruleset-enforced required check → true (both surfaces unioned)"
else
  fail "protection: ruleset-enforced gate expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1c (#772 REPRO): config-enabled but NOT an enforced required check, above threshold, no clearance → false"
# The #772 bug: EXTERNAL_GATE_ENABLED=true short-circuited to `true` without
# checking whether `Merge clearance gate` can actually block the merge. Base
# protection here requires only the mergepath-real contexts, so the gate is
# vacuous and the rc=5 CodeRabbit downgrade must NOT be authorized.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["Label Gate","Self-Review Required","lint"]')
: > "$WORKDIR/protection-1c-stderr.log"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" \
      CODEX_REVIEW_CHECK_REPORT_REQUEST_EVIDENCE=1 CODEX_STUB_EXPECT_EVIDENCE=0 \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>"$WORKDIR/protection-1c-stderr.log")
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: config-enabled but unenforced gate + no current-head clearance → false (#772)"
else
  fail "protection: unenforced gate expected false/0; got rc=$RC out='$OUT'"
fi

# The not-enforced diagnostic must render each observed context QUOTED: these
# are multi-word names, and a space-joined list cannot express whether
# `Merge clearance gate` is present as one entry or as fragments of its
# neighbours — the one thing the line exists to let an operator check.
if grep -qF "observed: ['Label Gate', 'Self-Review Required', 'lint']" "$WORKDIR/protection-1c-stderr.log"; then
  pass "protection: not-enforced diagnostic quotes each observed context (multi-word names stay parseable)"
else
  fail "protection: expected a quoted, comma-separated observed-context list on stderr"
  sed 's/^/      /' "$WORKDIR/protection-1c-stderr.log" >&2
fi

echo; echo "--- Protection 1d (#772): config-enabled but unenforced + current-head clearance satisfied → true (#714 survives)"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["Label Gate","Self-Review Required","lint"]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=0 \
      CODEX_STUB_STDOUT='delegate stdout must not pollute query output' \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: unenforced gate but satisfied current-head clearance → true (arm 2, #714 preserved)"
else
  fail "protection: unenforced-but-cleared expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1e (#772): enforcement undeterminable (both API surfaces fail) + no clearance → false, error on stderr only"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"big.txt","additions":400,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
: > "$WORKDIR/protection-stderr.log"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION_FAIL=1 FIXTURE_RULESETS_FAIL=1 \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>"$WORKDIR/protection-stderr.log")
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ] \
    && grep -q "enforcement probe: classic branch-protection read failed" "$WORKDIR/protection-stderr.log" \
    && grep -q "enforcement probe: ruleset read failed" "$WORKDIR/protection-stderr.log"; then
  pass "protection: undeterminable enforcement → false, both API errors on stderr (stdout stays pure)"
else
  fail "protection: undeterminable enforcement expected false/0 with stderr diagnostics; got rc=$RC out='$OUT'"
  sed 's/^/      /' "$WORKDIR/protection-stderr.log" >&2
fi

echo; echo "--- Protection 1f (#772): propagation-lane-exempt head short-circuits to false before the enforcement probe"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg base "$BASE_SHA" '
  [{ user:{login:"github-actions[bot]"}, body:("<!-- mergepath-propagation-lane:v2 verified-head=" + $sha + " verified-base=" + $base + " -->") }]
')")
# Enforced-gate fixture on purpose: if the lane exemption did NOT short-circuit,
# arm 1 would find the context and wrongly print true.
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
: > "$WORKDIR/gh-calls.log"
set +e
OUT=$(FIXTURE_LIVE_PROPAGATION_RC=0 FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ] && ! grep -q "graphql" "$WORKDIR/gh-calls.log"; then
  pass "protection: lane-exempt verified head → false without consulting the enforcement probe"
else
  fail "protection: lane-exempt expected false/0 and no enforcement probe; got rc=$RC out='$OUT'"
  sed 's/^/      /' "$WORKDIR/gh-calls.log" >&2
fi

echo; echo "--- Protection 1g (#772 review): a required_status_checks rule on ruleset PAGE 2 is still seen"
# repos/{o}/{r}/rules/branches/{b} pages at 30 applicable rules. Stacked
# rulesets can push the rule carrying `Merge clearance gate` past page 1, and a
# truncated page is indistinguishable from an absent rule — same empty match,
# same log line — so the probe would silently report "not enforced" forever on
# such a repo. The stub emits page 2 ONLY when --paginate was passed, so this
# case fails (false, via the arm-2 stub's rc=1) against an unpaginated read.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture '["some-other-check"]')
FIXTURE_RULESETS_PAGE2=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESETS_PAGE2="$FIXTURE_RULESETS_PAGE2" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: ruleset rule on page 2 → true (surface 2 paginates; multi-page output slurped)"
else
  fail "protection: paginated ruleset expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1h (#772 review): a URL-significant base ref is percent-encoded in the ruleset URL"
# A branch name permits characters a URL path segment does not. `#` truncates
# the request at a fragment, so `feat#2` would query `.../rules/branches/feat`
# — a DIFFERENT branch, whose empty result is indistinguishable from "not
# enforced". On a ruleset-only repo the classic surface cannot compensate, so
# a genuinely enforced gate reads as unproven. `/` must stay raw: GitHub
# addresses nested branch names with literal slashes in this endpoint.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone" '[]' 'feat#2' 'feat#2')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
# run_gate pins GH_CALLS_LOG to this path, so truncate it and read it back
# rather than trying to override the variable from out here.
ENC_LOG="$WORKDIR/gh-calls.log"
: >"$ENC_LOG"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if grep -q 'rules/branches/feat%232' "$ENC_LOG"; then
  pass "protection: URL-significant base ref percent-encoded in the ruleset path (feat#2 → feat%232)"
else
  fail "protection: ruleset URL not percent-encoded; log had: $(grep -o 'rules/branches/[^[:space:]]*' "$ENC_LOG" | head -1)"
fi
if grep -q 'rules/branches/feat[^%]' "$ENC_LOG"; then
  fail "protection: raw '#' reached the ruleset URL — the request would truncate at a fragment"
else
  pass "protection: no raw fragment-truncating base ref reached the ruleset URL"
fi
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: enforced gate on a URL-significant base ref still resolves to true"
else
  fail "protection: URL-significant base ref expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1k (#772 r3 P1): classic protection with enforce_admins=false is not enforcement"
# A required context does not bind the MERGING identity if admins are exempt.
# This probe runs under the reviewer/CI token; the final `gh pr merge` runs
# under the author token, so a context merely visible here would let an admin
# author merge on a downgraded rate-limit stall with no bot review.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_ADMIN_ENFORCE=false \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>"$WORKDIR/p1k.err")
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: classic required context with enforce_admins=false → not counted → false"
else
  fail "protection: enforce_admins=false expected false/0; got rc=$RC out='$OUT'"
fi
# jq's `//` treats false as empty, so without an explicit boolean type check
# this case silently takes the "could not determine" path and 1k/1l become the
# same test. Assert the DISTINCT diagnostic so they stay separable.
if grep -q "enforce_admins=false" "$WORKDIR/p1k.err"; then
  pass "protection: enforce_admins=false emits its own diagnostic (not the undeterminable one)"
else
  fail "protection: expected an enforce_admins=false diagnostic; got: $(tr '\n' ' ' <"$WORKDIR/p1k.err" | tail -c 300)"
fi

echo; echo "--- Protection 1l (#772 r3 P1): unreadable admin-exemption state (the CI reality) is not proof"
# The admin-only protection endpoint 404s for the write-scoped reviewer PAT
# this query actually runs under, so on the normal CI path the classic surface
# must contribute nothing rather than being trusted.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_ADMIN_ENFORCE= \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>"$WORKDIR/p1l.err")
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: unreadable enforce_admins → classic surface not counted → false"
else
  fail "protection: unreadable enforce_admins expected false/0; got rc=$RC out='$OUT'"
fi
if grep -q "unreadable with this token" "$WORKDIR/p1l.err"; then
  pass "protection: unreadable admin-exemption emits the token-scope diagnostic"
else
  fail "protection: expected an unreadable-token diagnostic; got: $(tr '\n' ' ' <"$WORKDIR/p1l.err" | tail -c 300)"
fi

echo; echo "--- Protection 1i (#772 r2 P1): a ruleset the merging identity can BYPASS is not enforcement"
# `rules/branches` filters to rules enforced on the REQUESTING identity (the CI
# reviewer token), but the account that runs the final `gh pr merge` is the
# AUTHOR identity. A ruleset listing that author in bypass_actors still appears
# here while constraining nothing — counting it would reproduce the exact
# defect this PR removes. bypass_actors is not on this endpoint, so the ruleset
# object is fetched and required to have none.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
BYPASS_OBJ=$(make_ruleset_object_fixture '[{"actor_id":1,"actor_type":"OrganizationAdmin","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$BYPASS_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: ruleset with bypass actors is NOT counted as enforcement → false"
else
  fail "protection: bypassable ruleset expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1n (#772 r5 P1): a same-named check from ANOTHER producer is not proof (classic)"
# A context is just a string. If the branch rule requires our name from a
# different integration, some other app satisfying it must not read as the
# trusted Actions gate being enforced.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '["lint", $n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_CLASSIC_APP_ID=99999 \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: classic required check from a foreign app_id → not counted → false"
else
  fail "protection: foreign classic producer expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1p (#772 r6 P2): duplicate contexts — ANY trusted producer entry counts"
# Classic protection can list one context more than once under different
# producers. Matching only the FIRST entry reports not-enforced whenever a
# foreign entry sorts ahead of the Actions one, even though the expected
# producer is explicitly required.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '["lint", $n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_CLASSIC_DUP_FIRST=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: duplicate context with a foreign entry first still matches the trusted producer → true"
else
  fail "protection: duplicate-context ordering expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1o (#772 r5 P1): a ruleset rule with no integration pin is not proof"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
NOPIN_RULES="$WORKDIR/rulesets-nopin.$$.json"
# Carries the owning-scope metadata (#781 item 1) so the ONLY thing keeping
# this ruleset from counting is the missing integration pin.
jq -n --arg n "$GATE_CHECK_NAME" '[{type:"required_status_checks",ruleset_id:101,ruleset_source_type:"Repository",ruleset_source:"owner/repo",parameters:{required_status_checks:[{context:$n}]}}]' >"$NOPIN_RULES"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$NOPIN_RULES" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: ruleset rule accepting ANY producer (no integration_id) → not counted → false"
else
  fail "protection: unpinned ruleset rule expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1m (#772 r4): a ruleset payload OMITTING bypass_actors is not proof"
# `[ .bypass_actors[]? ] | length` is 0 both for an empty list and for an
# ABSENT key, so an unknown payload shape would have been recorded as positive
# proof of "no bypass actors" — the one direction this probe must never move
# in. Flagged independently by CodeRabbit (Major) and Codex (P1).
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
NOKEY_OBJ="$WORKDIR/ruleset-nokey.$$.json"
jq -n '{ id: 101, name: "no-bypass-key" }' >"$NOKEY_OBJ"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$NOKEY_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: ruleset payload without a bypass_actors key → not counted → false"
else
  fail "protection: missing bypass_actors key expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1j (#772 r2 P1): an unreadable ruleset object is not proof of enforcement"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ_FAIL=1 \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: unreadable ruleset object → not counted, falls through to arm 2 → false"
else
  fail "protection: unreadable ruleset object expected false/0; got rc=$RC out='$OUT'"
fi

# ---------------------------------------------------------------------------
# #781 item 1 — the ruleset's OWNING SCOPE selects the endpoint the bypass-actor
# lookup reads. A repo-only lookup makes every inherited org ruleset unreadable,
# hence unproven, hence arm 1 false forever on a centrally governed repo.
# ---------------------------------------------------------------------------

echo; echo "--- Protection 1q (#781 item 1): an INHERITED ORG ruleset is read from the org endpoint → true"
# The repository endpoint 404s for an org-owned ruleset (FIXTURE_RULESET_OBJ_FAIL
# models that), so this passes only if the probe follows ruleset_source_type.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')" 101 Organization acme-org)
ORG_OBJ=$(make_ruleset_object_fixture "[]")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ_FAIL=1 FIXTURE_ORG_RULESET_OBJ="$ORG_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: inherited org ruleset resolved from orgs/{org}/rulesets → counted → true (#781 item 1)"
else
  fail "protection: inherited org ruleset expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1q2 (#781 item 1): the org lookup actually hits orgs/{org}/rulesets/{id}"
if grep -qF "orgs/acme-org/rulesets/101" "$WORKDIR/gh-calls.log"; then
  pass "protection: org-scoped ruleset read used the organization endpoint"
else
  fail "protection: expected an orgs/acme-org/rulesets/101 call in the gh log"
fi

echo; echo "--- Protection 1r (#781 item 1): an ENTERPRISE-owned ruleset is not readable here → false"
# Enterprise rulesets live behind an enterprise-admin endpoint this token does
# not have. Unverifiable bypass actors are not proof — drop, do not guess.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')" 101 Enterprise acme-ent)
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: enterprise-owned ruleset → not counted → false (#781 item 1)"
else
  fail "protection: enterprise-owned ruleset expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1s (#781 item 1): a rule with NO ruleset_source_type is not counted"
# An unrecognized payload shape cannot be verified, so it is dropped rather
# than assumed to be a repository ruleset.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
NOSRC_RULES="$WORKDIR/rulesets-nosrc.$$.json"
jq -n --arg n "$GATE_CHECK_NAME" '[{type:"required_status_checks",ruleset_id:101,parameters:{required_status_checks:[{context:$n,integration_id:15368}]}}]' >"$NOSRC_RULES"
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$NOSRC_RULES" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: rule with no ruleset_source_type → not counted → false (#781 item 1)"
else
  fail "protection: sourceless ruleset rule expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1s2 (#781 item 1): an org ruleset_source that is not a bare login is rejected"
# $ruleset_source is interpolated into a URL path; a value carrying a slash
# would address a different resource entirely.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')" 101 Organization "acme/../other")
ORG_OBJ=$(make_ruleset_object_fixture "[]")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_ORG_RULESET_OBJ="$ORG_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: org ruleset_source that is not a bare login → not counted → false (#781 item 1)"
else
  fail "protection: malformed org ruleset_source expected false/0; got rc=$RC out='$OUT'"
fi

# ---------------------------------------------------------------------------
# #781 item 11 — bypass actors are evaluated against the MERGING identity
# instead of counted. The allowlist of provably-inapplicable actors is
# {DeployKey, Integration != the trusted Actions app}; every other actor type,
# and every unknown, still disqualifies the ruleset (the #772 r2 rule).
# Protection 1i above is the OrganizationAdmin half of the safety direction.
# ---------------------------------------------------------------------------

echo; echo "--- Protection 1t (#781 item 11): a bypass Integration that is NOT the merger → still enforcement → true"
# A deployment App is a different principal from the user account that runs
# `gh pr merge`, so it cannot make that merge unconstrained.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
DEPLOY_APP_OBJ=$(make_ruleset_object_fixture '[{"actor_id":40001,"actor_type":"Integration","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$DEPLOY_APP_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: non-merging bypass Integration ruled out → ruleset still counts → true (#781 item 11)"
else
  fail "protection: non-merging bypass Integration expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1u (#781 item 11): a bypass DeployKey cannot merge a PR → still enforcement → true"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
DEPLOYKEY_OBJ=$(make_ruleset_object_fixture '[{"actor_id":null,"actor_type":"DeployKey","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$DEPLOYKEY_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: bypass DeployKey ruled out (no API merge path) → ruleset still counts → true (#781 item 11)"
else
  fail "protection: bypass DeployKey expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1v (#781 item 11): a bypass Team can contain the merger → NOT enforcement → false"
# The #772 r2 defect must stay fixed: a Team is a set of accounts that can
# include author_identity, and membership is not decidable from this token.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
TEAM_OBJ=$(make_ruleset_object_fixture '[{"actor_id":77,"actor_type":"Team","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$TEAM_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: bypass Team not ruled out → ruleset not counted → false (#772 r2 preserved)"
else
  fail "protection: bypass Team expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1v2 (#781 item 11): a bypass RepositoryRole is NOT ruled out → false"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
ROLE_OBJ=$(make_ruleset_object_fixture '[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$ROLE_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: bypass RepositoryRole not ruled out → false (#772 r2 preserved)"
else
  fail "protection: bypass RepositoryRole expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1w (#781 item 11): an UNKNOWN future actor_type fails closed → false"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
FUTURE_OBJ=$(make_ruleset_object_fixture '[{"actor_id":9,"actor_type":"SomeFutureActorType","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$FUTURE_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: unknown bypass actor_type fails closed → false (allowlist, not blocklist)"
else
  fail "protection: unknown bypass actor_type expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1x (#781 item 11): a bypass Integration for the TRUSTED Actions app is not ruled out → false"
# Workflow steps in this repo authenticate as github-actions, so granting that
# app bypass is not provably outside the merge path.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
ACTIONS_APP_OBJ=$(make_ruleset_object_fixture '[{"actor_id":15368,"actor_type":"Integration","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$ACTIONS_APP_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: bypass Integration for the trusted Actions app → not ruled out → false"
else
  fail "protection: trusted-app bypass Integration expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1y (#781 item 11): one rule-out-able + one not → the ruleset still fails closed"
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
MIXED_OBJ=$(make_ruleset_object_fixture '[{"actor_id":40001,"actor_type":"Integration","bypass_mode":"always"},{"actor_id":1,"actor_type":"OrganizationAdmin","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$MIXED_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: a single un-ruled-out bypass actor disqualifies the whole ruleset → false"
else
  fail "protection: mixed bypass actors expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1z (#781 item 11): merging identity UNKNOWN → nothing is ruled out → false"
# With author_identity absent from the governing policy the "an App is not the
# merger" premise does not hold, so the probe keeps the strict #772 r2 rule.
SCRATCH=$(make_scratch false true "")
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
DEPLOYKEY_OBJ=$(make_ruleset_object_fixture '[{"actor_id":null,"actor_type":"DeployKey","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$DEPLOYKEY_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: author_identity absent → no bypass actor ruled out → false (#772 r2 behaviour retained)"
else
  fail "protection: unknown merging identity expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 1z2 (#781 item 11): a [bot] merging identity disables the Integration rule-out → false"
SCRATCH=$(make_scratch false true "some-app[bot]")
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
FIXTURE_PROTECTION=$(make_protection_fixture '["lint"]')
FIXTURE_RULESETS=$(make_rulesets_fixture "$(jq -n --arg n "$GATE_CHECK_NAME" '[$n]')")
DEPLOY_APP_OBJ=$(make_ruleset_object_fixture '[{"actor_id":40001,"actor_type":"Integration","bypass_mode":"always"}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      FIXTURE_PROTECTION="$FIXTURE_PROTECTION" FIXTURE_RULESETS="$FIXTURE_RULESETS" \
      FIXTURE_RULESET_OBJ="$DEPLOY_APP_OBJ" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: app-shaped author_identity → Integration rule-out disabled → false"
else
  fail "protection: [bot] merging identity expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 2 (#713): gate disabled + protected path + Phase-4b/Codex cleared → true"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=0 CODEX_STUB_STDOUT='delegate stdout must not pollute query output' \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "true" ]; then
  pass "protection: gate disabled + protected path + head-pinned current-head external clearance → true (#713)"
else
  fail "protection: gate-disabled cleared expected true/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 3: gate disabled + protected path + no external clearance → false"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/auth/token.js","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_REQUIRE_HEAD_PIN=1 CODEX_STUB_RC=1 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: gate disabled + protected path + no current-head external clearance → false"
else
  fail "protection: gate-disabled uncleared expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 4: gate disabled + under-threshold plain PR stays false even if codex-check would pass"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":"README.md","additions":2,"deletions":0}]')
FIXTURE_COMMENTS=$(make_comments_fixture '[]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS="$FIXTURE_COMMENTS" \
      MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=0 \
      run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: under-threshold plain PR → false (keeps #512 r3 block)"
else
  fail "protection: under-threshold expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 5: Dependabot author → false"
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT" "$EXT_LABEL")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && [ "$OUT" = "false" ]; then
  pass "protection: dependabot → false"
else
  fail "protection: dependabot expected false/0; got rc=$RC out='$OUT'"
fi

echo; echo "--- Protection 6: indeterminate marker read → nonzero, NOT 'true'"
SCRATCH=$(make_scratch false false)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "someone")
FIXTURE_FILES=$(make_files_fixture '[{"filename":".github/workflows/x.yml","additions":500,"deletions":0}]')
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_FILES="$FIXTURE_FILES" FIXTURE_COMMENTS_FAIL=1 \
  run_gate "$SCRATCH" --derive-rate-limit-protection 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" != 0 ] && [ "$OUT" != "true" ]; then
  pass "protection: indeterminate marker read → nonzero exit and no 'true' (caller fails closed)"
else
  fail "protection: indeterminate marker read expected nonzero and not 'true'; got rc=$RC out='$OUT'"
fi

# ---------------------------------------------------------------------------
# Test 25 (#845 PR 2): the required-check publisher fence —
# scripts/ci/check_required_check_publisher must reject a publisher that
# lost each property it names.
#
# The publisher (.github/workflows/required-check-publisher.yml, #867) is the
# default-branch-owned single writer of the Checks-API lineage for the three
# script-backed required contexts. Its security and liveness properties are
# all structural and every one is a one-token edit from silently inverting,
# and — because the fence is what makes them enforceable — a fence that
# passes on the broken shape is worse than none: it certifies the regression.
#
# It lives HERE rather than in a file of its own on purpose. A new tests/
# file wired into a propagated scripts/ci/check_* needs its own manifest
# `requires:` entry, which adds `<root>` to the diff and forces the whole
# change over the cross-cutting-refactor line for bookkeeping rather than
# for content. This file already owns the neighbouring subject (the same
# required context, the same Checks-API slot, the same #843 two-phase
# publish) and already travels in the scripts/ci/ kit's requires list.
#
# Every fixture is DERIVED from the canonical workflow, never hand-written:
# a hand-maintained control drifted behind the check on five consecutive
# rounds in #849, and a control weaker than its subject is a false pass in
# exactly the direction that hides regressions. The mcg22_case no-op guard
# is reused for the same reason — a mutation whose anchor drifted changes
# nothing and would otherwise report a confident pass.
#
# Gated on PyYAML: the fence soft-skips its whole tier without it (the
# scripts/ci/check_workflow_parsers posture), so there would be nothing to
# test.
# ---------------------------------------------------------------------------
RCP_CHECK="$ROOT/scripts/ci/check_required_check_publisher"
RCP_WF="$ROOT/.github/workflows/required-check-publisher.yml"

if [ ! -x "$RCP_CHECK" ]; then
  echo; echo "SKIP: Test 25 (#845) — scripts/ci/check_required_check_publisher absent"
elif [ ! -f "$RCP_WF" ]; then
  echo; echo "SKIP: Test 25 (#845) — required-check-publisher.yml absent"
elif ! python3 -c "import yaml" >/dev/null 2>&1; then
  echo; echo "SKIP: Test 25 (#845) — PyYAML unavailable, the fence's tier does not run"
elif ! command -v perl >/dev/null 2>&1; then
  echo; echo "SKIP: Test 25 (#845) — perl unavailable (fixtures are perl-derived)"
else
echo; echo "--- Test 25 (#845): publisher fence rejects each broken shape"

RCP_DIR="$WORKDIR/rcp"
mkdir -p "$RCP_DIR"

# A fixture workflow DIRECTORY, so the sibling-scoped assertions (native
# producers retained; nothing observes the publisher) can be mutated too.
# Populated from the real .github/workflows so the controls cannot drift.
RCP_WFDIR="$RCP_DIR/workflows"
mkdir -p "$RCP_WFDIR"
# auto-clear-blocking-labels.yml is the listener the A17 nomination job's
# dispatch type is cross-checked against (#2239).
for _f in required-check-publisher.yml merge-clearance-gate.yml pr-review-policy.yml \
          codex-p1-gate.yml coderabbit-severity-gate.yml repo_lint.yml \
          auto-clear-blocking-labels.yml; do
  cp "$ROOT/.github/workflows/$_f" "$RCP_WFDIR/$_f"
done

# Stage B changes names, not shape, so the structural fence stays
# deliberately name-agnostic. Pin the live identity separately: branch
# protection consumes exact strings, and a reintroduced shadow suffix would
# make the publisher silently stop refreshing the required slots.
rcp_live_contexts() {
  python3 - "$1" <<'PY'
import json
import sys

import yaml

expected = {
    "MCG_CONTEXT": "Merge clearance gate",
    "CODEX_P1_CONTEXT": "Codex P1 unresolved threads",
    "CODERABBIT_CONTEXT": "CodeRabbit unresolved blocking findings",
}
with open(sys.argv[1], encoding="utf-8") as stream:
    document = yaml.safe_load(stream)
environment = document.get("env", {}) if isinstance(document, dict) else {}
actual = {key: environment.get(key) for key in expected}
if actual != expected:
    print(
        "publisher live-context mismatch: "
        f"expected {json.dumps(expected, sort_keys=True)}, "
        f"got {json.dumps(actual, sort_keys=True)}"
    )
    raise SystemExit(1)
PY
}

if OUT=$(rcp_live_contexts "$RCP_WF" 2>&1); then
  pass "#845 Stage B: canonical publisher names all three live required contexts"
else
  fail "#845 Stage B: canonical publisher live-context assertion failed: $OUT"
fi

RCP_SHADOW_NAME="$RCP_DIR/wf-shadow-name.yml"
cp "$RCP_WF" "$RCP_SHADOW_NAME"
perl -0pi -e 's{MCG_CONTEXT: "Merge clearance gate"}{MCG_CONTEXT: "Merge clearance gate (shadow)"}' "$RCP_SHADOW_NAME"
if cmp -s "$RCP_WF" "$RCP_SHADOW_NAME"; then
  fail "#845 Stage B: shadow-name mutation was a no-op"
elif OUT=$(rcp_live_contexts "$RCP_SHADOW_NAME" 2>&1); then
  fail "#845 Stage B: live-context assertion accepted a restored shadow name"
elif grep -qF 'publisher live-context mismatch' <<<"$OUT"; then
  pass "#845 Stage B: live-context assertion rejects a restored shadow name"
else
  fail "#845 Stage B: shadow-name fixture failed for the wrong reason: $OUT"
fi

# <fixture-workflow> [workflow-dir] [parent] [lint-parent] -> echoes rc,
# output to <fixture>.out. The lint parent is the #2167 CI-side parent.
rcp_run() {
  local out rc
  set +e
  out=$(REQUIRED_CHECK_PUBLISHER_WORKFLOW="$1" \
        REQUIRED_CHECK_PUBLISHER_WORKFLOW_DIR="${2:-$RCP_WFDIR}" \
        REQUIRED_CHECK_PUBLISHER_PARENT="${3:-$RCP_WFDIR/merge-clearance-gate.yml}" \
        REQUIRED_CHECK_PUBLISHER_LINT_PARENT="${4:-$RCP_WFDIR/repo_lint.yml}" \
        "$RCP_CHECK" 2>&1)
  rc=$?
  set -e
  printf '%s' "$out" > "$1.out"
  echo "$rc"
}

# <name> <perl-program-or-empty> <expect: fail|pass> [expected-FAIL-substring]
#
# The expected-message argument is what makes a case mean anything: a broken
# fixture can go red for an unrelated reason, and a bare rc!=0 assertion
# would call that a pass while proving nothing about the property under test.
rcp_case() {
  local name="$1" prog="$2" expect="$3" want="${4:-}" f rc
  f="$RCP_DIR/wf-$name.yml"
  if [ -n "$prog" ]; then
    perl -0777 -pe "$prog" "$RCP_WF" > "$f"
  else
    cp "$RCP_WF" "$f"
  fi
  if [ -n "$prog" ] && cmp -s "$RCP_WF" "$f"; then
    fail "${RCP_TAG:-#845} rcp case $name: the mutation changed nothing — anchor drifted"
    return
  fi
  rc=$(rcp_run "$f")
  rcp_verdict "$name" "$rc" "$expect" "$want" "$f.out"
}

rcp_verdict() {  # <name> <rc> <expect> <want> <out-file>
  local name="$1" rc="$2" expect="$3" want="$4" outf="$5"
  if [ "$expect" = pass ]; then
    if [ "$rc" -eq 0 ]; then
      pass "${RCP_TAG:-#845} rcp case $name: positive control — the canonical publisher is accepted"
    else
      fail "${RCP_TAG:-#845} rcp case $name: expected pass, got rc=$rc"
      sed 's/^/      /' "$outf" | head -4 >&2
    fi
    return
  fi
  if [ "$rc" -eq 0 ]; then
    fail "${RCP_TAG:-#845} rcp case $name: expected the fence to reject this shape, got rc=0"
  elif [ -n "$want" ] && ! grep -qF -- "$want" "$outf"; then
    fail "${RCP_TAG:-#845} rcp case $name: rejected, but not for its own reason (wanted: $want)"
    grep '^FAIL' "$outf" | sed 's/^/      /' | head -3 >&2
  else
    pass "${RCP_TAG:-#845} rcp case $name: the fence rejects it, naming the right cause"
  fi
}

# ── Document-level preconditions ──────────────────────────────────────
# These three guard the whole tier: each one, unreported, would leave every
# assertion below scoped to nothing and printing PASS. They exit before the
# `[rcp ...]` tags exist, so the needle is the message itself.
rcp_case doc-unparseable 's{^on:$}{on:\n  bad: [unclosed}m' \
  fail 'does not parse as YAML'
rcp_case doc-root-not-mapping 's{\A.*\z}{- just\n- a\n- list\n}s' \
  fail 'parses to a non-mapping root'
rcp_case doc-jobs-not-mapping 's{^jobs:$}{jobs: []\njobs_relocated:}m' \
  fail 'has no jobs: mapping'
# The loader's own two guards, which nothing else reaches. A DUPLICATE key is
# the sharper one: yaml.safe_load keeps the LAST, so a second `jobs:` would
# let this fence inspect a definition Actions never runs — it rejects
# duplicates outright. A COMPLEX (non-scalar) key is unhashable and would
# abort construction with a traceback rather than a named verdict.
rcp_case doc-duplicate-key \
  's{\z}{jobs:\n  extra:\n    runs-on: ubuntu-latest\n}s' \
  fail 'duplicate mapping key'
rcp_case doc-complex-key \
  's{^jobs:$}{? [complex, key]\n: unreachable\njobs:}m' \
  fail 'complex) mapping key'

# ── A0 — the two-phase job split, which is the SCOPE of most assertions ──
# Deleting one of the two jobs does not merely lose a property: it empties
# the scope of the permission, queue, groupless and head-binding-env
# assertions below, so it has to be reported rather than left to produce a
# run that inspects nothing and prints PASS.
rcp_case job-missing 's{^  publish:\n}{  publish-renamed:\n}m' \
  fail 'the publisher has no'
# A job key that parses to something other than a mapping is the same
# emptied scope with a different spelling.
rcp_case job-not-mapping 's{^  publish:$}{  publish: ["not-a-mapping"]\n  publish-relocated:}m' \
  fail 'does not parse to a mapping'

# ── A13 — the top-level key vocabulary, and the `on` key's exact spelling ──
#
# These four are the regression guard for the cross-agent P1 that found the
# whole trigger tier vacuous against a legal-looking respelling. PyYAML
# applies YAML 1.1 boolean resolution, so `on`, `On`, `ON` and `true` all
# construct to one indistinguishable key; Actions is case-sensitive and reads
# the exact string `on`. A checker that accepted any of those spellings
# passed a document Actions carries NO trigger definition for.
#
# 1. `On:` — the respelling itself. Actions sees no `on` key at all.
rcp_case on-capitalised 's{^on:$}{On:}m' \
  fail 'has no `on:` mapping under that exact'
# 2. `true:` ALONGSIDE a correct `on:` — the resolved-key COLLISION, and the
#    sharpest of the four. The appended block is a valid-looking copy of the
#    real trigger set, so under value-keyed loading `safe_load` kept the LAST
#    of the two colliding keys and every assertion below inspected the
#    APPENDED block while Actions read (or rejected) the real one. Keying on
#    raw scalar text makes them two distinct keys, and the pinned vocabulary
#    is what reports the second.
rcp_case on-true-collision \
  's{\z}{true:\n  workflow_run:\n    workflows: ["Merge Clearance Gate"]\n    types: [requested, in_progress, completed]\n  repository_dispatch:\n    types: [merge-clearance-recheck, required-check-republish]\n}s' \
  fail 'top-level keys are'
# 3. Any other extra top-level key. `run-name` is a real Actions key, which is
#    the point: the claim is not "this key is invalid", it is "the publisher's
#    top-level shape changed and no other assertion here would have seen it".
rcp_case toplevel-extra-key 's{^on:$}{run-name: publisher\non:}m' \
  fail 'top-level keys are'
# 3b. The same assertion, on the shape that motivates it beyond the `on` key.
#     A WORKFLOW-level `concurrency:` block queues both jobs — including the
#     one A10 requires to stay groupless — and A10 is scoped to the `open` job
#     alone, so it cannot see a block placed a level up. This is a live Codex
#     P2 on this PR, closed here by the vocabulary pin rather than by a second
#     scoped assertion; the case exists so that coverage is asserted instead of
#     incidental.
rcp_case toplevel-concurrency \
  's{^permissions:$}{concurrency:\n  group: rcp-all\n  cancel-in-progress: false\npermissions:}m' \
  fail 'top-level keys are'
# 4. Non-vacuity in the other direction: `"on":` is the SAME key to Actions,
#    so a fence that reddened on it would be trading the leak for a false
#    positive on a legal respelling.
rcp_case on-quoted 's{^on:$}{"on":}m' pass

# ── A9 — the trigger set, which is two ABSENCES as much as two presences ──
# workflow_dispatch runs the SELECTED ref's copy of the file, so a PR branch
# could be run with checks: write — P1a through the manual path.
rcp_case trig-dispatch \
  's{^  repository_dispatch:$}{  workflow_dispatch:\n  repository_dispatch:}m' \
  fail "the publisher's triggers are"
# schedule stays absent until PR 4: the parent's */15 cron already reaches
# this file through the workflow_run chain, so an own cron would run a
# second full-fleet pass every interval.
rcp_case trig-schedule \
  's{^  repository_dispatch:$}{  schedule:\n    - cron: "*/15 * * * *"\n  repository_dispatch:}m' \
  fail "the publisher's triggers are"
# in_progress is the RERUN cue — a rerun re-uses the run, so `requested`
# never re-fires and the re-evaluation window would carry no pending cover.
rcp_case trig-types \
  's{types: \[requested, in_progress, completed\]}{types: [requested, completed]}' \
  fail 'workflow_run types are'
# An `on:` that is not a mapping has no triggers to inspect; unreported it
# would take the whole trigger tier with it.
rcp_case trig-on-absent \
  's{^on:$}{on: just-a-string\non_relocated:}m' \
  fail 'has no `on:` mapping'
# required-check-republish is the operator break-glass and the only
# on-demand remedy the two sibling contexts have ever had; dropping it is
# silent until someone needs it.
rcp_case trig-rd-types \
  's{types: \[merge-clearance-recheck, required-check-republish\]}{types: [merge-clearance-recheck]}' \
  fail 'repository_dispatch types are'

# Each trigger's mapping is pinned WHOLE, because the dangerous additions
# leave every checked value intact. `branches` / `branches-ignore` filter on
# the PARENT run's head branch, so this mutation keeps `workflows:` and
# `types:` exactly as the fence wants them while no PR-head delivery ever
# reaches the publisher again — requested, in_progress and completed all
# stop, holds are neither opened nor retired, and the three contexts sit
# pending or stale indefinitely (cross-agent P1 on #974). An absence has no
# positive spelling to test for, so an exact key set is the only assertion
# that can carry one.
rcp_case wr-branches \
  's{^(    types: \[requested, in_progress, completed\])$}{    branches: [main]\n$1}m' \
  fail "workflow_run's keys are"
rcp_case rd-extra-key \
  's{^(    types: \[merge-clearance-recheck, required-check-republish\])$}{    branches: [main]\n$1}m' \
  fail "repository_dispatch's keys are"
# A trigger that parses to something other than a mapping empties the scope
# of every assertion above it — the same vacuity as a missing `on:`, one
# level down.
rcp_case wr-not-mapping \
  's{^  workflow_run:$}{  workflow_run: []\n  workflow_run_relocated:}m' \
  fail '[rcp trigger set] workflow_run is'
rcp_case rd-not-mapping \
  's{^  repository_dispatch:$}{  repository_dispatch: []\n  repository_dispatch_relocated:}m' \
  fail '[rcp trigger set] repository_dispatch is'

# ── A6 — the parent name is verified against the parent FILE ───────────
# workflow_run matches the parent's exact top-level name:, so a rename on
# either side orphans every event-driven publish — silently, because a
# workflow that never fires looks identical to one that finds nothing to do.
rcp_case parent-name \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: ["Merge Clearance Gate Renamed", "repo-lint"]}' \
  fail 'workflow_run.workflows is'

# A rename is only HALF the shape. The parent name is read out of the
# parent FILE, so it is None in two different situations: the file did not
# load, and the file loaded fine but declares no top-level `name:`. Under
# one `is not None` guard only the first is reported and the second skips
# the comparison entirely — so DELETING one line from the parent disarms
# A6 instead of tripping it. That deletion is the worse half: Actions then
# names the parent after its PATH, `workflows: ["Merge Clearance Gate"]`
# matches no workflow at all, and every event-driven publish is orphaned.
# These cases mutate the PARENT rather than the publisher, so they need
# the parent-path argument rcp_run already takes.
rcp_parent_case() {  # <name> <perl-program-on-parent> <expect> [needle]
  local name="$1" prog="$2" expect="$3" want="${4:-}" f p rc
  f="$RCP_DIR/wf-$name.yml"
  p="$RCP_DIR/parent-$name.yml"
  cp "$RCP_WF" "$f"
  perl -0777 -pe "$prog" "$RCP_WFDIR/merge-clearance-gate.yml" > "$p"
  if cmp -s "$RCP_WFDIR/merge-clearance-gate.yml" "$p"; then
    fail "#845 rcp case $name: the parent mutation changed nothing — anchor drifted"
    return
  fi
  rc=$(rcp_run "$f" "$RCP_WFDIR" "$p")
  rcp_verdict "$name" "$rc" "$expect" "$want" "$f.out"
}

# <name> <perl-program-on-publisher> <perl-program-on-parent> <expect> [needle]
# Mutates both halves of a cross-file assertion. A fixture that only changes
# one side cannot prove type validation: the old Python comparison accepted a
# list-valued parent name only when the publisher carried the matching nested
# list too.
rcp_parent_pair_case() {
  local name="$1" pub_prog="$2" parent_prog="$3" expect="$4" want="${5:-}" f p rc
  f="$RCP_DIR/wf-$name.yml"
  p="$RCP_DIR/parent-$name.yml"
  perl -0777 -pe "$pub_prog" "$RCP_WF" > "$f"
  perl -0777 -pe "$parent_prog" "$RCP_WFDIR/merge-clearance-gate.yml" > "$p"
  if cmp -s "$RCP_WF" "$f" || cmp -s "$RCP_WFDIR/merge-clearance-gate.yml" "$p"; then
    fail "#845 rcp case $name: a paired mutation changed nothing — anchor drifted"
    return
  fi
  rc=$(rcp_run "$f" "$RCP_WFDIR" "$p")
  rcp_verdict "$name" "$rc" "$expect" "$want" "$f.out"
}

# The needle is the MISSING-name message, not the bare `[rcp parent name]`
# tag, because the tag alone does not discriminate: a blank name already
# tripped the rename comparison, and a case that accepts either message
# would pass against the very fence that carries the hole.
rcp_parent_case parent-name-missing 's{^name: Merge Clearance Gate\n}{}m' \
  fail 'declares no usable top-level name:'
# An empty name: is the same orphaning with a different spelling — YAML
# reads it as "" rather than None, so an `is None` test alone still lets it
# through while Actions still falls back to the path. It has to be reported
# as a MISSING name; the rename message the comparison used to emit names
# the wrong cause and sends a maintainer looking for a mismatch.
rcp_parent_case parent-name-blank 's{^name: Merge Clearance Gate$}{name: ""}m' \
  fail 'declares no usable top-level name:'
# Actions requires a scalar parent name and a list of scalar workflow names.
# The old `list(listed) == [parent_name]` comparison accepted matching nested
# lists, even though that trigger cannot deliver the publisher at all.
rcp_parent_pair_case parent-name-nonscalar \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: [[Merge Clearance Gate], "repo-lint"]}' \
  's{^name: Merge Clearance Gate$}{name: [Merge Clearance Gate]}m' \
  fail 'declares no usable top-level name:'
# `workflows:` itself must be a list of strings. A one-character scalar name
# was another old false clear: `list("M") == ["M"]` held even though Actions
# treats the scalar as an invalid trigger value.
rcp_parent_pair_case workflow-name-not-list \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: M}' \
  's{^name: Merge Clearance Gate$}{name: M}m' \
  fail 'not a list'
# The third outcome, and the regression guard for the round-1 fix: an
# UNREADABLE parent must report the load failure and NOT also report a
# missing name. Tracking the load outcome separately from the name it
# yields is what distinguishes the two; conflating them is what let a
# one-line deletion disarm A6 in the first place.
rcp_parent_case parent-unreadable 's{^name: Merge Clearance Gate$}{name: [unclosed}m' \
  fail 'could not read'

# ── A2 — head bindings, as an allowlist over every binding ─────────────
# The catastrophe: on a workflow_run run github.sha is the DEFAULT BRANCH's
# last commit, so ONE such binding makes all three contexts absent on every
# PR head, fleet-wide, permanently, with no partial degradation.
rcp_case head-env \
  's{HEAD_SHA: \$\{\{ github.event.workflow_run.head_sha \}\}}{HEAD_SHA: \$\{\{ github.sha \}\}}' \
  fail 'binds HEAD_SHA to'
# The publish job's own event binding — the second half of the same
# assertion, which had no case and could only have failed on the `open` job.
rcp_case head-env-publish \
  's{RUN_HEAD: \$\{\{ github.event.workflow_run.head_sha \}\}}{RUN_HEAD: \$\{\{ github.sha \}\}}' \
  fail 'binds RUN_HEAD to'
# PRESENCE, not just value. Guarded on `if name in env`, the assertion above
# fires only where the key already exists, so DELETING it disarmed the check
# instead of tripping it — the A6 defect in a second place. The shell-side
# allowlist cannot cover the gap: the POST still names `$HEAD_SHA`, which is
# allowlisted, the site count is unchanged at five, and the publisher would
# open every hold on an empty head_sha.
rcp_case head-env-absent \
  's{^          HEAD_SHA: \$\{\{ github.event.workflow_run.head_sha \}\}\n}{}m' \
  fail 'declares no HEAD_SHA'
# A binding on an unrelated step does not reach the shell that POSTS the
# check run. A job-wide scan accepted this relocation, so the canonical
# consuming step is now part of the assertion's scope.
rcp_case head-env-relocated \
  's{(      - name: Open pending entries on the event head\n)}{      - name: Decoy head binding\n        env:\n          HEAD_SHA: \$\{\{ github.event.workflow_run.head_sha \}\}\n        run: echo decoy\n$1}s; s{(      - name: Open pending entries on the event head\n.*?\n)          HEAD_SHA: [^\n]*\n}{$1}sm' \
  fail 'consuming step'
# A denylist of wrong spellings does not terminate (#849): this case uses a
# binding that is neither github.sha nor any spelling a denylist would carry,
# and it must still be refused for being off-allowlist.
rcp_case head-post \
  's{-f head_sha="\$HEAD_SHA"}{-f head_sha="\$GITHUB_SHA"}' \
  fail 'a check-run POST binds head_sha='

# The allowlist has to be an allowlist over BINDING SITES, not over one
# lexical arrangement of flag, space and quote. The first version matched
# only `-f\s+head_sha=`, and these three legal gh-CLI equivalents each bound
# $GITHUB_SHA — the exact catastrophe A2 names — while the fence stayed
# green. The quoted-whole-argument form is the publisher's OWN prevailing
# style (every `output[...]` argument is written `-f "key=value"`), so it is
# the spelling a maintainer reaches for first.
rcp_case head-post-quoted-arg \
  's{-f head_sha="\$HEAD_SHA" \\}{-f "head_sha=\$GITHUB_SHA" \\}' \
  fail 'a check-run POST binds head_sha='
rcp_case head-post-typed-flag \
  's{-f head_sha="\$HEAD_SHA" \\}{-F head_sha="\$GITHUB_SHA" \\}' \
  fail 'a check-run POST binds head_sha='
rcp_case head-post-long-flag \
  's{-f head_sha="\$HEAD_SHA" \\}{--field head_sha="\$GITHUB_SHA" \\}' \
  fail 'a check-run POST binds head_sha='
# Non-vacuity in the other direction: judging the VALUE, not the spelling.
# A respelled site that still binds an allowlisted variable is legal, and a
# fence that reddened on it would be trading one leak for a false positive.
rcp_case head-post-respelled-legal \
  's{-f head_sha="\$HEAD_SHA" \\}{-f "head_sha=\$HEAD_SHA" \\}' \
  pass
# The count is pinned alongside the allowlist so a NEW POST cannot arrive
# without its head binding being read — an added site binds an allowlisted
# variable here, and must still be refused until the count moves in the same
# diff.
rcp_case head-post-count \
  's{^([ \t]*-f head_sha="\$HEAD_SHA" \\)$}{$1\n$1}m' \
  fail '[rcp head binding count]'
# COMMENT STRIPPING — three cases, because `strip_shell_comments` is two
# regexes and they cover different columns. The publisher documents its
# design in prose right beside the code (#689), so an unstripped scan reads
# the explanation as if it were the implementation.
#
# Each case below was verified to DISCRIMINATE by disabling one regex in a
# copy of the fence and confirming the case flips; a case that stays green
# against a broken fence is not coverage.
#
# 1. Removal direction: commenting a binding site out must drop the count to
#    0. Unstripped, the count would still read 1 and the fence would go
#    green while the site was gone — certifying a shape it never saw.
rcp_case head-comment-full \
  's{^([ \t]*)(-f head_sha="\$HEAD_SHA" \\)$}{$1# $2}m' \
  fail '[rcp head binding count]'
# 2. Addition direction, INLINE (`[ \t]#` — a comment after code), and it
#    must PASS: a commented-out off-allowlist binding is prose, not a
#    binding. Unstripped it reads as an additional site binding $GITHUB_SHA and
#    trips both the allowlist and the count — a false positive on a file
#    whose own style is to explain each POST beside it.
rcp_case head-comment-inline \
  's{^([ \t]*-f head_sha="\$HEAD_SHA" \\)$}{$1 # -f head_sha="\$GITHUB_SHA"}m' \
  pass
# 3. Addition direction, COLUMN 0 (`^[ \t]*#` — a whole-line comment). This
#    is the case the inline regex cannot cover: it requires whitespace
#    before the `#`, so an unindented comment reaches the scanner untouched.
#    The publisher carries exactly this shape — top-level banner comments
#    explaining the head-binding rules, including the wrong spellings.
rcp_case head-comment-toplevel \
  's{^(on:)$}{# -f head_sha="\$GITHUB_SHA"\n$1}m' \
  pass
# The github.sha backstop is matched case-insensitively; a backstop evaded by
# pressing shift is not one. Mutated on a NEUTRAL env key so only the
# backstop — not the HEAD_SHA/RUN_HEAD binding assertion — can produce the
# verdict.
rcp_case head-sha-case \
  's{PARENT_RUN_ID: \$\{\{ github.event.workflow_run.id \}\}}{PARENT_RUN_ID: \$\{\{ GitHub.Sha \}\}}' \
  fail 'the publisher references github.sha'

# ── A4a — both phase jobs keep their pinned eligibility shape ──────────
#
# The previous version of this assertion screened `publish`'s `if:` for
# literal-false spellings, and a cross-agent P1 on #974 found it vacuous in
# three directions at once. Each of the five cases below is one of those
# directions; the first is the only one the old shape caught.
#
# 1. A literal-false condition (what the screen did catch).
rcp_case publish-falsy \
  's{^    if: >-\n      github.event_name != .workflow_run. \|\|\n(      .*\n)+?(?=    runs-on:)}{    if: \$\{\{ false \}\}\n}m' \
  fail '[rcp job eligibility]'
# 2. A NON-literal condition Actions can never satisfy. No falsiness screen
#    terminates against this class: an event name that never occurs is one
#    spelling of infinitely many, which is why the condition is pinned
#    verbatim instead of screened.
rcp_case publish-impossible \
  's{^    if: >-\n      github.event_name != .workflow_run. \|\|\n(      .*\n)+?(?=    runs-on:)}{    if: github.event_name == \x27never-an-event\x27\n}m' \
  fail '[rcp job eligibility]'
# 3. DELETING the `if:`. The screen was guarded on the key's presence, so a
#    one-line deletion disarmed it — the identical defect A6 carried. The
#    publisher would then publish on `requested` too, on a head phase 1 has
#    not finished claiming.
rcp_case publish-if-absent \
  's{^    if: >-\n      github.event_name != .workflow_run. \|\|\n(      .*\n)+?(?=    runs-on:)}{}m' \
  fail '[rcp job eligibility]'
# 4. The `open` job, which the screen never looked at AT ALL. Drifting its
#    condition to the publish cue means no hold is ever opened: every
#    verdict lands with no pending cover and a dropped delivery leaves the
#    previous green standing.
rcp_case open-if-drift \
  's{\(github.event.action == \x27requested\x27}{(github.event.action == \x27completed\x27}' \
  fail '[rcp job eligibility]'
# 5. Deleting `open`'s condition, the same disarm one job over.
rcp_case open-if-absent \
  's{^    if: >-\n(      .*\n)+?    runs-on:}{    runs-on:}m' \
  fail '[rcp job eligibility]'

# `needs:` is pinned ABSENT on both, and it is the sharper half of the same
# finding: it leaves every value the fence reads unchanged. The two phase
# jobs run on DISJOINT deliveries, so on a `completed` delivery `open` skips
# — and a skipped dependency skips its dependent, so `publish` never runs,
# no verdict is ever published, and every hold phase 1 opened stays pending.
rcp_case publish-needs \
  's{^(  publish:\n    name: publish\n)}{$1    needs: open\n}m' \
  fail 'declares needs:'
rcp_case open-needs \
  's{^(  open:\n    name: open\n)}{$1    needs: publish\n}m' \
  fail 'declares needs:'
# A per-HEAD group leaves the sweep and dispatch paths outside the
# serialization entirely, which is the stale-restore the fixed queue closes.
rcp_case publish-group \
  's{group: rcp-publish}{group: rcp-publish-\$\{\{ github.event.workflow_run.head_sha \}\}}' \
  fail 'concurrency.group is'
rcp_case publish-cancel \
  's{cancel-in-progress: false}{cancel-in-progress: true}' \
  fail 'concurrency.cancel-in-progress is'
# The concurrency mapping is pinned WHOLE, like the trigger mappings: Actions
# permits only `group` and `cancel-in-progress` in a job concurrency block, so
# a third key — a typo, or one copied from the workflow level — invalidates
# the publisher's own definition, and an invalid workflow refreshes nothing.
# Reading only the two keys the fence names left it silent about the rest.
rcp_case publish-conc-extra-key \
  's{^(      cancel-in-progress: false)$}{$1\n      cancel-in-progres: false}m' \
  fail "concurrency's keys are"
# No queue at all is the same stale-restore as the wrong queue, and it is
# reached by DELETING rather than editing — the direction a group/cancel
# case cannot cover.
rcp_case publish-noconc \
  's{^    concurrency:\n      group: rcp-publish\n      cancel-in-progress: false\n}{}m' \
  fail 'has no concurrency mapping'

# ── A10 — the open job stays groupless ────────────────────────────────
# Queued, the hold waits behind a mid-flight stale pass: the write order is
# reversed but a post-green window stays open until the queued job reaches a
# runner (cross-agent round 3 on #867, superseding the round-2 queue-join).
rcp_case open-group \
  's{^    runs-on: ubuntu-latest\n(    # GROUPLESS)}{    runs-on: ubuntu-latest\n    concurrency:\n      group: rcp-open\n$1}m' \
  fail '[rcp open groupless]'

# #2920 (Phase 4b on #2924): an untolerated fingerprint checkout failure
# would skip the hold-opening step.
rcp_case fp-checkout-strict \
  's{(      - name: Checkout the input-fingerprint library \(#2920\)\n)        continue-on-error: true\n}{$1}' \
  fail '[rcp fingerprint checkout]'

# ── A11 — write scope is job-scoped, never workflow-scoped ────────────
rcp_case perms-actions \
  's{^      actions: read\n      checks: write\n    steps:}{      checks: write\n    steps:}m' \
  fail "job 'open' scope 'actions'"
# The workflow-level grant is P1a in miniature: it hands checks: write to
# every future job added to this file.
rcp_case perms-top \
  's{^permissions:\n  contents: read$}{permissions:\n  contents: read\n  checks: write}m' \
  fail 'grants checks: write at WORKFLOW'
# The floor must be DECLARED, not inherited from a repository setting a
# consumer may not share.
rcp_case perms-top-absent \
  's{^permissions:\n  contents: read\n}{}m' \
  fail 'has no workflow-level permissions'
# A job with no permissions mapping inherits the floor and cannot write
# check runs at all — the publisher silently stops publishing.
rcp_case perms-job-absent \
  's{^    permissions:\n(      .*\n|      #.*\n)+?      checks: write\n}{}m' \
  fail 'declares no permissions mapping'
# checks: read is the one-token inversion: every POST 403s and that path
# quietly stops refreshing all three contexts.
rcp_case perms-job-checks \
  's{^      checks: write$}{      checks: read}m' \
  fail "job 'open' scope 'checks'"

# #1662: every declared scope is required and exact, not only checks/actions.
for permission_job in open publish; do
  permission_scopes="contents pull-requests actions checks"
  if [ "$permission_job" = publish ]; then
    permission_scopes="$permission_scopes issues security-events"
  fi
  for permission_scope in $permission_scopes; do
    rcp_case "permission-$permission_job-$permission_scope-absent" \
      's{(^  '"$permission_job"':\n.*?)^      '"$permission_scope"': [^\n]*\n}{$1}ms' \
      fail "job '$permission_job' scope '$permission_scope'"
  done
  rcp_case "permission-$permission_job-extra" \
    's{(^  '"$permission_job"':\n.*?^    permissions:\n)}{$1      deployments: write\n}ms' \
    fail "job '$permission_job' declares unexpected scope 'deployments'"
done
rcp_case permission-value-drift \
  's{(^  open:\n.*?^      contents:) read}{$1 write}ms' \
  fail "job 'open' scope 'contents'"
rcp_case permission-third-writer \
  's{\z}{\n  extra:\n    runs-on: ubuntu-latest\n    permissions: {checks: write}\n    steps: [{run: echo extra}]\n}s' \
  fail '[rcp extra writer]'
rcp_case permission-third-write-all \
  's{\z}{\n  extra:\n    runs-on: ubuntu-latest\n    permissions: write-all\n    steps: [{run: echo extra}]\n}s' \
  fail '[rcp extra writer]'
rcp_case phase-one-token-absent \
  's{(      - name: Open pending entries on the event head\n.*?)^          GH_TOKEN: [^\n]*\n}{$1}ms' \
  fail 'declares no GH_TOKEN'
rcp_case phase-one-token-drift \
  's{(      - name: Open pending entries on the event head\n.*?)^          GH_TOKEN: [^\n]*}{$1          GH_TOKEN: wrong-token}ms' \
  fail 'binds GH_TOKEN to'

# The phase-1 ordering cases (A3), the success-conclusion count (A8) and
# the read-then-write ordering cases (A12) were REMOVED with their
# assertions, not left as untested prose. Each asserted a property of the
# SHELL by matching its text, and four review rounds on #974 found a new
# spelling of that hole every round — the #849 non-termination signature.
# #977 reinstates all three over a parsed shell AST. A mutation case for an
# assertion that no longer exists is worse than no case: it reads as
# coverage.

# ── A5 — sibling-scoped properties, mutated in the fixture DIR ─────────
#
# A5: deleting the natively-named job does not merge the two lineages, it
# DELETES one — leaving a required context whose only producer is a
# workflow, so a publisher that is absent, renamed, disabled or whose
# workflow_run delivery drops leaves it with NO producer and blocks every
# PR forever, with no partial degradation to warn anyone.
# <name> <shell-run-inside-the-fixture-dir> <expect> [needle]
#
# The publisher itself is re-copied unmutated each time, so only the
# sibling under test can produce the verdict.
rcp_dir_case() {
  local name="$1" prog="$2" expect="$3" want="${4:-}" dir rc
  dir="$RCP_DIR/wfdir-$name"
  rm -rf "$dir"; mkdir -p "$dir"
  cp "$RCP_WFDIR"/*.yml "$dir/"
  ( cd "$dir" && eval "$prog" )
  if diff -q -r "$RCP_WFDIR" "$dir" >/dev/null 2>&1; then
    fail "#845 rcp case $name: the mutation changed nothing — anchor drifted"
    return
  fi
  cp "$RCP_WF" "$dir/required-check-publisher.yml"
  rc=$(rcp_run "$dir/required-check-publisher.yml" "$dir" "$dir/merge-clearance-gate.yml")
  rcp_verdict "$name" "$rc" "$expect" "$want" "$dir/required-check-publisher.yml.out"
}

# #1249: the parsed trigger definition, including alternate YAML spellings.
rcp_dir_case policy-dispatch-block \
  'perl -0777 -i -pe "s{^on:\$}{on:\n  workflow_dispatch:}m" pr-review-policy.yml' \
  fail '[rcp review-policy triggers]'
rcp_dir_case policy-schedule-quoted \
  'perl -0777 -i -pe "s{^on:\$}{\"on\":\n  \"schedule\": [{cron: \"0 * * * *\"}]}m" pr-review-policy.yml' \
  fail 'forbids triggers'
rcp_dir_case policy-dispatch-inline \
  'perl -0777 -i -pe "s{^on:\n.*?(?=^permissions:)}{\"on\": {pull_request: {}, \"workflow_dispatch\": {}}\n\n}ms" pr-review-policy.yml' \
  fail 'forbids triggers'
rcp_dir_case policy-dispatch-list \
  'perl -0777 -i -pe "s{^on:\n.*?(?=^permissions:)}{on: [pull_request, workflow_dispatch]\n\n}ms" pr-review-policy.yml' \
  fail 'forbids triggers'
rcp_dir_case policy-dispatch-scalar \
  'perl -0777 -i -pe "s{^on:\n.*?(?=^permissions:)}{on: workflow_dispatch\n\n}ms" pr-review-policy.yml' \
  fail 'forbids triggers'
rcp_dir_case policy-quoted-safe \
  'perl -0777 -i -pe "s{^on:\$}{\"on\":}m" pr-review-policy.yml' \
  pass
rcp_dir_case policy-list-safe \
  'perl -0777 -i -pe "s{^on:\n.*?(?=^permissions:)}{on: [pull_request]\n\n}ms" pr-review-policy.yml' \
  pass
rcp_dir_case policy-missing \
  'rm pr-review-policy.yml' \
  fail 'cannot be validated'
rcp_dir_case policy-invalid \
  'printf "on: [unclosed\n" > pr-review-policy.yml' \
  fail 'cannot be validated'

# Renaming the natively-named job: the context keeps a producer in name
# only.
rcp_dir_case native-producer \
  'perl -0777 -i -pe "s{^  codex-p1-gate:\$}{  codex-p1-gate-renamed:}m" codex-p1-gate.yml' \
  fail "has no 'codex-p1-gate' job"
# Deleting the whole gate workflow is the same loss by a blunter route, and
# it is the one an assertion scoped to a job inside the file cannot see.
rcp_dir_case native-producer-absent \
  'rm -f codex-p1-gate.yml' \
  fail 'is missing. It owns a required'
# A gate workflow that does not parse produces nothing at all; silently
# skipping it would report a producer the repo does not have.
rcp_dir_case native-producer-unparseable \
  'printf "jobs:\n  x: [unclosed\n" > codex-p1-gate.yml' \
  fail 'does not parse:'
# Branch protection keys on the DISPLAY name, so changing `name:` de-wires
# the native lineage while the job key — and every other check — stays
# green. The quietest of the four.
#
# The name is REPLACED, not inserted. Inserting a second `name:` is a
# duplicate mapping key, which ActionsLoader rejects before the display-name
# comparison is ever reached — so the case went red on the parse branch and
# a bare `[rcp native producer]` needle called that a pass. It proved
# nothing about name drift. Caught only after the needle was sharpened to
# the branch's own message, which is the argument for sharpening them.
rcp_dir_case native-producer-name-drift \
  'perl -0777 -i -pe "s{Codex P1 read-only archive handoff}{Something Else}" codex-p1-gate.yml' \
  fail 'reports as'
# The conditional name reads an output from archive-edited-feedback. Keeping
# the string while dropping `needs` makes the expression unresolved rather
# than safely selecting the read-only handoff name.
rcp_dir_case native-producer-needs-drift \
  'perl -0777 -i -pe "s{needs: \[archive-edited-feedback\]}{needs: []}" codex-p1-gate.yml' \
  fail 'does not need'

rcp_dir_case native-concurrency-merge-clearance \
  'perl -0777 -i -pe "s{^  merge-clearance-gate:\$}{  merge-clearance-gate:\n    concurrency: {group: native, cancel-in-progress: false}}m" merge-clearance-gate.yml' \
  fail '[rcp native concurrency]'
rcp_dir_case native-concurrency-codex \
  'perl -0777 -i -pe "s{^  codex-p1-gate:\$}{  codex-p1-gate:\n    concurrency: {group: native, cancel-in-progress: false}}m" codex-p1-gate.yml' \
  fail '[rcp native concurrency]'
rcp_dir_case native-concurrency-coderabbit \
  'perl -0777 -i -pe "s{^  coderabbit-severity-gate:\$}{  coderabbit-severity-gate:\n    concurrency: {group: native, cancel-in-progress: false}}m" coderabbit-severity-gate.yml' \
  fail '[rcp native concurrency]'
rcp_dir_case native-concurrency-null \
  'perl -0777 -i -pe "s{^  coderabbit-severity-gate:\$}{  coderabbit-severity-gate:\n    concurrency: null}m" coderabbit-severity-gate.yml' \
  fail '[rcp native concurrency]'

rcp_dir_case native-workflow-concurrency-merge-clearance \
  'perl -0777 -i -pe "s{^jobs:\$}{concurrency: {group: native, cancel-in-progress: false}\njobs:}m" merge-clearance-gate.yml' \
  fail '[rcp native workflow concurrency]'
rcp_dir_case native-workflow-concurrency-codex \
  'perl -0777 -i -pe "s{^jobs:\$}{concurrency: {group: native, cancel-in-progress: false}\njobs:}m" codex-p1-gate.yml' \
  fail '[rcp native workflow concurrency]'
rcp_dir_case native-workflow-concurrency-coderabbit \
  'perl -0777 -i -pe "s{^jobs:\$}{concurrency: {group: native, cancel-in-progress: false}\njobs:}m" coderabbit-severity-gate.yml' \
  fail '[rcp native workflow concurrency]'
rcp_dir_case native-workflow-concurrency-null \
  'perl -0777 -i -pe "s{^jobs:\$}{concurrency: null\njobs:}m" coderabbit-severity-gate.yml' \
  fail '[rcp native workflow concurrency]'

# The A7 observer fixture is REMOVED because the assertion it exercised was
# wrong, not merely under-powered. GitHub documents the cap as three levels
# of CHAINED workflows, illustrated as A → B → C → D → E → F where "E and F
# will not be run" — so C runs. The directly-triggered Merge Clearance Gate
# is A, the publisher is B, and an observer of the publisher is C: inside
# the cap. The fixture asserted a truncation that does not occur.

# ── Consumer posture — the #845 ordering constraint, as a test ─────────
#
# The fence travels in the scripts/ci/ kit; the publisher is a separate
# manifest canonical entry. A consumer that has the wrapper and not yet the
# workflow is mid-rollout, and this is the assertion that keeps it from
# reddening nine consumers' lint. The mergepath direction is the other half:
# there, the same absence is a deleted single writer and must be loud.
RCP_CONSUMER="$RCP_DIR/consumer"
mkdir -p "$RCP_CONSUMER/scripts/ci" "$RCP_CONSUMER/scripts/lib" "$RCP_CONSUMER/.github/workflows"
cp "$RCP_CHECK" "$RCP_CONSUMER/scripts/ci/check_required_check_publisher"
cp "$ROOT/scripts/lib/ci-check-modes.sh" "$RCP_CONSUMER/scripts/lib/ci-check-modes.sh"
set +e
OUT=$(cd "$RCP_CONSUMER" && ./scripts/ci/check_required_check_publisher 2>&1)
RC=$?
set -e
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "SKIP (consumer checkout"; then
  pass "#845 rcp consumer: publisher + hub marker both absent → SKIP exit 0 (no consumer lint red)"
else
  fail "#845 rcp consumer: expected SKIP exit 0 on a consumer-shaped tree; got rc=$RC"
  printf '%s\n' "$OUT" | sed 's/^/      /' | head -4 >&2
fi

RCP_HUB="$RCP_DIR/hub-missing"
mkdir -p "$RCP_HUB/scripts/ci" "$RCP_HUB/scripts/lib" "$RCP_HUB/.github/workflows"
cp "$RCP_CHECK" "$RCP_HUB/scripts/ci/check_required_check_publisher"
cp "$ROOT/scripts/lib/ci-check-modes.sh" "$RCP_HUB/scripts/lib/ci-check-modes.sh"
printf '#!/usr/bin/env bash\n' > "$RCP_HUB/scripts/sync-to-downstream.sh"
set +e
OUT=$(cd "$RCP_HUB" && ./scripts/ci/check_required_check_publisher 2>&1)
RC=$?
set -e
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -q "mergepath misconfig"; then
  pass "#845 rcp hub: publisher absent with the hub marker present → FAIL (deleted single writer)"
else
  fail "#845 rcp hub: expected a loud FAIL when the publisher is missing on the hub; got rc=$RC"
  printf '%s\n' "$OUT" | sed 's/^/      /' | head -4 >&2
fi

# ── Positive control, LAST ────────────────────────────────────────────
# Placed after every mutation so a fence that had degenerated into
# "accept everything" is already visible above rather than hidden behind a
# single green line.
rcp_case positive-control '' pass

fi  # end Test 25 gating

# ---------------------------------------------------------------------------
# Test 26 (#1080): non_reviewer_identities — an approval from a declared
# non-reviewer must not satisfy branch protection, on EVERY lane.
#
# Regression origin: nathanpaynedotcom#668. A stale agent->1Password-item map
# handed a local Codex session the nathanpayne-robot CI token, which posted two
# APPROVED reviews on a one-approval repo. The PR read APPROVED/CLEAN and this
# gate passed, because it was an ordinary under-threshold PR and the existing
# identity arms only run on the Dependabot and external-review lanes.
# ---------------------------------------------------------------------------
ROBOT=nathanpayne-robot

make_scratch_nonrev() {  # <non_reviewer_block_body_or_empty>
  local denied=$1 dir
  dir=$(mktemp -d "$WORKDIR/scratch.XXXXXX")
  mkdir -p "$dir/.github"
  cat >"$dir/.github/review-policy.yml" <<EOF
author_identity: nathanjohnpayne
external_review_threshold: 300

available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex
EOF
  [ -z "$denied" ] || printf '\nnon_reviewer_identities:\n%s\n' "$denied" >>"$dir/.github/review-policy.yml"
  cat >>"$dir/.github/review-policy.yml" <<EOF

codex:
  bot_login: "chatgpt-codex-connector[bot]"
  external_review_gate:
    enabled: false

dependabot:
  reviewer_gate:
    enabled: false
EOF
  echo "$dir"
}

nonrev_case() {  # <name> <denied_block> <reviews_json> <expect: block|pass> [extra policy line]
  local name=$1 denied=$2 reviews=$3 expect=$4 extra=${5:-}
  local scratch fpr frev out rc
  scratch=$(make_scratch_nonrev "$denied")
  [ -z "$extra" ] || printf '\n%s\n' "$extra" >>"$scratch/.github/review-policy.yml"
  fpr=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne")
  frev=$(make_reviews_fixture "$reviews")
  set +e
  out=$(FIXTURE_PR="$fpr" FIXTURE_REVIEWS="$frev" run_gate "$scratch" 99 owner/repo 2>&1)
  rc=$?
  set -e
  case "$expect" in
    block|pass) ;;
    *) fail "#1080: $name -> test bug: unknown expectation '$expect'"; return ;;
  esac
  if [ "$expect" = block ]; then
    if [ "$rc" = 1 ] && printf '%s' "$out" | grep -q "non-reviewer"; then
      pass "#1080: $name -> BLOCKED"
    else
      fail "#1080: $name -> expected rc=1 naming a non-reviewer; got rc=$rc"
      printf '%s\n' "$out" | sed 's/^/      /' | head -4 >&2
    fi
  else
    if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q "PASS"; then
      pass "#1080: $name -> PASS"
    else
      fail "#1080: $name -> expected rc=0 PASS; got rc=$rc"
      printf '%s\n' "$out" | sed 's/^/      /' | head -4 >&2
    fi
  fi
}

DENY="  - $ROBOT"

echo
echo "--- Test 26 (#1080): non-reviewer approvals"

# 26a — the #668 shape itself, on the lane that had no identity check at all.
nonrev_case "ordinary PR, robot APPROVED on HEAD" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" block

# 26b — NOT HEAD-pinned, and this case previously asserted the opposite.
# Whether an older approval still counts is decided by dismiss_stale_reviews,
# which the gate cannot see; with it OFF the non-reviewer only has to approve
# and then push to slip past a HEAD-pinned check. Codex caught this on #1080 —
# the original 26b encoded the bug, and the mutation test dutifully proved the
# bug was load-bearing.
nonrev_case "robot APPROVED on an OLD sha (survives a push)" "$DENY" \
  "$(jq -n --arg old "$OLD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$old,submitted_at:"2026-08-22T04:46:19Z"}]')" block

# 26b2 — the remediation path: a push under dismiss_stale_reviews flips the
# older approval to DISMISSED, which must clear the gate even though the
# dismissal is recorded against the earlier commit.
nonrev_case "robot approval DISMISSED on an OLD sha" "$DENY" \
  "$(jq -n --arg old "$OLD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"DISMISSED",commit_id:$old,submitted_at:"2026-08-22T04:46:19Z"}]')" pass

# 26b3 — a later CHANGES_REQUESTED on a newer commit supersedes an older
# approval, so nothing stands.
nonrev_case "robot APPROVED old, CHANGES_REQUESTED newer" "$DENY" \
  "$(jq -n --arg old "$OLD_SHA" --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$old,submitted_at:"2026-08-22T04:46:19Z"},
     {user:{login:$who},state:"CHANGES_REQUESTED",commit_id:$sha,submitted_at:"2026-08-22T05:10:00Z"}]')" pass

# 26c — dismissing the approval is the remediation, so it must clear the gate.
nonrev_case "robot APPROVED then DISMISSED on HEAD" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"DISMISSED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" pass

# 26d — a later COMMENTED review must NOT mask a standing approval. GitHub does
# not let a comment supersede an approval, and neither may the collapse here.
nonrev_case "robot APPROVED then later COMMENTED on HEAD" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"},
     {user:{login:$who},state:"COMMENTED",commit_id:$sha,submitted_at:"2026-08-22T05:00:00Z"}]')" block

# 26e — an allow-listed reviewer is untouched by the deny-list.
nonrev_case "allow-listed reviewer APPROVED on HEAD" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" '
    [{user:{login:"nathanpayne-claude"},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" pass

# 26f — a repo that has not adopted the key is unaffected, not broken.
nonrev_case "key absent, robot APPROVED on HEAD" "" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" pass

# 26g — the query mode must keep answering its own narrow question. Folding an
# identity verdict into that boolean would change what its callers asked.
SCRATCH=$(make_scratch_nonrev "$DENY")
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
  [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" \
  run_gate "$SCRATCH" --derive-external-requiredness 99 owner/repo 2>/dev/null)
RC=$?
set -e
if [ "$RC" = 0 ] && { [ "$OUT" = "true" ] || [ "$OUT" = "false" ]; }; then
  pass "#1080: query mode still prints a bare boolean despite a non-reviewer approval"
else
  fail "#1080: query mode expected rc=0 and a bare true/false; got rc=$RC out='$OUT'"
fi

# 26h — a key present with a YAML FLOW list parses to nothing under the block
# reader, which is indistinguishable from an absent key. Treating it as absent
# is a silent fail-OPEN: the repo looks like it declared its service account
# and gets no protection. The gate must refuse to run instead. (Codex #1080.)
SCRATCH=$(make_scratch_nonrev "")
printf '\nnon_reviewer_identities: [%s]\n' "$ROBOT" >>"$SCRATCH/.github/review-policy.yml"
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne")
FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
  [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')")
set +e
OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
RC=$?
set -e
if [ "$RC" = 2 ] && printf '%s' "$OUT" | grep -q "cannot parse"; then
  pass "#1080: flow-list non_reviewer_identities fails closed (rc=2) instead of silently passing"
else
  fail "#1080: flow-list key expected rc=2 naming the parse failure; got rc=$RC"
  printf '%s\n' "$OUT" | sed 's/^/      /' | head -4 >&2
fi

# 26j — an EMPTY flow list is the documented inert configuration, not an
# unsupported value. Treating `non_reviewer_identities: []` as unparseable
# would exit 2 on EVERY PR in a repo that wrote the legitimate empty form —
# a required gate permanently red. (Codex #1080, round 3.)
for _empty in "[]" "[ ]"; do
  SCRATCH=$(make_scratch_nonrev "")
  printf '\nnon_reviewer_identities: %s\n' "$_empty" >>"$SCRATCH/.github/review-policy.yml"
  FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne")
  FIXTURE_REVIEWS=$(make_reviews_fixture "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')")
  set +e
  OUT=$(FIXTURE_PR="$FIXTURE_PR" FIXTURE_REVIEWS="$FIXTURE_REVIEWS" run_gate "$SCRATCH" 99 owner/repo 2>&1)
  RC=$?
  set -e
  if [ "$RC" = 0 ] && printf '%s' "$OUT" | grep -q "PASS"; then
    pass "#1080: empty flow list '$_empty' is inert, not a fail-closed error"
  else
    fail "#1080: empty flow list '$_empty' expected rc=0 PASS; got rc=$RC"
    printf '%s\n' "$OUT" | sed 's/^/      /' | head -4 >&2
  fi
done

# 26i — the inverse control: a correctly-written block list must NOT trip the
# fail-closed path, or every repo breaks.
nonrev_case "block-list key parses and gates normally" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$ROBOT" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" block

# 26k-26n (#2726) — the CI app that may resolve threads is never counted as an
# approval. REST review payloads carry the `[bot]` login, the form the policy
# declares. Declared in non_reviewer_identities (the configuration the
# identity mode requires), its approval blocks like any service account's.
CI_APP='mergepath-ci[bot]'
CI_APP_LINE="thread_resolution_ci_app_identity: \"$CI_APP\""
nonrev_case "configured CI app, declared a non-reviewer, APPROVED on HEAD" "$DENY
  - $CI_APP" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$CI_APP" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" block "$CI_APP_LINE"
# Defense in depth: even a policy that names the app but forgot to declare it
# (which the identity mode refuses to run with) never lets its approval count,
# with the deny-list present but missing it, or absent altogether.
nonrev_case "configured CI app NOT declared a non-reviewer, APPROVED on HEAD" "$DENY" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$CI_APP" '
    [{user:{login:$who},state:"APPROVED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" block "$CI_APP_LINE"
nonrev_case "configured CI app, no non_reviewer_identities key, APPROVED on an OLD sha" "" \
  "$(jq -n --arg old "$OLD_SHA" --arg who "$CI_APP" '
    [{user:{login:$who},state:"APPROVED",commit_id:$old,submitted_at:"2026-08-22T04:46:19Z"}]')" block "$CI_APP_LINE"
# Its thread-resolution marker replies are review comments, never an approval.
nonrev_case "configured CI app with only a COMMENTED review" "$DENY
  - $CI_APP" \
  "$(jq -n --arg sha "$HEAD_SHA" --arg who "$CI_APP" '
    [{user:{login:$who},state:"COMMENTED",commit_id:$sha,submitted_at:"2026-08-22T04:46:19Z"}]')" pass "$CI_APP_LINE"

# ---------------------------------------------------------------------------
# Test 27 (#2167): event-driven lint fan-in and no runner-held waiting.
#
# Three checks changed together, and each new assertion gets the mutation
# that proves it is armed:
#
#   * scripts/ci/check_required_check_publisher — the publisher now lists
#     repo-lint as its second workflow_run parent. A6 pins the parent list
#     whole, in order, against BOTH parent files; A4a pins the two job
#     conditions that split the deliveries (open: gate parent only; publish:
#     a repo-lint parent only for a `pull_request` lint run — the main-SHA
#     confounder, where a merge floods push-to-main lint completions whose
#     head_sha is main's tip); A14 rejects a runner-held wait loop.
#   * scripts/ci/check_merge_clearance_gate — the gate workflow must NOT grow
#     its own workflow_run (the fan-in is the publisher's), and must carry no
#     wait loop.
#   * scripts/ci/check_auto_clear_workflow — the same no-wait assertion.
#
# Same posture as Test 25: every fixture is derived from the canonical file
# by a mutation whose no-op guard trips when its anchor drifts, and every
# negative case names the assertion it expects to trip.
# ---------------------------------------------------------------------------
if [ ! -x "$RCP_CHECK" ] || [ ! -f "$RCP_WF" ]; then
  echo; echo "SKIP: Test 27 (#2167) — publisher or its fence absent"
elif ! python3 -c "import yaml" >/dev/null 2>&1; then
  echo; echo "SKIP: Test 27 (#2167) — PyYAML unavailable, the fence's tier does not run"
elif ! command -v perl >/dev/null 2>&1; then
  echo; echo "SKIP: Test 27 (#2167) — perl unavailable (fixtures are perl-derived)"
else
echo; echo "--- Test 27 (#2167): lint fan-in parent, main-SHA confounder, no runner-held wait"
RCP_TAG='#2167'
RCP_DIR="${RCP_DIR:-$WORKDIR/rcp}"
mkdir -p "$RCP_DIR"

# ── publisher: the parent list is pinned whole, in order ───────────────
rcp_case lint-parent-dropped \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: ["Merge Clearance Gate"]}' \
  fail 'workflow_run.workflows is'
rcp_case lint-parent-extra \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: ["Merge Clearance Gate", "repo-lint", "PR Review Policy"]}' \
  fail 'workflow_run.workflows is'
rcp_case lint-parent-reordered \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: ["repo-lint", "Merge Clearance Gate"]}' \
  fail 'workflow_run.workflows is'

# The lint parent's name is read out of ITS file, with the same three
# outcomes the gate parent has (missing, renamed, unreadable).
rcp_lint_parent_case() {  # <name> <perl-program-on-publisher-or-empty> <perl-program-on-lint-parent> <expect> [needle]
  local name="$1" pub_prog="$2" lint_prog="$3" expect="$4" want="${5:-}" f p rc
  f="$RCP_DIR/wf-$name.yml"
  p="$RCP_DIR/lint-parent-$name.yml"
  if [ -n "$pub_prog" ]; then
    perl -0777 -pe "$pub_prog" "$RCP_WF" > "$f"
    if cmp -s "$RCP_WF" "$f"; then
      fail "#2167 rcp case $name: the publisher mutation changed nothing — anchor drifted"
      return
    fi
  else
    cp "$RCP_WF" "$f"
  fi
  perl -0777 -pe "$lint_prog" "$RCP_WFDIR/repo_lint.yml" > "$p"
  if cmp -s "$RCP_WFDIR/repo_lint.yml" "$p"; then
    fail "#2167 rcp case $name: the lint-parent mutation changed nothing — anchor drifted"
    return
  fi
  rc=$(rcp_run "$f" "$RCP_WFDIR" "$RCP_WFDIR/merge-clearance-gate.yml" "$p")
  rcp_verdict "$name" "$rc" "$expect" "$want" "$f.out"
}
rcp_lint_parent_case lint-parent-name-missing '' 's{^name: repo-lint\n}{}m' \
  fail 'declares no usable top-level name:'
rcp_lint_parent_case lint-parent-renamed '' 's{^name: repo-lint$}{name: repo-lint-renamed}m' \
  fail 'workflow_run.workflows is'
rcp_lint_parent_case lint-parent-unreadable '' 's{^name: repo-lint$}{name: [unclosed}m' \
  fail 'could not read'
# The one consistent rename that leaves every other assertion green: parent
# file AND `workflows:` entry renamed together while the pinned `publish`
# condition still filters on the old name. That arm is then dead — every
# lint completion, push-to-main included, enters the queue as a full pass.
rcp_lint_parent_case lint-parent-renamed-consistently \
  's{workflows: \["Merge Clearance Gate", "repo-lint"\]}{workflows: ["Merge Clearance Gate", "repo-lint-x"]}' \
  's{^name: repo-lint$}{name: repo-lint-x}m' \
  fail 'the pinned `publish` condition does not filter'

# ── publisher: the two delivery-splitting conditions ───────────────────
# The main-SHA confounder: dropping the `pull_request` arm admits every
# repo-lint completion, so a merge's push-to-main lint run (head_sha =
# main's tip, no open PR) enters the rcp-publish queue as a full pass and
# can cancel a queued PR-head member.
rcp_case publish-admits-push \
  's{^    if: >-\n      github.event_name != .workflow_run. \|\|\n(      .*\n)+?(?=    runs-on:)}{    if: github.event_name != \x27workflow_run\x27 || github.event.action == \x27completed\x27\n}m' \
  fail '[rcp job eligibility]'
# Dropping the gate-name arm lets a repo-lint `requested` open holds at
# push time (duplicating the gate parent's) and on every lint rerun.
rcp_case open-admits-lint \
  's{^      github.event.workflow_run.name == .Merge Clearance Gate. &&\n}{}m' \
  fail '[rcp job eligibility]'
# #2881 (direct Phase 4b on #2886): an issue_comment-originated gate run
# carries the default branch's head_sha and completes even with every job
# skipped. Dropping either exclusion admits it, and publish then runs a full
# sweep of every open PR on ordinary review traffic.
rcp_case publish-admits-issue-comment \
  's{ &&\n       \(github.event.workflow_run.name != .Merge Clearance Gate. \|\|\n        github.event.workflow_run.event != .issue_comment.\)\)}{)}m' \
  fail '[rcp job eligibility]'
rcp_case open-admits-issue-comment \
  's{^      github.event.workflow_run.event != .issue_comment. &&\n}{}m' \
  fail '[rcp job eligibility]'

# ── publisher: no runner-held wait (A14) ────────────────────────────────
# Injected immediately before the pass-start stamp, i.e. inside the publish
# step's run: body. A `read` loop is the one loop shape the publisher
# legitimately carries, and the canonical file (already accepted by the
# positive control in Test 25) has two of them.
rcp_case publish-until-poll \
  's{^(          if ! PASS_START=)}{          until gh api "repos/\$REPO/commits/\$RUN_HEAD/status" --jq .state | grep -q success; do sleep 30; done\n$1}m' \
  fail '[rcp no runner-held wait]'
rcp_case publish-while-poll \
  's{^(          if ! PASS_START=)}{          while true; do sleep 15; done\n$1}m' \
  fail '[rcp no runner-held wait]'
rcp_case publish-mid-line-poll \
  's{^(          if ! PASS_START=)}{          true; while [ "\$(date +%s)" -lt 0 ]; do sleep 15; done\n$1}m' \
  fail '[rcp no runner-held wait]'
# Per-OCCURRENCE classification (Codex P2 on #2171): a poll loop sharing a
# line with a legitimate read loop must still trip.
rcp_case publish-mixed-loop-line \
  's{^(          if ! PASS_START=)}{          while true; do sleep 15; done; while IFS= read -r x; do :; done <<<""\n$1}m' \
  fail '[rcp no runner-held wait]'
# Quote-aware stripping (Codex P2 on #2171, round 2): a quoted hash before the
# loop must not hide it as an inline comment.
rcp_case publish-quoted-hash-before-loop \
  's{^(          if ! PASS_START=)}{          echo "state #"; while true; do sleep 15; done\n$1}m' \
  fail '[rcp no runner-held wait]'
# A loop keyword split from its condition by a newline (Codex P2 on #2171,
# round 3) is one shell statement and must still trip.
rcp_case publish-multiline-loop \
  's{^(          if ! PASS_START=)}{          while\n          true; do sleep 15; done\n$1}m' \
  fail '[rcp no runner-held wait]'
# Round 4 (Codex P2 x2 on #2171): `until read` is an infinite wait at EOF and
# is not exempt; a wait in a THIRD job is still a runner-held wait.
rcp_case publish-until-read \
  's{^(          if ! PASS_START=)}{          until read -r x </dev/null; do sleep 15; done\n$1}m' \
  fail '[rcp no runner-held wait]'
rcp_case extra-job-poll \
  's{\z}{\n  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - name: Extra\n        run: while true; do sleep 15; done\n}' \
  fail "job 'extra'"
rcp_case open-watch \
  's{^(          if \[ -z "\$HEAD_SHA" \]; then\n            echo "::error::workflow_run.head_sha is empty)}{          gh pr checks "\$HEAD_SHA" --repo "\$REPO" --watch\n$1}m' \
  fail 'passes `--watch`'
# A loop keyword inside a COMMENT is prose, not a wait; stripping must keep it
# from tripping A14 (the #689 class, in the opposite direction).
rcp_case publish-loop-in-comment \
  's{^(          if ! PASS_START=)}{          # while true; do sleep 15; done -- documented, not executed\n$1}m' \
  pass

# ── native sweep cadence pinned at */30 (A15) ──────────────────────────
# Each native producer reverted to */15, a slower */60, and the schedule
# deleted outright must all trip the pin, naming its own cause.
rcp_dir_case cadence-gate-fast \
  'perl -0777 -i -pe "s{cron: \"\*/30 \* \* \* \*\"}{cron: \"*/15 * * * *\"}" merge-clearance-gate.yml' \
  fail '[rcp native sweep cadence]'
rcp_dir_case cadence-codex-fast \
  'perl -0777 -i -pe "s{cron: \"\*/30 \* \* \* \*\"}{cron: \"*/15 * * * *\"}" codex-p1-gate.yml' \
  fail '[rcp native sweep cadence]'
rcp_dir_case cadence-coderabbit-slow \
  'perl -0777 -i -pe "s{cron: \"\*/30 \* \* \* \*\"}{cron: \"*/60 * * * *\"}" coderabbit-severity-gate.yml' \
  fail '[rcp native sweep cadence]'
rcp_dir_case cadence-gate-schedule-removed \
  'perl -0777 -i -pe "s{^  schedule:\n    - cron: \"\*/30 \* \* \* \*\"\n}{}m" merge-clearance-gate.yml' \
  fail '[rcp native sweep cadence]'

# ── gate workflow: no own workflow_run, no wait loop ───────────────────
# Tests 20-24 (and the mcg22_case harness) sit inside the re-entrancy guard:
# when the check runs this suite as its own self-test they are skipped, so
# these cases are guarded the same way rather than calling an undefined
# function in the nested run.
if [ -z "${MCG_SKIP_FIX3_SELFTEST:-}" ] && declare -f mcg22_case >/dev/null 2>&1; then
MCG_TAG='#2167'
mcg22_case gate-workflow-run \
  's{^  schedule:\n}{  workflow_run:\n    workflows: ["repo-lint"]\n    types: [completed]\n  schedule:\n}m' \
  fail '[#2167 lint fan-in]'
mcg22_case gate-while-poll \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          while ! gh pr view "\$PR_NUMBER" --json statusCheckRollup | grep -q lint; do sleep 15; done\n$1}m' \
  fail '[#2167 no runner-held wait]'
mcg22_case gate-mixed-loop-line \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          while true; do sleep 15; done; while IFS= read -r x; do :; done <<<""\n$1}m' \
  fail '[#2167 no runner-held wait]'
mcg22_case gate-quoted-hash-before-loop \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          echo "state #"; while true; do sleep 15; done\n$1}m' \
  fail '[#2167 no runner-held wait]'
# The trigger key respelled: double-quoted, single-quoted with a flow value,
# and with a space before the colon. The text pre-check and the parsed tier
# must agree; the needle is the shared tag.
mcg22_case gate-workflow-run-dquoted \
  's{^  schedule:\n}{  "workflow_run":\n    workflows: ["repo-lint"]\n    types: [completed]\n  schedule:\n}m' \
  fail '[#2167 lint fan-in]'
mcg22_case gate-workflow-run-squoted-flow \
  's{^  schedule:\n}{  \x27workflow_run\x27: {workflows: ["repo-lint"], types: [completed]}\n  schedule:\n}m' \
  fail '[#2167 lint fan-in]'
mcg22_case gate-workflow-run-spaced \
  's{^  schedule:\n}{  workflow_run :\n    workflows: ["repo-lint"]\n    types: [completed]\n  schedule:\n}m' \
  fail '[#2167 lint fan-in]'
mcg22_case gate-multiline-loop \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          while\n          true; do sleep 15; done\n$1}m' \
  fail '[#2167 no runner-held wait]'
# Round 4 (Codex P2 x2 on #2171): `--watch=true` and `until read`.
mcg22_case gate-watch-equals \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          gh pr checks "\$PR_NUMBER" --repo "\$REPO" --watch=true\n$1}m' \
  fail '[#2167 no runner-held wait]'
mcg22_case gate-until-read \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          until read -r x </dev/null; do sleep 15; done\n$1}m' \
  fail '[#2167 no runner-held wait]'
mcg22_case gate-watch \
  's{^(          output=\$\(scripts/merge-clearance-gate.sh "\$PR_NUMBER" "\$REPO" 2>&1\))}{          gh pr checks "\$PR_NUMBER" --repo "\$REPO" --watch --required\n$1}m' \
  fail '[#2167 no runner-held wait]'
# The sweep's `while IFS=$'"'"'\t'"'"' read` loop is the accepted shape — the
# canonical gate job is the positive control (Test 22 case I).
mcg22_case gate-canonical-with-read-loop '' pass
unset MCG_TAG
else
  echo "SKIP: Test 27 (#2167) gate-workflow cases — nested self-test run (re-entrancy guard)"
fi

# ── auto-clear: the same no-wait assertion ──────────────────────────────
AC_CHECK="$ROOT/scripts/ci/check_auto_clear_workflow"
AC_WF="$ROOT/.github/workflows/auto-clear-blocking-labels.yml"
if [ -x "$AC_CHECK" ] && [ -f "$AC_WF" ]; then
  ac_case() {  # <name> <perl-program-or-empty> <expect: fail|pass> [needle]
    local name="$1" prog="$2" expect="$3" want="${4:-}" f out rc
    f="$RCP_DIR/ac-$name.yml"
    if [ -n "$prog" ]; then perl -0777 -pe "$prog" "$AC_WF" > "$f"; else cp "$AC_WF" "$f"; fi
    if [ -n "$prog" ] && cmp -s "$AC_WF" "$f"; then
      fail "#2167 auto-clear case $name: the mutation changed nothing — anchor drifted"
      return
    fi
    set +e
    out=$(AUTO_CLEAR_WORKFLOW="$f" "$AC_CHECK" --check 2>&1)
    rc=$?
    set -e
    printf '%s' "$out" > "$f.out"
    if [ "$expect" = pass ]; then
      if [ "$rc" -eq 0 ]; then
        pass "#2167 auto-clear case $name: positive control — the canonical workflow is accepted"
      else
        fail "#2167 auto-clear case $name: expected pass, got rc=$rc"
        grep 'FAIL' "$f.out" | sed 's/^/      /' | head -3 >&2
      fi
    elif [ "$rc" -eq 0 ]; then
      fail "#2167 auto-clear case $name: expected the check to reject this shape, got rc=0"
    elif [ -n "$want" ] && ! grep -qF -- "$want" "$f.out"; then
      fail "#2167 auto-clear case $name: rejected, but not for its own reason (wanted: $want)"
      grep 'FAIL' "$f.out" | sed 's/^/      /' | head -3 >&2
    else
      pass "#2167 auto-clear case $name: the check rejects it, naming the right cause"
    fi
  }
  ac_case while-poll \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          while ! gh pr view "\$PR" --json statusCheckRollup | grep -q lint; do sleep 15; done\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case mixed-loop-line \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          while true; do sleep 15; done; while IFS= read -r x; do :; done <<<""\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case quoted-hash-before-loop \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          echo "state #"; while true; do sleep 15; done\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case multiline-loop \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          while\n          true; do sleep 15; done\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case watch-equals \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          gh pr checks "\$PR" --repo "\$REPO" --watch=true\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case until-read \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          until read -r x </dev/null; do sleep 15; done\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case watch \
    's{^(          source scripts/lib/gh-retry-helpers.sh\n)}{$1          gh pr checks "\$PR" --repo "\$REPO" --watch\n}m' \
    fail '[#2167 no runner-held wait]'
  ac_case canonical '' pass
else
  echo "SKIP: Test 27 (#2167) auto-clear cases — check_auto_clear_workflow or its workflow absent"
fi
unset RCP_TAG
fi

# ---------------------------------------------------------------------------
# Test 28 (#2220): the installation-budget fences.
#
# One assertion in scripts/ci/check_required_check_publisher read across two
# files, and the four budget-guard knobs:
#
#   * A16 — the publish step's DUE_MAX_AGE_SECONDS equals the gate parent's
#     sweep interval. It was left at 900 when #2167 moved the sweep to */30,
#     so every green PR fell due again after 15 minutes. Either side drifting
#     must trip it, and a cron it cannot read must trip it too.
#   * A16 knobs — the REST and GraphQL per-PR costs and reserves are required
#     integers; a missing one silently turns the guard off.
#
# Same posture as Tests 25 and 27: fixtures are derived from the canonical
# files, every mutation has a no-op guard, and every negative case names
# the assertion it expects.
# ---------------------------------------------------------------------------
if [ ! -x "$RCP_CHECK" ] || [ ! -f "$RCP_WF" ]; then
  echo; echo "SKIP: Test 28 (#2220) — publisher or its fence absent"
elif ! python3 -c "import yaml" >/dev/null 2>&1; then
  echo; echo "SKIP: Test 28 (#2220) — PyYAML unavailable, the fence's tier does not run"
elif ! command -v perl >/dev/null 2>&1 || ! declare -f rcp_dir_case >/dev/null 2>&1; then
  echo; echo "SKIP: Test 28 (#2220) — perl or the Test 25 harness unavailable"
else
echo; echo "--- Test 28 (#2220): due threshold equals the sweep interval, budget knobs"
RCP_TAG='#2220'
RCP_DIR="${RCP_DIR:-$WORKDIR/rcp}"
mkdir -p "$RCP_DIR"

rcp_case due-canonical '' pass
# ── A16: the due threshold follows the sweep interval, both directions ──
rcp_case due-stale-900 \
  's{DUE_MAX_AGE_SECONDS: "1800"}{DUE_MAX_AGE_SECONDS: "900"}' \
  fail '[rcp due threshold]'
rcp_case due-missing \
  's{^          DUE_MAX_AGE_SECONDS: "1800"\n}{}m' \
  fail '[rcp due threshold]'
rcp_dir_case due-cron-moved \
  'perl -0777 -i -pe "s{cron: \"\*/30 \* \* \* \*\"}{cron: \"*/15 * * * *\"}" merge-clearance-gate.yml' \
  fail '[rcp due threshold]'
rcp_dir_case due-cron-unreadable \
  'perl -0777 -i -pe "s{cron: \"\*/30 \* \* \* \*\"}{cron: \"0,30 * * * *\"}" merge-clearance-gate.yml' \
  fail 'carries no single'
# ── budget-guard knobs ──────────────────────────────────────────────────
rcp_case budget-per-pr-malformed \
  's{BUDGET_PER_PR_REQUESTS: "60"}{BUDGET_PER_PR_REQUESTS: "forty"}' \
  fail '[rcp budget guard]'
rcp_case budget-per-pr-zero \
  's{BUDGET_PER_PR_REQUESTS: "60"}{BUDGET_PER_PR_REQUESTS: "0"}' \
  fail '[rcp budget guard]'
rcp_case budget-reserve-missing \
  's{^          BUDGET_RESERVE_REQUESTS: "100"\n}{}m' \
  fail '[rcp budget guard]'
rcp_case budget-gql-per-pr-missing \
  's{^          BUDGET_PER_PR_GRAPHQL_POINTS: "10"\n}{}m' \
  fail '[rcp budget guard]'
unset RCP_TAG
fi

# ---------------------------------------------------------------------------
# Test 29 (#2239, #2205): the auto-clear nomination job (fence A17).
#
# The publisher dispatches `auto-clear-evaluate` from a job of its own,
# because POST /dispatches needs `contents: write` and the publish job runs
# the gate scripts. Every addition that keeps that job looking right while
# widening what runs under the grant must trip the fence, and so must a
# dispatch type that no longer matches its listener, from either side.
# Same posture as Tests 25 and 28: derived fixtures, no-op guards, needles.
# ---------------------------------------------------------------------------
if [ ! -x "$RCP_CHECK" ] || [ ! -f "$RCP_WF" ]; then
  echo; echo "SKIP: Test 29 (#2239) — publisher or its fence absent"
elif ! python3 -c "import yaml" >/dev/null 2>&1; then
  echo; echo "SKIP: Test 29 (#2239) — PyYAML unavailable, the fence's tier does not run"
elif ! command -v perl >/dev/null 2>&1 || ! declare -f rcp_dir_case >/dev/null 2>&1; then
  echo; echo "SKIP: Test 29 (#2239) — perl or the Test 25 harness unavailable"
else
echo; echo "--- Test 29 (#2239): the auto-clear nomination job"
RCP_TAG='#2239'
RCP_DIR="${RCP_DIR:-$WORKDIR/rcp}"
mkdir -p "$RCP_DIR"

rcp_case nominate-canonical '' pass
rcp_case nominate-missing \
  's{^  nominate-auto-clear:$}{  nominate-renamed:}m' \
  fail "[rcp auto-clear nomination] the publisher has no 'nominate-auto-clear' job"
rcp_case nominate-uses-step \
  's{^(      - name: Dispatch auto-clear evaluations\n)}{      - uses: actions/checkout\@3d3c42e5aac5ba805825da76410c181273ba90b1\n$1}m' \
  fail 'must carry exactly one step'
rcp_case nominate-step-uses-key \
  's{^(      - name: Dispatch auto-clear evaluations\n)}{$1        uses: ./local-action\n}m' \
  fail 'step keys are'
rcp_case nominate-extra-scope \
  's{(^  nominate-auto-clear:\n.*?^      contents: write\n)}{$1      actions: write\n}ms' \
  fail 'permissions are'
rcp_case nominate-concurrency \
  's{(^  nominate-auto-clear:\n.*?^    runs-on: ubuntu-latest\n)}{$1    concurrency: nominate\n}ms' \
  fail "job 'nominate-auto-clear' keys are"
rcp_case nominate-pat \
  's{(Dispatch auto-clear evaluations\n.*?GH_TOKEN: )\$\{\{ secrets\.GITHUB_TOKEN \}\}}{$1\${{ secrets.CI_ACTOR_TOKEN }}}ms' \
  fail 'step env is'
rcp_case nominate-if-not-cancelled \
  's|if: \$\{\{ !cancelled\(\) && needs\.publish\.outputs\.autoclear_prs|if: \${{ needs.publish.outputs.autoclear_prs|' \
  fail 'condition is'
rcp_case nominate-needs \
  's{^    needs: publish$}{    needs: open}m' \
  fail 'not the publish job'
rcp_case nominate-type-renamed \
  's{event_type=auto-clear-evaluate}{event_type=auto-clear-eval}' \
  fail 'the job dispatches event_type'
rcp_dir_case nominate-listener-renamed \
  'perl -0777 -i -pe "s{types: \[auto-clear-evaluate\]}{types: [auto-clear-recheck]}" auto-clear-blocking-labels.yml' \
  fail 'the job dispatches event_type'
rcp_dir_case nominate-listener-absent \
  'perl -0777 -i -pe "s{^  repository_dispatch:\n    types: \[auto-clear-evaluate\]\n}{}m" auto-clear-blocking-labels.yml' \
  fail 'does not listen to exactly one'
rcp_case publish-output-dropped \
  's{^    outputs:\n      autoclear_prs: [^\n]*\n}{}m' \
  fail "the publish job's outputs are"
rcp_case publish-step-id \
  's{^        id: publish$}{        id: evaluate}m' \
  fail "the publish step's id is"
unset RCP_TAG
fi

# ---------------------------------------------------------------------------
# Test 30 (#2247): a merely-pending clearance verdict leaves the event job's
# job-native run non-failing, while the Checks-API lineage keeps the block.
#
# Branch protection never retires an earlier failed job-native run of a
# required context, so every review event during a long review used to leave
# a failed `Merge clearance gate` run that had to be rerun after the PR
# cleared. Four layers, each tested on its own:
#
#   30a the script's explicit pending verdict (MERGEPATH_GATE_VERDICT_FILE),
#       written only from the not-yet-cleared site and never for a real
#       block, an infra exit or a fail-closed applicability fallback;
#   30b the extracted gate step: pending only for rc 1 + BLOCKED line + a
#       file reading exactly `pending`, with a stale file removed first;
#   30c scripts/gate-api-lineage-blocking.sh: established only when every
#       current Checks-API run blocks in a suite other than this run's own;
#   30d the extracted lineage-confirmation and report steps: the native run
#       is non-failing only on the full conjunction, and the phase-2 PATCH
#       still publishes failure for the same verdict.
#   30e a review with several pending events, then clearance: no job-native
#       failure accumulates, and the head is blocked until the Checks-API
#       lineage turns green and clean after it, with no rerun.
# The fence pins for the step bindings are mutation-tested at the end of the
# file, inside the re-entrancy guard with the other mcg22 cases.
# ---------------------------------------------------------------------------
echo; echo "--- Test 30a (#2247): the script's explicit pending verdict"
T30_VF="$WORKDIR/t30-verdict"
t30_gate() {  # <scratch> ; env from caller
  rm -f "$T30_VF"
  set +e
  OUT=$(MERGEPATH_GATE_VERDICT_FILE="$T30_VF" run_gate "$1" 99 owner/repo 2>&1)
  RC=$?
  set -e
  VF_CONTENT=$(cat "$T30_VF" 2>/dev/null || printf '<absent>')
}
bad=""
# Not yet cleared: external review applies (label) and the delegate says 1.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" "$EXT_LABEL")
export FIXTURE_PR
MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 t30_gate "$SCRATCH"
[ "$RC" = 1 ] || bad="$bad pending-rc($RC)"
[ "$VF_CONTENT" = pending ] || bad="$bad pending-file($VF_CONTENT)"
PENDING_OUT=$(printf '%s\n' "$OUT" | grep '^Merge clearance:' || true)
# Byte-identical stdout without the variable: no caller that does not ask can
# see a difference.
set +e
PLAIN_OUT=$(MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 \
            run_gate "$SCRATCH" 99 owner/repo 2>/dev/null)
PLAIN_RC=$?
set -e
[ "$PLAIN_RC" = 1 ] || bad="$bad plain-rc($PLAIN_RC)"
[ "$(printf '%s\n' "$PLAIN_OUT" | grep '^Merge clearance:' || true)" = "$PENDING_OUT" ] \
  || bad="$bad plain-stdout-differs"
# Cleared: no pending.
MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=0 t30_gate "$SCRATCH"
{ [ "$RC" = 0 ] && [ "$VF_CONTENT" = '<absent>' ]; } || bad="$bad cleared($RC/$VF_CONTENT)"
# Delegate infra: rc 2, no pending.
MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=3 t30_gate "$SCRATCH"
{ [ "$RC" = 2 ] && [ "$VF_CONTENT" = '<absent>' ]; } || bad="$bad delegate-infra($RC/$VF_CONTENT)"
# Real block: a human-controlled hold, even with a delegate that would clear.
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[{"name":"needs-external-review"},{"name":"human-hold"}]')
MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 t30_gate "$SCRATCH"
{ [ "$RC" = 1 ] && [ "$VF_CONTENT" = '<absent>' ]; } || bad="$bad human-hold($RC/$VF_CONTENT)"
# Real block: a Dependabot head without a reviewer approval.
SCRATCH=$(make_scratch true true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "$DEPENDABOT" "$EXT_LABEL")
FIXTURE_REVIEWS=$(make_reviews_fixture '[]')
FIXTURE_REVIEWS="$FIXTURE_REVIEWS" MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
  CODEX_STUB_RC=1 t30_gate "$SCRATCH"
{ [ "$RC" = 1 ] && [ "$VF_CONTENT" = '<absent>' ] && printf '%s' "$OUT" | grep -qi dependabot; } \
  || bad="$bad dependabot($RC/$VF_CONTENT)"
# Fail-closed applicability: the protected-paths matcher cannot run, so the
# gate does not know whether external review applies at all. Not cleared on
# top of that is a plain block, never pending.
SCRATCH=$(make_scratch false true)
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[]')
FIXTURE_FILES=$(make_files_fixture '[{"filename":"src/x.js","additions":1,"deletions":0}]')
FIXTURE_FILES="$FIXTURE_FILES" MERGE_CLEARANCE_WORKFLOW_DIR="$WORKDIR/no-such-matcher-dir" \
  MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" CODEX_STUB_RC=1 t30_gate "$SCRATCH"
{ [ "$RC" = 1 ] && [ "$VF_CONTENT" = '<absent>' ] && printf '%s' "$OUT" | grep -q 'failing closed'; } \
  || bad="$bad fail-closed-applicability($RC/$VF_CONTENT)"
# Pending text in delegated output is not a verdict: the file is the only
# channel, and here the script reaches a real block.
FIXTURE_PR=$(make_pr_fixture "$HEAD_SHA" "nathanjohnpayne" '[{"name":"needs-external-review"},{"name":"policy-violation"}]')
CODEX_STUB_STDOUT=pending MERGE_CLEARANCE_CODEX_CHECK_BIN="$STUB_DIR/codex-check-stub" \
  CODEX_STUB_RC=1 t30_gate "$SCRATCH"
{ [ "$RC" = 1 ] && [ "$VF_CONTENT" = '<absent>' ]; } || bad="$bad policy-violation($RC/$VF_CONTENT)"
unset FIXTURE_PR
if [ -z "$bad" ]; then
  pass "#2247: pending is written only for a not-yet-cleared head; stdout and rc are unchanged; every real block, infra exit and fail-closed fallback writes nothing"
else
  fail "#2247 script pending verdict wrong:$bad"
  printf '%s\n' "$OUT" | sed 's/^/      /' | tail -5 >&2
fi

WF_2247="$ROOT/.github/workflows/merge-clearance-gate.yml"
T30="$(mktemp -d "$WORKDIR/mcg2247.XXXXXX")"
mkdir -p "$T30/bin" "$T30/wd/scripts"
# Same extractor as Test 23 (that one is scoped to its own block).
t30_step_body() {  # <workflow> <step name>
  awk -v want="$2" '
    index($0, "- name: " want) { instep = 1; next }
    instep && !inrun && /^        run: \|/ { inrun = 1; next }
    inrun {
      if ($0 ~ /^[[:space:]]*$/) { print ""; next }
      if ($0 !~ /^          /) exit
      sub(/^          /, "")
      print
    }
  ' "$1"
}
GATE_BODY="$(t30_step_body "$WF_2247" 'Run scripts/merge-clearance-gate.sh')"
LIN_BODY="$(t30_step_body "$WF_2247" 'Confirm the Checks-API lineage blocks while pending (#2247)')"
RV2_BODY="$(t30_step_body "$WF_2247" 'Report gate verdict')"
P2B_BODY="$(t30_step_body "$WF_2247" 'Close the required check_run (#841 phase 2)')"
t30_run() {  # <body> ; runs in $T30/wd with env from caller
  ( cd "$T30/wd" && GH_LOG="$T30/gh.log" PATH="$T30/bin:$PATH" \
      GITHUB_OUTPUT="$T30/out.txt" RUNNER_TEMP="$T30" bash -c "$1" 2>&1 )
}
# Like t30_run, but with the shell options the runner starts every `run:`
# step with (`bash -eo pipefail`; #3070: a bare helper call that exits 3 or
# 4 ends the step there, before it writes `refusal`).
t30_run_e() {  # <body>
  ( cd "$T30/wd" && GH_LOG="$T30/gh.log" PATH="$T30/bin:$PATH" \
      GITHUB_OUTPUT="$T30/out.txt" RUNNER_TEMP="$T30" bash -e -o pipefail -c "$1" 2>&1 )
}
t30_reset() { : > "$T30/gh.log"; : > "$T30/out.txt"; }
# Never fails: an unset output is an empty answer, and the suite runs errexit.
t30_out() { { grep "^$1=" "$T30/out.txt" || true; } | tail -1 | cut -d= -f2-; }

echo; echo "--- Test 30b (#2247): the gate step reports pending only on the explicit verdict"
# A stand-in gate script: writes T30_WRITE to the verdict file when asked,
# prints T30_LINE, exits T30_RC.
cat > "$T30/wd/scripts/merge-clearance-gate.sh" <<'SH'
#!/usr/bin/env bash
if [ -n "${T30_WRITE:-}" ] && [ -n "${MERGEPATH_GATE_VERDICT_FILE:-}" ]; then
  printf '%s\n' "$T30_WRITE" > "$MERGEPATH_GATE_VERDICT_FILE"
fi
[ -z "${T30_LINE:-}" ] || printf '%s\n' "$T30_LINE"
exit "${T30_RC:-0}"
SH
chmod +x "$T30/wd/scripts/merge-clearance-gate.sh"
BLK='Merge clearance: BLOCKED — external review is NOT cleared'
t30_gstep() {  # <rc> <line> <write> ; echoes pending output
  t30_reset
  T30_RC="$1" T30_LINE="$2" T30_WRITE="$3" PR_NUMBER=7 REPO=o/r t30_run "$GATE_BODY" >/dev/null
  t30_out pending
}
bad=""
[ "$(t30_gstep 1 "$BLK" pending)" = true ] || bad="$bad positive"
[ "$(t30_gstep 1 "$BLK" '')" = false ] || bad="$bad no-file"
[ "$(t30_gstep 1 "$BLK" blocked)" = false ] || bad="$bad other-word"
[ "$(t30_gstep 1 "$BLK" 'pending now')" = false ] || bad="$bad not-exact"
[ "$(t30_gstep 0 'Merge clearance: PASS — ok' pending)" = false ] || bad="$bad rc0"
[ "$(t30_gstep 2 "$BLK" pending)" = false ] || bad="$bad rc2"
[ "$(t30_gstep 1 'no verdict line at all' pending)" = false ] || bad="$bad no-blocked-line"
# Pending text in the OUTPUT is not the verdict.
[ "$(t30_gstep 1 "$BLK pending" '')" = false ] || bad="$bad output-spoof"
# A stale file from an earlier step cannot speak for this evaluation.
t30_reset
printf 'pending\n' > "$T30/mcg-verdict"
T30_RC=1 T30_LINE="$BLK" T30_WRITE='' PR_NUMBER=7 REPO=o/r t30_run "$GATE_BODY" >/dev/null
[ "$(t30_out pending)" = false ] || bad="$bad stale-file"
if [ -z "$bad" ]; then
  pass "#2247: the gate step sets pending=true only for rc 1 + BLOCKED + a file reading exactly pending, and removes a stale file first"
else
  fail "#2247 gate step pending wrong:$bad"
fi

echo; echo "--- Test 30c (#2247): scripts/gate-api-lineage-blocking.sh"
HELPER="$ROOT/scripts/gate-api-lineage-blocking.sh"
mkdir -p "$T30/hbin"
# Stub gh: records argv, answers the check-runs listing from T30_RUNS (one
# JSON object per line, already in the helper's --jq projection) and, since
# #3070, the workflow-run listing from T30_WRUNS (one page object per line,
# also projected). Unset, T30_WRUNS maps every suite these cases use to the
# newest run of its own workflow, so GitHub counts each of them.
cat > "$T30/hbin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
[ "${T30_GH_FAIL:-0}" = 1 ] && exit 1
case "$*" in
  *"/actions/runs "*)
    [ "${T30_WR_FAIL:-0}" = 1 ] && { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
    if [ -n "${T30_WRUNS+set}" ]; then
      printf '%s' "$T30_WRUNS"
    else
      printf '%s' '{"total":5,"runs":[{"id":777,"workflow_id":1,"check_suite_id":10,"event":"pull_request","name":"Merge Clearance Gate"},{"id":700,"workflow_id":2,"check_suite_id":11,"event":"pull_request","name":"Other"},{"id":620,"workflow_id":3,"check_suite_id":20,"event":"pull_request","name":"Auto-clear blocking labels"},{"id":621,"workflow_id":4,"check_suite_id":21,"event":"pull_request","name":"Lint"},{"id":622,"workflow_id":5,"check_suite_id":30,"event":"pull_request","name":"Foreign"}]}'
    fi
    ;;
  *) printf '%s' "${T30_RUNS:-}" ;;
esac
exit 0
STUB
chmod +x "$T30/hbin/gh"
OWN='{"id":5,"status":"in_progress","conclusion":null,"ext":"uuid-own","suite":10,"app":"github-actions","url":"https://github.com/o/r/actions/runs/777/job/5"}'
OTHER_NATIVE='{"id":4,"status":"completed","conclusion":"success","ext":"uuid-x","suite":11,"app":"github-actions","url":"https://github.com/o/r/actions/runs/700/job/4"}'
api() {  # <id> <status> <conclusion|null> <suite>
  local c=$3
  [ "$c" = null ] || c="\"$c\""
  printf '{"id":%s,"status":"%s","conclusion":%s,"ext":"","suite":%s,"app":"github-actions","url":"https://github.com/o/r/runs/%s"}' "$1" "$2" "$c" "$4" "$1"
}
t30_helper() {  # <runs> -> rc
  : > "$T30/gh.log"
  set +e
  HOUT=$(T30_RUNS="$1" GH_LOG="$T30/gh.log" PATH="$T30/hbin:$PATH" \
         "$HELPER" o/r "$SHA30" "Merge clearance gate" 777 2>&1)
  HRC=$?
  set -e
  echo "$HRC"
}
SHA30=0123456789abcdef0123456789abcdef01234567
nl=$'\n'
bad=""
[ "$(t30_helper "$OWN$nl$(api 9 in_progress null 20)$nl$OTHER_NATIVE")" = 0 ] || bad="$bad api-in-progress"
grep -q 'check_name=Merge clearance gate' "$T30/gh.log" || bad="$bad request-name"
grep -q 'filter=latest' "$T30/gh.log" || bad="$bad request-filter"
grep -q "commits/$SHA30/check-runs" "$T30/gh.log" || bad="$bad request-head"
[ "$(t30_helper "$OWN$nl$(api 9 completed failure 20)")" = 0 ] || bad="$bad api-failure"
[ "$(t30_helper "$OWN$nl$(api 9 completed cancelled 20)")" = 0 ] || bad="$bad api-cancelled"
[ "$(t30_helper "$OWN$nl$(api 9 completed success 20)")" = 1 ] || bad="$bad api-success"
[ "$(t30_helper "$OWN$nl$(api 9 completed neutral 20)")" = 1 ] || bad="$bad api-neutral"
[ "$(t30_helper "$OWN$nl$(api 9 completed skipped 20)")" = 1 ] || bad="$bad api-skipped"
[ "$(t30_helper "$OWN$nl$(api 9 completed failure 20)$nl$(api 8 completed success 21)")" = 1 ] \
  || bad="$bad one-api-green"
[ "$(t30_helper "$OWN$nl$(api 9 completed failure 10)")" = 1 ] || bad="$bad shared-suite"
[ "$(t30_helper "$OWN$nl$(api 9 completed failure null)")" = 1 ] || bad="$bad api-no-suite"
[ "$(t30_helper "$OTHER_NATIVE$nl$(api 9 completed failure 20)")" = 1 ] || bad="$bad own-missing"
[ "$(t30_helper "$OWN$nl$OTHER_NATIVE")" = 1 ] || bad="$bad no-api"
[ "$(t30_helper "")" = 1 ] || bad="$bad empty"
[ "$(t30_helper "not json")" = 1 ] || bad="$bad malformed"
# A run id that is only a PREFIX of this run's id is not this run.
PREFIX_OWN='{"id":5,"status":"in_progress","conclusion":null,"ext":"uuid-own","suite":10,"app":"github-actions","url":"https://github.com/o/r/actions/runs/7777/job/5"}'
[ "$(t30_helper "$PREFIX_OWN$nl$(api 9 completed failure 20)")" = 1 ] || bad="$bad run-id-prefix"
# Another app's run of the same name is not this lineage, either way.
FOREIGN='{"id":12,"status":"completed","conclusion":"success","ext":"","suite":30,"app":"some-other-app","url":"https://example.invalid/12"}'
[ "$(t30_helper "$OWN$nl$(api 9 completed failure 20)$nl$FOREIGN")" = 0 ] || bad="$bad foreign-ignored"
[ "$(t30_helper "$OWN$nl$FOREIGN")" = 1 ] || bad="$bad foreign-not-api"
rc=$(T30_GH_FAIL=1 t30_helper "$OWN$nl$(api 9 completed failure 20)"); [ "$rc" = 1 ] || bad="$bad gh-fail"
set +e
"$HELPER" o/r not-a-sha "Merge clearance gate" 777 >/dev/null 2>&1; [ $? = 2 ] || bad="$bad usage-sha"
"$HELPER" o/r "$SHA30" "Merge clearance gate" 77x >/dev/null 2>&1; [ $? = 2 ] || bad="$bad usage-run"
"$HELPER" o/r "$SHA30" "" 777 >/dev/null 2>&1; [ $? = 2 ] || bad="$bad usage-name"
set -e
if [ -z "$bad" ]; then
  pass "#2247: the lineage helper is established only when every current Checks-API run blocks, outside this run's own suite"
else
  fail "#2247 lineage helper wrong:$bad"
fi

echo; echo "--- Test 30g (#3070): the lineage helper refuses a blocking run in a suite GitHub ignores"
# filter=latest picks the newest run per check SUITE, but required checks
# count only the newest suite per workflow and event. The Checks-API lineage
# joins whichever Actions suite came first on the head; once that workflow
# runs again there, the red Checks-API run is ignored and a non-failing
# job-native run alone satisfies the context. Before #3070 the helper never
# read the workflow runs, so the superseded and unverifiable cases below
# exited 0 and the pending arm concluded non-failing.
wpage() {  # <total> <run objects...> -> one projected page
  local total=$1; shift
  local IFS=,
  printf '{"total":%s,"runs":[%s]}' "$total" "$*"
}
wrun() {  # <run id> <workflow id> <suite> <event> [name]
  printf '{"id":%s,"workflow_id":%s,"check_suite_id":%s,"event":"%s","name":"%s"}' "$1" "$2" "$3" "$4" "${5:-W$2}"
}
OWN_W=$(wrun 777 1 10 pull_request "Merge Clearance Gate")
SHARED_W=$(wrun 620 3 20 pull_request "Auto-clear blocking labels")
NEWER_W=$(wrun 640 3 25 pull_request "Auto-clear blocking labels")
RED_API="$OWN$nl$(api 9 completed failure 20)"
t30f() {  # <wruns> [extra env assignment...] -> "rc|first line of stdout"
  local w=$1; shift
  : > "$T30/gh.log"
  set +e
  HOUT=$(env "$@" T30_RUNS="$RED_API" T30_WRUNS="$w" GH_LOG="$T30/gh.log" PATH="$T30/hbin:$PATH" \
         "$HELPER" o/r "$SHA30" "Merge clearance gate" 777 2>&1)
  HRC=$?
  set -e
  printf '%s|%s' "$HRC" "$(printf '%s\n' "$HOUT" | head -1)"
}
bad=""
# Normal: the shared suite is the newest of its workflow and event.
r=$(t30f "$(wpage 2 "$OWN_W" "$SHARED_W")")
case "$r" in "0|established: "*"GitHub counts the blocking suite"*) ;; *) bad="$bad current($r)";; esac
grep -q "actions/runs" "$T30/gh.log" || bad="$bad current-no-read"
grep -q "head_sha=$SHA30" "$T30/gh.log" || bad="$bad current-head"
# A newer run of the same workflow with ANOTHER event does not supersede it.
r=$(t30f "$(wpage 3 "$OWN_W" "$SHARED_W" "$(wrun 650 3 26 push)")")
case "$r" in 0\|*) ;; *) bad="$bad other-event-current($r)";; esac
# Superseded: a newer run of the shared suite's workflow and event exists.
r=$(t30f "$(wpage 3 "$OWN_W" "$SHARED_W" "$NEWER_W")")
case "$r" in "3|blocking check sits in a superseded suite: "*"superseded by run 640"*) ;; *) bad="$bad superseded($r)";; esac
# Superseded across pages, in either order.
r=$(t30f "$(wpage 3 "$NEWER_W")$nl$(wpage 3 "$OWN_W" "$SHARED_W")")
case "$r" in 3\|*) ;; *) bad="$bad superseded-paged($r)";; esac
# Superseded: the shared suite's run is for an event GitHub does not evaluate.
r=$(t30f "$(wpage 2 "$OWN_W" "$(wrun 620 3 20 workflow_dispatch)")")
case "$r" in "3|"*"an event GitHub does not evaluate"*) ;; *) bad="$bad unevaluated-event($r)";; esac
# Unverifiable: the read fails (a 403 without actions: read, a rate limit).
r=$(t30f "" T30_WR_FAIL=1)
case "$r" in "4|suite eligibility unverifiable: could not read the workflow runs"*) ;; *) bad="$bad read-fail($r)";; esac
# Unverifiable: the suite maps to no listed workflow run.
r=$(t30f "$(wpage 1 "$OWN_W")")
case "$r" in "4|suite eligibility unverifiable: "*"map to no workflow run"*) ;; *) bad="$bad unmapped($r)";; esac
# Unverifiable: the listing is capped or moved between pages.
r=$(t30f "$(wpage 1200 "$OWN_W" "$SHARED_W")")
case "$r" in "4|"*"incomplete"*) ;; *) bad="$bad capped($r)";; esac
r=$(t30f "$(wpage 2 "$OWN_W" "$SHARED_W")$nl$(wpage 3 "$SHARED_W")")
case "$r" in "4|"*) ;; *) bad="$bad page-drift($r)";; esac
# Unverifiable: a malformed, shapeless or empty answer.
r=$(t30f 'not json'); case "$r" in 4\|*) ;; *) bad="$bad malformed($r)";; esac
r=$(t30f '{"total":1,"runs":[{"id":620,"workflow_id":3,"event":"pull_request"}]}')
case "$r" in "4|"*"unexpected shape"*) ;; *) bad="$bad no-suite-field($r)";; esac
r=$(t30f ''); case "$r" in 4\|*) ;; *) bad="$bad empty($r)";; esac
# Unverifiable: the shared rule is missing next to the helper.
T30L="$T30/nolib"; mkdir -p "$T30L/scripts"; cp "$HELPER" "$T30L/scripts/"
set +e
LOUT=$(T30_RUNS="$RED_API" GH_LOG="$T30/gh.log" PATH="$T30/hbin:$PATH" \
       "$T30L/scripts/gate-api-lineage-blocking.sh" o/r "$SHA30" "Merge clearance gate" 777 2>&1)
LRC=$?
set -e
{ [ "$LRC" = 4 ] && printf '%s' "$LOUT" | grep -q 'check-suite-currency.sh is missing'; } || bad="$bad no-lib($LRC)"
# Conditions 1-4 still come first: a failing one exits 1 without spending
# the workflow-run read.
: > "$T30/gh.log"
set +e
T30_RUNS="$OWN$nl$(api 9 completed success 20)" T30_WRUNS="$(wpage 3 "$OWN_W" "$SHARED_W" "$NEWER_W")" \
  GH_LOG="$T30/gh.log" PATH="$T30/hbin:$PATH" "$HELPER" o/r "$SHA30" "Merge clearance gate" 777 >/dev/null 2>&1
LRC=$?
set -e
[ "$LRC" = 1 ] || bad="$bad green-first($LRC)"
grep -q "actions/runs" "$T30/gh.log" && bad="$bad green-read-runs"
if [ -z "$bad" ]; then
  pass "#3070: the lineage helper is established only while GitHub counts the blocking suite; superseded exits 3, unverifiable exits 4"
else
  fail "#3070 lineage helper suite eligibility wrong:$bad"
fi

echo; echo "--- Test 30d (#2247): lineage confirmation, native conclusion and the Checks-API write"
# Lineage step with a stand-in helper.
bad=""
# Called with a redirect rather than inside $( ), so LOUT survives the call.
t30_lin() {  # <helper-rc|absent> ; writes the api_blocking output to $T30/lin.res
  t30_reset
  rm -f "$T30/wd/scripts/gate-api-lineage-blocking.sh"
  if [ "$1" != absent ]; then
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/helper-args"\nexit %s\n' "$T30" "$1" \
      > "$T30/wd/scripts/gate-api-lineage-blocking.sh"
    chmod +x "$T30/wd/scripts/gate-api-lineage-blocking.sh"
  fi
  : > "$T30/helper-args"
  set +e
  LOUT=$(REPO=o/r HEAD_SHA="$SHA30" RUN_ID=777 CHECK_NAME="Merge clearance gate" t30_run_e "$LIN_BODY")
  LRC=$?
  set -e
  { [ "$LRC" = 0 ] || echo "step-failed"; t30_out api_blocking; } > "$T30/lin.res"
}
t30_lin 0; [ "$(cat "$T30/lin.res")" = true ] || bad="$bad helper-ok"
grep -qx "o/r $SHA30 Merge clearance gate 777" "$T30/helper-args" || bad="$bad helper-args"
t30_lin 1; [ -z "$(cat "$T30/lin.res")" ] || bad="$bad helper-no"
printf '%s' "$LOUT" | grep -q '::warning::' || bad="$bad helper-no-warn"
t30_lin 2; [ -z "$(cat "$T30/lin.res")" ] || bad="$bad helper-usage"
t30_lin absent; [ -z "$(cat "$T30/lin.res")" ] || bad="$bad helper-absent"
printf '%s' "$LOUT" | grep -q '::warning::' || bad="$bad absent-warn"
# #3070: a superseded or unverifiable suite leaves api_blocking unset and
# names the refusal; a plain "not established" names none.
# Each refusal also leaves the step itself succeeding under `bash -e`, so
# the report step runs and can name it (lin.res holds "step-failed" if not).
t30_lin 3; [ -z "$(cat "$T30/lin.res")" ] || bad="$bad helper-superseded"
[ "$(t30_out refusal)" = superseded ] || bad="$bad refusal-superseded"
printf '%s' "$LOUT" | grep -q '::warning::.*superseded check suite' || bad="$bad superseded-warn"
t30_lin 4; [ -z "$(cat "$T30/lin.res")" ] || bad="$bad helper-unverifiable"
[ "$(t30_out refusal)" = unverifiable ] || bad="$bad refusal-unverifiable"
t30_lin 1; [ -z "$(t30_out refusal)" ] || bad="$bad refusal-on-plain-no"
t30_lin 0; [ -z "$(t30_out refusal)" ] || bad="$bad refusal-on-ok"
rm -f "$T30/wd/scripts/gate-api-lineage-blocking.sh"
# Report step: the full conjunction, and nothing less.
rv2() { RC="$1" VERDICT="$2" PENDING="$3" API_BLOCKING="$4" t30_run "$RV2_BODY" >/dev/null 2>&1; }
rv2 1 blocked true true    || bad="$bad rv-pending"
rv2 1 blocked true ''      && bad="$bad rv-pending-unconfirmed"
rv2 1 blocked false true   && bad="$bad rv-not-pending"
rv2 1 blocked '' ''        && bad="$bad rv-blocked"
rv2 1 absent true true     && bad="$bad rv-no-blocked-line"
rv2 2 absent true true     && bad="$bad rv-infra"
rv2 0 absent true true     && bad="$bad rv-rc0-no-pass"
rv2 3 absent true true     && bad="$bad rv-unknown-rc"
rv2 0 pass '' ''           || bad="$bad rv-pass"
RVOUT=$(RC=1 VERDICT=blocked PENDING=true API_BLOCKING=true t30_run "$RV2_BODY")
printf '%s' "$RVOUT" | grep -q '::notice::Merge clearance is PENDING' || bad="$bad rv-notice"
# #3070: a refused lineage still fails the native run, under its own error
# title, on the pending arm and on the #2286 budget arm alike; a real block
# carries no such text.
rv3() {  # <refusal> [NAME=value...] ; sets RV3_OUT and RV3_RC
  local ref=$1; shift
  set +e
  RV3_OUT=$(
    for kv in "$@"; do export "${kv?}"; done
    RC=1 VERDICT=blocked PENDING=true API_BLOCKING='' LINEAGE_REFUSAL="$ref" t30_run "$RV2_BODY"
  )
  RV3_RC=$?
  set -e
}
rv3 superseded
{ [ "$RV3_RC" != 0 ] && printf '%s' "$RV3_OUT" | grep -q '::error title=Blocking check sits in a superseded suite (#3070)::'; } \
  || bad="$bad rv-superseded($RV3_RC)"
printf '%s' "$RV3_OUT" | grep -q '::notice::' && bad="$bad rv-superseded-notice"
rv3 unverifiable
{ [ "$RV3_RC" != 0 ] && printf '%s' "$RV3_OUT" | grep -q '::error title=Suite eligibility unverifiable (#3070)::'; } \
  || bad="$bad rv-unverifiable($RV3_RC)"
rv3 superseded BUDGET_SKIP=true
{ [ "$RV3_RC" != 0 ] && printf '%s' "$RV3_OUT" | grep -q 'superseded suite (#3070)' \
  && printf '%s' "$RV3_OUT" | grep -q '#2286'; } || bad="$bad rv-budget-superseded($RV3_RC)"
rv3 ''
{ [ "$RV3_RC" != 0 ] && ! printf '%s' "$RV3_OUT" | grep -q '#3070'; } || bad="$bad rv-no-refusal($RV3_RC)"
set +e
RV3_OUT=$(RC=1 VERDICT=blocked PENDING=false API_BLOCKING='' LINEAGE_REFUSAL=superseded t30_run "$RV2_BODY")
RV3_RC=$?
set -e
{ [ "$RV3_RC" != 0 ] && ! printf '%s' "$RV3_OUT" | grep -q '#3070'; } || bad="$bad rv-real-block-refusal($RV3_RC)"
# The same pending verdict still closes the Checks-API hold as FAILURE.
# #906 also binds this write to the trusted default revision. Both fake
# reads must agree so the later clearance case exercises a genuine success.
export T30_TRUSTED_REVISION="$SHA30"
cat > "$T30/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
if [ "$1" = pr ] && [ "$2" = view ]; then printf '%s\n' "$T30_HEAD"; fi
if [ "$1" = api ] && [ "$2" = repos/o/r/commits/HEAD ]; then printf '%s\n' "$T30_TRUSTED_REVISION"; fi
exit 0
STUB
cat > "$T30/bin/git" <<'STUB'
#!/bin/sh
printf '%s\n' "$T30_TRUSTED_REVISION"
STUB
printf '#!/bin/sh\nexit 0\n' > "$T30/bin/sleep"
chmod +x "$T30/bin/gh" "$T30/bin/git" "$T30/bin/sleep"
t30_reset
printf 'gate output\n' > "$T30/mcg-summary.txt"
T30_HEAD="$SHA30" REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA30" RC=1 VERDICT=blocked \
  t30_run "$P2B_BODY" >/dev/null
grep -q 'conclusion=failure' "$T30/gh.log" || bad="$bad api-not-red"
grep -q 'conclusion=success' "$T30/gh.log" && bad="$bad api-green"
if [ -z "$bad" ]; then
  pass "#2247: native non-failing needs pending AND a confirmed blocking lineage; every real block, infra exit and unrecognised rc still fails; the Checks-API hold still closes as failure"
else
  fail "#2247 native/lineage mapping wrong:$bad"
fi

echo; echo "--- Test 30e (#2247): several pending events, then clearance, reach CLEAN with no rerun"
# Drive the extracted steps through a review: four pending events, then the
# cleared one. A stand-in for GitHub's combination of the two lineages: the
# head blocks while ANY job-native run of the context failed (each sits in its
# own suite and is never retired) or the newest Checks-API run is not green.
bad=""
native_failures=0
api_latest=""
t30_event() {  # <gate-rc> <line> <write> -> updates native_failures, api_latest
  local pending rc
  t30_reset
  T30_RC="$1" T30_LINE="$2" T30_WRITE="$3" PR_NUMBER=7 REPO=o/r t30_run "$GATE_BODY" >/dev/null
  pending=$(t30_out pending)
  # Phase 2 publishes the evaluation into the Checks-API lineage.
  T30_HEAD="$SHA30" REPO=o/r PR_NUMBER=7 CHECK_ID=42 HEAD_SHA="$SHA30" RC="$1" \
    VERDICT="$(t30_out verdict)" t30_run "$P2B_BODY" >/dev/null
  if grep -q 'conclusion=success' "$T30/gh.log"; then api_latest=success; else api_latest=failure; fi
  # The lineage helper reads that newest Checks-API run.
  local lin=''
  if [ "$pending" = true ] && [ "$api_latest" != success ]; then lin=true; fi
  set +e
  RC="$1" VERDICT="$(t30_out verdict)" PENDING="$pending" API_BLOCKING="$lin" \
    t30_run "$RV2_BODY" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" = 0 ] || native_failures=$((native_failures + 1))
}
merge_state() {
  if [ "$native_failures" -gt 0 ] || [ "$api_latest" != success ]; then echo BLOCKED; else echo CLEAN; fi
}
set +e
for _ in 1 2 3 4; do t30_event 1 "$BLK" pending; done
[ "$native_failures" = 0 ] || bad="$bad native-failures-accumulated($native_failures)"
[ "$(merge_state)" = BLOCKED ] || bad="$bad open-before-clearance"
t30_event 0 'Merge clearance: PASS — cleared' ''
[ "$(merge_state)" = CLEAN ] || bad="$bad not-clean-after-clearance"
# Control: the same review before #2247 (no pending verdict reaches the job)
# leaves four failed job-native runs, so the head stays blocked after clearance.
native_failures=0
for _ in 1 2 3 4; do t30_event 1 "$BLK" ''; done
t30_event 0 'Merge clearance: PASS — cleared' ''
{ [ "$native_failures" = 4 ] && [ "$(merge_state)" = BLOCKED ]; } || bad="$bad control($native_failures)"
set -e
if [ -z "$bad" ]; then
  pass "#2247: four pending review events leave no failed job-native run; the head is blocked until clearance and clean after it, with no rerun (control without the verdict stays blocked)"
else
  fail "#2247 review-to-clearance sequence wrong:$bad"
fi
rm -rf "$T30"

# Test 30f (#2247): the fence pins on the pending arm reject each unbound
# shape. Inside the re-entrancy guard, like every other mcg22 case.
if [ -z "${MCG_SKIP_FIX3_SELFTEST:-}" ] && declare -f mcg22_case >/dev/null 2>&1; then
MCG_TAG='#2247'
mcg22_case pending-const \
  's{PENDING: \$\{\{ steps\.gate\.outputs\.pending \}\}}{PENDING: "true"}' \
  fail '[#2247 pending arm]'
mcg22_case api-blocking-const \
  's{API_BLOCKING: \$\{\{ steps\.lineage\.outputs\.api_blocking \}\}}{API_BLOCKING: "true"}' \
  fail '[#2247 pending arm]'
mcg22_case lineage-id \
  's{^        id: lineage$}{        id: lineage2}m' \
  fail '[#2247 pending arm]'
mcg22_case lineage-context \
  's{(Confirm the Checks-API lineage blocks while pending.*?CHECK_NAME: )"Merge clearance gate"}{$1"Codex P1 unresolved threads"}s' \
  fail '[#2247 pending arm]'
mcg22_case lineage-run-id \
  's{RUN_ID: \$\{\{ github\.run_id \}\}}{RUN_ID: "1"}' \
  fail '[#2247 pending arm]'
mcg22_case lineage-helper-dropped \
  's{helper=scripts/gate-api-lineage-blocking\.sh}{helper=scripts/true.sh}' \
  fail '[#2247 pending arm]'
mcg22_case lineage-if-unguarded \
  's{if: \$\{\{ \(steps\.gate\.outputs\.pending == .true. \|\| steps\.budget\.outputs\.skip == .true. \|\| steps\.gate\.outputs\.rate_limited == .true.\) && steps\.open\.outputs\.id != .. \}\}}{if: \$\{\{ always() && steps.open.outputs.id != \x27\x27 \}\}}' \
  fail '[#850 producer eligibility]'
mcg22_case lineage-step-removed \
  's{      - name: Confirm the Checks-API lineage blocks while pending \(#2247\)\n.*?(      - name: Report gate verdict)}{$1}s' \
  fail '[#2247 pending arm]'
unset MCG_TAG
fi

# Test 30g (#2286): the fence pins on the budget guard reject each shape that
# would let a run that evaluated nothing look green, or turn the guard off.
if [ -z "${MCG_SKIP_FIX3_SELFTEST:-}" ] && declare -f mcg22_case >/dev/null 2>&1; then
MCG_TAG='#2286'
mcg22_case budget-skip-closes-green \
  's{(if \[ "\$\{BUDGET_SKIP:-\}" = true \] \|\| \[ "\$\{RATE_LIMITED:-\}" = true \]; then\n.*?)conclusion="failure"}{$1conclusion="success"}s' \
  fail '[#2286 budget guard]'
mcg22_case budget-report-unconditional \
  's{(if \[ "\$\{API_BLOCKING:-\}" = true \]; then\n.*?exit 0\n\s*fi\n.*?)exit 1}{$1exit 0}s' \
  fail '[#2286 budget guard]'
mcg22_case budget-skip-const \
  's{(Report gate verdict.*?)BUDGET_SKIP: \$\{\{ steps\.budget\.outputs\.skip \}\}}{$1BUDGET_SKIP: "true"}s' \
  fail '[#2286 budget guard]'
mcg22_case budget-knob-malformed \
  's{(Installation budget guard \(#2286\).*?BUDGET_RESERVE_REQUESTS: )"200"}{$1"two hundred"}s' \
  fail '[#2286 budget guard]'
mcg22_case budget-open-id-unbound \
  's{OPEN_ID: \$\{\{ steps\.open\.outputs\.id \}\}}{OPEN_ID: "1"}' \
  fail '[#2286 budget guard]'
mcg22_case fp-skip-const \
  's{(Report gate verdict.*?)FP_SKIP: \$\{\{ steps\.fp\.outputs\.skip \}\}}{$1FP_SKIP: "true"}s' \
  fail '[#2920 fingerprint binding]'
mcg22_case fp-before-const \
  's{FP_BEFORE: \$\{\{ steps\.fp\.outputs\.before \}\}}{FP_BEFORE: "aaaa"}' \
  fail '[#2920 fingerprint binding]'
mcg22_case budget-gate-if-dropped \
  's{(      - name: Run scripts/merge-clearance-gate\.sh\n        id: gate\n)        if: [^\n]*\n}{$1        if: \$\{\{ always() \}\}\n}' \
  fail '[#850 producer eligibility]'
unset MCG_TAG
fi

# ---------------------------------------------------------------------------
echo
echo "============================================"
echo "test_merge_clearance_gate.sh: $PASS passed, $FAIL failed"
echo "============================================"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0

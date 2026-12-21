#!/usr/bin/env bash
# tests/test_codex_review_check_required_checks.sh
#
# Regression coverage for gate (a)'s annex-awareness in
# scripts/codex-review-check.sh (#655): when branch protection lists SOME
# required checks (the common case), gate (a) narrows its "must be green"
# scrutiny to that list — so a consumer's optional, never-propagated #601
# repo_lint_local.yml annex check is silently excluded, even when it is red,
# entirely missing, or shares a name with an unrelated check. Branch
# protection cannot require it centrally — the annex is per-consumer and
# never propagated, so there is no canonical PR to add it fleet-wide (that
# half is a human branch-protection change; see #655). This closes the
# agent-doable half across thirteen rounds of Codex findings; only the
# architecturally-significant ones are summarized here (see git history /
# PR #687 for the full round-by-round detail):
#
#   Rounds 1-4: force-include the annex's check into gate (a)'s scrutiny
#   (including when branch protection requires nothing at all), derive its
#   real job name(s) instead of assuming the "repo-lint-local" filename
#   convention, skip matrix-strategy jobs during name derivation (their
#   expanded names cannot be predicted), and distinguish a persistent 403
#   from a transient probe error.
#
#   Round 5 (superseding rounds 2-4's MISSING-injection approach): rounds
#   2-4 forced a synthetic MISSING requirement for a derived check name
#   that had not yet reported, which turns into a PERMANENT deadlock for a
#   persistent 403, an all-matrix annex, or a path-filtered annex that
#   legitimately never runs for a given diff. Replaced with a workflow-wide
#   scan: any REPORTED entry belonging to the annex's own workflow (matched
#   by workflow identity, not by a specific check name) that is non-green is
#   unioned into BAD_CHECKS directly -- catching a matrix-leg failure
#   without its expanded name, and never inventing a requirement for a
#   check that may never report.
#
#   Rounds 6-9: fold in an omitted top-level `name:` (falls back to the
#   workflow file path GitHub itself displays), allow YAML aliases in the
#   annex (bounded by size/token-count DoS guards against "billion
#   laughs", refined twice more to stop over-counting quoted and hyphenated
#   path globs as alias tokens), and treat an annex with no restricting
#   trigger filter (paths/paths-ignore/branches/branches-ignore, and a
#   pull_request `types` list that still includes synchronize) as
#   guaranteed to eventually report -- so zero reported entries blocks
#   (not-yet-clean) instead of silently passing, including for a
#   same-repo-gated push-only annex (a push trigger never fires in this
#   repo for a fork PR).
#
#   Round 10: removed the annex-derived-name merge into REQUIRED_JSON
#   entirely (both the empty- and non-empty-required-checks branches) --
#   that merge was name-only, so a consumer whose annex job happened to
#   share a bare name with an unrelated, non-required check from a
#   DIFFERENT workflow would make that unrelated check mandatory too,
#   wrongly blocking gate (a) with a fully green annex. The workflow-wide
#   scan (round 5) already independently and safely enforces the annex by
#   workflow identity, immune to this collision, so no merge is needed at
#   all any more. Also added a conventional-name (not workflow-based, since
#   the real identity is unknown) fallback scan for when the annex probe
#   cannot determine a workflow identity at all (403 / unparseable /
#   indeterminate error) -- catching a REPORTED bad conclusion under the
#   literal name "repo-lint-local" without requiring its presence, so a
#   persistent 403 still cannot deadlock the gate.
#
#   Rounds 11-12: evaluate branch/tag filters against the real base/head ref
#   instead of blanket-disqualifying on their mere presence, add isRequired
#   scoping for the canonical (workflow-less) required-check match, and
#   paginate the statusCheckRollup fetch (a fixed first-100-contexts page
#   silently hid every later entry on a long-lived PR).
#
#   Round 13: the branch-glob matcher switched from File.fnmatch (which
#   cannot represent a `+` quantifier, e.g. a documented semver branch
#   pattern) to a Ruby Regexp translator; a push trigger with BOTH branches
#   and tags was wrongly disqualified by tags presence alone (GitHub runs it
#   for the matching branch push too); the workflow-wide annex scan now
#   groups by check name and picks a pending-preferred/latest-completed
#   winner per name, so a stale failed rerun superseded by a later success
#   no longer blocks forever; and workflow identity for the annex scan
#   switched from the freely-editable .workflowName display string to the
#   stable, file-derived .workflowPath, closing a collision risk when two
#   workflow files declare the same top-level `name:`.
#
# The full gate (a) needs network (statusCheckRollup + branch-protection API
# reads + the annex Contents API probe); this test pins (1) the structural
# presence of each fix in the real script and (2) the jq logic inline — the
# same inline-literal pattern test_codex_review_check_verdict.sh and
# test_codex_review_check_resolution.sh use. KEEP THE INLINE FILTERS BELOW IN
# SYNC with scripts/codex-review-check.sh's gate (a).
#
# Bash 3.2 portable. Runs without network (the annex-probe + ruby-yaml
# derivation itself — including the matrix-skip and name+workflow pairing —
# is validated by real/synthetic ruby invocations during development; see
# the PR/issue #655 discussion — but is not re-exercised here since this
# suite runs offline).

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/codex-review-check.sh"
[ -r "$SCRIPT" ] || { echo "missing $SCRIPT" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available" >&2; exit 0; }

PASS=0; FAIL=0; SKIP=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# ── 1. Structural: the real script probes the annex, derives (name,
#      workflow) pairs plus the annex's own workflow name, skips
#      matrix-strategy jobs during name derivation, and scans the annex's
#      workflow for any reported non-green conclusion (#655 round 5,
#      superseding the earlier MISSING-injection approach).
if grep -q 'ANNEX_CHECKS_JSON' "$SCRIPT" \
   && grep -q 'ANNEX_WORKFLOW_NAME' "$SCRIPT" \
   && grep -q 'doc\["jobs"\].each do |id, job|' "$SCRIPT" \
   && grep -q 'workflow_name = doc\["name"\] ? doc\["name"\].to_s : "\.github/workflows/repo_lint_local\.yml"' "$SCRIPT" \
   && grep -q 'ANNEX_WORKFLOW_BAD' "$SCRIPT" \
   && grep -q "#655" "$SCRIPT"; then
  pass "codex-review-check.sh gate (a) probes the annex, derives (name, workflow) pairs plus the annex workflow name, and scans it for reported failures (#655)"
else
  fail "codex-review-check.sh gate (a) is missing the annex probe / (name, workflow) derivation / workflow-wide bad-conclusion scan (#655)"
fi

# Codex P2 (#655 round 6, "use the file path when the annex omits name"):
# an all-matrix annex with no top-level `name:` used to yield an EMPTY
# workflow name, disabling the workflow-wide scan entirely even though the
# annex genuinely exists and reports real check runs under GitHub's own
# file-path display fallback. Verify the fallback and its trigger condition
# (doc["name"] falsy) are both present, not just a change to some other line.
if grep -q 'doc\["name"\] ? doc\["name"\].to_s : "\.github/workflows/repo_lint_local\.yml"' "$SCRIPT"; then
  pass "codex-review-check.sh falls back to the workflow file path when the annex omits a top-level name: key (#655 round 6)"
else
  fail "codex-review-check.sh does not fall back to the workflow file path when the annex's name: key is absent (#655 round 6)"
fi

# Codex P1 (#655 round 7, "keep rollup when annex only has matrix jobs"):
# an all-matrix annex has an empty ANNEX_CHECK_NAMES_JSON but a populated
# ANNEX_WORKFLOW_NAME. The empty-required-checks branch used to key ONLY on
# ANNEX_CHECK_NAMES_JSON's length to decide whether to wipe ROLLUP_JSON to
# `[]`, so an all-matrix annex took the "no annex" path and the workflow-
# wide scan below lost its data source, hiding a reported matrix-leg
# failure. Fixed by freezing a copy of the rollup BEFORE any
# branch-protection-driven wiping can touch it, and pointing the
# workflow-wide scan at that frozen copy instead of the (possibly wiped)
# $ROLLUP_JSON -- decoupling the two consumers entirely rather than trying
# to special-case the wiping branch.
if grep -q 'ANNEX_SCAN_ROLLUP_JSON="\$ROLLUP_JSON"' "$SCRIPT" \
   && grep -q 'ANNEX_WORKFLOW_SUITE_MATCHES=\$(echo "\$ANNEX_SCAN_ROLLUP_JSON"' "$SCRIPT"; then
  pass "codex-review-check.sh freezes a pristine rollup copy for the workflow-wide scan, immune to later required-checks-driven wiping (#655 round 7)"
else
  fail "codex-review-check.sh's workflow-wide scan is not decoupled from ROLLUP_JSON wiping (#655 round 7)"
fi
# The frozen copy must be taken BEFORE the empty-required-checks branch's
# wipe, not after -- grep the line numbers to guard against a future edit
# reordering them back into the bug.
freeze_line=$(grep -n 'ANNEX_SCAN_ROLLUP_JSON="\$ROLLUP_JSON"' "$SCRIPT" | head -1 | cut -d: -f1)
wipe_line=$(grep -n "ROLLUP_JSON='{\"statusCheckRollup\":\[\]}'" "$SCRIPT" | head -1 | cut -d: -f1)
if [ -n "$freeze_line" ] && [ -n "$wipe_line" ] && [ "$freeze_line" -lt "$wipe_line" ]; then
  pass "codex-review-check.sh freezes the annex-scan rollup copy before the empty-required-checks branch's wipe, not after (#655 round 7)"
else
  fail "codex-review-check.sh's frozen rollup copy is not positioned before the wipe (freeze_line=$freeze_line wipe_line=$wipe_line)"
fi

# Codex P1 (#655 round 7, "parse valid annex workflows that use YAML
# aliases"): GitHub Actions supports YAML anchors/aliases in workflow
# files, but Psych safe_load's aliases:false default rejected any alias
# and treated the whole annex as unparseable. Allowing aliases outright
# would reopen a YAML alias-expansion ("billion laughs") DoS against the
# script parsing a PR's own branch content -- guarded here with a byte-size
# cap and a raw anchor/alias token-count cap, both checked BEFORE the
# actual parse (the danger is in the expansion, not the input size).
if grep -q 'doc = YAML.safe_load(raw, aliases: true)' "$SCRIPT" \
   && grep -q 'if raw.bytesize > 100_000' "$SCRIPT"; then
  pass "codex-review-check.sh allows YAML aliases when parsing the annex, bounded by a byte-size DoS guard (#655 round 7)"
else
  fail "codex-review-check.sh does not allow YAML aliases with the expected byte-size DoS guard (#655 round 7)"
fi

# Codex P2 (#655 round 8, "avoid treating path globs as YAML aliases") and
# round 9 ("do not count glob hyphens as YAML aliases"): the round-7
# token-count guard's naive `[&*]word` scan counted an ordinary glob like
# `**/*.ts` (round 8) or a hyphenated one like `component-*.ts` (round 9,
# since a bare trailing `-` was accepted as a structural position ANYWHERE
# in the text) as alias tokens -- a legitimate annex with a longer or
# hyphenated filter list could exceed the cap and be treated as
# too-dangerous-to-parse, disabling the workflow-wide scan for a real,
# currently-failing local check. The guard now requires a structural
# position -- start of text; a block-sequence dash anchored to the START
# OF ITS LINE with a mandatory space before its value (round 9's fix,
# excluding a mid-string hyphen like a glob own); or `:`/`,`/`[`/`{`
# anywhere, optionally followed by whitespace -- before counting a token,
# which a quoted (or otherwise validly-unquoted) glob string never
# satisfies.
if grep -qF 'if raw.scan(/(?:\A|^[ \t]*-\s+|[:,\[{]\s*)[&*][A-Za-z0-9_.-]+/).length > 40' "$SCRIPT"; then
  pass "codex-review-check.sh's alias token-count guard requires a line-anchored dash (or other structural position), no longer over-counting quoted or hyphenated path globs (#655 rounds 8-9)"
else
  fail "codex-review-check.sh's alias token-count guard does not use the round-9 line-anchored-dash regex (#655 round 9)"
fi

# Codex P2 (#655 round 8, "wait for unreported unfiltered annex checks"):
# gate (a)'s workflow-wide scan previously treated ANY zero-match case as
# non-blocking, which was too lenient for an annex whose trigger is
# guaranteed to eventually report. A synthetic PENDING entry is unioned
# into BAD_CHECKS in that specific case, mirroring how an in-progress
# entry already blocks (round 6).
if grep -q 'ANNEX_UNFILTERED' "$SCRIPT" \
   && grep -q 'ANNEX_WORKFLOW_MATCH_COUNT' "$SCRIPT" \
   && grep -q '(not yet reported)' "$SCRIPT"; then
  pass "codex-review-check.sh's workflow-wide scan blocks on an unfiltered annex with zero reported entries instead of silently passing (#655 round 8)"
else
  fail "codex-review-check.sh does not treat an unfiltered zero-match annex as not-yet-clean (#655 round 8)"
fi

# Codex P2 (#655 round 9, "honor non-path pull_request filters before
# waiting"): round 8 checked only paths/paths-ignore on the pull_request
# config. Round 9 blanket-disqualified on branches/branches-ignore
# presence too; round 11 replaced that blanket disqualification with an
# actual evaluation (below), since GitHub schedules the workflow whenever
# the real ref matches the filter, not merely when the filter is absent.
# Round 16 replaced the paths/paths-ignore blanket-disqualify with a real
# evaluation too (see the paths_filter_excludes? assertions further
# below), which is why the standalone filter-key list variables are gone.
if grep -qF 'def paths_filter_excludes?(event, cfg, changed_files, changed_files_known)' "$SCRIPT" \
   && ! grep -qF 'pr_filter_keys = ["paths", "paths-ignore"]' "$SCRIPT" \
   && ! grep -qF 'push_filter_keys = ["paths", "paths-ignore"]' "$SCRIPT"; then
  pass "codex-review-check.sh's generic filter-key lists no longer blanket-disqualify on branches/branches-ignore or paths/paths-ignore, evaluating both instead (#655 rounds 11 and 16)"
else
  fail "codex-review-check.sh's filter-key handling does not match the expected round-16 shape (#655 round 16)"
fi

# Codex P2 (#655 round 11, "evaluate base-branch filters before passing"):
# `pull_request: {branches: [main]}` still runs for every PR targeting
# main -- blanket-disqualifying "unfiltered" on mere presence (round 9-10)
# wrongly treated a genuinely-unfiltered-for-THIS-PR annex as filtered.
# Evaluated against the real ref instead: pull_request compares the PRs
# BASE ref; push compares the ref actually being pushed, which for a
# same-repo PRs synchronize is its own HEAD ref, not base -- these must
# be genuinely different variables/inputs, not the same one reused.
# Round 16 dropped the (by-then only paths-related) filter_keys parameter
# from trigger_unfiltered's signature entirely, since paths/paths-ignore
# evaluation moved into paths_filter_excludes? and no other key used it.
if grep -qF 'def branch_filter_excludes?(cfg, branch)' "$SCRIPT" \
   && grep -qF 'def branch_matches?(pattern, branch)' "$SCRIPT" \
   && grep -qF 'pr_unfiltered = trigger_unfiltered.call("pull_request", ENV["ANNEX_BASE_BRANCH"])' "$SCRIPT" \
   && grep -qF 'push_unfiltered = trigger_unfiltered.call("push", ENV["ANNEX_HEAD_BRANCH"])' "$SCRIPT"; then
  pass "codex-review-check.sh evaluates branches/branches-ignore against the correct ref per event type (#655 round 11)"
else
  fail "codex-review-check.sh does not evaluate branches/branches-ignore against the real base/head ref (#655 round 11)"
fi

# Codex P2 (#655 round 12, "honor GitHub Actions branch glob semantics"):
# GitHub docs specify a single `*` does NOT cross a `/` (feature/* excludes
# feature/foo/bar) while `**` DOES; patterns are also evaluated IN ORDER
# with an optional `!` prefix negating a prior match, which the round-11
# `any?` check ignored entirely. Round 12 used File.fnmatch (FNM_PATHNAME
# applied only for non-globstar patterns) for the star distinction.
if grep -qF 'def branch_matches_list?(patterns, branch)' "$SCRIPT" \
   && grep -qF 'included = false if branch_matches?(raw[1..], branch)' "$SCRIPT" \
   && grep -qF 'included = true if branch_matches?(raw, branch)' "$SCRIPT"; then
  pass "codex-review-check.sh evaluates branch patterns in order with ! negation, a later pattern overriding an earlier one (#655 round 12)"
else
  fail "codex-review-check.sh does not evaluate branch patterns in order with ! negation support (#655 round 12)"
fi

# Codex P2 (#655 round 13, "use an Actions-compatible branch glob matcher"):
# the round-12 fnmatch version could not represent a `+` repetition
# quantifier (e.g. `v[12].[0-9]+.[0-9]+`, GitHub's documented semver-branch
# example) -- fnmatch always treats `+` as a literal character and returns
# false. Replaced with a translator converting each documented glob token
# (*, **, ?, [...], +) into an equivalent Ruby Regexp, matched via
# Regexp#match? -- Regexp natively supports quantifiers and character
# classes, so one mechanism now covers the full documented syntax. Round
# 14 added backslash escaping for literal special characters in branch or
# tag names, as GitHub documents for these same patterns.
if grep -qF 'def branch_pattern_to_regex(pattern)' "$SCRIPT" \
   && grep -qF 'branch_pattern_to_regex(pattern).match?(branch)' "$SCRIPT" \
   && grep -qF 'tokens << Regexp.escape(chars[i + 1])' "$SCRIPT" \
   && ! grep -qF 'File.fnmatch(pattern, branch, flags)' "$SCRIPT"; then
  pass "codex-review-check.sh translates branch glob patterns into a Ruby Regexp, including escaped literal metacharacters (#655 rounds 13-14)"
else
  fail "codex-review-check.sh does not use the expected regex translator / escaped-literal handling for branch-pattern matching (#655 rounds 13-14)"
fi
# Codex P2 (#655 round 16, "honor ? as an optional-character filter"):
# GitHub documents `?` as matching zero or one of the PRECEDING character
# (e.g. `release?` matches base branch `release` itself), not "exactly
# one arbitrary character" the way POSIX glob/fnmatch define it -- the
# round-13 translator emitted an independent [^/] token instead of
# quantifying whatever came before it.
if grep -qF 'tokens = []' "$SCRIPT" \
   && grep -qF 'tokens[-1] = "(?:#{tokens[-1]})?" if tokens.any?' "$SCRIPT" \
   && ! grep -qF 'result << "[^/]"' "$SCRIPT"; then
  pass "codex-review-check.sh builds a token list so ? can quantify the preceding token instead of matching one arbitrary character (#655 round 16)"
else
  fail "codex-review-check.sh does not use the round-16 token-based ? handling (#655 round 16)"
fi
# End-to-end: the exact semver pattern Codex cited, which fnmatch cannot
# represent at all (it treats `+` as a literal character). KEEP THIS
# EMBEDDED RUBY IN SYNC with scripts/codex-review-check.sh's
# branch_pattern_to_regex -- it is a verbatim copy, not a reimplementation.
branch_pattern_matches() {
  local pattern=$1 branch=$2
  ruby -e '
    def branch_pattern_to_regex(pattern)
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
    puts branch_matches?(ARGV[0], ARGV[1])
  ' "$pattern" "$branch"
}
GOT=$(branch_pattern_matches 'v[12].[0-9]+.[0-9]+' 'v1.20.3')
if [ "$GOT" = "true" ]; then
  pass "regex translator: the documented semver pattern v[12].[0-9]+.[0-9]+ matches v1.20.3 (#655 round 13)"
else
  fail "regex translator (semver match): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches 'v[12].[0-9]+.[0-9]+' 'v3.20.3')
if [ "$GOT" = "false" ]; then
  pass "regex translator: the documented semver pattern v[12].[0-9]+.[0-9]+ does not match v3.20.3 (#655 round 13)"
else
  fail "regex translator (semver non-match): expected false, got $GOT"
fi
GOT=$(branch_pattern_matches 'feature/*' 'feature/foo/bar')
if [ "$GOT" = "false" ]; then
  pass "regex translator: a lone * still does not cross / (round-12 behavior preserved, #655 round 13)"
else
  fail "regex translator (single-star no-cross regression): expected false, got $GOT"
fi
GOT=$(branch_pattern_matches 'feature/**' 'feature/foo/bar')
if [ "$GOT" = "true" ]; then
  pass "regex translator: ** still crosses / (round-12 behavior preserved, #655 round 13)"
else
  fail "regex translator (globstar-crosses regression): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches 'literal/\*' 'literal/*')
if [ "$GOT" = "true" ]; then
  pass "regex translator: escaped * matches a literal * in the branch name (#655 round 14)"
else
  fail "regex translator (escaped literal star): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches 'literal/\*' 'literal/foo')
if [ "$GOT" = "false" ]; then
  pass "regex translator: escaped * no longer behaves as a wildcard (#655 round 14)"
else
  fail "regex translator (escaped star wildcard regression): expected false, got $GOT"
fi
# Codex P2 (#655 round 16, "honor ? as an optional-character filter"):
# the exact example Codex cited -- release? matches base branch release
# itself (zero of the preceding character), and also matches release1
# (one of the preceding character), but not release12 (no room left in
# the pattern for a second extra character).
GOT=$(branch_pattern_matches 'release?' 'release')
if [ "$GOT" = "true" ]; then
  pass "regex translator: release? matches release (zero of the preceding character) (#655 round 16)"
else
  fail "regex translator (? zero-match): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches 'release?' 'releas')
if [ "$GOT" = "true" ]; then
  pass "regex translator: release? matches releas (the preceding character e made optional) (#655 round 16)"
else
  fail "regex translator (? drops preceding char): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches 'release?' 'release1')
if [ "$GOT" = "false" ]; then
  pass "regex translator: release? does not match release1 (? is not a stand-in for an arbitrary extra character) (#655 round 16)"
else
  fail "regex translator (? not a wildcard): expected false, got $GOT"
fi
GOT=$(branch_pattern_matches 'v[12]?' 'v')
if [ "$GOT" = "true" ]; then
  pass "regex translator: ? quantifies a whole preceding [...] class, not just its last character (#655 round 16)"
else
  fail "regex translator (? quantifies bracket class): expected true, got $GOT"
fi
GOT=$(branch_pattern_matches '?main' 'main')
if [ "$GOT" = "true" ]; then
  pass "regex translator: a leading ? with no preceding token is a no-op, not an error (#655 round 16)"
else
  fail "regex translator (leading ? no-op): expected true, got $GOT"
fi

# An unresolvable/unknown branch must conservatively disqualify (treat as
# filtered) rather than guess -- verified via the ruby-level fallback
# check_ci_scripts_wired-adjacent conservative-default philosophy applied
# throughout #655.
if grep -qF 'return true if (cfg.key?("branches") || cfg.key?("branches-ignore")) && !(branch.is_a?(String) && !branch.empty?)' "$SCRIPT"; then
  pass "codex-review-check.sh conservatively disqualifies unfiltered when the relevant branch cannot be resolved (#655 round 11)"
else
  fail "codex-review-check.sh does not conservatively handle an unresolvable branch for branches/branches-ignore evaluation (#655 round 11)"
fi

# Codex P2 (#655 round 11, "treat tag-only push annexes as filtered",
# narrowed in round 13 -- "do not treat tag filters as excluding branch
# pushes"): a push trigger scoped ONLY by tags/tags-ignore (no branches/
# branches-ignore at all) only fires for TAG ref pushes, never an ordinary
# branch push -- which is what a same-repo PRs synchronize always is. But
# GitHub documents branches and tags as combinable on the SAME push
# trigger (runs for a matching branch push OR a matching tag push), so a
# trigger with BOTH keys must still be evaluated by its branches filter --
# round 11 put tags/tags-ignore into the generic filter_keys list checked
# BEFORE branches ever got a chance to match, wrongly disqualifying a push
# GitHub would actually run. push_tag_only_excludes? now only disqualifies
# when branches/branches-ignore is entirely absent.
if grep -qF 'def push_tag_only_excludes?(cfg)' "$SCRIPT" \
   && grep -qF '(cfg.key?("tags") || cfg.key?("tags-ignore")) && !(cfg.key?("branches") || cfg.key?("branches-ignore"))' "$SCRIPT" \
   && grep -qF 'next false if event == "push" && push_tag_only_excludes?(cfg)' "$SCRIPT"; then
  pass "codex-review-check.sh disqualifies a tag-only push trigger as unfiltered via a dedicated helper, not a blanket filter-key (#655 round 13)"
else
  fail "codex-review-check.sh does not disqualify tag-scoped push triggers via push_tag_only_excludes? (#655 round 13)"
fi
# End-to-end: the exact regression Codex found -- a push trigger with BOTH
# branches (matching) AND tags must still be treated as unfiltered, since
# GitHub runs it for the matching branch push regardless of the tags key.
# A direct ruby invocation is used (rather than reimplementing the
# predicate in jq) since the real function is Ruby -- KEEP IN SYNC with
# scripts/codex-review-check.sh's push_tag_only_excludes?.
push_tag_only_excludes_ruby() {
  local has_tags=$1 has_tags_ignore=$2 has_branches=$3 has_branches_ignore=$4
  ruby -e '
    def push_tag_only_excludes?(cfg)
      (cfg.key?("tags") || cfg.key?("tags-ignore")) && !(cfg.key?("branches") || cfg.key?("branches-ignore"))
    end
    cfg = {}
    cfg["tags"] = true if ARGV[0] == "1"
    cfg["tags-ignore"] = true if ARGV[1] == "1"
    cfg["branches"] = true if ARGV[2] == "1"
    cfg["branches-ignore"] = true if ARGV[3] == "1"
    puts push_tag_only_excludes?(cfg)
  ' "$has_tags" "$has_tags_ignore" "$has_branches" "$has_branches_ignore"
}
GOT=$(push_tag_only_excludes_ruby 1 0 1 0)
if [ "$GOT" = "false" ]; then
  pass "push_tag_only_excludes?: tags + branches (both present) does not exclude push -- branches still gets evaluated (#655 round 13, the exact regression fixed)"
else
  fail "push_tag_only_excludes? (tags+branches): expected false, got $GOT"
fi
GOT=$(push_tag_only_excludes_ruby 1 0 0 0)
if [ "$GOT" = "true" ]; then
  pass "push_tag_only_excludes?: tags alone (no branches key at all) still excludes push (#655 round 11 behavior preserved)"
else
  fail "push_tag_only_excludes? (tags only): expected true, got $GOT"
fi
GOT=$(push_tag_only_excludes_ruby 0 0 1 0)
if [ "$GOT" = "false" ]; then
  pass "push_tag_only_excludes?: branches alone (no tags at all) does not exclude push"
else
  fail "push_tag_only_excludes? (branches only): expected false, got $GOT"
fi

# Codex P2 (#655 round 16, "wait for path-matched annex workflows",
# narrowed in round 17 -- "use the event diff when emulating path
# filters"): a paths/paths-ignore key was previously treated as
# unconditionally filtered on mere presence, even when the PRs actual
# changed files match the filter. Path glob syntax documents the SAME
# tokens as branch/tag patterns, so branch_matches_list? is reused.
# `paths` requires at least one changed file to match; `paths-ignore`
# excludes only when EVERY changed file matches the ignore patterns.
# GitHub evaluates a push triggers path filter against the two-dot diff
# of JUST that push, not the whole-PR three-dot diff this fetch
# provides, so only pull_request gets the real evaluation; push keeps
# the always-filtered default. The changed-file list is capped to
# GitHub's own 300-file evaluation limit.
if grep -qF 'def paths_filter_excludes?(event, cfg, changed_files, changed_files_known)' "$SCRIPT" \
   && grep -qF 'return true if event == "push"' "$SCRIPT" \
   && grep -qF 'capped_files = changed_files.first(300)' "$SCRIPT" \
   && grep -qF 'return true unless capped_files.any? { |f| branch_matches_list?(cfg["paths"], f) }' "$SCRIPT" \
   && grep -qF 'return true if capped_files.all? { |f| branch_matches_list?(cfg["paths-ignore"], f) }' "$SCRIPT" \
   && grep -qF 'ANNEX_CHANGED_FILES_JSON=$(fetch_api_array "repos/$REPO/pulls/$PR_NUMBER/files"' "$SCRIPT" \
   && grep -qF 'next false if paths_filter_excludes?(event, cfg, changed_files, changed_files_known)' "$SCRIPT"; then
  pass "codex-review-check.sh evaluates paths/paths-ignore against the PRs real changed files instead of blanket-disqualifying on presence (#655 round 16)"
else
  fail "codex-review-check.sh does not evaluate paths/paths-ignore against real changed files (#655 round 16)"
fi
# Codex P2 (#655 round 17, "fail closed when the changed-file lookup
# fails", Codex; "don't silently treat changed-files API failures as
# filtered out", CodeRabbit): codex-review-check.sh already used
# fetch_api_array (dies on a genuine fetch failure), so this specific
# script never actually reaches ruby with unknown data in practice -- but
# changed_files_known still gates the evaluation for structural parity
# with agent-review.yml, whose own ad hoc fetch (no fetch_api_array
# available in a plain workflow YAML) DID have the silent-failure bug.
if grep -qF 'changed_files_known = !(ENV["ANNEX_CHANGED_FILES_JSON"] || "").empty?' "$SCRIPT"; then
  pass "codex-review-check.sh distinguishes an unknown changed-files fetch from a genuinely-empty one (#655 round 17)"
else
  fail "codex-review-check.sh does not track changed_files_known (#655 round 17)"
fi
# End-to-end: the exact scenarios the finding describes -- paths matching
# vs not matching the actual diff, paths-ignore excluding only when ALL
# files are covered, push never getting the real evaluation, the 300-file
# cap, and the changed_files_known distinction.
paths_filter_excludes_ruby() {
  local event=$1 cfg_json=$2 changed_files_json=$3
  ruby -rjson -e '
    def branch_pattern_to_regex(pattern)
      tokens = []
      chars = pattern.chars
      i = 0
      while i < chars.length
        c = chars[i]
        if c == "*" && chars[i + 1] == "*"
          tokens << ".*"
          i += 2
        elsif c == "*"
          tokens << "[^/]*"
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
    event = ARGV[0]
    cfg = JSON.parse(ARGV[1])
    changed_files_known = !ARGV[2].empty?
    changed_files = changed_files_known ? JSON.parse(ARGV[2]) : []
    puts paths_filter_excludes?(event, cfg, changed_files, changed_files_known)
  ' "$event" "$cfg_json" "$changed_files_json"
}
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' '["src/foo.py"]')
if [ "$GOT" = "false" ]; then
  pass "paths_filter_excludes?: pull_request paths matches a changed file -> not excluded, gate (a) waits for it (#655 round 16)"
else
  fail "paths_filter_excludes? (paths matches): expected false, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' '["docs/readme.md"]')
if [ "$GOT" = "true" ]; then
  pass "paths_filter_excludes?: pull_request paths matches no changed file -> excluded, consistent with GitHub never scheduling the workflow (#655 round 16)"
else
  fail "paths_filter_excludes? (paths no match): expected true, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' '["docs/readme.md","src/foo.py"]')
if [ "$GOT" = "false" ]; then
  pass "paths_filter_excludes?: pull_request paths matches at least one of several changed files -> not excluded (#655 round 16)"
else
  fail "paths_filter_excludes? (paths partial match): expected false, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths-ignore":["docs/**"]}' '["docs/readme.md"]')
if [ "$GOT" = "true" ]; then
  pass "paths_filter_excludes?: pull_request paths-ignore covers every changed file -> excluded (#655 round 16)"
else
  fail "paths_filter_excludes? (paths-ignore all covered): expected true, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths-ignore":["docs/**"]}' '["docs/readme.md","src/foo.py"]')
if [ "$GOT" = "false" ]; then
  pass "paths_filter_excludes?: pull_request paths-ignore does not cover every changed file -> not excluded, GitHub still runs it (#655 round 16)"
else
  fail "paths_filter_excludes? (paths-ignore partial): expected false, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'push' '{"paths":["src/**"]}' '["src/foo.py"]')
if [ "$GOT" = "true" ]; then
  pass "paths_filter_excludes?: push never gets the real evaluation, even when the whole-PR diff would match -- avoids the two-dot-vs-three-dot diff scope mismatch (#655 round 17)"
else
  fail "paths_filter_excludes? (push scoping): expected true, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' '')
if [ "$GOT" = "false" ]; then
  pass "paths_filter_excludes?: unknown changed-files data (fetch failed) is NOT excluded -- wait for it rather than silently pass (#655 round 17)"
else
  fail "paths_filter_excludes? (unknown changed files): expected false, got $GOT"
fi
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' '[]')
if [ "$GOT" = "true" ]; then
  pass "paths_filter_excludes?: a genuinely-known EMPTY changed-file list still excludes, distinct from unknown (#655 round 17)"
else
  fail "paths_filter_excludes? (known empty changed files): expected true, got $GOT"
fi
MANY_FILES=$(ruby -rjson -e 'puts JSON.generate((0...300).map { |i| "docs/file#{i}.md" } + ["src/matching.py"])')
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' "$MANY_FILES")
if [ "$GOT" = "true" ]; then
  pass "paths_filter_excludes?: a matching file beyond the first 300 changed files is not counted, matching GitHub's own evaluation limit (#655 round 17)"
else
  fail "paths_filter_excludes? (300-file cap): expected true, got $GOT"
fi
MANY_FILES_WITHIN_CAP=$(ruby -rjson -e 'puts JSON.generate(["src/matching.py"] + (0...299).map { |i| "docs/file#{i}.md" })')
GOT=$(paths_filter_excludes_ruby 'pull_request' '{"paths":["src/**"]}' "$MANY_FILES_WITHIN_CAP")
if [ "$GOT" = "false" ]; then
  pass "paths_filter_excludes?: a matching file within the first 300 changed files is still counted (#655 round 17)"
else
  fail "paths_filter_excludes? (within 300-file cap): expected false, got $GOT"
fi

# Codex P1 (#655 round 13, "page the rollup before scanning annex
# checks"): gh pr view --json statusCheckRollup only requests the first
# 100 contexts with no pagination -- the SAME bug already fixed in
# agent-review.yml's wait loop (round 12), missed here when that fix
# landed. Switched to a Relay-cursor paginated graphql query. workflowPath
# (derived from the workflow FILE's resourcePath) is added alongside the
# existing workflowName, since the annex contract does not guarantee a
# unique display name across a consumer's workflows (round 13, Finding 5
# below).
if grep -qF 'contexts(first: 100, after: $cursor)' "$SCRIPT" \
   && grep -qF 'pageInfo { hasNextPage endCursor }' "$SCRIPT" \
   && grep -qF 'ROLLUP_CURSOR_ARGS=(-F cursor=null)' "$SCRIPT" \
   && grep -qF 'ROLLUP_CURSOR_ARGS=(-f cursor="$ROLLUP_CURSOR")' "$SCRIPT" \
   && grep -qF 'statusCheckRollup.contexts.nodes // []' "$SCRIPT" \
   && grep -qF 'statusCheckRollup.contexts.pageInfo.hasNextPage // false' "$SCRIPT" \
   && grep -qF 'statusCheckRollup.contexts.pageInfo.endCursor // ""' "$SCRIPT" \
   && grep -qF 'workflow { name resourcePath }' "$SCRIPT" \
   && grep -qF 'databaseId' "$SCRIPT" \
   && grep -qF 'runId: ((.checkSuite.workflowRun.databaseId // "") | tostring)' "$SCRIPT" \
   && grep -qF 'workflowPath: (((.checkSuite.workflowRun.workflow.resourcePath // "") | split("/") | last) // "")' "$SCRIPT"; then
  pass "codex-review-check.sh paginates statusCheckRollup and retains workflow path/run identity"
else
  fail "codex-review-check.sh does not paginate the rollup or retain the expected workflow path/run identity"
fi
NULL_ROLLUP_PAGE='{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}}}}}'
PAGE_NODES=$(printf '%s' "$NULL_ROLLUP_PAGE" | jq -c '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.nodes // [])')
HAS_NEXT=$(printf '%s' "$NULL_ROLLUP_PAGE" | jq -r '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.hasNextPage // false)')
END_CURSOR=$(printf '%s' "$NULL_ROLLUP_PAGE" | jq -r '(.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.endCursor // "")')
if [ "$PAGE_NODES" = "[]" ] && [ "$HAS_NEXT" = "false" ] && [ -z "$END_CURSOR" ]; then
  pass "rollup pagination extraction treats a null statusCheckRollup as an empty final page"
else
  fail "rollup pagination extraction should normalize null statusCheckRollup to []/false/empty, got nodes=$PAGE_NODES has_next=$HAS_NEXT cursor=$END_CURSOR"
fi

# #1062 follow-up: approval readiness executes inside Agent Review or the
# auto-clear continuation. When protection is unreadable, the full rollup is
# fail-closed; the caller must exclude only its own active check or it can never
# finish. Completed failures from that same run and active checks from every
# other run must remain visible.
SELF_FILTER_INPUT='{"statusCheckRollup":[
  {"name":"current-active","runId":"123","status":"IN_PROGRESS","conclusion":null},
  {"name":"current-failed","runId":"123","status":"COMPLETED","conclusion":"FAILURE"},
  {"name":"other-active","runId":"456","status":"IN_PROGRESS","conclusion":null},
  {"name":"green","runId":"789","status":"COMPLETED","conclusion":"SUCCESS"}
]}'
SELF_FILTERED=$(printf '%s' "$SELF_FILTER_INPUT" | jq -c \
  --arg approval_readiness_only "1" \
  --arg current_run_id "123" '
    [.statusCheckRollup[]
      | {label: .name, runId: (.runId // ""), status: (.status // ""), result: (.conclusion // .state // "")}
      | select(
          ($approval_readiness_only != "1")
          or ($current_run_id == "")
          or (.runId != $current_run_id)
          or (.status == "COMPLETED")
        )
      | select(.result != "SUCCESS" and .result != "SKIPPED" and .result != "NEUTRAL")
      | .label
    ]')
if [ "$SELF_FILTERED" = '["current-failed","other-active"]' ] \
   && grep -qF 'CURRENT_RUN_ID="$GITHUB_RUN_ID"' "$SCRIPT" \
   && grep -qF 'or (.status == "COMPLETED")' "$SCRIPT"; then
  pass "approval readiness excludes only its current run's active checks while preserving completed and cross-run blockers"
else
  fail "approval-readiness self-run filter is too broad or missing (got $SELF_FILTERED)"
fi

# Self-caught while writing the round-13 winner-selection below: piping a
# bare array literal straight into `index(.state // "")` rebinds `.` to
# that array literal for the REST of the expression, so `.state` then
# tries to index an array with a string and jq hard-errors -- but only for
# a StatusContext entry (no .status field), since a CheckRun never reaches
# this branch at all. This is the exact "sub-pipeline rebinds dot" hazard
# the required-name filter above already documents and guards against for
# $label_name. Fixed by binding .state to a variable BEFORE the
# array-literal pipe; guarded here so it cannot silently regress.
if grep -qF '((.state // "") as $ann_state | ["PENDING","EXPECTED"] | index($ann_state))' "$SCRIPT"; then
  pass "codex-review-check.sh's pending-check binds .state to a variable before the array-literal pipe, avoiding the dot-rebinding jq hazard (#655 round 13)"
else
  fail "codex-review-check.sh's pending-check does not use the safe \$ann_state binding form (#655 round 13)"
fi
if grep -qF '(["PENDING","EXPECTED"] | index(.state // ""))' "$SCRIPT"; then
  fail "codex-review-check.sh regressed to the broken index(.state) form that rebinds dot inside the array-literal pipe"
else
  pass "codex-review-check.sh does not regress to the broken pre-fix index(.state) expression"
fi

# Codex P1 (#655 round 10, "treat synchronize-enabled types as runnable"):
# round 9 disqualified "unfiltered" on the MERE PRESENCE of a types key,
# but types selects WHICH pull_request activities trigger the workflow at
# all (GitHub own default when omitted is [opened, synchronize,
# reopened]) rather than narrowing by path/branch. An explicit
# `types: [opened, synchronize, reopened]` -- functionally identical to
# omitting types -- was wrongly disqualified. Only a types list that
# EXCLUDES synchronize should disqualify, since that is the activity that
# fires for a resynchronized PRs current HEAD.
if grep -qF 'next (cfg["types"].is_a?(Array) && cfg["types"].include?("synchronize")) if cfg.key?("types")' "$SCRIPT"; then
  pass "codex-review-check.sh treats a types list that includes synchronize as unfiltered, not merely absent (#655 round 10)"
else
  fail "codex-review-check.sh still disqualifies unfiltered on the mere presence of a types key (#655 round 10)"
fi

# Codex P2 (#655 round 16, "don't skip opened-only annex runs"),
# REVERTED in round 17 ("do not infer opened-only runs from committer
# date"): round 16 tried to treat types: [opened] (no synchronize) as
# unfiltered when the HEAD committer date predates PR creation. Confirmed
# live: a genuinely-new synchronize push whose commit preserves an OLDER
# committer date (a rebase/cherry-pick of a stale commit) still satisfies
# that comparison, so the heuristic could say "unfiltered" for a trigger
# that will NEVER report again on that HEAD -- a real, confirmed
# permanent-wait risk, worse than the narrower gap being reopened. No
# reliable, non-spoofable signal is available from data this script
# already has, so the mechanism was removed entirely rather than patched
# further.
if ! grep -qF 'head_predates_pr_creation' "$SCRIPT" \
   && ! grep -qF 'ANNEX_PR_CREATED_AT' "$SCRIPT" \
   && ! grep -qF 'ANNEX_HEAD_COMMITTER_DATE' "$SCRIPT"; then
  pass "codex-review-check.sh no longer infers an opened-only annex is unfiltered from committer date (#655 round 17)"
else
  fail "codex-review-check.sh still carries the reverted committer-date opened-only heuristic (#655 round 17)"
fi
# End-to-end: types: [opened] alone is unconditionally filtered again
# (the deadlock scenario Codex found is empirically closed), while types
# including synchronize is unaffected (round-10 behavior preserved).
opened_only_unfiltered() {
  local types_json=$1
  ruby -rjson -e '
    types = JSON.parse(ARGV[0])
    cfg_has_types = true
    result = if cfg_has_types
      (types.is_a?(Array) && types.include?("synchronize"))
    else
      true
    end
    puts result
  ' "$types_json"
}
GOT=$(opened_only_unfiltered '["opened"]')
if [ "$GOT" = "false" ]; then
  pass "opened-only annex: types: [opened] alone is unconditionally filtered, closing the deadlock Codex found (#655 round 17)"
else
  fail "opened-only annex (reverted): expected false, got $GOT"
fi
GOT=$(opened_only_unfiltered '["opened","synchronize","reopened"]')
if [ "$GOT" = "true" ]; then
  pass "opened-only annex regression guard: types including synchronize stays unfiltered (#655 round 10 behavior preserved)"
else
  fail "opened-only annex (synchronize regression): expected true, got $GOT"
fi

# Codex P1 (#655 round 10, "fail closed when the annex probe is
# unauthorized"): a 403 (or genuinely-unparseable annex, or indeterminate
# error) leaves ANNEX_WORKFLOW_NAME empty, so the workflow-wide scan above
# cannot run at all -- silently passing gate (a) regardless of the
# annex's real state, even for a check already reporting red under the
# conventional name outside branch protection. A name-based (not
# workflow-based, since the real identity is unknown) fallback scan now
# catches a REPORTED bad conclusion under the literal name
# "repo-lint-local" in these cases, without requiring its presence (so a
# persistent 403 still cannot deadlock the gate).
#
# Codex P2 (#655 round 13): this fallback has the same stale-vs-fresh
# rerun exposure the workflow-wide scan below fixes (a name match alone
# doesn't dedupe multiple reported attempts under the same name), so it
# applies the same group-by-name, pending-preferred-else-latest-completed
# winner selection -- there is exactly one possible name group here
# ("repo-lint-local", enforced by the select() below), but group_by still
# resolves the zero-matches case to an empty array with no extra
# branching, so existing single-entry fixtures are unaffected.
annex_name_fallback_bad() {
  local rollup_json=$1
  printf '%s' "$rollup_json" | jq '
    [.statusCheckRollup[] | select((.name // .context // "") == "repo-lint-local")]
    | group_by(.name // .context // "?")
    | [
        .[]
        | (map(select(if (.status != null) then (.status != "COMPLETED") else ((.state // "") as $ann_state | ["PENDING","EXPECTED"] | index($ann_state)) end))) as $pending
        | if ($pending | length) > 0
          then $pending[0]
          else (sort_by(.completedAt // .startedAt // "") | last)
          end
      ] as $winners
    | [$winners[]
        | { label: (.name // .context // "?"), workflow: (.workflowName // ""), result: (.conclusion // .state // "") }
        | select((.result != "SUCCESS") and (.result != "SKIPPED") and (.result != "NEUTRAL"))
      ]'
}
annex_name_fallback_bad_after_probe() {
  local confirmed_absent=$1 rollup_json=$2
  if [ "$confirmed_absent" = "1" ]; then
    printf '[]\n'
  else
    annex_name_fallback_bad "$rollup_json"
  fi
}
ROLLUP_403_RED_CONVENTIONAL='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","workflowName":"Consumer Local CI","conclusion":"FAILURE"}]}'
GOT=$(annex_name_fallback_bad "$ROLLUP_403_RED_CONVENTIONAL" | jq -c '[.[].label]')
if [ "$GOT" = '["repo-lint-local"]' ]; then
  pass "conventional-name fallback scan: a red repo-lint-local is caught even when the workflow identity is unknown (#655 round 10 P1)"
else
  fail "conventional-name fallback scan (403 case): expected [\"repo-lint-local\"], got $GOT"
fi
ROLLUP_403_NO_ANNEX='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"}]}'
GOT=$(annex_name_fallback_bad "$ROLLUP_403_NO_ANNEX")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "conventional-name fallback scan: a genuinely absent annex is not falsely flagged (no repo-lint-local entry to find)"
else
  fail "conventional-name fallback scan (no annex): expected 0, got $GOT"
fi
ROLLUP_CONFIRMED_ABSENT_OPTIONAL_RED='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","workflowName":"Optional Local CI","conclusion":"FAILURE"}]}'
GOT=$(annex_name_fallback_bad_after_probe 1 "$ROLLUP_CONFIRMED_ABSENT_OPTIONAL_RED")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "conventional-name fallback scan: a confirmed-absent annex skips the repo-lint-local fallback even if an unrelated optional same-named check is red"
else
  fail "conventional-name fallback scan (confirmed absent): expected 0, got $GOT"
fi
GOT=$(annex_name_fallback_bad_after_probe 0 "$ROLLUP_CONFIRMED_ABSENT_OPTIONAL_RED" | jq -c '[.[].label]')
if [ "$GOT" = '["repo-lint-local"]' ]; then
  pass "conventional-name fallback scan: the same red repo-lint-local remains caught when annex identity is unknown"
else
  fail "conventional-name fallback scan (unknown probe state): expected [\"repo-lint-local\"], got $GOT"
fi
if grep -qF 'ANNEX_NAME_FALLBACK_BAD=$(echo "$ANNEX_SCAN_ROLLUP_JSON" | jq' "$SCRIPT" \
   && grep -qF 'ANNEX_CONFIRMED_ABSENT=1' "$SCRIPT" \
   && grep -qF 'if [ "$ANNEX_CONFIRMED_ABSENT" -eq 1 ]; then' "$SCRIPT"; then
  pass "codex-review-check.sh's conventional-name fallback reads from the frozen rollup but skips when the annex is confirmed absent (#655)"
else
  fail "codex-review-check.sh's conventional-name fallback scan is missing, reads from the wrong rollup variable, or lacks the confirmed-absent guard (#655)"
fi
# #655 round 13: the SAME stale-vs-fresh scenario, but through the
# conventional-name fallback specifically -- a stale FAILURE superseded by
# a later SUCCESS under the same conventional name must not block forever.
ROLLUP_403_STALE_RERUN='{"statusCheckRollup":[{"name":"repo-lint-local","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-07-01T00:05:00Z"},{"name":"repo-lint-local","status":"COMPLETED","conclusion":"SUCCESS","completedAt":"2026-07-01T01:05:00Z"}]}'
GOT=$(annex_name_fallback_bad "$ROLLUP_403_STALE_RERUN")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "conventional-name fallback scan: a stale FAILURE superseded by a later SUCCESS under the same name is not blocking (#655 round 13)"
else
  fail "conventional-name fallback scan (stale rerun): expected 0, got $GOT"
fi

# Codex P2 (#655 round 9, "wait for valid push-only annex workflows"):
# check_ci_scripts_wired accepts push OR pull_request as valid annex
# wiring, but a push-only annex (no pull_request trigger at all) was never
# classified as unfiltered, so gate (a) never waited for it even though it
# is a contractually valid annex. A push trigger only fires IN THIS REPO
# for a same-repo PR (a fork PRs push lands in the fork, never here), so
# this is gated on ANNEX_SAME_REPO_PR (derived from the PR REST object
# head/base repo full_name, no extra API call) rather than applied
# unconditionally.
if grep -qF 'ANNEX_SAME_REPO_PR=$(echo "$PR_JSON" | jq -r' "$SCRIPT" \
   && grep -qF 'push_unfiltered = trigger_unfiltered.call("push", ENV["ANNEX_HEAD_BRANCH"])' "$SCRIPT" \
   && grep -qF 'unfiltered = pr_unfiltered || (push_unfiltered && same_repo_pr)' "$SCRIPT"; then
  pass "codex-review-check.sh treats a push-only annex as unfiltered when (and only when) the PR is same-repo (#655 round 9)"
else
  fail "codex-review-check.sh does not gate push-only annex enforcement on same-repo-PR status (#655 round 9)"
fi

if grep -q 'job\["strategy"\].is_a?(Hash) && job\["strategy"\]\["matrix"\]' "$SCRIPT" \
   && grep -q 'skipping matrix-strategy job' "$SCRIPT"; then
  pass "codex-review-check.sh skips matrix-strategy annex jobs during NAME derivation instead of guessing their expanded name(s) (#655 round 3 P2)"
else
  fail "codex-review-check.sh does not guard against matrix-strategy annex jobs"
fi

# Fail-closed on an indeterminate annex-probe error (not a confirmed 404).
if grep -q "grep -q 'HTTP 404' \"\$annex_probe_err\"" "$SCRIPT"; then
  pass "codex-review-check.sh distinguishes a confirmed 404 (annex absent) from other annex-probe errors"
else
  fail "codex-review-check.sh does not distinguish a confirmed 404 from other annex-probe errors"
fi

# Codex P2 (#655 round 4): a 403 (token lacks Contents: read) is usually
# persistent, not transient -- forcing the synthetic fallback would
# permanently block Phase 4 label-clearing / merge-gate checks on every
# future PR, not just annex-having ones. Do not fail closed on a confirmed
# 403 the way the generic indeterminate-error branch does.
if grep -q "grep -q 'HTTP 403' \"\$annex_probe_err\"" "$SCRIPT"; then
  pass "codex-review-check.sh does not fail closed on a confirmed 403 (likely a persistent token-scope gap, not transient)"
else
  fail "codex-review-check.sh does not distinguish a confirmed 403 from other (plausibly transient) annex-probe errors"
fi

# Codex P2 (#655 round 4): "could not parse the YAML at all" (ruby exits
# before its `puts` line -- empty output) is a different failure mode from
# "parsed fine but every job was matrix-strategy and skipped" (ruby emits an
# object with an empty jobs array) -- only the former falls back to the
# conventional name; the latter must not, since that name will never exist
# for a matrix-only annex and would permanently block the merge gate.
if grep -q 'every job is matrix-strategy (skipped)' "$SCRIPT"; then
  pass "codex-review-check.sh distinguishes genuine YAML-parse failure from a valid parse where every job was matrix-skipped"
else
  fail "codex-review-check.sh does not distinguish genuine parse failure from an all-matrix-jobs annex"
fi

# ── 2. Inline logic: the REQUIRED_JSON branches. Rounds 1-9 merged the
#      annex's derived bare name(s) into REQUIRED_JSON so it would be
#      force-checked even when branch protection required nothing (empty
#      branch) or required only OTHER checks (non-empty branch). Round 10
#      Codex P2 ("preserve workflow identity for annex checks") found this
#      merge is name-only (no workflow disambiguation, unlike the
#      workflow-wide scan in section 3), so a consumer whose annex job
#      shares a bare name with an unrelated, non-required check from a
#      DIFFERENT workflow would make that unrelated check mandatory too --
#      a failing unrelated check could block gate (a) with a fully green
#      annex. Since the workflow-wide scan already independently and
#      safely enforces the annex (matched by workflow identity, immune to
#      name collisions), the merge was removed entirely in both branches:
#      the empty branch now always wipes ROLLUP_JSON (matching the
#      pre-#655 no-annex behavior), and the non-empty branch uses branch
#      protection's required names alone, with no annex merge.
#      KEEP IN SYNC with scripts/codex-review-check.sh's gate (a).

if grep -qF 'REQUIRED_JSON=$(echo "$REQUIRED_CHECK_NAMES" | jq -R . | jq -s .)' "$SCRIPT" \
   && ! grep -qF '. + $annex | unique' "$SCRIPT"; then
  pass "codex-review-check.sh's non-empty-required branch no longer merges the annex bare name into REQUIRED_JSON (#655 round 10)"
else
  fail "codex-review-check.sh's non-empty-required branch still merges the annex name into REQUIRED_JSON, risking a same-named unrelated-check false block (#655 round 10)"
fi

if grep -qF "gate (a) imposes no required-check filter beyond the independent annex workflow-wide scan" "$SCRIPT"; then
  pass "codex-review-check.sh's empty-required branch always wipes the rollup now, relying on the independent workflow-wide scan for annex enforcement (#655 round 10)"
else
  fail "codex-review-check.sh's empty-required branch does not consistently defer to the workflow-wide scan (#655 round 10)"
fi

# End-to-end: reproduce Finding 2's exact scenario with the real
# (post-round-10) non-empty-branch construction -- branch protection
# already requires "lint", and the annex's OWN job is ALSO named "lint"
# (a name collision the annex contract explicitly permits). REQUIRED_JSON
# built the round-10 way (no annex merge) must stay ["lint"], so an
# unrelated FAILING check sharing that name from a different workflow does
# not matter -- only the CANONICAL lint (matched further down by BAD_CHECKS
# using $required_names) is in scope for the name-based filter, and the
# annex itself is separately covered by the workflow-wide scan regardless
# of what name it happens to share.
REQUIRED_JSON_ROUND10=$(printf 'lint' | jq -R . | jq -s .)
if [ "$(echo "$REQUIRED_JSON_ROUND10" | jq -c 'sort')" = '["lint"]' ]; then
  pass "non-empty branch (round 10): REQUIRED_JSON stays scoped to branch-protection names alone, even when the annex job shares one of those names"
else
  fail "non-empty branch (round 10): expected REQUIRED_JSON [\"lint\"] with no annex merge, got $REQUIRED_JSON_ROUND10"
fi

# End-to-end BAD_CHECKS filter (the required-name-scoped half). KEEP IN SYNC
# with scripts/codex-review-check.sh.
bad_checks() {
  local rollup_json=$1 required_names_json=$2
  printf '%s' "$rollup_json" | jq --argjson required_names "$required_names_json" '
    [.statusCheckRollup[]
      | { label: (.name // .context // "?"), workflow: (.workflowName // ""), workflowPath: (.workflowPath // ""), result: (.conclusion // .state // "") }
      | select(((.workflow != "PR Review Policy") and (.workflowPath != "pr-review-policy.yml")) or (.label != "Label Gate"))
      | (.label) as $label_name
      | select(($required_names | length) == 0 or ($required_names | index($label_name)) != null)
      | select((.result != "SUCCESS") and (.result != "SKIPPED") and (.result != "NEUTRAL"))
    ]'
}

# Workflow-wide bad-conclusion scan (#655 round 5), replacing MISSING-
# injection. Round 13 added two refinements: (a) matching switched from the
# freely-editable .workflowName display string to the stable, file-derived
# .workflowPath (Finding 5 -- closes a collision when two workflow files
# declare the same top-level `name:`), and (b) matches are grouped by check
# name with a pending-preferred / latest-completed winner picked per name
# before judging bad-ness (Finding 3 -- so a stale failed rerun superseded by
# a later success no longer blocks forever). #2563 added a third: only
# job-native entries (lineage != "api") count as the annex's own.
#
# The three jq programs are EXTRACTED from scripts/codex-review-check.sh and
# executed, not copied: a copy kept "in sync" by hand can pass while the
# shipped scan is broken (the #1193 class), and the #2563 lineage filter lives
# in the shipped program alone. Exact-line anchors, as the #1193 block below
# uses: a `{` in an ERE is an interval expression whose escaping is not
# portable across BSD awk and gawk. Projected-shape fixtures below therefore
# carry the `lineage` the real projection would have derived from externalId.
ANNEX_JQ_DIR=$(mktemp -d)
cat > "$ANNEX_JQ_DIR/suite.awk" <<'AWK'
BEGIN { start = "  ANNEX_WORKFLOW_SUITE_MATCHES=$(echo \"$ANNEX_SCAN_ROLLUP_JSON\" | jq --arg workflow_path \"repo_lint_local.yml\" '"; stop = "  ')" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
cat > "$ANNEX_JQ_DIR/jobs.awk" <<'AWK'
BEGIN { start = "  ANNEX_WORKFLOW_MATCHES=$(echo \"$ANNEX_WORKFLOW_SUITE_MATCHES\" | jq '"; stop = "  ')" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
cat > "$ANNEX_JQ_DIR/bad.awk" <<'AWK'
BEGIN { start = "    ANNEX_WORKFLOW_BAD=$(echo \"$ANNEX_WORKFLOW_MATCHES\" | jq '"; stop = "    ')" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
awk -f "$ANNEX_JQ_DIR/suite.awk" "$SCRIPT" > "$ANNEX_JQ_DIR/suite.jq"
awk -f "$ANNEX_JQ_DIR/jobs.awk"  "$SCRIPT" > "$ANNEX_JQ_DIR/jobs.jq"
awk -f "$ANNEX_JQ_DIR/bad.awk"   "$SCRIPT" > "$ANNEX_JQ_DIR/bad.jq"
ANNEX_EXTRACTION_OK=1
if [ ! -s "$ANNEX_JQ_DIR/suite.jq" ] || [ ! -s "$ANNEX_JQ_DIR/jobs.jq" ] || [ ! -s "$ANNEX_JQ_DIR/bad.jq" ]; then
  ANNEX_EXTRACTION_OK=0
  fail "#2563: could not extract the annex workflow-wide scan (suite match / job filter / bad-conclusion winners) from $SCRIPT: the anchor lines moved, so the annex assertions below test nothing"
elif ! printf '{"statusCheckRollup":[]}' | jq --arg workflow_path x -f "$ANNEX_JQ_DIR/suite.jq" >/dev/null 2>&1 \
  || ! printf '[]' | jq -f "$ANNEX_JQ_DIR/jobs.jq" >/dev/null 2>&1 \
  || ! printf '[]' | jq -f "$ANNEX_JQ_DIR/bad.jq" >/dev/null 2>&1; then
  ANNEX_EXTRACTION_OK=0
  fail "#2563: an extracted annex scan program does not compile as jq: extraction captured the wrong span"
else
  pass "#2563: the annex workflow-wide scan's three jq programs are extracted from the real script and compile"
fi
# rollup_json workflow_path -> the entries the scan admits as the annex's own
annex_workflow_matches() {
  printf '%s' "$1" | jq -c --arg workflow_path "$2" -f "$ANNEX_JQ_DIR/suite.jq" | jq -c -f "$ANNEX_JQ_DIR/jobs.jq"
}
# rollup_json workflow_path -> the non-passing winners among those entries
annex_workflow_bad() {
  annex_workflow_matches "$1" "$2" | jq -c -f "$ANNEX_JQ_DIR/bad.jq"
}

# ── 3. Inline logic: the workflow-wide bad-conclusion scan (#655 round 5),
#      now matched by .workflowPath (round 13). Fixtures set workflowPath
#      alongside workflowName so the existing scenarios (green/red/matrix-
#      leg/never-reported/skipped) keep exercising the same conceptual
#      points -- workflow-scoped matching, immune to check-name collision
#      -- through the new mechanism.
ROLLUP_ANNEX_REPORTED_GOOD='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","workflowName":"repo-lint-local","lineage":"native","workflowPath":"repo_lint_local.yml","conclusion":"SUCCESS"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_ANNEX_REPORTED_GOOD" "repo_lint_local.yml")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: a green annex report -> no bad entries"
else
  fail "workflow-wide scan (green): expected 0 bad entries, got $GOT"
fi

ROLLUP_ANNEX_REPORTED_BAD='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","workflowName":"repo-lint-local","lineage":"native","workflowPath":"repo_lint_local.yml","conclusion":"FAILURE"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_ANNEX_REPORTED_BAD" "repo_lint_local.yml" | jq -c '[.[].label]')
if [ "$GOT" = '["repo-lint-local"]' ]; then
  pass "workflow-wide scan: a red annex report blocks (round 1 scenario, now via workflow scan too)"
else
  fail "workflow-wide scan (red): expected [\"repo-lint-local\"], got $GOT"
fi

# #655 round 5 Codex P2: a matrix-expanded leg is invisible to the name-based
# requirement (matrix jobs are excluded from ANNEX_CHECKS_JSON), but its
# REPORTED failure still carries the annex's own workflow identity, so the
# workflow-wide scan catches it regardless.
ROLLUP_MATRIX_LEG_FAILED='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"checks (18)","workflowName":"consumer-annex","lineage":"native","workflowPath":"consumer-annex.yml","conclusion":"SUCCESS"},{"name":"checks (20)","workflowName":"consumer-annex","lineage":"native","workflowPath":"consumer-annex.yml","conclusion":"FAILURE"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_MATRIX_LEG_FAILED" "consumer-annex.yml" | jq -c '[.[].label]')
if [ "$GOT" = '["checks (20)"]' ]; then
  pass "workflow-wide scan: a reported matrix-leg failure is caught by workflow identity, without needing its expanded name (#655 round 5 P2)"
else
  fail "workflow-wide scan (matrix leg): expected [\"checks (20)\"], got $GOT"
fi

# #655 round 7 Codex P1 ("keep rollup when annex only has matrix jobs"):
# reproduces the exact bug shape -- branch protection has NO required
# checks (which post-round-10 always wipes ROLLUP_JSON unconditionally,
# per the section-2 assertion above) while the annex genuinely exists as
# all-matrix and has a REPORTED matrix-leg failure. The fixed script scans
# a rollup frozen BEFORE that wipe (ANNEX_SCAN_ROLLUP_JSON in the real
# script; simulated here by passing the ORIGINAL rollup straight to
# annex_workflow_bad, exactly as the fix does) -- confirming the failure
# is still caught even with ROLLUP_JSON wiped and REQUIRED_JSON empty.
GOT=$(annex_workflow_bad "$ROLLUP_MATRIX_LEG_FAILED" "consumer-annex.yml" | jq -c '[.[].label]')
if [ "$GOT" = '["checks (20)"]' ]; then
  pass "workflow-wide scan: an all-matrix annex's reported leg failure is still caught when branch protection has no required checks (#655 round 7 P1)"
else
  fail "workflow-wide scan (round-7 all-matrix + no required checks): expected [\"checks (20)\"], got $GOT"
fi

# #655 round 5 Codex P2: an annex that has not reported ANYTHING for its
# workflow (never started, or path-filtered out of this PR's diff entirely)
# must NOT be treated as blocking -- this is the fix for the permanent
# deadlock the removed MISSING-injection could create for a path-filtered
# annex that legitimately never runs for a given PR.
ROLLUP_NEVER_REPORTED='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_NEVER_REPORTED" "consumer-annex.yml")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: an annex that never reported anything is NOT blocking (no deadlock for a path-filtered-out annex, #655 round 5 P2)"
else
  fail "workflow-wide scan (never reported): expected 0 (no false block), got $GOT"
fi

# Skipped/neutral reports still pass, consistent with everywhere else.
ROLLUP_ANNEX_SKIPPED='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","workflowName":"repo-lint-local","lineage":"native","workflowPath":"repo_lint_local.yml","conclusion":"SKIPPED"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_ANNEX_SKIPPED" "repo_lint_local.yml")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: a SKIPPED annex report does not block, consistent with SUCCESS/SKIPPED/NEUTRAL elsewhere"
else
  fail "workflow-wide scan (skipped): expected 0, got $GOT"
fi

# #655 round 13 Codex P2 (Finding 3, "ignore stale annex runs after a green
# rerun"): a stale FAILURE for a check name, superseded by a LATER
# completed SUCCESS of the SAME name, must not block forever -- only the
# latest-completed entry per name is judged.
ROLLUP_STALE_RERUN='{"statusCheckRollup":[{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-07-01T00:05:00Z"},{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"COMPLETED","conclusion":"SUCCESS","completedAt":"2026-07-01T01:05:00Z"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_STALE_RERUN" "repo_lint_local.yml")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: a stale FAILURE superseded by a later SUCCESS of the same name is not blocking (#655 round 13, Finding 3)"
else
  fail "workflow-wide scan (stale rerun): expected 0, got $GOT"
fi
# The reverse must still block: a stale SUCCESS followed by a LATER
# FAILURE of the same name is genuinely currently broken.
ROLLUP_NEWLY_BROKEN='{"statusCheckRollup":[{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"COMPLETED","conclusion":"SUCCESS","completedAt":"2026-07-01T00:05:00Z"},{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-07-01T01:05:00Z"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_NEWLY_BROKEN" "repo_lint_local.yml" | jq -c '[.[].result]')
if [ "$GOT" = '["FAILURE"]' ]; then
  pass "workflow-wide scan: a stale SUCCESS followed by a later FAILURE of the same name still blocks (#655 round 13, Finding 3 sanity)"
else
  fail "workflow-wide scan (newly broken): expected [\"FAILURE\"], got $GOT"
fi
# A still-non-terminal rerun (no completedAt) must outrank an older
# COMPLETED failure of the same name -- the winner is the pending entry,
# not the stale completed one, so gate (a) correctly waits rather than
# either wrongly clearing or wrongly reporting the OLD conclusion.
ROLLUP_PENDING_RERUN='{"statusCheckRollup":[{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-07-01T00:05:00Z"},{"name":"lint-python","lineage":"native","workflowPath":"repo_lint_local.yml","status":"IN_PROGRESS","conclusion":null}]}'
GOT=$(annex_workflow_bad "$ROLLUP_PENDING_RERUN" "repo_lint_local.yml" | jq -c '[.[].result]')
if [ "$GOT" = '[""]' ]; then
  pass "workflow-wide scan: a still-in-progress rerun outranks an older completed failure of the same name (#655 round 13, Finding 3)"
else
  fail "workflow-wide scan (pending outranks stale): expected [\"\"] (pending, not the stale FAILURE), got $GOT"
fi
# A StatusContext-shaped entry (no .status field, e.g. a legacy commit
# status) must not error out reaching this branch -- this is exactly the
# self-caught index(.state) hazard above; confirm it evaluates cleanly.
ROLLUP_STATUSCONTEXT_ANNEX='{"statusCheckRollup":[{"context":"legacy-ci","workflowPath":"repo_lint_local.yml","state":"SUCCESS"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_STATUSCONTEXT_ANNEX" "repo_lint_local.yml")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: a StatusContext entry (no .status field) evaluates cleanly and a SUCCESS state is not blocking (#655 round 13, self-caught index(.state) hazard)"
else
  fail "workflow-wide scan (StatusContext entry): expected 0, got $GOT"
fi

# #655 round 13 Codex P2 (Finding 5, "disambiguate annex workflows beyond
# display name"): two DIFFERENT workflow files can declare the identical
# top-level `name:` (both display as workflowName "CI"), so matching by
# workflowPath instead of workflowName must not be confused by the
# collision -- only the entry whose workflowPath actually matches the
# target is caught, regardless of a shared workflowName.
ROLLUP_WORKFLOWNAME_COLLISION='{"statusCheckRollup":[{"name":"build","workflowName":"CI","lineage":"native","workflowPath":"repo_lint_local.yml","conclusion":"FAILURE"},{"name":"deploy","workflowName":"CI","lineage":"native","workflowPath":"some-other-ci.yml","conclusion":"FAILURE"}]}'
GOT=$(annex_workflow_bad "$ROLLUP_WORKFLOWNAME_COLLISION" "repo_lint_local.yml" | jq -c '[.[].label]')
if [ "$GOT" = '["build"]' ]; then
  pass "workflow-wide scan: matches by workflowPath even when workflowName collides across two different workflow files (#655 round 13, Finding 5)"
else
  fail "workflow-wide scan (workflowName collision): expected [\"build\"] only, got $GOT"
fi
GOT=$(annex_workflow_bad "$ROLLUP_WORKFLOWNAME_COLLISION" "some-other-ci.yml" | jq -c '[.[].label]')
if [ "$GOT" = '["deploy"]' ]; then
  pass "workflow-wide scan (Finding 5 sanity): the OTHER same-workflowName workflow's own failure only surfaces when IT is the scanned path"
else
  fail "workflow-wide scan (Finding 5 sanity): expected [\"deploy\"] only, got $GOT"
fi

# #655 round 8 Codex P2 ("wait for unreported unfiltered annex checks"):
# refines the round-5 "never reported -> not blocking" rule above. When
# the annex's pull_request trigger is unfiltered (guaranteed to
# eventually report), zero matches means "not scheduled yet", not "may
# never run" -- a synthetic PENDING entry is unioned in instead of
# silently passing. KEEP IN SYNC with scripts/codex-review-check.sh's
# unfiltered-zero-match branch (the match count itself comes from the
# extracted programs above; only the PENDING synthesis is mirrored here).
annex_workflow_bad_or_pending() {
  local rollup_json=$1 workflow_path=$2 unfiltered=$3
  local match_count
  match_count=$(annex_workflow_matches "$rollup_json" "$workflow_path" | jq 'length')
  if [ "$match_count" -eq 0 ] && [ "$unfiltered" = "true" ]; then
    jq -n --arg workflow_path "$workflow_path" '[{label: "(not yet reported)", workflow: $workflow_path, result: "PENDING"}]'
  else
    annex_workflow_bad "$rollup_json" "$workflow_path"
  fi
}

GOT=$(annex_workflow_bad_or_pending "$ROLLUP_NEVER_REPORTED" "consumer-annex.yml" "true" | jq -c '[.[].result]')
if [ "$GOT" = '["PENDING"]' ]; then
  pass "workflow-wide scan: an unfiltered annex that never reported anything is treated as not-yet-clean, not silently passed (#655 round 8 P2)"
else
  fail "workflow-wide scan (unfiltered, never reported): expected [\"PENDING\"], got $GOT"
fi

GOT=$(annex_workflow_bad_or_pending "$ROLLUP_NEVER_REPORTED" "consumer-annex.yml" "false")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: a path-filtered (unfiltered=false) annex that never reported anything is still NOT blocking, preserving round 5 (#655 round 8)"
else
  fail "workflow-wide scan (path-filtered, never reported): expected 0 (round-5 behavior preserved), got $GOT"
fi

GOT=$(annex_workflow_bad_or_pending "$ROLLUP_ANNEX_REPORTED_GOOD" "repo_lint_local.yml" "true")
if [ "$(echo "$GOT" | jq 'length')" = "0" ]; then
  pass "workflow-wide scan: an unfiltered annex that HAS reported green is not treated as pending (real reports still win)"
else
  fail "workflow-wide scan (unfiltered, reported green): expected 0, got $GOT"
fi

# ── 4. End-to-end: union of the required-name-scoped BAD_CHECKS and the
#      workflow-wide scan, mirroring how the real script merges them
#      before computing BAD_COUNT. Post-round-10, REQUIRED_JSON is JUST
#      branch protection's own required names (BRANCH_PROTECTION_NAMES
#      below) -- the annex is no longer merged into it, so the name-scoped
#      filter alone can no longer see the annex AT ALL (whether
#      conventional-named or matrix-leg); the workflow-wide scan is the
#      SOLE annex-enforcement path now, unconditionally, regardless of
#      REQUIRED_JSON. This is the intended fix for Finding 2's
#      name-collision risk, not a regression: it means a same-named
#      unrelated check (allowed by the annex contract) can never stand in
#      for -- or be wrongly blocked by -- the annex.
BRANCH_PROTECTION_NAMES='["lint"]'
GOT=$(bad_checks "$ROLLUP_ANNEX_REPORTED_BAD" "$BRANCH_PROTECTION_NAMES" | jq -c '[.[].label]')
if [ "$GOT" = '[]' ]; then
  pass "end-to-end: the name-scoped filter alone no longer sees a red conventional-named annex check post-round-10 (workflow-wide scan is the sole path now)"
else
  fail "end-to-end (red conventional, name-scoped alone): expected [] (annex no longer name-merged), got $GOT"
fi
UNIONED_CONVENTIONAL=$(echo "$(bad_checks "$ROLLUP_ANNEX_REPORTED_BAD" "$BRANCH_PROTECTION_NAMES")" | jq -c --argjson extra "$(annex_workflow_bad "$ROLLUP_ANNEX_REPORTED_BAD" "repo_lint_local.yml")" '(. + $extra) | unique')
GOT=$(echo "$UNIONED_CONVENTIONAL" | jq -c '[.[].label]')
if [ "$GOT" = '["repo-lint-local"]' ]; then
  pass "end-to-end: unioning the workflow-wide scan catches a red conventional-named annex check the name-scoped filter alone now misses (#655 round 10)"
else
  fail "end-to-end (red conventional, unioned): expected [\"repo-lint-local\"], got $GOT"
fi

# The matrix-leg failure was ALREADY invisible to the name-scoped filter
# even before round 10 (its required_names never contained the expanded
# "checks (20)"); unioning the workflow-wide scan still catches it.
GOT=$(bad_checks "$ROLLUP_MATRIX_LEG_FAILED" "$BRANCH_PROTECTION_NAMES" | jq -c '[.[].label]')
if [ "$GOT" = '[]' ]; then
  pass "end-to-end: confirms the matrix-leg failure is invisible to the name-scoped filter alone"
else
  fail "end-to-end (matrix leg, name-scoped only): expected [] (invisible without the workflow scan), got $GOT"
fi
UNIONED=$(echo "$(bad_checks "$ROLLUP_MATRIX_LEG_FAILED" "$BRANCH_PROTECTION_NAMES")" | jq -c --argjson extra "$(annex_workflow_bad "$ROLLUP_MATRIX_LEG_FAILED" "consumer-annex.yml")" '(. + $extra) | unique')
GOT=$(echo "$UNIONED" | jq -c '[.[].label]')
if [ "$GOT" = '["checks (20)"]' ]; then
  pass "end-to-end: unioning the workflow-wide scan catches the matrix-leg failure the name-scoped filter alone misses (#655 round 5)"
else
  fail "end-to-end (matrix leg, unioned): expected [\"checks (20)\"], got $GOT"
fi

ROLLUP_SKIPPED_ANNEX='{"statusCheckRollup":[{"name":"lint","conclusion":"SUCCESS"},{"name":"repo-lint-local","conclusion":"SKIPPED"}]}'
UNIONED_SKIPPED=$(echo "$(bad_checks "$ROLLUP_SKIPPED_ANNEX" "$BRANCH_PROTECTION_NAMES")" | jq -c --argjson extra "$(annex_workflow_bad "$ROLLUP_SKIPPED_ANNEX" "repo_lint_local.yml")" '(. + $extra) | unique')
GOT=$(echo "$UNIONED_SKIPPED" | jq -c '[.[].label]')
if [ "$GOT" = '[]' ]; then
  pass "end-to-end: a SKIPPED annex check (job-level conditional) does not block, consistent with SUCCESS/SKIPPED/NEUTRAL elsewhere"
else
  fail "end-to-end (skipped annex): expected [] (non-blocking), got $GOT"
fi

# Finding 2's EXACT scenario reproduced end-to-end: branch protection
# requires ONLY "lint". The annex's OWN job happens to be named "test"
# (the annex contract does not require unique job names). An UNRELATED,
# non-required check from a completely different workflow COINCIDENTALLY
# also happens to be named "test" and is red -- pre-round-10, merging the
# annex's derived name ("test") into REQUIRED_JSON would have made this
# unrelated check "required" too, wrongly blocking gate (a) with a fully
# green annex. Post-round-10 (no merge), required_names stays ["lint"]
# alone, so neither "test"-named check is in scope for the name-based
# filter at all -- but the ANNEX's own "test" job is STILL correctly
# caught if red, via the workflow-wide scan matching by workflow identity
# (immune to the name collision the unrelated check shares).
ROLLUP_NAME_COLLISION='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"test","workflowName":"Consumer Annex","lineage":"native","workflowPath":"consumer-annex.yml","conclusion":"FAILURE"},{"name":"test","workflowName":"Some Unrelated Optional Workflow","lineage":"native","workflowPath":"some-unrelated-optional-workflow.yml","conclusion":"FAILURE"}]}'
GOT=$(bad_checks "$ROLLUP_NAME_COLLISION" "$BRANCH_PROTECTION_NAMES" | jq -c '[.[].workflow]')
if [ "$GOT" = '[]' ]; then
  pass "end-to-end (Finding 2): the name-scoped filter alone does not see EITHER same-named 'test' check, since neither is in required_names post-round-10"
else
  fail "end-to-end (Finding 2, name-scoped alone): expected [] (no annex-name merge to widen scope), got $GOT"
fi
GOT=$(annex_workflow_bad "$ROLLUP_NAME_COLLISION" "consumer-annex.yml" | jq -c '[.[].workflow]')
if [ "$GOT" = '["Consumer Annex"]' ]; then
  pass "end-to-end (Finding 2): the workflow-wide scan still catches the annex's own red 'test' job, unconfused by the unrelated same-named check"
else
  fail "end-to-end (Finding 2, workflow-wide scan): expected [\"Consumer Annex\"] only (not the unrelated same-named check), got $GOT"
fi
GOT=$(annex_workflow_bad "$ROLLUP_NAME_COLLISION" "some-unrelated-optional-workflow.yml" | jq -c '[.[].workflow]')
if [ "$GOT" = '["Some Unrelated Optional Workflow"]' ]; then
  pass "end-to-end (Finding 2 sanity): the unrelated workflow's own red check would ONLY surface if IT were the scanned workflow, confirming the scan is workflow-scoped not name-scoped"
else
  fail "end-to-end (Finding 2 sanity): expected the unrelated workflow scan to only see its own entry, got $GOT"
fi

# ── Oversized rollup accumulation (#750) ────────────────────────────
#
# Gate (a)'s Relay pagination loop folds each page of statusCheckRollup
# contexts into a running total. It used to do that by handing the total
# back to jq as an ARGV value (`--argjson a "$ROLLUP_CONTEXTS"`). Linux
# caps a SINGLE execve argument at MAX_ARG_STRLEN (~128KB), independently
# of the much larger total ARG_MAX, so once the accumulator crossed that
# ceiling on a later page jq never started: rc=126, "Argument list too
# long", and gate (a) hard-failed. Observed deterministically downstream
# on gaycruisebingo PR #495; macOS's ~1MB per-argument ceiling masked it
# on every local run, which is exactly why fixture-sized tests missed it.
#
# The tests below are deliberately BEHAVIORAL rather than a copy of the
# fixed line: the accumulator statement is EXTRACTED from the real script
# and executed against a payload an order of magnitude past the ceiling.
# A revert to the argv form is therefore caught by actually reproducing
# rc=126 on Linux, not merely by a text match. The structural assertion
# that follows adds a portable second net so the same revert also fails
# on a macOS dev machine, where the behavioral half cannot fail.
echo ""
echo "Oversized rollup accumulation — gate (a) survives a >128KB running total (#750)"

# Deliberately form-AGNOSTIC (`ROLLUP_CONTEXTS=$(` rather than the fixed
# `printf` form): the point is to execute whatever the script actually does
# today, so a revert to the argv form is run and reproduces rc=126 on Linux
# rather than silently skipping the behavioral case. `|| ACC_STMT=""` keeps
# a no-match from aborting the suite, so it reports as a normal FAIL.
ACC_STMT=$(grep -E '^[[:space:]]*ROLLUP_CONTEXTS=\$\(' "$SCRIPT" | head -1) || ACC_STMT=""
if [ -z "$ACC_STMT" ]; then
  fail "oversized rollup: could not extract the gate (a) accumulator statement from $SCRIPT"
else
  ACC_SCRATCH=$(mktemp -d)
  # Build both operands INSIDE the harness. Passing a >128KB payload in as
  # an argument would hit the very ceiling under test and fail the harness
  # rather than the code.
  {
    echo '#!/usr/bin/env bash'
    echo 'set -euo pipefail'
    echo "ROLLUP_CONTEXTS=\$(jq -cn '[range(6000) | {name: \"check-\\(.)\", workflowName: \"workflow-name-padding-\\(.)\", status: \"COMPLETED\", conclusion: \"SUCCESS\"}]')"
    echo "ROLLUP_PAGE_NODES=\$(jq -cn '[range(3) | {name: \"page2-check-\\(.)\", status: \"COMPLETED\", conclusion: \"SUCCESS\"}]')"
    # Self-validating: if the fixture ever shrinks below the ceiling this
    # test silently stops covering the bug, so assert the precondition.
    echo 'if [ "${#ROLLUP_CONTEXTS}" -le 131072 ]; then echo "FIXTURE-TOO-SMALL:${#ROLLUP_CONTEXTS}"; exit 9; fi'
    echo "$ACC_STMT"
    echo 'printf "%s" "$ROLLUP_CONTEXTS" | jq -r "length"'
  } > "$ACC_SCRATCH/acc.sh"

  ACC_OUT=$(bash "$ACC_SCRATCH/acc.sh" 2>&1) && ACC_RC=0 || ACC_RC=$?
  rm -rf "$ACC_SCRATCH"

  if [ "$ACC_RC" -eq 0 ] && [ "$ACC_OUT" = "6003" ]; then
    pass "oversized rollup: the real gate (a) accumulator folds a >128KB running total plus a new page into 6003 contexts (no rc=126)"
  elif [ "$ACC_RC" -eq 126 ] || grep -q 'Argument list too long' <<<"$ACC_OUT"; then
    fail "oversized rollup: the gate (a) accumulator died with the #750 'Argument list too long' failure (rc=$ACC_RC) — the argv form is back"
  else
    fail "oversized rollup: gate (a) accumulator did not produce 6003 contexts (rc=$ACC_RC, output: $ACC_OUT)"
  fi
fi

# Portable revert-net: pins the stdin-slurp form and forbids the argv form
# on the accumulator line, so a regression is caught on macOS too (where
# the behavioral test above passes either way). Comments are stripped
# first — the fix's own explanatory comment names the old --argjson form,
# and that mention must not read as the code still using it.
SCRIPT_CODE=$(grep -vE '^[[:space:]]*#' "$SCRIPT")
if grep -Eq "ROLLUP_CONTEXTS=\\\$\(printf .* \| jq -c -s 'add'\)" <<<"$SCRIPT_CODE" \
   && ! grep -Eq 'ROLLUP_CONTEXTS=\$\(jq .*--argjson' <<<"$SCRIPT_CODE"; then
  pass "oversized rollup: gate (a) concatenates pages over stdin (jq -s), not through an unbounded --argjson argv value"
else
  fail "oversized rollup: gate (a)'s accumulator is not the stdin-slurp form — an argv --argjson accumulator reintroduces #750"
fi


SCRIPT_CODE_1059=$(grep -vE '^[[:space:]]*#' "$SCRIPT")

# ---------------------------------------------------------------------------
# #1059: the success line must not claim GitHub-level mergeability.
#
# Gate (b) branch 2 accepts a Codex 👍, but a 👍 is a REACTION and GitHub's
# required_approving_review_count counts only APPROVED REVIEW OBJECTS. Every
# consumer requires 1 (the hub requires 0), so a 👍-cleared consumer PR passes
# every gate here and stays BLOCKED / REVIEW_REQUIRED indefinitely.
# ---------------------------------------------------------------------------

if grep -q 'is mergeable under Phase 4 external review' <<<"$SCRIPT_CODE_1059"; then
  fail "#1059: the success line claims the PR 'is mergeable' — it cleared the POLICY gate, and GitHub can still refuse the merge for want of an APPROVED review object"
else
  pass "#1059: the success line no longer claims GitHub-level mergeability"
fi

if grep -q 'POLICY gates pass' <<<"$SCRIPT_CODE_1059"; then
  pass "#1059: the success line names the scope of what cleared"
else
  fail "#1059: the success line does not identify itself as a policy-gate clearance"
fi

# The advisory must stay ADVISORY — a policy gate must not start failing on a
# branch-protection condition it does not own, and an unreadable reviewDecision
# must print nothing rather than block.
if grep -q 'REVIEW_REQUIRED' <<<"$SCRIPT_CODE_1059" \
   && grep -q 'reviewDecision' <<<"$SCRIPT_CODE_1059"; then
  pass "#1059: the outstanding-approval advisory is present"
else
  fail "#1059: nothing warns that an APPROVED review object is still outstanding — the stall is left to be rediscovered per PR"
fi

REVIEW_DECISION_BLOCK=$(sed -n '/REVIEW_DECISION=\$(gh api graphql/,/^exit 0$/p' "$SCRIPT")
if grep -Eq 'fail_gate|die |exit 1' <<<"$REVIEW_DECISION_BLOCK"; then
  fail "#1059: the reviewDecision advisory can fail the gate — it must stay advisory, since branch protection is not this gate's to enforce"
else
  pass "#1059: the reviewDecision advisory cannot fail the gate"
fi

if grep -q '2>/dev/null || true' <<<"$REVIEW_DECISION_BLOCK"; then
  pass "#1059: an unreadable reviewDecision degrades to silence, not to an error"
else
  fail "#1059: the reviewDecision read is not error-tolerant — a denied GraphQL query would break a gate that has already passed"
fi



# ---------------------------------------------------------------------------
# #1064 (superseding the #1059 assertions that stood here): the ambiguous 404
# is GONE, because gate (a) no longer asks the endpoint that produces it.
#
# #1059/#1061 could only fix the REPORT. The read itself was
# `branches/{branch}/protection/required_status_checks`, which needs
# Administration:read and answers 404 — not 403 — for an unprivileged token, so
# "requires nothing" and "may not look" arrived as the same empty list. Every
# path gate (a) runs on is unprivileged (agents use a reviewer PAT;
# auto-clear-blocking-labels.yml uses REVIEWER_ASSIGNMENT_TOKEN and does NOT
# skip gate (a)), so the gate passed without examining a check run.
#
# #1064 replaced the read rather than the decision. The two surfaces a plain
# write-scoped token CAN see — GraphQL refUpdateRule for classic protection,
# REST rules/branches for rulesets — resolve the real list on exactly those
# tokens, so the ambiguity has no path back. These assertions pin that.
# ---------------------------------------------------------------------------

# Comment-stripped view. These two assertions are about what the script DOES,
# and the block above deliberately names the retired endpoint in prose so a
# future reader knows what was replaced and why — a whole-file grep would read
# that history as a regression.
SCRIPT_CODE_1064=$(grep -vE '^[[:space:]]*#' "$SCRIPT")

if grep -q 'protection/required_status_checks' <<<"$SCRIPT_CODE_1064"; then
  fail "#1064: gate (a) reads the admin-only REST protection endpoint again — that read answers 404 for every token the fleet runs under, which is the conflation #1064 removed"
else
  pass "#1064: gate (a) no longer reads the admin-only REST protection endpoint"
fi

if grep -q 'PROTECTION_404_AMBIGUOUS' <<<"$SCRIPT_CODE_1064"; then
  fail "#1064: the ambiguous-404 flag is back — it exists only to describe a read gate (a) should no longer be making"
else
  pass "#1064: the ambiguous-404 bookkeeping is gone with the read that needed it"
fi

if grep -q 'lib/branch-requirements.sh' "$SCRIPT" \
   && grep -q 'br_required_checks' "$SCRIPT"; then
  pass "#1064: gate (a) resolves the required list through the shared tri-state resolver"
else
  fail "#1064: gate (a) is not using scripts/lib/branch-requirements.sh — without it there is nothing separating an unreadable rule set from an empty one"
fi

# Hard-sourced, not existence-guarded: a degraded mode here IS the defect, so
# a consumer that ships the caller without the lib must fail loudly rather
# than silently fall back to an unfiltered gate.
BR_SOURCE_BLOCK=$(sed -n '/branch-requirements helper missing/,/lib\/branch-requirements.sh"$/p' "$SCRIPT")
if grep -q 'exit 3' <<<"$BR_SOURCE_BLOCK"; then
  pass "#1064: the branch-requirements lib is HARD-required (exit 3 when absent)"
else
  fail "#1064: the branch-requirements lib is soft-sourced — an absent lib would leave gate (a) unfiltered and silent, which is the original bug"
fi

# The tri-state must stay three-valued at the point of decision. `known` with
# an empty list is a real answer (an approvals-only branch); `unknown` is not
# an answer at all and must not reach the no-filter branch.
if grep -q 'BRANCH_REQUIREMENTS_STATE" = "known"' "$SCRIPT"; then
  pass "#1064: gate (a) branches on the resolver state rather than on list emptiness alone"
else
  fail "#1064: gate (a) infers readability from an empty list again — that is exactly how 'could not look' became 'nothing required'"
fi

# ---------------------------------------------------------------------------
# #1064 review round 1 (PR #1176): the two fail-opens Codex found in the
# collapse that resolving the required list newly exposed.
# ---------------------------------------------------------------------------

# A required context is a bare NAME, and branch protection pins it to a
# producing app. Collapsing purely by name lets a later same-named run from a
# foreign producer win and mask the required producer FAILURE. GitHub answers
# this directly via isRequired(pullRequestNumber:), so the rollup carries it.
if grep -q 'isRequired(pullRequestNumber: $number)' "$SCRIPT" \
   && grep -q 'isRequired: .isRequired' "$SCRIPT"; then
  pass "#1064: the rollup query carries GitHub own isRequired verdict per entry"
else
  fail "#1064: the rollup no longer carries isRequired — the per-name collapse can then let a foreign producer SUCCESS mask a required FAILURE"
fi

if grep -q 'select(.isRequired != false)' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: entries GitHub says do not count are dropped before the collapse, and only an explicit false drops one"
else
  fail "#1064: the filter does not exclude isRequired==false entries, so a foreign same-named check can decide a required context"
fi

# The collapse key is (name, PRODUCING APP) — GitHub own unit of requirement,
# since protection requires a context from a specific app id.
#
# Not the workflow, and that distinction is measured rather than assumed: on
# nathanpaynedotcom#908 three required contexts are each emitted by TWO
# workflows under the SAME app 15368 (agent-review.yml republishes what the
# dedicated gate workflows publish), all reporting isRequired=true against a
# protection entry that lists each context once. Keying on workflow would
# demand both be green and block PRs GitHub merges.
#
# Not the bare name either: when protection lists one context under two app
# ids those producers are independently required, and collapsing them lets one
# app SUCCESS hide the other app FAILURE.
if grep -q 'app { databaseId }' "$SCRIPT" \
   && grep -q 'appId: ((.checkSuite.app.databaseId' "$SCRIPT"; then
  pass "#1064: the rollup carries the producing app id"
else
  fail "#1064: the rollup does not carry the producing app id, so the collapse cannot separate independently required producers"
fi

# The filter iterates REQUIREMENTS, not rollup groups.
#
# The earlier shape collapsed the rollup by some key and then judged the
# survivors, which meant guessing a key — and guessing it produced a new
# unmodelled configuration every review round on PR #1176: by name it hid a
# second required app failure; by workflow it blocked PRs GitHub merges (three
# contexts on nathanpaynedotcom#908 are published by two workflows under one
# app); by app it made every producer of an any-producer context separately
# mandatory; by app-when-any-rule-pins-the-name it did the same wherever a
# pinned and an any-producer rule share a context.
#
# Iterating requirements needs no key: each rule selects its own candidates and
# is satisfied by the current entry among them, which is what GitHub does.
if grep -q 'REQUIREMENT-DRIVEN' <<<"$SCRIPT_CODE_1064" \
   || grep -q '\$requirements\[\]' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: gate (a) iterates the branch rules rather than collapsing the rollup by a guessed key"
else
  fail "#1064: gate (a) is back to collapsing by a grouping key — that shape cannot express a context carrying both a pinned and an any-producer rule"
fi

# An any-producer rule (app_id null) draws candidates from every producer; a
# pinned rule only from its app. One context carrying both is simply two
# requirements, each judged on its own terms.
if grep -q '($req.app_id == null) or (.appId == $req.app_id)' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: a rule selects candidates by its own producer scope, so pinned and any-producer rules coexist on one context"
else
  fail "#1064: candidate selection ignores the rule producer scope — an any-producer rule would be judged per app, or a pinned rule across all apps"
fi

# A requirement with no candidate run at all is MISSING and blocks: GitHub
# holds the PR for an unreported required context. This is not the
# synthetic-MISSING approach #655 rounds 2-4 removed — those names were derived
# from a consumer annex and could legitimately never report, while these come
# from the branch rules themselves.
if grep -q 'result: "MISSING"' <<<"$SCRIPT_CODE_1064" \
   && grep -q 'not reported by app' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: an unreported requirement blocks, and names the producer when the rule pins one"
else
  fail "#1064: an unreported requirement leaves BAD_CHECKS empty and gate (a) clears while GitHub still blocks the merge"
fi

# An UNRESOLVED requirement list is itself blocking. On that path the filter
# can only judge checks that reported, so a required context whose workflow has
# not been scheduled produces no entry and an otherwise-green rollup would
# clear gate (a) while GitHub is still waiting for it. Scrutinising every
# counted check (#465) catches a red check but not an absent one.
if grep -q 'requirement list unresolved' <<<"$SCRIPT_CODE_1064" \
   && grep -q 'requirements_state == "known"' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: an unresolved requirement list blocks gate (a) instead of clearing on a rollup-only result"
else
  fail "#1064: gate (a) can still report clean while the requirement list is unreadable — a never-reported required check is invisible on that path"
fi

# It blocks via a synthetic entry, not a hard exit: an infrastructure exit
# would take the script down fleet-wide on any anomaly in one endpoint, which
# is the shape of the #1061 regression.
if grep -q 'result: "UNKNOWN"' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: the unresolved state blocks via a reported entry rather than a fleet-wide hard exit"
else
  fail "#1064: the unresolved state no longer surfaces as a blocking entry"
fi

# Label Gate is one of the five canonical REQUIRED contexts and fails by design
# during Phase 4a, which is what Phase 4a exists to clear. Its exclusion must
# therefore hide only its VERDICT: dropping its entry from the projection made
# its requirement find no entry and be synthesized as MISSING on every
# evaluation, so gate (a) could never clear on any consumer.
LABELGATE_BLOCK=$(sed -n '/TWO exclusions/,/as \$counted/p' "$SCRIPT")
if grep -q 'PR Review Policy' <<<"$LABELGATE_BLOCK"; then
  pass "#1064: the Label Gate exclusion applies to verdict selection, alongside the readiness exclusion"
else
  fail "#1064: the Label Gate exclusion is not on the verdict-selection path — if it drops the entry outright, its requirement reports MISSING forever and gate (a) can never clear"
fi
if grep -q 'select(.isRequired != false)' <<<"$(sed -n '/\] as \$counted_all/q;/statusCheckRollup\[\]/,$p' "$SCRIPT")" \
   && ! grep -q 'PR Review Policy' <<<"$(sed -n '/statusCheckRollup\[\]/,/\] as \$counted_all/p' "$SCRIPT")"; then
  pass "#1064: Label Gate stays visible to the presence test, so it is not reported MISSING"
else
  fail "#1064: Label Gate is filtered out before the presence test — its requirement would be permanently MISSING"
fi

# GitHub can re-register the workflow's display name as its file path (a push
# of a branch carrying an unparseable copy does it). The exclusion must then
# still recognise Label Gate by the workflow FILE, or every
# needs-external-review PR deadlocks on its own label (#3045, #3047).
if grep -q '(.workflowPath != "pr-review-policy.yml")' <<<"$LABELGATE_BLOCK" \
   && grep -q 'workflowPath: (.workflowPath // "")' <<<"$(sed -n '/statusCheckRollup\[\]/,/\] as \$counted_all/p' "$SCRIPT")"; then
  pass "Label Gate is excluded by its workflow file as well as its display name"
else
  fail "Label Gate exclusion matches the display name only; a path-registered name deadlocks every needs-external-review PR"
fi
PATHNAME_ROLLUP='{"statusCheckRollup":[{"name":"lint","workflowName":"repo-lint","conclusion":"SUCCESS"},{"name":"Label Gate","workflowName":".github/workflows/pr-review-policy.yml","workflowPath":"pr-review-policy.yml","conclusion":"FAILURE"}]}'
if [ "$(bad_checks "$PATHNAME_ROLLUP" '["lint","Label Gate"]' | jq 'length')" = 0 ]; then
  pass "Label Gate under a path-registered workflow name is still excluded from the verdict"
else
  fail "Label Gate under a path-registered workflow name blocks gate (a)"
fi
SPOOF_ROLLUP='{"statusCheckRollup":[{"name":"Label Gate","workflowName":".github/workflows/other.yml","workflowPath":"other.yml","conclusion":"FAILURE"}]}'
if [ "$(bad_checks "$SPOOF_ROLLUP" '["Label Gate"]' | jq 'length')" = 1 ]; then
  pass "a Label Gate from any other workflow file still blocks"
else
  fail "a Label Gate from another workflow file was excluded"
fi

# PRESENCE is judged pre-exclusion, VERDICT post-exclusion.
#
# The approval-readiness exclusion drops non-completed checks from the caller
# own trusted run so the gate cannot decide its own verdict. Drawing the
# MISSING test from that same reduced set turns the caller in-flight check into
# a manufactured blocking requirement — the exact self-block the exclusion
# exists to prevent. This regressed once during the requirement-driven
# restructure and the assertion that replaced it was too weak to notice, so it
# is pinned on both halves now.
if grep -q '\$counted_all' <<<"$SCRIPT_CODE_1064" \
   && grep -q ')) as \$reported' <<<"$SCRIPT_CODE_1064" \
   && grep -q 'elif (\$candidates | length) == 0' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: presence uses the pre-exclusion set and a caller-excluded requirement drops out rather than reporting MISSING"
else
  fail "#1064: MISSING is derived from the readiness-filtered set — the caller own in-flight check would be reported as never-reported and block the gate on itself"
fi

# And the exclusion must still apply to verdict selection.
if grep -q 'approval_readiness_only' <<<"$SCRIPT_CODE_1064" \
   && grep -q 'current_run_id' <<<"$SCRIPT_CODE_1064"; then
  pass "#1064: the readiness exclusion still scopes verdict selection"
else
  fail "#1064: the approval-readiness exclusion is gone — the gate can block on its own in-flight check"
fi


# The CODEOWNERS deadlock: reviewDecision stays REVIEW_REQUIRED even though a
# qualifying approval exists (scripts/admin-merge-codeowners-blocked.sh
# evaluates reviews directly for exactly this reason). Prescribing Phase 4b
# there loops the operator forever, so the advisory must branch on whether an
# approval is actually present (#1061 Codex P1).
ADVISORY_BLOCK=$(sed -n '/if \[ "\$REVIEW_DECISION" = "REVIEW_REQUIRED" \]; then/,/^fi$/p' "$SCRIPT")
# The advisory must name BOTH remedies and count nothing. Counting approvals
# here was wrong three ways (#1061 Codex P2 rounds 4-5): a bare count conflates
# presence with qualification, `gh api --paginate` with `| length` emits one
# count PER PAGE so the value becomes "0\n1", and a failed read degraded to ""
# which then read as a definite zero.
if grep -q 'HEAD_APPROVALS' <<<"$ADVISORY_BLOCK"; then
  fail "#1061: the advisory counts approvals again — --paginate with '| length' emits one count per page, and a failed read cannot be distinguished from zero"
else
  pass "#1061: the advisory counts nothing, so it cannot mis-read a paginated or failed review list"
fi
if grep -q 'admin-merge-codeowners-blocked' <<<"$ADVISORY_BLOCK" \
   && grep -q 'phase-4b-review.sh' <<<"$ADVISORY_BLOCK"; then
  pass "#1061: the advisory names both remedies, so neither cause strands the operator"
else
  fail "#1061: the advisory names only one remedy — it will send the operator to the wrong one for the other cause"
fi
# Strip comments first: the block's own comment EXPLAINS the removed `gh api
# --paginate` call, and a bare grep matches that explanation.
ADVISORY_CODE=$(grep -vE '^[[:space:]]*#' <<<"$ADVISORY_BLOCK")
if grep -qE 'gh api' <<<"$ADVISORY_CODE"; then
  fail "#1061: the advisory makes a REST call again; the reviewDecision read alone is enough and is failure-tolerant"
else
  pass "#1061: the advisory adds no REST call beyond the failure-tolerant reviewDecision read"
fi

# #1061 Codex P2 round 4: the fail-closed WARNING must describe the errors that
# can actually reach it. A permission-hiding 404 is handled by the arm above, so
# telling the operator "GitHub reports this as 404" during a 403 or a transient
# 5xx is false and misdirects them toward credential remediation.
FAILCLOSED_WARN=$(sed -n '/if \[ "\$protection_readable" -eq 0 \]; then/,/REQUIRED_JSON=/p' "$SCRIPT")
if grep -q 'reports this as 404' <<<"$FAILCLOSED_WARN"; then
  fail "#1061: the fail-closed warning still claims a 404 reached it — that arm only sees 403/5xx/network"
else
  pass "#1061: the fail-closed warning no longer misattributes the failure to a 404"
fi
# #1064 narrowed which failures can reach this arm. A permission shape can no
# longer land here at all — both rule surfaces are readable by a write-scoped
# token — so the warning must describe an API/network fault and say it is
# usually transient, NOT send the operator off to fix credentials.
if grep -q 'transient' <<<"$FAILCLOSED_WARN"; then
  pass "#1064: the fail-closed warning flags the fault as usually transient rather than a credential problem"
else
  fail "#1064: the fail-closed warning does not tell the operator the fault is usually transient"
fi
if grep -qE 'EITHER rule surface|both.*surface' <<<"$FAILCLOSED_WARN"; then
  pass "#1064: the fail-closed warning names the condition that actually reaches it (neither rule surface answered)"
else
  fail "#1064: the fail-closed warning still describes a token-scope failure — after #1064 that shape cannot reach this arm, so the advice would misdirect"
fi


# #1061 Codex P2 round 6: the DOCUMENTED contract must agree with the log.
# Fixing the runtime message while the header still promised "PR is mergeable"
# left the same false claim standing where an operator reading the script would
# find it — and the assertions above strip comments before searching, so they
# passed while the public contract lied. Read the header deliberately.
EXIT_CONTRACT=$(sed -n '/^# Exit codes:$/,/^# Design notes:$/p' "$SCRIPT")
if grep -q 'PR is mergeable' <<<"$EXIT_CONTRACT"; then
  fail "#1061: the documented exit-0 contract still says 'PR is mergeable' — the log was corrected but the header an operator actually reads was not"
else
  pass "#1061: the documented exit-0 contract no longer promises GitHub-level mergeability"
fi
if grep -q 'POLICY' <<<"$EXIT_CONTRACT" && grep -qE 'branch protection|APPROVED review OBJECT' <<<"$EXIT_CONTRACT"; then
  pass "#1061: the documented exit-0 contract names the policy scope and the separate branch-protection gate"
else
  fail "#1061: the documented exit-0 contract does not explain what exit 0 actually establishes"
fi


# #1061 Codex P2 round 7: the advisory must be COPY-PASTEABLE and must not
# assert the CODEOWNERS deadlock from a single approval.
#
# `<PR#>` is a shell redirection, so a copied command tries to read a file
# named `PR#` and leaves phase-4b-review.sh without its required argument.
# And one qualifying approval can coexist with REVIEW_REQUIRED without any
# deadlock when protection wants MORE approvals or one from a specific
# CODEOWNER — in which case another Phase 4b round DOES clear it.
if grep -q 'phase-4b-review.sh <PR#>' <<<"$ADVISORY_BLOCK"; then
  fail "#1061: the advisory prints the literal placeholder <PR#> — bash reads that as a redirection, so the prescribed command fails immediately"
else
  pass "#1061: the advisory prints no literal <PR#> placeholder"
fi
if grep -q 'phase-4b-review.sh \$PR_NUMBER' <<<"$ADVISORY_BLOCK"; then
  pass "#1061: the advisory interpolates the validated PR number, so the command is runnable as printed"
else
  fail "#1061: the advisory does not interpolate \$PR_NUMBER into the phase-4b command"
fi
if grep -qE 'this is the CODEOWNERS deadlock and another' <<<"$ADVISORY_BLOCK"; then
  fail "#1061: the advisory still asserts the CODEOWNERS deadlock from the mere existence of an approval — multi-approval and specific-CODEOWNER rules produce the same state and ARE cleared by another 4b round"
else
  pass "#1061: the advisory no longer treats one approval as proof of the CODEOWNERS deadlock"
fi
if grep -qE 'MORE of them|specific CODEOWNER' <<<"$ADVISORY_BLOCK"; then
  pass "#1061: the advisory names the multi-approval / specific-CODEOWNER cases that another 4b round does clear"
else
  fail "#1061: the advisory does not mention the states where a further Phase 4b round is the correct remedy"
fi

# ── #1193: gate (a) collapsed CheckRun and StatusContext into ONE entry ─────
#
# A required context is satisfiable by a check run OR by a legacy commit
# status, and GitHub evaluates each surface as its own row: when a head
# carries both under one required name, both must be green for the merge to
# proceed. gate (a) built one candidate set from the mixed union and picked a
# single `current_entry` from it, ranked by recency — so the later-reporting
# surface decided for both and a passing StatusContext masked a failing
# CheckRun. The direction is a FAIL-OPEN on a merge gate: gate (a) reports
# green, GitHub still blocks, and the disagreement reads as an infra flake.
#
# THESE ASSERTIONS RUN THE REAL FILTER. Every other end-to-end block in this
# file re-types the jq inline and keeps it in sync by hand, and the copy in
# `bad_checks` above has already drifted past #1064 (it carries no
# requirements list, no isRequired scoping and no winner selection) — a copy
# like that can pass while the shipped gate is broken, which is precisely the
# defect class #1193 is. So the two jq programs are EXTRACTED from
# scripts/codex-review-check.sh and executed: the fixtures enter as raw
# GraphQL union nodes, pass through the script own projection, and are judged
# by the script own BAD_CHECKS filter. If the projection stops carrying
# __typename, these fail.
G1193_DIR=$(mktemp -d)
trap 'rm -rf "$G1193_DIR"' EXIT

# Exact-line anchors, not regexes: a `{` in an ERE is an interval expression
# whose escaping is not portable across BSD awk and gawk, and an exact match
# cannot silently half-match a line that later drifts.
cat > "$G1193_DIR/proj.awk" <<'AWK'
BEGIN { start = "ROLLUP_JSON=$(echo \"$ROLLUP_CONTEXTS\" | jq '{"; stop = "}')" }
$0 == start { started = 1; print "{"; next }
started { if ($0 == stop) { print "}"; exit } print }
AWK
cat > "$G1193_DIR/bad.awk" <<'AWK'
BEGIN { start = "BAD_CHECKS=$(echo \"$ROLLUP_JSON\" | jq \\"; stop = "')"; q = sprintf("%c", 39) }
$0 == start { inblk = 1; next }
inblk && !started { if (substr($0, length($0), 1) == q) { started = 1 } next }
started { if ($0 == stop) { exit } print }
AWK
awk -f "$G1193_DIR/proj.awk" "$SCRIPT" > "$G1193_DIR/proj.jq"
awk -f "$G1193_DIR/bad.awk"  "$SCRIPT" > "$G1193_DIR/bad.jq"

# An empty or uncompilable extraction must FAIL here, never quietly turn every
# assertion below into a vacuous pass.
G1193_EXTRACTION_OK=1
if [ ! -s "$G1193_DIR/proj.jq" ] || [ ! -s "$G1193_DIR/bad.jq" ]; then
  G1193_EXTRACTION_OK=0
  fail "#1193: could not extract gate (a) rollup projection / BAD_CHECKS filter from $SCRIPT — the anchor lines moved, so nothing below is testing the shipped gate"
elif ! printf '[]' | jq -f "$G1193_DIR/proj.jq" >/dev/null 2>&1; then
  G1193_EXTRACTION_OK=0
  fail "#1193: the extracted rollup projection does not compile as a jq program — extraction captured the wrong span"
elif ! printf '{"statusCheckRollup":[]}' | jq --argjson requirements '[]' \
        --arg requirements_state known --arg approval_readiness_only 0 \
        --arg current_run_id "" --argjson lineage_contexts '[]' \
        -f "$G1193_DIR/bad.jq" >/dev/null 2>&1; then
  G1193_EXTRACTION_OK=0
  fail "#1193: the extracted BAD_CHECKS filter does not compile as a jq program — extraction captured the wrong span"
else
  pass "#1193: gate (a) rollup projection and BAD_CHECKS filter extracted from the real script and both compile"
fi

# nodes_json requirements_json requirements_state -> compact array of labels
g1193_gate_a() {
  printf '%s' "$1" \
    | jq -c -f "$G1193_DIR/proj.jq" \
    | jq -c --argjson requirements "$2" --arg requirements_state "$3" \
            --arg approval_readiness_only "0" --arg current_run_id "" \
            --argjson lineage_contexts '[]' \
            -f "$G1193_DIR/bad.jq"
}
# `-` stands for "no surface recorded": jq treats "" as truthy, so an absent
# and an empty kind both have to be normalised explicitly.
g1193_labels() { printf '%s' "$1" | jq -c '[.[] | (if (.kind // "") == "" then "-" else .kind end) + ":\(.label)=\(.result)"] | sort'; }
# Surface-agnostic form, for the assertions whose point is only WHETHER the
# gate blocks. Naming the surface there would make them fail under a revert of
# the fix for a cosmetic reason, and a guard that cannot stay green while the
# mechanism is removed is not a guard.
g1193_plain() { printf '%s' "$1" | jq -c '[.[] | "\(.label)=\(.result)"] | sort'; }

# Raw statusCheckRollup union nodes, exactly as the GraphQL query selects them.
G1193_CR_FAIL='{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:05:00Z","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":11,"workflow":{"name":"CI","resourcePath":"/o/r/actions/workflows/ci.yml"}}}}'
G1193_CR_OK='{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T11:00:00Z","completedAt":"2026-05-21T11:05:00Z","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":12,"workflow":{"name":"CI","resourcePath":"/o/r/actions/workflows/ci.yml"}}}}'
G1193_CR_RUNNING='{"__typename":"CheckRun","name":"lint","status":"IN_PROGRESS","conclusion":null,"startedAt":"2026-05-21T12:00:00Z","completedAt":null,"isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":13,"workflow":{"name":"CI","resourcePath":"/o/r/actions/workflows/ci.yml"}}}}'
# A StatusContext carries NO name/status/conclusion/checkSuite and NO
# startedAt/completedAt — only context, state and createdAt. Measured live on
# nathanjohnpayne/mergepath#1208, whose head carries 82 CheckRun nodes and one
# StatusContext (CodeRabbit).
G1193_SC_OK='{"__typename":"StatusContext","context":"lint","state":"SUCCESS","createdAt":"2026-05-21T11:00:00Z","isRequired":true}'
G1193_SC_FAIL='{"__typename":"StatusContext","context":"lint","state":"FAILURE","createdAt":"2026-05-21T10:00:00Z","isRequired":true}'
# Classic protection requires a bare context from ANY producer, which is what
# every one of the six contexts on mergepath@main resolves to today.
G1193_REQ='[{"context":"lint","app_id":null}]'

if [ "$G1193_EXTRACTION_OK" -eq 1 ]; then
  # THE ISSUE SCENARIO. One required name, a FAILING check run, and a LATER
  # SUCCEEDING commit status. Before the fix the status won on recency and
  # BAD_CHECKS came back empty — gate (a) reported CI green on a red required
  # check. A fixture carrying only ONE of the two shapes passes identically
  # before and after, so the mixed head is the whole test.
  GOT=$(g1193_labels "$(g1193_gate_a "[$G1193_CR_FAIL,$G1193_SC_OK]" "$G1193_REQ" known)")
  if [ "$GOT" = '["CheckRun:lint=FAILURE"]' ]; then
    pass "#1193: a later SUCCEEDING commit status no longer masks the failing check run under the same required name"
  else
    fail "#1193: mixed head (CheckRun FAILURE + later StatusContext SUCCESS) must block on the check run, got $GOT"
  fi

  # The same collapse in the other direction. Nothing orders the two surfaces,
  # so whichever reports last speaks for both; a green check run hid a red
  # legacy status just as readily.
  GOT=$(g1193_labels "$(g1193_gate_a "[$G1193_SC_FAIL,$G1193_CR_OK]" "$G1193_REQ" known)")
  if [ "$GOT" = '["StatusContext:lint=FAILURE"]' ]; then
    pass "#1193: a later SUCCEEDING check run no longer masks the failing commit status under the same required name"
  else
    fail "#1193: mixed head (StatusContext FAILURE + later CheckRun SUCCESS) must block on the commit status, got $GOT"
  fi

  # The unresolved-requirements arm reaches a DIFFERENT collapse — group_by
  # label over the whole rollup — and had the identical defect. This is the
  # live fail-closed path (#465): REQUIRED_JSON is empty and the rollup is NOT
  # wiped, so every counted check is scrutinised.
  GOT=$(g1193_labels "$(g1193_gate_a "[$G1193_CR_FAIL,$G1193_SC_OK]" '[]' unknown)")
  if [ "$GOT" = '["-:(requirement list unresolved)=UNKNOWN","CheckRun:lint=FAILURE"]' ]; then
    pass "#1193: the unresolved-requirement-list arm also judges each surface separately, so its whole-rollup scan cannot be masked either"
  else
    fail "#1193: the unresolved-requirement-list arm still lets a passing commit status mask a failing check run, got $GOT"
  fi

  # ── No false blocks. Splitting the surfaces must not degrade into
  #    "any non-green entry anywhere blocks", which would resurrect the stale
  #    failed rerun that #655 round 13 stopped blocking on forever.
  GOT=$(g1193_plain "$(g1193_gate_a "[$G1193_CR_OK,$G1193_SC_OK]" "$G1193_REQ" known)")
  if [ "$GOT" = '[]' ]; then
    pass "#1193: a head where BOTH surfaces are green still clears gate (a)"
  else
    fail "#1193: both-surfaces-green must not block, got $GOT"
  fi

  GOT=$(g1193_plain "$(g1193_gate_a "[$G1193_CR_FAIL,$G1193_CR_OK]" "$G1193_REQ" known)")
  if [ "$GOT" = '[]' ]; then
    pass "#1193: within one surface, a stale FAILED check run superseded by a later SUCCESS still collapses to the later one"
  else
    fail "#1193: winner selection inside a single surface regressed — a superseded failure is blocking again, got $GOT"
  fi

  # Pending precedence has to survive the split: an in-flight check run holds
  # the gate even when the other surface has already reported success.
  GOT=$(g1193_plain "$(g1193_gate_a "[$G1193_CR_RUNNING,$G1193_SC_OK]" "$G1193_REQ" known)")
  if [ "$GOT" = '["lint="]' ]; then
    pass "#1193: an in-flight check run still holds gate (a) when the commit status under the same name is already green"
  else
    fail "#1193: pending precedence lost across the surface split, got $GOT"
  fi

  # Totality. An entry whose union member is not carried must fall back to the
  # single pre-#1193 winner, not vanish: an empty partition would drop the
  # requirement out of scrutiny entirely, a fail-open worse than the original.
  GOT=$(g1193_plain "$(g1193_gate_a '[{"name":"lint","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:05:00Z","isRequired":true},{"context":"lint","state":"FAILURE","createdAt":"2026-05-21T11:00:00Z","isRequired":true}]' "$G1193_REQ" known)")
  if [ "$GOT" = '["lint=FAILURE"]' ]; then
    pass "#1193: entries carrying no __typename collapse to one winner as before, rather than dropping out of scrutiny"
  else
    fail "#1193: untyped entries are no longer judged at all — the split must degrade to the pre-fix winner, got $GOT"
  fi
fi

# Structural: the projection must keep __typename, and the filter must define
# the per-surface selector. Without these the extraction above would still
# compile and every behavioural assertion would be testing a filter that
# cannot tell the surfaces apart.
if grep -q 'kind: (.__typename // "")' "$SCRIPT"; then
  pass "#1193: the rollup projection carries the GraphQL union member per entry"
else
  fail "#1193: the rollup projection drops __typename again — the two surfaces become indistinguishable downstream"
fi
if grep -q 'def current_entries:' "$SCRIPT" && ! grep -q 'map(current_entry) | map(select(blocks))' "$SCRIPT"; then
  pass "#1193: gate (a) selects a current entry per surface rather than one across the mixed union"
else
  fail "#1193: gate (a) is back to a single current_entry over the mixed CheckRun/StatusContext set"
fi

# ── #1214 site 1: the annex conventional-name fallback collapsed surfaces ───
#
# #1193 split CheckRun from StatusContext in the required-context path and in
# the unresolved-requirement-list path. ANNEX_NAME_FALLBACK_BAD is a third
# collapse of the same mixed union in this same gate, and it was left behind.
#
# It groups by NAME alone, then picks a winner with
# `sort_by(.completedAt // .startedAt // "") | last`. A StatusContext carries
# neither timestamp in this projection — the GraphQL fragment selects only
# createdAt for that union member, and this arm never reads it — so a commit
# status always sorts FIRST and loses every tie to a completed check run. The
# masking was therefore one-directional and entirely an accident of the sort
# key: a red check run still won over a green status, while a GREEN check run
# silently dropped a same-named RED status.
#
# The fix groups by (name, surface). This arm is already guessing by name —
# it exists precisely because the annex real workflow identity could not be
# determined — so a status reported under that name is exactly as plausible an
# annex report as a check run, and fail-closed is the reading consistent with
# that premise. The sibling ANNEX_WORKFLOW_BAD scan needs no change: it matches
# on .workflowPath, which a StatusContext can never carry.
if [ "$G1193_EXTRACTION_OK" -eq 1 ]; then
  cat > "$G1193_DIR/annex.awk" <<'AWK'
BEGIN { start = "    ANNEX_NAME_FALLBACK_BAD=$(echo \"$ANNEX_SCAN_ROLLUP_JSON\" | jq '"; stop = "    ')" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
  awk -f "$G1193_DIR/annex.awk" "$SCRIPT" > "$G1193_DIR/annex.jq"

  g1214_annex() { printf '%s' "$1" | jq -c -f "$G1193_DIR/proj.jq" | jq -c -f "$G1193_DIR/annex.jq"; }
  g1214_labels() { printf '%s' "$1" | jq -c '[.[] | "\(.label)=\(.result)"] | sort'; }

  G1214_CR_OK='{"__typename":"CheckRun","name":"repo-lint-local","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:05:00Z","isRequired":false,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":1,"workflow":{"name":"Consumer CI","resourcePath":"/o/r/actions/workflows/consumer.yml"}}}}'
  G1214_CR_BAD='{"__typename":"CheckRun","name":"repo-lint-local","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:05:00Z","isRequired":false,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":1,"workflow":{"name":"Consumer CI","resourcePath":"/o/r/actions/workflows/consumer.yml"}}}}'
  G1214_SC_OK='{"__typename":"StatusContext","context":"repo-lint-local","state":"SUCCESS","createdAt":"2026-05-21T11:00:00Z","isRequired":false}'
  G1214_SC_BAD='{"__typename":"StatusContext","context":"repo-lint-local","state":"FAILURE","createdAt":"2026-05-21T11:00:00Z","isRequired":false}'

  if [ ! -s "$G1193_DIR/annex.jq" ]; then
    fail "#1214: could not extract ANNEX_NAME_FALLBACK_BAD from $SCRIPT — the anchor lines moved, so nothing below tests the shipped scan"
  else
    # THE DISCRIMINATOR. Green check run, red same-named commit status.
    GOT=$(g1214_labels "$(g1214_annex "[$G1214_CR_OK,$G1214_SC_BAD]")")
    if [ "$GOT" = '["repo-lint-local=FAILURE"]' ]; then
      pass "#1214: a green annex check run no longer drops a same-named red commit status"
    else
      fail "#1214: green CheckRun + red StatusContext must still report the red status, got $GOT"
    fi

    # The direction that already worked, kept working: the check run has real
    # timestamps and always outranked the status, so this passed before too.
    GOT=$(g1214_labels "$(g1214_annex "[$G1214_CR_BAD,$G1214_SC_OK]")")
    if [ "$GOT" = '["repo-lint-local=FAILURE"]' ]; then
      pass "#1214: a red annex check run still blocks alongside a green same-named commit status"
    else
      fail "#1214: red CheckRun + green StatusContext must report the red check run, got $GOT"
    fi

    # No false block when both surfaces are green.
    GOT=$(g1214_labels "$(g1214_annex "[$G1214_CR_OK,$G1214_SC_OK]")")
    if [ "$GOT" = '[]' ]; then
      pass "#1214: both annex surfaces green still clears the conventional-name fallback"
    else
      fail "#1214: both-green must not block the annex fallback, got $GOT"
    fi

    # Within one surface, the stale-rerun rule #655 round 13 established must
    # survive the regrouping: a superseded failure still loses to a later pass.
    G1214_CR_LATER_OK='{"__typename":"CheckRun","name":"repo-lint-local","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T12:00:00Z","completedAt":"2026-05-21T12:05:00Z","isRequired":false,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":2,"workflow":{"name":"Consumer CI","resourcePath":"/o/r/actions/workflows/consumer.yml"}}}}'
    GOT=$(g1214_labels "$(g1214_annex "[$G1214_CR_BAD,$G1214_CR_LATER_OK]")")
    if [ "$GOT" = '[]' ]; then
      pass "#1214: inside one surface, a superseded annex failure still loses to the later success"
    else
      fail "#1214: the annex fallback regrouping broke stale-rerun selection (#655 round 13), got $GOT"
    fi
  fi

  # Review round 1, found independently by Codex (P2) and CodeRabbit: giving
  # commit statuses their own partition made their INTERNAL ordering
  # load-bearing for the first time. A StatusContext carries neither
  # startedAt nor completedAt in this projection, so every status compared
  # equal on the old sort key and the winner fell out of GraphQL connection
  # order -- a stale failure could block a recovered annex, or a stale
  # success could hide its current failure. The projection already carried
  # createdAt; the ordering now uses it. Both array orders are asserted,
  # because connection order is exactly what must stop mattering.
  if [ "$G1193_EXTRACTION_OK" -eq 1 ] && [ -s "$G1193_DIR/annex.jq" ]; then
    SC_OLD_BAD='{"__typename":"StatusContext","context":"repo-lint-local","state":"FAILURE","createdAt":"2026-05-21T10:00:00Z","isRequired":false}'
    SC_NEW_OK='{"__typename":"StatusContext","context":"repo-lint-local","state":"SUCCESS","createdAt":"2026-05-21T12:00:00Z","isRequired":false}'
    SC_NEW_BAD='{"__typename":"StatusContext","context":"repo-lint-local","state":"FAILURE","createdAt":"2026-05-21T12:00:00Z","isRequired":false}'
    SC_OLD_OK='{"__typename":"StatusContext","context":"repo-lint-local","state":"SUCCESS","createdAt":"2026-05-21T10:00:00Z","isRequired":false}'

    GOT_A=$(g1214_labels "$(g1214_annex "[$SC_OLD_BAD,$SC_NEW_OK]")")
    GOT_B=$(g1214_labels "$(g1214_annex "[$SC_NEW_OK,$SC_OLD_BAD]")")
    if [ "$GOT_A" = '[]' ] && [ "$GOT_B" = '[]' ]; then
      pass "#1214: a recovered annex status wins over its own stale failure, in either connection order"
    else
      fail "#1214: stale status failure still decides the annex fallback (order A=$GOT_A order B=$GOT_B)"
    fi

    GOT_A=$(g1214_labels "$(g1214_annex "[$SC_OLD_OK,$SC_NEW_BAD]")")
    GOT_B=$(g1214_labels "$(g1214_annex "[$SC_NEW_BAD,$SC_OLD_OK]")")
    if [ "$GOT_A" = '["repo-lint-local=FAILURE"]' ] && [ "$GOT_B" = '["repo-lint-local=FAILURE"]' ]; then
      pass "#1214: a current annex status failure is not hidden by its own stale success, in either connection order"
    else
      fail "#1214: stale status success still hides the current annex failure (order A=$GOT_A order B=$GOT_B)"
    fi
  fi
fi

if grep -q 'group_by(\[(.name // .context // "?"), (.kind // "")\])' "$SCRIPT"; then
  pass "#1214: the annex conventional-name fallback groups by name AND surface"
else
  fail "#1214: the annex conventional-name fallback is back to grouping by name alone"
fi

# ── #1215: one app, two PRODUCER LINEAGES under one required context ───────
#
# A required context here is published twice under app 15368: the job-native
# check run Actions materialises, and a Checks-API run POSTed by a gate
# workflow. GitHub resolves the two independently and requires the newest of
# EACH to be green. Measured on this repo own auto-merge history, which is the
# only bypass-proof oracle: on #828 every native run was green from 00:20:23,
# auto-merge withheld for 35 minutes, and fired 2 seconds after the Checks-API
# entry turned green; on #835 it withheld 13 minutes and released 1 second
# after the synthetic red was superseded. #1119 is the control in the other
# direction -- a native failure still latest in its own suite did not block --
# which is what rules the check suite out as the partition.
#
# #1193 partitioned by SURFACE. Both lineages are check runs, so they shared
# one partition and the recency winner spoke for both: a native FAILURE
# followed by a synthetic SUCCESS reported clean while GitHub blocked.
#
# The discriminator is externalId: Actions stamps a UUID on every job run and
# an API POST leaves it empty. Verified live -- on the head of #1216 the
# required context "CodeRabbit unresolved blocking findings" appears under both
# lineages within app 15368.
if [ "$G1193_EXTRACTION_OK" -eq 1 ]; then
  g1215() {
    printf '%s' "$1" | jq -c -f "$G1193_DIR/proj.jq" \
      | jq -c --argjson requirements "[{\"context\":\"${2:-Merge clearance gate}\",\"app_id\":null}]" \
              --arg requirements_state known --arg approval_readiness_only "0" \
              --arg current_run_id "" \
              --argjson lineage_contexts '["Merge clearance gate","Codex P1 unresolved threads","CodeRabbit unresolved blocking findings"]' \
              -f "$G1193_DIR/bad.jq" \
      | jq -c '[.[] | "\(.lineage // "-"):\(.result)"] | sort'
  }
  G1215_NAT_BAD='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:00:20Z","externalId":"11111111-2222-3333-4444-555555555555","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":1,"workflow":{"name":"Merge Clearance Gate","resourcePath":"/o/r/actions/workflows/merge-clearance-gate.yml"}}}}'
  G1215_NAT_OK='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:06:00Z","completedAt":"2026-05-21T10:06:20Z","externalId":"66666666-7777-8888-9999-000000000000","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":2,"workflow":{"name":"Merge Clearance Gate","resourcePath":"/o/r/actions/workflows/merge-clearance-gate.yml"}}}}'
  # The synthetic lineage coalesces into whichever suite was created first on
  # the head, so its reported workflow is one that publishes nothing. That is
  # exactly why workflowName is the wrong key.
  G1215_API_OK='{"databaseId":101,"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:05:00Z","completedAt":"2026-05-21T10:05:00Z","externalId":"","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":9,"workflow":{"name":".github/workflows/agent-review.yml","resourcePath":"/o/r/actions/workflows/agent-review.yml"}}}}'
  G1215_API_BAD='{"databaseId":100,"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:04:00Z","completedAt":"2026-05-21T10:04:00Z","externalId":"","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":9,"workflow":{"name":".github/workflows/agent-review.yml","resourcePath":"/o/r/actions/workflows/agent-review.yml"}}}}'
  G1215_NAT_STALE_BAD='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T09:00:00Z","completedAt":"2026-05-21T09:00:20Z","externalId":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":0,"workflow":{"name":"Merge Clearance Gate","resourcePath":"/o/r/actions/workflows/merge-clearance-gate.yml"}}}}'

  GOT=$(g1215 "[$G1215_NAT_BAD,$G1215_API_OK]")
  if [ "$GOT" = '["native:FAILURE"]' ]; then
    pass "#1215: a later synthetic SUCCESS no longer masks the native FAILURE of the same required context"
  else
    fail "#1215: native FAILURE + later Checks-API SUCCESS must block on the native run, got $GOT"
  fi

  GOT=$(g1215 "[$G1215_API_BAD,$G1215_NAT_OK]")
  if [ "$GOT" = '["api:FAILURE"]' ]; then
    pass "#1215: a later native SUCCESS no longer masks the synthetic FAILURE of the same required context"
  else
    fail "#1215: Checks-API FAILURE + later native SUCCESS must block on the synthetic run, got $GOT"
  fi

  GOT=$(g1215 "[$G1215_API_OK,$G1215_NAT_OK]")
  if [ "$GOT" = '[]' ]; then
    pass "#1215: both lineages green still clears gate (a)"
  else
    fail "#1215: both-lineages-green must not block, got $GOT"
  fi

  # #655 round 13, one level in: superseding still works WITHIN a lineage, and
  # across suites, which is what rules out keying on the check suite (#1076).
  GOT=$(g1215 "[$G1215_NAT_STALE_BAD,$G1215_NAT_OK]")
  if [ "$GOT" = '[]' ]; then
    pass "#1215: inside one lineage, a superseded failure in its own suite still loses to the later success"
  else
    fail "#1215: the lineage partition broke across-suite superseding — that is the #1076 deadlock, got $GOT"
  fi

  # Totality: no externalId at all collapses to one lineage, which is the
  # pre-#1215 single winner rather than an empty partition.
  GOT=$(g1215 '[{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:00:20Z","isRequired":true},{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:05:00Z","completedAt":"2026-05-21T10:05:20Z","isRequired":true}]')
  if [ "$GOT" = '[]' ]; then
    pass "#1215: entries carrying no externalId collapse to one lineage, as before the split"
  else
    fail "#1215: untyped-lineage entries changed verdict — the split must degrade to the pre-fix winner, got $GOT"
  fi

  # Review round 1, Codex P1 "preserve any-producer semantics across apps".
  # The lineage split is scoped to a single producing app. Across apps the
  # filter keeps the single recency winner it used before, so an unrelated
  # same-named failure cannot become independently mandatory for a requirement
  # its real producer satisfies.
  G1215_FOREIGN_BAD='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:01:00Z","completedAt":"2026-05-21T10:01:20Z","externalId":"","isRequired":true,"checkSuite":{"app":{"databaseId":57789},"workflowRun":null}}'
  GOT=$(g1215 "[$G1215_FOREIGN_BAD,$G1215_NAT_OK]")
  if [ "$GOT" = '[]' ]; then
    pass "#1215: across apps the single recency winner is unchanged, so a foreign same-named failure does not become mandatory"
  else
    fail "#1215: the lineage split leaked across apps and blocked on a foreign producer, got $GOT"
  fi
  # ... and the one-app split still fires when the same set is single-app.
  GOT=$(g1215 "[$G1215_NAT_BAD,$G1215_API_OK]")
  if [ "$GOT" = '["native:FAILURE"]' ]; then
    pass "#1215: the one-app lineage split still fires after the cross-app scoping"
  else
    fail "#1215: scoping to one app disabled the split it exists for, got $GOT"
  fi

  # Review round 2, Codex P2 "restrict lineage splitting to controlled check
  # producers". The two lineages exist only because this repository gate
  # workflows POST with the Actions token, so the synthetic runs share the
  # Actions app. A THIRD-PARTY app has no such duality, and external_id is
  # optional for it: if it set the field on one run and omitted it on the next,
  # a stale failure and its own recovery would land in different partitions and
  # the stale failure would block forever. That is a permanent block, which is
  # worse than the fail-open being closed.
  G1215_TP_STALE_BAD='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T09:00:00Z","completedAt":"2026-05-21T09:00:20Z","externalId":"tp-run-1","isRequired":true,"checkSuite":{"app":{"databaseId":99999},"workflowRun":null}}'
  G1215_TP_FRESH_OK='{"__typename":"CheckRun","name":"Merge clearance gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:00:20Z","externalId":"","isRequired":true,"checkSuite":{"app":{"databaseId":99999},"workflowRun":null}}'
  GOT=$(g1215 "[$G1215_TP_STALE_BAD,$G1215_TP_FRESH_OK]")
  if [ "$GOT" = '[]' ]; then
    pass "#1215: a third-party app that varies external_id between reruns is not split, so its stale failure cannot block forever"
  else
    fail "#1215: the lineage heuristic was applied to a third-party app and its stale failure now blocks permanently, got $GOT"
  fi

  # Review round 3, Codex P2 "limit lineage splitting to the guarded contexts".
  # The Actions app is not confined to the gate workflows: auto-clear also POSTs
  # check runs with the same token, and a consumer can publish anything. A
  # context this repository does not publish has no guarded discriminator, so
  # splitting it would fold a synthetic entry into the native lineage on a
  # field its producer was never asked to leave empty. Same app, same two
  # lineages, a name we do not own: must NOT split.
  G1215_OTHER_NAT_BAD='{"__typename":"CheckRun","name":"consumer-local-gate","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-05-21T10:00:00Z","completedAt":"2026-05-21T10:00:20Z","externalId":"11111111-2222-3333-4444-555555555555","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":1,"workflow":{"name":"Consumer Gate","resourcePath":"/o/r/actions/workflows/consumer.yml"}}}}'
  G1215_OTHER_API_OK='{"__typename":"CheckRun","name":"consumer-local-gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-05-21T10:05:00Z","completedAt":"2026-05-21T10:05:00Z","externalId":"","isRequired":true,"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":9,"workflow":{"name":"Consumer Gate","resourcePath":"/o/r/actions/workflows/consumer.yml"}}}}'
  GOT=$(g1215 "[$G1215_OTHER_NAT_BAD,$G1215_OTHER_API_OK]" "consumer-local-gate")
  if [ "$GOT" = '[]' ]; then
    pass "#1215: a required context this repository does not publish keeps the single recency winner, even under the Actions app"
  else
    fail "#1215: the lineage split reached a context with no guarded publisher, got $GOT"
  fi
fi

# Review round 1, Codex P2 "verify externalId inside the GraphQL selection".
# A bare grep for the token passes even when the QUERY drops it, because the
# same word appears in the projection and in comments — and the behavioural
# fixtures inject externalId directly, so they would keep passing while
# production collapsed every check run into one lineage. Assert it inside the
# CheckRun selection block, extracted from the real query.
if [ "$G1193_EXTRACTION_OK" -eq 1 ]; then
  cat > "$G1193_DIR/frag.awk" <<'AWK'
BEGIN { start = "                      ... on CheckRun {"; stop = "                      }" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
  awk -f "$G1193_DIR/frag.awk" "$SCRIPT" > "$G1193_DIR/frag.txt"
  if [ ! -s "$G1193_DIR/frag.txt" ]; then
    fail "#1215: could not extract the CheckRun GraphQL selection from $SCRIPT — the anchor moved, so the lineage-field guard is testing nothing"
  elif grep -qE '^[[:space:]]*externalId[[:space:]]*$' "$G1193_DIR/frag.txt"; then
    pass "#1215: externalId is selected inside the CheckRun GraphQL fragment, not merely mentioned elsewhere in the file"
  else
    fail "#1215: the CheckRun GraphQL selection does not request externalId — production would collapse every check run into one lineage while the fixtures kept passing"
  fi
fi

# The discriminator rests on an OPTIONAL Checks-API field. A synthetic
# publisher that set external_id would be classified native and the two
# timelines would re-merge silently. Nothing in this repository sets it; this
# asserts nothing starts.
# Scoped to the workflows that actually publish the affected required contexts
# (#1215 review round 2, Codex P2). A repository-wide substring scan was wrong
# twice over: this suite is propagated to every consumer and runs in the
# required lint context, so a consumer workflow that merely MENTIONS
# external_id — in a comment, or when reading a response, or for an unrelated
# check run — would red that consumer forever, and the consumer could not fix
# it because the hub owns this file. Absent files are skipped, since a consumer
# need not carry every gate workflow.
# codex-feedback-archive-relay.yml publishes "Codex P1 unresolved threads" too
# (#1215 review round 3, Codex P2) — it was missing here, so a discriminator
# regression in the relay would not have been caught.
G1215_PUBLISHERS="merge-clearance-gate.yml codex-p1-gate.yml coderabbit-severity-gate.yml codex-feedback-archive-relay.yml required-check-publisher.yml"
G1215_EXTID_SETTERS=""
G1215_PUBLISHERS_SEEN=0
for g1215_wf in $G1215_PUBLISHERS; do
  [ -f ".github/workflows/$g1215_wf" ] || continue
  G1215_PUBLISHERS_SEEN=$((G1215_PUBLISHERS_SEEN + 1))
  if grep -q "external_id" ".github/workflows/$g1215_wf" 2>/dev/null; then
    G1215_EXTID_SETTERS="$G1215_EXTID_SETTERS $g1215_wf"
  fi
done
if [ "$G1215_PUBLISHERS_SEEN" -eq 0 ]; then
  echo "SKIP: #1215 external_id guard (no known check-run publisher workflow present)"; SKIP=$((SKIP + 1))
elif [ -z "$G1215_EXTID_SETTERS" ]; then
  pass "#1215: no check-run publisher sets external_id, so the lineage discriminator holds for the Actions app"
else
  fail "#1215: a check-run publisher now sets external_id ($G1215_EXTID_SETTERS) — its synthetic run would be classified native and the lineage split would silently collapse"
fi
if grep -qF 'if $l == "api" then current_api_entry else current_entry end' "$SCRIPT" \
   && grep -qF '($apps | length) == 1 and ($apps[0] == "15368")' "$SCRIPT" \
   && grep -qF '($lineage_contexts | index($ctx)) != null' "$SCRIPT"; then
  pass "#1215: the lineage split is scoped to one surface, one app, and a named owned context"
else
  fail "#1215: the lineage split lost its surface, single-app or owned-context scoping"
fi

# The context list is a hard-coded constant, so hold it to the workflows rather
# than to a comment (#1215 review round 3, "preferably by inspecting the actual
# POST payloads"). Every CHECK_NAME a check-run publisher emits must either be
# in the script list or be a name that is deliberately not a required context.
G1215_LIST=$(sed -n 's/^LINEAGE_SPLIT_CONTEXTS_JSON=.\(.*\).$/\1/p' "$SCRIPT")
if [ -z "$G1215_LIST" ]; then
  fail "#1215: could not read LINEAGE_SPLIT_CONTEXTS_JSON from $SCRIPT — the context list guard is testing nothing"
else
  G1215_UNLISTED=""
  for g1215_wf in $G1215_PUBLISHERS; do
    [ -f ".github/workflows/$g1215_wf" ] || continue
    while IFS= read -r g1215_name; do
      [ -n "$g1215_name" ] || continue
      # The publisher ships shadow-suffixed names while it is not yet live;
      # those are not required contexts and are covered by their live twin.
      case "$g1215_name" in *" (shadow)") continue ;; esac
      case "$G1215_LIST" in *"\"$g1215_name\""*) ;; *) G1215_UNLISTED="$G1215_UNLISTED $g1215_wf:$g1215_name" ;; esac
    done <<EOF2
$(grep -hoE '(CHECK_NAME|[A-Z_]+_CONTEXT): *"?[^"$]*"?' ".github/workflows/$g1215_wf" 2>/dev/null | sed 's/^[A-Z_]*: *//' | tr -d '"' | sort -u)
EOF2
  done
  if [ -z "$G1215_UNLISTED" ]; then
    pass "#1215: every context a check-run publisher emits is named in the lineage-split list"
  else
    fail "#1215: a check-run publisher emits a context missing from LINEAGE_SPLIT_CONTEXTS_JSON ($G1215_UNLISTED) — that context would keep the pre-fix single winner while its publisher goes unguarded"
  fi
fi

# ── #2563: the annex workflow-wide scan admits only the annex's own JOB runs.
#
# A check run POSTed through the Checks API with the Actions token coalesces
# into whichever Actions suite was created first on the head (#1215). On
# nathanjohnpayne/fiveacross#1953, head ab17bfa2, 2026-10-20, that suite was
# the repo-lint-local push run, so the Codex P1 gate's in-flight lease (check
# run "Codex P1 unresolved threads", conclusion null, titled "Codex feedback
# gate (leased re-evaluation)") carried workflowPath repo_lint_local.yml and
# gate (a) failed with "repo-lint-local/Codex P1 unresolved threads=" on a
# head where the annex itself was green. The fixtures enter as raw GraphQL
# union nodes, pass through the script's own projection (where `lineage` is
# derived from externalId) and then through the extracted annex scan, so a
# drift in either half fails here rather than in a copy.
if [ "$G1193_EXTRACTION_OK" -eq 1 ] && [ "$ANNEX_EXTRACTION_OK" -eq 1 ]; then
  G2563_SUITE='"checkSuite":{"app":{"databaseId":15368},"workflowRun":{"databaseId":39480653125,"workflow":{"name":"repo-lint-local","resourcePath":"/o/r/actions/workflows/repo_lint_local.yml"}}}'
  # The annex's own job: Actions stamps a UUID externalId on it.
  G2563_ANNEX_OK='{"__typename":"CheckRun","databaseId":118828000001,"name":"repo-lint-local","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-10-20T19:05:00Z","completedAt":"2026-10-20T19:09:00Z","externalId":"7a3f9c2e-4b1d-4e8a-9c6f-2d5e8b1a0c4f","isRequired":false,'"$G2563_SUITE"'}'
  G2563_ANNEX_BAD='{"__typename":"CheckRun","databaseId":118828000002,"name":"repo-lint-local","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-10-20T19:05:00Z","completedAt":"2026-10-20T19:09:00Z","externalId":"7a3f9c2e-4b1d-4e8a-9c6f-2d5e8b1a0c4f","isRequired":false,'"$G2563_SUITE"'}'
  # The Codex P1 gate's leases: Checks-API POSTs with an empty externalId,
  # filed by GitHub into the annex run's suite. One in flight, one completed.
  G2563_LEASE_LIVE='{"__typename":"CheckRun","databaseId":118834614032,"name":"Codex P1 unresolved threads","status":"IN_PROGRESS","conclusion":null,"startedAt":"2026-10-20T19:20:09Z","completedAt":null,"externalId":"","isRequired":true,'"$G2563_SUITE"'}'
  G2563_LEASE_DONE='{"__typename":"CheckRun","databaseId":118832817469,"name":"Codex P1 unresolved threads","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-10-20T19:16:00Z","completedAt":"2026-10-20T19:16:31Z","externalId":"","isRequired":true,'"$G2563_SUITE"'}'

  # nodes_json -> projected rollup, exactly as the script builds it
  g2563_rollup() { printf '%s' "$1" | jq -c -f "$G1193_DIR/proj.jq"; }

  G2563_FIVEACROSS=$(g2563_rollup "[$G2563_ANNEX_OK,$G2563_LEASE_LIVE,$G2563_LEASE_DONE]")
  GOT=$(annex_workflow_bad "$G2563_FIVEACROSS" "repo_lint_local.yml" | jq -c '[.[].label]')
  if [ "$GOT" = '[]' ]; then
    pass "#2563: an in-flight Codex P1 lease filed under the annex suite is not read as a non-passing annex check (the fiveacross#1953 false red)"
  else
    fail "#2563: the annex scan still judges Checks-API runs filed under its suite, got $GOT"
  fi
  GOT=$(annex_workflow_matches "$G2563_FIVEACROSS" "repo_lint_local.yml" | jq -c '[.[] | "\(.name):\(.lineage)"]')
  if [ "$GOT" = '["repo-lint-local:native"]' ]; then
    pass "#2563: the scan admits exactly the annex's job-native run and nothing else from its suite"
  else
    fail "#2563: expected only the native annex run to be admitted, got $GOT"
  fi

  # The filter must not go blind: the annex's own red job still blocks, and
  # it is the job that gets named, not the lease beside it.
  GOT=$(annex_workflow_bad "$(g2563_rollup "[$G2563_ANNEX_BAD,$G2563_LEASE_LIVE]")" "repo_lint_local.yml" | jq -c '[.[] | "\(.workflow)/\(.label)=\(.result)"]')
  if [ "$GOT" = '["repo-lint-local/repo-lint-local=FAILURE"]' ]; then
    pass "#2563: a red annex job is still caught, and it is the job that is named, not the lease beside it"
  else
    fail "#2563: expected only the annex job failure, got $GOT"
  fi

  # A suite holding only API-POSTed runs has no annex report in it: zero
  # matches, so the unfiltered branch holds PENDING on the annex instead of
  # judging a foreign run under the annex's name.
  GOT=$(annex_workflow_bad_or_pending "$(g2563_rollup "[$G2563_LEASE_LIVE]")" "repo_lint_local.yml" "true" | jq -c '[.[] | "\(.label)=\(.result)"]')
  if [ "$GOT" = '["(not yet reported)=PENDING"]' ]; then
    pass "#2563: a lease-only annex suite reads as the annex not having reported, so an unfiltered annex is held, not judged on the lease"
  else
    fail "#2563: expected the not-yet-reported PENDING hold for a lease-only suite, got $GOT"
  fi

  # Revert net. Strip the lineage filter from the extracted job program and
  # rerun the fiveacross rollup: the lease must come back, proving the fixture
  # discriminates and the filter is what removes it. If the strip changes
  # nothing, the filter's text moved and this guard is inert.
  sed 's/| select((\.lineage \/\/ "") != "api")//' "$ANNEX_JQ_DIR/jobs.jq" > "$ANNEX_JQ_DIR/jobs-reverted.jq"
  if cmp -s "$ANNEX_JQ_DIR/jobs.jq" "$ANNEX_JQ_DIR/jobs-reverted.jq"; then
    fail "#2563: the lineage filter text was not found in the extracted job program, so the revert net is inert"
  else
    GOT=$(printf '%s' "$G2563_FIVEACROSS" | jq -c --arg workflow_path repo_lint_local.yml -f "$ANNEX_JQ_DIR/suite.jq" | jq -c -f "$ANNEX_JQ_DIR/jobs-reverted.jq" | jq -c -f "$ANNEX_JQ_DIR/bad.jq" | jq -c '[.[].label]')
    if [ "$GOT" = '["Codex P1 unresolved threads"]' ]; then
      pass "#2563: with the lineage filter stripped the lease is judged again, so the fixture would catch a revert"
    else
      fail "#2563: the reverted program did not reproduce the lease false red (expected [\"Codex P1 unresolved threads\"]), got $GOT: the fixture does not discriminate"
    fi
  fi
  if grep -qF 'select((.lineage // "") != "api")' "$ANNEX_JQ_DIR/jobs.jq" && ! grep -qF '== "native"' "$ANNEX_JQ_DIR/jobs.jq"; then
    pass "#2563: the job filter excludes lineage \"api\" rather than requiring \"native\", so an unclassified entry degrades to the pre-#2563 scan, not to a blind one"
  else
    fail "#2563: the job filter is not the fail-closed != \"api\" form"
  fi
else
  echo "SKIP: #2563 annex lineage fixtures (extraction failed above)"; SKIP=$((SKIP + 1))
fi

# ── #2563: the FAIL line counts what it lists.
#
# BAD_CHECKS keeps one winner per surface and, for the guarded contexts, per
# lineage, so a required context red on both its job-native and Checks-API
# lineages stands there twice and prints as one line. The count used to be
# taken from the entries ("3 non-passing check(s)") over a list of two.
cat > "$ANNEX_JQ_DIR/summary.awk" <<'AWK'
BEGIN { start = "BAD_SUMMARY_LINES=$(echo \"$BAD_CHECKS\" | jq -c '"; stop = "')" }
$0 == start { started = 1; next }
started { if ($0 == stop) { exit } print }
AWK
awk -f "$ANNEX_JQ_DIR/summary.awk" "$SCRIPT" > "$ANNEX_JQ_DIR/summary.jq"
if [ ! -s "$ANNEX_JQ_DIR/summary.jq" ] || ! printf '[]' | jq -f "$ANNEX_JQ_DIR/summary.jq" >/dev/null 2>&1; then
  fail "#2563: could not extract a compiling BAD_SUMMARY_LINES program from $SCRIPT (anchor moved?)"
else
  G2563_TWO_LINEAGES='[{"label":"Codex P1 unresolved threads","workflow":"Codex P1 Gate","result":"FAILURE","kind":"CheckRun","lineage":"native"},{"label":"Codex P1 unresolved threads","workflow":"Codex P1 Gate","result":"FAILURE","kind":"CheckRun","lineage":"api"},{"label":"lint","workflow":"repo-lint","result":"FAILURE","kind":"StatusContext","lineage":""}]'
  GOT=$(printf '%s' "$G2563_TWO_LINEAGES" | jq -c -f "$ANNEX_JQ_DIR/summary.jq")
  if [ "$GOT" = '["Codex P1 Gate/Codex P1 unresolved threads=FAILURE","repo-lint/lint (commit status)=FAILURE"]' ]; then
    pass "#2563: two lineages of one red context print once, the #1193 commit-status annotation is kept, and that list is what gets counted"
  else
    fail "#2563: unexpected summary lines, got $GOT"
  fi
  if grep -qF "BAD_COUNT=\$(echo \"\$BAD_SUMMARY_LINES\" | jq 'length')" "$SCRIPT" && ! grep -qF "BAD_COUNT=\$(echo \"\$BAD_CHECKS\" | jq" "$SCRIPT"; then
    pass "#2563: BAD_COUNT is the length of the deduplicated printed list, not of BAD_CHECKS"
  else
    fail "#2563: BAD_COUNT is not taken from BAD_SUMMARY_LINES, so the FAIL line can announce more checks than it lists"
  fi
fi
rm -rf "$ANNEX_JQ_DIR"

rm -rf "$G1193_DIR"
trap - EXIT

echo ""
echo "test_codex_review_check_required_checks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

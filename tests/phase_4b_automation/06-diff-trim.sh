# shellcheck shell=bash
# tests/phase_4b_automation/06-diff-trim.sh: part 6 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 3305-4096 follow; concatenated bodies equal the unsplit suite (#3032) ---
# Trim-asserting fakes: fail loudly if the bulk section reached the CLI, if
# the code section was lost, if the in-diff placeholder is missing (codex),
# or if no argument (the PROMPT) discloses the omitted path. These prove the
# reviewer is told an omitted file was CHANGED, not led to call it missing
# (the #629 false-positive P1 an undisclosed manual trim produced).
cat > "$BIN/fake-codex-trim-assert" <<'SH'
#!/usr/bin/env bash
stdin="$(cat)"
case "$stdin" in *BULK-MARKER-*) echo TRIM-FAILED-BULK-PRESENT >&2; exit 8 ;; esac
case "$stdin" in *'const x = 1;'*) : ;; *) echo TRIM-LOST-CODE >&2; exit 8 ;; esac
case "$stdin" in *'[phase-4b diff-budget: data/bulk.jsonl omitted'*) : ;; *) echo TRIM-NO-PLACEHOLDER >&2; exit 8 ;; esac
disclosed=false
for arg in "$@"; do
  case "$arg" in *'report these files as missing'*'data/bulk.jsonl'*) disclosed=true ;; esac
done
[ "$disclosed" = true ] || { echo PROMPT-NO-DISCLOSURE >&2; exit 8; }
printf '%s' '{"verdict":"APPROVED","summary":"looks good","findings":[]}'
SH
chmod +x "$BIN/fake-codex-trim-assert"
cat > "$BIN/fake-claude-trim-assert" <<'SH'
#!/usr/bin/env bash
stdin="$(cat)"
case "$stdin" in *BULK-MARKER-*) echo TRIM-FAILED-BULK-PRESENT >&2; exit 8 ;; esac
case "$stdin" in *'const x = 1;'*) : ;; *) echo TRIM-LOST-CODE >&2; exit 8 ;; esac
disclosed=false
for arg in "$@"; do
  case "$arg" in *'report these files as missing'*'data/bulk.jsonl'*) disclosed=true ;; esac
done
[ "$disclosed" = true ] || { echo PROMPT-NO-DISCLOSURE >&2; exit 8; }
jq -n --arg r '{"verdict":"APPROVED","summary":"ok","findings":[]}' '{type:"result",subtype:"success",result:$r,session_id:"t"}'
SH
chmod +x "$BIN/fake-claude-trim-assert"

set +e
out="$(P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CODEX_BIN="$BIN/fake-codex-trim-assert" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$HUGE_DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter trims an over-budget allowlisted diff and discloses omissions in the prompt"
else fail "codex adapter oversized-diff trim (rc=$rc, out=$out)"; fi

set +e
out="$(P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CLAUDE_BIN="$BIN/fake-claude-trim-assert" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$HUGE_DIFF" 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter trims an over-budget allowlisted diff and discloses omissions in the prompt"
else fail "claude adapter oversized-diff trim (rc=$rc, out=$out)"; fi

# Without an allowlist entry the SAME over-budget diff must fail closed to
# the manual handoff, never silently omit (#636 Codex P1) — and an
# oversized CODE section is never omission-eligible regardless of budget.
set +e
P4B_DIFF_MAX_BYTES=2000 CODEX_BIN="$BIN/fake-codex-approve" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$HUGE_DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter fails closed (exit 4) on an over-budget diff with no omission allowlist" \
  || fail "codex adapter no-allowlist over-budget should exit 4 (got $rc)"

HUGE_CODE_DIFF="$WORK/huge-code.diff"
{
  printf 'diff --git a/x.js b/x.js\n+const x = 1;\n'
  printf 'diff --git a/src/big-refactor.sh b/src/big-refactor.sh\n'
  awk 'BEGIN { for (i = 0; i < 500; i++) printf "+CODE-CHANGE-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$HUGE_CODE_DIFF"
set +e
P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CODEX_BIN="$BIN/fake-codex-approve" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$HUGE_CODE_DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter fails closed (exit 4) rather than omit an oversized non-allowlisted code section" \
  || fail "codex adapter code-section omission should exit 4 (got $rc)"

set +e
P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CLAUDE_BIN="$BIN/fake-claude-approve-usage" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$HUGE_CODE_DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter fails closed (exit 4) rather than omit an oversized non-allowlisted code section" \
  || fail "claude adapter code-section omission should exit 4 (got $rc)"

set +e
P4B_DIFF_MAX_BYTES=200 P4B_DIFF_OMIT_GLOBS='data/*' CODEX_BIN="$BIN/fake-codex-approve" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$HUGE_ONLY_DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter fails closed (exit 4) when nothing reviewable survives the budget" \
  || fail "codex adapter untrimmable diff should exit 4 (got $rc)"

set +e
P4B_DIFF_MAX_BYTES=200 P4B_DIFF_OMIT_GLOBS='data/*' CLAUDE_BIN="$BIN/fake-claude-approve-usage" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$HUGE_ONLY_DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter fails closed (exit 4) when nothing reviewable survives the budget" \
  || fail "claude adapter untrimmable diff should exit 4 (got $rc)"

# #668 provenance: an over-budget diff that ALSO touches
# .github/review-policy.yml must exit 4 (manual fallback) instead of
# trusting the checkout's allowlist — the adapters inherit the mechanical
# guard from p4b_trim_review_diff.
HUGE_POLICY_DIFF="$WORK/huge-policy.diff"
{
  printf 'diff --git a/.github/review-policy.yml b/.github/review-policy.yml\n'
  printf '+  diff_omit_globs:\n+    - "src/*"\n'
  cat "$HUGE_DIFF"
} > "$HUGE_POLICY_DIFF"
set +e
errout="$(P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CODEX_BIN="$BIN/fake-codex-approve" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$HUGE_POLICY_DIFF" 2>&1 >/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && printf '%s' "$errout" | grep -q 'review-policy.yml'; then
  pass "codex adapter refuses omission on a policy-touching over-budget diff (exit 4, cause named) (#668)"
else fail "codex adapter policy-touching diff should exit 4 naming the policy file (rc=$rc, err=$errout)"; fi

set +e
errout="$(P4B_DIFF_MAX_BYTES=2000 P4B_DIFF_OMIT_GLOBS='data/*' CLAUDE_BIN="$BIN/fake-claude-approve-usage" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$HUGE_POLICY_DIFF" 2>&1 >/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && printf '%s' "$errout" | grep -q 'review-policy.yml'; then
  pass "claude adapter refuses omission on a policy-touching over-budget diff (exit 4, cause named) (#668)"
else fail "claude adapter policy-touching diff should exit 4 naming the policy file (rc=$rc, err=$errout)"; fi

# CLI stderr must reach the failure message (#635: every nonzero rc used to
# be reported as a plan-login problem; a context-overflow rc=1 read as an
# auth error while the CLI's real complaint was discarded).
mk_fake fake-codex-stderr-fail \
  "echo 'stream error: request exceeds the model context window' >&2
exit 1"
mk_fake fake-claude-stderr-fail \
  "echo 'API Error: 529 overloaded_error upstream' >&2
exit 1"

set +e
errout="$(CODEX_BIN="$BIN/fake-codex-stderr-fail" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF" 2>&1 >/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && printf '%s' "$errout" | grep -q 'exceeds the model context window'; then
  pass "codex adapter surfaces the CLI stderr tail on failure"
else fail "codex adapter stderr surfacing (rc=$rc, err=$errout)"; fi

set +e
errout="$(CLAUDE_BIN="$BIN/fake-claude-stderr-fail" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF" 2>&1 >/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] && printf '%s' "$errout" | grep -q '529 overloaded_error'; then
  pass "claude adapter surfaces the CLI stderr tail on failure"
else fail "claude adapter stderr surfacing (rc=$rc, err=$errout)"; fi

# ===========================================================================
echo "adapters — plan-only billing (child env allowlist before the CLI runs)"
# ===========================================================================
# If the adapter forwarded OPENAI_API_KEY/CODEX_API_KEY the fake exits 7
# and the adapter reports rc 4; a clean APPROVED proves the keys were excluded.
set +e
out="$(OPENAI_API_KEY=sk-should-scrub CODEX_API_KEY=sk-should-scrub \
  CODEX_BIN="$BIN/fake-codex-keyleak" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter excludes OPENAI_API_KEY/CODEX_API_KEY (plan-only billing)"
else fail "codex adapter leaked an API key to the CLI (rc=$rc, out=$out)"; fi

set +e
out="$(ANTHROPIC_API_KEY=sk-should-scrub ANTHROPIC_AUTH_TOKEN=tok-should-scrub \
  CLAUDE_BIN="$BIN/fake-claude-keyleak" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter excludes ANTHROPIC_API_KEY/ANTHROPIC_AUTH_TOKEN (plan-only billing)"
else fail "claude adapter leaked an API key to the CLI (rc=$rc, out=$out)"; fi

set +e
out="$(P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_OAUTH_PLAN" CLAUDE_BIN="$BIN/fake-claude-approve-usage" \
  bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter accepts first-party Claude Code OAuth token auth"
else fail "claude adapter should accept oauth_token first-party auth (rc=$rc, out=$out)"; fi

set +e
P4B_CODEX_AUTH_FILE="$CODEX_AUTH_API" CODEX_BIN="$BIN/fake-codex-approve" \
  bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter rejects persisted API-key auth mode" \
  || fail "codex adapter should reject API-key auth mode with exit 4 (got $rc)"

set +e
P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_API" CLAUDE_BIN="$BIN/fake-claude-approve-usage" \
  bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter rejects persisted API-key auth mode" \
  || fail "claude adapter should reject API-key auth mode with exit 4 (got $rc)"

# Reviewer CLIs may reason over hostile diffs, so they must not inherit
# GitHub write/read tokens. The parent orchestrator keeps PATs for the
# later gh-as-reviewer.sh write; the child CLI gets none of them.
set +e
out="$(GH_TOKEN=ghp-reviewer GITHUB_TOKEN=ghp-actions GH_ENTERPRISE_TOKEN=ghp-ent \
  GITHUB_ENTERPRISE_TOKEN=ghp-ent2 OP_PREFLIGHT_REVIEWER_PAT=ghp-reviewer OP_PREFLIGHT_AUTHOR_PAT=ghp-author \
  CODEX_BIN="$BIN/fake-codex-gh-token-leak" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter excludes GitHub token env before reviewer CLI"
else fail "codex adapter leaked a GitHub token to the CLI (rc=$rc, out=$out)"; fi

set +e
out="$(GH_TOKEN=ghp-reviewer GITHUB_TOKEN=ghp-actions GH_ENTERPRISE_TOKEN=ghp-ent \
  GITHUB_ENTERPRISE_TOKEN=ghp-ent2 OP_PREFLIGHT_REVIEWER_PAT=ghp-reviewer OP_PREFLIGHT_AUTHOR_PAT=ghp-author \
  CLAUDE_BIN="$BIN/fake-claude-gh-token-leak" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter excludes GitHub token env before reviewer CLI"
else fail "claude adapter leaked a GitHub token to the CLI (rc=$rc, out=$out)"; fi

set +e
out="$(GOOGLE_APPLICATION_CREDENTIALS=/tmp/adc.json CF_API_TOKEN=cf-token CLOUDFLARE_API_TOKEN=cf-token2 \
  OP_PREFLIGHT_ADC_TMPFILE=/tmp/adc OP_PREFLIGHT_FIREBASE_SA_TMPFILE=/tmp/firebase SSH_AUTH_SOCK=/tmp/ssh.sock \
  AWS_ACCESS_KEY_ID=aws-key AZURE_CLIENT_SECRET=azure-secret FIREBASE_TOKEN=firebase-token \
  CODEX_BIN="$BIN/fake-codex-secret-leak" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter allowlists child env and strips deploy/cloud credentials"
else fail "codex adapter leaked deploy/cloud credential env to CLI (rc=$rc, out=$out)"; fi

set +e
out="$(GOOGLE_APPLICATION_CREDENTIALS=/tmp/adc.json CF_API_TOKEN=cf-token CLOUDFLARE_API_TOKEN=cf-token2 \
  OP_PREFLIGHT_ADC_TMPFILE=/tmp/adc OP_PREFLIGHT_FIREBASE_SA_TMPFILE=/tmp/firebase SSH_AUTH_SOCK=/tmp/ssh.sock \
  AWS_ACCESS_KEY_ID=aws-key AZURE_CLIENT_SECRET=azure-secret FIREBASE_TOKEN=firebase-token \
  CLAUDE_CODE_OAUTH_TOKEN=oauth-ok CLAUDE_BIN="$BIN/fake-claude-secret-leak" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter allowlists child env and strips deploy/cloud credentials"
else fail "claude adapter leaked deploy/cloud credential env to CLI (rc=$rc, out=$out)"; fi

# #696 finding 1: the --version probe must also run under SAFE_ENV. With the
# tokens set in the parent env, a probe that skipped the scrub would let the
# fake see them and append to the leak file. Assert the file stays empty AND
# the review still produces a verdict.
VPROBE_LEAK="$WORK/version-probe-leak-codex"; : > "$VPROBE_LEAK"
set +e
out="$(GH_TOKEN=ghp-reviewer OP_PREFLIGHT_REVIEWER_PAT=ghp-reviewer OP_PREFLIGHT_AUTHOR_PAT=ghp-author \
  OPENAI_API_KEY=sk-live-openai CODEX_API_KEY=codex-key P4B_VERSION_PROBE_LEAK="$VPROBE_LEAK" \
  CODEX_BIN="$BIN/fake-codex-version-probe-leak" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] && [ ! -s "$VPROBE_LEAK" ]; then
  pass "codex adapter runs the --version probe through SAFE_ENV (no token leak, #696)"
else fail "codex --version probe leaked env (rc=$rc, leak='$(cat "$VPROBE_LEAK")', out=$out)"; fi

VPROBE_LEAK_CL="$WORK/version-probe-leak-claude"; : > "$VPROBE_LEAK_CL"
set +e
out="$(GH_TOKEN=ghp-reviewer OP_PREFLIGHT_REVIEWER_PAT=ghp-reviewer OP_PREFLIGHT_AUTHOR_PAT=ghp-author \
  ANTHROPIC_API_KEY=sk-ant ANTHROPIC_AUTH_TOKEN=ant-tok P4B_VERSION_PROBE_LEAK="$VPROBE_LEAK_CL" \
  CLAUDE_BIN="$BIN/fake-claude-version-probe-leak" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] && [ ! -s "$VPROBE_LEAK_CL" ]; then
  pass "claude adapter runs the --version probe through SAFE_ENV (no token leak, #696)"
else fail "claude --version probe leaked env (rc=$rc, leak='$(cat "$VPROBE_LEAK_CL")', out=$out)"; fi

set +e
out="$(P4B_CODEX_SANDBOX=danger-full-access CODEX_BIN="$BIN/fake-codex-sandbox" \
  bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter pins sandbox to read-only despite env override"
else fail "codex adapter honored unsafe sandbox override (rc=$rc, out=$out)"; fi

set +e
out="$(P4B_CLAUDE_PERMISSION_MODE=bypassPermissions P4B_CLAUDE_ALLOWED_TOOLS='Write,Bash(rm *)' \
  CLAUDE_BIN="$BIN/fake-claude-readonly" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "claude adapter disables tools and pins permission mode despite env override"
else fail "claude adapter honored unsafe permission/tool override (rc=$rc, out=$out)"; fi

set +e
out="$(CODEX_BIN="$BIN/fake-codex-isolated" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter uses isolated HOME/CODEX_HOME outside review root"
else fail "codex adapter did not isolate HOME/CODEX_HOME from review root (rc=$rc, out=$out)"; fi

# Bounded execution: hung auth/network/model calls fail closed to manual
# handoff instead of wedging the Phase 4b path.
set +e
P4B_REVIEW_CLI_TIMEOUT_SECONDS=1 CODEX_BIN="$BIN/fake-codex-sleep" \
  bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter times out hung CLI with exit 4" \
  || fail "codex adapter sleep should timeout with exit 4 (got $rc)"

set +e
P4B_REVIEW_CLI_TIMEOUT_SECONDS=1 CLAUDE_BIN="$BIN/fake-claude-sleep" \
  bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter times out hung CLI with exit 4" \
  || fail "claude adapter sleep should timeout with exit 4 (got $rc)"

# ===========================================================================
echo "orchestrator — entry decision + dispatch (dry-run, offline)"
# ===========================================================================
# (#1143) Every orchestrator case below reads the PR body, so the fake `gh`
# has to be reachable from all of them — not just the non-dry-run cases that
# already prefixed PATH by hand. $BIN holds only the fakes this suite injects
# (`gh` plus `fake-*` shims), so prepending it shadows nothing else.
export PATH="$BIN:$PATH"
# automation disabled → exit 5
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.skipped')" = "true" ]; then
  pass "automation disabled → exit 5, skipped"
else fail "disabled path (rc=$rc, out=$out)"; fi

PREFLIGHT_TRAP_DIR="$WORK/preflight-trap"
mkdir -p "$PREFLIGHT_TRAP_DIR"
cat > "$PREFLIGHT_TRAP_DIR/op-preflight-codex.env" <<EOF
OP_PREFLIGHT_CREATED_AT_EPOCH='$(date +%s)'
echo PREFLIGHT_SHOULD_NOT_SOURCE >&2
exit 97
EOF
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" OP_PREFLIGHT_CACHE_DIR="$PREFLIGHT_TRAP_DIR" MERGEPATH_AGENT=codex bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.skipped')" = "true" ]; then
  pass "automation disabled does not source reviewer preflight"
else fail "disabled path sourced preflight or failed unexpectedly (rc=$rc, out=$out)"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" PATH="$NO_JQ_DIR:$PATH" bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.skipped')" = "true" ]; then
  pass "automation disabled → exit 5 even when jq is unavailable"
else fail "disabled path without jq (rc=$rc, out=$out)"; fi

# (#1143) node is a hard dependency ONLY from the enabled path inward. The
# disabled path is what every consumer runs, and it must stay dependency-free —
# if the probe ever drifts above the disabled/mode gates, this fails.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" PATH="$NO_NODE_DIR:$PATH" bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.skipped')" = "true" ]; then
  pass "#1143: automation disabled → exit 5 even when node is unavailable"
else fail "#1143: disabled path must not require node (rc=$rc, out=$out)"; fi

# (#1143) On the ENABLED path node is required, and the failure must NAME it.
# Before the explicit probe this surfaced as a parser error from three frames
# deeper, on a host that satisfied every documented prerequisite.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" PATH="$NO_NODE_DIR:$PATH" \
  bash "$ORCH" 1150 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>&1)"; rc=$?
set -e
case "$out" in
  *"node is required"*)
    if [ "$rc" = 3 ]; then
      pass "#1143: an unrunnable node fails closed on the enabled path and names the dependency"
    else
      fail "#1143: node check named the dependency but exited $rc (expected 3): $out"
    fi ;;
  *) fail "#1143: missing node did not produce the named dependency error (rc=$rc): $out" ;;
esac

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" bash "$ORCH" 123 --repo $'o/r\nextra' 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && printf '%s' "$out" | jq -e '.repo == "o/r\nextra"' >/dev/null; then
  pass "automation disabled JSON escapes control characters"
else fail "disabled path JSON escaping (rc=$rc, out=$out)"; fi

# #1046: the disabled-path skip JSON names its source as "config" so a
# forced run (below) is distinguishable from an ordinary configured skip.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.enabled_via')" = "config" ]; then
  pass "#1046: an ordinary configured-disabled skip reports enabled_via=config"
else fail "#1046: disabled-skip enabled_via (rc=$rc, out=$out)"; fi

# #1046: --force-enabled runs the automation on a single PR even though
# phase_4b_automation.enabled is false in the policy file — no repo-wide
# config edit required. Mirrors the existing "Direction A" dry-run success
# case below, but starting from POLICY_OFF instead of POLICY_ON.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" CODEX_BIN="$BIN/fake-codex-approve" \
  bash "$ORCH" 123 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run --force-enabled 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.automation_enabled')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.enabled_via')" = "override" ]; then
  pass "#1046: --force-enabled runs automation on a disabled repo, enabled_via=override"
else fail "#1046: --force-enabled dry-run (rc=$rc): $out"; fi

# #1046: P4B_FORCE_ENABLED=1 is the env-var equivalent of --force-enabled.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF" CODEX_BIN="$BIN/fake-codex-approve" \
  P4B_FORCE_ENABLED=1 \
  bash "$ORCH" 123 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.enabled_via')" = "override" ]; then
  pass "#1046: P4B_FORCE_ENABLED=1 is equivalent to --force-enabled"
else fail "#1046: P4B_FORCE_ENABLED=1 dry-run (rc=$rc): $out"; fi

# #1046: the override touches ONLY `enabled` — a repo whose `mode` is not
# `local` still defers to the manual handoff, force-enabled or not. Without
# this, --force-enabled would be a back door around the mode gate too.
POLICY_OFF_NONLOCAL_MODE="$WORK/policy-off-nonlocal-mode.yml"
cat > "$POLICY_OFF_NONLOCAL_MODE" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: false
  mode: cloud
YAML
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OFF_NONLOCAL_MODE" \
  bash "$ORCH" 123 --repo o/r --force-enabled 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] \
   && [ "$(printf '%s' "$out" | jq -r '.reason')" = "mode-not-local" ] \
   && [ "$(printf '%s' "$out" | jq -r '.automation_enabled')" = "true" ] \
   && [ "$(printf '%s' "$out" | jq -r '.enabled_via')" = "override" ]; then
  pass "#1046: --force-enabled overrides ONLY enabled; a non-local mode still defers to the manual handoff"
else fail "#1046: force-enabled + non-local mode (rc=$rc): $out"; fi

# #2913: the entry switches come from the parsed policy. A flow-mapping block
# is read (the legacy awk reader saw no `enabled` in it and deferred as
# automation-disabled); an unparseable policy refuses instead of reading every
# field as unset.
POLICY_FLOW_2913="$WORK/policy-flow-2913.yml"
printf '%s\n' 'available_reviewers: [nathanpayne-claude, nathanpayne-codex]' \
  'phase_4b_automation: {"enabled": true, mode: cloud}' >"$POLICY_FLOW_2913"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_FLOW_2913" bash "$ORCH" 123 --repo o/r 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 5 ] \
   && [ "$(printf '%s' "$out" | jq -r '.reason')" = "mode-not-local" ] \
   && [ "$(printf '%s' "$out" | jq -r '.enabled_via')" = "config" ]; then
  pass "#2913: a flow-mapping phase_4b_automation block supplies enabled and mode"
else fail "#2913: flow-mapping automation block (rc=$rc): $out"; fi
POLICY_BROKEN_2913="$WORK/policy-broken-2913.yml"
printf 'phase_4b_automation:\n  enabled: [unclosed\n' >"$POLICY_BROKEN_2913"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_BROKEN_2913" bash "$ORCH" 123 --repo o/r --force-enabled 2>"$WORK/err-2913")"; rc=$?
set -e
if [ "$rc" = 5 ] && [ "$(printf '%s' "$out" | jq -r '.reason')" = "policy-unreadable" ] \
   && [ "$(printf '%s' "$out" | jq -r '.automation_enabled')" = "false" ] \
   && grep -q 'phase_4b_automation.enabled could not be read' "$WORK/err-2913"; then
  pass "#2913: an unparseable policy defers as policy-unreadable, not automation-disabled, and --force-enabled does not override it"
else fail "#2913: unparseable automation policy (rc=$rc): $out $(cat "$WORK/err-2913")"; fi

# Undispositioned feedback is a distinct no-dispatch hold, not a manual
# fallback and not a completed review round.
FEEDBACK_BLOCK_STUB="$WORK/feedback-accounting-block.sh"
cat >"$FEEDBACK_BLOCK_STUB" <<'EOF'
#!/bin/sh
printf '%s\n' '{"status":"unaccounted","posted":3,"accounted":2}'
exit 1
EOF
chmod +x "$FEEDBACK_BLOCK_STUB"
ADAPTER_RAN="$WORK/feedback-block-adapter.log"
FEEDBACK_ADAPTER_PROBE="$WORK/feedback-block-adapter.sh"
cat >"$FEEDBACK_ADAPTER_PROBE" <<EOF
#!/bin/sh
printf 'ran\n' >>"$ADAPTER_RAN"
exit 0
EOF
chmod +x "$FEEDBACK_ADAPTER_PROBE"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$FEEDBACK_BLOCK_STUB" \
  CODEX_BIN="$FEEDBACK_ADAPTER_PROBE" \
  bash "$ORCH" 122 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>&1)"; rc=$?
set -e
if [ "$rc" = 7 ] \
   && printf '%s' "$out" | grep -q 'review feedback is unaccounted' \
   && [ ! -e "$ADAPTER_RAN" ]; then
  pass "feedback accounting miss → exit 7 before Phase 4b adapter dispatch"
else fail "feedback accounting pre-dispatch gate (rc=$rc, out=$out)"; fi

set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$FEEDBACK_BLOCK_STUB" \
  P4B_ADAPTER_DIR="$WORK/no-adapters" \
  bash "$ORCH" 122 --repo o/r --author claude --reviewer nathanpayne-codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>&1)"; rc=$?
set -e
if [ "$rc" = 7 ] \
   && printf '%s' "$out" | grep -q 'review feedback is unaccounted' \
   && ! printf '%s' "$out" | grep -q 'fell_back_to_manual'; then
  pass "early adapter fallback propagates feedback hold as exit 7 without manual handoff"
else fail "early fallback feedback hold propagation (rc=$rc, out=$out)"; fi

# Direction A: author=claude → reviewer codex → APPROVED → exit 0
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
  bash "$ORCH" 123 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.reviewer_identity')" = "nathanpayne-codex" ] \
   && [ "$(printf '%s' "$out" | jq -r '.direction')" = "claude->codex" ] \
   && [ "$(printf '%s' "$out" | jq -r '.review_posted')" = "false" ]; then
  pass "Direction A (claude→codex) dry-run APPROVED → exit 0, would post as nathanpayne-codex"
else fail "Direction A (rc=$rc): $out"; fi

# Direction B: author=codex → reviewer claude → CHANGES_REQUESTED → exit 1
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CLAUDE_BIN="$BIN/fake-claude-changes" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 124 --repo o/r --author codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 1 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "CHANGES_REQUESTED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.direction')" = "codex->claude" ] \
   && [ "$(printf '%s' "$out" | jq -r '.findings_count')" = "1" ]; then
  pass "Direction B (codex→claude) dry-run CHANGES_REQUESTED → exit 1"
else fail "Direction B (rc=$rc): $out"; fi

# The documented offline preview accepts a display SHA and cannot post.
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CLAUDE_BIN="$BIN/fake-claude-approve-p2-usage" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 127 --repo o/r --author codex --head deadbeef --diff-file "$DIFF" --dry-run --offline-diff 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.dry_run == true and .validated_verdict.review_input == null' >/dev/null; then
  pass "offline explicit-diff preview has no postable binding"
else fail "offline explicit-diff preview (rc=$rc): $out"; fi
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" bash "$ORCH" 127 --repo o/r --head deadbeef --diff-file "$DIFF" --offline-diff 2>/dev/null)"; rc=$?
set -e
[ "$rc" = 3 ] && pass "offline input cannot enter a real review path" || fail "offline mode accepted without dry-run (rc=$rc)"

# #1186: a dry run makes the complete validated verdict available to the
# caller before any publication path. The fixture includes a finding and full
# normalized usage so a count/scalar-only summary cannot pass this assertion.
expected_verdict="$(CLAUDE_BIN="$BIN/fake-claude-approve-p2-usage" \
  bash "$AD_CLAUDE" --pr 127 --repo o/r --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF")"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CLAUDE_BIN="$BIN/fake-claude-approve-p2-usage" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 127 --repo o/r --author codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && printf '%s' "$out" | jq -e --argjson expected "$expected_verdict" \
     '.dry_run == true and (.validated_verdict | del(.review_input)) == ($expected | del(.review_input)) and (.validated_verdict.review_input.head_sha == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")' >/dev/null; then
  pass "#1186: dry-run final JSON preserves the complete validated verdict"
else fail "#1186: dry-run validated verdict (rc=$rc): $out"; fi

# Fail-closed: adapter returns junk → orchestrator falls back, exit 4, never APPROVED
HANDOFF_LOG="$WORK/handoff-junk.log"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-junk" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  bash "$ORCH" 125 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ] \
   && [ "$(cat "$HANDOFF_LOG")" = "nathanpayne-codex o/r#125" ]; then
  pass "junk adapter verdict → fail closed to manual handoff for target repo, no auto-approve"
else fail "fail-closed path (rc=$rc): $out"; fi

HANDOFF_LOG="$WORK/handoff-claude.log"
set +e
out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CLAUDE_BIN="$BIN/fake-claude-junk" \
  P4B_HANDOFF="$BIN/fake-handoff" P4B_HANDOFF_LOG="$HANDOFF_LOG" \
  P4B_FAKE_PR_BODY_AGENT=codex bash "$ORCH" 126 --repo o/r --author codex --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>/dev/null)"; rc=$?
set -e
if [ "$rc" = 4 ] \
   && [ "$(printf '%s' "$out" | jq -r '.fell_back_to_manual')" = "true" ] \
   && [ "$(cat "$HANDOFF_LOG")" = "nathanpayne-claude o/r#126" ]; then
  pass "manual fallback handoff targets the selected Claude reviewer for codex-authored PRs"
else fail "claude fallback target (rc=$rc): $out"; fi

# #2338: the renderer may observe a review starting after adapter failure.
# Preserve its hold through the caller; no manual fallback is authoritative.
mk_fake fake-handoff-active \
  "echo 'Codex review in flight on HEAD; rerun after it reports' >&2
exit 5"
for author in claude codex; do
  set +e
  out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
    CODEX_BIN="$BIN/fake-codex-junk" CLAUDE_BIN="$BIN/fake-claude-junk" \
    P4B_HANDOFF="$BIN/fake-handoff-active" P4B_FAKE_PR_BODY_AGENT="$author" \
    bash "$ORCH" 126 --repo o/r --author "$author" \
      --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" \
      --dry-run 2>"$WORK/handoff-active.err")"; rc=$?
  set -e
  if [ "$rc" = 6 ] \
     && printf '%s' "$out" | jq -e '.barrier_pending == true and .retry_after == 30 and .review_posted == false and .fell_back_to_manual == false and .barrier.codex_evidence == "manual-handoff-review-in-flight"' >/dev/null \
     && ! grep -Eq 'brief the human manually|falling back to the manual Phase 4b handoff' "$WORK/handoff-active.err"; then
    pass "manual handoff active-review exit 5 remains a retry hold for $author author"
  else
    fail "manual handoff active-review hold for $author (rc=$rc): $out $(cat "$WORK/handoff-active.err")"
  fi
done

# ---------------------------------------------------------------------------
# #1143 — --author is cross-checked against the PR body, never a bypass of it
# ---------------------------------------------------------------------------
# #855 put the shared-contract check on the orchestrator, but only under
# `[ -z "$AUTHOR" ]`: the contract was enforced for callers that omitted
# --author and unenforced for callers that passed it. A caller that supplied
# the identity on the command line selected a reviewer off a body the required
# Self-Review gate would have rejected — and nothing ever compared the flag
# against the agent the body declares, so a caller could pair the PR with a
# reviewer the real authoring agent must not be paired with.
#
# These drive the orchestrator for real. Every case passes --author, because
# that is precisely the path that used to skip the check.
# A MISSING fixture and a malformed body refuse with the same contract message,
# so a typo'd path would make every refusal case below pass for the wrong
# reason. Require the fixture to EXIST (empty is a legitimate fixture — case
# (b) depends on it) and report a distinct, non-matching string when it does
# not, so the case falls to its catch-all `fail` instead of its pass arm.
p4b1143_fixture_ok() {  # <path-or-"">
  [ -z "$1" ] || [ -f "$1" ]
}

P4B1143_BODY="$WORK/p4b1143-body.md"
p4b1143_run() {  # p4b1143_run <body-file-or-""> <extra orchestrator args...>
  local bodyfile="$1"; shift
  local out rc=0
  if ! p4b1143_fixture_ok "$bodyfile"; then
    printf 'FIXTURE-MISSING %s' "$bodyfile"; return 0
  fi
  set +e
  out="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
    CLAUDE_BIN="$BIN/fake-claude-approve-usage" \
    P4B_FAKE_PR_BODY_FILE="$bodyfile" \
    bash "$ORCH" 1143 --repo o/r --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run "$@" 2>&1)"
  rc=$?
  set -e
  printf 'rc=%s %s' "$rc" "$out"
}

# The validator parses the author once, then the assignment below parses the
# same body a second time. Intercept only that INNER parser command, identified
# by its real script path and `--author` mode after the `-e` import boundary;
# node version checks, the outer watchdog and other modes delegate untouched.
# This exercises the production caller
# without encoding incidental outer-node or validation-call counts.
P4B1143_NODE_DIR="$WORK/p4b1143-node-bin"
P4B1143_AUTHOR_PARSE_COUNT="$WORK/p4b1143-author-parse-count"
P4B1143_PARSER_PATH="$ROOT/scripts/lib/pr-body-contract.mjs"
mkdir -p "$P4B1143_NODE_DIR"
P4B1143_REAL_NODE="$NODE_BIN"
cat > "$P4B1143_NODE_DIR/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = -e ] && [ "${3:-}" = "$P4B1143_PARSER_PATH" ] && [ "${4:-}" = --author ]; then
  n=$(( $( [ -f "$P4B1143_AUTHOR_PARSE_COUNT" ] && cat "$P4B1143_AUTHOR_PARSE_COUNT" || echo 0 ) + 1 ))
  printf '%s\n' "$n" > "$P4B1143_AUTHOR_PARSE_COUNT"
  # The first --author parse belongs to pr_body_validate; the second belongs to
  # BODY_AUTHOR extraction and must retain the caller's infrastructure contract.
  [ "$n" -ne "$P4B1143_FAIL_AUTHOR_PARSE" ] || exit 124
fi
exec "$P4B1143_REAL_NODE" "$@"
SH
chmod +x "$P4B1143_NODE_DIR/node"
printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n' > "$P4B1143_BODY"
p4b1395_run() {  # author-parse number to fail; 0 keeps every real parse
  rm -f "$P4B1143_AUTHOR_PARSE_COUNT" "$WORK/p4b1395-wrapper.log"
  rc=0
  out="$(PATH="$P4B1143_NODE_DIR:$PATH" \
    P4B1143_REAL_NODE="$P4B1143_REAL_NODE" P4B1143_PARSER_PATH="$P4B1143_PARSER_PATH" \
    P4B1143_AUTHOR_PARSE_COUNT="$P4B1143_AUTHOR_PARSE_COUNT" P4B1143_FAIL_AUTHOR_PARSE="$1" \
    P4B_GH_AS_REVIEWER="$BIN/fake-gh-as-reviewer" P4B_WRAPPER_LOG="$WORK/p4b1395-wrapper.log" \
    MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" CODEX_BIN="$BIN/fake-codex-approve" \
    CLAUDE_BIN="$BIN/fake-claude-approve-usage" P4B_FAKE_PR_BODY_FILE="$P4B1143_BODY" \
    bash "$ORCH" 124 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" --dry-run 2>&1)" || rc=$?
}

# Prove the shim observes actual author parses while delegating valid parsing,
# the version probe and the other modes. Refusal evidence needs this control.
p4b1395_run 0
if [ "$rc" = 0 ] \
   && [ "$(cat "$P4B1143_AUTHOR_PARSE_COUNT" 2>/dev/null || echo 0)" -ge 2 ] \
   && grep -Fq '[dry-run] would post APPROVED' <<<"$out" \
   && grep -Fq '"review_posted": false' <<<"$out" \
   && [ ! -e "$WORK/p4b1395-wrapper.log" ]; then
  pass "#1395: author-parser shim delegates valid parses and reaches approval preview"
else
  fail "#1395: author-parser shim positive control (rc=$rc author-parses=$(cat "$P4B1143_AUTHOR_PARSE_COUNT" 2>/dev/null || true) out=$out)"
fi

p4b1395_run 2
if [ "$rc" = 3 ] \
   && [ "$(cat "$P4B1143_AUTHOR_PARSE_COUNT" 2>/dev/null || true)" = 2 ] \
   && grep -Fq 'ERROR: could not parse Authoring-Agent from PR body (parser did not complete)' <<<"$out" \
   && ! grep -Fq 'would post' <<<"$out" \
   && [ ! -e "$WORK/p4b1395-wrapper.log" ]; then
  pass "#1395: second Authoring-Agent parser failure maps to infrastructure exit 3"
else
  fail "#1395: second Authoring-Agent parser failure must map to exit 3 (rc=$rc author-parses=$(cat "$P4B1143_AUTHOR_PARSE_COUNT" 2>/dev/null || true) out=$out)"
fi

# Every refusal below is discriminated on the ORCHESTRATOR's own p4b_die line,
# never on pr_body_validate's stderr chatter. The chatter is printed even when
# the status that carries it is discarded, so matching it proves only that the
# validator ran — measured: with `pr_body_validate || true` in place, an
# unknown-agent body still prints "unknown Authoring-Agent" while the run is
# actually refused by a different check. The die line is the reason of record.
P4B1143_CONTRACT_DIE="ERROR: PR body does not satisfy the Authoring-Agent contract"

# (a) The three body defects the contract exists to catch — an unknown agent,
#     a duplicate marker, a `## Self-Review` heading hidden in a code fence —
#     must all refuse even though --author names a real agent.
printf 'Authoring-Agent: nobody\n\n## Self-Review\n\n- ok.\n' > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author claude)"
case "$got" in
  rc=0*) fail "#1143: --author accepted an unknown Authoring-Agent: $got" ;;
  *"$P4B1143_CONTRACT_DIE"*) pass "#1143: --author does not bypass the unknown-agent check" ;;
  *) fail "#1143: unknown-agent body refused, but not by the contract: $got" ;;
esac

printf 'Authoring-Agent: claude\nAuthoring-Agent: codex\n\n## Self-Review\n\n- ok.\n' > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author claude)"
case "$got" in
  rc=0*) fail "#1143: --author accepted a duplicate Authoring-Agent marker: $got" ;;
  *"$P4B1143_CONTRACT_DIE"*) pass "#1143: --author does not bypass the duplicate-marker check" ;;
  *) fail "#1143: duplicate-marker body refused, but not by the contract: $got" ;;
esac

printf 'Authoring-Agent: claude\n\ntext\n\n```\n## Self-Review\n```\n' > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author claude)"
case "$got" in
  rc=0*) fail "#1143: --author accepted a fenced ## Self-Review heading: $got" ;;
  *"$P4B1143_CONTRACT_DIE"*) pass "#1143: --author does not bypass the fenced-heading check" ;;
  *) fail "#1143: fenced-heading body refused, but not by the contract: $got" ;;
esac

# (b) The EMPTY form. A PR body may legitimately be the empty string, and an
#     empty body carries no identity at all — it must refuse, not fall through
#     to the flag. A detector that only handles well-formed input is the
#     fail-open shape this fix exists to remove.
: > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author claude)"
case "$got" in
  rc=0*) fail "#1143: --author accepted an EMPTY PR body: $got" ;;
  *"$P4B1143_CONTRACT_DIE"*) pass "#1143: an empty PR body refuses even with --author" ;;
  *) fail "#1143: empty body refused, but not by the contract: $got" ;;
esac

# (c) The ABSENT form. The read itself fails: gh writes its JSON error body to
#     stdout and exits nonzero (#799). The run must refuse, and must not mine
#     the error body for an agent name.
got="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" P4B_FAKE_PR_BODY_FAIL=1 \
  p4b1143_run "" --author claude)"
case "$got" in
  rc=0*) fail "#1143: --author accepted an UNREADABLE PR body: $got" ;;
  *"$P4B1143_CONTRACT_DIE"*) pass "#1143: an unreadable PR body refuses even with --author" ;;
  *) fail "#1143: unreadable body refused, but not by the contract: $got" ;;
esac

# (d) The consistency check. A valid body that declares a DIFFERENT agent than
#     --author must fail closed rather than silently preferring the flag.
printf 'Authoring-Agent: claude\n\n## Self-Review\n\n- ok.\n' > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author codex)"
case "$got" in
  rc=0*) fail "#1143: --author overrode a contradicting PR body: $got" ;;
  *"ERROR: --author 'codex' contradicts the PR body's Authoring-Agent 'claude'"*)
    pass "#1143: --author contradicting the body's Authoring-Agent fails closed" ;;
  *) fail "#1143: contradicting --author refused, but not by the cross-check: $got" ;;
esac

# (e) Not a blanket refusal, and not a spelling test: --author may name the
#     reviewer LOGIN form of the same agent. The comparison is on the
#     normalized agent, which is what actually selects the reviewer, so this
#     agrees and the run proceeds to its ordinary verdict.
got="$(p4b1143_run "$P4B1143_BODY" --author nathanpayne-CLAUDE)"
case "$got" in
  *contradicts*) fail "#1143: the login form of the same agent was read as a contradiction: $got" ;;
  rc=0*direction*) pass "#1143: --author in login/mixed-case form still agrees with the body" ;;
  *) fail "#1143: agreeing login-form --author did not complete: $got" ;;
esac

# (f) The body is the source of truth downstream, not the flag. An EMPTY
#     --author value is not a cross-check to skip AND not an identity to act
#     on: the body's agent is what selects the reviewer, so a codex-authored
#     body still routes to the claude reviewer.
printf 'Authoring-Agent: codex\n\n## Self-Review\n\n- ok.\n' > "$P4B1143_BODY"
got="$(p4b1143_run "$P4B1143_BODY" --author "")"
case "$got" in
  rc=0*'"direction": "codex->claude"'*) pass "#1143: the body's agent, not the flag, selects the reviewer" ;;
  *) fail "#1143: empty --author did not fall back to the body's agent: $got" ;;
esac

# ---------------------------------------------------------------------------
# #1143 round 2 — the body can disagree with ITSELF, later
# ---------------------------------------------------------------------------
# The up-front fence reads the body once, and the adapter run after it can last
# the configured timeout. A PR-body edit moves no sha, so every drift check
# between them — all of which compare heads — is blind to it. The attack: start
# against a body declaring `codex` (so the CLAUDE reviewer is selected), edit
# the body to `claude` while the adapter reasons, and collect a cross-agent
# APPROVED from nathanpayne-claude on a PR that now declares claude.
#
# These are REAL runs, not dry-runs: the fences guard the side effects, and a
# dry-run performs none. The reviewer wrapper is a guard stub that fails loudly,
# so a regression cannot quietly post a review from any of the refusal cases.
P4B1143R2_GUARD="$WORK/stub-rev-guard-1143.sh"
printf '#!/bin/sh\necho "REGRESSION: reviewer wrapper invoked from an identity-drift refusal" >&2\nexit 9\n' \
  > "$P4B1143R2_GUARD"
chmod +x "$P4B1143R2_GUARD"

P4B1143R2_BODY1="$WORK/p4b1143r2-body1.md"
# shellcheck disable=SC2034 # p4b-split: P4B1143R2_BODY2 used in a later part
P4B1143R2_BODY2="$WORK/p4b1143r2-body2.md"
printf 'Authoring-Agent: codex\n\n## Self-Review\n\n- ok.\n' > "$P4B1143R2_BODY1"


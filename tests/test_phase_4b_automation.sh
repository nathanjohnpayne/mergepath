#!/usr/bin/env bash
# tests/test_phase_4b_automation.sh
#
# Unit tests for the Phase 4b automated-review handoff package:
#   scripts/phase-4b/lib.sh                          (selection + validation)
#   scripts/phase-4b/adapters/review-via-codex.sh    (Direction A)
#   scripts/phase-4b/adapters/review-via-claude.sh   (Direction B)
#   scripts/phase-4b-review.sh                        (orchestrator)
#
# Strategy: no network, no real models. Adapter CLIs are injected via
# CODEX_BIN / CLAUDE_BIN fakes; PR metadata is injected via orchestrator
# override flags (--author/--head/--diff-file) and a scratch
# review-policy.yml via MERGEPATH_REVIEW_POLICY_PATH. Bash 3.2 portable.
#
# Run with stdin closed (< /dev/null): the tripwire case reads stdin, so an
# open stdin hangs it forever. See docs/agents/testing-requirements.md.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC2034 # used by the sourced parts in tests/phase_4b_automation/
LIB="$ROOT/scripts/phase-4b/lib.sh"
# shellcheck disable=SC2034 # used by the sourced parts in tests/phase_4b_automation/
ORCH="${P4B_TEST_PUBLICATION_ORCH:-$ROOT/scripts/phase-4b-review.sh}"
# shellcheck disable=SC2034 # used by the sourced parts in tests/phase_4b_automation/
AD_CODEX="$ROOT/scripts/phase-4b/adapters/review-via-codex.sh"
# shellcheck disable=SC2034 # used by the sourced parts in tests/phase_4b_automation/
AD_CLAUDE="$ROOT/scripts/phase-4b/adapters/review-via-claude.sh"

# The body of the suite lives in tests/phase_4b_automation/, sourced here in order in this shell
# (one ShellCheck run per file keeps its memory under the runner limit, #3032). The early
# --*-only modes and their `bash "$0"` re-invocations still run from this driver.
# shellcheck source=phase_4b_automation/01-modes-publication.sh
. "$ROOT/tests/phase_4b_automation/01-modes-publication.sh"
# shellcheck source=phase_4b_automation/02-modes-bounded-exec-heartbeat.sh
. "$ROOT/tests/phase_4b_automation/02-modes-bounded-exec-heartbeat.sh"
# shellcheck source=phase_4b_automation/03-adapter-fakes.sh
. "$ROOT/tests/phase_4b_automation/03-adapter-fakes.sh"
# shellcheck source=phase_4b_automation/04-orchestrator-refusals.sh
. "$ROOT/tests/phase_4b_automation/04-orchestrator-refusals.sh"
# shellcheck source=phase_4b_automation/05-lib-reviewer-selection.sh
. "$ROOT/tests/phase_4b_automation/05-lib-reviewer-selection.sh"
# shellcheck source=phase_4b_automation/06-diff-trim.sh
. "$ROOT/tests/phase_4b_automation/06-diff-trim.sh"
# shellcheck source=phase_4b_automation/07-reviewer-switch.sh
. "$ROOT/tests/phase_4b_automation/07-reviewer-switch.sh"
# shellcheck source=phase_4b_automation/08-prefile-drift.sh
. "$ROOT/tests/phase_4b_automation/08-prefile-drift.sh"
# shellcheck source=phase_4b_automation/09-barrier-machinery.sh
. "$ROOT/tests/phase_4b_automation/09-barrier-machinery.sh"
# shellcheck source=phase_4b_automation/10-barrier-composition.sh
. "$ROOT/tests/phase_4b_automation/10-barrier-composition.sh"
# shellcheck source=phase_4b_automation/11-request-budget.sh
. "$ROOT/tests/phase_4b_automation/11-request-budget.sh"
# shellcheck source=phase_4b_automation/12-rate-limit-codex-arm.sh
. "$ROOT/tests/phase_4b_automation/12-rate-limit-codex-arm.sh"
# shellcheck source=phase_4b_automation/13-feedback-accounting.sh
. "$ROOT/tests/phase_4b_automation/13-feedback-accounting.sh"
# shellcheck source=phase_4b_automation/14-record-generation.sh
. "$ROOT/tests/phase_4b_automation/14-record-generation.sh"
# shellcheck source=phase_4b_automation/15-resume-and-summary.sh
. "$ROOT/tests/phase_4b_automation/15-resume-and-summary.sh"

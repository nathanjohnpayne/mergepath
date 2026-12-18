#!/usr/bin/env bash
# scripts/lib/p4b-shellcheck-budget.sh — memory-budgeted ShellCheck for the
# Phase 4b lint step (#3032).
#
# Sourced helper (Bash 3.2 / macOS portable; defines functions only, no side
# effects on source). ShellCheck's extended dataflow analysis is superlinear in
# the size of one script: the unsplit 10,461-line tests/test_phase_4b_automation.sh
# needed 10.8 GB on a Linux runner and killed GitHub's 7.9 GB private-repository
# runners. The suite is now a driver plus parts under tests/phase_4b_automation/,
# and this helper makes the regression visible and fatal:
#
#   p4b_shellcheck_budget_mb       the budget in MB: P4B_SHELLCHECK_RSS_BUDGET_MB
#                                  when it is a positive integer, else 2048
#   p4b_suite_parts <repo-root>    fail-closed discovery of the suite parts; sets
#                                  P4B_SUITE_PARTS (one repo-relative path per line)
#   p4b_shellcheck_lint_each <repo-root> <file>...
#                                  one `shellcheck --severity=warning` run PER
#                                  file, each with its max RSS measured and
#                                  compared with the budget
#
# The measurement is a small python3 wrapper around getrusage(RUSAGE_CHILDREN),
# which needs no GNU time. ru_maxrss is kilobytes on Linux and bytes on macOS;
# it is normalised to MB (rounded up). Both ShellCheck's own failure and a run
# over budget fail the step, and every file is still reported.

P4B_SHELLCHECK_RSS_BUDGET_DEFAULT_MB=2048

# p4b_shellcheck_budget_mb — print the budget in MB. An unset, empty,
# non-numeric, zero, or absurdly long value falls back to the default.
p4b_shellcheck_budget_mb() {
  local v="${P4B_SHELLCHECK_RSS_BUDGET_MB:-}"
  case "$v" in
    ''|*[!0-9]*) v="" ;;
  esac
  # Strip leading zeros so 0, 00 and 000 are all "zero" and 0100 is 100.
  v="${v#"${v%%[!0]*}"}"
  if [ -z "$v" ] || [ "${#v}" -gt 9 ]; then
    v="$P4B_SHELLCHECK_RSS_BUDGET_DEFAULT_MB"
  fi
  printf '%s\n' "$v"
}

# p4b_suite_parts <repo-root> — find the parts of the split suite and prove the
# driver sources exactly those, in order. Prints FAIL lines on stdout and
# returns 1 when: the parts directory is missing or holds no part, the driver
# sources a part that is missing, a part is sourced twice, the sourcing order
# is not the file-name order, or (on the hub only) a part exists that the
# driver does not source. On a consumer an unsourced file is a WARN.
# On success P4B_SUITE_PARTS holds the repo-relative paths, one per line.
p4b_suite_parts() {
  local root="$1" rc=0 f base
  local dir="$root/tests/phase_4b_automation"
  local driver="$root/tests/test_phase_4b_automation.sh"
  local on_disk="" sourced="" seen=""
  P4B_SUITE_PARTS=""
  if [ ! -f "$driver" ]; then
    echo "FAIL: missing required test: tests/test_phase_4b_automation.sh (fail-closed — no silent skip)"
    return 1
  fi
  if [ ! -d "$dir" ]; then
    echo "FAIL: tests/phase_4b_automation/ is missing; the suite's parts cannot be linted (fail-closed)"
    return 1
  fi
  for f in "$dir"/*.sh; do
    [ -e "$f" ] || continue
    on_disk="${on_disk}${f##*/}"$'\n'
  done
  if [ -z "$on_disk" ]; then
    echo "FAIL: tests/phase_4b_automation/ holds no *.sh part (fail-closed)"
    return 1
  fi
  sourced="$(sed -n 's|^\. "\$ROOT/tests/phase_4b_automation/\([^"/]*\.sh\)"[[:space:]]*$|\1|p' "$driver")"
  if [ -z "$sourced" ]; then
    echo "FAIL: tests/test_phase_4b_automation.sh sources no part from tests/phase_4b_automation/"
    return 1
  fi
  sourced="${sourced}"$'\n'
  while IFS= read -r base; do
    [ -n "$base" ] || continue
    case "$seen" in
      *$'\n'"$base"$'\n'*) echo "FAIL: tests/test_phase_4b_automation.sh sources tests/phase_4b_automation/$base more than once"; rc=1 ;;
    esac
    seen="${seen}"$'\n'"${base}"$'\n'
    if [ ! -f "$dir/$base" ]; then
      echo "FAIL: tests/test_phase_4b_automation.sh sources tests/phase_4b_automation/$base, which does not exist"; rc=1
    fi
  done <<< "$sourced"
  # The driver's source lines are the canonical inventory. The parts directory
  # is a kit (allow-extras): a consumer's sync keeps a local file, or a part
  # removed upstream, so an unsourced *.sh fails only on the hub (recognised by
  # scripts/sync-to-downstream.sh, which consumers do not receive) and is a
  # WARN elsewhere. Unsourced files are not linted.
  while IFS= read -r base; do
    [ -n "$base" ] || continue
    case $'\n'"$sourced" in
      *$'\n'"$base"$'\n'*) ;;
      *)
        if [ -f "$root/scripts/sync-to-downstream.sh" ]; then
          echo "FAIL: tests/phase_4b_automation/$base is not sourced by tests/test_phase_4b_automation.sh (its tests would silently never run)"; rc=1
        else
          echo "WARN: tests/phase_4b_automation/$base is not sourced by tests/test_phase_4b_automation.sh; it is not part of the suite and is neither run nor linted"
        fi
        ;;
    esac
  done <<< "$on_disk"
  if [ "$rc" -eq 0 ] && [ "$sourced" != "$(printf '%s' "$sourced" | LC_ALL=C sort)"$'\n' ]; then
    echo "FAIL: tests/test_phase_4b_automation.sh sources the parts out of file-name order"
    rc=1
  fi
  [ "$rc" -eq 0 ] || return 1
  while IFS= read -r base; do
    [ -n "$base" ] || continue
    P4B_SUITE_PARTS="${P4B_SUITE_PARTS}tests/phase_4b_automation/${base}"$'\n'
  done <<< "$sourced"
  return 0
}

# p4b_shellcheck_measured <rss-file> <shellcheck-argv...> — run ShellCheck under
# the python3 wrapper. Writes the child's max RSS in MB (rounded up) to
# <rss-file> and returns ShellCheck's own exit status (128+N when it died of
# signal N, e.g. 137 for the OOM killer).
p4b_shellcheck_measured() {
  python3 -I -c '
import resource, subprocess, sys
out = sys.argv[1]
try:
    rc = subprocess.run(sys.argv[2:]).returncode
except OSError as e:
    sys.stderr.write("cannot run %s: %s\n" % (sys.argv[2], e))
    rc = 127
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
if sys.platform == "darwin":
    peak //= 1024  # bytes on macOS, kilobytes on Linux
with open(out, "w") as fh:
    fh.write(str((peak + 1023) // 1024))
sys.exit(rc if rc >= 0 else 128 - rc)
' "$@"
}

# p4b_shellcheck_lint_each <repo-root> <file>... — lint each file in its own
# ShellCheck process and print one line per file with its measured MB. Returns
# 1 when any run reports warnings, any run is over the budget, or a file is
# missing; every file is still attempted so one log shows them all. Without
# python3 the files are still linted, unmeasured: a loud WARN locally, and a
# FAIL where lint_tooling_strict says missing tools are fatal (CI).
p4b_shellcheck_lint_each() {
  local root="$1" budget f rel rss_file rss rc status=0 measure=1
  shift
  budget="$(p4b_shellcheck_budget_mb)"
  if ! command -v python3 >/dev/null 2>&1; then
    measure=0
    if declare -F lint_tooling_strict >/dev/null 2>&1 && [ "$(lint_tooling_strict)" = "true" ]; then
      echo "FAIL: python3 is required to measure ShellCheck memory (budget ${budget} MB), and it is missing (CI, or MERGEPATH_REQUIRE_SHELLCHECK=1)"
      return 1
    fi
    echo "WARN: python3 is not installed, so ShellCheck memory was NOT measured against the ${budget} MB budget"
  fi
  rss_file="$(mktemp "${TMPDIR:-/tmp}/p4b-shellcheck-rss.XXXXXX")"
  for f in "$@"; do
    rel="${f#"$root"/}"
    if [ ! -f "$f" ]; then
      echo "FAIL: missing file to lint: $rel"; status=1; continue
    fi
    : > "$rss_file"
    rc=0
    if [ "$measure" -eq 1 ]; then
      p4b_shellcheck_measured "$rss_file" shellcheck --severity=warning "$f" || rc=$?
    else
      shellcheck --severity=warning "$f" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: shellcheck exited $rc for $rel"; status=1
    fi
    rss="$(cat "$rss_file" 2>/dev/null || true)"
    if [ "$measure" -eq 0 ]; then
      echo "shellcheck $rel: max RSS not measured (python3 missing)"
    elif [ -z "$rss" ]; then
      echo "FAIL: shellcheck $rel: max RSS could not be measured"; status=1
    elif [ "$rss" -gt "$budget" ]; then
      echo "FAIL: shellcheck $rel: max RSS ${rss} MB is over the ${budget} MB budget (P4B_SHELLCHECK_RSS_BUDGET_MB); split the file so each run fits a 7.9 GB runner (#3032)"
      status=1
    else
      echo "shellcheck $rel: max RSS ${rss} MB (budget ${budget} MB)"
    fi
  done
  rm -f "$rss_file"
  return "$status"
}

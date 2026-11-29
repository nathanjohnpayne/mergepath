# shellcheck shell=bash
# tests/phase_4b_automation/02-modes-bounded-exec-heartbeat.sh: part 2 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 651-1165 follow; concatenated bodies equal the unsplit suite (#3032) ---
# Focused bounded-execution coverage (#3007; expected about 30s, every call
# under a 25s test-side watchdog). On ubuntu-26.04 an adapter bash that took
# timeout(1)'s SIGTERM could spin at 100% CPU with its children unreaped, and
# timeout(1) (uutils or GNU) waited on it forever: the deep-safety job hung to
# its 60-minute limit. p4b_run_with_timeout now supervises the command's
# process group itself and escalates to SIGKILL. The cases here model that
# with a direct child that survives SIGTERM, plus a grandchild holding the
# caller's capture pipe, through the perl supervisor and the python3 fallback.
if [ "${1:-}" = --bounded-exec-only ]; then
  BX_PASS=0; BX_FAIL=0
  bx_pass() { echo "  PASS: $*"; BX_PASS=$((BX_PASS + 1)); }
  bx_fail() { echo "  FAIL: $*" >&2; BX_FAIL=$((BX_FAIL + 1)); }
  BX_WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-bounded-exec.XXXXXX")"
  trap 'rm -rf "$BX_WORK"' EXIT
  command -v perl >/dev/null 2>&1 || { echo "ERROR: perl is required for the bounded-exec cases" >&2; exit 1; }
  # Test-side watchdog, independent of the code under test: a regression that
  # hangs fails this case in 25s instead of wedging the suite.
  bx_watch() { # bx_watch <out-file> <command...>; prints "rc elapsed-ms"
    local out="$1"; shift
    perl -MTime::HiRes=time -e '
      my $out = shift @ARGV; my $t0 = time;
      my $pid = fork;
      if (!$pid) { setpgrp(0, 0); open STDOUT, ">", $out or die; open STDIN, "<", "/dev/null"; exec { $ARGV[0] } @ARGV; exit 127 }
      local $SIG{ALRM} = sub { kill "KILL", -$pid; waitpid($pid, 0); printf "WATCHDOG %d\n", (time - $t0) * 1000; exit 0 };
      alarm 25;
      waitpid($pid, 0); my $st = $?; alarm 0;
      kill "KILL", -$pid;
      printf "%d %d\n", (($st & 127) ? 128 + ($st & 127) : $st >> 8), (time - $t0) * 1000;
    ' "$out" "$@"
  }
  # A killed process can linger as a zombie when its reaper is gone (PID 1 in
  # a container need not reap); a zombie holds no pipe, so it counts as dead.
  bx_alive() {
    local st
    st="$(ps -o stat= -p "$1" 2>/dev/null)" || return 1
    case "$st" in ''|*Z*) return 1 ;; esac
    return 0
  }
  # Load only the function under test; p4b_die is the lib contract it calls.
  BX_FN="$BX_WORK/fn.sh"
  {
    printf 'p4b_die() { local c="$1"; shift; echo "[phase-4b] ERROR: $*" >&2; exit "$c"; }\n'
    sed -n '/^p4b_run_with_timeout() {/,/^}/p' "$LIB"
    sed -n '/^p4b_is_timeout_rc() {/,/^}/p' "$LIB"
  } > "$BX_FN"
  grep -q '^p4b_run_with_timeout() {' "$BX_FN" || { echo "ERROR: p4b_run_with_timeout not found in $LIB" >&2; exit 1; }
  # A python3-only PATH (no perl) and a PATH with neither interpreter.
  BX_PY="$BX_WORK/py-bin"; BX_NONE="$BX_WORK/none-bin"; mkdir -p "$BX_PY" "$BX_NONE"
  for t in bash sleep cat env mkdir rm; do
    p="$(type -P "$t")" || { echo "ERROR: $t not found" >&2; exit 1; }
    ln -s "$p" "$BX_PY/$t"; ln -s "$p" "$BX_NONE/$t"
  done
  BX_HAVE_PY=0
  # Link the concrete interpreter, not a shim (pyenv's needs a full PATH).
  if p="$(type -P python3)" \
     && p="$("$p" -c 'import sys; assert sys.version_info >= (3, 5); print(sys.executable)' 2>/dev/null)" \
     && [ -x "$p" ]; then
    ln -s "$p" "$BX_PY/python3"; BX_HAVE_PY=1
  fi
  # bx_run <impl> <out> <bash-snippet>: run the snippet with the function
  # loaded, under the impl's PATH, inside the watchdog.
  bx_run() {
    local impl="$1" out="$2" snippet="$3" path="$PATH"
    case "$impl" in python3) path="$BX_PY" ;; none) path="$BX_NONE" ;; esac
    bx_watch "$out" "$(type -P bash)" -c ". '$BX_FN'; export PATH='$path'; $snippet"
  }
  impls=perl
  [ "$BX_HAVE_PY" = 1 ] && impls="perl python3" || echo "  NOTE: python3 >= 3.5 unavailable; python3 fallback cases skipped"
  for impl in $impls; do
    # 1. A direct child that survives SIGTERM is SIGKILLed after the grace
    # period (the ubuntu-26.04 spin). timeout(1) waits on it for the full 30s.
    rm -f "$BX_WORK/o1.pid"
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o1" "P4B_TIMEOUT_KILL_GRACE_SECONDS=1 p4b_run_with_timeout 1 bash -c 'trap \"\" TERM; sleep 30 & echo \$! > \"$BX_WORK/o1.pid\"; wait; echo late'; echo \"rc=\$?\"")
    o1pid="$(cat "$BX_WORK/o1.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=124' "$BX_WORK/o1" && ! grep -q late "$BX_WORK/o1" \
       && [ -n "$o1pid" ] && ! bx_alive "$o1pid"; then
      bx_pass "$impl: a SIGTERM-surviving child is SIGKILLed after the grace period and returns 124"
    else bx_fail "$impl: SIGTERM-surviving child (watch rc=$rc ms=$ms grandchild=$o1pid out=$(cat "$BX_WORK/o1"))"; fi
    # 2. A grandchild holding the caller's capture pipe dies with the group,
    # so \$( ... ) returns at the bound instead of waiting it out.
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o2" "o=\$(p4b_run_with_timeout 1 bash -c 'sleep 30 & wait'); echo \"rc=\$? out=[\$o]\"")
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=124 out=\[\]' "$BX_WORK/o2"; then
      bx_pass "$impl: a grandchild holding the capture pipe is killed with the group"
    else bx_fail "$impl: grandchild pipe holder (watch rc=$rc ms=$ms out=$(cat "$BX_WORK/o2"))"; fi
    # 2b. The first signal is a graceful SIGTERM to the whole group: a
    # grandchild with a slow TERM trap (0.5s) gets to finish it, even after
    # the direct child has already died, before the group is SIGKILLed.
    rm -f "$BX_WORK/o2b.mark"
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o2b" "p4b_run_with_timeout 1 bash -c 'bash -c \"trap \\\"sleep 0.5; echo termed > $BX_WORK/o2b.mark; exit 0\\\" TERM; sleep 30 & wait\" & wait'; echo \"rc=\$?\"")
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=124' "$BX_WORK/o2b" && grep -qx termed "$BX_WORK/o2b.mark" 2>/dev/null; then
      bx_pass "$impl: the timeout SIGTERM reaches grandchildren, not only the direct child"
    else bx_fail "$impl: group SIGTERM (watch rc=$rc ms=$ms out=$(cat "$BX_WORK/o2b") mark=$(cat "$BX_WORK/o2b.mark" 2>/dev/null))"; fi
    # 2c. A grandchild that ignores SIGTERM after the direct child has died is
    # still SIGKILLed, so it cannot hold the capture pipe.
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o2c" "o=\$(p4b_run_with_timeout 1 bash -c '(trap \"\" TERM; exec sleep 30) & wait'); echo \"rc=\$? out=[\$o]\"")
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=124 out=\[\]' "$BX_WORK/o2c"; then
      bx_pass "$impl: a SIGTERM-ignoring grandchild is SIGKILLed once the direct child is gone"
    else bx_fail "$impl: SIGTERM-ignoring grandchild (watch rc=$rc ms=$ms out=$(cat "$BX_WORK/o2c"))"; fi
    # 2d. Nested supervisors (orchestrator -> adapter -> CLI): when the outer
    # bound fires, the inner supervisor escalates its own group too, so a
    # SIGTERM-ignoring CLI below it is SIGKILLed before the outer SIGKILL
    # removes the inner supervisor. The CLI holds the capture pipe.
    rm -f "$BX_WORK/o2d.pid"
    printf '%s\n' 'trap "" TERM; echo $$ > "$1"; exec sleep 30' > "$BX_WORK/cli-ignores-term.sh"
    printf '%s\n' ". '$BX_FN'" "p4b_run_with_timeout 20 bash '$BX_WORK/cli-ignores-term.sh' '$BX_WORK/o2d.pid'" 'echo inner-done' > "$BX_WORK/nested-adapter.sh"
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o2d" "o=\$(p4b_run_with_timeout 1 bash '$BX_WORK/nested-adapter.sh'); echo \"rc=\$? out=[\$o]\"")
    o2dpid="$(cat "$BX_WORK/o2d.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=124 out=\[\]' "$BX_WORK/o2d" \
       && [ -n "$o2dpid" ] && ! bx_alive "$o2dpid"; then
      bx_pass "$impl: a nested supervisor escalates its own group when the outer bound fires"
    else bx_fail "$impl: nested supervisors (watch rc=$rc ms=$ms cli=$o2dpid out=$(cat "$BX_WORK/o2d"))"; fi
    # 3. Status, stdout, stdin and argv pass through untouched.
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o3" "o=\$(printf in | p4b_run_with_timeout 5 bash -c 'cat; printf \"[%s]\" \"\$@\"; exit 7' x 'a b' '\$y;z'); echo \"rc=\$? out=\$o\"")
    if [ "$rc" = 0 ] && grep -qx 'rc=7 out=in\[a b\]\[\$y;z\]' "$BX_WORK/o3"; then
      bx_pass "$impl: exit status, stdin, stdout and argv pass through"
    else bx_fail "$impl: passthrough (watch rc=$rc out=$(cat "$BX_WORK/o3"))"; fi
    # 4. Death by signal reads as 128+N; a missing command as 127; the
    # command starts with SIGPIPE at its default even where the caller (a
    # GitHub runner step) or python3 itself ignores it.
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o4" "trap '' PIPE; p4b_run_with_timeout 5 bash -c 'kill -9 \$\$'; a=\$?; p4b_run_with_timeout 5 '$BX_WORK/no-such-cmd' 2>'$BX_WORK/o4.err'; b=\$?; p4b_run_with_timeout 5 bash -c 'kill -PIPE \$\$'; echo \"rc=\$a,\$b,\$?\"")
    if [ "$rc" = 0 ] && grep -qx 'rc=137,127,141' "$BX_WORK/o4"; then
      bx_pass "$impl: signal death returns 128+N, a missing command 127, and SIGPIPE starts at its default"
    else bx_fail "$impl: signal/missing status (watch rc=$rc out=$(cat "$BX_WORK/o4") err=$(cat "$BX_WORK/o4.err" 2>/dev/null))"; fi
    # 5. SIGTERM to the supervisor (the command's parent) reaches the
    # command's group: the command dies and nothing is left behind.
    rm -f "$BX_WORK/o5.pid"
    read -r rc ms < <(bx_run "$impl" "$BX_WORK/o5" "p4b_run_with_timeout 20 bash -c 'echo \$\$ > \"$BX_WORK/o5.pid\"; kill -TERM \$PPID; exec sleep 20'; echo \"rc=\$?\"")
    o5pid="$(cat "$BX_WORK/o5.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 8000 ] && grep -qx 'rc=143' "$BX_WORK/o5" \
       && [ -n "$o5pid" ] && ! bx_alive "$o5pid"; then
      bx_pass "$impl: SIGTERM to the supervisor is forwarded to the command"
    else bx_fail "$impl: SIGTERM forwarding (watch rc=$rc ms=$ms out=$(cat "$BX_WORK/o5"))"; fi
  done
  # 6. A completed command is not reported as a timeout, and 0 means unbounded.
  read -r rc ms < <(bx_run perl "$BX_WORK/o6" "p4b_run_with_timeout 3 true; a=\$?; p4b_run_with_timeout 0 bash -c 'exit 5'; b=\$?; p4b_is_timeout_rc 124 && p4b_is_timeout_rc 142 && ! p4b_is_timeout_rc 143 && echo \"rc=\$a,\$b\"")
  if [ "$rc" = 0 ] && grep -qx 'rc=0,5' "$BX_WORK/o6"; then
    bx_pass "a fast command returns its own status; 0 seconds runs unbounded; 124 and 142 read as timeouts"
  else bx_fail "fast/unbounded status (watch rc=$rc out=$(cat "$BX_WORK/o6"))"; fi
  # 7. With neither perl nor python3 the run is refused (exit 3), never run unbounded.
  read -r rc ms < <(bx_run none "$BX_WORK/o7" "( p4b_run_with_timeout 5 bash -c 'echo ran' ) 2>&1; echo \"rc=\$?\"")
  if [ "$rc" = 0 ] && grep -qx 'rc=3' "$BX_WORK/o7" && ! grep -qx ran "$BX_WORK/o7" && grep -q 'requires perl or python3' "$BX_WORK/o7"; then
    bx_pass "no perl and no python3: bounded execution refuses with exit 3"
  else bx_fail "no-interpreter refusal (watch rc=$rc out=$(cat "$BX_WORK/o7"))"; fi
  # 8. The self-test stall supervisor (check_phase_4b_automation) stops a
  # suite that goes silent, names the last line it printed, and kills the
  # suite's whole process group; a suite that finishes keeps its status.
  BX_SUP="$BX_WORK/sup.sh"
  sed -n '/^p4b_self_test_supervise() {/,/^}/p' "$ROOT/scripts/ci/check_phase_4b_automation" > "$BX_SUP"
  if grep -q '^p4b_self_test_supervise() {' "$BX_SUP"; then
    cat > "$BX_WORK/stall-suite.sh" <<'SH'
#!/usr/bin/env bash
echo "section — stalls"
echo "  PASS: case before the hang"
sleep 60 &
echo $! > "$1"
wait
SH
    read -r rc ms < <(bx_watch "$BX_WORK/o8" "$(type -P bash)" -c ". '$BX_SUP'; P4B_SELF_TEST_STALL_SECONDS=2 p4b_self_test_supervise bash '$BX_WORK/stall-suite.sh' '$BX_WORK/stall.pid' 2>&1; echo \"rc=\$?\"")
    gpid="$(cat "$BX_WORK/stall.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 12000 ] && grep -qx 'rc=124' "$BX_WORK/o8" \
       && grep -q 'STALL: no output for 2s' "$BX_WORK/o8" \
       && grep -q 'last line: "  PASS: case before the hang"' "$BX_WORK/o8" \
       && [ -n "$gpid" ] && ! bx_alive "$gpid"; then
      bx_pass "stall supervisor stops a silent suite, names its last line, and kills its group"
    else bx_fail "stall supervisor (watch rc=$rc ms=$ms grandchild=$gpid out=$(cat "$BX_WORK/o8"))"; fi
    read -r rc ms < <(bx_watch "$BX_WORK/o9" "$(type -P bash)" -c ". '$BX_SUP'; P4B_SELF_TEST_STALL_SECONDS=4 p4b_self_test_supervise bash -c 'echo one; sleep 1; echo two >&2; sleep 1; echo three; exit 6' 2>&1; echo \"rc=\$?\"")
    if [ "$rc" = 0 ] && [ "$(tr '\n' ' ' < "$BX_WORK/o9")" = "one two three rc=6 " ]; then
      bx_pass "stall supervisor streams output and keeps a finished suite's exit status"
    else bx_fail "stall supervisor passthrough (watch rc=$rc out=$(cat "$BX_WORK/o9"))"; fi
    # A zero stall setting in any spelling uses the default (#3010): with 00
    # or 000 read as 0, a suite that pauses for a second was killed as stalled.
    read -r rc ms < <(bx_watch "$BX_WORK/o14" "$(type -P bash)" -c ". '$BX_SUP'; for z in 0 00 000; do P4B_SELF_TEST_STALL_SECONDS=\$z p4b_self_test_supervise bash -c 'sleep 0.6; echo \"z=\$1\"; exit 6' x \$z 2>&1; echo \"rc=\$?\"; done")
    if [ "$rc" = 0 ] && [ "$(tr '\n' ' ' < "$BX_WORK/o14")" = "z=0 rc=6 z=00 rc=6 z=000 rc=6 " ]; then
      bx_pass "stall supervisor treats 0, 00 and 000 as unset and uses the default"
    else bx_fail "stall supervisor zero settings (watch rc=$rc ms=$ms out=$(cat "$BX_WORK/o14"))"; fi
    # A suite that closes its output and then hangs still hits the stall
    # bound: EOF on the pipe does not end the supervision.
    rm -f "$BX_WORK/o12.pid"
    printf '%s\n' 'echo "  PASS: last case before closing output"' 'exec >/dev/null 2>&1' 'sleep 60 & echo $! > "$1"; wait' > "$BX_WORK/closed-suite.sh"
    read -r rc ms < <(bx_watch "$BX_WORK/o12" "$(type -P bash)" -c ". '$BX_SUP'; P4B_SELF_TEST_STALL_SECONDS=2 p4b_self_test_supervise bash '$BX_WORK/closed-suite.sh' '$BX_WORK/o12.pid' 2>&1; echo \"rc=\$?\"")
    o12pid="$(cat "$BX_WORK/o12.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 12000 ] && grep -qx 'rc=124' "$BX_WORK/o12" \
       && grep -q 'last line: "  PASS: last case before closing output"' "$BX_WORK/o12" \
       && [ -n "$o12pid" ] && ! bx_alive "$o12pid"; then
      bx_pass "stall supervisor keeps the stall bound after the suite closes its output"
    else bx_fail "stall supervisor after EOF (watch rc=$rc ms=$ms grandchild=$o12pid out=$(cat "$BX_WORK/o12"))"; fi
    # Without perl the supervisor refuses to start the suite (fail closed).
    rm -f "$BX_WORK/o13.ran"
    read -r rc ms < <(bx_watch "$BX_WORK/o13" "$(type -P bash)" -c ". '$BX_SUP'; export PATH='$BX_NONE'; p4b_self_test_supervise bash -c 'echo ran > \"$BX_WORK/o13.ran\"' 2>&1; echo \"rc=\$?\"")
    if [ "$rc" = 0 ] && grep -qx 'rc=1' "$BX_WORK/o13" && grep -q 'perl is required' "$BX_WORK/o13" && [ ! -e "$BX_WORK/o13.ran" ]; then
      bx_pass "stall supervisor refuses to run a suite unsupervised when perl is missing"
    else bx_fail "stall supervisor without perl (watch rc=$rc out=$(cat "$BX_WORK/o13"))"; fi
    # A TERM to the supervisor (Ctrl-C, a cancelled job) takes the suite
    # group with it instead of orphaning it.
    rm -f "$BX_WORK/o10.pid"
    printf '%s\n' 'sleep 30 & echo $! > "$1"; kill -TERM $PPID; wait' > "$BX_WORK/term-suite.sh"
    read -r rc ms < <(bx_watch "$BX_WORK/o10" "$(type -P bash)" -c ". '$BX_SUP'; p4b_self_test_supervise bash '$BX_WORK/term-suite.sh' '$BX_WORK/o10.pid' 2>&1; echo \"rc=\$?\"")
    o10pid="$(cat "$BX_WORK/o10.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 10000 ] && grep -qx 'rc=143' "$BX_WORK/o10" && [ -n "$o10pid" ] && ! bx_alive "$o10pid"; then
      bx_pass "stall supervisor forwards a TERM to the suite group"
    else bx_fail "stall supervisor TERM forwarding (watch rc=$rc ms=$ms grandchild=$o10pid out=$(cat "$BX_WORK/o10"))"; fi
    # A suite that exits while a periodic writer it started still holds the
    # pipe is drained for 5 wall-clock seconds, then the writer is killed.
    rm -f "$BX_WORK/o11.pid"
    printf '%s\n' '( while :; do echo tick; sleep 0.3; done ) & echo $! > "$1"; exit 3' > "$BX_WORK/writer-suite.sh"
    read -r rc ms < <(bx_watch "$BX_WORK/o11" "$(type -P bash)" -c ". '$BX_SUP'; p4b_self_test_supervise bash '$BX_WORK/writer-suite.sh' '$BX_WORK/o11.pid' >/dev/null 2>&1; echo \"rc=\$?\"")
    o11pid="$(cat "$BX_WORK/o11.pid" 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$ms" -lt 12000 ] && grep -qx 'rc=3' "$BX_WORK/o11" && [ -n "$o11pid" ] && ! bx_alive "$o11pid"; then
      bx_pass "stall supervisor bounds the post-exit drain by wall clock and kills a leftover writer"
    else bx_fail "stall supervisor post-exit drain (watch rc=$rc ms=$ms writer=$o11pid out=$(cat "$BX_WORK/o11"))"; fi
  else
    bx_fail "p4b_self_test_supervise not found in scripts/ci/check_phase_4b_automation"
  fi
  printf 'bounded-exec: %s passed, %s failed\n' "$BX_PASS" "$BX_FAIL"
  [ "$BX_FAIL" = 0 ]
  exit
fi

# Focused lifecycle coverage (expected about 80s; adapter calls capped at 3s).
# This mode never mutation-tests lib.sh or enters the long legacy suite.
if [ "${1:-}" = --heartbeat-only ]; then
  exec bash "$ROOT/tests/test_phase_4b_heartbeat.sh"
fi

# The full automation suite captures the real Node executable for parser
# controls below. Fail here, before the default focused test or optional jq
# skip can hide a missing host prerequisite. The focused modes above remain
# usable without Node where their own work does not need it.
NODE_BIN="$(type -P node 2>/dev/null)" || NODE_BIN=''
if [ -z "$NODE_BIN" ]; then
  echo 'ERROR: node is required for the Phase 4b automation test suite' >&2
  exit 1
fi
case "$NODE_BIN" in
  /*) ;;
  *) NODE_BIN="$PWD/$NODE_BIN" ;;
esac
if ! "$NODE_BIN" --version >/dev/null 2>&1; then
  echo 'ERROR: node is required for the Phase 4b automation test suite' >&2
  exit 1
fi

# The skip guard comes first (#2746): the focused hooks below require jq and
# exit 1 without it, so a host without jq must skip before reaching them.
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available" >&2; exit 0; }

# Keep the focused real-reader controls in the default CI run too.
if [ "$#" -eq 0 ]; then
  bash "$0" --bounded-exec-only < /dev/null
  bash "$0" --policy-tuple-only
  bash "$0" --status-description-only
  bash "$0" --publication-summary-only
fi
for f in "$LIB" "$ORCH" "$AD_CODEX" "$AD_CLAUDE"; do
  [ -e "$f" ] || { echo "missing required path: $f" >&2; exit 1; }
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-auto-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# Machine-local advisory telemetry must stay inside this hermetic fixture.
export P4B_HEARTBEAT_DIR="$WORK/heartbeat-state"

export P4B_TEST_POSTED_REVIEW="$WORK/posted-review.json"
cat > "$WORK/clear-feedback.sh" <<'SH'
#!/usr/bin/env bash
if [ -s "$P4B_TEST_POSTED_REVIEW" ]; then
  jq '{feedback_policy:{},findings:[{kind:"review-body",review_id:1,body:.body,accounted:true}],missing:[]}' "$P4B_TEST_POSTED_REVIEW"
else
  printf '{"feedback_policy":{},"findings":[],"missing":[]}'
fi
SH
chmod +x "$WORK/clear-feedback.sh"
export MERGEPATH_REVIEW_FEEDBACK_ACCOUNTING_CMD="$WORK/clear-feedback.sh"

# (#602) The approval-loop accounting hook defaults ON under an enabled
# phase_4b_automation block, so the orchestrator runs below would otherwise
# write loop-log/ledger runtime state into the repo's .mergepath/. Keep the
# suite hermetic; accounting behavior itself is covered by
# tests/test_phase_4b_accounting.sh.
export P4B_ACCT_STATE_DIR="$WORK/acct-state"

# (#814) The orchestrator now consults both external providers before it will
# post an approval. Default every pre-existing case to "both have already
# reported on this head" so each still exercises the flow it was written for
# rather than stopping at the barrier; cases that want a different barrier
# outcome override these two. Every orchestrator case in this file reviews
# --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.
cat >"$WORK/stub-barrier-codex.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$WORK/stub-barrier-coderabbit.sh" <<'EOF'
#!/bin/sh
printf '{"head_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","probe":{"mode":true,"observed":"terminal"}}'
EOF
chmod +x "$WORK/stub-barrier-codex.sh" "$WORK/stub-barrier-coderabbit.sh"
export P4B_CODEX_REVIEW_CHECK="$WORK/stub-barrier-codex.sh"
export P4B_CODERABBIT_WAIT="$WORK/stub-barrier-coderabbit.sh"

mkdir -p "$WORK/barrier-bin"
cat >"$WORK/barrier-bin/resolve-policy" <<'EOF'
#!/bin/sh
set -eu
default=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --default-config) default=$2; shift 2 ;;
    *) shift ;;
  esac
done
source_path="${P4B_TEST_BASE_POLICY_PATH:-$default}"
[ -r "$source_path" ] || exit 2
tmp=$(mktemp "${TMPDIR:-/tmp}/p4b-test-policy.XXXXXX")
cp "$source_path" "$tmp"
printf '%s\n' "$tmp"
EOF
chmod +x "$WORK/barrier-bin/resolve-policy"
# Every orchestrator fixture inherits the same governing-policy shim.
# #1618: no-snapshot request-generation capture also materializes this policy,
# so install it before the first orchestrator case, not at the later barrier cases.
# It materializes the fixture's own policy unless a test supplies a distinct
# base policy, matching the production resolver's ownership contract.
export P4B_RESOLVE_BASE_POLICY="$WORK/barrier-bin/resolve-policy"

PASS=0; FAIL=0
pass() { echo "  PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# --- fixtures --------------------------------------------------------------
DIFF="$WORK/diff.patch"
printf 'diff --git a/x.js b/x.js\n+const x = 1;\n' > "$DIFF"

# scratch policy with automation ENABLED
POLICY_ON="$WORK/policy-on.yml"
cat > "$POLICY_ON" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-cursor
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
author_identity: nathanjohnpayne
phase_4b_automation:
  enabled: true
  mode: local
YAML

# scratch policy with automation DISABLED
POLICY_OFF="$WORK/policy-off.yml"
cat > "$POLICY_OFF" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: false
YAML

POLICY_P2_REQUIRED="$WORK/policy-p2-required.yml"
cat > "$POLICY_P2_REQUIRED" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
feedback_policy:
  mode: by-priority
  priorities:
    p0: required
    p1: required
    p2: required
    p3: discretionary
    nitpick: discretionary
YAML

POLICY_ADDRESS_ALL="$WORK/policy-address-all.yml"
cat > "$POLICY_ADDRESS_ALL" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
feedback_policy:
  mode: address-all
YAML

POLICY_CURSOR_FIRST="$WORK/policy-cursor-first.yml"
cat > "$POLICY_CURSOR_FIRST" <<'YAML'
available_reviewers:
  - nathanpayne-cursor
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
YAML

POLICY_STALE_DEFAULT="$WORK/policy-stale-default.yml"
cat > "$POLICY_STALE_DEFAULT" <<'YAML'
available_reviewers:
  - nathanpayne-claude
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
YAML

POLICY_BAD_FEEDBACK="$WORK/policy-bad-feedback.yml"
cat > "$POLICY_BAD_FEEDBACK" <<'YAML'
available_reviewers:
  - nathanpayne-claude
  - nathanpayne-codex
default_external_reviewer: nathanpayne-codex
phase_4b_automation:
  enabled: true
  mode: local
feedback_policy:
  mode: surprise
YAML

CODEX_AUTH_CHATGPT="$WORK/codex-auth-chatgpt.json"
CODEX_AUTH_API="$WORK/codex-auth-api.json"
cat > "$CODEX_AUTH_CHATGPT" <<'JSON'
{"auth_mode":"chatgpt"}
JSON
cat > "$CODEX_AUTH_API" <<'JSON'
{"auth_mode":"api_key"}
JSON

CLAUDE_AUTH_PLAN="$WORK/claude-auth-plan.json"
CLAUDE_AUTH_OAUTH_PLAN="$WORK/claude-auth-oauth-plan.json"
CLAUDE_AUTH_API="$WORK/claude-auth-api.json"
cat > "$CLAUDE_AUTH_PLAN" <<'JSON'
{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"max"}
JSON
cat > "$CLAUDE_AUTH_OAUTH_PLAN" <<'JSON'
{"loggedIn":true,"authMethod":"oauth_token","apiProvider":"firstParty","subscriptionType":null}
JSON
cat > "$CLAUDE_AUTH_API" <<'JSON'
{"loggedIn":true,"authMethod":"apiKey","apiProvider":"anthropic","subscriptionType":null}
JSON
export P4B_CODEX_AUTH_FILE="$CODEX_AUTH_CHATGPT"
export P4B_CLAUDE_AUTH_STATUS_FILE="$CLAUDE_AUTH_PLAN"

BIN="$WORK/bin"; mkdir -p "$BIN"

mk_fake() { # mk_fake <name> <body-after-stdin-drain>
  local name="$1"; shift
  { echo '#!/usr/bin/env bash'; echo 'cat >/dev/null 2>&1 || true'; printf '%s\n' "$*"; } > "$BIN/$name"
  chmod +x "$BIN/$name"
}

# codex prints the schema-conformant verdict to stdout (final message)
mk_fake fake-codex-approve \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
mk_fake fake-codex-approve-p2 \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P2\",\"path\":\"x.js\",\"line\":2,\"body\":\"should be handled under stricter policy\"}]}'"
mk_fake fake-codex-approve-risk \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P2\",\"path\":\"x.js\",\"line\":2,\"body\":\"residual risk of stale cache reads after failover\"}]}'"
mk_fake fake-codex-approve-p3 \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P3\",\"path\":\"x.js\",\"line\":2,\"body\":\"cosmetic nit only\"}]}'"
mk_fake fake-codex-approve-2p2 \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P2\",\"path\":\"x.js\",\"line\":2,\"body\":\"first advisory\"},{\"severity\":\"P2\",\"path\":\"y.js\",\"line\":9,\"body\":\"second advisory\"}]}'"
mk_fake fake-codex-approve-p2p3 \
  "printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P2\",\"path\":\"x.js\",\"line\":2,\"body\":\"filed advisory\"},{\"severity\":\"P3\",\"path\":\"y.js\",\"line\":9,\"body\":\"suppressed nit\"}]}'"
mk_fake fake-codex-junk \
  "printf '%s' 'this is not json at all'"
mk_fake fake-codex-usage \
  "printf '%s\n' 'tokens used' >&2
printf '%s\n' '1,234' >&2
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
# Current Codex exposes --ask-for-approval as a global option. The real CLI
# rejects `codex exec --ask-for-approval never ...`, so the adapter pins the
# global flag before the exec subcommand.
mk_fake fake-codex-arg-order \
  "if [ \"\${1:-}\" != '--ask-for-approval' ] || [ \"\${2:-}\" != 'never' ] || [ \"\${3:-}\" != 'exec' ]; then echo BAD-CODEX-ARG-ORDER >&2; exit 8; fi
shift 3
for arg in \"\$@\"; do if [ \"\$arg\" = '--ask-for-approval' ]; then echo STALE-CODEX-EXEC-FLAG >&2; exit 9; fi; done
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"

# claude prints a print-mode JSON envelope with the verdict in .result
mk_fake fake-claude-changes \
  "jq -n --arg r '{\"verdict\":\"CHANGES_REQUESTED\",\"summary\":\"needs work\",\"findings\":[{\"severity\":\"P1\",\"path\":\"x.js\",\"line\":2,\"body\":\"bug\"}]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",total_cost_usd:0}'"
mk_fake fake-claude-approve-usage \
  "jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",usage:{input_tokens:120,output_tokens:30,total_tokens:150}}'"
# Claude-side twin of fake-codex-approve-p2 (#1143): an APPROVED carrying a
# discretionary P2, so the Direction B run reaches the step-9 issue-filing path
# and the identity fences around it are actually exercised.
mk_fake fake-claude-approve-p2-usage \
  "jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"advisory only\",\"findings\":[{\"severity\":\"P2\",\"path\":\"x.js\",\"line\":2,\"body\":\"should be handled under stricter policy\"}]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",usage:{input_tokens:120,output_tokens:30,total_tokens:150}}'"
mk_fake fake-claude-braces \
  "jq -n --arg r 'Here is the verdict:
{\"verdict\":\"CHANGES_REQUESTED\",\"summary\":\"body has braces\",\"findings\":[{\"severity\":\"P1\",\"path\":\"x.js\",\"line\":2,\"body\":\"snippet contains { braces } and stays valid\"}]}
Done.' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",total_cost_usd:0}'"
# #587: a valid verdict object FOLLOWED by prose (with a lone brace char, no
# second object). A naive first-{-to-last-} slice would swallow the trailing
# brace and corrupt the JSON; the string-aware scanner isolates the first
# object. (A trailing balanced OBJECT instead fails closed — see #594.)
mk_fake fake-claude-trailing-braces \
  "jq -n --arg r 'Here is my verdict:
{\"verdict\":\"APPROVED\",\"summary\":\"clean\",\"findings\":[]}
Looks good to me. The } below is just prose.' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",total_cost_usd:0}'"
# #594: two verdict objects (draft then correction) must fail closed, not post
# the first.
mk_fake fake-claude-multi-verdict \
  "jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"draft\",\"findings\":[]}
On reflection:
{\"verdict\":\"CHANGES_REQUESTED\",\"summary\":\"final\",\"findings\":[{\"severity\":\"P1\",\"path\":\"x.js\",\"line\":2,\"body\":\"bug\"}]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\",total_cost_usd:0}'"
mk_fake fake-claude-junk \
  "jq -n '{type:\"result\",result:\"no json here\",session_id:\"t\"}'"


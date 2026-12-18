# shellcheck shell=bash
# tests/phase_4b_automation/01-modes-publication.sh: part 1 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 26-650 follow; concatenated bodies equal the unsplit suite (#3032) ---
# Exact final-command controls use the small and large native bound samples.
# No transport runs here; posted means the formatter's confirmed-POST state.
if [ "${1:-}" = --publication-final-summary-only ]; then
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-final-summary.XXXXXX")"
  trap 'if [ -n "${P4B_TEST_FINAL_SUMMARY_ARTIFACTS:-}" ]; then cp -R "$WORK" "$P4B_TEST_FINAL_SUMMARY_ARTIFACTS"; fi; rm -rf "$WORK"' EXIT
  python3 - "$ORCH" "$WORK" "$2" "$3" <<'PY_FINAL_SUMMARY'
from pathlib import Path
import hashlib
import json
import os
import signal
import subprocess
import sys
import time

source_path, work, small, large = map(Path, sys.argv[1:])
for name, raw in [("small-bound.json", small), ("large-bound.json", large)]:
    (work / name).write_bytes(raw.read_bytes())
source = source_path.read_text()
tail = source[source.index("# --- emit machine-readable summary"):]
def extract(name):
    start = source.index(name + "() {")
    return source[start:source.index("\n}\n", start) + 3]
helpers = "\n".join(extract(name) for name in
                    ["p4b_unposted_verdict_summary", "admin_override_summary"])
prefix = "printf '%s\\n' \"$P4B_VALIDATED_VERDICT\" | jq -s \\\n"
guard = ('  if length == 1 and (.[0] | type == "object") then .[0]\n'
         '  else error("expected exactly one validated verdict object") end\n'
         '  | . as $validated_verdict\n  | {')
legacy = tail
if tail.startswith("# --- emit machine-readable summary") and prefix in tail:
    assert tail.count(prefix) == 1 and tail.count(guard) == 1
    legacy = tail.replace(prefix, 'jq -n \\\n', 1).replace(guard, '  {', 1)
    legacy = legacy.replace('  --argjson review_posted ',
        '  --argjson validated_verdict "$P4B_VALIDATED_VERDICT" \\\n  --argjson review_posted ', 1)
lost = tail.replace('{validated_verdict: $validated_verdict}',
                    '{validated_verdict: ($validated_verdict | .findings = [])}', 1)
assert lost != tail
setup = r'''#!/usr/bin/env bash
set -euo pipefail
P4B_VALIDATED_VERDICT=$(cat "$1")
P4B_VERDICT_EVIDENCE_FILE=''; P4B_VERDICT_EVIDENCE_ERROR=''
PR=2790; REPO=o/r; HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
DIRECTION='claude->codex'; REVIEWER=nathanpayne-codex; ADAPTER=codex
VERDICT=CHANGES_REQUESTED; REVIEW_ACKNOWLEDGMENT=''; TOKEN_COUNT=''; USAGE_SOURCE=''
ADAPTER_TIMEOUT=3; EFFECTIVE_EFFORT=''; FINDINGS_COUNT=1
P4B_ROUND_CAP_JSON='{"cap":10,"rounds":0}'; ENABLED_VIA=fixture
ADMIN_OVERRIDDEN='[]'; ADMIN_OVERRIDE_QUOTE=''; ADMIN_OVERRIDE_SET=false; EXIT_CODE=1
if [ "$2" = dry ]; then DRY_RUN=true; REVIEW_POSTED=false; else DRY_RUN=false; REVIEW_POSTED=true; fi
'''
scripts = {}
for name, body in [("actual", tail), ("argv-inverse", legacy), ("finding-loss-inverse", lost)]:
    script = work / (name + ".sh")
    script.write_text(setup + helpers + "\n" + body)
    scripts[name] = script
(work / "source-proof.json").write_text(json.dumps({
    "source_sha256": hashlib.sha256(source.encode()).hexdigest(),
    "exact_tail_sha256": hashlib.sha256(tail.encode()).hexdigest(),
    "same_scalar_bindings_and_filter": True}, indent=2))
results = []
def invoke(label, variant, raw, context):
    started = time.monotonic()
    process = subprocess.Popen(['bash', str(scripts[variant]), str(raw), context],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise
    (work / (label + ".stdout")).write_bytes(stdout)
    (work / (label + ".stderr")).write_bytes(stderr)
    results.append({"label": label, "pid": process.pid, "pgid": process.pid,
                    "exit": process.returncode, "duration_seconds": time.monotonic() - started})
    (work / "results.json").write_text(json.dumps(results, indent=2))
    return process.returncode, stdout, stderr
def complete(raw, context, result):
    code, stdout, stderr = result
    assert code == 1 and stdout and not stderr, (context, code, stderr[:300])
    document = json.loads(stdout)
    assert document["review_posted"] == (context == "posted")
    assert document["dry_run"] == (context == "dry")
    assert document["verdict"] == "CHANGES_REQUESTED" and document["findings_count"] == 1
    assert document["review_acknowledgment"] == "" and document["usage_source"] is None
    assert "validated_verdict_path" not in document
    if context == "dry":
        assert document["validated_verdict"] == json.loads(raw.read_bytes()), "lost raw finding/object"
    else:
        assert "validated_verdict" not in document
    return stdout, stderr
for context in ["dry", "posted"]:
    actual = invoke("small-" + context, "actual", small, context)
    reference = invoke("small-reference-" + context, "argv-inverse", small, context)
    assert complete(small, context, actual) == complete(small, context, reference), "small terminal bytes changed"
    complete(large, context, invoke("large-" + context, "actual", large, context))
    inverse = invoke("large-argv-inverse-" + context, "argv-inverse", large, context)
    assert inverse[0] != 0 and not inverse[1] and b'Argument list too long' in inverse[2], "argv inverse did not discriminate"
for name, content in [("empty", ""), ("malformed", "{"), ("multiple", "{}\n{}\n"), ("scalar", "null")]:
    raw = work / (name + ".json")
    raw.write_text(content)
    for context in ["dry", "posted"]:
        code, stdout, _ = invoke(name + "-" + context, "actual", raw, context)
        assert code != 0 and not stdout, (name, context, "invalid final stream accepted")
try:
    complete(small, "dry", invoke("lost-findings", "finding-loss-inverse", small, "dry"))
except AssertionError as error:
    assert str(error) == "lost raw finding/object", error
else:
    raise AssertionError("finding-loss inverse escaped complete-object assertion")
print("Final summary controls: complete large dry/posted objects, exact small byte parity, eight invalid streams and argv/finding-loss inverses passed")
PY_FINAL_SUMMARY
  exit 0
fi

# #2790: exact source functions exercise every unpublished-summary consumer.
# Pure fixture controls only; no adapter, provider, credentials or library mutation.
if [ "${1:-}" = --publication-summary-only ]; then
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-summary-test.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  python3 - "$ROOT" "$ORCH" "$WORK" <<'PY_SUMMARY'
from pathlib import Path
import hashlib
import json
import os
import signal
import subprocess
import sys

root, source_path, work = map(Path, sys.argv[1:])
source = source_path.read_text()
names = ["p4b_unposted_verdict_summary", "admin_override_summary", "p4b_die_diagnostic",
         "fall_back_to_manual", "hold_for_external_review", "stop_for_human_tiebreaker",
         "round_cap_evidence_error", "round_cap_stop", "stop_for_barrier_error"]
def extract(name):
    start = source.index(name + "() {")
    return source[start:source.index("\n}\n", start) + 3]
functions = work / "functions.sh"
functions.write_text("\n".join(map(extract, names)))
(work / "extraction.json").write_text(json.dumps({name: hashlib.sha256(extract(name).encode()).hexdigest() for name in names}))
harness = work / "harness.sh"
harness.write_text(r'''#!/usr/bin/env bash
set -euo pipefail
. "$1"
raw_file=$2; scenario=$3; fault=$4
P4B_VALIDATED_VERDICT=$(cat "$raw_file")
P4B_VERDICT_EVIDENCE_FILE="$raw_file"; P4B_VERDICT_EVIDENCE_ERROR=''
REVIEW_POSTED=false; DRY_RUN=false
PR=2790; REPO=o/r; HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REVIEWER=nathanpayne-codex; ADAPTER=codex; DIRECTION='claude->codex'; ENABLED_VIA=fixture
ADMIN_OVERRIDDEN='[]'; ADMIN_OVERRIDE_SET=false; ADMIN_OVERRIDE_QUOTE=''
P4B_ROUND_WHERE=pre-post; P4B_ROUND_CAP_JSON='{"cap":10,"rounds":0}'
HANDOFF=/fixture/no-handoff
p4b_warn() { printf '%s\n' "$*" >&2; }
revalidate_codex_request_budget_authority() { :; }
require_feedback_accounted() { :; }
p4b_acct_on() { return 1; }
cleanup_pre_post_refusal_side_effects() { :; }
release_round_reservation() { :; }
bad_summary_producer() {
  case "${fault#*-}" in
    empty) : ;;
    malformed) printf '{' ;;
    multiple) printf '{}\n{}\n' ;;
    scalar) printf 'null\n' ;;
    failed) printf '{}\n'; printf 'injected producer failure\n' >&2; return 23 ;;
  esac
}
case "$fault" in
  evidence-*) p4b_unposted_verdict_summary() { bad_summary_producer; } ;;
  admin-*) admin_override_summary() { bad_summary_producer; } ;;
esac
payload='{"decision":"error","reason":"fixture refusal","retry_after":30}'
case "$scenario" in
  raw) p4b_unposted_verdict_summary ;;
  admin) admin_override_summary ;;
  diagnostic) p4b_die_diagnostic 3 'fixture refusal' ;;
  manual) fall_back_to_manual 'fixture refusal' ;;
  manual-admin)
    ADMIN_OVERRIDDEN='["fixture-tripwire"]'; ADMIN_OVERRIDE_SET=true; ADMIN_OVERRIDE_QUOTE='fixture quote'
    fall_back_to_manual 'fixture refusal' ;;
  hold) hold_for_external_review "$payload" ;;
  human) stop_for_human_tiebreaker "$payload" ;;
  round-error) round_cap_evidence_error 'fixture refusal' ;;
  round-hold) round_cap_stop 6 fixture-state 'fixture refusal' pre-post ;;
  budget) stop_for_barrier_error "$payload" ;;
esac
''')
results = []
def invoke(label, args, expected=None):
    process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=30)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise
    (work / (label + ".stdout")).write_bytes(stdout)
    (work / (label + ".stderr")).write_bytes(stderr)
    results.append({"label": label, "argv": args, "pid": process.pid,
                    "pgid": process.pid, "exit": process.returncode})
    (work / "results.json").write_text(json.dumps(results, indent=2))
    if expected is not None:
        assert process.returncode == expected, (label, process.returncode, stderr[:300])
    return process.returncode, stdout

expected_exits = {"raw": 0, "admin": 0, "diagnostic": 0, "manual": 4,
                  "manual-admin": 8, "hold": 6, "human": 8, "round-error": 10,
                  "round-hold": 6, "budget": 10}
diff = work / "review.diff"
diff.write_bytes(b'diff --git a/x.js b/x.js\n+true\n')
digest = hashlib.sha256(diff.read_bytes()).hexdigest()
metadata = work / "input.json"
metadata.write_text(json.dumps({"head_sha": "a" * 40, "base_sha": "b" * 40,
    "merge_base_sha": "b" * 40, "diff_sha256": digest,
    "head_transitions_sha256": hashlib.sha256(b'[]').hexdigest()}))
policy = work / "policy.yml"
policy.write_text("phase_4b_automation:\n  enabled: true\n")
os.environ["MERGEPATH_REVIEW_POLICY_PATH"] = str(policy)
for size, length in [("small", 128), ("large", 1280 * 1024)]:
    model = work / (size + "-model.json")
    model.write_text(json.dumps({"verdict": "CHANGES_REQUESTED", "summary": "fixture summary",
        "findings": [{"severity": "P1", "path": "x.js", "line": 1, "body": "retained finding " + "x" * length}],
        "usage": None, "cli_version": None}))
    bind = ['bash', '-c', '. "$1"; . "$2"; value=$(cat "$3"); '
        'p4b_validate_verdict "$value" && p4b_bind_input "$4" "$5" "$5" "$value"', 'bind',
        str(root / 'scripts/phase-4b/lib.sh'), str(root / 'scripts/phase-4b/immutable-input.sh'),
        str(model), str(metadata), str(diff)]
    _, bound = invoke(size + "-actual-binding", bind, 0)
    raw_file = work / (size + "-bound.json")
    raw_file.write_bytes(bound)
    expected = json.loads(bound)
    assert expected["review_input"]["diff_sha256"] == digest
    for scenario, code in expected_exits.items():
        _, stdout = invoke(size + "-" + scenario,
            ['bash', str(harness), str(functions), str(raw_file), scenario, 'none'], code)
        document = json.loads(stdout)
        assert document["validated_verdict"] == expected, (size, scenario, "lost raw evidence")
        assert document["validated_verdict_path"] == str(raw_file)
        if scenario not in ("raw", "admin"):
            assert document["review_posted"] is False
        if scenario not in ("raw", "admin", "diagnostic"):
            assert document["verdict"] is None
small = work / "small-bound.json"
for name, content in [("malformed", "{"), ("whitespace", " \n"),
                      ("multiple", "{}\n{}\n"), ("scalar", "null")]:
    sample = work / (name + ".json")
    sample.write_text(content)
    code, stdout = invoke("raw-negative-" + name,
        ['bash', str(harness), str(functions), str(sample), 'raw', 'none'])
    assert code != 0 and not stdout, (name, "raw stream accepted")
for name in ["empty", "malformed", "multiple", "scalar", "failed"]:
    code, stdout = invoke("evidence-negative-" + name,
        ['bash', str(harness), str(functions), str(small), 'admin', 'evidence-' + name])
    assert code != 0 and not stdout, (name, "evidence stream accepted")
    for scenario in expected_exits.keys() - {"raw", "admin"}:
        code, stdout = invoke("admin-negative-" + scenario + "-" + name,
            ['bash', str(harness), str(functions), str(small), scenario, 'admin-' + name])
        assert code != 0 and not stdout, (name, scenario, "admin stream accepted")
print("Publication summary controls: 20 complete-object positives and 49 invalid/failed-stream negatives passed")
PY_SUMMARY
  exit 0
fi

# Pure rc-7 description controls (#939): expected under 5s, no orchestrator,
# adapter, credentials or network. Mutation validation uses only this mode.
if [ "${1:-}" = --status-description-only ]; then
  command -v jq >/dev/null 2>&1 || { echo 'ERROR: jq required' >&2; exit 1; }
  LIB="${P4B_TEST_STATUS_DESCRIPTION_LIB:-$LIB}"
  # shellcheck disable=SC1090
  . "$LIB"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-status-description.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  base=$(jq -nc --arg head "$head" '{head_sha:$head,
    review:{endpoint:"reviews",submitted_at:"2026-06-04T00:00:06Z"},
    probe:{observed:"awaiting-summary",context_state:"success",
      context_updated_at:"2026-06-04T00:00:07Z",context_description:"Review completed"}}')
  n=0
  status_description_expect() {
    local want=$1 label=$2 json=$3 rc=0 actual
    actual=$(p4b_barrier_class_coderabbit "$head" "${4:-7}" "$json") || rc=$?
    [ "$rc" -eq 0 ] && [ "$actual" = "$want" ] \
      || { echo "FAIL: #939 $label: rc=$rc actual=$actual want=$want" >&2; exit 1; }
    n=$((n + 1))
  }
  for description in '' ' ' 'Review complete' 'Review completed' '  REVIEW COMPLETED  ' $'\n  \n' $'\n Review completed \n'; do
    status_description_expect reported "accepted '$description'" "$(jq -c --arg d "$description" '.probe.context_description=$d' <<<"$base")"
  done
  for description in 'Review rate limited' 'Review in progress' 'Review queued' \
      'No review completed' 'Review completely skipped' \
      'Review complete — 0 files reviewed' 'Review completed.' 'new vendor wording'; do
    status_description_expect not-yet "rejected '$description'" "$(jq -c --arg d "$description" '.probe.context_description=$d' <<<"$base")"
  done
  for value in null true 1 '[]' '{}'; do
    status_description_expect not-yet "nonstring $value" "$(jq -c --argjson d "$value" '.probe.context_description=$d' <<<"$base")"
  done
  status_description_expect not-yet legacy-missing "$(jq -c 'del(.probe.context_description)' <<<"$base")"
  for observed in paused in_progress unknown ''; do
    status_description_expect not-yet "observed $observed" "$(jq -c --arg o "$observed" '.probe.observed=$o' <<<"$base")"
  done
  status_description_expect rate-limited adverse-refusal "$(jq -c '.probe.observed="rate_limit"' <<<"$base")"
  status_description_expect reported terminal "$(jq -c '.probe.observed="terminal"' <<<"$base")"
  for filter in '.head_sha="old"' '.review.endpoint="issues"' 'del(.review)' \
      '.probe.context_state="pending"' '.probe.context_state=null' \
      '.probe.context_updated_at="2026-06-04T00:00:05Z"' \
      '.probe.context_updated_at="invalid"' 'del(.probe.context_updated_at)' \
      'del(.review.submitted_at)'; do
    status_description_expect not-yet "$filter" "$(jq -c "$filter" <<<"$base")"
  done
  status_description_expect reported same-second "$(jq -c '.probe.context_updated_at=.review.submitted_at' <<<"$base")"
  status_description_expect not-yet polling "$base" 4
  status_description_expect escalate infrastructure "$base" 3
  status_description_expect escalate summary-finding "$base" 2
  status_description_expect not-yet malformed '{'
  # Inject only the description projection after successful positive controls.
  # An extraction error cannot become the optional-empty description escape.
  real_jq=$(command -v jq)
  jq() {
    if [ "${1:-}" = -er ] && [ "${2:-}" = '.probe.context_description | select(type == "string") | . + "."' ]; then
      case "$description_decode_mode" in
        failed-empty) return 3 ;;
        zero-empty) return 0 ;;
        failed-output) printf 'Review completed.'; return 3 ;;
        zero-no-suffix) printf 'Review completed'; return 0 ;;
      esac
    fi
    "$real_jq" "$@"
  }
  for description_decode_mode in failed-empty zero-empty failed-output zero-no-suffix; do
    status_description_expect not-yet "description extraction $description_decode_mode" "$base"
  done
  unset -f jq
  status_description_expect reported description-extraction-recovered "$base"
  # Source fresh shells so a previous helper definition cannot mask absent or
  # partially propagated helpers. Neither fixture invokes the orchestrator.
  mkdir -p "$WORK/scripts/phase-4b" "$WORK/scripts/lib"
  cp "$LIB" "$WORK/scripts/phase-4b/lib.sh"
  for helper in missing partial; do
    if [ "$helper" = partial ]; then
      printf '%s\n' 'crw_status_description_permits_clearance() { return 0; }' >"$WORK/scripts/lib/coderabbit-fence.sh"
    fi
    actual=$(bash -c '. "$1"; p4b_barrier_class_coderabbit "$2" 7 "$3"' bash "$WORK/scripts/phase-4b/lib.sh" "$head" "$base")
    [ "$actual" = not-yet ] || { echo "FAIL: #939 $helper helper granted $actual" >&2; exit 1; }
    n=$((n + 1))
  done
  echo "Results: $n passed, 0 failed (#939 pure status-description controls)"
  exit 0
fi

# Focused PR-policy tuple reads (#1523): expected under 2s, no adapter,
# credentials or network. This mode is also run by the ordinary suite.
if [ "${1:-}" = --policy-tuple-only ]; then
  command -v jq >/dev/null 2>&1 || { echo 'ERROR: jq required' >&2; exit 1; }
  LIB="${P4B_TEST_POLICY_TUPLE_LIB:-$LIB}"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-policy-tuple.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  # shellcheck source=../scripts/lib/gh-api-scalar.sh
  . "$ROOT/scripts/lib/gh-api-scalar.sh"
  # shellcheck source=../scripts/phase-4b/lib.sh
  . "$LIB"
  # Stub only the network edge. Run the real scalar reader, jq projection
  # and tuple validator; record requests across command substitutions.
  gh() {
    [ "$#" -eq 4 ] && [ "$1" = api ] \
      && [ "$2" = repos/owner/repo/pulls/1523 ] && [ "$3" = --jq ] || return 99
    local count
    count=$(cat "$WORK/count")
    count=$((count + 1))
    printf '%s\n' "$count" >"$WORK/count"
    if [ "$CASE_MODE" = failure ] || { [ "$CASE_MODE" = transient ] && [ "$count" -eq 1 ]; }; then
      printf '{"message":"fixture temporary failure"}\n'
      printf 'gh: fixture temporary failure (HTTP 503)\n' >&2
      return 1
    fi
    case "$CASE_MODE" in
      malformed) printf '{' ;;
      blank) : ;;
      *) jq -c "$4" "$WORK/pr.json" ;;
    esac
  }
  printf '%s\n' '{"head":{"sha":"aaaa"},"base":{"ref":"main","sha":"bbbb","repo":{"default_branch":"main"}}}' >"$WORK/valid.json"
  cp "$WORK/valid.json" "$WORK/pr.json"
  expected='{"head_sha":"aaaa","base_ref":"main","base_sha":"bbbb","default_branch":"main"}'
  CASE_MODE=transient
  printf '0\n' >"$WORK/count"
  out='' rc=0
  out=$(p4b_pr_policy_tuple owner/repo 1523 2>"$WORK/error") || rc=$?
  [ "$rc" -eq 1 ] && [ -z "$out" ] && [ "$(cat "$WORK/count")" -eq 1 ] \
    && grep -Fq '[gh-api-scalar] ERROR: could not read PR policy tuple for owner/repo#1523' "$WORK/error" \
    && grep -Fq 'HTTP 503' "$WORK/error" \
    || { echo 'FAIL: tuple transport failure was retried, leaked stdout or lost its scalar-reader diagnostic' >&2; exit 1; }
  out=$(p4b_pr_policy_tuple owner/repo 1523)
  [ "$out" = "$expected" ] && [ "$(cat "$WORK/count")" -eq 2 ] \
    || { echo 'FAIL: independent tuple read did not recover' >&2; exit 1; }
  echo 'PASS: one failed tuple read is empty/nonzero; the next independent invocation succeeds'
  CASE_MODE=failure
  for attempt in 1 2; do
    out='' rc=0
    out=$(p4b_pr_policy_tuple owner/repo 1523 2>"$WORK/error") || rc=$?
    [ "$rc" -eq 1 ] && [ -z "$out" ] \
      || { echo "FAIL: persistent failure $attempt became tuple data" >&2; exit 1; }
  done
  [ "$(cat "$WORK/count")" -eq 4 ] || { echo 'FAIL: persistent reads changed request count' >&2; exit 1; }
  echo 'PASS: persistent tuple failures stay empty/nonzero with one request per invocation'
  for CASE_MODE in malformed blank; do
    out='' rc=0
    out=$(p4b_pr_policy_tuple owner/repo 1523 2>"$WORK/error") || rc=$?
    [ "$rc" -eq 1 ] && [ -z "$out" ] \
      || { echo "FAIL: $CASE_MODE tuple accepted" >&2; exit 1; }
  done
  CASE_MODE=valid
  for field in '.head.sha' '.base.ref' '.base.sha' '.base.repo.default_branch'; do
    for value in null '""' 1 '[]' '{}'; do
      jq "$field = $value" "$WORK/valid.json" >"$WORK/pr.json"
      out='' rc=0
      out=$(p4b_pr_policy_tuple owner/repo 1523 2>"$WORK/error") || rc=$?
      [ "$rc" -eq 1 ] && [ -z "$out" ] \
        || { echo "FAIL: tuple field $field accepted $value" >&2; exit 1; }
    done
  done
  echo 'PASS: malformed/blank tuples and all four null, empty or non-string fields refuse'
  cp "$WORK/valid.json" "$WORK/pr.json"
  before=$(cat "$WORK/count")
  out='' rc=0
  out=$(unset -f gh_api_scalar; p4b_pr_policy_tuple owner/repo 1523 2>"$WORK/error") || rc=$?
  [ "$rc" -eq 1 ] && [ -z "$out" ] && [ "$(cat "$WORK/count")" -eq "$before" ] \
    || { echo 'FAIL: missing shared reader allowed a tuple read' >&2; exit 1; }
  echo 'PASS: unavailable shared reader fails closed before any request'
  echo 'test_phase_4b_policy_tuple: 4 groups passed (26 reads, including 20 field controls)'
  exit 0
fi

# Bounded barrier/probe regressions (#2120): expected about 12s, no
# orchestrator, adapter CLI, credentials or network. Use an outer 30s timeout.
if [ "${1:-}" = --rate-limit-only ]; then
  command -v jq >/dev/null 2>&1 || { echo 'ERROR: jq required' >&2; exit 1; }
  LIB="${P4B_TEST_RATE_LIMIT_LIB:-$LIB}"
  ORCH="${P4B_TEST_RATE_LIMIT_ORCH:-$ORCH}"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/p4b-rate-limit.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  # shellcheck source=../scripts/phase-4b/lib.sh
  . "$LIB"
  HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  CX_ENABLED=true CX_RC=1 CR_RC=7 ELAPSED=0
  BUDGET_STATE=exhausted BUDGET_RC=0 STOPS_STATE=clear
  TERMINAL_STATE=none TERMINAL_RC=0 SUBSTITUTE=true
  CR_JSON="$(jq -nc --arg h "$HEAD" '{head_sha:$h,probe:{observed:"rate_limit"}}')"
  # Stub transport/budget observations only; execute the production barrier,
  # classifier, ceiling routing, generation and governing-tuple comparators.
  p4b_policy_block_field() {
    case "$1:$2" in
      codex:enabled) printf '%s' "$CX_ENABLED" ;;
      codex:allow_phase_4b_substitute) printf '%s' "$SUBSTITUTE" ;;
      coderabbit:enabled) printf true ;;
    esac
  }
  p4b_codex_timeout_determination() { printf '{"state":"absent"}'; return 1; }
  p4b_codex_request_budget_state() {
    jq -nc --arg s "$BUDGET_STATE" --arg h "$HEAD" \
      '{state:$s,governing_tuple:{head_sha:$h,base_sha:"base"},policy_fingerprint:"1-2",request_generation:[1,2,3,4,5]}'
    return "$BUDGET_RC"
  }
  p4b_codex_terminal_resample() {
    jq -nc --arg s "$TERMINAL_STATE" '{state:$s}'
    return "$TERMINAL_RC"
  }
  p4b_codex_human_stops() {
    jq -nc --arg s "$STOPS_STATE" --arg h "$HEAD" \
      '{state:$s,stops:(if $s == "stop" then ["blocking-review-budget"] else [] end),governing_tuple:{head_sha:$h,base_sha:"base"},policy_fingerprint:"1-2"}'
  }
  p4b_codex_available_authority_revalidate() { printf '{}'; }
  gh_api_scalar() { printf '%s' "$HEAD"; }
  p4b_barrier_note_pending() { printf '%s' "$ELAPSED"; }
  p4b_barrier_clear_pending() { :; }
  p4b_barrier_budget_seconds() { printf 100; }
  p4b_barrier_maybe_trigger() { printf skipped; }
  p4b_barrier_maybe_resume() { printf skipped; }
  p4b_barrier_coderabbit_carryforward() { return 1; }
  # The provider delegates receive different values within this subshell.
  barrier_case() (
    # Override the transport launcher via tiny delegates, not gate logic.
    printf '#!/bin/sh\nexit %s\n' "$CX_RC" >"$WORK/codex"
    printf '#!/bin/sh\nprintf "%%s\\n" "$P4B_TEST_JSON"\nexit %s\n' "$CR_RC" >"$WORK/coderabbit"
    chmod +x "$WORK/codex" "$WORK/coderabbit"
    export P4B_CODEX_REVIEW_CHECK="$WORK/codex" P4B_CODERABBIT_WAIT="$WORK/coderabbit"
    export P4B_TEST_JSON="$CR_JSON"
    p4b_same_head_barrier owner/repo 1296 "$HEAD" nathanpayne-claude true
  )
  FAIL=0 COUNT=0
  expect_case() {
    local label="$1" expected="$2" predicate="$3" out rc=0
    COUNT=$((COUNT + 1))
    out="$(barrier_case)" || rc=$?
    if [ "$rc" = "$expected" ] && jq -e "$predicate" <<<"$out" >/dev/null; then
      printf 'PASS: %s\n' "$label"
    else
      printf 'FAIL: %s (rc=%s expected=%s) %s\n' "$label" "$rc" "$expected" "$out"
      FAIL=$((FAIL + 1))
    fi
  }
  expect_case 'spent 5/5 request ceiling, no human stop' 0 '.decision == "open" and .codex == "waived" and .codex_evidence == "request-ceiling" and .coderabbit == "rate-limited"'
  CX_ENABLED=false
  expect_case 'Codex disabled, bare rate limit' 0 '.decision == "open" and .codex == "disabled" and .coderabbit == "rate-limited"'
  SUBSTITUTE=false
  expect_case 'Codex disabled with substitute forbidden' 2 '.decision == "escalate"'
  SUBSTITUTE=true
  CX_ENABLED=true CX_RC=0
  expect_case 'Codex reported, bare rate limit' 0 '.decision == "open" and .codex == "reported"'
  # #1635: missing scalar reader changes diagnostics, never authority.
  CX_RC=0
  missing_reader_out=""
  missing_reader_rc=0
  missing_reader_out="$(unset -f gh_api_scalar; barrier_case)" || missing_reader_rc=$?
  COUNT=$((COUNT + 1))
  if [ "$missing_reader_rc" = 4 ] && jq -e \
      '.decision == "error" and .codex == "escalate" and .codex_evidence == "scalar-reader-unavailable" and .request_budget.reason == "scalar-reader-unavailable"' \
      <<<"$missing_reader_out" >/dev/null; then
    printf 'PASS: reported Codex with missing scalar reader fails closed truthfully\n'
  else
    printf 'FAIL: missing scalar reader (rc=%s) %s\n' "$missing_reader_rc" "$missing_reader_out"
    FAIL=$((FAIL + 1))
  fi
  # A present reader that fails keeps the existing head-read-failed result.
  missing_reader_rc=0
  missing_reader_out="$(gh_api_scalar() { return 1; }; barrier_case)" || missing_reader_rc=$?
  COUNT=$((COUNT + 1))
  if [ "$missing_reader_rc" = 4 ] && jq -e \
      '.decision == "error" and .codex_evidence == "head-read-failed"' \
      <<<"$missing_reader_out" >/dev/null; then
    printf 'PASS: reported Codex unreadable head retains its diagnostic\n'
  else
    printf 'FAIL: unreadable head diagnostic (rc=%s) %s\n' "$missing_reader_rc" "$missing_reader_out"
    FAIL=$((FAIL + 1))
  fi
  CX_RC=2 BUDGET_STATE=available
  expect_case 'account-blocked Codex with available budget' 0 '.decision == "open" and .codex == "waived"'
  CX_RC=1
  expect_case 'Codex still running owns pending wait' 1 '.decision == "pending" and .codex == "not-yet" and .trigger == "skipped" and .resume == "skipped"'
  ELAPSED=100
  expect_case 'Codex wait exhausted retains truthful refusal reason' 2 '.decision == "escalate" and (.reason | contains("rate limited"))'
  BUDGET_STATE=final-request-pending TERMINAL_STATE=timeout
  expect_case 'final request finishes with timeout waiver' 0 '.decision == "open" and .codex_evidence == "timeout"'
  TERMINAL_STATE=none
  expect_case 'final wait expires with no human stop' 0 '.decision == "open" and .codex_evidence == "request-ceiling-final-wait"'
  STOPS_STATE=stop
  expect_case 'final wait expires with human stop' 3 '.decision == "human-tiebreaker"'
  STOPS_STATE=clear TERMINAL_STATE=unsafe TERMINAL_RC=2
  expect_case 'final finishing evidence unreadable' 4 '.decision == "error"'
  TERMINAL_STATE=timeout TERMINAL_RC=0 SUBSTITUTE=false
  expect_case 'late timeout with substitute disabled' 2 '.decision == "escalate"'
  TERMINAL_STATE=none SUBSTITUTE=true
  ELAPSED=0 BUDGET_STATE=exhausted STOPS_STATE=stop
  expect_case 'spent ceiling with human stop' 3 '.decision == "human-tiebreaker"'
  STOPS_STATE=clear BUDGET_STATE=unreadable BUDGET_RC=2
  expect_case 'unreadable budget evidence' 4 '.decision == "error"'
  BUDGET_STATE=exhausted BUDGET_RC=0 STOPS_STATE=unsafe
  expect_case 'unreadable human-stop evidence' 4 '.decision == "error"'
  STOPS_STATE=clear
  BUDGET_STATE=available BUDGET_RC=0 CX_RC=3
  expect_case 'Codex diagnostic escalation' 2 '.decision == "escalate"'
  CX_RC=2 SUBSTITUTE=false
  expect_case 'substitute disabled remains escalation' 2 '.decision == "escalate"'
  SUBSTITUTE=true CX_ENABLED=false CR_RC=2
  expect_case 'masked blocking finding still escalates' 2 '.decision == "escalate" and .coderabbit == "escalate"'
  CR_RC=7
  CR_JSON='{"head_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","probe":{"observed":"rate_limit"}}'
  expect_case 'provider head drift still escalates' 2 '.decision == "escalate" and .coderabbit == "drift"'
  CR_JSON="$(jq -nc --arg h "$HEAD" '{head_sha:$h,probe:{observed:"paused"}}')"
  expect_case 'pause remains pending' 1 '.decision == "pending" and .coderabbit == "not-yet"'
  # Execute the real waiter predicates to establish the bare-refusal premise.
  eval "$(grep -E '^(CR_SUMMARY_BENIGN_STANZA_RE|CR_PRE_MERGE_BLOCK_START|CR_PRE_MERGE_BLOCK_END|RATE_LIMIT_MARKER|PAUSED_MARKER|IN_PROGRESS_MARKER|SUMMARY_MARKER)=' "$ROOT/scripts/coderabbit-wait.sh")"
  # shellcheck source=../scripts/lib/coderabbit-fence.sh
  . "$ROOT/scripts/lib/coderabbit-fence.sh"
  awk '/^# BEGIN coderabbit_summary_helpers$/{f=1;next} /^# END coderabbit_summary_helpers$/{f=0} f' "$ROOT/scripts/coderabbit-wait.sh" >"$WORK/summary"
  awk '/^# BEGIN coderabbit_rate_limit_marker_guard$/{f=1;next} /^# END coderabbit_rate_limit_marker_guard$/{f=0} f' "$ROOT/scripts/coderabbit-wait.sh" >"$WORK/guard"
  # shellcheck disable=SC1090
  . "$WORK/summary"
  # shellcheck disable=SC1090
  . "$WORK/guard"
  for notice in '> [!WARNING]
> ## Review limit reached
> Included review quota exhausted.' '<!-- This is an auto-generated comment: rate limited by coderabbit.ai -->
Fair Usage Limits: 0 included reviews remain.'; do
    observed="$(crw_provider_owned_refusal_class "$notice")"
    [ "$observed" = rate_limit ]
    guard_rc=0
    crw_rate_limit_masks_blocking_marker "$observed" "$notice" "$HEAD" || guard_rc=$?
    [ "$guard_rc" = 1 ]
    CR_JSON="$(jq -nc --arg h "$HEAD" --arg o "$observed" '{head_sha:$h,probe:{observed:$o}}')"
    expect_case 'recognized quota refusal, Codex disabled' 0 '.decision == "open" and .coderabbit == "rate-limited"'
    masked="$notice
_⚠️ Potential issue_
Blocking finding on this head."
    crw_rate_limit_masks_blocking_marker "$observed" "$masked" "$HEAD"
    CR_RC=2
    expect_case 'recognized quota refusal masking blocking marker' 2 '.decision == "escalate" and .coderabbit == "escalate"'
    CR_RC=7
  done
  guard_rc=0
  crw_provider_owned_refusal_class '<!-- This is an auto-generated comment: quota exhausted by coderabbit.ai -->' >/dev/null || guard_rc=$?
  [ "$guard_rc" = 1 ]
  # Render the production review-body block directly: no fake POST or adapter.
  awk '/^  if \[ "\$BARRIER_CODERABBIT_RATE_LIMITED" = true \]; then$/{f=1} f {print} f && /^  fi$/{exit}' "$ORCH" >"$WORK/body-note"
  [ -s "$WORK/body-note" ]
  export BARRIER_CODERABBIT_RATE_LIMITED=true
  # shellcheck disable=SC1090
  note="$(. "$WORK/body-note")"
  COUNT=$((COUNT + 1))
  if [[ "$note" == *'CodeRabbit was **rate limited**'* ]] \
     && [[ "$note" == *'independent Phase 4b adapter review'* ]] \
     && [[ "$note" != *"Codex's head-pinned report"* ]]; then
    printf 'PASS: production narration records refusal without inventing a Codex report\n'
  else
    printf 'FAIL: production narration: %s\n' "$note"
    FAIL=$((FAIL + 1))
  fi
  printf '%s cases, %s failures\n' "$COUNT" "$FAIL"
  [ "$FAIL" = 0 ]
  # Full production --probe selection, including heading-only quota notices.
  bash "$ROOT/tests/test_coderabbit_wait_status_probe.sh" --phase4b-quota-only
  exit
fi


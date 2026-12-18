# shellcheck shell=bash
# tests/phase_4b_automation/05-lib-reviewer-selection.sh: part 5 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 2542-3304 follow; concatenated bodies equal the unsplit suite (#3032) ---
# --- end #1261 approval acknowledgment regression ---------------------------


echo "lib.sh — reviewer selection"
# ===========================================================================
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"
# shellcheck source=../scripts/phase-4b/lib.sh
. "$LIB"
# p4b_codex_timeout_determination uses the orchestrator's hard-required shaped
# scalar reader for its final live-head fence.
# shellcheck source=../scripts/lib/gh-api-scalar.sh
. "$ROOT/scripts/lib/gh-api-scalar.sh"

r="$(p4b_select_reviewer claude || true)"
[ "$r" = "nathanpayne-codex" ] && pass "author=claude selects nathanpayne-codex (default external)" \
  || fail "author=claude -> '$r' (expected nathanpayne-codex)"

r="$(p4b_select_reviewer codex || true)"
[ "$r" = "nathanpayne-claude" ] && pass "author=codex rotates off default to nathanpayne-claude" \
  || fail "author=codex -> '$r' (expected nathanpayne-claude)"

r="$(p4b_select_reviewer Codex || true)"
[ "$r" = "nathanpayne-claude" ] && pass "author=Codex normalizes case before reviewer selection" \
  || fail "author=Codex -> '$r' (expected nathanpayne-claude)"

export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_CURSOR_FIRST"
r="$(p4b_select_reviewer codex || true)"
[ "$r" = "nathanpayne-claude" ] && pass "author=codex skips unsupported reviewer when a supported adapter exists" \
  || fail "cursor-first author=codex -> '$r' (expected nathanpayne-claude)"
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"

export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_STALE_DEFAULT"
r="$(p4b_select_reviewer cursor || true)"
[ "$r" = "nathanpayne-claude" ] && pass "stale default_external_reviewer is ignored unless listed in available_reviewers" \
  || fail "stale-default author=cursor -> '$r' (expected nathanpayne-claude)"
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"

r="$(p4b_select_reviewer cursor || true)"
[ "$r" = "nathanpayne-codex" ] && pass "author=cursor selects nathanpayne-codex" \
  || fail "author=cursor -> '$r' (expected nathanpayne-codex)"

a="$(p4b_adapter_of_login nathanpayne-codex)"
[ "$a" = "codex" ] && pass "adapter_of_login(nathanpayne-codex)=codex" || fail "adapter_of_login codex -> '$a'"
a="$(p4b_adapter_of_login NATHANPAYNE-CODEX)"
[ "$a" = "codex" ] && pass "adapter_of_login(NATHANPAYNE-CODEX)=codex" || fail "adapter_of_login uppercase codex -> '$a'"
a="$(p4b_adapter_of_login nathanpayne-claude)"
[ "$a" = "claude" ] && pass "adapter_of_login(nathanpayne-claude)=claude" || fail "adapter_of_login claude -> '$a'"

CODEX_HOME_ALT="$WORK/codex-home-alt"
mkdir -p "$CODEX_HOME_ALT"
cp "$CODEX_AUTH_CHATGPT" "$CODEX_HOME_ALT/auth.json"
SAVED_P4B_CODEX_AUTH_FILE="${P4B_CODEX_AUTH_FILE:-}"
SAVED_CODEX_HOME="${CODEX_HOME:-}"
unset P4B_CODEX_AUTH_FILE
CODEX_HOME="$CODEX_HOME_ALT"
auth_path="$(p4b_codex_auth_file)"
P4B_CODEX_AUTH_FILE="$SAVED_P4B_CODEX_AUTH_FILE"
CODEX_HOME="$SAVED_CODEX_HOME"
export P4B_CODEX_AUTH_FILE CODEX_HOME
[ "$auth_path" = "$CODEX_HOME_ALT/auth.json" ] && pass "codex auth lookup honors CODEX_HOME/auth.json" \
  || fail "codex auth lookup with CODEX_HOME -> '$auth_path' (expected $CODEX_HOME_ALT/auth.json)"

# ===========================================================================
echo "lib.sh — verdict validation (fail-closed)"
# ===========================================================================
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null,"cli_version":null}'; then
  pass "valid APPROVED accepted"; else fail "valid APPROVED rejected"; fi
if p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P0","path":null,"line":null,"body":"y"}],"usage":null,"cli_version":null}'; then
  pass "valid CHANGES_REQUESTED accepted"; else fail "valid CHANGES_REQUESTED rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[{"severity":"P2","path":"x.js","line":2,"body":"follow-up"}],"usage":null,"cli_version":null}'; then
  pass "APPROVED with advisory finding accepted"; else fail "APPROVED with advisory finding rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[{"severity":"P1","path":"x.js","line":2,"body":"blocks merge"}],"usage":null,"cli_version":null}'; then
  fail "APPROVED with blocking finding accepted"; else pass "APPROVED with blocking finding rejected"; fi
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_P2_REQUIRED"
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[{"severity":"P2","path":"x.js","line":2,"body":"policy-required"}],"usage":null,"cli_version":null}'; then
  fail "APPROVED with policy-required P2 finding accepted"; else pass "APPROVED with policy-required P2 finding rejected"; fi
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ADDRESS_ALL"
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[{"severity":"P3","path":"x.js","line":2,"body":"address all"}],"usage":null,"cli_version":null}'; then
  fail "APPROVED with address-all finding accepted"; else pass "APPROVED with address-all finding rejected"; fi
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_BAD_FEEDBACK"
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null,"cli_version":null}'; then
  fail "invalid feedback_policy mode accepted"; else pass "invalid feedback_policy mode rejected"; fi
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"
if p4b_validate_verdict '{"verdict":"MAYBE","summary":"x","findings":[],"usage":null,"cli_version":null}'; then
  fail "bogus verdict value accepted"; else pass "bogus verdict value rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","findings":[],"usage":null,"cli_version":null}'; then
  fail "missing summary accepted"; else pass "missing summary rejected"; fi
if p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P9","body":"y"}],"usage":null,"cli_version":null}'; then
  fail "bad severity accepted"; else pass "bad severity rejected"; fi
if p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P1","body":"y"}],"usage":null,"cli_version":null}'; then
  fail "finding missing path/line accepted"; else pass "finding missing path/line rejected"; fi
if p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P1","path":"x.js","line":0,"body":"y"}],"usage":null,"cli_version":null}'; then
  fail "non-positive line accepted"; else pass "non-positive line rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null,"extra":true}'; then
  fail "top-level extra property accepted"; else pass "top-level extra property rejected"; fi
if p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P1","path":"x.js","line":2,"body":"y","extra":true}],"usage":null,"cli_version":null}'; then
  fail "finding extra property accepted"; else pass "finding extra property rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":{"token_count":150,"input_tokens":120,"output_tokens":30,"cache_creation_input_tokens":null,"cache_read_input_tokens":null,"reasoning_tokens":null,"total_cost_usd":null,"source":"claude-json-envelope"},"cli_version":null}'; then
  pass "valid usage metadata accepted"; else fail "valid usage metadata rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":{"token_count":150}}'; then
  fail "partial usage metadata accepted"; else pass "partial usage metadata rejected"; fi
# #632: the pre-strict four-key emitter shape omits the additive #602 keys;
# required-completeness (OpenAI strict mode) must reject it.
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":{"token_count":150,"input_tokens":120,"output_tokens":30,"source":"codex-cli-stderr"}}'; then
  fail "legacy four-key usage accepted"; else pass "legacy four-key usage rejected (#632 required-complete)"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[]}'; then
  fail "missing usage accepted"; else pass "missing usage rejected"; fi
# #622: cli_version follows the same required-but-nullable contract as usage.
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null,"cli_version":"codex-cli 0.137.0"}'; then
  pass "populated cli_version accepted"; else fail "populated cli_version rejected"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null}'; then
  fail "missing cli_version accepted"; else pass "missing cli_version rejected (#622 required-complete)"; fi
if p4b_validate_verdict '{"verdict":"APPROVED","summary":"ok","findings":[],"usage":null,"cli_version":123}'; then
  fail "non-string cli_version accepted"; else pass "non-string cli_version rejected"; fi
if p4b_validate_verdict 'not json'; then
  fail "non-JSON accepted"; else pass "non-JSON rejected"; fi
unset MERGEPATH_REVIEW_POLICY_PATH

# ===========================================================================
echo "lib.sh — JSON extraction hardening (#587)"
# ===========================================================================
# p4b_extract_json_block must emit the FIRST complete, balanced, top-level
# JSON object — string-aware so braces inside string values do not miscount,
# and stopping at the first object so balanced-brace prose AFTER it cannot
# extend the slice. Unbalanced input emits nothing so validation fails closed.
chk_extract() { # chk_extract <label> <input> <expected-exact-output>
  local label="$1" input="$2" want="$3" got
  got="$(p4b_extract_json_block "$input")"
  [ "$got" = "$want" ] && pass "$label" || fail "$label (got=[$got] want=[$want])"
}
chk_extract "extract: pure JSON unchanged" \
  '{"a":1}' '{"a":1}'
chk_extract "extract: leading prose skipped" \
  'blah blah {"a":1}' '{"a":1}'
chk_extract "extract: trailing prose (no second object) is ignored" \
  '{"a":1}
Looks good, ship it. The } char in prose is harmless.' '{"a":1}'
chk_extract "extract: trailing balanced-brace OBJECT prose fails closed (#594)" \
  '{"a":1}
For example { "x": { "y": 1 } } is fine.' ''
chk_extract "extract: braces inside string value preserved" \
  '{"body":"has } and { inside"}' '{"body":"has } and { inside"}'
chk_extract "extract: escaped quote before brace stays in string" \
  '{"body":"quote \" then } still in"}' '{"body":"quote \" then } still in"}'
chk_extract "extract: nested object emitted whole" \
  '{"a":{"b":2}}' '{"a":{"b":2}}'
chk_extract "extract: multiple top-level objects fail closed (#594)" \
  '{"a":1} {"b":2}' ''
chk_extract "extract: draft-then-correction multi-verdict fails closed (#594)" \
  '{"verdict":"APPROVED"}
Actually, correcting:
{"verdict":"CHANGES_REQUESTED"}' ''
chk_extract "extract: unbalanced object emits nothing (fail closed)" \
  '{"a":' ''
chk_extract "extract: no object at all emits nothing" \
  'no json here' ''
chk_extract "extract: fenced block unwrapped" \
  '```json
{"a":1}
```' '{"a":1}'

# ===========================================================================
echo "lib.sh — schema↔validator parity (#585)"
# ===========================================================================
# Pin the default policy so structural validity == validator validity for the
# fixtures (P0/P1 required, P2/P3 discretionary).
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"
SCHEMA_FILE="$ROOT/scripts/phase-4b/verdict.schema.json"
FIXTURES="$ROOT/tests/fixtures/phase_4b_verdicts.jsonl"

# (a) Behavior-locking parity fixtures: every curated verdict validates
# exactly as its `valid` label says.
[ -r "$FIXTURES" ] || fail "parity fixtures missing: $FIXTURES"
fixture_count=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  fixture_count=$((fixture_count + 1))
  name="$(printf '%s' "$line" | jq -r '.name')"
  want="$(printf '%s' "$line" | jq -r '.valid')"
  vj="$(printf '%s' "$line" | jq -c '.verdict')"
  if p4b_validate_verdict "$vj"; then got=true; else got=false; fi
  [ "$got" = "$want" ] && pass "parity fixture [$name]: validator=$got" \
    || fail "parity fixture [$name]: validator=$got but fixture says valid=$want ($vj)"
done < "$FIXTURES"
[ "$fixture_count" -ge 20 ] && pass "parity fixture corpus is non-trivial ($fixture_count cases)" \
  || fail "parity fixture corpus too small ($fixture_count)"

# (b) Anti-drift: the validator's structural constants are DERIVED from the
# schema, so its accept/reject boundaries must track the schema's own enums
# and required-key sets. If a future edit changes the schema but not the
# validator (or vice versa), one of these fails.
while IFS= read -r sev; do
  v="$(jq -nc --arg s "$sev" '{verdict:"CHANGES_REQUESTED",summary:"x",findings:[{severity:$s,path:"a",line:1,body:"b"}],usage:null,cli_version:null}')"
  p4b_validate_verdict "$v" && pass "schema severity enum member accepted: $sev" \
    || fail "schema declares severity $sev but validator rejects it (drift)"
done < <(jq -r '.properties.findings.items.properties.severity.enum[]' "$SCHEMA_FILE")
for bogus in P4 PX p1 P; do
  v="$(jq -nc --arg s "$bogus" '{verdict:"CHANGES_REQUESTED",summary:"x",findings:[{severity:$s,path:"a",line:1,body:"b"}],usage:null,cli_version:null}')"
  p4b_validate_verdict "$v" && fail "severity outside schema enum accepted: $bogus" \
    || pass "severity outside schema enum rejected: $bogus"
done
while IFS= read -r vd; do
  v="$(jq -nc --arg v "$vd" '{verdict:$v,summary:"x",findings:[],usage:null,cli_version:null}')"
  p4b_validate_verdict "$v" && pass "schema verdict enum member accepted: $vd" \
    || fail "schema declares verdict $vd but validator rejects it (drift)"
done < <(jq -r '.properties.verdict.enum[]' "$SCHEMA_FILE")
while IFS= read -r key; do
  v="$(jq -c --arg k "$key" 'del(.[$k])' <<<'{"verdict":"APPROVED","summary":"x","findings":[],"usage":null,"cli_version":null}')"
  p4b_validate_verdict "$v" && fail "verdict missing schema-required key accepted: $key" \
    || pass "verdict missing schema-required key rejected: $key"
done < <(jq -r '.required[]' "$SCHEMA_FILE")

# (b') Malformed schema (#594): an enum degraded to a SCALAR string must fail
# closed, not let jq's `index` do substring matching (which would accept
# "APPROVED"/"P1"). Point P4B_VERDICT_SCHEMA_PATH at a bad schema and confirm an
# otherwise-valid verdict is rejected.
BAD_SCHEMA="$WORK/bad-schema.json"
jq '.properties.verdict.enum = "APPROVED"' "$SCHEMA_FILE" > "$BAD_SCHEMA"
if P4B_VERDICT_SCHEMA_PATH="$BAD_SCHEMA" p4b_validate_verdict '{"verdict":"APPROVED","summary":"x","findings":[],"usage":null,"cli_version":null}'; then
  fail "scalar verdict enum in a malformed schema accepted (should fail closed)"
else pass "malformed schema (verdict enum as scalar) fails closed"; fi
jq '.properties.findings.items.properties.severity.enum = "P1"' "$SCHEMA_FILE" > "$BAD_SCHEMA"
if P4B_VERDICT_SCHEMA_PATH="$BAD_SCHEMA" p4b_validate_verdict '{"verdict":"CHANGES_REQUESTED","summary":"x","findings":[{"severity":"P1","path":"a","line":1,"body":"b"}],"usage":null,"cli_version":null}'; then
  fail "scalar severity enum in a malformed schema accepted (should fail closed)"
else pass "malformed schema (severity enum as scalar) fails closed"; fi

# (b'') Strict-mode required/properties parity (#660): the schema is passed
# to `codex exec --output-schema`, and OpenAI strict structured outputs
# require `required` to be an array listing EVERY key in `properties` (#632)
# AND reject a `required` key absent from `properties` (the #641 regression:
# `cli_version` added to required only → invalid_json_schema → every
# claude→codex adapter run failed closed to the manual handoff). The unit
# validator derives its key sets FROM the schema, so a schema-internal
# inconsistency is invisible to every other test here — pin exact set
# equality, and the strict-mode `additionalProperties: false` posture, at
# every object node so neither direction can drift again.
parity_violations="$(jq -r '
  [ .. | objects | select(has("properties"))
    | select(((.required // []) | sort) != (.properties | keys | sort)) ]
  | length' "$SCHEMA_FILE")"
[ "$parity_violations" = "0" ] \
  && pass "strict-mode parity: required == properties keys at every object node" \
  || fail "strict-mode parity: $parity_violations node(s) with required != properties keys (OpenAI rejects the whole schema)"
addprops_violations="$(jq -r '
  [ .. | objects | select(has("properties"))
    | select(.additionalProperties != false) ]
  | length' "$SCHEMA_FILE")"
[ "$addprops_violations" = "0" ] \
  && pass "strict-mode parity: additionalProperties is false at every object node" \
  || fail "strict-mode parity: $addprops_violations node(s) missing additionalProperties: false"

# (c) Optional independent cross-check against the JSON Schema itself. The
# validator is a superset of the schema (it adds the feedback_policy gate), so
# every fixture the validator ACCEPTS must also be schema-valid. Runs only when
# a JSON Schema validator is installed; when none is present it skips cleanly,
# the same optional-tool posture the lint step uses.
schema_validate() { # schema_validate <datafile> -> rc 0 valid / non-zero invalid
  if command -v check-jsonschema >/dev/null 2>&1; then
    check-jsonschema --schemafile "$SCHEMA_FILE" "$1" >/dev/null 2>&1
  elif command -v ajv >/dev/null 2>&1; then
    ajv validate -s "$SCHEMA_FILE" -d "$1" >/dev/null 2>&1
  else
    return 2
  fi
}
if command -v check-jsonschema >/dev/null 2>&1 || command -v ajv >/dev/null 2>&1; then
  xcheck=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    [ "$(printf '%s' "$line" | jq -r '.valid')" = "true" ] || continue
    name="$(printf '%s' "$line" | jq -r '.name')"
    df="$WORK/xcheck.json"
    printf '%s' "$line" | jq -c '.verdict' > "$df"
    if schema_validate "$df"; then pass "schema cross-check: validator-accepted [$name] is schema-valid"
    else fail "schema cross-check: validator accepts [$name] but JSON Schema rejects it"; fi
    xcheck=$((xcheck + 1))
  done < "$FIXTURES"
  [ "$xcheck" -gt 0 ] && pass "external JSON Schema cross-check ran on $xcheck accepted fixtures" \
    || fail "external JSON Schema cross-check found no accepted fixtures"
else
  echo "  SKIP: no JSON Schema validator (check-jsonschema/ajv) — schema cross-check skipped"
fi
unset MERGEPATH_REVIEW_POLICY_PATH

# ===========================================================================
echo "lib.sh — review-diff byte budget (#635)"
# ===========================================================================
export MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON"

# budget resolution: default, policy knob, bounds, env escape hatch
got="$(p4b_resolve_diff_max_bytes)" && [ "$got" = "$P4B_DEFAULT_DIFF_MAX_BYTES" ] \
  && pass "diff budget defaults to $P4B_DEFAULT_DIFF_MAX_BYTES when unconfigured" \
  || fail "diff budget default (got '${got:-}')"

POLICY_DIFF_BUDGET="$WORK/policy-diff-budget.yml"
cat > "$POLICY_DIFF_BUDGET" <<'YAML'
phase_4b_automation:
  enabled: true
  mode: local
  diff_max_bytes: 8192
YAML
got="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_DIFF_BUDGET" p4b_resolve_diff_max_bytes)" \
  && [ "$got" = "8192" ] \
  && pass "diff budget reads phase_4b_automation.diff_max_bytes" \
  || fail "diff budget policy read (got '${got:-}')"

POLICY_DIFF_BUDGET_BAD="$WORK/policy-diff-budget-bad.yml"
cat > "$POLICY_DIFF_BUDGET_BAD" <<'YAML'
phase_4b_automation:
  enabled: true
  diff_max_bytes: banana
YAML
set +e
got="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_DIFF_BUDGET_BAD" p4b_resolve_diff_max_bytes)"; rc=$?
set -e
[ "$rc" != 0 ] && [ -z "$got" ] \
  && pass "diff budget fails closed on a non-integer policy value" \
  || fail "diff budget non-integer policy (rc=$rc, got '${got:-}')"

POLICY_DIFF_BUDGET_RANGE="$WORK/policy-diff-budget-range.yml"
cat > "$POLICY_DIFF_BUDGET_RANGE" <<'YAML'
phase_4b_automation:
  enabled: true
  diff_max_bytes: 10
YAML
set +e
got="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_DIFF_BUDGET_RANGE" p4b_resolve_diff_max_bytes)"; rc=$?
set -e
[ "$rc" != 0 ] && [ -z "$got" ] \
  && pass "diff budget fails closed on an out-of-range policy value" \
  || fail "diff budget out-of-range policy (rc=$rc, got '${got:-}')"

got="$(P4B_DIFF_MAX_BYTES=2000 p4b_resolve_diff_max_bytes)" && [ "$got" = "2000" ] \
  && pass "diff budget env escape hatch overrides policy (unbounded)" \
  || fail "diff budget env override (got '${got:-}')"
set +e
got="$(P4B_DIFF_MAX_BYTES=not-a-number p4b_resolve_diff_max_bytes)"; rc=$?
set -e
[ "$rc" != 0 ] && [ -z "$got" ] \
  && pass "diff budget fails closed on a non-integer env override" \
  || fail "diff budget non-integer env (rc=$rc, got '${got:-}')"

# omission allowlist resolution: absent ⇒ empty, policy list read, env
# override comma-split (#636 Codex P1)
got="$(p4b_diff_omit_globs)"
[ -z "$got" ] && pass "omit allowlist defaults to empty (nothing omission-eligible)" \
  || fail "omit allowlist default (got '${got:-}')"
POLICY_OMIT_GLOBS="$WORK/policy-omit-globs.yml"
cat > "$POLICY_OMIT_GLOBS" <<'YAML'
phase_4b_automation:
  enabled: true
  diff_omit_globs:
    - "docs/audits/data/*"
    - "*.jsonl"   # trailing comment
YAML
got="$(MERGEPATH_REVIEW_POLICY_PATH="$POLICY_OMIT_GLOBS" p4b_diff_omit_globs)"
[ "$got" = "$(printf 'docs/audits/data/*\n*.jsonl')" ] \
  && pass "omit allowlist reads phase_4b_automation.diff_omit_globs list items" \
  || fail "omit allowlist policy read (got '${got:-}')"
got="$(P4B_DIFF_OMIT_GLOBS='data/*, extra/*' p4b_diff_omit_globs)"
[ "$got" = "$(printf 'data/*\nextra/*')" ] \
  && pass "omit allowlist env escape hatch comma-splits" \
  || fail "omit allowlist env override (got '${got:-}')"

# trimming: under-budget passthrough, largest-first omission + placeholder +
# report, fail-closed when nothing reviewable survives
TRIM_IN="$WORK/trim-in.diff"
TRIM_OUT="$WORK/trim-out.diff"
{
  printf 'diff --git a/src/code.sh b/src/code.sh\n'
  printf '+echo real-code-change\n'
  printf 'diff --git a/data/huge.jsonl b/data/huge.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+HUGE-ARTIFACT-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_IN"

rep="$(p4b_trim_review_diff "$TRIM_IN" "$TRIM_OUT" 1000000)" && cmp -s "$TRIM_IN" "$TRIM_OUT" && [ -z "$rep" ] \
  && pass "trim: under-budget diff passes through byte-identical, no report" \
  || fail "trim under-budget passthrough"

set +e
rep="$(p4b_trim_review_diff "$TRIM_IN" "$TRIM_OUT" 2000 'data/*')"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && ! grep -q 'HUGE-ARTIFACT' "$TRIM_OUT" \
   && grep -q 'real-code-change' "$TRIM_OUT" \
   && grep -q '^\[phase-4b diff-budget: data/huge.jsonl omitted' "$TRIM_OUT" \
   && printf '%s\n' "$rep" | grep -q "^data/huge.jsonl$(printf '\t')" \
   && [ "$(wc -c < "$TRIM_OUT" | tr -d '[:space:]')" -le 2000 ]; then
  pass "trim: over-budget diff drops the largest allowlisted section, keeps code, placeholder + report emitted"
else fail "trim over-budget (rc=$rc, report='${rep:-}')"; fi

# fail-closed guards (#636 Codex P1): no allowlist ⇒ nothing omission-
# eligible; an oversized NON-allowlisted (code) section is never omitted.
set +e
p4b_trim_review_diff "$TRIM_IN" "$TRIM_OUT" 2000 >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: fails closed with an empty omission allowlist" \
  || fail "trim empty-allowlist should fail (rc=$rc)"

TRIM_CODE="$WORK/trim-code.diff"
{
  printf 'diff --git a/src/small.sh b/src/small.sh\n+echo small\n'
  printf 'diff --git a/src/big-refactor.sh b/src/big-refactor.sh\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+CODE-CHANGE-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_CODE"
set +e
p4b_trim_review_diff "$TRIM_CODE" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: never omits an oversized non-allowlisted (code) section — fails closed" \
  || fail "trim non-allowlisted code section should fail (rc=$rc)"

TRIM_ONLY_HUGE="$WORK/trim-only-huge.diff"
{
  printf 'diff --git a/data/only.jsonl b/data/only.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+ONLY-ARTIFACT-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_ONLY_HUGE"
set +e
p4b_trim_review_diff "$TRIM_ONLY_HUGE" "$TRIM_OUT" 500 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: fails closed when no reviewable section survives the budget" \
  || fail "trim nothing-reviewable should fail (rc=$rc)"

# #636 round-2 P1: a large RENAME from a non-allowlisted application path into
# an allowlisted artifact path must fail closed — checking only the b/-side
# would omit the section and hide the moved-away application code from review
# while an APPROVED could still post.
TRIM_RENAME_IN="$WORK/trim-rename-in.diff"
{
  printf 'diff --git a/small.js b/small.js\n+ok\n'
  printf 'diff --git a/src/app.sh b/data/app.sh\n'
  printf 'similarity index 40%%\nrename from src/app.sh\nrename to data/app.sh\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+MOVED-CODE-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_RENAME_IN"
set +e
p4b_trim_review_diff "$TRIM_RENAME_IN" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: rename from non-allowlisted app path into allowlist fails closed (a/-side checked, #636 P1)" \
  || fail "trim rename-into-allowlist should fail closed (rc=$rc)"

# ...and a COPY into the allowlist is caught the same way (copy from source).
TRIM_COPY_IN="$WORK/trim-copy-in.diff"
{
  printf 'diff --git a/small.js b/small.js\n+ok\n'
  printf 'diff --git a/src/lib.sh b/data/lib.sh\ncopy from src/lib.sh\ncopy to data/lib.sh\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+COPIED-CODE-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_COPY_IN"
set +e
p4b_trim_review_diff "$TRIM_COPY_IN" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: copy from non-allowlisted app path into allowlist fails closed (#636 P1)" \
  || fail "trim copy-into-allowlist should fail closed (rc=$rc)"

# ...but a rename WITHIN the allowlist (both sides + source allowlisted) is
# still eligible and gets omitted — the guard tightens without over-blocking.
TRIM_RENAME_OK="$WORK/trim-rename-ok.diff"
{
  printf 'diff --git a/small.js b/small.js\n+ok\n'
  printf 'diff --git a/data/old.jsonl b/data/new.jsonl\nrename from data/old.jsonl\nrename to data/new.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+DATA-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_RENAME_OK"
set +e
rep="$(p4b_trim_review_diff "$TRIM_RENAME_OK" "$TRIM_OUT" 2000 'data/*')"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && printf '%s\n' "$rep" | grep -q '^data/new.jsonl' \
   && grep -q '^\[phase-4b diff-budget: data/new.jsonl omitted' "$TRIM_OUT" \
   && ! grep -q 'DATA-' "$TRIM_OUT"; then
  pass "trim: rename within the allowlist stays eligible (omitted with placeholder)"
else fail "trim rename-within-allowlist (rc=$rc, report='${rep:-}')"; fi

# #668 finding 2 hardening: a crafted section whose explicit `rename to`
# destination disagrees with the header-derived b/-side must fail closed —
# eligibility may never rest solely on the header split when the section
# carries exact rename/copy path lines.
TRIM_RTO_IN="$WORK/trim-rto-in.diff"
{
  printf 'diff --git a/small.js b/small.js\n+ok\n'
  printf 'diff --git a/data/old.jsonl b/data/new.jsonl\n'
  printf 'similarity index 40%%\nrename from data/old.jsonl\nrename to src/evil.sh\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+RTO-CODE-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_RTO_IN"
set +e
p4b_trim_review_diff "$TRIM_RTO_IN" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: rename-to destination outside the allowlist fails closed even when the header b/-side matches (#668)" \
  || fail "trim rename-to-outside-allowlist should fail closed (rc=$rc)"

# #668 finding 1: omission-allowlist provenance. When the over-budget diff
# ITSELF touches .github/review-policy.yml, the allowlist read from the
# checkout is untrusted for this run — omission must be refused entirely
# (fail closed to the manual handoff), even though the bulk section is
# allowlisted and the budget would otherwise be met.
TRIM_POLICY_IN="$WORK/trim-policy-in.diff"
{
  printf 'diff --git a/.github/review-policy.yml b/.github/review-policy.yml\n'
  printf '+  diff_omit_globs:\n+    - "src/*"\n'
  printf 'diff --git a/data/huge.jsonl b/data/huge.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+POLICY-BULK-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_POLICY_IN"
set +e
p4b_trim_review_diff "$TRIM_POLICY_IN" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: refuses ALL omission when the diff touches .github/review-policy.yml (#668 provenance)" \
  || fail "trim policy-touching diff should fail closed (rc=$rc)"

# ...including when the policy file is only the SOURCE of a rename (the
# a/-side / rename-from path) — moving it away still rewrites the policy.
TRIM_POLICY_MV="$WORK/trim-policy-mv.diff"
{
  printf 'diff --git a/.github/review-policy.yml b/docs/old-policy.yml\n'
  printf 'similarity index 90%%\nrename from .github/review-policy.yml\nrename to docs/old-policy.yml\n'
  printf 'diff --git a/data/huge.jsonl b/data/huge.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+POLICY-MV-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_POLICY_MV"
set +e
p4b_trim_review_diff "$TRIM_POLICY_MV" "$TRIM_OUT" 2000 'data/*' >/dev/null; rc=$?
set -e
[ "$rc" != 0 ] \
  && pass "trim: policy file as a rename SOURCE also refuses omission (#668 provenance)" \
  || fail "trim policy-rename-away diff should fail closed (rc=$rc)"

# ...but an UNDER-budget diff touching the policy file passes through
# verbatim: no omission happens, so the allowlist plays no role and the
# provenance guard must not over-block ordinary policy PRs.
rep="$(p4b_trim_review_diff "$TRIM_POLICY_IN" "$TRIM_OUT" 1000000 'data/*')" \
  && cmp -s "$TRIM_POLICY_IN" "$TRIM_OUT" && [ -z "$rep" ] \
  && pass "trim: under-budget policy-touching diff still passes through verbatim (#668)" \
  || fail "trim under-budget policy-touching passthrough"

# #636 round-2 P2: the omission loop must account for placeholder bytes.
# Construct two allowlisted sections so that omitting only the largest gets
# input-minus-omitted under budget, but the placeholder it adds pushes the
# OUTPUT back over — the old size-only loop stopped there and the final
# assertion failed (avoidable manual fallback). The fix keeps omitting.
TRIM_P2="$WORK/trim-p2.diff"
{
  printf 'diff --git a/keep.js b/keep.js\n+ok\n'
  # S1: long allowlisted path (=> long placeholder) + large body
  printf 'diff --git a/data/very/long/artifact/path/segment/one/two/three/big.jsonl b/data/very/long/artifact/path/segment/one/two/three/big.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 120; i++) printf "+S1-%06d-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz\n", i }'
  # S2: medium allowlisted section, comfortably larger than the two placeholders
  printf 'diff --git a/data/mid.jsonl b/data/mid.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 60; i++) printf "+S2-%06d-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz\n", i }'
} > "$TRIM_P2"
# Measure total and the largest section's bytes with the same accounting.
p2_total="$(wc -c < "$TRIM_P2" | tr -d '[:space:]')"
p2_s1="$(LC_ALL=C awk '
  /^diff --git /{ n++; bytes[n] = 0 } n > 0 { bytes[n] += length($0) + 1 }
  END { m = 0; for (i = 1; i <= n; i++) if (bytes[i] > m) m = bytes[i]; print m }' "$TRIM_P2")"
# max = total - bytes(S1): the OLD loop stops after omitting S1 alone
# (total-omitted == max), but S1's placeholder then pushes output over max.
p2_max=$(( p2_total - p2_s1 ))
set +e
rep="$(p4b_trim_review_diff "$TRIM_P2" "$TRIM_OUT" "$p2_max" 'data/*')"; rc=$?
set -e
p2_out="$(wc -c < "$TRIM_OUT" 2>/dev/null | tr -d '[:space:]' || echo 999999999)"
if [ "$rc" = 0 ] \
   && [ "$p2_out" -le "$p2_max" ] \
   && [ "$(printf '%s\n' "$rep" | grep -c .)" = "2" ]; then
  pass "trim: placeholder-aware loop keeps omitting so a fit-able diff isn't spuriously rejected (#636 P2)"
else fail "trim placeholder accounting (rc=$rc, out=$p2_out, max=$p2_max, omitted=$(printf '%s\n' "$rep" | grep -c .))"; fi

# #697: a `diff --git` header whose path contains the literal " b/" (e.g.
# `a/foo b/bar b/foo b/bar` for the edit of `foo b/bar`) must resolve to the
# correct new path in BOTH the omit report and the placeholder disclosure, not
# the greedy last-" b/" tail (`bar`). The omit decision is keyed by index, so
# the section is still dropped; the finding is that the DISCLOSURE named the
# wrong file.
TRIM_SPACEY="$WORK/trim-spacey.diff"
{
  printf 'diff --git a/keep.js b/keep.js\n+ok\n'
  printf 'diff --git a/data/foo b/bar.jsonl b/data/foo b/bar.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+SPACEY-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_SPACEY"
set +e
rep="$(p4b_trim_review_diff "$TRIM_SPACEY" "$TRIM_OUT" 2000 'data/*')"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && printf '%s\n' "$rep" | grep -q "^data/foo b/bar.jsonl$(printf '\t')" \
   && grep -qF '[phase-4b diff-budget: data/foo b/bar.jsonl omitted' "$TRIM_OUT" \
   && ! grep -q 'SPACEY-' "$TRIM_OUT"; then
  pass "trim: header path containing \" b/\" names the correct new path in report + placeholder (#697)"
else fail "trim spacey b/ path (rc=$rc, report='${rep:-}', placeholder=$(grep -o '\[phase-4b diff-budget:[^]]*' "$TRIM_OUT" | head -1))"; fi

# #712 finding: a RENAME whose header (a != b) concatenated text carries an
# earlier SYMMETRIC " b/" split must be disclosed as its AUTHORITATIVE rename-to
# destination, not the synthetic header midpoint. Renaming `data/a b/data/a
# b/data/a` -> `data/a` yields header `a/data/a b/data/a b/data/a b/data/a`,
# whose rest `data/a b/data/a b/data/a b/data/a` has a symmetric split at the
# middle (`data/a b/data/a` == `data/a b/data/a`) — the pre-fix heuristic would
# name that midpoint. The `rename to data/a` line is authoritative. Both sides
# are under data/* so the section is omission-eligible.
TRIM_RSPLIT="$WORK/trim-rename-split.diff"
{
  printf 'diff --git a/keep.js b/keep.js\n+ok\n'
  printf 'diff --git a/data/a b/data/a b/data/a b/data/a\n'
  printf 'similarity index 95%%\nrename from data/a b/data/a b/data/a\nrename to data/a\n'
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "+RSPLIT-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$TRIM_RSPLIT"
set +e
rep="$(p4b_trim_review_diff "$TRIM_RSPLIT" "$TRIM_OUT" 2000 'data/*')"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && printf '%s\n' "$rep" | grep -q "^data/a$(printf '\t')" \
   && grep -qF '[phase-4b diff-budget: data/a omitted' "$TRIM_OUT" \
   && ! grep -qF 'data/a b/data/a omitted' "$TRIM_OUT" \
   && ! grep -q 'RSPLIT-' "$TRIM_OUT"; then
  pass "trim: rename header with a spurious symmetric \" b/\" split names the real rename-to path (#712)"
else fail "trim rename-split b/ path (rc=$rc, report='${rep:-}', placeholder=$(grep -o '\[phase-4b diff-budget:[^]]*' "$TRIM_OUT" | head -1))"; fi

# stderr tail: sanitized single line; empty for a missing/empty file
ERRF="$WORK/stderr-sample.txt"
printf 'line one\nstream error: exceeded context window\n' > "$ERRF"
got="$(p4b_stderr_tail "$ERRF")"
[ "$got" = "line one stream error: exceeded context window" ] \
  && pass "stderr tail collapses to one sanitized line" \
  || fail "stderr tail (got '${got:-}')"
: > "$ERRF"
got="$(p4b_stderr_tail "$ERRF")"
[ -z "$got" ] && pass "stderr tail is empty for an empty file" \
  || fail "stderr tail empty-file (got '${got:-}')"

# #696 finding 2: the tail is interpolated into p4b_die messages that reach
# logs and the manual-fallback comment, so obvious credential patterns must be
# masked before it is returned. Feed a stderr line carrying several secret
# shapes and assert none survive verbatim while a [REDACTED] marker appears.
# The credential-shaped fixtures are ASSEMBLED at runtime rather than written
# as literals. This file is propagated verbatim to every consumer, and their
# CI greps TRACKED FILES for public secrets — a literal `ghp_`-shaped string
# here is reported as a leaked GitHub token and fails that gate on every
# synced copy, regardless of it being obviously fake. Observed on the
# 2026-07-28 wave: device-source-of-truth and friends-and-family-billing both
# failed with "Potential public secrets found in tracked files" pointing at
# these two lines. Splitting each prefix from its body leaves no
# scanner-matchable literal in the file while the redaction assertions below
# still exercise byte-identical input.
_ghp='ghp_'; _skp='sk-proj-'
GHP_FIXTURE="${_ghp}ABCdef0123456789ghijkl"
SKP_FIXTURE="${_skp}9zXcVbNm12345"
printf 'auth error: %s rejected; OPENAI %s bad; Authorization: Bearer eyJhbGciOi.payload.sig; token=supersecretvalue key=anotherKey123; github_pat_11ABCDEZ0_taildata\n' \
  "$GHP_FIXTURE" "$SKP_FIXTURE" > "$ERRF"
got="$(p4b_stderr_tail "$ERRF")"
if printf '%s' "$got" | grep -q 'REDACTED' \
   && ! printf '%s' "$got" | grep -q "$GHP_FIXTURE" \
   && ! printf '%s' "$got" | grep -q "$SKP_FIXTURE" \
   && ! printf '%s' "$got" | grep -q 'eyJhbGciOi.payload.sig' \
   && ! printf '%s' "$got" | grep -q 'supersecretvalue' \
   && ! printf '%s' "$got" | grep -q 'anotherKey123' \
   && ! printf '%s' "$got" | grep -q 'github_pat_11ABCDEZ0_taildata'; then
  pass "stderr tail redacts token/key/bearer/pat secret patterns (#696)"
else fail "stderr tail redaction (got '${got:-}')"; fi

# #712 finding: env-style UPPERCASE credential labels (PASSWORD=, TOKEN=,
# SECRET=, API_KEY=, AUTHORIZATION=) must be redacted too — the label match is
# fully case-insensitive, not Title/lowercase-only.
printf 'auth error: PASSWORD=hunter2upper TOKEN=UPPERtok123 SECRET=UPPERsec456 API_KEY=UPPERkey789 AUTHORIZATION=UPPERauth012\n' > "$ERRF"
got="$(p4b_stderr_tail "$ERRF")"
if printf '%s' "$got" | grep -q 'REDACTED' \
   && ! printf '%s' "$got" | grep -q 'hunter2upper' \
   && ! printf '%s' "$got" | grep -q 'UPPERtok123' \
   && ! printf '%s' "$got" | grep -q 'UPPERsec456' \
   && ! printf '%s' "$got" | grep -q 'UPPERkey789' \
   && ! printf '%s' "$got" | grep -q 'UPPERauth012'; then
  pass "stderr tail redacts UPPERCASE env-style credential labels (#712)"
else fail "stderr tail uppercase redaction (got '${got:-}')"; fi

unset MERGEPATH_REVIEW_POLICY_PATH

# ===========================================================================
echo "adapters — normalized verdict output + fail-closed"
# ===========================================================================
set +e
out="$(CODEX_BIN="$BIN/fake-codex-approve" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter emits normalized APPROVED verdict"
else fail "codex adapter APPROVED (rc=$rc, out=$out)"; fi

set +e
out="$(CODEX_BIN="$BIN/fake-codex-arg-order" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ]; then
  pass "codex adapter passes approval policy before exec (matches real CLI)"
else fail "codex adapter arg order (rc=$rc, out=$out)"; fi

set +e
out="$(CODEX_BIN="$BIN/fake-codex-usage" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.usage.token_count')" = "1234" ] \
   && [ "$(printf '%s' "$out" | jq -r '.usage.source')" = "codex-cli-stderr" ] \
   && [ "$(printf '%s' "$out" | jq -r '.usage | keys | length')" = "8" ] \
   && [ "$(printf '%s' "$out" | jq -r '.usage.cache_read_input_tokens')" = "null" ]; then
  pass "codex adapter records token usage when CLI exposes it (all eight keys, additive null-filled, #632)"
else fail "codex adapter token usage (rc=$rc, out=$out)"; fi

set +e
CODEX_BIN="$BIN/fake-codex-junk" bash "$AD_CODEX" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "codex adapter fails closed (exit 4) on non-conformant output" \
  || fail "codex adapter junk should exit 4 (got $rc)"

set +e
out="$(CLAUDE_BIN="$BIN/fake-claude-changes" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "CHANGES_REQUESTED" ]; then
  pass "claude adapter extracts verdict from .result envelope"
else fail "claude adapter CHANGES_REQUESTED (rc=$rc, out=$out)"; fi

set +e
out="$(CLAUDE_BIN="$BIN/fake-claude-braces" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.findings[0].body == "snippet contains { braces } and stays valid"' >/dev/null; then
  pass "claude adapter extracts verdict when finding text contains braces"
else fail "claude adapter braces extraction (rc=$rc, out=$out)"; fi

# #587: prose (no second object) AFTER the JSON object must not poison
# extraction; the adapter still returns the first object's clean verdict.
set +e
out="$(CLAUDE_BIN="$BIN/fake-claude-trailing-braces" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF")"; rc=$?
set -e
if [ "$rc" = 0 ] \
   && [ "$(printf '%s' "$out" | jq -r '.verdict')" = "APPROVED" ] \
   && [ "$(printf '%s' "$out" | jq -r '.findings | length')" = "0" ]; then
  pass "claude adapter ignores trailing prose after the JSON object (#587)"
else fail "claude adapter trailing-prose extraction (rc=$rc, out=$out)"; fi

# #594: two verdict objects (draft + correction) → fail closed, never post the
# first (which could be an APPROVED the model then retracted).
set +e
CLAUDE_BIN="$BIN/fake-claude-multi-verdict" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter fails closed (exit 4) on multi-verdict output (#594)" \
  || fail "claude adapter multi-verdict should exit 4 (got $rc)"

set +e
CLAUDE_BIN="$BIN/fake-claude-junk" bash "$AD_CLAUDE" --pr 1 --repo o/r --diff-file "$DIFF" >/dev/null 2>&1; rc=$?
set -e
[ "$rc" = 4 ] && pass "claude adapter fails closed (exit 4) on junk result" \
  || fail "claude adapter junk should exit 4 (got $rc)"

# ===========================================================================
echo "adapters — oversized-diff budget + CLI stderr surfacing (#635)"
# ===========================================================================
HUGE_DIFF="$WORK/huge.diff"
{
  printf 'diff --git a/x.js b/x.js\n+const x = 1;\n'
  printf 'diff --git a/data/bulk.jsonl b/data/bulk.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 500; i++) printf "+BULK-MARKER-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$HUGE_DIFF"
HUGE_ONLY_DIFF="$WORK/huge-only.diff"
{
  printf 'diff --git a/data/bulk.jsonl b/data/bulk.jsonl\n'
  awk 'BEGIN { for (i = 0; i < 500; i++) printf "+BULK-MARKER-%06d-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$HUGE_ONLY_DIFF"


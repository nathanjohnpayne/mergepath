# shellcheck shell=bash
# tests/phase_4b_automation/03-adapter-fakes.sh: part 3 of 15 of tests/test_phase_4b_automation.sh (#3032).
# Sourced by the driver in the same shell, in order; never run directly. It shares the
# driver's variables, functions, traps and PASS/FAIL counters, so the suite behaves as one script.
# The split keeps each ShellCheck run (extended analysis on) small enough for a 7.9 GB runner.
# --- p4b-split body: original suite lines 1166-1762 follow; concatenated bodies equal the unsplit suite (#3032) ---
# key-leak canaries: exit non-zero if the adapter child env allowlist includes
# pay-per-token API-key env vars (proves plan-only billing enforcement).
# The verdict JSON is printed raw; both adapters accept that shape.
mk_fake fake-codex-keyleak \
  "if [ -n \"\${OPENAI_API_KEY:-}\${CODEX_API_KEY:-}\" ]; then echo API-KEY-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
mk_fake fake-claude-keyleak \
  "if [ -n \"\${ANTHROPIC_API_KEY:-}\${ANTHROPIC_AUTH_TOKEN:-}\" ]; then echo API-KEY-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
mk_fake fake-codex-gh-token-leak \
  "if [ -n \"\${GH_TOKEN:-}\${GITHUB_TOKEN:-}\${GH_ENTERPRISE_TOKEN:-}\${GITHUB_ENTERPRISE_TOKEN:-}\${OP_PREFLIGHT_REVIEWER_PAT:-}\${OP_PREFLIGHT_AUTHOR_PAT:-}\" ]; then echo GH-TOKEN-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
mk_fake fake-claude-gh-token-leak \
  "if [ -n \"\${GH_TOKEN:-}\${GITHUB_TOKEN:-}\${GH_ENTERPRISE_TOKEN:-}\${GITHUB_ENTERPRISE_TOKEN:-}\${OP_PREFLIGHT_REVIEWER_PAT:-}\${OP_PREFLIGHT_AUTHOR_PAT:-}\" ]; then echo GH-TOKEN-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
mk_fake fake-codex-secret-leak \
  "if [ -n \"\${GOOGLE_APPLICATION_CREDENTIALS:-}\${CF_API_TOKEN:-}\${CLOUDFLARE_API_TOKEN:-}\${OP_PREFLIGHT_ADC_TMPFILE:-}\${OP_PREFLIGHT_FIREBASE_SA_TMPFILE:-}\${SSH_AUTH_SOCK:-}\${AWS_ACCESS_KEY_ID:-}\${AZURE_CLIENT_SECRET:-}\${FIREBASE_TOKEN:-}\" ]; then echo SECRET-ENV-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
mk_fake fake-claude-secret-leak \
  "if [ -n \"\${GOOGLE_APPLICATION_CREDENTIALS:-}\${CF_API_TOKEN:-}\${CLOUDFLARE_API_TOKEN:-}\${OP_PREFLIGHT_ADC_TMPFILE:-}\${OP_PREFLIGHT_FIREBASE_SA_TMPFILE:-}\${SSH_AUTH_SOCK:-}\${AWS_ACCESS_KEY_ID:-}\${AZURE_CLIENT_SECRET:-}\${FIREBASE_TOKEN:-}\" ]; then echo SECRET-ENV-LEAKED >&2; exit 7; fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
# #696 finding 1: the reviewer-CLI --version probe must run through the same
# SAFE_ENV scrub as the review call. These fakes record, into
# \$P4B_VERSION_PROBE_LEAK, any credential env var visible DURING the --version
# invocation; a scrubbed probe leaves the file empty. Any other invocation
# (the review call) prints a normal verdict.
mk_fake fake-codex-version-probe-leak \
  "if [ \"\${1:-}\" = '--version' ]; then
  [ -n \"\${GH_TOKEN:-}\${OP_PREFLIGHT_REVIEWER_PAT:-}\${OP_PREFLIGHT_AUTHOR_PAT:-}\${OPENAI_API_KEY:-}\${CODEX_API_KEY:-}\" ] && echo VERSION-PROBE-LEAK >> \"\${P4B_VERSION_PROBE_LEAK:-/dev/null}\"
  echo 'codex-cli 9.9.9'; exit 0
fi
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}'"
mk_fake fake-claude-version-probe-leak \
  "if [ \"\${1:-}\" = '--version' ]; then
  [ -n \"\${GH_TOKEN:-}\${OP_PREFLIGHT_REVIEWER_PAT:-}\${OP_PREFLIGHT_AUTHOR_PAT:-}\${ANTHROPIC_API_KEY:-}\${ANTHROPIC_AUTH_TOKEN:-}\" ] && echo VERSION-PROBE-LEAK >> \"\${P4B_VERSION_PROBE_LEAK:-/dev/null}\"
  echo 'claude 9.9.9'; exit 0
fi
jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"ok\",\"findings\":[]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\"}'"
mk_fake fake-codex-sandbox \
  "shift 3
while [ \"\$#\" -gt 0 ]; do
  if [ \"\$1\" = '--sandbox' ]; then
    [ \"\${2:-}\" = 'read-only' ] || { echo BAD-SANDBOX >&2; exit 8; }
    printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'
    exit 0
  fi
  shift
done
echo MISSING-SANDBOX >&2
exit 8"
mk_fake fake-claude-readonly \
  "permission=''
effort=''
tools='__unset__'
system_prompt_seen=false
safe_mode=false
no_persist=false
slash_disabled=false
while [ \"\$#\" -gt 0 ]; do
  case \"\$1\" in
    --permission-mode) permission=\"\${2:-}\"; shift 2 ;;
    --effort) effort=\"\${2:-}\"; shift 2 ;;
    --tools) tools=\"\${2-}\"; shift 2 ;;
    --system-prompt) system_prompt_seen=true; shift 2 ;;
    --safe-mode) safe_mode=true; shift ;;
    --no-session-persistence) no_persist=true; shift ;;
    --disable-slash-commands) slash_disabled=true; shift ;;
    *) shift ;;
  esac
done
[ \"\$permission\" = 'plan' ] || { echo BAD-PERMISSION-MODE >&2; exit 8; }
[ \"\$effort\" = 'medium' ] || { echo BAD-EFFORT >&2; exit 8; }
[ \"\$tools\" = '' ] || { echo BAD-TOOLS >&2; exit 8; }
[ \"\$system_prompt_seen\" = true ] || { echo MISSING-SYSTEM-PROMPT >&2; exit 8; }
[ \"\$safe_mode\" = true ] || { echo MISSING-SAFE-MODE >&2; exit 8; }
[ \"\$no_persist\" = true ] || { echo MISSING-NO-PERSIST >&2; exit 8; }
[ \"\$slash_disabled\" = true ] || { echo MISSING-DISABLE-SLASH >&2; exit 8; }
jq -n --arg r '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}' '{type:\"result\",subtype:\"success\",result:\$r,session_id:\"t\"}'"
PARENT_HOME_FOR_TEST="$HOME"
mk_fake fake-codex-isolated \
  "cd_arg=''
while [ \"\$#\" -gt 0 ]; do
  case \"\$1\" in
    --cd) cd_arg=\"\${2:-}\"; shift 2 ;;
    *) shift ;;
  esac
done
[ -n \"\$cd_arg\" ] || { echo MISSING-CD >&2; exit 8; }
[ \"\${HOME:-}\" != '$PARENT_HOME_FOR_TEST' ] || { echo PARENT-HOME-LEAKED >&2; exit 8; }
[ -n \"\${CODEX_HOME:-}\" ] || { echo MISSING-CODEX-HOME >&2; exit 8; }
[ -r \"\$CODEX_HOME/auth.json\" ] || { echo MISSING-ISOLATED-AUTH >&2; exit 8; }
case \"\$CODEX_HOME\" in \"\$cd_arg\"/*|\"\$cd_arg\") echo AUTH-INSIDE-REVIEW-ROOT >&2; exit 8 ;; esac
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"looks good\",\"findings\":[]}'"
mk_fake fake-codex-sleep \
  "sleep 5
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"too late\",\"findings\":[]}'"
mk_fake fake-claude-sleep \
  "sleep 5
printf '%s' '{\"verdict\":\"APPROVED\",\"summary\":\"too late\",\"findings\":[]}'"
mk_fake fake-handoff \
  "printf '%s %s\n' \"\${PHASE_4B_REVIEWER_IDENTITY:-}\" \"\$*\" > \"\${P4B_HANDOFF_LOG:?}\""
NO_JQ_DIR="$WORK/no-jq-bin"
mkdir -p "$NO_JQ_DIR"
cat > "$NO_JQ_DIR/jq" <<'SH'
#!/usr/bin/env bash
echo "jq intentionally unavailable" >&2
exit 127
SH
chmod +x "$NO_JQ_DIR/jq"
# (#1143) node became a hard runtime dependency when the identity fence started
# running the shared contract parser on every enabled run. A shim that exits
# non-zero is a faithful stand-in here precisely because the orchestrator probes
# `node --version` rather than `command -v node` — an unrunnable node is as
# fatal as an absent one, and `command -v` could not tell them apart.
NO_NODE_DIR="$WORK/no-node-bin"
mkdir -p "$NO_NODE_DIR"
cat > "$NO_NODE_DIR/node" <<'SH'
#!/usr/bin/env bash
echo "node intentionally unavailable" >&2
exit 127
SH
chmod +x "$NO_NODE_DIR/node"

export P4B_FIXTURE_DIFF="$DIFF"
cat > "$BIN/git" <<'SH'
#!/usr/bin/env bash
set -eu
for arg in "$@"; do
  case "$arg" in
    init)
      mkdir -p "${!#}"
      [ -z "${P4B_FAKE_CAPTURE_DIR_FILE:-}" ] || dirname "${!#}" > "$P4B_FAKE_CAPTURE_DIR_FILE"
      exit 0 ;;
    fetch) [ "${P4B_FAKE_CAPTURE_FAIL:-}" != 1 ]; exit $? ;;
    rev-parse) value="${!#}"; printf '%s\n' "${value%\^\{commit\}}"; exit 0 ;;
    merge-base) prev=''; for value in "$@"; do previous="$prev"; prev="$value"; done; printf '%s\n' "$previous"; exit 0 ;;
    diff)
      for option in "$@"; do
        if [ "$option" = --name-only ]; then
          paths="$(dirname "$0")/../tripwire-paths"
          if [ -f "$paths" ]; then cat "$paths"; else printf 'x.js\0'; fi
          exit 0
        fi
      done
      cat "$P4B_FIXTURE_DIFF"; exit 0 ;;
  esac
done
exit 99
SH
chmod +x "$BIN/git"
cat > "$BIN/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "api" ]; then
  if [ "${2:-}" = --paginate ] && [ "${3:-}" = --slurp ] && [[ "${4:-}" = */timeline ]]; then
    if [ -n "${P4B_FAKE_TIMELINE_COUNT:-}" ]; then
      n=$(( $( [ -f "$P4B_FAKE_TIMELINE_COUNT" ] && cat "$P4B_FAKE_TIMELINE_COUNT" || echo 0 ) + 1 ))
      printf '%s\n' "$n" > "$P4B_FAKE_TIMELINE_COUNT"
      if [ "$n" -ge "${P4B_FAKE_TRANSITIONS_FROM:-2}" ] && [ -s "${P4B_FAKE_TRANSITIONS_FILE:-}" ]; then
        cat "$P4B_FAKE_TRANSITIONS_FILE"; exit 0
      fi
    fi
    printf '[[]]\n'; exit 0
  fi
  if [ "${2:-}" = "--paginate" ] \
     && [ "${3:-}" = "repos/o/r/issues/131/comments" ] \
     && [ -n "${P4B_FAKE_COMMENTS_BEFORE:-}" ] \
     && [ -n "${P4B_FAKE_COMMENTS_AFTER:-}" ]; then
    count_file="${P4B_FAKE_COMMENTS_COUNT:?}"
    count=$(( $( [ -f "$count_file" ] && cat "$count_file" || echo 0 ) + 1 ))
    printf '%s\n' "$count" > "$count_file"
    switch_after="${P4B_FAKE_COMMENTS_SWITCH_AFTER:-1}"
    if [ "$count" -le "$switch_after" ]; then
      cat "$P4B_FAKE_COMMENTS_BEFORE"
    else
      cat "$P4B_FAKE_COMMENTS_AFTER"
    fi
    exit 0
  fi
  # #1598: an approval with no request-budget snapshot reads the request
  # generation it records. Serve P4B_FAKE_ISSUE_COMMENTS (default: no
  # requests); P4B_FAKE_ISSUE_COMMENTS_FAIL makes the read fail, and once the
# file P4B_FAKE_ISSUE_COMMENTS_SENTINEL exists P4B_FAKE_ISSUE_COMMENTS_AFTER
# is served instead.
  if [ "${2:-}" = "--paginate" ]; then
    case "${3:-}" in
      repos/o/r/issues/*/comments)
        [ -z "${P4B_FAKE_ISSUE_COMMENTS_FAIL:-}" ] || exit 1
        if [ -n "${P4B_FAKE_ISSUE_COMMENTS_SENTINEL:-}" ] && [ -e "$P4B_FAKE_ISSUE_COMMENTS_SENTINEL" ]; then
          [ -z "${P4B_FAKE_ISSUE_COMMENTS_FAIL_AFTER_SENTINEL:-}" ] || exit 1
          printf '%s\n' "${P4B_FAKE_ISSUE_COMMENTS_AFTER:-[]}"
          exit 0
        fi
        printf '%s\n' "${P4B_FAKE_ISSUE_COMMENTS:-[]}"
        exit 0
        ;;
    esac
  fi
  case "${2:-}" in
    repos/o/r/pulls/*)
      # #1143: the orchestrator now reads the PR body on EVERY run, not only
      # when --author is absent, so this fake has to serve one. The two reads
      # hit the same endpoint and are told apart by the --jq expression.
      # P4B_FAKE_PR_BODY_FILE serves an arbitrary body; otherwise a
      # contract-valid default naming P4B_FAKE_PR_BODY_AGENT (default claude).
      # A fixture that wants an INVALID body points the file knob at one — the
      # skip is declared per-fixture, never implied by a flag.
      for a in "$@"; do
        case "$a" in
          *'.head.sha'*'.base.sha'*)
            # Optional expected-base fence: one API response supplies both
            # refs, so the test can model a same-head base retarget without
            # conflating it with the legacy scalar head reads below.
            if [ -n "${P4B_FAKE_LIVE_PAIR_FAIL:-}" ]; then
              printf '{"message":"Not Found","status":"404"}\n'
              exit 1
            fi
            if [ -n "${P4B_FAKE_LIVE_PAIR_MALFORMED:-}" ]; then
              printf '%s\n' "${P4B_FAKE_LIVE_PAIR_MALFORMED}"
              exit 0
            fi
            pair_count_file="${P4B_FAKE_LIVE_PAIR_COUNT:-${TMPDIR:-/tmp}/p4b-fake-pair-count}"
            pair_count=$(( $( [ -f "$pair_count_file" ] && cat "$pair_count_file" || echo 0 ) + 1 ))
            printf '%s\n' "$pair_count" > "$pair_count_file"
            pair_head="${P4B_FAKE_LIVE_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"
            pair_base="${P4B_FAKE_LIVE_BASE:-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}"
            if [ -n "${P4B_FAKE_LIVE_BASE2:-}" ] \
               && [ "$pair_count" -ge "${P4B_FAKE_LIVE_BASE2_FROM:-2}" ]; then
              pair_base="$P4B_FAKE_LIVE_BASE2"
            fi
            printf '%s %s\n' "$pair_head" "$pair_base"
            exit 0
            ;;
          *'.body'*)
            # Body-read counter (#1143). The orchestrator reads the body up
            # front and again at each identity fence, so a case can serve a
            # DIFFERENT body from the Nth read on and simulate a PR-body edit
            # landing mid-run. Same shape as the P4B_FAKE_LIVE_HEAD2 head-drift
            # knob below; counting happens only when a case opts in with its
            # own counter file, so cases cannot leak into each other.
            bcnt=0
            if [ -n "${P4B_FAKE_PR_BODY_COUNT:-}" ]; then
              bcnt=$(( $( [ -f "$P4B_FAKE_PR_BODY_COUNT" ] && cat "$P4B_FAKE_PR_BODY_COUNT" || echo 0 ) + 1 ))
              printf '%s\n' "$bcnt" > "$P4B_FAKE_PR_BODY_COUNT"
            fi
            # P4B_FAKE_PR_BODY_FAIL fails EVERY read; _FAIL_FROM fails from the
            # Nth on. Both reproduce the #799 shape exactly: gh puts the JSON
            # ERROR BODY on stdout and exits nonzero, so a caller that inferred
            # failure from empty output would parse the error body.
            if [ -n "${P4B_FAKE_PR_BODY_FAIL:-}" ] \
               || { [ -n "${P4B_FAKE_PR_BODY_FAIL_FROM:-}" ] \
                    && [ "$bcnt" -ge "$P4B_FAKE_PR_BODY_FAIL_FROM" ]; }; then
              printf '{"message":"Not Found","status":"404"}\n'
              exit 1
            fi
            if [ -n "${P4B_FAKE_PR_BODY_FILE2:-}" ] \
               && [ "$bcnt" -ge "${P4B_FAKE_PR_BODY2_FROM:-2}" ]; then
              # Record that the EDITED body was actually served. A case whose
              # pass arm is "the run succeeded" cannot tell a working fence
              # from an edit that never happened, and the read counter alone
              # does not close that: the reads still occur when the swap point
              # is out of reach. This marker is the only evidence that the
              # second body reached the orchestrator.
              [ -z "${P4B_FAKE_PR_BODY_SWAPPED:-}" ] \
                || printf 'served\n' >> "$P4B_FAKE_PR_BODY_SWAPPED"
              cat "$P4B_FAKE_PR_BODY_FILE2"
              exit 0
            fi
            if [ -n "${P4B_FAKE_PR_BODY_FILE:-}" ]; then
              cat "$P4B_FAKE_PR_BODY_FILE"
            else
              printf 'Authoring-Agent: %s\n\n## Self-Review\n\n- ok.\n' \
                "${P4B_FAKE_PR_BODY_AGENT:-claude}"
            fi
            exit 0
            ;;
        esac
      done
      if [ "$#" = 2 ]; then
        jq -cn --arg head "${P4B_FAKE_LIVE_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" \
          --arg base "${P4B_FAKE_LIVE_BASE:-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}" \
          '{head:{sha:$head},base:{sha:$base}}'
        exit 0
      fi
      # #674 round 4: P4B_FAKE_LIVE_HEAD2 simulates a head that drifts
      # between reads — served from the SECOND live-head read on.
      cnt_file="${P4B_ISSUE_LOG:-${TMPDIR:-/tmp}/p4b-fake}.headreads"
      cnt=$(( $( [ -f "$cnt_file" ] && cat "$cnt_file" || echo 0 ) + 1 ))
      printf '%s\n' "$cnt" > "$cnt_file"
      if [ -n "${P4B_FAKE_LIVE_HEAD2:-}" ] && [ "$cnt" -ge "${P4B_FAKE_LIVE_HEAD2_FROM:-2}" ]; then
        printf '%s\n' "$P4B_FAKE_LIVE_HEAD2"
      else
        printf '%s\n' "${P4B_FAKE_LIVE_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"
      fi
      exit 0
      ;;
  esac
fi


# dedup lookup (#674 CodeRabbit): empty by default; P4B_FAKE_EXISTING_ISSUE
# simulates a marker match from a prior partially-failed run.
if [ "${1:-}" = "search" ] && [ "${2:-}" = "issues" ]; then
  # #674 CodeRabbit Major: a search ERROR must fail the filing closed.
  [ -n "${P4B_FAKE_SEARCH_FAIL:-}" ] && exit 1
  if [ -n "${P4B_FAKE_EXISTING_ISSUE_ONCE:-}" ]; then
    scnt_file="${P4B_ISSUE_LOG:-${TMPDIR:-/tmp}/p4b-fake}.searches"
    scnt=$(( $( [ -f "$scnt_file" ] && cat "$scnt_file" || echo 0 ) + 1 ))
    printf '%s\n' "$scnt" > "$scnt_file"
    [ "$scnt" -eq 1 ] && printf 'https://github.com/o/r/issues/777\n'
    exit 0
  fi
  [ -n "${P4B_FAKE_EXISTING_ISSUE:-}" ] && printf 'https://github.com/o/r/issues/777\n'
  exit 0
fi

echo "unexpected fake gh invocation: $*" >&2
exit 127
SH
chmod +x "$BIN/gh"

cat > "$BIN/fake-gh-as-reviewer" <<'SH'
#!/usr/bin/env bash
{
  printf 'OP_PREFLIGHT_REVIEWER_PAT=%s\n' "${OP_PREFLIGHT_REVIEWER_PAT:-}"  # TOKEN_OUTPUT_EXEMPT: records the reviewer PAT the orchestrator pinned, asserted against a fixture sentinel (#996)
  printf '%s\n' "$*"
} > "${P4B_WRAPPER_LOG:?}"
[ "${1:-}" = "--" ] || { echo "expected wrapper separator" >&2; exit 64; }
[ "${2:-}" = "gh" ] || { echo "expected gh command" >&2; exit 64; }
[ "${3:-}" = "api" ] || { echo "expected gh api subcommand" >&2; exit 64; }
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--input" ]; then
    cp "${2:?}" "$P4B_TEST_POSTED_REVIEW"
    if [ -n "${P4B_WRAPPER_PAYLOAD:-}" ]; then
      cp "${2:?}" "$P4B_WRAPPER_PAYLOAD"
    fi
    if [ -n "${P4B_WRAPPER_BODY:-}" ]; then
      jq -r '.body' "${2:?}" > "$P4B_WRAPPER_BODY"
    fi
    jq -nc --arg head "${P4B_FAKE_CREATED_REVIEW_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}" --slurpfile payload "$2" \
      '{id:1,commit_id:$head,body:$payload[0].body}'
    exit 0
  fi
  if [ "$1" = "--body-file" ]; then
    cp "${2:?}" "${P4B_WRAPPER_BODY:?}"
    break
  fi
  shift
done
printf '{"id":1,"commit_id":"%s"}\n' "${P4B_FAKE_CREATED_REVIEW_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"
SH
chmod +x "$BIN/fake-gh-as-reviewer"

# Author wrapper fake (#674): the step-9 issue writes route through
# gh-as-author.sh. Logs to P4B_ISSUE_LOG with the same record shapes the
# assertions key on (VIA / ARGV / CLOSE / body copies), mints incrementing
# issue URLs, honors the failure knobs.
cat > "$BIN/fake-gh-as-author" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "--" ] || { echo "expected wrapper separator" >&2; exit 64; }
shift
[ "${1:-}" = "gh" ] || { echo "expected gh command" >&2; exit 64; }
shift
log="${P4B_ISSUE_LOG:-/dev/null}"
if [ "${1:-}" = "issue" ] && [ "${2:-}" = "create" ]; then
  { printf 'VIA gh-as-author\n'; printf 'ARGV gh %s\n' "$*"; } >> "$log"
  prev=""
  for a in "$@"; do
    if [ "$prev" = "--body-file" ] && [ -n "${P4B_ISSUE_LOG:-}" ]; then
      cp "$a" "${log}.body.$(grep -c '^ARGV ' "$log")"
    fi
    prev="$a"
  done
  [ -n "${P4B_FAKE_ISSUE_FAIL:-}" ] && exit 1
  if [ -n "${P4B_FAKE_ISSUE_FAIL_AFTER_1:-}" ] && [ "$(grep -c '^ARGV ' "$log")" -ge 2 ]; then
    exit 1
  fi
  printf 'https://github.com/o/r/issues/%s\n' "$((900 + $(grep -c '^ARGV ' "$log")))"
  exit 0
fi
if [ "${1:-}" = "issue" ] && [ "${2:-}" = "close" ]; then
  printf 'CLOSE #%s\n' "${3:-}" >> "$log"
  exit 0
fi
echo "unexpected fake gh-as-author invocation: $*" >&2
exit 64
SH
chmod +x "$BIN/fake-gh-as-author"

# #2790: actual adapter/orchestrator plus the unchanged strict runtime guard.
# Focused mode is also the bounded mutation target; no production lib mutation.
cat > "$WORK/publication-reviewer" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
ROOT="${P4B_PUBLICATION_ROOT:?}"
. "$ROOT/scripts/lib/gh-comment-trigger-guard.sh"
GH_COMMENT_GUARD_ROLE=reviewer
trap 'gh_comment_guard_cleanup' EXIT
gh_comment_guard_prepare "$@"
printf 'attempt\n' >>"$P4B_PUBLICATION_ATTEMPTS"
[ "${P4B_PUBLICATION_FAIL:-false}" != true ] || { echo 'fixture transport outcome unknown' >&2; exit 42; }
"$P4B_PUBLICATION_TRANSPORT" "${GH_COMMENT_GUARD_ARGS[@]}"
SH
chmod +x "$WORK/publication-reviewer"
jq -n '{verdict:"CHANGES_REQUESTED",summary:"Quoted @codex review and @CoDeX\tReViEw and @CODEX\u001cREVIEW and @codex\u00a0review and @codex rev\u0130ew and @codex rev\u0131ew",findings:[
  {severity:"P1",path:"@CODEX review.js",line:2,
   body:"Keep the finding.\n```sh\n@CoDeX\nReViEw\n```\n<!-- mergepath-p4b-request-generation: quoted -->"}]}' >"$WORK/publication-quoted.json"
jq -n '{verdict:"CHANGES_REQUESTED",summary:"Ordinary summary",findings:[
  {severity:"P1",path:"x.js",line:2,body:"Ordinary finding: preserve `code` and **bold**."}]}' >"$WORK/publication-ordinary.json"
mk_fake fake-codex-publication-quoted "cat '$WORK/publication-quoted.json'"
mk_fake fake-codex-publication-ordinary "cat '$WORK/publication-ordinary.json'"
publication_run() {
  local name=$1 model=$2 fail_transport=$3; shift 3
  rm -f "$P4B_TEST_POSTED_REVIEW" "$WORK/publication-attempts" "$WORK/publication-body"
  set +e
  out=$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
    P4B_ADAPTER_TIMEOUT_SECONDS=3 CODEX_BIN="$BIN/$model" \
    P4B_ACCT_STATE_DIR="$WORK/publication-$name-state" \
    P4B_GH_AS_REVIEWER="$WORK/publication-reviewer" \
    P4B_PUBLICATION_ROOT="$ROOT" P4B_PUBLICATION_TRANSPORT="$BIN/fake-gh-as-reviewer" \
    P4B_PUBLICATION_FAIL="$fail_transport" P4B_PUBLICATION_ATTEMPTS="$WORK/publication-attempts" \
    P4B_WRAPPER_LOG="$WORK/publication-wrapper.log" P4B_WRAPPER_BODY="$WORK/publication-body" \
    P4B_ISSUE_LOG="$WORK/publication-$name-issues" \
    "$@" bash "$ORCH" 2790 --repo o/r --author claude \
    --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --diff-file "$DIFF" \
    2>"$WORK/publication-$name.stderr")
  rc=$?
  set -e
}
publication_run quoted fake-codex-publication-quoted false env
# #2968: the guard admits the posted body only in the orchestrator's own write
# context; the same body posted by hand is refused as unreserved provenance.
if [ "$rc" = 1 ] && [ -s "$WORK/publication-body" ] \
  && MERGEPATH_P4B_REVIEW_WRITE=1 python3 "$ROOT/scripts/workflow/gh-comment-trigger-guard.py" --role reviewer -- \
      gh api repos/o/r/pulls/2790/reviews --method POST --input "$P4B_TEST_POSTED_REVIEW" >/dev/null \
  && ! env -u MERGEPATH_P4B_REVIEW_WRITE python3 "$ROOT/scripts/workflow/gh-comment-trigger-guard.py" --role reviewer -- \
      gh api repos/o/r/pulls/2790/reviews --method POST --input "$P4B_TEST_POSTED_REVIEW" >/dev/null 2>&1 \
  && python3 - "$WORK/publication-body" <<'PYTEST'
import pathlib, re, sys
body = pathlib.Path(sys.argv[1]).read_text()
assert not re.search(r'@codex\s+review', body, re.I)
assert '@\u200bCoDeX\nReViEw' in body and '```sh\n' in body
assert '@\u200bCODEX review.js:2' in body
assert '<!-- mergepath-p4b-run: ' in body and '_Posted by scripts/phase-4b-review.sh' in body
assert '<!-- (quoted) mergepath-p4b-request-generation: quoted -->' in body
PYTEST
then pass '#2790: mixed-case/fenced trigger quotes post through the real guard with metadata and fences intact'
else fail "#2790: quoted review refused or presentation damaged (rc=$rc; $out; $(cat "$WORK/publication-quoted.stderr"))"; fi
publication_run ordinary fake-codex-publication-ordinary false env
if [ "$rc" = 1 ] && jq -e --rawfile body "$WORK/publication-body" \
  '.summary as $summary | ($body | contains($summary)) and all(.findings[]; .body as $finding | $body | contains($finding))' \
  "$WORK/publication-ordinary.json" >/dev/null; then
  pass '#2790: ordinary summary and findings stay byte-identical in posted presentation'
else fail "#2790: ordinary review changed (rc=$rc)"; fi
publication_run failed fake-codex-publication-quoted true env
retained=$(jq -r '.validated_verdict_path // empty' <<<"$out")
if [ "$rc" = 3 ] && [ -f "$retained" ] && [ "$(wc -l <"$WORK/publication-attempts" | tr -d ' ')" = 1 ] \
  && jq -e --slurpfile expected "$WORK/publication-quoted.json" \
    '[.validated_verdict.verdict,.validated_verdict.summary,.validated_verdict.findings] ==
     [$expected[0].verdict,$expected[0].summary,$expected[0].findings]' <<<"$out" >/dev/null \
  && jq -e --slurpfile result <(printf '%s' "$out") '. == $result[0].validated_verdict' "$retained" >/dev/null \
  && grep -Fq "$retained" "$WORK/publication-failed.stderr"; then
  pass '#2790: unknown failed POST preserves exact raw verdict and findings in terminal JSON and durable file without reposting'
else fail "#2790: failed POST lost raw findings/evidence or retried (rc=$rc; $out)"; fi
# A valid schema can still quote another owner-reserved marker. The unchanged
# guard must refuse locally, before any transport, and retain the raw sample.
jq '.summary="TIEBREAK_RUNAWAY_ACCEPTED=https://github.com/o/r/pull/2790@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' \
  "$WORK/publication-ordinary.json" >"$WORK/publication-refused.json"
mk_fake fake-codex-publication-refused "cat '$WORK/publication-refused.json'"
publication_run refused fake-codex-publication-refused false env
if [ "$rc" = 3 ] && [ ! -e "$WORK/publication-attempts" ] \
  && jq -e --slurpfile expected "$WORK/publication-refused.json" '.review_posted == false and
    .validated_verdict.summary == $expected[0].summary and .validated_verdict.findings == $expected[0].findings' <<<"$out" >/dev/null; then
  pass '#2790: strict owner-marker refusal precedes transport and retains validated findings'
else fail "#2790: local guard refusal attempted transport or lost findings (rc=$rc; $out)"; fi
# Retention failure must not be advertised as a retained file.
mkdir -p "$WORK/publication-unwritable-state"
printf blocker >"$WORK/publication-unwritable-state/unposted-verdicts"
publication_run unwritable fake-codex-publication-ordinary true env
printf '%s\n' "$out" >"$WORK/publication-unwritable-summary.json"
if [ "$rc" = 3 ] && jq -e --slurpfile expected "$WORK/publication-ordinary.json" \
  '.review_posted == false and [.validated_verdict.verdict,.validated_verdict.summary,.validated_verdict.findings] ==
   [$expected[0].verdict,$expected[0].summary,$expected[0].findings]' <<<"$out" >/dev/null \
  && jq -e '.validated_verdict_path == null and (.validated_verdict_retention_error | length > 0)' <<<"$out" >/dev/null \
  && grep -q 'terminal JSON only' "$WORK/publication-unwritable.stderr"; then
  pass '#2790: retention failure is explicit while terminal JSON still keeps findings'
else fail "#2790: retention failure hidden or raw verdict lost (rc=$rc; $out)"; fi
# A completed POST does not expose the raw verdict in terminal JSON, so a
# failed private copy must not advertise that unavailable fallback (#2790).
mkdir -p "$WORK/publication-unwritable-posted-state"
printf blocker >"$WORK/publication-unwritable-posted-state/unposted-verdicts"
publication_run unwritable-posted fake-codex-publication-ordinary false env
printf '%s\n' "$out" >"$WORK/publication-unwritable-posted-summary.json"
cp "$P4B_TEST_POSTED_REVIEW" "$WORK/publication-unwritable-posted-review.json"
if [ "$rc" = 1 ] && [ "$(wc -l <"$WORK/publication-attempts" | tr -d ' ')" = 1 ] \
  && jq -e '.review_posted == true and .verdict == "CHANGES_REQUESTED"
    and (has("validated_verdict") | not) and (has("validated_verdict_retention_error") | not)' <<<"$out" >/dev/null \
  && jq -e --slurpfile expected "$WORK/publication-ordinary.json" \
    '.body | contains($expected[0].summary) and contains($expected[0].findings[0].body)' \
    "$P4B_TEST_POSTED_REVIEW" >/dev/null \
  && ! grep -Fq 'validated verdict is available in terminal JSON only' "$WORK/publication-unwritable-posted.stderr"; then
  pass '#2790: successful POST with storage failure preserves its posted review without advertising absent terminal evidence'
else fail "#2790: successful POST advertised unavailable terminal evidence (rc=$rc; $out)"; fi
# A late head fence remains an infrastructure refusal, with the same raw
# sample available rather than a new adapter run or a discarded verdict.
publication_run drift fake-codex-publication-ordinary false env \
  P4B_FAKE_LIVE_HEAD2=cccccccccccccccccccccccccccccccccccccccc P4B_FAKE_LIVE_HEAD2_FROM=2
if [ "$rc" = 3 ] && [ ! -e "$WORK/publication-attempts" ] \
  && jq -e --slurpfile expected "$WORK/publication-ordinary.json" \
    '.review_posted == false and (.reason | contains("head changed")) and
     .validated_verdict.summary == $expected[0].summary and .validated_verdict.findings == $expected[0].findings' <<<"$out" >/dev/null \
  && [ -f "$(jq -r '.validated_verdict_path' <<<"$out")" ]; then
  pass '#2790: late pre-POST head refusal retains its status/reason and exact validated sample'
else fail "#2790: late head fence lost evidence or attempted transport (rc=$rc; $out)"; fi
# Successful previews expose the exact native adapter result, before the
# publication-only trigger/record-marker normalization (#2790).
mkdir -p "$WORK/publication-dry-adapters"
cat > "$WORK/publication-dry-adapters/review-via-codex.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
"$P4B_PUBLICATION_NATIVE_ADAPTER" "$@" > "$P4B_PUBLICATION_RAW_VERDICT"
cat "$P4B_PUBLICATION_RAW_VERDICT"
SH
chmod +x "$WORK/publication-dry-adapters/review-via-codex.sh"
rm -f "$P4B_TEST_POSTED_REVIEW" "$WORK/publication-attempts"
set +e
out=$(PATH="$BIN:$PATH" MERGEPATH_REVIEW_POLICY_PATH="$POLICY_ON" \
  CODEX_BIN="$BIN/fake-codex-publication-quoted" P4B_ADAPTER_TIMEOUT_SECONDS=3 \
  P4B_ADAPTER_DIR="$WORK/publication-dry-adapters" \
  P4B_PUBLICATION_NATIVE_ADAPTER="$AD_CODEX" P4B_PUBLICATION_RAW_VERDICT="$WORK/publication-dry-raw.json" \
  P4B_ACCT_STATE_DIR="$WORK/publication-dry-state" P4B_GH_AS_REVIEWER="$WORK/publication-reviewer" \
  P4B_PUBLICATION_ROOT="$ROOT" P4B_PUBLICATION_ATTEMPTS="$WORK/publication-attempts" \
  P4B_ISSUE_LOG="$WORK/publication-dry-issues" \
  bash "$ORCH" 2790 --repo o/r --author claude --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    --diff-file "$DIFF" --dry-run 2>"$WORK/publication-dry.stderr")
rc=$?
set -e
if [ "$rc" = 1 ] && jq -e --slurpfile raw "$WORK/publication-dry-raw.json" \
  '.dry_run == true and .review_posted == false and .validated_verdict == $raw[0]
   and .validated_verdict.review_input.head_sha == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' <<<"$out" >/dev/null; then
  pass '#2790: successful dry-run returns the complete exact raw bound verdict with reserved quotes and record markers'
else fail "#2790: dry-run raw verdict changed (rc=$rc; $out)"; fi
if [ "$rc" = 1 ] && [ ! -e "$WORK/publication-attempts" ] && [ ! -e "$P4B_TEST_POSTED_REVIEW" ] \
  && [ ! -e "$WORK/publication-dry-issues" ] && [ ! -e "$WORK/publication-dry-state" ] \
  && jq -e 'has("validated_verdict_path") | not' <<<"$out" >/dev/null; then
  pass '#2790: raw dry-run result publishes nothing and creates no durable verdict/accounting state'
else fail "#2790: dry-run published or retained durable state (rc=$rc; $out)"; fi
# Large valid output reaches a post-validation head fence without depending
# on any OS's ability to POST a large body through older publication paths.
cp "$POLICY_ON" "$WORK/publication-large-policy.yml"
printf '  accounting:\n    enabled: false\n' >> "$WORK/publication-large-policy.yml"
python3 - "$WORK/publication-large.json" <<'PY_LARGE'
import json, pathlib, sys
pathlib.Path(sys.argv[1]).write_text(json.dumps({"verdict":"CHANGES_REQUESTED",
    "summary":"large validated finding", "findings":[{"severity":"P1","path":"x.js","line":2,
    "body":"Keep the entire finding: " + "x" * (1280 * 1024)}], "usage":None,"cli_version":None}))
PY_LARGE
mk_fake fake-codex-publication-large "cat '$WORK/publication-large.json'"
large_diff_digest=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$DIFF")
for large_storage in retained blocked; do
  if [ "$large_storage" = blocked ]; then
    mkdir -p "$WORK/publication-large-$large_storage-state"
    printf blocker >"$WORK/publication-large-$large_storage-state/unposted-verdicts"
  fi
  POLICY_ON="$WORK/publication-large-policy.yml" publication_run "large-$large_storage" fake-codex-publication-large false env \
    P4B_ADAPTER_TIMEOUT_SECONDS=60 P4B_ADAPTER_DIR="$WORK/publication-dry-adapters" \
    P4B_PUBLICATION_NATIVE_ADAPTER="$AD_CODEX" P4B_PUBLICATION_RAW_VERDICT="$WORK/publication-large-$large_storage-raw.json" \
    P4B_FAKE_LIVE_HEAD2=cccccccccccccccccccccccccccccccccccccccc P4B_FAKE_LIVE_HEAD2_FROM=2
  printf '%s\n' "$out" >"$WORK/publication-large-$large_storage-summary.json"
  if [ "$rc" = 3 ] && [ -n "$out" ] && [ ! -e "$WORK/publication-attempts" ] && [ ! -e "$P4B_TEST_POSTED_REVIEW" ] \
    && jq -se --slurpfile raw "$WORK/publication-large-$large_storage-raw.json" --arg digest "$large_diff_digest" \
      'length == 1 and (.[0] | .review_posted == false and (.reason | contains("head changed")) and .validated_verdict == $raw[0]
       and .validated_verdict.review_input.head_sha == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
       and .validated_verdict.review_input.diff_sha256 == $digest
       and .validated_verdict.review_input.reviewed_diff_sha256 == $digest)' <<<"$out" >/dev/null; then
    if [ "$large_storage" = retained ]; then
      retained=$(jq -r '.validated_verdict_path' <<<"$out")
      jq -se --slurpfile raw "$WORK/publication-large-$large_storage-raw.json" 'length == 1 and .[0] == $raw[0]' "$retained" >/dev/null \
        && pass '#2790: large late-head refusal retains the complete bound verdict in terminal JSON and private file' \
        || fail '#2790: large retained evidence differs from the actual adapter verdict'
    else
      jq -e '.validated_verdict_path == null and (.validated_verdict_retention_error | length > 0)' <<<"$out" >/dev/null \
        && grep -q 'terminal JSON only' "$WORK/publication-large-$large_storage.stderr" \
        && pass '#2790: large late-head refusal keeps complete terminal evidence when private retention fails' \
        || fail '#2790: large storage refusal lacks its truthful retention diagnostic'
    fi
  else fail "#2790: large $large_storage refusal lost evidence or changed native binding/transport/exit (rc=$rc)"; fi
done
if bash "$0" --publication-final-summary-only "$WORK/publication-dry-raw.json" "$WORK/publication-large-retained-raw.json"; then
  pass '#2790: final summary preserves complete raw objects without argv transport and keeps small terminal bytes unchanged'
else
  fail '#2790: final summary lost raw evidence, accepted invalid input, or changed terminal bytes'
fi
if [ "${1:-}" = --publication-only ]; then
  echo "Results: $PASS passed, $FAIL failed (#2790 publication controls)"
  [ "$FAIL" = 0 ]; exit $?
fi


#!/usr/bin/env bash
# tests/test_deploy.sh
#
# Unit tests for scripts/deploy.sh. Covers the two guards added /
# tightened by mergepath#286:
#
#   1. Strict-bash BUILD_CMD invocation.
#      The script must run BUILD_CMD under `bash -euo pipefail -c --`
#      rather than plain `bash -c --`. The regression case is a
#      compound command like `false; echo should-not-run`: the old
#      form returns 0 (last segment succeeds), masking the failure;
#      the strict form aborts on `false`. We assert non-zero exit AND
#      that the second segment never wrote its stdout.
#
#   2. Clean-working-tree guard.
#      With a dirty fixture worktree, the script must exit non-zero,
#      print the dirty-tree diagnostic, and list the modified path.
#      With DEPLOY_ALLOW_DIRTY=1, the same dirty fixture must allow
#      the deploy to proceed (we assert by reaching the shimmed
#      op-firebase-deploy step).
#
#   3. Exact-match origin/main guard (guard 2, #2704).
#      On `main` with a local bare `origin`, the script refuses without
#      --force when HEAD is behind, ahead of, or diverged from
#      origin/main (naming both counts), when origin/main is missing
#      after a successful fetch, and when the fetch fails. --force
#      warns and proceeds in each case; an exact match proceeds with no
#      flag; --force still does not bypass the dirty-tree guard.
#
# Strategy: build a self-contained fixture git repo per test, run
# scripts/deploy.sh inside it with --force (to bypass guards 1+2 —
# branch + freshness — which depend on `origin/main` we don't want
# to set up) and --skip-cf-purge. Where the test needs the script
# to reach the deploy step, PATH-shim `op-firebase-deploy` so the
# script's `op-firebase-deploy "${DEPLOY_ARGS[@]}"` succeeds. The
# guard-2 cases instead set up a local bare `origin` (no network).
#
# Bash 3.2 portable.

set -euo pipefail

# The fixtures run git against several repositories by path; an
# inherited GIT_DIR (e.g. from a git hook) would redirect them into the
# caller's real repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY 2>/dev/null || true

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/deploy.sh"

[[ -x "$SCRIPT" ]] || { echo "missing or non-executable $SCRIPT" >&2; exit 1; }

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/test-deploy.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT

PASS=0
FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# ---------------------------------------------------------------------------
# Build a PATH shim that supplies a stub `op-firebase-deploy` so the
# script can reach its deploy step in success cases. The shim records
# its invocation to a per-test log so we can assert reachability.
# ---------------------------------------------------------------------------
STUB_DIR="$WORKDIR/stub-bin"
mkdir -p "$STUB_DIR"

cat >"$STUB_DIR/op-firebase-deploy" <<'STUB'
#!/usr/bin/env bash
echo "stub-op-firebase-deploy: invoked with args: $*" >&2
: "${OFD_LOG:?OFD_LOG must be set by the test}"
{
  printf 'op-firebase-deploy'
  for a in "$@"; do printf '\t%s' "$a"; done
  printf '\n'
} >> "$OFD_LOG"
exit 0
STUB
chmod +x "$STUB_DIR/op-firebase-deploy"

# Helper: build a throwaway git repo on a non-main branch with one
# committed file. Caller sets the working dir's dirty/clean state.
# Every `git config` write names the fixture repo with `-C` rather than
# relying on the subshell's cwd. An unscoped `git config` resolves against
# whatever repository the process is standing in, so one bad `cd` — or one
# copy of these lines pasted outside the subshell — writes the identity into
# the real checkout's .git/config, where every worktree inherits it (#777).
init_fixture_repo() {
  local repo="$1"
  mkdir -p "$repo"
  git init --quiet -b feature/deploy-test "$repo"
  git -C "$repo" config user.email "test@example.com"
  git -C "$repo" config user.name "Test"
  git -C "$repo" config commit.gpgsign false
  echo "initial" > "$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" commit --quiet -m "initial"
}

# Run scripts/deploy.sh inside a fixture repo with sensible defaults.
# Args after `--` are passed to the script.
run_deploy() {
  local repo="$1"; shift
  (
    cd "$repo"
    PATH="$STUB_DIR:$PATH" \
      OFD_LOG="$WORKDIR/ofd-calls.log" \
      bash "$SCRIPT" "$@"
  )
}

# ---------------------------------------------------------------------------
# Case 1: BUILD_CMD='false; echo should-not-run' fails closed under
# strict-bash invocation.
# ---------------------------------------------------------------------------
REPO1="$WORKDIR/case1-strict-bash"
init_fixture_repo "$REPO1"
OUT1="$WORKDIR/case1.out"
ERR1="$WORKDIR/case1.err"
: >"$WORKDIR/ofd-calls.log"

set +e
PATH="$STUB_DIR:$PATH" \
OFD_LOG="$WORKDIR/ofd-calls.log" \
BUILD_CMD='false; echo should-not-run' \
  bash -c "cd '$REPO1' && bash '$SCRIPT' --force --skip-cf-purge" \
  >"$OUT1" 2>"$ERR1"
RC1=$?
set -e

if [[ $RC1 -eq 0 ]]; then
  fail "strict-bash: deploy.sh returned 0 with BUILD_CMD='false; echo should-not-run' — the OLD masking behavior is still live."
# Grep only for a LINE that is exactly 'should-not-run' (the
# `echo should-not-run` output), not any line containing the
# string — the script's own `>> Building: false; echo should-not-run`
# diagnostic echoes BUILD_CMD itself and would false-positive a
# substring match.
elif grep -qE '^should-not-run$' "$OUT1" "$ERR1" 2>/dev/null; then
  fail "strict-bash: deploy.sh ran the second segment of the compound command (output contains a bare 'should-not-run' line). Strict-bash should abort on 'false'."
elif grep -q 'op-firebase-deploy' "$WORKDIR/ofd-calls.log"; then
  fail "strict-bash: deploy.sh reached the op-firebase-deploy step despite the failing build — build failure was masked."
else
  pass "strict-bash: compound BUILD_CMD with leading false fails closed (rc=$RC1, no bare 'should-not-run' line, no deploy)."
fi

# ---------------------------------------------------------------------------
# Case 2: Clean-working-tree guard rejects a dirty fixture worktree.
# ---------------------------------------------------------------------------
REPO2="$WORKDIR/case2-dirty-tree"
init_fixture_repo "$REPO2"
# Introduce a dirty edit so git status --porcelain reports a modified path.
echo "uncommitted change" >> "$REPO2/README.md"

OUT2="$WORKDIR/case2.out"
ERR2="$WORKDIR/case2.err"
: >"$WORKDIR/ofd-calls.log"

set +e
PATH="$STUB_DIR:$PATH" \
OFD_LOG="$WORKDIR/ofd-calls.log" \
  bash -c "cd '$REPO2' && bash '$SCRIPT' --force --skip-cf-purge --skip-build" \
  >"$OUT2" 2>"$ERR2"
RC2=$?
set -e

if [[ $RC2 -eq 0 ]]; then
  fail "dirty-tree: deploy.sh returned 0 from a dirty worktree. Guard 3 missing or non-enforcing."
elif ! grep -q 'working tree is dirty' "$ERR2"; then
  fail "dirty-tree: deploy.sh exited non-zero (rc=$RC2) but did not print the 'working tree is dirty' diagnostic to stderr. stderr was:"
  cat "$ERR2" >&2
elif ! grep -q 'README.md' "$ERR2"; then
  fail "dirty-tree: deploy.sh did not list the modified path (README.md) in its diagnostic. stderr was:"
  cat "$ERR2" >&2
elif grep -q 'op-firebase-deploy' "$WORKDIR/ofd-calls.log"; then
  fail "dirty-tree: deploy.sh reached the op-firebase-deploy step from a dirty worktree."
else
  pass "dirty-tree: deploy.sh exits non-zero with a clear diagnostic and the dirty paths listed (rc=$RC2)."
fi

# ---------------------------------------------------------------------------
# Case 3: DEPLOY_ALLOW_DIRTY=1 break-glass override lets the dirty
# fixture worktree deploy. We use --skip-build so the test doesn't
# depend on `npm` being installed, and check that the shimmed
# op-firebase-deploy was reached.
# ---------------------------------------------------------------------------
REPO3="$WORKDIR/case3-allow-dirty"
init_fixture_repo "$REPO3"
echo "another uncommitted change" >> "$REPO3/README.md"

OUT3="$WORKDIR/case3.out"
ERR3="$WORKDIR/case3.err"
: >"$WORKDIR/ofd-calls.log"

set +e
# Pass trailing args through `--` (`--only hosting`) to exercise the
# non-empty DEPLOY_ARGS path. The empty-DEPLOY_ARGS path is exercised
# separately in Case 4 below (#286 r3 regression).
PATH="$STUB_DIR:$PATH" \
OFD_LOG="$WORKDIR/ofd-calls.log" \
DEPLOY_ALLOW_DIRTY=1 \
  bash -c "cd '$REPO3' && bash '$SCRIPT' --force --skip-build --skip-cf-purge -- --only hosting" \
  >"$OUT3" 2>"$ERR3"
RC3=$?
set -e

if [[ $RC3 -ne 0 ]]; then
  fail "allow-dirty: deploy.sh returned $RC3 with DEPLOY_ALLOW_DIRTY=1 from a dirty worktree. Override is broken. stderr was:"
  cat "$ERR3" >&2
elif ! grep -q 'DEPLOY_ALLOW_DIRTY=1' "$ERR3"; then
  fail "allow-dirty: deploy.sh did not log the DEPLOY_ALLOW_DIRTY=1 override banner to stderr. stderr was:"
  cat "$ERR3" >&2
elif ! grep -q 'op-firebase-deploy' "$WORKDIR/ofd-calls.log"; then
  fail "allow-dirty: deploy.sh did not reach the op-firebase-deploy step despite the override."
else
  pass "allow-dirty: DEPLOY_ALLOW_DIRTY=1 override permits deploy, logs the banner, reaches the deploy step."
fi

# ---------------------------------------------------------------------------
# Case 4 (#286 r3 — nathanpayne-codex Phase 4b finding): empty
# DEPLOY_ARGS must NOT trip the bash 3.2 unbound-variable abort.
# Invoke `deploy.sh --force --skip-build --skip-cf-purge` with NO
# trailing `-- <args>`; the script reaches the op-firebase-deploy
# step with DEPLOY_ARGS=(). Pre-fix: aborts with `DEPLOY_ARGS[@]:
# unbound variable`. Post-fix: expansion is `${ARR[@]+"${ARR[@]}"}`
# which is empty-safe under `set -u`.
# ---------------------------------------------------------------------------
REPO4="$WORKDIR/case4-empty-args-repo"
mkdir -p "$REPO4"
git init -q -b main "$REPO4"
git -C "$REPO4" config user.email a@b.c
git -C "$REPO4" config user.name a
git -C "$REPO4" config commit.gpgsign false
echo init >"$REPO4/README.md"
git -C "$REPO4" add README.md
git -C "$REPO4" commit -q -m init

OUT4="$WORKDIR/case4.out"
ERR4="$WORKDIR/case4.err"
: >"$WORKDIR/ofd-calls-4.log"

set +e
PATH="$STUB_DIR:$PATH" \
OFD_LOG="$WORKDIR/ofd-calls-4.log" \
  bash -c "cd '$REPO4' && bash '$SCRIPT' --force --skip-build --skip-cf-purge" \
  >"$OUT4" 2>"$ERR4"
RC4=$?
set -e

if grep -q 'unbound variable' "$ERR4" 2>/dev/null; then
  fail "empty-args: deploy.sh aborted with 'unbound variable' (#286 r3 regression)."
  cat "$ERR4" >&2
elif [[ $RC4 -ne 0 ]]; then
  fail "empty-args: deploy.sh returned $RC4 (expected 0). stderr was:"
  cat "$ERR4" >&2
elif ! grep -q 'op-firebase-deploy' "$WORKDIR/ofd-calls-4.log"; then
  fail "empty-args: deploy.sh did not reach the op-firebase-deploy step."
  cat "$ERR4" >&2
else
  pass "empty-args: deploy.sh with no trailing DEPLOY_ARGS reaches op-firebase-deploy without unbound-variable abort"
fi

# ---------------------------------------------------------------------------
# Guard 2 (#2704): local HEAD must be exactly origin/main.
#
# Each case gets a `main` checkout at <base>/work whose `origin` is the
# local bare repo <base>/origin.git, so the script's real
# `git fetch origin main` runs offline. Commits reach the bare repo by
# fetching INTO it, so no client push hook runs.
# ---------------------------------------------------------------------------
init_main_with_origin() {
  local base="$1"
  local work="$base/work"
  mkdir -p "$work"
  git init --quiet -b main "$work"
  git -C "$work" config user.email "test@example.com"
  git -C "$work" config user.name "Test"
  git -C "$work" config commit.gpgsign false
  echo "initial" > "$work/README.md"
  git -C "$work" add README.md
  git -C "$work" commit --quiet -m "initial"
  git clone --quiet --bare "$work" "$base/origin.git"
  git -C "$work" remote add origin "$base/origin.git"
  git -C "$work" fetch --quiet origin
}

# fixture_commits <work> <n>: add n local commits.
fixture_commits() {
  local work="$1" n="$2" i=0
  while [[ $i -lt $n ]]; do
    i=$((i + 1))
    echo "change $i $RANDOM" >> "$work/README.md"
    git -C "$work" commit --quiet -am "change $i"
  done
}

# publish_main <base>: make origin's main the work checkout's HEAD.
publish_main() {
  git -C "$1/origin.git" fetch --quiet "$1/work" "+main:main"
}

# run_guard2 <tag> <work> [script args...]: run the script with
# --skip-build --skip-cf-purge; sets G2_RC and writes <tag>.{out,err,ofd}.
G2_RC=0
run_guard2() {
  local tag="$1" work="$2"; shift 2
  : >"$WORKDIR/$tag.ofd"
  set +e
  (
    cd "$work" || exit 99
    unset DEPLOY_ALLOW_DIRTY
    PATH="$STUB_DIR:$PATH" \
      OFD_LOG="$WORKDIR/$tag.ofd" \
      bash "$SCRIPT" --skip-build --skip-cf-purge "$@"
  ) >"$WORKDIR/$tag.out" 2>"$WORKDIR/$tag.err"
  G2_RC=$?
  set -e
}

# expect_g2 <refused|deployed> <tag> <label> [stderr substring...]
# A "!" prefix on a substring asserts its ABSENCE.
expect_g2() {
  local want="$1" tag="$2" label="$3"; shift 3
  local err="$WORKDIR/$tag.err" s
  if [[ "$want" == "refused" ]]; then
    if [[ $G2_RC -eq 0 ]]; then
      fail "$label: exited 0, expected a refusal. stderr was:"; cat "$err" >&2; return 0
    fi
    if grep -q 'op-firebase-deploy' "$WORKDIR/$tag.ofd"; then
      fail "$label: reached op-firebase-deploy despite refusing."; return 0
    fi
  else
    if [[ $G2_RC -ne 0 ]]; then
      fail "$label: exited $G2_RC, expected the deploy to proceed. stderr was:"; cat "$err" >&2; return 0
    fi
    if ! grep -q 'op-firebase-deploy' "$WORKDIR/$tag.ofd"; then
      fail "$label: did not reach op-firebase-deploy."; return 0
    fi
  fi
  for s in "$@"; do
    if [[ "$s" == '!'* ]]; then
      if grep -qF -- "${s#!}" "$err"; then
        fail "$label: stderr unexpectedly contains '${s#!}'. stderr was:"; cat "$err" >&2; return 0
      fi
    elif ! grep -qF -- "$s" "$err"; then
      fail "$label: stderr lacks '$s'. stderr was:"; cat "$err" >&2; return 0
    fi
  done
  pass "$label (rc=$G2_RC)"
}

# Case 5: exact match deploys with no flag and no warning.
B5="$WORKDIR/case5-exact"
init_main_with_origin "$B5"
run_guard2 case5 "$B5/work"
expect_g2 deployed case5 "guard2-exact: HEAD == origin/main deploys without --force" \
  '!Refusing' '!--force:'

# Case 6: behind origin/main refuses, naming both counts; --force proceeds.
B6="$WORKDIR/case6-behind"
init_main_with_origin "$B6"
fixture_commits "$B6/work" 1
publish_main "$B6"
git -C "$B6/work" reset --quiet --hard HEAD~1
run_guard2 case6 "$B6/work"
expect_g2 refused case6 "guard2-behind: 1 behind refuses without --force" \
  'does not exactly match origin/main' '0 commit(s) ahead, 1 commit(s) behind'
run_guard2 case6f "$B6/work" --force
expect_g2 deployed case6f "guard2-behind-force: --force warns and proceeds" \
  '--force: deploying although local HEAD differs from origin/main (0 commit(s) ahead, 1 commit(s) behind)'

# Case 7: ahead of origin/main (unpushed commits) refuses; --force proceeds.
B7="$WORKDIR/case7-ahead"
init_main_with_origin "$B7"
fixture_commits "$B7/work" 2
run_guard2 case7 "$B7/work"
expect_g2 refused case7 "guard2-ahead: 2 unpushed commits refuse without --force" \
  'does not exactly match origin/main' '2 commit(s) ahead, 0 commit(s) behind'
run_guard2 case7f "$B7/work" --force
expect_g2 deployed case7f "guard2-ahead-force: --force warns and proceeds" \
  '--force: deploying although local HEAD differs from origin/main (2 commit(s) ahead, 0 commit(s) behind)'

# Case 8: diverged (1 ahead, 2 behind) refuses and reports both counts.
B8="$WORKDIR/case8-diverged"
init_main_with_origin "$B8"
fixture_commits "$B8/work" 2
publish_main "$B8"
git -C "$B8/work" reset --quiet --hard HEAD~2
fixture_commits "$B8/work" 1
run_guard2 case8 "$B8/work"
expect_g2 refused case8 "guard2-diverged: 1 ahead / 2 behind refuses without --force" \
  'does not exactly match origin/main' '1 commit(s) ahead, 2 commit(s) behind'

# Case 9: the fetch succeeds but origin/main does not exist (no fetch
# refspec maps main to refs/remotes/origin/main). Refuses without
# --force; --force warns and proceeds. The fetch-failed diagnostic must
# be absent, proving this is the post-fetch branch.
B9="$WORKDIR/case9-missing"
init_main_with_origin "$B9"
git -C "$B9/work" config --unset-all remote.origin.fetch
git -C "$B9/work" update-ref -d refs/remotes/origin/main
run_guard2 case9 "$B9/work"
expect_g2 refused case9 "guard2-missing: origin/main unavailable after a successful fetch refuses without --force" \
  'origin/main is unavailable after fetch' "!'git fetch origin main' failed"
if git -C "$B9/work" rev-parse --verify --quiet origin/main >/dev/null; then
  fail "guard2-missing: fixture invalid, the script's fetch created origin/main."
fi
run_guard2 case9f "$B9/work" --force
expect_g2 deployed case9f "guard2-missing-force: --force warns and proceeds" \
  '--force: origin/main is unavailable after fetch' '!git fetch failed'

# Case 10: the fetch itself fails (origin points at a missing path).
# A stale origin/main equal to HEAD is still present, so only the
# fetch-failure branch can refuse. --force warns and proceeds.
B10="$WORKDIR/case10-fetch-fails"
init_main_with_origin "$B10"
git -C "$B10/work" remote set-url origin "$B10/no-such-origin.git"
run_guard2 case10 "$B10/work"
expect_g2 refused case10 "guard2-fetch-fails: failed fetch refuses without --force" \
  "'git fetch origin main' failed"
run_guard2 case10f "$B10/work" --force
expect_g2 deployed case10f "guard2-fetch-fails-force: --force warns and proceeds" \
  '--force: git fetch failed'

# Case 11: --force bypasses guard 2 but not the dirty-tree guard.
B11="$WORKDIR/case11-force-dirty"
init_main_with_origin "$B11"
fixture_commits "$B11/work" 1
echo "uncommitted" >> "$B11/work/README.md"
run_guard2 case11 "$B11/work" --force
expect_g2 refused case11 "guard2-force-dirty: --force on an ahead, dirty main still hits the dirty-tree guard" \
  '--force: deploying although local HEAD differs' 'working tree is dirty'

# Case 12: --help describes the stricter guard and still prints the
# whole Usage block (the header line range tracks the comment).
B12="$WORKDIR/case12-help"
init_fixture_repo "$B12"
run_guard2 case12 "$B12" --help
if [[ $G2_RC -ne 0 ]]; then
  fail "help: --help exited $G2_RC"
elif ! grep -qF 'ahead of it (unpushed commits)' "$WORKDIR/case12.out"; then
  fail "help: --help does not describe the exact-match guard. stdout was:"; cat "$WORKDIR/case12.out" >&2
elif ! grep -qF 'scripts/deploy.sh --skip-cf-purge' "$WORKDIR/case12.out"; then
  fail "help: --help truncates the Usage block. stdout was:"; cat "$WORKDIR/case12.out" >&2
elif grep -qF 'Environment:' "$WORKDIR/case12.out"; then
  fail "help: --help runs past the Usage block. stdout was:"; cat "$WORKDIR/case12.out" >&2
else
  pass "help: --help describes the exact-match guard and prints the full Usage block"
fi

# ---------------------------------------------------------------------------
# Cases 13-18 (wave audit of 04d0c824): a clean `git status` must not hide a
# file Hosting would upload. Each fixture is a feature-branch repo with a
# firebase.json naming public/ (tracked source) and dist/ (build output), run
# with --force so only guard 3 and the deployable-file check are in play.
# ---------------------------------------------------------------------------
init_hosting_repo() {  # <repo>
  init_fixture_repo "$1"
  printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist"}]}' >"$1/firebase.json"
  printf '%s\n' '*.pem' '*.key' 'service-account.json' '.env*' 'dist/' >"$1/.gitignore"
  mkdir -p "$1/public"
  echo '<h1>hi</h1>' >"$1/public/index.html"
  git -C "$1" add firebase.json .gitignore public/index.html
  git -C "$1" commit --quiet -m "hosting"
}
run_guard3() {  # <tag> <repo> [env assignments...] -- sets G2_RC, as run_guard2 does
  local tag="$1" repo="$2"; shift 2
  : >"$WORKDIR/$tag.ofd"
  set +e
  (
    cd "$repo" || exit 99
    unset DEPLOY_ALLOW_DIRTY
    env PATH="$STUB_DIR:$PATH" OFD_LOG="$WORKDIR/$tag.ofd" "$@" \
      bash "$SCRIPT" --force --skip-cf-purge ${G3_SKIP_BUILD---skip-build} ${G3_FORWARD:+-- $G3_FORWARD}
  ) >"$WORKDIR/$tag.out" 2>"$WORKDIR/$tag.err"
  G2_RC=$?
  set -e
}

# Case 13: status.showUntrackedFiles=no must not hide an untracked asset.
B13="$WORKDIR/case13-untracked-hidden"
init_hosting_repo "$B13"
git -C "$B13" config status.showUntrackedFiles no
echo 'draft' >"$B13/public/draft.html"
run_guard3 case13 "$B13"
expect_g2 refused case13 "untracked-hidden: an untracked public/ file refuses even with status.showUntrackedFiles=no" \
  'working tree is dirty' 'public/draft.html'

# Case 14: an ignored credential under a tracked public/ directory refuses.
B14="$WORKDIR/case14-ignored-public"
init_hosting_repo "$B14"
echo 'secret' >"$B14/public/service-account.json"
run_guard3 case14 "$B14"
expect_g2 refused case14 "ignored-public: an ignored service-account.json under public/ refuses" \
  'or symlinks, sit in a Hosting public directory (before the build)' 'public/service-account.json'

# Case 15: build output under an ignored dist/ deploys; a key there refuses.
B15="$WORKDIR/case15-build-output"
init_hosting_repo "$B15"
mkdir -p "$B15/dist"
echo '<h1>built</h1>' >"$B15/dist/index.html"
run_guard3 case15 "$B15"
expect_g2 deployed case15 "build-output: ordinary ignored build output under dist/ deploys" \
  '!ignored files sit in a Hosting public directory'
echo 'key' >"$B15/dist/server.key"
run_guard3 case15b "$B15"
expect_g2 refused case15b "build-output-key: a credential-shaped file under dist/ refuses" \
  'or symlinks, sit in a Hosting public directory' 'dist/server.key' '!dist/index.html'

# Case 16: the build itself can place a file Hosting would upload.
B16="$WORKDIR/case16-after-build"
init_hosting_repo "$B16"
G3_SKIP_BUILD="" run_guard3 case16 "$B16" BUILD_CMD='mkdir -p dist && echo k=v >dist/.env.production'
expect_g2 refused case16 "after-build: a credential the build wrote into dist/ refuses before the deploy" \
  'or symlinks, sit in a Hosting public directory (after the build)' 'dist/.env.production'

# Case 17: DEPLOY_ALLOW_DIRTY=1 is the break-glass for this check too.
run_guard3 case17 "$B14" DEPLOY_ALLOW_DIRTY=1
expect_g2 deployed case17 "ignored-allow-dirty: DEPLOY_ALLOW_DIRTY=1 deploys with a logged banner" \
  'DEPLOY_ALLOW_DIRTY=1: deploying with files and symlinks guard 3 flagged' 'public/service-account.json'

# Case 18: an unparseable firebase.json refuses; the upload set is unknown.
B18="$WORKDIR/case18-bad-firebase-json"
init_hosting_repo "$B18"
echo '{not json' >"$B18/firebase.json"
git -C "$B18" commit --quiet -am "break firebase.json"
run_guard3 case18 "$B18"
expect_g2 refused case18 "bad-firebase-json: an unparseable firebase.json refuses" \
  'firebase.json could not be parsed'

# Cases 19-22 (Codex and CodeRabbit on #3046).
# Case 19: firebase.json is read as the Firebase CLI reads it (cjson), so a
# commented configuration deploys; the comment's slashes inside a string stay.
B19="$WORKDIR/case19-commented-json"
init_hosting_repo "$B19"
cat >"$B19/firebase.json" <<'JSON'
{
  // Hosting site
  "hosting": [ /* the static site */ {"target": "site", "public": "public", "headers": [{"source": "//cdn/**", "headers": []}]},
               {"target": "app", "public": "dist"} ]
}
JSON
git -C "$B19" commit --quiet -am "comment firebase.json"
run_guard3 case19 "$B19"
expect_g2 deployed case19 "commented-json: a firebase.json with comments deploys" '!could not be parsed'
echo 'secret' >"$B19/public/service-account.json"
run_guard3 case19b "$B19"
expect_g2 refused case19b "commented-json-still-checked: the commented configuration's public/ is still checked" 'public/service-account.json'

# Case 20: a file the target's Hosting `ignore` excludes is never uploaded,
# so it does not refuse; without that ignore it does.
B20="$WORKDIR/case20-hosting-ignore"
init_hosting_repo "$B20"
printf '%s\n' '.DS_Store' >>"$B20/.gitignore"
git -C "$B20" commit --quiet -am "ignore .DS_Store"
touch "$B20/public/.DS_Store"
run_guard3 case20 "$B20"
expect_g2 refused case20 "hosting-ignore-absent: an ignored public/.DS_Store refuses when Hosting would upload it" 'public/.DS_Store'
printf '%s\n' '{"hosting":[{"target":"site","public":"public","ignore":["firebase.json","**/.*","**/node_modules/**"]},{"target":"app","public":"dist"}]}' >"$B20/firebase.json"
git -C "$B20" commit --quiet -am "hosting ignore"
run_guard3 case20b "$B20"
expect_g2 deployed case20b "hosting-ignore: a file the target's ignore globs exclude does not refuse" '!public/.DS_Store'
echo 'secret' >"$B20/public/service-account.json"
run_guard3 case20c "$B20"
expect_g2 refused case20c "hosting-ignore-narrow: the ignore globs exclude only what they match" 'public/service-account.json' '!public/.DS_Store'

# Case 21: Git quotes unusual names unless -z; a credential with a non-ASCII
# name under build output must still be matched.
B21="$WORKDIR/case21-quoted-path"
init_hosting_repo "$B21"
mkdir -p "$B21/dist/café"
echo 'key' >"$B21/dist/café/clé.key"
run_guard3 case21 "$B21"
expect_g2 refused case21 "quoted-path: a non-ASCII credential name under dist/ refuses" 'dist/café/clé.key'

# Case 22: the documented `.env*` covers names like .envrc.
B22="$WORKDIR/case22-envrc"
init_hosting_repo "$B22"
mkdir -p "$B22/dist"
echo 'export X=1' >"$B22/dist/.envrc"
run_guard3 case22 "$B22"
expect_g2 refused case22 "envrc: dist/.envrc matches the documented .env* pattern" 'dist/.envrc'

# Case 23 (CodeRabbit on #3046): a build that writes a credential into a
# Hosting directory no .gitignore covers is refused after the build.
B23="$WORKDIR/case23-unignored-build-output"
init_hosting_repo "$B23"
grep -v '^dist/$' "$B23/.gitignore" | grep -v '^service-account.json$' >"$B23/.gitignore.new"
mv "$B23/.gitignore.new" "$B23/.gitignore"
git -C "$B23" commit --quiet -am "dist not ignored"
G3_SKIP_BUILD="" run_guard3 case23 "$B23" BUILD_CMD='mkdir -p dist && echo k >dist/service-account.json && echo hi >dist/index.html'
expect_g2 refused case23 "unignored-build-output: a credential the build writes into an un-ignored dist/ refuses after the build" \
  'sit in a Hosting public directory (after the build)' 'dist/service-account.json' '!dist/index.html'

# Case 24: a failed tracked-file read fails closed instead of treating a
# source directory as build output. A git shim fails only that read.
B24="$WORKDIR/case24-tracked-read-fails"
init_hosting_repo "$B24"
touch "$B24/public/.DS_Store"
printf '%s\n' '.DS_Store' >>"$B24/.gitignore"
git -C "$B24" commit --quiet -am "ignore .DS_Store"
mkdir -p "$WORKDIR/case24-bin"
REAL_GIT="$(command -v git)"
cat >"$WORKDIR/case24-bin/git" <<SHIM
#!/usr/bin/env bash
if [ "\$*" = "ls-files -- public" ]; then echo "fatal: index.lock held" >&2; exit 128; fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$WORKDIR/case24-bin/git"
run_guard3 case24 "$B24" PATH="$WORKDIR/case24-bin:$STUB_DIR:$PATH"
expect_g2 refused case24 "tracked-read-fails: a failed tracked-file read refuses rather than downgrading public/ to build output" \
  'index.lock held' '!Deploying via'

# Case 25 (CodeRabbit on #3046): `**` is recursive only as a whole path
# segment, as in Hosting's matcher. `**.json` stays within one segment, so a
# nested credential is still uploaded and refuses; `**/*.json` excludes it.
B25="$WORKDIR/case25-glob-segment"
init_hosting_repo "$B25"
mkdir -p "$B25/dist/nested"
echo k >"$B25/dist/nested/service-account.json"
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["**.json"]}]}' >"$B25/firebase.json"
git -C "$B25" commit --quiet -am "segment-local ignore"
run_guard3 case25 "$B25"
expect_g2 refused case25 "glob-segment: ignore **.json does not reach a nested dist/nested/service-account.json" 'dist/nested/service-account.json'
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["**/*.json"]}]}' >"$B25/firebase.json"
git -C "$B25" commit --quiet -am "recursive ignore"
run_guard3 case25b "$B25"
expect_g2 deployed case25b "glob-recursive: ignore **/*.json excludes the nested file Hosting will not upload" '!dist/nested/service-account.json'

# Case 26 (CodeRabbit on #3046): the guard needs no jq. A jq that fails when
# called sits first on PATH; the deploy still reads firebase.json and runs.
B26="$WORKDIR/case26-no-jq"
init_hosting_repo "$B26"
mkdir -p "$WORKDIR/case26-bin"
printf '#!/usr/bin/env bash\necho "jq was called" >&2\nexit 127\n' >"$WORKDIR/case26-bin/jq"
chmod +x "$WORKDIR/case26-bin/jq"
run_guard3 case26 "$B26" PATH="$WORKDIR/case26-bin:$STUB_DIR:$PATH"
expect_g2 deployed case26 "no-jq: the Hosting guard reads firebase.json without jq" '!jq was called'

# Case 27 (Codex and CodeRabbit on #3046): a glob with a character class is
# not honoured, because an ERE approximation can skip a file Hosting uploads.
# What it names is checked instead, so the credential refuses.
B27="$WORKDIR/case27-char-class"
init_hosting_repo "$B27"
mkdir -p "$B27/dist"
echo k >"$B27/dist/credentials[prod].json"
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["credentials[prod].json"]}]}' >"$B27/firebase.json"
git -C "$B27" commit --quiet -am "char-class ignore"
run_guard3 case27 "$B27"
expect_g2 refused case27 "char-class: a class glob is not honoured, so a literal credentials[prod].json refuses" 'dist/credentials[prod].json'

# Case 28: Hosting's built-in ignores apply even with `ignore: []`.
B28="$WORKDIR/case28-builtin-ignores"
init_hosting_repo "$B28"
printf '%s\n' '.firebase/' 'firebase-debug.log' >>"$B28/.gitignore"
printf '%s\n' '{"hosting":[{"target":"site","public":"public","ignore":[]},{"target":"app","public":"dist"}]}' >"$B28/firebase.json"
git -C "$B28" commit --quiet -am "builtin ignores"
mkdir -p "$B28/public/.firebase"
echo cache >"$B28/public/.firebase/hosting.site.cache"
echo log >"$B28/public/firebase-debug.log"
run_guard3 case28 "$B28"
expect_g2 deployed case28 "builtin-ignores: .firebase/ cache and firebase-debug.log never refuse" '!hosting.site.cache' '!firebase-debug.log'

# Case 29 (Codex and CodeRabbit on #3046): none of the class forms that an
# ERE translation got wrong may skip a credential Hosting uploads: a negated
# class or range reaching "/", a leading or literal hyphen, an empty negated
# class, a POSIX class, or a backslash escape.
B29="$WORKDIR/case29-unsupported-globs"
init_hosting_repo "$B29"
mkdir -p "$B29/dist/credentials"
for f in credentials/service-account.json credentials-prod.json credentials_.json credentials-x.json; do
  echo k >"$B29/dist/$f"
done
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["credentials[!x]*.json","credentials[.-0]*.json","credentials[!-_]*.json","credentials[!]*.json","credentials[-a].json","credentials[[:punct:]]prod.json","credentials\\-x.json"]}]}' >"$B29/firebase.json"
git -C "$B29" commit --quiet -am "unsupported globs"
run_guard3 case29 "$B29"
expect_g2 refused case29 "unsupported-globs: class and escape globs skip nothing" \
  'dist/credentials/service-account.json' 'dist/credentials-prod.json' 'dist/credentials_.json' 'dist/credentials-x.json'

# Case 30: the supported syntax is still honoured next to a dropped glob.
B30="$WORKDIR/case30-supported-beside-dropped"
init_hosting_repo "$B30"
mkdir -p "$B30/dist/keys"
echo k >"$B30/dist/keys/site.pem"
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["credentials[ab].json","keys/*.pem"]}]}' >"$B30/firebase.json"
git -C "$B30" commit --quiet -am "supported beside dropped"
run_guard3 case30 "$B30"
expect_g2 deployed case30 "supported-beside-dropped: keys/*.pem is still honoured when a class glob is dropped" '!dist/keys/site.pem'

# Case 31 (CodeRabbit on #3046): brace and extglob ignores are dropped like
# classes, so a literally named credential they would skip is checked.
B31="$WORKDIR/case31-brace-extglob"
init_hosting_repo "$B31"
mkdir -p "$B31/dist"
echo k >"$B31/dist/credentials{prod,dev}.json"
echo k >"$B31/dist/credentials@(prod|dev).json"
printf '%s\n' '{"hosting":[{"target":"site","public":"public"},{"target":"app","public":"dist","ignore":["credentials{prod,dev}.json","credentials@(prod|dev).json"]}]}' >"$B31/firebase.json"
git -C "$B31" commit --quiet -am "brace and extglob ignores"
run_guard3 case31 "$B31"
expect_g2 refused case31 "brace-extglob: brace and extglob ignores skip nothing" 'dist/credentials{prod,dev}.json' 'dist/credentials@(prod|dev).json'

# Case 32 (CodeRabbit and Codex on #3046, #3050): a forwarded option that
# changes the upload set refuses, since guard 3 reads only firebase.json.
B32="$WORKDIR/case32-forwarded-override"
init_hosting_repo "$B32"
for opt in --config=firebase.prod.json --public=dist; do
  G3_FORWARD="$opt --only hosting" run_guard3 "case32$opt" "$B32"
  expect_g2 refused "case32$opt" "forwarded-override: $opt refuses" "forwarded option '$opt'"
done
G3_FORWARD="--only hosting" run_guard3 case32c "$B32"
expect_g2 deployed case32c "forwarded-ordinary: an ordinary forwarded option still deploys" '!forwarded option'
G3_FORWARD="--public=dist" run_guard3 case32d "$B32" DEPLOY_ALLOW_DIRTY=1
expect_g2 deployed case32d "forwarded-override-break-glass: DEPLOY_ALLOW_DIRTY=1 deploys with a banner" "deploying with '--public=dist'"

# Case 33 (CodeRabbit and Codex on #3046, #3050): a directory symlink in a
# Hosting directory refuses, since Hosting follows it and git does not. A file
# symlink is listed by git as usual and must neither refuse nor end the scan.
B33="$WORKDIR/case33-dir-symlink"
init_hosting_repo "$B33"
mkdir -p "$B33/private"
echo k >"$B33/private/service-account.json"
printf '%s\n' 'private/' >>"$B33/.gitignore"
ln -s ../private "$B33/public/assets"
git -C "$B33" add public/assets .gitignore
git -C "$B33" commit --quiet -m "tracked dir symlink"
run_guard3 case33 "$B33"
expect_g2 refused case33 "dir-symlink: a tracked directory symlink in public/ refuses" 'public/assets (directory symlink)'
run_guard3 case33b "$B33" DEPLOY_ALLOW_DIRTY=1
expect_g2 deployed case33b "dir-symlink-break-glass: DEPLOY_ALLOW_DIRTY=1 deploys and lists it" 'public/assets (directory symlink)'

# Case 34 (CodeRabbit on #3046): a file symlink alone deploys; listed after a
# directory symlink, it does not hide the refusal.
B34="$WORKDIR/case34-file-symlink"
init_hosting_repo "$B34"
ln -s index.html "$B34/public/zz-alias.html"
git -C "$B34" add public/zz-alias.html
git -C "$B34" commit --quiet -m "file symlink"
run_guard3 case34 "$B34"
expect_g2 deployed case34 "file-symlink: a file symlink in public/ deploys" '!directory symlink'
mkdir -p "$B34/private"
printf '%s\n' 'private/' >>"$B34/.gitignore"
ln -s ../private "$B34/public/aa-assets"
git -C "$B34" add public/aa-assets .gitignore
git -C "$B34" commit --quiet -m "dir symlink beside file symlink"
run_guard3 case34b "$B34"
expect_g2 refused case34b "file-and-dir-symlink: a directory symlink still refuses beside a file symlink" 'public/aa-assets (directory symlink)'

# Case 35 (wave audit of c5532076): a tracked file symlink in public/ whose
# target is outside it refuses, since Hosting uploads the target's content.
B35="$WORKDIR/case35-file-symlink-out"
init_hosting_repo "$B35"
mkdir -p "$B35/private"
echo k >"$B35/private/service-account.json"
printf '%s\n' 'private/' >>"$B35/.gitignore"
ln -s ../private/service-account.json "$B35/public/config.json"
git -C "$B35" add public/config.json .gitignore
git -C "$B35" commit --quiet -m "file symlink out of public"
run_guard3 case35 "$B35"
expect_g2 refused case35 "file-symlink-out: a file symlink to a credential outside public/ refuses" 'public/config.json (symlink to a file outside public)'
ln -s missing.html "$B35/public/dangling.html"
git -C "$B35" rm --quiet --cached public/config.json
rm "$B35/public/config.json"
git -C "$B35" add public/dangling.html
git -C "$B35" commit --quiet -m "dangling symlink"
run_guard3 case35b "$B35"
expect_g2 refused case35b "dangling-symlink: a symlink that does not resolve refuses" 'public/dangling.html (symlink to a file outside public)'

# Case 36 (wave audit of c5532076): run from a subdirectory, the guards still
# read the root firebase.json (Firebase searches upward for it), so an
# ignored credential under public/ still refuses.
B36="$WORKDIR/case36-subdir"
init_hosting_repo "$B36"
mkdir -p "$B36/tools"
echo k >"$B36/tools/README.md"
git -C "$B36" add tools/README.md
git -C "$B36" commit --quiet -m "subdir"
echo k >"$B36/public/service-account.json"
run_guard3 case36 "$B36/tools"
expect_g2 refused case36 "subdir: started from a subdirectory, the guard still checks the root public/" 'public/service-account.json'

# Case 37 (CodeRabbit on #3058): relative git location variables are
# resolved against the caller's directory before the cd to the root, so a
# run from tools/ with GIT_DIR=../.git still reads the right repository and
# still refuses the ignored credential.
run_guard3 case37 "$B36/tools" GIT_DIR=../.git GIT_WORK_TREE=..
expect_g2 refused case37 "relative-git-env: GIT_DIR/GIT_WORK_TREE relative to a subdirectory still reach the repository" 'public/service-account.json'

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo
echo "test_deploy.sh: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then
  exit 1
fi
exit 0

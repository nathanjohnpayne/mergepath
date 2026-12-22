#!/usr/bin/env bash
set -euo pipefail

# Canonical deploy wrapper for projects that use op-firebase-deploy.
#
# Enforces three guards before calling the deploy chain:
#   1. Current branch is `main`.
#   2. Local `HEAD` is exactly `origin/main`: neither behind it nor
#      ahead of it (unpushed commits), and `origin/main` was fetched
#      and exists. A failed fetch or a missing `origin/main` refuses.
#   3. The working tree is clean, and no ignored file sits where Hosting uploads.
#
# These three guards together prevent the stale-worktree class of deploy
# (documented in https://github.com/nathanjohnpayne/mergepath/issues/77):
# an agent working in a feature branch, stale worktree, or with
# uncommitted in-progress edits accidentally deploying a dist/ output
# that does not match what reviewers have seen merged on main.
#
# After the guards pass, the script:
#   - Builds (default: `npm run build`; configurable via $BUILD_CMD).
#     The build command is run under `bash -euo pipefail -c --` so a
#     compound command (e.g. `npm run lint && npm run build`) fails
#     closed if any step errors, rather than masking earlier failures
#     behind the exit code of the final segment.
#   - Deploys (`op-firebase-deploy`; any arguments after `--` are passed
#     through, e.g. `--only hosting`).
#   - Purges Cloudflare cache (if CF_API_TOKEN + CF_ZONE_ID are set).
#
# Usage:
#   scripts/deploy.sh                       # full deploy from main
#   scripts/deploy.sh -- --only hosting     # scope the op-firebase-deploy call
#   scripts/deploy.sh --force               # bypass guards 1 + 2 (not the dirty-tree guard)
#   scripts/deploy.sh --skip-build          # assume dist/ is already built
#   scripts/deploy.sh --skip-cf-purge       # skip the Cloudflare purge step
#
# Environment:
#   BUILD_CMD            Build command (default: "npm run build").
#   CF_API_TOKEN         Cloudflare API token with Purge Cache permission.
#                        Typical source: 1Password (op read ...).
#   CF_ZONE_ID           Cloudflare zone ID for the project domain.
#   DEPLOY_ALLOW_DIRTY   Set to "1" to bypass the clean-working-tree guard
#                        and the deployable-file check that goes with it.
#                        Break-glass only — never set during routine deploys.
#                        See DEPLOYMENT.md § Deploy guards.
#
# See DEPLOYMENT.md § Deploy flow for full documentation.

FORCE=false
BUILD_SKIP=false
CF_PURGE_SKIP=false
DEPLOY_ARGS=()

usage() {
  sed -n '3,35p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force)         FORCE=true; shift ;;
    --skip-build)    BUILD_SKIP=true; shift ;;
    --skip-cf-purge) CF_PURGE_SKIP=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    --)              shift; DEPLOY_ARGS+=("$@"); break ;;
    *)               DEPLOY_ARGS+=("$1"); shift ;;
  esac
done

# Every guard and the deploy run from the repository root. The Firebase CLI
# finds firebase.json by searching upward from its working directory, while
# the Hosting guard reads ./firebase.json; started from a subdirectory, the
# guard would read nothing and skip the check while Firebase still deployed
# the root config (wave audit of c5532076).
# Relative git location variables are relative to the caller's directory;
# make them absolute first, so they still name the same paths after the cd.
for git_var in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR; do
  git_val="${!git_var:-}"
  if [[ -n "$git_val" && "$git_val" != /* ]]; then
    export "$git_var=$PWD/$git_val"
  fi
done
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "Refusing to deploy: not inside a git repository." >&2
  exit 1
}
cd "$REPO_ROOT" || { echo "Refusing to deploy: cannot enter $REPO_ROOT." >&2; exit 1; }
if ! command -v realpath >/dev/null 2>&1; then
  echo "Refusing to deploy: realpath is required to check Hosting symlinks." >&2
  exit 1
fi

# Guard 1: must be on main
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$CURRENT_BRANCH" != "main" ]]; then
  if [[ "$FORCE" == "true" ]]; then
    echo "⚠️  --force: deploying from '$CURRENT_BRANCH' (not main)" >&2
  else
    cat >&2 <<EOF
Refusing to deploy: current branch is '$CURRENT_BRANCH', not 'main'.

Deploys should ship main's state — the site must match what reviewers
have seen in merged PRs. Worktrees and feature branches are routinely
behind main and will silently ship stale builds (see mergepath#77).

To override (break-glass only): scripts/deploy.sh --force
EOF
    exit 1
  fi
fi

# Guard 2: local HEAD must be exactly origin/main
# Fail closed on fetch failure — stale origin/main metadata would
# silently defeat the freshness check and re-open the exact class
# of failure #77 closes.
if ! git fetch --quiet origin main 2>/dev/null; then
  if [[ "$FORCE" == "true" ]]; then
    echo "⚠️  --force: git fetch failed; skipping freshness verification" >&2
  else
    cat >&2 <<EOF
Refusing to deploy: 'git fetch origin main' failed, so freshness
against origin/main cannot be verified.

Network down? Try again once connectivity is restored.

To override (break-glass only): scripts/deploy.sh --force
EOF
    exit 1
  fi
fi

# A fetch can succeed without creating origin/main (for example, a
# remote whose fetch refspec does not map main to refs/remotes/origin/main).
# That leaves nothing to compare against, so it refuses too rather than
# skipping the check (#2704).
#
# Otherwise HEAD must equal origin/main exactly. Behind ships a stale
# build; ahead ships local commits no reviewer saw merged. Both counts
# are reported so a diverged checkout is visible as such.
if ! git rev-parse --verify --quiet origin/main >/dev/null; then
  if [[ "$FORCE" == "true" ]]; then
    echo "⚠️  --force: origin/main is unavailable after fetch; skipping exact-match verification" >&2
  else
    cat >&2 <<EOF
Refusing to deploy: origin/main is unavailable after fetch, so local
HEAD cannot be verified against the merged main commit.

Check that the 'origin' remote fetches main into origin/main.

To override (break-glass only): scripts/deploy.sh --force
EOF
    exit 1
  fi
else
  LOCAL_HEAD="$(git rev-parse HEAD)"
  ORIGIN_HEAD="$(git rev-parse origin/main)"
  if [[ "$LOCAL_HEAD" != "$ORIGIN_HEAD" ]]; then
    AHEAD="$(git rev-list --count origin/main..HEAD)"
    BEHIND="$(git rev-list --count HEAD..origin/main)"
    if [[ "$FORCE" == "true" ]]; then
      echo "⚠️  --force: deploying although local HEAD differs from origin/main ($AHEAD commit(s) ahead, $BEHIND commit(s) behind)" >&2
    else
      cat >&2 <<EOF
Refusing to deploy: local HEAD does not exactly match origin/main
($AHEAD commit(s) ahead, $BEHIND commit(s) behind).

Deploys must ship the reviewed, merged origin/main commit.
  Behind: git pull --ff-only && scripts/deploy.sh
  Ahead:  local-only commits have not been merged; land them through a
          pull request or drop them, then update main and redeploy.

To override (break-glass only): scripts/deploy.sh --force
EOF
      exit 1
    fi
  fi
fi

# Guard 3: working tree must be clean
#
# `git status --porcelain --untracked-files=all` prints one line per
# modified, staged, or untracked path and is empty when the worktree
# matches HEAD with the index. `--untracked-files=all` is explicit because a
# local `status.showUntrackedFiles=no` would otherwise hide new files that
# Hosting uploads. Deploying from a dirty tree silently ships whatever the
# in-progress edits compile to — that diverges from the merged-on-main
# state that reviewers signed off on (same failure class as #77).
#
# A clean status still lists no IGNORED file, and Hosting uploads whatever
# its public directory holds, ignored or not: a `service-account.json`,
# `*.pem` or `.env` the repository ignores, dropped under `public/`, passes
# `git status` and ships (wave audit of 04d0c824). So the Hosting public
# directories named in firebase.json are checked too:
#   * a directory with tracked files is source, reviewed file by file, so
#     ANY ignored file inside it refuses;
#   * a directory with no tracked files is build output, ignored by design,
#     so only credential-shaped names refuse. It is checked again after the
#     build, which is what fills it.
# Files the target's own Hosting `ignore` globs exclude are never uploaded,
# so they are skipped (Codex and CodeRabbit on #3046).
#
# Break-glass override: DEPLOY_ALLOW_DIRTY=1 (env var, not a flag, so
# `--force` doesn't accidentally subsume this guard — keeping the
# override deliberate and audit-greppable). Logged with a clear ⚠️
# trail when used.

# hosting_targets: for each Hosting target in firebase.json, a `P<TAB><dir>`
# line for its public directory followed by one `I<TAB><ERE>` line per
# `ignore` glob. No firebase.json, no Hosting, nothing printed. firebase.json
# is read the way the Firebase CLI reads it (cjson: `//` and `/* */` comments
# allowed), and each glob becomes an anchored ERE over paths relative to the
# public directory, since Hosting never uploads what it matches. As in
# Hosting's matcher, `**` is recursive only as a whole path segment;
# elsewhere it is `*`, and `*` and `?` stay within one segment. Anything that
# cannot be read fails closed: the upload set is unknown. Only node (which the
# Firebase CLI runs on) is needed. A glob using a character class or a
# backslash escape is not honoured (what it names is checked, never skipped),
# and Hosting's built-in ignores (`.firebase/*`, firebase-debug logs) apply to
# every target.
hosting_targets() {
  [[ -f firebase.json ]] || return 0
  if ! command -v node >/dev/null 2>&1; then
    echo "Refusing to deploy: node (which the Firebase CLI runs on) is required to read the Hosting public directories from firebase.json." >&2
    exit 1
  fi
  if ! node -e '
    const fs = require("fs");
    const src = fs.readFileSync("firebase.json", "utf8");
    let out = "", i = 0, inStr = false;
    while (i < src.length) {
      const c = src[i], n = src[i + 1];
      if (inStr) {
        out += c;
        if (c === "\\") { out += n ?? ""; i += 2; continue; }
        if (c === "\"") inStr = false;
        i++;
      } else if (c === "\"") { inStr = true; out += c; i++; }
      else if (c === "/" && n === "/") { while (i < src.length && src[i] !== "\n") i++; }
      else if (c === "/" && n === "*") {
        const close = src.indexOf("*/", i + 2);
        if (close < 0) throw new Error("unterminated comment");
        i = close + 2;
      } else { out += c; i++; }
    }
    const cfg = JSON.parse(out);
    // Only the glob syntax this conversion reproduces exactly is honoured:
    // `*`, `?` and whole-segment `**`. A glob with a character class or a
    // backslash escape is dropped, so files it would have excluded are
    // checked instead: an approximation could skip a file Hosting uploads,
    // and dropping can only refuse more (Codex and CodeRabbit on #3046).
    // Brace and extglob patterns are dropped the same way: read literally,
    // they would skip a literally named file that Hosting uploads.
    const seg = (s) => s.split(/(\*+|\?)/).map((t) =>
      t.startsWith("*") ? "[^/]*" : t === "?" ? "[^/]"
        : t.replace(/[.^$+(){}|[\]\\]/g, "\\$&")).join("");
    // Hosting always skips these, whatever the target configures.
    const builtin = [".firebase/*", "**/firebase-debug.log", "**/firebase-debug.*.log"];
    const ere = (glob) => {
      if (/[[\\{}]|[?*+@!]\(/.test(glob)) throw new Error("unusable");
      const parts = glob.split("/");
      let re = "";
      parts.forEach((p, i) => {
        const last = i === parts.length - 1;
        if (p === "**") re += last ? ".*" : "(.*/)?";
        else re += seg(p) + (last ? "" : "/");
      });
      return "^" + re + "$";
    };
    const line = (s) => { if (/[\t\n\r]/.test(s)) throw new Error("tab or newline in a Hosting path"); return s; };
    for (const h of [].concat(cfg.hosting ?? [])) {
      if (h === null || typeof h !== "object") throw new Error("hosting entry is not an object");
      if (h.public === undefined) continue;
      if (typeof h.public !== "string") throw new Error("hosting.public is not a string");
      const ignore = h.ignore ?? [];
      if (!Array.isArray(ignore) || ignore.some((g) => typeof g !== "string")) throw new Error("hosting.ignore is not a list of strings");
      console.log("P\t" + line(h.public));
      for (const g of [...builtin, ...ignore]) {
        let re;
        try { re = ere(g); } catch (e) { if (e.message === "unusable") continue; throw e; }
        console.log("I\t" + line(re));
      }
    }
  '; then
    echo "Refusing to deploy: firebase.json could not be parsed, so the files Hosting would upload are unknown." >&2
    exit 1
  fi
}

# undeployable_files: files Git does not track that a Hosting public
# directory would upload, one per line. Ignored files follow the rules above.
# Untracked files that are not ignored are already refused before the build
# by the dirty-tree check, so here they are matched by credential name only:
# that catches one a build writes into a directory no .gitignore covers.
# Paths are read NUL-delimited and verbatim (`-z`), because Git otherwise
# quotes unusual names and a quoted name would slip past the name match.
undeployable_files() {
  local targets target dir re list rel name source tracked kind
  local -a ignore
  targets="$(hosting_targets)" || exit 1
  list="$(mktemp)"
  local -a dirs=() ignores=()
  while IFS=$'\t' read -r kind re; do
    case "$kind" in
      P) dirs+=("$re"); ignores+=("") ;;
      I) ignores[${#ignores[@]}-1]+="$re"$'\n' ;;
      '') ;;
      *) rm -f "$list"; echo "Refusing to deploy: unreadable Hosting target list." >&2; exit 1 ;;
    esac
  done <<<"$targets"
  local i
  for i in ${dirs[@]+"${!dirs[@]}"}; do
    dir="${dirs[$i]}"
    dir="${dir#./}"; dir="${dir%/}"; [[ -n "$dir" ]] || dir=.
    [[ -d "$dir" ]] || continue
    ignore=()
    while IFS= read -r re; do [[ -n "$re" ]] && ignore+=("$re"); done <<<"${ignores[$i]}"
    # Hosting follows symlinks when it lists files, and git does not, so a
    # symlink can publish content neither scan sees. A directory symlink is
    # reported (CodeRabbit and Codex on #3046; #3050). So is a file symlink
    # whose target does not resolve inside this public directory, or does not
    # resolve at all: Hosting would upload the target's content, which may be
    # an ignored credential elsewhere in the tree (wave audit of c5532076).
    local link dir_real target
    dir_real="$(realpath "$dir")" || { rm -f "$list"; echo "Refusing to deploy: could not resolve $dir." >&2; exit 1; }
    find "$dir" -type l -print0 >"$list" || { rm -f "$list"; echo "Refusing to deploy: could not list symlinks under $dir." >&2; exit 1; }
    while IFS= read -r -d '' link; do
      if [[ -d "$link" ]]; then
        printf '%s (directory symlink)\n' "${link#./}"
      # GNU realpath accepts a missing final component, so a dangling link
      # would otherwise resolve inside the directory; -e follows the link.
      elif [[ ! -e "$link" ]] || ! target="$(realpath "$link" 2>/dev/null)" || [[ "$target" != "$dir_real"/* ]]; then
        printf '%s (symlink to a file outside %s)\n' "${link#./}" "$dir"
      fi
    done <"$list"
    # A failed read must not downgrade a source directory to build output.
    tracked="$(git ls-files -- "$dir")" || { rm -f "$list"; exit 1; }
    source=false
    [[ -z "$tracked" ]] || source=true
    for kind in ignored untracked; do
      if [[ "$kind" == ignored ]]; then
        git ls-files -z --others --ignored --exclude-standard -- "$dir" >"$list" || { rm -f "$list"; exit 1; }
      else
        git ls-files -z --others --exclude-standard -- "$dir" >"$list" || { rm -f "$list"; exit 1; }
      fi
      while IFS= read -r -d '' rel; do
        [[ "$dir" == . ]] || rel="${rel#"$dir"/}"
        for re in ${ignore[@]+"${ignore[@]}"}; do
          [[ "$rel" =~ $re ]] && continue 2
        done
        name="${rel##*/}"
        if { [[ "$kind" == ignored && "$source" == true ]]; } || \
           [[ "$name" =~ ^(\.env.*|.*\.(pem|key|p12|pfx)|.*service[-_]account.*\.json|.*credentials.*\.json)$ ]]; then
          if [[ "$dir" == . ]]; then printf '%s\n' "$rel"; else printf '%s/%s\n' "$dir" "$rel"; fi
        fi
      done <"$list"
    done
  done
  rm -f "$list"
}

# refuse_undeployable <phase>: refuse (or, under DEPLOY_ALLOW_DIRTY=1, warn)
# when undeployable_files lists anything.
refuse_undeployable() {
  local found
  found="$(undeployable_files)" || exit 1
  [[ -n "$found" ]] || return 0
  if [[ "${DEPLOY_ALLOW_DIRTY:-0}" == "1" ]]; then
    echo "⚠️  DEPLOY_ALLOW_DIRTY=1: deploying with files and symlinks guard 3 flagged in a Hosting public directory ($1); this is what the guard detected, not the full upload set:" >&2
    printf '%s\n' "$found" >&2
    return 0
  fi
  cat >&2 <<EOF
Refusing to deploy: untracked or ignored files, or symlinks, sit in a Hosting public directory ($1).

Hosting uploads every file there, ignored or not, and follows symlinks:
$found

Remove them (a credential never belongs under a deployed directory) so the
deploy reflects only the reviewed tree.

To override (break-glass only): DEPLOY_ALLOW_DIRTY=1 scripts/deploy.sh
EOF
  exit 1
}

DIRTY="$(git status --porcelain --untracked-files=all)"
if [[ -n "$DIRTY" ]]; then
  if [[ "${DEPLOY_ALLOW_DIRTY:-0}" == "1" ]]; then
    echo "⚠️  DEPLOY_ALLOW_DIRTY=1: deploying with uncommitted changes:" >&2
    printf '%s\n' "$DIRTY" >&2
  else
    cat >&2 <<EOF
Refusing to deploy: working tree is dirty.

Modified / staged / untracked paths:
$DIRTY

Commit, stash, or revert these before deploying so the deploy reflects
the merged-on-main state that reviewers approved (see mergepath#77 for
the class of failure this guard closes).

To override (break-glass only): DEPLOY_ALLOW_DIRTY=1 scripts/deploy.sh
EOF
    exit 1
  fi
fi
# The guard reads the Hosting public directories from firebase.json. A
# forwarded option that makes Firebase upload a different set (another config
# file, or a public directory override) would have it check the wrong files,
# so such an option refuses (CodeRabbit and Codex on #3046; #3050).
for arg in ${DEPLOY_ARGS[@]+"${DEPLOY_ARGS[@]}"}; do
  case "$arg" in
    --config|--config=*|-c|-c?*|--public|--public=*)
      if [[ "${DEPLOY_ALLOW_DIRTY:-}" == "1" ]]; then
        echo "⚠️  DEPLOY_ALLOW_DIRTY=1: deploying with '$arg', which guard 3 does not check." >&2
      else
        echo "Refusing to deploy: the forwarded option '$arg' changes which files Hosting uploads, and guard 3 checks only the public directories firebase.json names. Set DEPLOY_ALLOW_DIRTY=1 to override." >&2
        exit 1
      fi ;;
  esac
done
refuse_undeployable "before the build"

# Step 1: Build
if [[ "$BUILD_SKIP" == "true" ]]; then
  echo ">> Skipping build (--skip-build)"
else
  BUILD_CMD="${BUILD_CMD:-npm run build}"
  echo ">> Building: $BUILD_CMD"
  # Use `bash -euo pipefail -c --` so BUILD_CMD is parsed as a shell
  # command string in a controlled subshell rather than `eval`'d in
  # the current shell (cheap defense against environment injection
  # from whatever source populated BUILD_CMD), AND so compound
  # commands fail closed:
  #   - `set -e`: any failing step aborts the subshell.
  #   - `set -u`: unset variables are an error (catches typos in
  #     BUILD_CMD that would otherwise silently expand to empty).
  #   - `set -o pipefail`: a failing step in a pipeline is preserved,
  #     not masked by the success of the final stage.
  # Without these flags, a BUILD_CMD like `npm run lint && npm run
  # build` would still fail if lint failed (because && short-circuits)
  # — but `npm run lint; npm run build` would mask the lint failure
  # behind the build's exit code, and `npm run build | tee log.txt`
  # would only surface tee's exit code. Strict-bash closes both.
  bash -euo pipefail -c -- "$BUILD_CMD"
fi
# The build fills build-output directories; check them as Hosting will see them.
refuse_undeployable "after the build"

# Step 2: Deploy
echo ">> Deploying via op-firebase-deploy"
# Bash 3.2 + `set -u`: expanding an empty `${DEPLOY_ARGS[@]}` aborts
# with "DEPLOY_ARGS[@]: unbound variable" when no trailing deploy
# args were appended (e.g. `deploy.sh --force --skip-build
# --skip-cf-purge` with nothing after `--`). The `${ARR[@]+"${ARR[@]}"}`
# idiom expands to the array contents only when the array has been
# ASSIGNED — DEPLOY_ARGS=() at parse time qualifies as assigned, so
# this expansion is always defined regardless of length. Bash 4+
# tolerates the bare form; Bash 3.2 (still the macOS system shell)
# does not. nathanpayne-codex Phase 4b r3 on PR #296 reproduced
# the abort with `--force --skip-build --skip-cf-purge` under bash 3.2.
op-firebase-deploy ${DEPLOY_ARGS[@]+"${DEPLOY_ARGS[@]}"}

# Step 3: Cloudflare cache purge (optional)
if [[ "$CF_PURGE_SKIP" == "true" ]]; then
  echo ">> Cloudflare cache purge skipped (--skip-cf-purge)"
elif [[ -z "${CF_API_TOKEN:-}" || -z "${CF_ZONE_ID:-}" ]]; then
  echo ">> Cloudflare cache purge skipped (CF_API_TOKEN or CF_ZONE_ID not set)"
else
  echo ">> Purging Cloudflare cache"
  # The Cloudflare purge endpoint returns 200 on success with a JSON body.
  # We only care about HTTP status here.
  purge_http_code="$(curl -sS -o /dev/null -w '%{http_code}' \
    --connect-timeout 5 \
    --max-time 30 \
    -X POST \
    "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/purge_cache" \
    -H "Authorization: Bearer ${CF_API_TOKEN}" \
    -H "Content-Type: application/json" \
    --data '{"purge_everything":true}')"
  if [[ "$purge_http_code" != "200" ]]; then
    echo "   Cloudflare purge failed: HTTP $purge_http_code" >&2
    exit 1
  fi
  echo "   Cache purged."
fi

echo ">> Deploy complete."

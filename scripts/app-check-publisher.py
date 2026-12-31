#!/usr/bin/env python3
"""Publish mergepath's required check as a dedicated GitHub App (#3070, part 1).

Hub-only: this file never propagates. .github/workflows/app-check-publisher.yml
runs it from mergepath's default branch, once per managed repository.

Why an App. A check run created with GITHUB_TOKEN joins an existing GitHub
Actions check suite on the head. When that suite's workflow runs again on the
same head, GitHub stops counting every check run in it (#1261). A check run
created by another App lives in that App's own suite, which no workflow run
can supersede. See docs/architecture/0003-pr-review-policy-recovery-producer.md,
"Amendment 1".

Usage:
  app-check-publisher.py publish   evaluate one repository's due PRs
  app-check-publisher.py health    report a broken publisher on the hub's PRs

publish environment:
  GH_TOKEN                  installation token for TARGET_REPO only
  CHECK_PUBLISHER_APP_ID    numeric App ID every published run must carry
  TARGET_REPO, HUB_REPO     owner/repo
  PUBLISHER_REVISION        the hub commit this code was checked out at
  PASS_EVENT                schedule | repository_dispatch
  NUDGE_REPO, NUDGE_HEAD    optional and UNTRUSTED; they only pick what goes first
  HUB_READ_TOKEN            hub GITHUB_TOKEN; reads the hub's current revision

publish exit status:
  0  every due PR got a verdict from this pass, or is held by one
  1  at least one verdict could not be published; each such context is left
     incomplete (blocking) or reported by the health job, never green

What never happens here: no verdict is derived from an unreadable input, no
green is published over a head, base policy or relay inventory that moved, and
nothing in the nudge payload reaches a verdict.
"""

import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
CONTEXT = 'Codex P1 unresolved threads'
HEALTH_CHECK = 'App check publisher'
POLICY_PATH = '.github/review-policy.yml'
EXTERNAL_ID_PREFIX = 'app-check-publisher:v1:'
# A green older than this is re-evaluated even with no activity: some inputs
# (thread resolution, reactions) do not move the PR's updated_at.
MAX_AGE_SECONDS = 1800
# A dispatch pass leaves another PR's completed red alone for this long; the
# next schedule pass re-evaluates it.
RED_RECHECK_SECONDS = 600
# Below this much remaining installation budget, stop evaluating and publish
# the reason instead. Closing a generation costs two requests.
BUDGET_FLOOR = 400
EVALUATION_TIMEOUT = 600
REPO_RE = re.compile(r'[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*')
SHA_RE = re.compile(r'[0-9a-f]{40}')

TITLE_CLEAR = 'Codex P1: no unresolved findings'
TITLE_FINDING = 'Codex P1: unresolved findings or missing dispositions'
TITLE_UNAVAILABLE = 'App check publisher could not evaluate (not a review finding): '


class ReadError(Exception):
    """An input could not be read, or had an unexpected shape."""


class PublishError(Exception):
    """A verdict could not be published."""


def log(message):
    print(message, flush=True)


def warn(message):
    log(f'::warning::{one_line(message)}')


def one_line(text, limit=400):
    return re.sub(r'\s+', ' ', str(text)).strip()[:limit]


def stamp(when=None):
    when = when or dt.datetime.now(dt.timezone.utc)
    return when.strftime('%Y-%m-%dT%H:%M:%SZ')


def parse_time(value):
    try:
        return dt.datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=dt.timezone.utc)
    except (TypeError, ValueError):
        return None


def gh(args, *, body=None, token=None, timeout=60):
    """Run one `gh api` call and return its parsed JSON answer."""
    env = dict(os.environ)
    env.pop('GITHUB_TOKEN', None)
    if token is not None:
        env['GH_TOKEN'] = token
    command = ['gh', 'api', *args]
    if body is not None:
        command += ['--input', '-']
    try:
        done = subprocess.run(command, env=env, text=True, capture_output=True, timeout=timeout,
                              input=None if body is None else json.dumps(body))
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ReadError(f'gh api {args[-1]}: {error}') from error
    if done.returncode != 0:
        raise ReadError(f'gh api {" ".join(args)}: {one_line(done.stderr or done.stdout)}')
    try:
        return json.loads(done.stdout)
    except ValueError as error:
        raise ReadError(f'gh api {" ".join(args)}: the answer is not JSON') from error


def pages(path, key=None):
    """Every item of a paginated listing. A page without its array is an error."""
    items = []
    for page in require(gh(['--paginate', '--slurp', path]), list, f'{path} pages'):
        items += require(page if key is None else page.get(key) if isinstance(page, dict) else None,
                         list, path)
    return items


def require(value, kind, what):
    if not isinstance(value, kind) or (kind is int and isinstance(value, bool)):
        raise ReadError(f'{what} has an unexpected shape')
    return value


class Pull:
    def __init__(self, raw):
        head = raw.get('head') if isinstance(raw, dict) else None
        base = raw.get('base') if isinstance(raw, dict) else None
        self.number = require(raw.get('number') if isinstance(raw, dict) else None, int, 'PR number')
        self.head = require((head or {}).get('sha'), str, f'PR #{self.number} head')
        self.base = require((base or {}).get('ref'), str, f'PR #{self.number} base')
        self.default_branch = require(((base or {}).get('repo') or {}).get('default_branch'), str,
                                      f'PR #{self.number} default branch')
        # What this evaluation runs under, fixed when its check run is opened.
        self.policy = None
        self.policy_error = 'the review policy was not read'
        self.updated = parse_time(raw.get('updated_at'))
        if not SHA_RE.fullmatch(self.head):
            raise ReadError(f'PR #{self.number} head has an unexpected shape')


class Publisher:
    def __init__(self, env):
        self.repo = env.get('TARGET_REPO', '')
        self.hub = env.get('HUB_REPO', '')
        self.revision = env.get('PUBLISHER_REVISION', '')
        self.event = env.get('PASS_EVENT', '')
        app_id = env.get('CHECK_PUBLISHER_APP_ID', '')
        if not (REPO_RE.fullmatch(self.repo) and REPO_RE.fullmatch(self.hub)
                and SHA_RE.fullmatch(self.revision) and re.fullmatch(r'[1-9][0-9]*', app_id)
                and self.event in ('schedule', 'repository_dispatch') and env.get('GH_TOKEN')):
            raise PublishError('the publisher configuration is missing or malformed '
                               '(TARGET_REPO, HUB_REPO, PUBLISHER_REVISION, PASS_EVENT, '
                               'CHECK_PUBLISHER_APP_ID, GH_TOKEN)')
        self.app_id = int(app_id)
        self.run_id = env.get('GITHUB_RUN_ID', '0')
        self.attempt = env.get('GITHUB_RUN_ATTEMPT', '1')
        self.server = env.get('GITHUB_SERVER_URL', 'https://github.com')
        self.hub_token = env.get('HUB_READ_TOKEN') or None
        nudged = env.get('NUDGE_HEAD', '')
        self.nudge = nudged if env.get('NUDGE_REPO') == self.repo and SHA_RE.fullmatch(nudged) else ''
        self.workdir = None
        self.policies = {}
        self.failures = []
        self.published = {}

    # ---- reads ----------------------------------------------------------

    def open_pulls(self):
        return [Pull(raw) for raw in pages(f'repos/{self.repo}/pulls?state=open&per_page=100')]

    def app_runs(self, head):
        """This App's runs of the context on a head, newest first."""
        runs = pages(f'repos/{self.repo}/commits/{head}/check-runs'
                     f'?check_name={CONTEXT.replace(" ", "%20")}&app_id={self.app_id}'
                     '&filter=all&per_page=100', 'check_runs')
        own = []
        for run in runs:
            app = run.get('app') if isinstance(run, dict) else None
            require(run.get('id') if isinstance(run, dict) else None, int, 'check run id')
            if run.get('name') == CONTEXT and require((app or {}).get('id'), int, 'check run app') == self.app_id:
                own.append(run)
        return sorted(own, key=lambda run: run['id'], reverse=True)

    def tip(self, branch):
        """The commit the target repository's branch points at now."""
        raw = gh([f'repos/{self.repo}/git/ref/heads/{urllib.parse.quote(branch)}'])
        sha = (raw.get('object') or {}).get('sha') if isinstance(raw, dict) else None
        if not isinstance(sha, str) or not SHA_RE.fullmatch(sha) or raw.get('ref') != f'refs/heads/{branch}':
            raise ReadError(f'the tip of {self.repo} branch {branch} has an unexpected shape')
        return sha

    def policy(self, pull, fresh=False):
        """(digest, content) of the policy governing PRs into this PR's base.

        resolve_base_policy.sh owns the rule (#769): the target branch's own
        policy, or the default branch's once the commit is proven to exist
        without the file. It is given the branch's current tip, not the PR's
        base.sha, which GitHub leaves behind when the branch moves.
        """
        if fresh or pull.base not in self.policies:
            try:
                done = subprocess.run(
                    ['scripts/workflow/resolve_base_policy.sh', '--repo', self.repo, '--base-ref', pull.base,
                     '--base-sha', self.tip(pull.base), '--default-branch', pull.default_branch,
                     '--materialize-default'],
                    cwd=self.workdir, env={**self.script_env(), 'TMPDIR': str(self.workdir)},
                    text=True, errors='replace', capture_output=True, timeout=120)
                if done.returncode != 0:
                    raise ReadError(f'{POLICY_PATH} for {self.repo} branch {pull.base}: '
                                    f'{one_line(done.stderr) or "the resolver failed"}')
                content = Path(done.stdout.strip()).read_bytes()
            except (OSError, subprocess.TimeoutExpired) as error:
                raise ReadError(f'{POLICY_PATH} for {self.repo} branch {pull.base}: {error}') from error
            if not content.strip():
                raise ReadError(f'{POLICY_PATH} for {self.repo} branch {pull.base} is empty')
            self.policies[pull.base] = hashlib.sha256(content).hexdigest(), content
        return self.policies[pull.base]

    def inputs(self, policy):
        """What a verdict records: the policy and gate code it came from."""
        return f':{policy[0][:12]}:{self.revision[:12]}'

    def budget(self):
        resources = require(gh(['rate_limit']).get('resources'), dict, 'rate_limit')
        return {name: {key: require(resources.get(name, {}).get(key), int, f'rate_limit {name}')
                       for key in ('limit', 'used', 'remaining')} for name in ('core', 'graphql')}

    # ---- selection ------------------------------------------------------

    def due(self, pull, now):
        """None when the PR's published verdict is current, else why it is due."""
        if pull.head == self.nudge:
            return 'nudged'
        runs = self.app_runs(pull.head)
        if not runs:
            return 'no verdict'
        newest = runs[0]
        if newest.get('status') != 'completed':
            return 'incomplete verdict'
        started, done = parse_time(newest.get('started_at')), parse_time(newest.get('completed_at'))
        if not started or not done or not pull.updated:
            return 'unreadable verdict time'
        age = (now - done).total_seconds()
        # The evaluation read its inputs after started_at, so activity after
        # that point may be missing from the verdict.
        if pull.updated >= started:
            return 'activity'
        # Neither a policy change nor new gate code touches the PR itself.
        if not str(newest.get('external_id') or '').endswith(self.inputs(self.policy(pull))):
            return 'changed inputs'
        if newest.get('conclusion') != 'success':
            if self.event == 'repository_dispatch' and age < RED_RECHECK_SECONDS:
                return None
            return 'red verdict'
        return 'stale verdict' if age >= MAX_AGE_SECONDS else None

    # ---- writes ---------------------------------------------------------

    def open_generation(self, pull):
        """Create the pending run for this evaluation; it blocks until closed."""
        try:
            pull.policy = self.policy(pull)
            inputs = self.inputs(pull.policy)
        except ReadError as error:
            pull.policy_error = str(error)
            inputs = ':unreadable'  # matches nothing; the evaluation reports it
        try:
            run = gh(['-X', 'POST', f'repos/{self.repo}/check-runs'], body={
                'name': CONTEXT, 'head_sha': pull.head, 'status': 'in_progress',
                'started_at': stamp(),
                'external_id': f'{EXTERNAL_ID_PREFIX}{self.repo}#{pull.number}:{self.run_id}:{self.attempt}{inputs}',
                'details_url': f'{self.server}/{self.hub}/actions/workflows/app-check-publisher.yml',
                'output': {'title': 'App check publisher is evaluating this head',
                           'summary': self.provenance()}})
            identity = require(run.get('id'), int, 'created check run id')
        except (ReadError, AttributeError) as error:
            raise PublishError(f'could not open a check run on PR #{pull.number}: {error}') from error
        app = (run.get('app') or {}).get('id')
        if app != self.app_id or run.get('head_sha') != pull.head or run.get('name') != CONTEXT:
            # A token of another App would publish into a suite the pin ignores.
            self.close_generation(pull, identity, 'failure',
                                  TITLE_UNAVAILABLE + 'wrong App identity', 'The token belongs to another App.')
            raise PublishError(f'the check run on PR #{pull.number} was created by app {app}, '
                               f'not the configured app {self.app_id}')
        # A killed pass can leave an older run incomplete. GitHub shows only the
        # newest per suite, so closing it is hygiene and may fail.
        try:
            for old in self.app_runs(pull.head):
                if old['id'] < identity and old.get('status') != 'completed':
                    gh(['-X', 'PATCH', f'repos/{self.repo}/check-runs/{old["id"]}'], body={
                        'status': 'completed', 'conclusion': 'cancelled',
                        'output': {'title': 'Superseded by a newer evaluation', 'summary': self.provenance()}})
        except ReadError as error:
            warn(f'PR #{pull.number}: could not close an older incomplete run: {error}')
        return identity

    def close_generation(self, pull, identity, conclusion, title, summary):
        """Complete the run. Returns the verdict that was actually written."""
        last = None
        for delay in (0, 2, 5):
            time.sleep(delay * float(os.environ.get('APP_CHECK_PUBLISHER_RETRY_SCALE', '1')))
            body = {'status': 'completed', 'conclusion': conclusion, 'completed_at': stamp(),
                    'output': {'title': one_line(title, 250),
                               'summary': f'{summary[-60000:]}\n\n{self.provenance()}'}}
            try:
                gh(['-X', 'PATCH', f'repos/{self.repo}/check-runs/{identity}'], body=body)
                self.published[pull.number] = (conclusion, title)
                return conclusion, title, summary
            except ReadError as error:
                last = error
                # Feedback may have arrived since the evaluation, so a green is
                # never sent twice. The next pass evaluates the red again.
                if conclusion == 'success':
                    conclusion, title = 'failure', TITLE_UNAVAILABLE + 'publishing the verdict failed'
                    summary += f'\n\nThe first write of a clear verdict failed ({error}).'
        raise PublishError(f'could not close check run {identity} on PR #{pull.number}; '
                           f'it stays in progress, which blocks the PR: {last}')

    def provenance(self):
        return (f'Published by app {self.app_id} from {self.hub}@{self.revision}, '
                f'run {self.server}/{self.hub}/actions/runs/{self.run_id} (attempt {self.attempt}).')

    # ---- evaluation -----------------------------------------------------

    def prepare(self):
        """The hub's gate scripts; evaluate() adds the PR's governing policy."""
        self.workdir = Path(tempfile.mkdtemp(prefix='app-check-publisher.'))
        shutil.copytree(SCRIPTS_DIR, self.workdir / 'scripts', symlinks=True)
        (self.workdir / POLICY_PATH).parent.mkdir()

    def script_env(self):
        env = {key: value for key, value in os.environ.items()
               if key not in ('HUB_READ_TOKEN', 'GITHUB_TOKEN', 'GITHUB_OUTPUT', 'GITHUB_ENV',
                              'GITHUB_STEP_SUMMARY', 'GITHUB_PATH')}
        return {**env, 'GITHUB_REPOSITORY': self.repo}

    def run(self, command, extra=None):
        # One policy file for every script: accounting would otherwise resolve
        # its own copy, which can differ from the one the thread scan reads.
        env = {**self.script_env(), 'REVIEW_FEEDBACK_ACCOUNTING_CONFIG': str(self.workdir / POLICY_PATH),
               **(extra or {})}
        try:
            done = subprocess.run(command, cwd=self.workdir, env=env, text=True, errors='replace',
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=EVALUATION_TIMEOUT)
        except (OSError, subprocess.TimeoutExpired) as error:
            return 2, f'{command[0]}: {error}'
        return done.returncode, done.stdout

    def relay(self, pull):
        """(rc, output, inventory) of the Dependabot/fork archive-relay scan."""
        rc, output = self.run(['scripts/workflow/codex-p1-relay-pending.sh', self.repo, str(pull.number)])
        found = re.findall(r'^relay-source-inventory=(.*)$', output, re.M)
        return rc, output, found[-1] if found else None

    def evaluate(self, pull, identity):
        """(conclusion, title, summary). Only a proven clear is a success."""
        if pull.policy is None:
            raise ReadError(pull.policy_error)
        (self.workdir / POLICY_PATH).write_bytes(pull.policy[1])
        rc, output, before = self.relay(pull)
        if rc == 1:
            return 'failure', 'Codex P1: feedback archive relay still pending', output
        if rc != 0 or before is None:
            return 'failure', TITLE_UNAVAILABLE + 'archive relay scan failed', output
        report = self.workdir / 'verdict.json'
        report.unlink(missing_ok=True)
        rc, output = self.run(['scripts/workflow/codex-p1-snapshot-retry.py', str(pull.number), self.repo,
                               pull.head, str(identity), 'fingerprint'],
                              {'CODEX_P1_VERDICT_REPORT': str(report)})
        try:
            verdict = json.loads(report.read_text())
            reported = verdict['rc'] == rc and isinstance(verdict['title'], str)
        except (OSError, ValueError, KeyError, TypeError):
            reported = False
        if not reported or rc not in (0, 1):
            return 'failure', TITLE_UNAVAILABLE + 'gate infrastructure error', output
        if rc == 1:
            return 'failure', TITLE_FINDING, output
        rc, rescan, after = self.relay(pull)
        if rc == 1:
            return 'failure', 'Codex P1: feedback archive relay still pending', rescan
        if rc != 0 or after != before:
            return 'failure', TITLE_UNAVAILABLE + 'archive relay changed during evaluation', rescan
        return 'success', TITLE_CLEAR, output

    def fence(self, pull):
        """Why a clear verdict may no longer be published, or None."""
        current = [other for other in self.open_pulls() if other.head == pull.head]
        if [other.number for other in current] != [pull.number]:
            return 'the head moved, closed or gained a second PR during evaluation'
        if current[0].base != pull.base:
            return 'the PR was retargeted during evaluation'
        if self.policy(current[0], fresh=True)[0] != pull.policy[0]:
            return 'the review policy changed during evaluation'
        if self.hub_tip() != self.revision:
            return "the hub's gate code changed during evaluation"
        return None

    def verdict(self, pull, identity, duplicates):
        if len(duplicates) > 1:
            names = ', '.join(f'#{number}' for number in duplicates)
            return ('failure', 'Ambiguous head: more than one open PR',
                    f'A check run belongs to a commit, and {names} share this one. '
                    'Give one of them its own head commit.')
        try:
            if min(row['remaining'] for row in self.budget().values()) < BUDGET_FLOOR:
                return ('failure', TITLE_UNAVAILABLE + 'installation rate limit nearly exhausted',
                        'The next pass after the hourly reset evaluates this PR again.')
            result = self.evaluate(pull, identity)
            if result[0] == 'success':
                moved = self.fence(pull)
                if moved:
                    return 'failure', TITLE_UNAVAILABLE + moved, 'The next pass evaluates it again.'
            return result
        except ReadError as error:
            return 'failure', TITLE_UNAVAILABLE + 'GitHub API read failed', str(error)

    # ---- pass -----------------------------------------------------------

    def hub_tip(self):
        return gh([f'repos/{self.hub}/commits/HEAD'], token=self.hub_token).get('sha')

    def check_rerun(self):
        """A rerun executes its original revision; an old one must not publish."""
        if self.attempt == '1':
            return
        if self.hub_tip() != self.revision:
            raise PublishError(f'this is a rerun of {self.revision}, which is no longer the tip of '
                               f'{self.hub}; the next scheduled pass publishes instead')

    def publish(self):
        try:
            self.check_rerun()
            before = self.budget()
            self.prepare()
            pulls = self.open_pulls()
        except ReadError as error:
            raise PublishError(f'could not start a pass on {self.repo}: {error}') from error
        now = dt.datetime.now(dt.timezone.utc)
        heads = {}
        for pull in pulls:
            heads.setdefault(pull.head, []).append(pull)
        due = []
        for sharers in heads.values():
            pull = sharers[0]
            pull.updated = max((p.updated for p in sharers if p.updated), default=None) \
                if all(p.updated for p in sharers) else None
            try:
                why = self.due(pull, now)
            except ReadError as error:
                why = f'unreadable verdict: {error}'
            if why:
                due.append((why, pull, [p.number for p in sharers]))
        # The named head first, then heads whose standing verdict predates
        # activity, the policy or the gate code. Those are held before anything
        # is evaluated, so an old green does not wait behind another PR.
        order = {'nudged': 0, 'activity': 1, 'changed inputs': 1}
        due.sort(key=lambda row: (order.get(row[0], 2), row[1].number))
        held = {}
        for why, pull, _ in due:
            if why in order:
                self.attempt_write(pull, lambda p=pull: held.__setitem__(p.number, self.open_generation(p)))
        for why, pull, sharers in due:
            log(f'{self.repo}#{pull.number} {pull.head[:12]}: due ({one_line(why)})')
            if why in order and pull.number not in held:
                continue
            self.attempt_write(pull, lambda p=pull, s=sharers: self.settle(p, held.get(p.number), s))
        self.report(len(pulls), len(due), before)
        return 1 if self.failures else 0

    def attempt_write(self, pull, action):
        try:
            action()
        except PublishError as error:
            self.failures.append(f'#{pull.number}')
            log(f'::error::{one_line(error)}')

    def settle(self, pull, identity, sharers):
        identity = identity or self.open_generation(pull)
        try:
            conclusion, title, summary = self.verdict(pull, identity, sharers)
        except Exception as error:  # noqa: BLE001 - an open generation must be closed red
            conclusion, title, summary = 'failure', TITLE_UNAVAILABLE + 'publisher error', repr(error)
        conclusion, title, summary = self.close_generation(pull, identity, conclusion, title, summary)
        log(f'{self.repo}#{pull.number}: {conclusion}: {title}')
        if title.startswith(TITLE_UNAVAILABLE):
            # Indented, so nothing in it can be read as a workflow command.
            log(''.join(f'  | {line}\n' for line in summary[-4000:].splitlines()))

    def report(self, pulls, due, before):
        lines = [f'### {self.repo}', '', f'Open PRs: {pulls}. Due: {due}. '
                 f'Published: {len(self.published)}. Not published: {len(self.failures)}.', '']
        try:
            after = self.budget()
            for name in ('core', 'graphql'):
                # `used` restarts at the hourly reset, so a negative delta means
                # the window rolled over during the pass.
                delta = after[name]['used'] - before[name]['used']
                spent = str(delta) if delta >= 0 else 'unknown (window reset during the pass)'
                lines.append(f'- {name}: {spent} spent, {after[name]["used"]} of {after[name]["limit"]} '
                             'used this hour')
        except ReadError as error:
            lines.append(f'- usage not measured: {one_line(error)}')
        text = '\n'.join(lines)
        log(text)
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as handle:
                handle.write(text + '\n')


def health(env):
    """Say on the hub's PRs that the publisher itself is broken.

    Runs with the hub's GITHUB_TOKEN, so it cannot write the App's context and
    does not try. It names the reason; it does not block anything by itself.
    """
    repo, result = env.get('HUB_REPO', ''), env.get('PUBLISH_RESULT', '')
    run_id = env.get('GITHUB_RUN_ID', '')
    if not REPO_RE.fullmatch(repo) or not re.fullmatch(r'[1-9][0-9]*', run_id):
        raise PublishError('health: HUB_REPO or GITHUB_RUN_ID is malformed')
    url = f'{env.get("GITHUB_SERVER_URL", "https://github.com")}/{repo}/actions/runs/{run_id}'
    healthy = result == 'success'
    cause = ''
    if not healthy:
        broken = []
        for job in pages(f'repos/{repo}/actions/runs/{run_id}/jobs?per_page=100', 'jobs'):
            if str(job.get('name', '')).startswith('publish') and job.get('conclusion') not in ('success', None):
                if job['conclusion'] == 'cancelled' and not job.get('steps'):
                    continue  # a newer pass took this one's place in the queue
                step = next((s.get('name') for s in job.get('steps') or []
                             if s.get('conclusion') not in ('success', 'skipped', None)), 'no step ran')
                broken.append(f'{job["name"]}: {step}')
        if result == 'cancelled' and not broken:
            log('publisher health: this pass was replaced by a newer one')
            return 0
        cause = '; '.join(broken) or f'the publish job ended as {result or "unknown"}'
    failed = 0
    for head in sorted({pull.head for pull in
                        (Pull(raw) for raw in pages(f'repos/{repo}/pulls?state=open&per_page=100'))}):
        try:
            runs = pages(f'repos/{repo}/commits/{head}/check-runs?check_name={HEALTH_CHECK.replace(" ", "%20")}'
                         '&filter=all&per_page=100', 'check_runs')
            newest = max((run for run in runs if (run.get('app') or {}).get('slug') == 'github-actions'
                          and str(run.get('external_id') or '').startswith(EXTERNAL_ID_PREFIX)),
                         key=lambda run: run['id'], default=None)
            standing = (newest or {}).get('conclusion')
            title = ('App check publisher recovered' if healthy
                     else one_line(f'App check publisher unavailable (not a review finding): {cause}', 250))
            # One red per distinct cause, and a green only to clear a red.
            if healthy and standing != 'failure':
                continue
            if not healthy and standing == 'failure' and (newest.get('output') or {}).get('title') == title:
                continue
            gh(['-X', 'POST', f'repos/{repo}/check-runs'], body={
                'name': HEALTH_CHECK, 'head_sha': head, 'status': 'completed',
                'conclusion': 'success' if healthy else 'failure', 'completed_at': stamp(),
                'external_id': f'{EXTERNAL_ID_PREFIX}health:{run_id}',
                'output': {'title': title, 'summary': (
                    f'{url}\n\nThis check only reports the outage. A new head without an App verdict for '
                    f'"{CONTEXT}" is blocked only if branch protection requires that check from the App, and '
                    '"Merge clearance gate" goes red on an old App green only if the review policy names the App. '
                    'docs/audits/check-publisher-app-setup.md has the repair and rollback steps.')}})
        except (ReadError, KeyError, TypeError) as error:
            failed += 1
            warn(f'{head[:12]}: could not record publisher health: {error}')
    log(f'publisher health: {"healthy" if healthy else cause}')
    return 1 if failed else 0


def main(argv):
    if argv[1:] not in (['publish'], ['health']):
        print(__doc__, file=sys.stderr)
        return 2
    publisher = None
    try:
        if argv[1] == 'health':
            return health(os.environ)
        publisher = Publisher(os.environ)
        return publisher.publish()
    except (PublishError, ReadError) as error:
        log(f'::error::App check publisher: {one_line(error)}')
        return 1
    finally:
        if publisher and publisher.workdir:
            shutil.rmtree(publisher.workdir, ignore_errors=True)


if __name__ == '__main__':
    sys.exit(main(sys.argv))

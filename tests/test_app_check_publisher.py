#!/usr/bin/env python3
"""scripts/app-check-publisher.py and its workflow (#3070, part 1).

The canary criteria run here against a stateful fake GitHub that models the one
rule that matters: a GITHUB_TOKEN check run joins an existing Actions suite on
the head, and an App's check run gets that App's own suite. The merge answer is
read by the shipped scripts/required-check-suite-eligibility.sh, not by this
file, so a verdict here means what it means on a live PR. The gate scripts the
publisher drives are stubs (they have their own suites); the publisher, the
eligibility script, merge-clearance-gate.sh and its scheduled sweep step are the
real ones.
"""

import datetime as dt
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / '.github/workflows/app-check-publisher.yml'
GATE_WORKFLOW = ROOT / '.github/workflows/merge-clearance-gate.yml'
RUNBOOK = ROOT / 'docs/audits/check-publisher-app-setup.md'
CONTEXT = 'Codex P1 unresolved threads'
GATE = 'Merge clearance gate'
REPO = 'acme/hub'
APP, ACTIONS = 424242, 15368
HEAD, HEAD2, REV = 'a' * 40, 'b' * 40, 'c' * 40
MAIN, NEXT, RELEASE = 'e' * 40, 'f' * 40, '1' * 40  # tips of target branches
POLICY = 'codex:\n  p1_gate:\n    enabled: true\n'
PINNED = f'    publisher_app_id: {APP}\n'  # what the pin switch adds to p1_gate

FAKE_GH = r'''#!/usr/bin/env python3
import fcntl, json, os, re, subprocess, sys
from urllib.parse import parse_qsl, urlsplit
path = os.environ['FAKE_STATE']
lock = open(path + '.lock', 'w'); fcntl.flock(lock, fcntl.LOCK_EX)
state = json.load(open(path))
argv = sys.argv[1:]
assert argv.pop(0) == 'api', sys.argv
method, endpoint, fields, body, slurp, jq = 'GET', None, {}, None, False, None
while argv:
    a = argv.pop(0)
    if a == '-X': method = argv.pop(0)
    elif a in ('-f', '-F'):
        k, _, v = argv.pop(0).partition('='); fields[k] = v
    elif a == '--jq': jq = argv.pop(0)
    elif a == '-H': assert argv.pop(0) == 'Accept: application/vnd.github.raw'
    elif a == '--input': argv.pop(0); body = json.load(sys.stdin)
    elif a == '--slurp': slurp = True
    elif a == '--paginate': pass
    elif a.startswith('-'): sys.exit('fake gh: unknown flag ' + a)
    else: endpoint = a
if method != 'GET' and body is None:
    body = {}
    for k, v in fields.items():
        outer, _, inner = k.partition('[')
        if inner: body.setdefault(outer, {})[inner.rstrip(']')] = v
        else: body[k] = v
    fields = {}
parts = urlsplit(endpoint)
fields = {**dict(parse_qsl(parts.query)), **fields}
endpoint = parts.path
state['log'].append([method, endpoint, os.environ.get('GH_TOKEN')])
state['used'] += 1
def finish(value, code=0):
    json.dump(state, open(path, 'w'))
    if code:
        print(json.dumps({'message': value})); sys.stderr.write('gh: %s\n' % value); sys.exit(code)
    text = json.dumps([value] if slurp else value)
    if jq:
        done = subprocess.run(['jq', '-r', jq], input=text, text=True); sys.exit(done.returncode)
    print(text); sys.exit(0)
for rule in state['fail']:
    if rule[0] == method and re.search(rule[1], endpoint):
        if rule[2] > 0: rule[2] -= 1; continue
        if len(rule) > 3:  # fail this many times, then recover
            if rule[3] == 0: continue
            rule[3] -= 1
        finish('HTTP 502', 1)
app = state['tokens'].get(os.environ.get('GH_TOKEN'))
if app is None: finish('Bad credentials (HTTP 401)', 1)
repo = 'repos/' + state['repo']
if endpoint == 'rate_limit':
    state['used'] -= 1
    row = {'limit': 5000, 'used': state['used'], 'remaining': state['remaining']}
    finish({'resources': {'core': row, 'graphql': row}})
assert endpoint.startswith(repo + '/') or endpoint == repo, endpoint
rest = endpoint[len(repo):]
if method == 'POST' and rest == '/check-runs':
    head = body['head_sha']
    if app['slug'] == 'github-actions':
        # #1261: a GITHUB_TOKEN run joins the first Actions suite on the head.
        suite = min(r['check_suite_id'] for r in state['workflow_runs'] if r['head_sha'] == head)
    else:
        suite = 900000 + app['id']
    state['next'] += 1
    run = {**body, 'id': state['next'], 'conclusion': body.get('conclusion'), 'app': app,
           'check_suite': {'id': suite}, 'completed_at': body.get('completed_at')}
    state['runs'].append(run); finish(run)
m = re.fullmatch(r'/check-runs/(\d+)', rest)
if method == 'PATCH' and m:
    run = next(r for r in state['runs'] if r['id'] == int(m[1]))
    if run['app']['id'] != app['id']: finish('Invalid app_id (HTTP 403)', 1)
    run.update(body)
    if run['status'] == 'completed' and not run.get('completed_at'): run['completed_at'] = state['now']
    finish(run)
m = re.fullmatch(r'/statuses/([0-9a-f]{40})', rest)
if method == 'POST' and m:
    assert len(body['description']) <= 140 and body['state'] in ('error', 'failure', 'pending', 'success'), body
    state['next'] += 1
    row = {**body, 'id': state['next'], 'sha': m[1], 'creator': {'login': app['slug'] + '[bot]'}}
    state['statuses'].append(row)
    if state.pop('open_during_status', None):  # another sweep opens its generation meanwhile
        state['next'] += 1
        state['runs'].append({'id': state['next'], 'name': row['context'], 'head_sha': m[1], 'app': app,
                              'status': 'in_progress', 'conclusion': None, 'check_suite': {'id': 501}})
    finish(row)
assert method == 'GET', (method, endpoint)
if rest == '/pulls': finish(state['pulls'])
m = re.fullmatch(r'/pulls/(\d+)', rest)
if m: finish(next(p for p in state['pulls'] if p['number'] == int(m[1])))
m = re.fullmatch(r'/check-runs/(\d+)', rest)
if m: finish(next(r for r in state['runs'] if r['id'] == int(m[1])))
if re.fullmatch(r'/pulls/\d+/(reviews|files|commits)', rest) or re.fullmatch(r'/issues/\d+/comments', rest): finish([])
m = re.fullmatch(r'/commits/([0-9a-f]{40})/check-runs', rest)
if m:
    rows = [r for r in state['runs'] if r['head_sha'] == m[1]
            and fields.get('check_name', r['name']) == r['name']
            and (state.get('app_filter_ignored') or int(fields.get('app_id', r['app']['id'])) == r['app']['id'])]
    if fields.get('filter', 'latest') == 'latest':
        newest = {}
        for r in rows:
            key = (r['check_suite']['id'], r['name'])
            if key not in newest or newest[key]['id'] < r['id']: newest[key] = r
        rows = list(newest.values())
    finish({'total_count': len(rows), 'check_runs': rows})
m = re.fullmatch(r'/commits/([0-9a-f]{40})/statuses', rest)
if m: finish([x for x in reversed(state['statuses']) if x['sha'] == m[1]])
if rest == '/commits/HEAD': finish({'sha': state['tip']})
if rest == '/branches/main': finish({'protected': True, 'protection': {'required_status_checks': {
    'contexts': [c['context'] for c in state['checks']], 'checks': state['checks']}}})
if rest == '/actions/runs': finish({'workflow_runs': [r for r in state['workflow_runs'] if r['head_sha'] == fields['head_sha']]})
if re.fullmatch(r'/actions/runs/\d+/jobs', rest): finish({'jobs': state['jobs']})
if rest == '/contents/.github/review-policy.yml':
    # GitHub answers 404 for an unknown ref and for a commit without the file.
    ref = state['branches'].get(fields['ref'], fields['ref'])
    if ref not in state['policies']: finish('No commit found for the ref ' + ref + ' (HTTP 404)', 1)
    if state['policies'][ref] is None: finish('Not Found (HTTP 404)', 1)
    json.dump(state, open(path, 'w')); print(state['policies'][ref]); sys.exit(0)
m = re.fullmatch(r'/git/ref/heads/(.+)', rest)
if m:
    if m[1] not in state['branches']: finish('Not Found (HTTP 404)', 1)
    finish({'ref': 'refs/heads/' + m[1], 'object': {'type': 'commit', 'sha': state['branches'][m[1]]}})
m = re.fullmatch(r'/commits/([0-9a-f]{40})', rest)
if m: finish({'sha': m[1]}) if m[1] in state['policies'] else finish('No commit found for SHA (HTTP 422)', 1)
sys.exit('fake gh: unhandled ' + endpoint)
'''

RELAY_STUB = r'''#!/usr/bin/env bash
n=$(cat "$STUB_DIR/relay-calls" 2>/dev/null || echo 0); echo $((n + 1)) >"$STUB_DIR/relay-calls"
mode=$(cat "$STUB_DIR/relay"); [ "$mode" != late ] || { [ "$n" -eq 0 ] && mode='0 []' || mode='0 [7]'; }
[ "${mode#* }" = none ] || echo "relay-source-inventory=${mode#* }"
exit "${mode%% *}"
'''

DRIVER_STUB = r'''#!/usr/bin/env bash
cp .github/review-policy.yml "$STUB_DIR/policy-seen"
cmp .github/review-policy.yml "$REVIEW_FEEDBACK_ACCOUNTING_CONFIG" || exit 9
env | sort >"$STUB_DIR/driver-env"
printf '%s\n' "$*" >"$STUB_DIR/driver-args"
[ ! -x "$STUB_DIR/during" ] || "$STUB_DIR/during"
rc=$(cat "$STUB_DIR/gate")
[ "$rc" != unreported ] || exit 0
printf '{"rc":%s,"title":"gate title"}' "$rc" >"$CODEX_P1_VERDICT_REPORT"
exit "$rc"
'''


def at(minutes):
    return (dt.datetime.now(dt.timezone.utc) + dt.timedelta(minutes=minutes)).strftime('%Y-%m-%dT%H:%M:%SZ')


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        (self.tmp / 'bin').mkdir()
        self.stub = self.tmp / 'stub'
        self.stub.mkdir()
        self.script(self.tmp / 'bin/gh', FAKE_GH)
        hub = self.tmp / 'hub/scripts'
        (hub / 'workflow').mkdir(parents=True)
        shutil.copy(ROOT / 'scripts/app-check-publisher.py', hub)
        shutil.copy(ROOT / 'scripts/workflow/resolve_base_policy.sh', hub / 'workflow')
        self.script(hub / 'workflow/codex-p1-relay-pending.sh', RELAY_STUB)
        self.script(hub / 'workflow/codex-p1-snapshot-retry.py', DRIVER_STUB)
        self.publisher = hub / 'app-check-publisher.py'
        self.set(relay='0 []', gate='0')
        self.state = {
            'repo': REPO, 'log': [], 'used': 0, 'remaining': 4000, 'next': 1000, 'fail': [], 'runs': [],
            'statuses': [], 'now': at(0),
            # A branch tip, and the policy in each commit (None: the file is absent).
            'branches': {'main': MAIN}, 'policies': {MAIN: POLICY},
            'tip': REV, 'jobs': [],
            'tokens': {'app': {'id': APP, 'slug': 'check-publisher'}, 'gha': {'id': ACTIONS, 'slug': 'github-actions'},
                       'other': {'id': 7, 'slug': 'other-app'}},
            'pulls': [self.pull(1, HEAD)],
            'checks': [{'context': CONTEXT, 'app_id': APP}],
            # The shape of #1261: one workflow ran twice on the head with the
            # same event, so its first suite, which GITHUB_TOKEN runs join, is
            # superseded.
            'workflow_runs': [
                {'id': 11, 'workflow_id': 5, 'check_suite_id': 501, 'event': 'pull_request', 'head_sha': HEAD,
                 'run_number': 1, 'run_attempt': 1, 'name': 'Auto-clear', 'status': 'completed', 'created_at': at(-60)}],
        }
        self.save()

    def script(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def set(self, **files):
        for name, text in files.items():
            (self.stub / name).write_text(text)

    def advance(self, branch, policy=POLICY + '# stricter\n'):
        """Code that moves a branch to a new commit. PRs keep their old base.sha."""
        return f"s['branches'][{branch!r}] = {NEXT!r}; s['policies'][{NEXT!r}] = {policy!r}"

    def during(self, code):
        self.script(self.stub / 'during', '#!/usr/bin/env python3\nimport json, os\n'
                    "p = os.environ['FAKE_STATE']\ns = json.load(open(p))\n" + code + "\njson.dump(s, open(p, 'w'))\n")

    def pull(self, number, head, updated=-30):
        return {'number': number, 'updated_at': at(updated), 'created_at': at(-600), 'draft': False, 'state': 'open',
                'user': {'login': 'dependabot[bot]'}, 'labels': [], 'additions': 1, 'deletions': 1,
                'head': {'sha': head, 'ref': f'b{number}', 'repo': {'id': 1, 'fork': False}},
                'base': {'ref': 'main', 'sha': REV, 'repo': {'id': 1, 'default_branch': 'main'}}}

    def save(self):
        (self.tmp / 'state.json').write_text(json.dumps(self.state))

    def load(self):
        self.state = json.loads((self.tmp / 'state.json').read_text())
        return self.state

    def supersede(self):
        self.state['workflow_runs'].append({**self.state['workflow_runs'][0], 'id': 12, 'check_suite_id': 502,
                                            'run_number': 2, 'created_at': at(-50)})

    def seed(self, token, conclusion, minutes=-5, head=HEAD, status='completed'):
        """A check run already on the head, created the way GitHub files it."""
        app = self.state['tokens'][token]
        self.state['next'] += 1
        self.state['runs'].append({
            'id': self.state['next'], 'name': CONTEXT, 'head_sha': head, 'app': app, 'status': status,
            'conclusion': conclusion, 'started_at': at(minutes - 1), 'completed_at': at(minutes) if conclusion else None,
            'external_id': f'seeded:{hashlib.sha256((POLICY.rstrip() + chr(10)).encode()).hexdigest()[:12]}:{REV[:12]}',
            'check_suite': {'id': 501 if token == 'gha' else 900000 + app['id']}, 'output': {'title': 'seeded'}})
        self.save()
        return self.state['next']

    def env(self, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith(('GH_', 'GITHUB_', 'GIT_', 'OP_'))}
        return {**env, 'PATH': f'{self.tmp}/bin:{os.environ["PATH"]}', 'FAKE_STATE': str(self.tmp / 'state.json'),
                'STUB_DIR': str(self.stub), 'APP_CHECK_PUBLISHER_RETRY_SCALE': '0', 'GH_TOKEN': 'app', **extra}

    def publish(self, expect=0, **extra):
        env = self.env(CHECK_PUBLISHER_APP_ID=str(APP), TARGET_REPO=REPO, HUB_REPO=REPO, PUBLISHER_REVISION=REV,
                       PASS_EVENT='schedule', HUB_READ_TOKEN='gha', GITHUB_RUN_ID='77', GITHUB_RUN_ATTEMPT='1')
        env.update(extra)
        done = subprocess.run(['python3', str(self.publisher), 'publish'], env=env, text=True, capture_output=True)
        self.assertEqual(done.returncode, expect, done.stdout + done.stderr)
        self.load()
        return done.stdout

    def gate_policy(self, policy):
        """A checkout for the real gate, whose p1_gate block also holds `policy`."""
        work = self.tmp / 'gate'
        (work / '.github').mkdir(parents=True, exist_ok=True)
        (work / '.github/review-policy.yml').write_bytes((
            'external_review_threshold: 300\navailable_reviewers:\n  - r1\ncodex:\n  p1_gate:\n    enabled: true\n'
            + policy + 'dependabot:\n  reviewer_gate:\n    enabled: false\n').encode())
        self.state['pulls'][0]['user']['login'] = 'octo-author'
        self.save()
        return work

    def app_runs(self, head=HEAD):
        return [r for r in self.state['runs'] if r['app']['id'] == APP and r['head_sha'] == head]

    def newest(self, head=HEAD):
        run = max(self.app_runs(head), key=lambda r: r['id'])
        return run['status'], run['conclusion'], run['output']['title']

    def merge_state(self, pin):
        """The shipped eligibility script's verdict with the context pinned."""
        self.state['checks'] = [{'context': CONTEXT, 'app_id': pin}]
        self.save()
        done = subprocess.run(['bash', str(ROOT / 'scripts/required-check-suite-eligibility.sh'), REPO, '1'],
                              env=self.env(), text=True, capture_output=True)
        match = re.search(rf'^  (\S+) +{CONTEXT}', done.stdout, re.M)
        self.assertTrue(match, done.stdout + done.stderr)
        self.assertEqual(done.returncode, 0 if match[1] == 'PASS' else 1)
        return match[1]


class CanaryCriteria(Fixture):
    def test_old_green_new_red_blocks_after_the_pin_switch(self):
        self.seed('gha', 'success')
        self.set(gate='1')
        self.publish()
        self.assertEqual(self.merge_state(ACTIONS), 'PASS')  # before the switch: the old publisher still decides
        self.assertEqual(self.merge_state(APP), 'FAILING')

    def test_old_red_new_green_merges_after_the_pin_switch(self):
        self.seed('gha', 'failure')
        self.publish()
        self.assertEqual(self.merge_state(ACTIONS), 'FAILING')
        self.assertEqual(self.merge_state(APP), 'PASS')

    def test_duplicate_run_cannot_retire_the_app_verdict(self):
        self.seed('gha', 'success')
        self.publish()
        self.supersede()
        self.assertEqual(self.merge_state(ACTIONS), 'IGNORED')  # the #1261 stall
        self.assertEqual(self.merge_state(APP), 'PASS')

    def test_unpinned_context_would_count_both_publishers(self):
        # Why the pin has to name the App: with no pin, the old red still blocks.
        self.seed('gha', 'failure')
        self.publish()
        self.assertEqual(self.merge_state(None), 'FAILING')

    def test_newer_app_red_replaces_the_app_green(self):
        self.seed('app', 'success', -40)
        self.set(gate='1')
        self.publish()
        self.assertEqual(self.newest()[1], 'failure')
        self.assertEqual(self.merge_state(APP), 'FAILING')

    def test_publisher_down_never_reads_green(self):
        self.seed('gha', 'success')
        self.publish(expect=1, GH_TOKEN='revoked')
        self.assertEqual(self.app_runs(), [])
        self.assertEqual(self.merge_state(APP), 'EXPECTED')

    def test_publisher_killed_mid_pass_stays_pending(self):
        self.seed('app', 'success', -40)
        self.state['fail'] = [['PATCH', 'check-runs', 0]]
        self.save()
        self.assertIn('stays in progress', self.publish(expect=1))
        self.assertEqual(self.newest()[0], 'in_progress')
        self.assertEqual(self.merge_state(APP), 'PENDING')

    def test_a_green_whose_write_failed_is_not_sent_again(self):
        self.state['fail'] = [['PATCH', 'check-runs', 0, 1]]
        self.save()
        out = self.publish()
        self.assertIn('#1: failure: App check publisher could not evaluate', out)
        self.assertIn('  | The first write of a clear verdict failed', out)
        status, conclusion, title = self.newest()
        self.assertEqual((status, conclusion), ('completed', 'failure'), title)
        self.assertIn('publishing the verdict failed', title)
        self.assertEqual(self.merge_state(APP), 'FAILING')
        self.publish()
        self.assertEqual(self.newest()[1], 'success')

    def test_a_finding_whose_write_failed_keeps_its_own_title(self):
        self.set(gate='1')
        self.state['fail'] = [['PATCH', 'check-runs', 0, 1]]
        self.save()
        self.publish()
        self.assertEqual(self.newest()[1], 'failure')
        self.assertNotIn('could not evaluate', self.newest()[2])


class Overlap(Fixture):
    def test_old_publisher_verdicts_are_never_read_as_the_app_s(self):
        self.seed('gha', 'success', -1)
        self.publish()
        self.assertEqual(len(self.app_runs()), 1)

    def test_the_app_is_checked_even_if_the_listing_is_not_filtered(self):
        self.state['app_filter_ignored'] = True
        self.seed('gha', 'success', -1)
        self.publish()
        self.assertEqual(len(self.app_runs()), 1)

    def test_app_never_touches_the_old_publisher_s_runs(self):
        old = self.seed('gha', None, status='in_progress')
        self.publish()
        run = next(r for r in self.state['runs'] if r['id'] == old)
        self.assertEqual((run['status'], run['conclusion']), ('in_progress', None))


class Verdicts(Fixture):
    def verdict(self, conclusion, fragment, **kw):
        self.publish(**kw)
        status, got, title = self.newest()
        self.assertEqual((status, got), ('completed', conclusion), title)
        self.assertIn(fragment, title)
        return title

    def test_clear(self):
        self.verdict('success', 'no unresolved findings')
        self.assertEqual((self.stub / 'driver-args').read_text().split()[:3], ['1', REPO, HEAD])
        run = self.app_runs()[0]
        self.assertNotIn('/actions/runs/', run['details_url'])

    def test_a_finding_and_an_outage_have_different_titles(self):
        self.set(gate='1')
        self.assertNotIn('could not evaluate', self.verdict('failure', 'unresolved findings'))

    def test_unavailable_inputs_are_red_and_say_so(self):
        for files, fragment in (({'gate': '2'}, 'gate infrastructure error'),
                                ({'gate': '3'}, 'gate infrastructure error'),
                                ({'gate': 'unreported'}, 'gate infrastructure error'),
                                ({'relay': '2 []'}, 'archive relay scan failed'),
                                ({'relay': '0 none'}, 'archive relay scan failed'),
                                ({'relay': 'late'}, 'archive relay changed')):
            with self.subTest(files):
                self.set(**{'relay': '0 []', 'gate': '0', **files})
                (self.stub / 'relay-calls').unlink(missing_ok=True)
                title = self.verdict('failure', fragment)
                self.assertIn('not a review finding', title)

    def test_pending_relay_is_red_without_running_the_gate(self):
        self.set(relay='1 [7]')
        self.verdict('failure', 'relay still pending')
        self.assertFalse((self.stub / 'driver-args').exists())

    def test_low_budget_is_red_without_evaluating(self):
        self.state['remaining'] = 399
        self.save()
        self.verdict('failure', 'rate limit nearly exhausted')
        self.assertFalse((self.stub / 'driver-args').exists())

    def test_final_fence_read_failure_is_red(self):
        self.state['fail'] = [['GET', '/pulls$', 1]]  # the opening listing works, the fence's does not
        self.save()
        self.verdict('failure', 'GitHub API read failed')

    def test_moved_inputs_refuse_a_green(self):
        original = json.loads(json.dumps(self.state))
        for code, fragment in ((f"s['pulls'][0]['head']['sha'] = '{HEAD2}'", 'the head moved'),
                               ("s['pulls'] = []", 'the head moved'),
                               ("s['pulls'].append({**s['pulls'][0], 'number': 2})", 'second PR'),
                               ("s['pulls'][0]['base']['ref'] = 'release'", 'retargeted'),
                               (self.advance('main'), 'policy changed'),
                               ("s['branches'] = {}", 'GitHub API read failed')):
            with self.subTest(code):
                self.state = json.loads(json.dumps(original))
                self.save()
                self.during(code)
                self.assertIn('not a review finding', self.verdict('failure', fragment))

    def test_ambiguous_head_is_red(self):
        self.state['pulls'].append(self.pull(2, HEAD))
        self.save()
        self.verdict('failure', 'more than one open PR')

    def test_policy_is_the_target_repository_s_own(self):
        self.state['policies'][MAIN] = '# the target repository\n'
        self.save()
        self.publish()
        self.assertEqual((self.stub / 'policy-seen').read_text(), '# the target repository\n')

    def test_the_policy_is_the_target_branch_s(self):
        self.state['pulls'][0]['base']['ref'] = 'release/1'
        self.state['branches']['release/1'] = RELEASE
        self.state['policies'][RELEASE] = '# the release branch\n'
        self.save()
        self.verdict('success', 'no unresolved findings')
        self.assertEqual((self.stub / 'policy-seen').read_text(), '# the release branch\n')
        # The branch advances to a stricter policy; its name, the default
        # policy, the PR's base.sha and the hub revision all stay the same.
        self.during(self.advance('release/1'))
        self.state['pulls'][0]['updated_at'] = at(1)
        self.save()
        self.verdict('failure', 'policy changed')

    def test_a_target_branch_without_a_policy_uses_the_default(self):
        self.state['pulls'][0]['base']['ref'] = 'old'
        self.state['branches']['old'] = RELEASE
        self.state['policies'][RELEASE] = None
        self.save()
        self.verdict('success', 'no unresolved findings')
        self.assertEqual((self.stub / 'policy-seen').read_text(), POLICY)

    def test_an_unproven_target_branch_never_uses_the_default(self):
        """GitHub's 404 for an unknown commit is not a missing file."""
        def no_branch(): del self.state['branches']['old']
        def no_commit(): del self.state['policies'][RELEASE]
        def no_probe(): self.state['fail'] = [['GET', '/commits/1+$', 0]]
        def no_contents(): self.state['fail'] = [['GET', 'contents', 0]]
        self.state['pulls'][0]['base']['ref'] = 'old'
        self.state['branches']['old'] = RELEASE
        self.state['policies'][RELEASE] = None
        original = json.loads(json.dumps(self.state))
        for change in (no_branch, no_commit, no_probe, no_contents):
            with self.subTest(change.__name__):
                self.state = json.loads(json.dumps(original))
                change()
                self.save()
                self.verdict('failure', 'GitHub API read failed')
                self.assertFalse((self.stub / 'policy-seen').exists())

    def test_gate_scripts_get_no_hub_credential(self):
        self.publish(GITHUB_TOKEN='hub-token')
        seen = (self.stub / 'driver-env').read_text()
        self.assertIn('GH_TOKEN=app\n', seen)
        self.assertIn(f'GITHUB_REPOSITORY={REPO}\n', seen)
        self.assertNotRegex(seen, r'(?m)^(HUB_READ_TOKEN|GITHUB_TOKEN)=')


class Pass(Fixture):
    def test_an_unreadable_listing_fails_the_pass(self):
        self.state['fail'] = [['GET', '/pulls$', 0]]
        self.save()
        self.assertIn('::error::App check publisher: could not start a pass', self.publish(expect=1))
        self.assertEqual(self.app_runs(), [])

    def test_an_unreadable_policy_replaces_an_old_green_with_a_named_red(self):
        self.seed('app', 'success', -5)
        self.state['fail'] = [['GET', 'contents', 0]]
        self.save()
        self.publish()
        self.assertEqual(self.newest()[1], 'failure')
        self.assertIn('GitHub API read failed', self.newest()[2])

    def test_a_green_records_the_policy_it_was_evaluated_under(self):
        """#3074: both PRs are held under policy A, B replaces it while the
        first is evaluated, and then A returns."""
        self.state['pulls'].append(self.pull(2, HEAD2))
        for head in (HEAD, HEAD2):
            self.seed('app', 'success', -5, head=head)
        self.state['tip'] = 'd' * 40  # new gate code makes both due, and held
        self.save()
        self.during(self.advance('main'))
        self.publish(PUBLISHER_REVISION='d' * 40)
        self.assertEqual((self.stub / 'policy-seen').read_text(), POLICY)
        for head in (HEAD, HEAD2):
            self.assertEqual(self.newest(head)[1], 'failure')
            self.assertIn('policy changed', self.newest(head)[2])
        self.state['branches']['main'] = MAIN
        self.save()
        (self.stub / 'during').unlink()
        self.assertEqual(self.publish(PUBLISHER_REVISION='d' * 40).count(': due ('), 2)
        self.assertEqual(self.newest(HEAD2)[1], 'success')

    def test_a_green_is_not_reused_across_a_policy_or_code_change(self):
        original = json.loads(json.dumps(self.state))
        for name in ('policy', 'code'):
            with self.subTest(name):
                self.state = json.loads(json.dumps(original))
                self.save()
                self.set(gate='0')
                self.publish()
                self.publish()
                self.assertEqual([r['conclusion'] for r in self.app_runs()], ['success'])
                self.set(gate='1')
                extra = {}
                if name == 'policy':
                    self.state['branches']['main'] = NEXT
                    self.state['policies'][NEXT] = POLICY + '# stricter\n'
                else:
                    self.state['tip'] = 'd' * 40
                    extra['PUBLISHER_REVISION'] = 'd' * 40
                self.save()
                self.assertIn('due (changed inputs)', self.publish(**extra))
                self.assertEqual(self.newest()[1], 'failure')

    def test_wrong_app_token_fails_and_leaves_no_green(self):
        self.assertIn('was created by app 7', self.publish(expect=1, GH_TOKEN='other'))
        self.assertEqual({r['conclusion'] for r in self.state['runs']}, {'failure'})

    def test_malformed_configuration(self):
        for bad in ({'CHECK_PUBLISHER_APP_ID': ''}, {'CHECK_PUBLISHER_APP_ID': '0'}, {'TARGET_REPO': 'x'},
                    {'PUBLISHER_REVISION': 'main'}, {'PASS_EVENT': 'workflow_dispatch'}, {'GH_TOKEN': ''}):
            with self.subTest(bad):
                self.assertIn('configuration is missing or malformed', self.publish(expect=1, **bad))
        self.assertEqual(self.state['log'], [])

    def test_a_current_green_is_left_alone(self):
        self.seed('app', 'success', -5)
        self.publish()
        self.assertEqual(len(self.app_runs()), 1)

    def test_what_makes_a_verdict_due(self):
        original = json.loads(json.dumps(self.state))
        def activity(): self.state['pulls'][0]['updated_at'] = at(-2)
        def pending(): self.seed('app', None, -4, status='in_progress')
        def unreadable(): self.state['pulls'][0]['updated_at'] = None
        for name, change in (('activity', activity), ('pending', pending), ('time', unreadable)):
            with self.subTest(name):
                self.state = json.loads(json.dumps(original))
                self.seed('app', 'success', -5)
                change()
                self.save()
                before = len(self.app_runs())
                self.publish()
                self.assertEqual(len(self.app_runs()), before + 1)
                self.assertEqual({r['status'] for r in self.app_runs()}, {'completed'})
        with self.subTest('age'):
            self.state = json.loads(json.dumps(original))
            self.state['pulls'][0]['updated_at'] = at(-90)
            self.seed('app', 'success', -31)
            self.publish()
            self.assertEqual(len(self.app_runs()), 2)

    def test_reds_wait_for_the_schedule_on_a_dispatch_pass(self):
        self.seed('app', 'failure', -5)
        self.publish(PASS_EVENT='repository_dispatch')
        self.assertEqual(len(self.app_runs()), 1)
        self.publish()
        self.assertEqual(self.newest()[1], 'success')

    def test_a_nudge_only_picks_what_goes_first(self):
        self.state['pulls'] = [self.pull(1, HEAD), self.pull(2, HEAD2)]
        self.save()
        out = self.publish(PASS_EVENT='repository_dispatch', NUDGE_REPO=REPO, NUDGE_HEAD=HEAD2)
        self.assertLess(out.index(f'{REPO}#2 '), out.index(f'{REPO}#1 '))
        self.assertEqual(self.newest(HEAD)[1], 'success')

    def test_a_forged_nudge_changes_nothing(self):
        self.seed('app', 'success', -5)
        for repo, head in ((REPO, 'd' * 40), ('evil/repo', HEAD), (REPO, '$(id)'), (REPO, HEAD + '\n')):
            with self.subTest((repo, head)):
                self.publish(PASS_EVENT='repository_dispatch', NUDGE_REPO=repo, NUDGE_HEAD=head)
                self.assertEqual(len(self.app_runs()), 1)

    def test_stale_greens_are_held_before_anything_is_evaluated(self):
        self.state['pulls'] = [self.pull(1, HEAD), self.pull(2, HEAD2, updated=-1)]
        self.seed('app', 'success', -5, HEAD2)
        self.publish()
        writes = [r for r in self.state['log'] if r[0] == 'POST']
        self.assertEqual(len(writes), 2)
        first = min((r for r in self.app_runs(HEAD) + self.app_runs(HEAD2) if r['output']['title'] != 'seeded'),
                    key=lambda r: r['id'])
        self.assertEqual(first['head_sha'], HEAD2)

    def test_an_old_rerun_is_refused(self):
        self.state['tip'] = 'd' * 40
        self.save()
        self.assertIn('no longer the tip', self.publish(expect=1, GITHUB_RUN_ATTEMPT='2'))
        self.assertEqual(self.app_runs(), [])
        self.state['tip'] = REV
        self.save()
        self.publish(GITHUB_RUN_ATTEMPT='2')
        self.assertEqual(len(self.app_runs()), 1)

    def test_a_green_from_replaced_hub_code_is_not_published(self):
        self.state['tip'] = 'd' * 40
        self.save()
        self.publish()
        self.assertEqual(self.newest()[1], 'failure')
        self.assertIn("the hub's gate code changed", self.newest()[2])
        self.state['fail'] = [['GET', 'commits/HEAD', 0]]
        self.save()
        self.publish()
        self.assertEqual(self.newest()[1], 'failure')
        self.assertIn('GitHub API read failed', self.newest()[2])

    def test_usage_is_measured(self):
        summary = self.tmp / 'summary'
        self.publish(GITHUB_STEP_SUMMARY=str(summary))
        self.assertRegex(summary.read_text(), r'- core: [1-9]\d* spent, \d+ of 5000 used this hour')


class ClearanceGate(Fixture):
    """merge-clearance-gate.sh is what refuses an App green nobody refreshes."""

    def parsers(self, *working):
        """Leave the gate only these YAML parsers: 'pyyaml' or none."""
        for name in ('yq', 'ruby'):
            self.script(self.tmp / 'bin' / name, '#!/bin/sh\nexit 1\n')
        refuse = '' if 'pyyaml' in working else 'case "$*" in *"import yaml"*) exit 1 ;; esac\n'
        self.script(self.tmp / 'bin/python3', f'#!/bin/sh\n{refuse}exec {shlex.quote(sys.executable)} "$@"\n')

    def test_without_the_app_no_parser_is_needed(self):
        for working in ((), ('pyyaml',)):
            self.parsers(*working)
            for policy in ('', '    # publisher_app_id: <App ID>\n', "    pattern: '\\d+\\.md$'\n",
                           '    since: 2026-12-30\n', '    note: "caf\u00e9"\n'):
                with self.subTest(policy, working=working):
                    rc, out = self.gate(policy)
                    self.assertEqual(rc, 0, out)

    def test_an_undetermined_app_setting_blocks(self):
        for working, policy in (((), f'    publisher_app_id: {APP}\n'),
                                ((), f'    "publisher\\u005fapp_id": {APP}\n'),
                                ((), f'    "publisher\\x5Fapp_id": {APP}\n'),
                                ((), f'    ? "publisher_\\\n      app_id"\n    : {APP}\n'),
                                (('pyyaml',), f'    since: 2026-12-30\n    publisher_app_id: {APP}\n'),
                                (('pyyaml',), f'  publisher_app_id: {APP}\n')):
            with self.subTest(policy):
                self.parsers(*working)
                rc, out = self.gate(policy)
                self.assertEqual(rc, 2, out)
                self.assertRegex(out, 'publisher_app_id is unknown|whether the App is configured is unknown')

    def test_what_proves_the_app_key_absent(self):
        """The text check itself; anything it cannot rule out is parsed."""
        text = (ROOT / 'scripts/merge-clearance-gate.sh').read_text()
        body = re.search(r'^policy_may_name_publisher_app\(\) \{.*?^\}$', text, re.M | re.S)[0]
        policy = self.tmp / 'policy.yml'
        def may():
            done = subprocess.run(['bash', '-c', f'set -euo pipefail\n{body}\npolicy_may_name_publisher_app "$1"',
                                   '_', str(policy)], capture_output=True)
            return done.returncode == 0
        self.assertTrue(may())  # unreadable
        for raw, expected in ((b'a: 1\n', False), (b'  # publisher_app_id: 5\r\n', False), (b"a: '\\d\\.'\n", False),
                              (b'a: 1 # publisher_app_id\n', True), (b'# c\rpublisher_app_id: 5\n', True),
                              (b'"publisher_\\\r\n  app_id": 5\n', True), (b'"\\U0000005f": 5\n', True),
                              *((f'"publisher_\\{end}  app_id": 5\n'.encode(), True)
                                for end in ('\r', '\x85', '\u2028', '\u2029')),
                              ('publisher_app_id: 5\n'.encode('utf-16'), True),
                              ('# c\u2028publisher_app_id: 5\n'.encode(), True)):
            with self.subTest(raw):
                policy.write_bytes(raw)
                self.assertEqual(may(), expected)

    def gate(self, policy=PINNED, *args):
        work = self.gate_policy(policy)
        done = subprocess.run(['bash', str(ROOT / 'scripts/merge-clearance-gate.sh'), *args, '1', REPO],
                              cwd=work, env=self.env(), text=True, capture_output=True)
        self.load()
        return done.returncode, done.stdout + done.stderr

    def test_a_stale_app_green_blocks_with_its_own_reason(self):
        self.seed('app', 'success', -91)
        rc, out = self.gate()
        self.assertEqual(rc, 1, out)
        self.assertIn('BLOCKED — App check publisher unavailable (not a review finding)', out)

    def test_states_that_do_not_block_here(self):
        original = json.loads(json.dumps(self.state))
        for word, seed in (('fresh', ('app', 'success', -89)), ('red', ('app', 'failure', -200)),
                           ('open', ('app', None, -200)), ('none', ('gha', 'success', -200))):
            with self.subTest(word):
                self.state = json.loads(json.dumps(original))
                self.seed(*seed, status='completed' if seed[1] else 'in_progress')
                rc, out = self.gate()
                self.assertIn(f'verdict on HEAD: {word}', out)
                self.assertNotIn('publisher unavailable', out)
                self.assertEqual(rc, 0, out)

    def test_another_app_s_green_is_not_this_app_s(self):
        self.state['app_filter_ignored'] = True
        self.seed('app', 'success', -200)
        self.seed('gha', 'success', -1)
        rc, out = self.gate()
        self.assertEqual(rc, 1, out)
        self.assertIn('publisher unavailable', out)

    def test_an_unreadable_verdict_is_never_a_pass(self):
        self.state['fail'] = [['GET', 'check-runs', 0]]
        rc, out = self.gate()
        self.assertEqual(rc, 2, out)
        self.assertIn('App check publisher state unknown', out)
        self.state['fail'] = []
        self.seed('app', 'success')
        self.state['runs'][0]['completed_at'] = 'soon'
        rc, out = self.gate()
        self.assertEqual(rc, 2, out)
        self.state['app_filter_ignored'] = True
        self.state['runs'][0].update(completed_at=at(-5), app={'slug': 'ghost'})
        rc, out = self.gate()
        self.assertEqual(rc, 2, out)

    def test_malformed_policy_fails_closed(self):
        for policy in ('    publisher_app_id: x\n', f'    publisher_app_id: {APP}\n'
                       '    publisher_verdict_max_age_minutes: 0\n'):
            with self.subTest(policy):
                self.assertEqual(self.gate(policy)[0], 2)

    def test_quoted_and_flow_style_settings_are_read(self):
        self.seed('app', 'success', -61)
        for policy in (f'    "publisher_app_id": {APP}\n    "publisher_verdict_max_age_minutes": 60\n',
                       f"    'publisher_app_id': '{APP}'\n    publisher_verdict_max_age_minutes: 60\n",
                       f'    "publisher\\u005fapp_id": {APP}\n    publisher_verdict_max_age_minutes: 60\n',
                       f'  "other": {{}}\n  p1_gate: {{publisher_app_id: {APP}, publisher_verdict_max_age_minutes: 60}}\n'):
            with self.subTest(policy):
                rc, out = self.gate(policy)
                self.assertEqual(rc, 1, out)
                self.assertIn('older than 60 minutes', out)

    def test_an_unparsable_policy_naming_the_app_fails_closed(self):
        self.assertEqual(self.gate(f'    publisher_app_id: {APP}\n   bad: [\n')[0], 2)

    def test_a_commented_out_key_is_inert(self):
        self.seed('app', 'success', -500)
        rc, out = self.gate(f'    # publisher_app_id: {APP}\n')
        self.assertEqual(rc, 0, out)

    def test_inert_without_the_policy_key(self):
        self.seed('app', 'success', -500)
        rc, out = self.gate('')
        self.assertEqual(rc, 0, out)
        self.assertNotIn('App check publisher', out)
        self.assertFalse([row for row in self.state['log'] if 'check-runs' in row[1]])

    def test_the_limit_is_configurable(self):
        self.seed('app', 'success', -61)
        self.assertEqual(self.gate(PINNED)[0], 0)
        self.assertEqual(self.gate(PINNED + '    publisher_verdict_max_age_minutes: 60\n')[0], 1)

    def test_the_limit_leaves_a_healthy_publisher_room(self):
        self.seed('app', 'success')
        rc, out = self.gate(PINNED + '    publisher_verdict_max_age_minutes: 59\n')
        self.assertEqual(rc, 2, out)
        self.assertIn('must be at least 60', out)
        # Refresh age, plus one pass interval, one late start and the pass itself.
        refresh = int(re.search(r'^MAX_AGE_SECONDS = (\d+)$', self.publisher.read_text(), re.M)[1]) // 60
        minutes = [int(m) for m in re.search(r"cron: [\"']([\d,]+) \* \* \* \*", WORKFLOW.read_text())[1].split(',')]
        gap = max((b - a) % 60 for a, b in zip(minutes, minutes[1:] + minutes[:1]))
        self.assertGreaterEqual(60, refresh + 3 * gap)

    def test_an_escaped_line_break_cannot_hide_the_key(self):
        """A parser that folds the break reads the key; one that does not must refuse."""
        self.seed('app', 'success', -91)
        for end in ('\r', '\u2028'):
            with self.subTest(repr(end)):
                rc, out = self.gate(f'    "publisher_\\{end}app_id": {APP}\n')
                self.assertNotEqual(rc, 0, out)
                self.assertRegex(out, 'publisher unavailable|publisher_app_id is unknown|is configured is unknown')


class OutageStatus(Fixture):
    """The commit status that blocks while the App is down (#3073).

    The real scheduled-sweep step runs here, with GITHUB_TOKEN and no App
    credential, on the #1261 shape: its check runs join a superseded suite."""

    def setUp(self):
        super().setUp()
        text = GATE_WORKFLOW.read_text()
        job = re.search(r'^  scheduled-sweep:\n(.*?)^  \S', text, re.M | re.S)[1]
        self.step = textwrap.dedent(re.search(
            r'- name: Re-evaluate gate per PR and post check_run\n.*?\n        run: \|\n(.*)', job, re.S)[1])
        work = self.tmp / 'gate'
        work.mkdir()
        (work / 'scripts').symlink_to(ROOT / 'scripts')
        def git(*args):
            # env() drops an inherited GIT_DIR, which would aim `git init` at the real repository.
            return subprocess.run(['git', '-C', str(work), *args], env=self.env(), check=True, text=True,
                                  capture_output=True).stdout.strip()
        git('init', '-q')
        git('-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'commit.gpgsign=false',
            'commit', '-q', '--allow-empty', '-m', 'trusted')
        self.state['tip'] = self.checkout = git('rev-parse', 'HEAD')
        # A native green of the gate, older than the outage, in a suite that counts.
        self.supersede()
        self.state['workflow_runs'].append({
            **self.state['workflow_runs'][0], 'id': 13, 'workflow_id': 6, 'check_suite_id': 503, 'name': GATE})
        self.seed('gha', 'success', -100)
        self.state['runs'][-1].update(name=GATE, check_suite={'id': 503})

    def sweep(self, policy=PINNED, expect=0, prs=f'1\t{HEAD}'):
        work = self.gate_policy(policy)
        env = self.env(GH_TOKEN='gha', REPO=REPO, PRS=prs, CHECK_NAME=GATE, GITHUB_RUN_ID='88')
        done = subprocess.run(['bash', '-e', '-c', self.step], cwd=work, env=env, text=True, capture_output=True)
        self.load()
        self.assertEqual(done.returncode, expect, done.stdout + done.stderr)
        return done.stdout

    def posted(self, head=HEAD):
        return [x['state'] for x in self.state['statuses']
                if x['sha'] == head and x['creator'] and x['creator']['login'] == 'github-actions[bot]']

    def recover(self):
        self.seed('app', 'success', -1)

    def merge(self):
        """Both required contexts as the shipped eligibility script reads them."""
        self.state['checks'] = [{'context': CONTEXT, 'app_id': APP}, {'context': GATE, 'app_id': ACTIONS}]
        self.save()
        done = subprocess.run(['bash', str(ROOT / 'scripts/required-check-suite-eligibility.sh'), REPO, '1'],
                              env=self.env(), text=True, capture_output=True)
        words = dict((name, word) for word, name in re.findall(rf'^  (\S+) +({CONTEXT}|{GATE})', done.stdout, re.M))
        self.assertEqual(done.returncode == 0, set(words.values()) == {'PASS'}, done.stdout + done.stderr)
        return words[CONTEXT], words[GATE]

    def test_an_expired_green_blocks_until_the_app_recovers(self):
        self.seed('app', 'success', -91)
        self.assertEqual(self.merge(), ('PASS', 'PASS'))  # the gap: both old greens count
        self.sweep()
        self.assertEqual(self.posted(), ['failure'])
        self.assertIn('not a review finding', self.state['statuses'][0]['description'])
        self.assertEqual(self.state['statuses'][0]['context'], GATE)
        # The red check run alone changes nothing; the status is what blocks.
        self.assertEqual(self.merge(), ('PASS', 'UNKNOWN'))
        status = self.state['statuses'].pop()
        self.assertEqual(self.merge(), ('PASS', 'PASS'))
        self.state['statuses'].append(status)
        self.sweep()
        self.assertEqual(self.posted(), ['failure'])  # not repeated
        self.recover()
        self.sweep()
        self.assertEqual(self.posted(), ['failure', 'success'])
        self.assertEqual(self.merge(), ('PASS', 'PASS'))
        self.sweep()
        self.assertEqual(self.posted(), ['failure', 'success'])

    def test_the_real_publisher_s_next_pass_ends_the_outage(self):
        self.seed('app', 'success', -91)
        self.sweep()
        self.state['tip'] = REV
        self.save()
        self.publish()
        self.state['tip'] = self.checkout
        self.sweep()
        self.assertEqual(self.posted(), ['failure', 'success'])

    def test_a_repository_without_the_app_gets_no_status(self):
        self.seed('app', 'success', -500)
        self.sweep('')
        self.state['fail'] = [['GET', '/statuses', 0]]
        self.assertIn('::warning::', self.sweep(''))
        self.state['fail'] = [['GET', '/pulls/1$', 0]]  # the gate itself dies
        self.sweep('', expect=1)
        self.assertEqual(self.state['statuses'], [])

    def test_an_unreadable_verdict_blocks_and_is_released(self):
        self.recover()
        for path in ('/commits/a+/check-runs', '/pulls/1$'):
            with self.subTest(path):
                self.state['statuses'] = []
                self.state['fail'] = [['GET', path, 0]]
                self.sweep(expect=1)
                self.assertEqual(self.posted(), ['error'])
                self.state['fail'] = []
                self.assertEqual(self.merge(), ('PASS', 'UNKNOWN'))
                self.sweep()
                self.assertEqual(self.posted(), ['error', 'success'])

    def test_a_held_pr_reports_the_outage_and_a_standing_status_follows_the_gate(self):
        held = [{'name': 'human-hold'}]
        self.seed('app', 'success', -91)
        self.state['pulls'][0]['labels'] = held
        self.assertIn('human-controlled blocking labels', self.sweep())
        self.assertEqual(self.posted(), ['failure'])
        self.recover()
        self.sweep()  # recovered, but still held: a success could stand in for the gate
        self.assertEqual(self.posted(), ['failure'])
        self.state['pulls'][0]['labels'] = []
        self.sweep()
        self.state['pulls'][0]['labels'] = held
        self.sweep()
        self.assertEqual(self.posted(), ['failure', 'success', 'failure'])
        self.assertIn('The gate is red', self.state['statuses'][-1]['description'])

    def test_a_rollback_releases_the_status(self):
        self.seed('app', 'success', -91)
        self.sweep()
        self.sweep('')
        self.assertEqual(self.posted(), ['failure', 'success'])

    def test_a_pass_that_was_not_published_releases_nothing(self):
        self.seed('app', 'success', -91)
        self.sweep()
        self.recover()
        self.state['tip'] = REV  # the trusted code moved under this sweep
        self.sweep(expect=1)
        self.assertEqual(self.posted(), ['failure'])

    def test_a_new_head_starts_without_a_status_and_waits_for_the_app(self):
        self.seed('app', 'success', -91)
        self.sweep()
        self.state['pulls'][0]['head']['sha'] = HEAD2
        self.state['workflow_runs'].append({**self.state['workflow_runs'][0], 'id': 21, 'check_suite_id': 601, 'head_sha': HEAD2})
        self.sweep(prs=f'1\t{HEAD2}')
        self.assertEqual(self.posted(HEAD2), [])
        self.assertEqual(self.merge()[0], 'EXPECTED')

    def test_one_pr_s_outage_is_not_another_s(self):
        """PR 1 targets a branch whose policy names the App; the default branch's
        does not, and PR 2's gate run dies before it can say so."""
        self.seed('app', 'success', -91)
        self.state['pulls'][0]['base'].update(ref='release', sha=RELEASE)
        self.state['branches']['release'] = RELEASE
        self.state['policies'][RELEASE] = POLICY + PINNED
        self.state['pulls'].append(self.pull(2, HEAD2))
        self.state['workflow_runs'].append({**self.state['workflow_runs'][0], 'id': 21, 'check_suite_id': 601, 'head_sha': HEAD2})
        self.state['fail'] = [['GET', '/pulls/2$', 0]]
        self.sweep('', expect=1, prs=f'1\t{HEAD}\n2\t{HEAD2}')
        self.assertEqual((self.posted(), self.posted(HEAD2)), (['failure'], []))

    def generation(self):
        """Open a Checks-API generation of the gate, as rcg_open does."""
        self.seed('gha', None, 0, status='in_progress')
        self.state['runs'][-1].update(name=GATE, external_id='')
        return self.state['runs'][-1]['id']

    def test_an_overtaken_sweep_cannot_release_a_newer_outage(self):
        self.status('failure')
        old, newer = self.generation(), self.generation()
        self.assertEqual(self.sync('fresh', 'true', generation=old), ['failure'])
        # The newer one may find the App stale and, with a failure already
        # standing, post nothing: only its generation shows that it ran.
        self.assertEqual(self.sync('stale', 'false', generation=newer), ['failure'])
        self.assertEqual(self.sync('fresh', 'true', generation=old), ['failure'])
        self.seed('gha', 'success', 0)  # a job-native run is no generation
        self.state['runs'][-1]['name'] = GATE
        self.assertEqual(self.sync('fresh', 'true', generation=newer), ['failure', 'success'])

    def test_a_release_overtaken_while_it_is_posted_is_taken_back(self):
        self.status('failure')
        self.state['open_during_status'] = True
        self.assertEqual(self.sync('fresh', 'true'), ['failure', 'success', 'failure'])
        self.assertEqual(self.sync('fresh', 'true')[-1], 'success')
        self.status('failure')
        self.state['fail'] = [['GET', '/check-runs', 0]]
        self.assertEqual(self.sync('fresh', 'true', expect=1)[-1], 'failure')
        self.state['fail'] = [['GET', '/check-runs', 1]]  # only the second look fails
        self.assertEqual(self.sync('fresh', 'true')[-2:], ['success', 'failure'])

    def sync(self, app, green, expect=0, generation=None):
        mine = self.generation() if generation is None else generation
        self.save()
        done = subprocess.run(['bash', '-c', 'set -euo pipefail; . "$1"; shift; rcg_sync_outage_status "$@"', '_',
                               str(ROOT / 'scripts/workflow/required-check-generation.sh'), REPO, HEAD, GATE, app, green, str(mine)],
                              env=self.env(GH_TOKEN='gha'), text=True, capture_output=True)
        self.load()
        self.assertEqual(done.returncode, expect, done.stdout + done.stderr)
        return self.posted()

    def status(self, state, login='github-actions[bot]', context=GATE):
        self.state['next'] += 1
        self.state['statuses'].append({'id': self.state['next'], 'sha': HEAD, 'state': state, 'context': context,
                                       'creator': {'login': login} if login else None})

    def test_every_state_with_and_without_a_standing_status(self):
        for app, green, fresh_head, after_failure in (
                ('stale', 'true', ['failure'], ['failure']), ('stale', 'false', ['failure'], ['failure']),
                ('unknown', 'false', ['error'], ['failure', 'error']), ('garbled', 'true', ['error'], ['failure', 'error']),
                ('fresh', 'true', [], ['failure', 'success']), ('fresh', 'false', [], ['failure']),
                ('off', 'true', [], ['failure', 'success']), ('off', 'false', [], ['failure']),
                ('none', 'true', [], ['failure']), ('open', 'true', [], ['failure']), ('red', 'true', [], ['failure']),
                ('', 'false', [], ['failure'])):
            with self.subTest(app, green=green):
                self.state['statuses'] = []
                self.assertEqual(self.sync(app, green), fresh_head)
                self.state['statuses'] = []
                self.status('failure')
                self.assertEqual(self.sync(app, green), after_failure)

    def test_another_writer_s_status_neither_counts_nor_wins(self):
        for login in ('someone', None):
            with self.subTest(login):
                self.state['statuses'] = []
                self.status('failure', login)
                self.assertEqual(self.sync('fresh', 'true'), [])  # not ours to release
                self.status('success', login)
                self.assertEqual(self.sync('stale', 'false'), ['failure'])
                self.status('success', login, GATE.upper())  # contexts ignore case
                self.assertEqual(self.sync('stale', 'false'), ['failure', 'failure'])
        self.state['statuses'] = []
        self.status('failure', context='Something else')
        self.assertEqual(len(self.sync('fresh', 'true')), 1)

    def test_a_failed_status_call_is_reported(self):
        self.status('failure')
        self.state['fail'] = [['GET', '/statuses', 0]]
        self.assertEqual(self.sync('fresh', 'true', expect=1), ['failure'])  # may need a release
        self.assertEqual(self.sync('stale', 'false'), ['failure', 'failure'])  # block without knowing
        self.state['fail'] = [['POST', '/statuses', 0]]
        self.sync('fresh', 'true', expect=1)

    def test_only_the_sweep_writes_it_and_never_as_the_app(self):
        flows = {p.name: p.read_text() for p in (ROOT / '.github/workflows').glob('*.yml')}
        self.assertEqual([n for n, t in flows.items() if 'rcg_sync_outage_status "' in t], ['merge-clearance-gate.yml'])
        self.assertEqual(flows['merge-clearance-gate.yml'].count('rcg_sync_outage_status "'), 1)
        self.assertEqual([n for n, t in flows.items() if re.search(r'^\s+statuses: write', t, re.M)], ['merge-clearance-gate.yml'])
        self.assertNotIn('CHECK_PUBLISHER', flows['merge-clearance-gate.yml'])


class Health(Fixture):
    def health(self, result, expect=0):
        self.save()
        done = subprocess.run(['python3', str(self.publisher), 'health'], text=True, capture_output=True,
                              env=self.env(GH_TOKEN='gha', HUB_REPO=REPO, GITHUB_RUN_ID='77', PUBLISH_RESULT=result))
        self.assertEqual(done.returncode, expect, done.stdout + done.stderr)
        self.load()
        return [r for r in self.state['runs'] if r['name'] == 'App check publisher']

    def broken(self, step, conclusion='failure'):
        self.state['jobs'] = [{'name': f'publish ({REPO})', 'conclusion': conclusion, 'steps': [
            {'name': 'Set up job', 'conclusion': 'success'}, *([{'name': step, 'conclusion': conclusion}] if step else [])]}]

    def test_an_outage_names_its_step_once_and_clears_once(self):
        self.broken('Mint an installation token for one repository')
        runs = self.health('failure')
        self.assertEqual([r['conclusion'] for r in runs], ['failure'])
        self.assertIn('unavailable (not a review finding)', runs[0]['output']['title'])
        self.assertIn('Mint an installation token', runs[0]['output']['title'])
        self.assertEqual(len(self.health('failure')), 1)
        self.broken('Publish due verdicts')
        self.assertEqual(len(self.health('failure')), 2)
        self.assertEqual([r['conclusion'] for r in self.health('success')][-1], 'success')
        self.assertEqual(len(self.health('success')), 3)

    def test_a_healthy_publisher_posts_nothing(self):
        self.assertEqual(self.health('success'), [])

    def test_a_coalesced_pass_is_not_an_outage(self):
        # Another pass took this one's place in the queue; no step ever ran.
        self.state['jobs'] = [{'name': f'publish ({REPO})', 'conclusion': 'cancelled', 'steps': []}]
        self.assertEqual(self.health('cancelled'), [])

    def test_a_timed_out_pass_is_an_outage(self):
        self.broken('Publish due verdicts', 'cancelled')
        self.assertEqual(len(self.health('cancelled')), 1)

    def test_health_never_writes_the_required_context(self):
        self.broken(None)
        self.health('failure')
        self.assertNotIn(CONTEXT, [r['name'] for r in self.state['runs']])


@unittest.skipIf(yaml is None and not os.environ.get('CI'), 'PyYAML is not installed; CI installs and requires it')
class Workflow(unittest.TestCase):
    def setUp(self):
        self.text = WORKFLOW.read_text()
        self.flow = yaml.safe_load(self.text)
        self.on = self.flow.get('on', self.flow.get(True))
        self.jobs = self.flow['jobs']

    def test_the_pin_switch_waits_for_the_outage_fix(self):
        """The status is only known to block once GitHub has been seen to count
        it, so the policy may name the App only after the runbook records a
        passed live canary (#3073)."""
        proof = re.compile(r'^\*\*Commit status canary:\*\* passed on \d{4}-\d\d-\d\d, '
                           r'https://github\.com/nathanjohnpayne/mergepath/pull/\d+$', re.M)
        recorded = re.findall(r'^\*\*Commit status canary:\*\*.*$', RUNBOOK.read_text(), re.M)
        self.assertEqual(len(recorded), 1, recorded)
        self.assertRegex('**Commit status canary:** passed on 2027-01-31, '
                         'https://github.com/nathanjohnpayne/mergepath/pull/1', proof)
        self.assertNotRegex('**Commit status canary:** not run.', proof)
        policy = yaml.safe_load((ROOT / '.github/review-policy.yml').read_text())
        if 'publisher_app_id' in policy['codex']['p1_gate']:
            self.assertRegex(recorded[0], proof, 'record the passed live canary before pinning the context to the App')

    def test_no_trigger_can_run_another_ref(self):
        self.assertEqual(set(self.on), {'schedule', 'repository_dispatch', 'workflow_run'})

    def test_only_the_publish_job_reaches_the_environment_and_key(self):
        self.assertEqual([n for n, j in self.jobs.items() if 'environment' in j], ['publish'])
        self.assertEqual(self.jobs['publish']['environment'], {'name': 'check-publisher', 'deployment': False})
        for name, job in self.jobs.items():
            steps = [s for s in job['steps'] if 'secrets.' in json.dumps(s)]
            if name != 'publish':
                self.assertEqual(steps, [])
                continue
            whole = [s for s in steps if '${{ secrets.CHECK_PUBLISHER_PRIVATE_KEY }}' in json.dumps(s)]
            self.assertEqual([s.get('id') for s in whole], ['mint'])
            self.assertEqual(len(steps), 2)
            self.assertEqual(next(s for s in steps if s not in whole)['env']['HAS_KEY'],
                             "${{ secrets.CHECK_PUBLISHER_PRIVATE_KEY != '' }}")

    def test_publish_runs_only_from_main_and_only_when_enabled(self):
        gate = ' '.join(self.jobs['publish']['if'].split())
        self.assertEqual(gate, "vars.APP_CHECK_PUBLISHER_ENABLED == 'true' && github.ref == 'refs/heads/main' && "
                               "(github.event_name == 'schedule' || github.event_name == 'repository_dispatch')")
        for job in self.jobs.values():
            self.assertIn("vars.APP_CHECK_PUBLISHER_ENABLED == 'true'", job['if'])

    def test_the_token_is_one_repository_and_least_privilege(self):
        mint = next(s for s in self.jobs['publish']['steps'] if s.get('id') == 'mint')
        self.assertRegex(mint['uses'], r'^actions/create-github-app-token@[0-9a-f]{40}$')
        self.assertEqual({k: v for k, v in mint['with'].items() if k.startswith('permission-')}, {
            'permission-checks': 'write', 'permission-actions': 'read', 'permission-contents': 'read',
            'permission-issues': 'read', 'permission-pull-requests': 'read', 'permission-security-events': 'read'})
        self.assertEqual((mint['with']['owner'], mint['with']['repositories']),
                         ('${{ matrix.owner }}', '${{ matrix.name }}'))
        self.assertEqual(self.jobs['publish']['permissions'], {'contents': 'read'})

    def test_the_canary_covers_the_hub_alone(self):
        rows = self.jobs['publish']['strategy']['matrix']['include']
        self.assertEqual(rows, [{'owner': 'nathanjohnpayne', 'name': 'mergepath', 'repo': 'nathanjohnpayne/mergepath'}])

    def test_checkouts_are_the_trusted_revision(self):
        for job in self.jobs.values():
            for step in job['steps']:
                if 'actions/checkout@' in step.get('uses', ''):
                    self.assertEqual(step['with'], {'ref': '${{ github.workflow_sha }}', 'persist-credentials': False})

    def test_no_untrusted_value_is_expanded_into_a_shell(self):
        for job in self.jobs.values():
            for step in job['steps']:
                self.assertNotIn('${{', step.get('run', ''))

    def test_one_writer_per_repository(self):
        self.assertEqual(self.jobs['publish']['concurrency'],
                         {'group': 'app-check-publisher-${{ matrix.repo }}', 'cancel-in-progress': False})


if __name__ == '__main__':
    unittest.main()

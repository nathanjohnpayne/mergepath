# 0003: PR review policy recovery—nudge the canonical producer, do not become one

## Status

Accepted for [#931](https://github.com/nathanjohnpayne/mergepath/issues/931). Supersedes the design implemented in [#1240](https://github.com/nathanjohnpayne/mergepath/pull/1240), which is closed unmerged.

[Amendment 1](#amendment-1-a-dedicated-app-publishes-the-required-check-3070) (#3070) changes which identity publishes one context and where the publisher runs. The decision about `Self-Review Required` and `Label Gate` is unchanged.

Recorded as an ADR rather than as a spec because its useful content is a rejection. `scripts/pr-review-policy-nudge.sh` needs almost no specification: it edits a PR body and publishes nothing. What a later reader needs is the reason it is that small, and the bill that comes with the obvious alternative. Without this record the next person to look at #931 reads its suggested fix, sees that the repository already solved the same problem three times with a scheduled sweep, and re-proposes the architecture that was measured and rejected here.

## Date

2026-09-13

## Context

`.github/workflows/pr-review-policy.yml` produces two branch-protection required contexts, `Self-Review Required` and `Label Gate`, and it triggers on `pull_request` only. Every sibling gate that produces a required context carries a second way in: `codex-p1-gate.yml` and `coderabbit-severity-gate.yml` have a `*/15` schedule, `merge-clearance-gate.yml` has a schedule and a `repository_dispatch`. This one does not, so a missed or dropped delivery leaves both contexts at "Expected—Waiting for status to be reported" with no path back. #931 was filed off an incident on `nathanjohnpayne/gaycruisebingo` where `pull_request` delivery ran 6-32 minutes behind and then self-resolved; had the event been dropped rather than delayed, three of the four gates would have recovered on their own and these two would not have.

The obvious fix is the sibling pattern, and it does not transfer.

## The constraint that rules out the sibling pattern

The siblings add a trigger to a workflow whose verdict comes from a script the new trigger can also run. `pr-review-policy.yml` has no such script: both verdicts are produced by inline steps of its jobs, one of them an `actions/github-script` block. Adding a `schedule` or `workflow_dispatch` entrance therefore means gating the three event-driven jobs to `pull_request`, and on a non-`pull_request` run those jobs are then *skipped*.

A skipped Actions job still materializes a check run under the job's `name`, and `skipped` satisfies a required check. This is observable on this repository's own default-branch tip: `ffe6c22` carries `skipped` check runs named `CodeRabbit unresolved blocking findings` and `Merge clearance gate`, both required contexts, left by scheduled runs of workflows whose jobs were gated off for that event.

A dispatch entrance on the gate workflow would therefore hand anyone who can dispatch it a way to place satisfying `skipped` runs for `Self-Review Required` and `Label Gate` on an arbitrary head. The recovery mechanism would be a bypass for the thing it recovers.

## Options considered

| | Option | Disposition |
| --- | --- | --- |
| A | Add `schedule` / `workflow_dispatch` to `pr-review-policy.yml` | Rejected: the skipped-job bypass above |
| B | An independent recovery producer that re-derives and publishes both contexts | Rejected: see below. Implemented and measured in #1240 |
| C | Fold both contexts into `required-check-publisher.yml` | Preferred end-state; already PR 5 of the #845 plan, blocked on the fleet wave tracked in [#979](https://github.com/nathanjohnpayne/mergepath/issues/979) |
| D | Make recovery cause the canonical producer to re-evaluate | **Adopted** |

## Why the independent producer was rejected

#1240 built option B: a scheduled workflow and a 652-line script that re-derive both verdicts and publish them under the same context names, standing down when the native producer returns.

It drew 29 findings across six review rounds. The finding count is weak evidence by itself, and a clean round would not have been evidence that the next one would also be clean. What settled the disposition was sorting the findings by kind: ordinary implementation bugs tapered as expected, but **every P1, in every round, was a newly-discovered obligation of the design** rather than a mistake in implementing it. The design was still generating requirements at round six.

The inventory below is that design's bill, preserved because it is the part a re-proposal will not anticipate. None of it exists for the event-driven producer, and none of it exists for option D.

**Ownership arbitration between two producers of one context.** Decided per `(head, context)` from the check runs on the head, with the two sides read asymmetrically: the native side by *presence* (any run that is not the stand-in's means the real producer is working), the stand-in's own side by *recency* (only to answer "have I already stood down?"). Reading the native side by recency instead leaves the stand-in's verdict overriding the real one whenever the ordering falls the other way. Reading the stand-in's own side by presence was the original defect: once it had published anything it answered "refresh" permanently, and every sweep overwrote a legitimately-cleared native green with its own stale red.

**Lineage retirement requires a publication.** Yielding silently is not enough, because GitHub requires the newest run of *each* lineage to be green. A recovery red left standing beside a later native green blocks exactly as hard as the original gap. A lineage can only be retired from inside, so the stand-in has to post one terminal `neutral` into its own with a distinct `external_id`.

**Three pre-write fences, and a window that cannot be closed.** Head equality; duplicate-head set membership, which must filter `commits/{sha}/pulls` on `.head.sha` because that endpoint also lists stacked PRs whose branch merely contains the commit; and a compare-and-swap on the check-run set the decision was taken over. Each needs a withhold-on-failed-read rule, and the gap between the last fence and the POST is a residual window with no conditional-write primitive to close it.

**Re-deriving the Phase 4 classification.** `needs-external-review` is applied by `pr-review-policy.yml`'s own `External Review Check` job, in the same workflow run as the two gates. In exactly the case recovery covers, the classifier never ran either, so an absent label is a symptom of the missed delivery rather than a clearance, and publishing a green `Label Gate` from it manufactures a Phase 4 bypass—total on consumers, where `codex.external_review_gate` keeps its documented default of disabled.

**A budget ceiling.** `GITHUB_TOKEN` is limited to 1,000 requests per hour per repository, shared with every other Actions caller there. A steady-state pass costs two reads per open PR; a pass that actually recovers one costs eleven reads and two writes plus the Phase 4 query's own surface. Somewhere north of roughly 120 open PRs a pass cannot complete, and the sweep degrades rather than failing loudly—which then needs a rotating start offset so the degradation is round-robin instead of silently starving the same tail every time.

Each of those is a guarantee the recovery lane would own permanently. The adopted option does not answer them better; it does not raise them.

## Decision

Recovery is an operator-invoked action that mutates the PR in a way the canonical workflow already listens for, so the trusted producer runs and reports its own verdicts. The mechanism publishes neither context.

`scripts/pr-review-policy-nudge.sh` edits the PR body, replacing a single inert provenance marker. `edited` is in the workflow's trigger list, so all three jobs re-run—including `External Review Check`, which is why the Phase 4 obligation above disappears rather than moving. At the time of this decision, a label toggle could not do that: although `labeled` and `unlabeled` were in the trigger list, the classifier job was explicitly gated off for those actions. #1254 later removed that gate, so label events now classify too. That correction does not turn label mutation into the recovery mechanism: toggling a label changes policy input and protected merge state, while the adopted body edit changes only its inert provenance marker. The nudge therefore still performs no label write and remains a canonical-producer trigger rather than an independent publisher.

Five constraints bind the implementation, and `scripts/ci/check_pr_review_policy_nudge` pins the two of them that could be lost silently.

1. **It publishes nothing.** No check-run create, update, or conclusion, for either context. Its only output is one PR body edit. The wrapper rejects non-GET `gh api` forms and pins the sole literal `check-runs` reference to the known `NAMES=$(gh api --paginate ...)` read after normalizing shell whitespace and continuations. An unrecognized reference, including a replacement `curl` publisher, fails the check; this bounded source-shape assertion does not parse arbitrary dynamically constructed shell commands.
2. **Operator-invoked; no scheduled scanner.** If automatic recovery is justified later, it must be built as *detection plus a canonical nudge*, never detection plus independent verdict publication. A scheduled second producer re-acquires the whole inventory above.
3. **The marker is provenance, not an audit record.** One marker, replaced rather than appended, recording only the most recent nudge. Its timestamp is load-bearing rather than decorative: GitHub emits no `edited` event for an unchanged body, so a repeat inside the same second would report success having fired nothing. The script asserts the body actually changed instead of assuming it.
4. **Non-introduction, not validity.** The nudge must not introduce a body mutation that itself makes an otherwise valid PR fail Self-Review validation. This is deliberately narrower than "a nudge must never turn a pending context red": producing the honest verdict is the point, and a canonical red must remain reachable. So the check is a delta—whatever the original body passes, the nudged body must pass too—and an already-invalid body is still nudged, because reporting that failure is the producer's job and not the nudge's.
5. **Refuse on presence, not on success.** If both contexts already have check runs on the current head, the script declines. A red `Label Gate` is the canonical producer having run and having decided, which is the outcome the script exists to bring about. Consulting the conclusion instead would make this a generic "re-run my failing checks" button. There is no `--force` escape hatch; one gets added when a concrete operational case demands it, not before. The refusal matches check-run names against the workflow's job names, so the wrapper pins those two strings in lockstep—a rename would make the refusal silently vacuous and turn the script into the unconditional re-run button it must not be.

The script is hub-only. It takes `<PR#> [owner/repo]`, so one copy run from the hub recovers a stuck PR anywhere in the fleet, and the author credential it needs lives on the operator's machine rather than in any consumer checkout. Running it cross-repo is sound even though the body validator resolves the hub's own review policy: constraint 4 compares two exit statuses from the same validator, so a policy that is wrong for the target repo is wrong identically on both sides and the delta still holds.

## Consequences

Recovery is now a human action rather than an automatic one. That is a real reduction in coverage against the incident #931 describes: a PR whose delivery is dropped while nobody is looking stays stuck until somebody notices. The trade accepted here is that the automatic version costs the obligation inventory above, and an automatic mechanism that is subtly wrong about ownership is worse than a manual one that is right—the concrete failure #1240 shipped and then fixed was a sweep that overwrote a legitimately-cleared green with a stale red every fifteen minutes.

The mechanism carries no state, no schedule, no concurrency group, and no API budget worth modelling: at most four reads and one body edit per invocation, by a human.

| path | reads |
| --- | --- |
| a context is missing, so it nudges | 3: the PR read, the check-run listing, the pre-write re-read |
| both reported and the premise holds, so it refuses | 3: the PR read, the check-run listing, the head confirmation |
| both reported but the premise is uncertain, so it nudges anyway | 4: those three plus the pre-write re-read |


It does carry one fence, and one check that looks like a fence and is not. The distinction matters because the rejected design's fences are half the reason it was rejected. Those existed because it *published verdicts*: they arbitrated ownership between two producers of one context, over a check-run set, with a compare-and-swap and a residual write window that no available primitive could close. This one is an ordinary lost-update guard—the body write replaces the whole description, so it is re-read immediately beforehand and the run aborts if it moved. Every tool that rewrites a whole PR body needs that, verdicts or not, and it is one read and one comparison rather than a three-fence protocol. It aborts rather than rebuilding, because rebuilding would re-run the validators and reopen the same window one layer down.

The one that is not a fence guards the *refusal*, not the write, and it fails in the opposite direction.

Most of what the refusal needs is free, because it is a property of the runs already being listed. A check run counts only if GitHub Actions produced it, its open-PR association set contains this PR alone, and it started at or after this PR was created. The association is not provenance: it names currently open PRs sharing the commit. Requiring this PR alone excludes ambiguous runs from another open PR, including runs started after both PRs existed; the creation-time floor separately excludes runs inherited from a closed PR's reused SHA. Same-named runs from another App cannot satisfy the app-pinned requirements either. These checks use the existing listing rather than a separate `commits/{sha}/pulls` query, which omits closed PRs for a commit off the default branch.

What is left needs one read: the head may have moved since the listing, making the whole answer describe a superseded commit. It is confirmed last, with no request after it.

That direction is the whole difference. A fence withholds a publication because acting on a stale premise could be wrong. These release a nudge because *not* acting on an uncertain premise is what would be wrong: nudging a PR that did not need it costs one workflow run, and refusing one that did defeats the tool. Nothing here has to be right about ownership, because nothing here publishes a verdict.

It also narrows the window rather than closing it, and the record should say so plainly: GitHub exposes no conditional write for the pull-request update endpoint, so an edit landing between the re-read and the write is still lost. That is the same residual the rejected design documented for its own compare-and-swap—the floor for any whole-body write without conditional requests—and it is accepted here rather than solved. What the check buys is the large, self-inflicted part of the window: the four validator invocations and the check-run listing, leaving only the round trip.

Option A remains available to a future reader only if the skipped-job bypass is addressed first. Nothing in this change prevents someone adding `workflow_dispatch` to `pr-review-policy.yml`; this record is what should stop them.

## Deferred end-state

**Option C is the structural answer.** `required-check-publisher.yml` already walks every open PR once and publishes three contexts. Folding these two into it amortizes one listing across five contexts instead of standing up a second independent sweep, and it puts every required context behind a single publisher with one ownership model—which is the same reason the inventory above exists: a second ownership model is the expensive part, not a second sweep.

C is deferred, not rejected, and it is already the plan's own next-but-one step: extracting `Label Gate` and `Self-Review Required` into the publisher is **PR 5** of the #845 migration, marked optional there and explicitly sequenced after PR 4.

That sequence is blocked on propagation rather than on implementation. #979 measured it on 2026-08-13: `required-check-publisher.yml` present on the hub and absent from all nine consumers then surveyed, whose `merge-clearance-gate.yml` copies are byte-identical to one another—one frozen pre-#843 snapshot rather than a wave caught mid-flight. Flipping branch protection onto the publisher, or removing the native producers, would point required contexts at a producer nine repositories do not have; PR 4 in particular would leave a required context with no producer at all and no partial degradation to warn anyone. Consolidating #931's two contexts into a publisher in that state would couple this issue's fix to a fleet wave.

The nudge is compatible with C and is not a step away from it: it adds no producer for C to absorb, and when PR 5 lands the nudge is either still useful as a manual re-evaluation or deleted outright.

## Amendment 1: a dedicated App publishes the required check (#3070)

**Status:** proposed on 2026-12-30. The owner settled the direction on [#3070](https://github.com/nathanjohnpayne/mergepath/issues/3070#issuecomment-8210274163). This wording takes effect when the owner merges it.

### What forced it

A check run created with `GITHUB_TOKEN` joins a GitHub Actions check suite that is already on the head. Required checks count only the newest suite of each workflow and event, so when that suite's workflow runs again, every check run in it stops counting ([#1261](https://github.com/nathanjohnpayne/mergepath/issues/1261)). Publishing again does not help, because the new run joins the same suite. On a Dependabot head, "Codex P1 unresolved threads" has no other producer, and the PR stays at "Expected" for the life of that head.

A check run created by another GitHub App goes into that App's own suite. No workflow run belongs to that suite, so none can supersede it.

### Decision

1. **One publisher, a different identity.** "Codex P1 unresolved threads" is published by a dedicated GitHub App with Checks write, and Actions, Contents, Issues, Pull requests, Code scanning alerts and Metadata read. It is not the thread-resolution App. It is installed only on managed repositories.
2. **The publisher runs in the hub.** `.github/workflows/app-check-publisher.yml` in `mergepath` evaluates each managed repository. The private key exists only in the hub, in the `check-publisher` environment, which admits only `main`. Only jobs started by `schedule` or `repository_dispatch` can reach it, and one step reads it. Each job mints a token for one repository, which is revoked when the job ends. No consumer and no Dependabot-triggered run ever holds the key or a token from it.
3. **Hub code, consumer policy.** The gate scripts come from the hub's `main`. The review policy comes from the evaluated repository, from the current tip of the branch the PR targets, which is the default branch for nearly every PR. `scripts/workflow/resolve_base_policy.sh` applies the rule: the default branch's policy stands in only when that exact commit is proven to exist without the file. One copy governs the whole evaluation, and it is read again just before a green is published. A verdict records the policy and the hub revision it came from, and is not reused once either changes.
4. **A verdict is green only on proof.** Unreadable input, a moved head, a changed policy, a second PR on the same head, a pending or changed archive relay, newer gate code on the hub's `main`, and a nearly spent rate limit all publish a red. A red caused by the publisher or by GitHub is titled "App check publisher could not evaluate (not a review finding)", so nobody reads it as a finding.
5. **An outage says so, and must block before the pin moves.** Only the App can write the context, so nothing else can publish a red in its place. A new head has no App verdict and stays blocked, and on the hub a separate red check, "App check publisher", names the step that failed. An App green that nobody refreshes is reported as expired by "Merge clearance gate", which runs under another identity, once it is older than `codex.p1_gate.publisher_verdict_max_age_minutes` (90 by default). GitHub can ignore that red check run, so the gate's scheduled sweep also posts the outage as a commit status under the same name, and releases it after recovery ([#3073](https://github.com/nathanjohnpayne/mergepath/issues/3073)). The limit is at least 60 minutes, so that a healthy but late publisher is not reported as down. A live canary that shows GitHub counting the status is a precondition of point 6.
6. **The pin names the App.** Branch protection must require this context from the App's ID. Without a pin, GitHub counts both publishers, and either one's red blocks. While both run, each reads only its own runs as evidence.
7. **The old producer goes last.** The `GITHUB_TOKEN` publisher keeps this context until the App pin is verified on live PRs. It keeps "Merge clearance gate" and "CodeRabbit unresolved blocking findings" until a later decision.

### What does not change

- The single-publisher model. Each repository has one owner of this context's verdict, and one job at a time writes it. The overlap in point 7 is a migration step with a fixed end, not a second ownership model.
- Option C stays deferred. `Self-Review Required` and `Label Gate` are not folded into this publisher, and the nudge stays as it is.
- Commit statuses remain a fallback only, because they lose the check output that explains a block. The one use is the outage status of point 5. The sweep is its only writer and uses `GITHUB_TOKEN`, so it works while the App is down. A status cannot be deleted, so once one stands on a head it follows the gate there, and is not released to `success` while the gate is red. If two sweeps overlap, only the newest evaluation of the head may release it.

### Relationship to ADR 0004

[ADR 0004](0004-trusted-privileged-jobs.md) makes Octo STS the primary design for the CI app and does not approve a stored key there. This App is a different one, and the owner approved a stored key for it on #3070. It follows ADR 0004's execution rules in every other way: a main-only environment, a trusted checkout at `github.workflow_sha`, pinned actions, an explicit repository and permission list, and one authority credential per job. Nothing here approves a stored key for the CI app.

### Decided separately: how the hub learns of a change

**Proposed: poll, and add a ping only if the canary shows that polling is too slow.** Every pass evaluates every due PR, on a schedule of 10 minutes. On the hub, PR activity also starts a pass, because the hub can dispatch to itself with its own `GITHUB_TOKEN`. A consumer cannot do that: a `repository_dispatch` to the hub needs a credential with Contents write on the hub, stored in every consumer. That is a wider grant than the one this amendment is careful to keep out of consumers. If a ping is added later, it only names a PR to look at first. It never carries a verdict, and the hub reads every input again.

### Residual risks

- **The outage status is not yet proven live.** That GitHub holds a merge on a red status beside a green check of the same name is documented, and no one has seen it here yet. The pin must not move to the App until the runbook records a passed canary ([#3073](https://github.com/nathanjohnpayne/mergepath/issues/3073)). A test fails any PR that sets `codex.p1_gate.publisher_app_id` before then.
- **The outage window.** A finding that arrives after the publisher stops can sit behind an App green until the age limit and the next scheduled sweep. A shorter limit narrows this but risks false blocks, because GitHub delays schedules: the hub's 30-minute schedules ran 19 to 39 minutes apart over the 60 runs before 2026-12-30.
- **One shared budget.** All managed repositories share one installation's 5,000 requests an hour. The publisher measures its use on every pass, and the canary's numbers decide whether the fleet fits.
- **A wider blast radius.** One key can publish on every installed repository, and a bug in the hub's `main` reaches all of them. The `GITHUB_TOKEN` model had neither property.

Setup, canary criteria and rollback are in [`docs/audits/check-publisher-app-setup.md`](../audits/check-publisher-app-setup.md).

# Armed base freshness

## Purpose

An explicit native auto-merge request from the governing `author_identity` delegates one non-Dependabot pull request generation to Mergepath's trusted default-branch owner. On an eligible target, the owner converts that request into durable intent, disables native auto-merge, reruns every ordinary pull-request-head gate without changing the head, and submits one exact-head GraphQL `enqueuePullRequest` mutation. GitHub's merge queue, not Mergepath, integrates the current base and owns the eventual merge.

There is no update-branch path and no direct-merge fallback. A behind but conflict-free pull request reaches a synthetic `merge_group` head without a `synchronize` event, approval dismissal, or a new Codex review. A conflict, head change, hold, queue ejection, or other terminal transition consumes the generation; removing the cause does not revive it, and the governing author must create a fresh explicit arm.

## Availability boundary

This lane is conditional on organization ownership because GitHub does not offer merge queues to a public repository owned by a personal account. The live repository owner must resolve as GraphQL type `Organization`; an unreadable or different owner type is ineligible. `nathanjohnpayne/mergepath` is currently personal-account-owned and therefore remains manual-merge-only. Transferring it to an organization is an external repository-administration decision and is not authorized by this issue or by deploying this code.

Every queue-enabled target must have the reviewed [Merge Group Required Checks workflow](../.github/workflows/merge-group-required-checks.yml) and its trusted [`merge-group-required-checks.sh`](../scripts/workflow/merge-group-required-checks.sh) evaluator on the default branch before the lane can be enabled. A repository without that bridge, with an unreadable bridge, or with required checks that the bridge and native `merge_group` producers do not cover remains manual-merge-only even if GitHub reports a queue.

## Trusted owner and credentials

`.github/workflows/auto-clear-blocking-labels.yml` owns pull-request reconciliation from the trusted default branch. It listens for `pull_request_target:auto_merge_enabled` and runs a five-minute all-open-PR backstop. One repository-wide, non-cancelling concurrency group serializes event and scheduled work; the loop itself is serial and does not use a matrix.

`AUTHOR_MERGE_TOKEN` supplies the governing author identity for authenticated marker writes, administrator-readable queue-policy inspection, the exact-head enqueue mutation, and the read-only merge-group authorization bridge. `github.token` is passed separately as `MERGEPATH_PROTECTIVE_TOKEN` and may only retract native auto-merge or publish the narrowly scoped protective-revocation marker. Feedback accounting uses the workflow token with its job-scoped read permissions. A missing, unauthenticating, repository-blind, non-administrator, or wrong-identity author token never changes identities or leaves the protective path dark: the independent workflow token still enumerates the complete open-PR set and retracts native arms, while the author-controlled controller reports failure without enqueuing.

GitHub may consume an already-current, fully green native request before the workflow starts. That immediate merge is the requested outcome. The defect addressed here is the strict-base case: a behind pull request waits for integration, giving the trusted owner time to capture and retract the native request before any enqueue.

## Durable generation

The controller appends author-authenticated issue comments containing a visible explanation and a base64-encoded canonical JSON marker. It reads every paginated issue comment, filters authority-granting markers to the live pull-request author, and never edits a marker in place. The capture path separately proves that this same-repository author is the exact-base governing `author_identity` before writing the first intent; every later authority-advancing author mutation repeats live policy and token verification. Keeping status reads independent of policy materialization lets the workflow-token cleanup path disarm a live request even when policy is unreadable. A `github-actions[bot]` marker is trusted only for the `protective-revocation` kind; it can consume existing authority but can never create, renew, or advance it.

A generation hashes the repository node ID, pull-request node ID, native arm timestamp and enabler, queue merge method, original head, base ref, independently fetched live base SHA, and the unique source `AutoMergeEnabledEvent` node ID. The captured native commit headline and body must both be empty and do not enter generation identity. The complete timeline is paginated in connection order: a later auto-merge event or blocking-label event consumes an existing generation even when GitHub gives both events the same timestamp, while an earlier same-second label cannot revoke a later arm. After a readback-confirmed `arm-retracted` marker, an identical live tuple is a fresh explicit re-arm only when it has a new unused source event; the prior retraction comment ID also enters the new generation, and the completed predecessor is terminally superseded. A delayed or replayed delivery of the original source event cannot revoke its own generation, and an unrelated head change never silently rebinds authority.

The state progression is:

| State | Durable evidence | Allowed next action |
|---|---|---|
| Captured | `intent` | Verify readback, then claim native-arm retraction |
| Arm retraction claimed | `intent` + `arm-retract-claim` | Submit exactly one disable request with the protective token |
| Arm retracted | Prior markers + `arm-retracted` | Rerun all pull-request-head gates without changing the head |
| Enqueue claimed | Prior markers + `queue-claim` | Reread every admission fence, then submit exactly one exact-head enqueue mutation |
| Released | Prior markers + `queue-released` | Wait for the exact synthetic merge group and its authorization bridge |
| Authorized | Successful `Merge group required-check authorization` on the exact merge-group SHA | No further revocable guarantee; GitHub may merge the queue entry |
| Terminal | Prior markers + `terminal` | No automated retry or adoption for that generation |

Every one-way mutation is preceded by a unique durable claim and followed by exact readback. Claim acquisition is first-writer-wins under the workflow's repository-wide serialization; a concurrent loser cannot spend an existing claim. A nonzero, malformed, timed-out, or otherwise ambiguous enqueue result consumes its claim and terminalizes the generation. The controller never retries the mutation and never adopts a pre-existing or newly observed queue entry as proof that its ambiguous request succeeded.

Native-arm retraction is independently at-most-once. The controller appends `arm-retract-claim` before calling disable-auto and appends `arm-retracted` only after exact-tuple absent-state readback. If a later pass finds a pending retraction claim and a currently live arm, it cannot distinguish an unspent claim from a fresh re-arm, so it sends no second disable, terminalizes the generation, exits `6`, and requires manual recovery. If the claimed disable or its readback fails, the arm may be present or absent; that outcome-unknown custody likewise exits `6` with no second disable or generic protective fallback.

## Queue admission

The owner reruns the ordinary readiness contract on the unchanged pull-request head: registered current-head approval, configured required checks, threshold-aware merge clearance, complete feedback accounting, zero unresolved review conversations, complete paginated blocking-label absence, and live approval independence. These gates prepare the generation for queue admission; their success is not yet irrevocable merge authorization.

Immediately before the enqueue claim, again after it, and once more after a successful enqueue response but before release, the owner requires all of the following:

- The repository is organization-owned, the pull request remains open, non-draft, same-repository, and `MERGEABLE`, and its exact head, base ref, native author, body, and complete labels still match the captured generation.
- The head has never changed. `CLEAN` and conflict-free `BEHIND` are admissible; `UNKNOWN` waits before a claim, while a conflict or dirty state terminally consumes the generation.
- No native auto-merge request or existing merge-queue entry is present for the pull request.
- The base branch has an enabled classic merge queue and administrator-enforced required checks, with no administrator, actor, app, or team bypass that could evade the queue or its required checks.
- The administrator-authenticated repository-wide topology contains exactly one classic branch-protection rule, its literal pattern and sole matching ref are the default target branch, the omitted and explicit-default queue queries name the same queue and configuration, and the complete repository-plus-parent ruleset inventory is empty.
- Queue configuration is exactly the reviewed singleton profile: `maximumEntriesToBuild: 1`, `maximumEntriesToMerge: 1`, `minimumEntriesToMerge: 1`, and `mergingStrategy: ALLGREEN`.
- The captured native merge method equals the queue's configured merge method. The captured custom commit headline and body are empty because `enqueuePullRequest` does not carry per-entry message overrides.
- The live queue connection is readable and empty before enqueue, and the pull request is not part of a stack. Configuration limits alone do not prove a one-pull-request merge group.
- The ambient token and governing-base policy both resolve to the governing `author_identity`, and the reviewed merge-group authorization bridge is installed on the target's default branch.

The sole admission mutation is GraphQL `enqueuePullRequest(input: {pullRequestId, expectedHeadOid, jump: false})`. `expectedHeadOid` is the captured pull-request head; no mutation updates the branch, enables auto-merge, directly merges, jumps the queue, or supplies an administrative bypass. Success requires a well-formed mutation result naming the captured pull request and head, followed by a live read proving that the entire queue contains exactly one standalone entry and that entry is the captured pull request at the captured head. Only then may the author identity append `queue-released`. A pre-existing entry, a second total entry, or an ambiguous mutation result is never adopted.

## Merge-group authorization bridge

The queue's synthetic merge-group commit is the first head that contains both the captured pull-request head and the current base. Native `merge_group: checks_requested` producers run against that synthetic SHA. The bridge checks out the event's exact trusted base SHA rather than executing pull-request code. Its `Merge group required-check authorization` evaluator covers every required pull-request metadata and review gate that cannot natively derive its result from the synthetic commit, while `lint` runs natively on the group SHA.

The bridge fails closed unless the live queue connection contains exactly one total standalone entry, that entry is the captured pull request and head, and the merge-group event maps to that single released entry. The captured base must be the entry base or a proven ancestor, the entry base must be the event base or a proven ancestor, and the event base must equal the live target-branch tip at the bridge's final read. The singleton queue configuration and merge method must still match, the reviewed bridge must be required on the target, and every pull-request-head gate and revocable policy input must still be clean. The exact-one-live-entry and lineage checks are essential: GitHub's merge limits do not by themselves prove that a merge-group build contains only one pull request, and the contract does not assume an undocumented merge-group commit-parent shape.

Successful completion of the required merge-group bridge is the generation's irrevocable authorization linearization point. Before that success, a `human-hold`, other blocking label, head drift, conflict, protective revocation, or queue-policy drift makes the bridge fail; GitHub then ejects the entry because a required merge-group check failed. After the bridge succeeds, GitHub may merge before another workflow can react; a later hold or revocation is therefore best-effort only and must never be described as guaranteed cancellation.

The bridge reports `Label Gate`, `Self-Review Required`, `CodeRabbit unresolved blocking findings`, `Codex P1 unresolved threads`, and `Merge clearance gate` on the exact merge-group SHA. Every other required check used by the target must also run on `merge_group`; in the canonical topology, `lint` is the native producer. Pull-request-head check success is never copied to the synthetic SHA without reevaluation. A bridge error, partial publication, missing required producer, unknown queue mapping, or unreadable policy fails the merge group and cannot fall back to a pull-request-head or direct merge.

## Revocation and terminal states

`human-hold` has terminal revocation semantics after capture, not pause semantics. A trusted protective-revocation marker newer than the intent has the same consuming effect. Removing the label or marker cannot resume that authority; the governing author must create a fresh explicit native arm after the stop is gone.

Before bridge authorization, revocation appends an exact-generation protective marker that the required bridge treats as a hard failure. GitHub's `dequeuePullRequest` input identifies only a pull request, not the captured queue-entry ID, so automation never issues that cross-generation cleanup mutation: a delayed cleanup could otherwise remove a newer re-enqueue. GitHub ejects the revoked entry after its required bridge failure; if the bridge never runs, a human removes the entry and inspects the terminal generation. After bridge authorization, the controller reports that the merge may already be irrevocable and makes no automated cancellation claim.

A changed head, retarget, author change, repository boundary change, conflict, queue ejection, missing entry after confirmed enqueue, foreign queue entry, merge-group mismatch, failed required check, or queue configuration drift terminally consumes the generation. GitHub's queue timeline may provide the ejection reason, but no reason permits automatic re-enqueue. The governing author must inspect the terminal result, resolve the cause, and create a fresh arm.

## Competing readiness paths

Existing protective callers set `MERGEPATH_DEFER_AUTHORIZED_ARM=1`. An exact, live, governing-author arm without `needs-external-review`, `human-hold`, `needs-human-review`, or `policy-violation` returns the dedicated defer code and remains for the owner to capture. Every unknown, unauthorized, stale, or blocked arm still retracts fail closed. A blocking-label event performs marker revocation and live native-arm cleanup as independent operations: unreadable or absent markers cannot suppress the cleanup pass, a still-live blocker retracts a pre-capture arm, and a stale event whose label has already been removed preserves a later eligible arm.

The self-contained first-rollout retraction in `agent-review.yml` follows the same narrow preservation rule without calling the new helper from an older trusted checkout. It never treats preservation as merge readiness.

The owner treats safe waits and already-terminal results as no-ops. Outcome-unknown native-arm custody exits `6`: a human must inspect whether the request is present or absent and recover it manually. No continuation, second disable, enqueue, or generic protective retraction may run after that exit; only a later fresh owner action may establish new authority.

## Rollout

The hub PR and every propagation PR remain manual merges under `human-hold`. Do not arm a rollout PR. The controller stays dark until its workflow, helper, continuation, merge-group bridge, tests, manifest closure, required-check topology, and queue settings all exist on the target repository's default branch.

`nathanjohnpayne/mergepath` cannot start this rollout while it remains owned by the personal account. This work does not authorize an organization transfer. If a human separately authorizes and completes a transfer, re-audit repository identity, integrations, secrets, branch policy, and every open pull request before configuring the queue.

For an eligible organization-owned canary, first install and require the bridge and native `merge_group` producers, configure the singleton queue profile, restore required-check enforcement for administrators, and remove every bypass allowance. Verify that `AUTHOR_MERGE_TOKEN` resolves to the target policy's `author_identity` with administrator visibility, the workflow and helpers match the reviewed source, the bridge is required, all required contexts are produced on a synthetic merge-group SHA, exactly one literal default-branch classic protection rule exists, the inherited ruleset inventory is empty, both default-queue aliases agree, the queue connection is empty, and no unexpected native arm exists. Any topology or administrator-policy change invalidates that audit and returns the target to manual-only until reverified. Keep general operation manual-only while one explicitly selected canary proves exact-head enqueue, a one-entry queue, merge-group gate reproduction, pre-authorization revocation, and terminal ejection behavior. A human then explicitly enables the armed lane for that target.

Any target that fails ownership, credentials, bridge, producer, queue, administrator-enforcement, no-bypass, or canary verification remains manual-merge-only. There is no direct adapter to activate instead.

## Regression contract

`tests/test_approval_merge_continuation.sh` exercises exact-head queue admission, singleton queue enforcement, first-writer marker authority, enqueue ambiguity, complete labels, forks, holds, conflicts, ejection, head drift, and the no-update/no-direct-fallback contract. Existing structural checkers exercise the trusted workflow's events, first-rollout tuple, serialization, tokens, exit codes, merge-group producers, bridge coverage, and propagation shape. No new test file is required for this issue.

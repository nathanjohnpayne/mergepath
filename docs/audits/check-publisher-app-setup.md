# Check publisher App: owner setup, canary and rollback, 2026-12

This is the owner runbook for part 1 of [#3070](https://github.com/nathanjohnpayne/mergepath/issues/3070). The design is [ADR 0003, Amendment 1](../architecture/0003-pr-review-policy-recovery-producer.md#amendment-1-a-dedicated-app-publishes-the-required-check-3070). Every step here is the owner's: an agent creates the App, the environment, a variable or a branch-protection change only when the owner asks it to in so many words, and never handles the private key.

**Status, 2026-12-30:** steps 1 to 4 are done. The App is `mergepath-check-publisher`, App ID 6474938, installed on `mergepath` alone. Step 5 waits for the pull request that adds this document to merge.

The merged code does nothing until step 5. No consumer repository is touched before the canary passes and the owner says so.

## Names used

| Thing | Name | Where |
| --- | --- | --- |
| GitHub App | `mergepath-check-publisher` (any free name works) | the owner's account, private |
| Environment | `check-publisher` | `nathanjohnpayne/mergepath` only |
| Environment secret | `CHECK_PUBLISHER_PRIVATE_KEY` (the whole PEM) | that environment, and nowhere else |
| Repository variable | `CHECK_PUBLISHER_CLIENT_ID` | `nathanjohnpayne/mergepath` |
| Repository variable | `CHECK_PUBLISHER_APP_ID` (the numeric App ID) | `nathanjohnpayne/mergepath` |
| Repository variable | `APP_CHECK_PUBLISHER_ENABLED` | `nathanjohnpayne/mergepath`; set last |

Do not add the key as a repository, organization or Dependabot secret, and do not copy any of these to a consumer.

## Setup

### 1. Register the App

Open this link signed in as the repository owner. It pre-fills the form; check each value before you submit.

<https://github.com/settings/apps/new?name=mergepath-check-publisher&url=https%3A%2F%2Fgithub.com%2Fnathanjohnpayne%2Fmergepath&public=false&webhook_active=false&checks=write&actions=read&contents=read&issues=read&pull_requests=read&security_events=read>

| Setting | Value |
| --- | --- |
| Webhook | not active |
| Where can this App be installed | only on this account |
| Checks | read and write |
| Actions, Contents, Issues, Pull requests, Code scanning alerts | read-only |
| Metadata | read-only (GitHub adds it) |
| Every other permission, every event, user authorization | none |

This is a separate App from the thread-resolution one. Do not reuse that App or add permissions to it. Note the **App ID** and **Client ID**, then generate one private key.

### 2. Install it on the hub only

Install the App with **Only select repositories** and choose `mergepath` alone. The rest of the managed repositories are added after the canary: `matchline`, `nathanpaynedotcom`, `swipewatch`, `overridebroadway`, `friends-and-family-billing`, `fiveacross`, `tadlockpsychiatry` and `sendermark`, less any the owner excludes. These are the eight consumers in `.mergepath-sync.yml`. `gaycruisebingo` and `device-source-of-truth` are not consumers there, so adding either is a separate owner decision.

### 3. Create the environment, before anything can name it

GitHub creates a missing environment, with no protection, for the first job that names it. So this step comes before step 5.

In **Settings → Environments → New environment**, create `check-publisher`, then:

- **Deployment branches and tags**: *Selected branches and tags*, one branch rule, the literal name `main`. No tag rule, and not "Protected branches only".
- **Allow administrators to bypass configured protection rules**: off.
- Required reviewers, wait timer and custom protection rules: none.

Read it back:

```bash
gh api repos/nathanjohnpayne/mergepath/environments/check-publisher --jq '{can_admins_bypass, deployment_branch_policy, rules: [.protection_rules[].type]}'
```

```bash
gh api repos/nathanjohnpayne/mergepath/environments/check-publisher/deployment-branch-policies --jq '[.branch_policies[] | {name, type}]'
```

Expected: `can_admins_bypass: false`, `custom_branch_policies: true`, `protected_branches: false`, the single rule type `branch_policy`, and exactly one policy, `{"name": "main", "type": "branch"}`.

### 4. Store the key and the two IDs

```bash
gh secret set CHECK_PUBLISHER_PRIVATE_KEY --env check-publisher --repo nathanjohnpayne/mergepath < /path/to/downloaded-key.pem
```

```bash
gh variable set CHECK_PUBLISHER_CLIENT_ID --repo nathanjohnpayne/mergepath --body '<Client ID>'
```

```bash
gh variable set CHECK_PUBLISHER_APP_ID --repo nathanjohnpayne/mergepath --body '<App ID>'
```

Keep one copy of the key in the password manager and delete the downloaded file. Confirm the key is not a repository or Dependabot secret:

```bash
gh secret list --repo nathanjohnpayne/mergepath; gh secret list --app dependabot --repo nathanjohnpayne/mergepath
```

### 5. Turn it on

```bash
gh variable set APP_CHECK_PUBLISHER_ENABLED --repo nathanjohnpayne/mergepath --body true
```

Within about 10 minutes (GitHub can delay a schedule) an **App Check Publisher** run appears. Each open hub PR then carries a second "Codex P1 unresolved threads" check, created by the App. Merging does not change yet, because branch protection still names GitHub Actions (App 15368). One side effect is real: a red App check, or a red "App check publisher" health check, makes a PR `UNSTABLE`, which `scripts/hooks/gh-pr-guard.sh` refuses even though GitHub would allow the merge.

## Canary, on the hub

Use a real Dependabot PR where the table says so (on 2026-12-30 the hub had none open). Read each result with the script below, and keep the output with the PR link on #3070. It applies GitHub's own suite rule, so it shows which publisher's run counts.

```bash
scripts/required-check-suite-eligibility.sh nathanjohnpayne/mergepath <pr>
```

### Part A: shadow, pin unchanged

| Case | How to produce it | Expected |
| --- | --- | --- |
| Overlap | Leave both publishers running for a day of normal PR traffic | Both runs on every head. Their conclusions agree once both have evaluated the same head. Neither publisher closes the other's run |
| Old green, new red | On a PR where both are green, set `CHECK_PUBLISHER_APP_ID` to a wrong number, then push or wait for a pass. Restore it afterwards | The App run is red, titled "App check publisher could not evaluate (not a review finding): wrong App identity". The script still says `PASS`: the old pin decides |
| Duplicate run | On a Dependabot PR, add and remove a harmless label twice, so Auto-clear blocking labels runs again on the head | The script reports the context `IGNORED` under the old pin. This is the #1261 stall, reproduced |
| Rate use | Read the step summary of each publisher run for the same day | See [Rate limit](#rate-limit) |

### Switching the pin

Only after Part A, and only after [#3073](https://github.com/nathanjohnpayne/mergepath/issues/3073) is solved. Until then an App green that outlives a publisher outage can still satisfy branch protection, and a test fails any PR that sets the policy key below.

First, an agent prepares and the owner merges one hub PR that:

- sets `codex.p1_gate.publisher_app_id` (and, if wanted, `publisher_verdict_max_age_minutes`, default 90) in `.github/review-policy.yml`, which turns on the outage block in `scripts/merge-clearance-gate.sh`;
- teaches `scripts/audit-branch-protection.sh` and `scripts/lib/merge-queue-protection.sh` the App ID for this one context. Both accept only 15368 today and would report the new pin as drift.

Then save the current settings and repoint that one context. The `PATCH` replaces the whole list, so it is built from the saved copy:

```bash
gh api repos/nathanjohnpayne/mergepath/branches/main/protection/required_status_checks > required-checks-before.json
```

```bash
jq --argjson app <App ID> '{strict, checks: [.checks[] | {context, app_id} | if .context == "Codex P1 unresolved threads" then .app_id = $app else . end]}' required-checks-before.json | gh api -X PATCH repos/nathanjohnpayne/mergepath/branches/main/protection/required_status_checks --input -
```

Read it back. Every other context must still show 15368:

```bash
gh api repos/nathanjohnpayne/mergepath/branches/main/protection/required_status_checks --jq '.checks'
```

### Part B: pinned to the App

| Case | How to produce it | Expected |
| --- | --- | --- |
| Old green, new red | The Part A method | GitHub blocks the merge. The script says `FAILING` |
| Old red, new green | On a PR with a real Codex finding, let both go red. Disable the **Required Check Publisher**, **Codex P1 Gate** and relay workflows, disposition the finding, and wait for the App pass. Re-enable them | The App run is green and the script says `PASS`, with the old red still on the head. GitHub shows `UNSTABLE`, not `BLOCKED` |
| Duplicate run | The Part A method, on a Dependabot PR | The script says `PASS`: the App's suite cannot be superseded |
| Publisher down, new head | Delete the variable `CHECK_PUBLISHER_CLIENT_ID`, then push or rebase | The context stays unsatisfied, and a red "App check publisher" check names the failed step. Nothing reads green |
| Publisher down, old green | Leave it down past the age limit on a PR whose App run is green | "Merge clearance gate" goes red: "App check publisher unavailable (not a review finding)" |
| Repair | Set the variable again | The next pass publishes, the health check goes green, and the merge-clearance gate clears at its next evaluation |

The canary passes when every row has the expected result on a live PR. Retire the old producer, add a consumer to the matrix or start a sync wave only after that, and only on the owner's word.

## Rate limit

An installation token has 5,000 REST requests an hour, shared by every repository in the installation. GraphQL is counted separately. Every publisher run writes what it spent to its step summary, from `GET /rate_limit` before and after.

Measured on 2026-12-30, by running the publisher against live PRs in three repositories with its check-run writes replaced by a stub: 27 to 34 `gh` calls to evaluate one PR on its first pass. An idle pass costs two requests plus one for each open PR.

Estimated from that, not yet measured: a red PR re-evaluated on every scheduled pass costs about 180 an hour, and a quiet green one about 60. Each merge to the hub's `main`, and each change to a repository's review policy, also re-evaluates every open PR it governs once, at about 30 requests each. In the week before, PR activity would have triggered at most 21 to 34 publisher runs in any one hour in the busiest repositories, or about 1,000 requests an hour each at the peak. The canary replaces these estimates with measurements before a second repository is added. Below 400 remaining requests, the publisher stops evaluating and publishes a red that names the budget.

## Rollback

First make sure the old publisher works. During the canary it is still running. If it has been retired, restore it and confirm that it posts "Codex P1 unresolved threads" as GitHub Actions on a new head. Otherwise the restored pin waits for a check that nobody posts.

Then repoint the pin. The command changes only this context and keeps every other current setting:

```bash
gh api repos/nathanjohnpayne/mergepath/branches/main/protection/required_status_checks | jq '{strict, checks: [.checks[] | {context, app_id} | if .context == "Codex P1 unresolved threads" then .app_id = 15368 else . end]}' | gh api -X PATCH repos/nathanjohnpayne/mergepath/branches/main/protection/required_status_checks --input -
```

Branch protection now uses the old publisher, but a PR whose current head has a red App or health check is not free yet. Set `APP_CHECK_PUBLISHER_ENABLED` to `false`, and revert the pin PR if it was merged. The variable stops new runs, not one that has already started, so wait until no **App Check Publisher** run is queued or in progress, or cancel it. No later pass runs after that, so a red App check or a red "App check publisher" health check stays on any head that has one. It no longer blocks the merge on GitHub, but the PR reads `UNSTABLE` and `gh-pr-guard.sh` refuses it. Give each such PR a new head, for example with **Update branch**, and let the old publisher evaluate that head. The rollback is complete when no open PR has a red from the App or the health check on its current head.

If you turn the publisher off while the pin still names the App, no health check is posted either: new heads read "Expected", and old greens are reported only once they pass the age limit.

If the key may have leaked, delete it in the App's settings first, which stops new tokens at once. Tokens already issued last up to an hour. Then store a new key as in step 4.

## Known limits

- The refusal of an old App green can land in a superseded check suite and not count ([#3073](https://github.com/nathanjohnpayne/mergepath/issues/3073)). This is why the pin must wait.
- An outage takes time to show. A finding that arrives while the publisher is down can sit behind an App green for up to the age limit.
- The "App check publisher" health check covers hub PRs only, because the hub's own token cannot write to a consumer. A consumer gets the merge-clearance gate's reason for an old green, and a missing check for a new head.
- Whoever holds the key can publish a check on every installed repository. The main-only environment, the single step that reads it and the short-lived tokens limit that. They do not remove it.

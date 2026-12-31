---
name: release
description: Runs Loam's release cycle with scripts/release.sh. Use when asked to tag an rc or TestFlight build, cut a release branch, ship to the App Store, cherry-pick a fix onto a release, start a hotfix, bump the app version, or explain where a build or deploy comes from.
---

# Releasing Loam

README.md → "Releasing" is the source of truth; read it if anything here looks out of date.

`main` is the trunk. A release is a short-lived `release/x.y.z` branch, and tags mark builds.

| Ref | What happens |
|---|---|
| push to `main` (via PR) | staging migrations and functions, the support site |
| tag `rc/x.y.z-N` | Xcode Cloud builds `Loam-TestFlight` (staging) for internal TestFlight |
| push to `release/x.y.z` | **production** migrations and functions at once, then Xcode Cloud builds `Loam` (production) |
| tag `vx.y.z` | GitHub release with generated notes; marks what Apple approved |

TestFlight builds are a separate app (`app.loam.Loam.rc`, "Loam RC") from the App Store one. For bundle IDs, icons, the Loam RC App Store Connect record and staging's Apple and push settings, see the `build-variants` skill.

## Commands

Always go through the script. Never create rc/v tags, release branches or version bumps by hand.

- `scripts/release.sh rc [ref]`: tags the next `rc/x.y.z-N` on `origin/main` (or `ref`).
- `scripts/release.sh cut [patch|minor|major] [ref]`: pushes `release/x.y.z` from the latest `rc/x.y.z-N` tag (the tested commit; refuses without one). Without a kind it releases `main`'s provisional version; with one, the next patch/minor/major after the newest `vx.y.z` tag, as the rc commit plus a version commit. Then opens a PR moving `main` to the next provisional minor, unless it already carries it. Ask the user which kind before `cut`.
- `scripts/release.sh pick <commit>…`: cherry-picks commits that are already on `main` onto the open release branch and pushes.
- `scripts/release.sh ship [x.y.z]`: tags `vx.y.z` on the release branch, publishes the GitHub release, deletes the branch.
- `scripts/release.sh hotfix [ref|x.y]`: opens `patch/x.y.(z+1)` from `ref` (default: the latest `vx.y.z` tag) with the version set. Nothing deploys; `main` is untouched. `pick` fixes onto it, `rc patch/x.y.z` to test, `cut x.y.z` to promote it to `release/x.y.z`.

## Rules

- **Confirm with the user before `cut`, `ship`, or `pick` onto a release branch.** `cut` pushes a release branch and `ship` a tag and public release. `hotfix` and `pick` onto a `patch/*` branch don't deploy, but `pick` onto a `release/*` branch migrates production, so confirm that too. A release branch push migrates production immediately, and there is no approval gate.
- **Fixes land on `main` first**, through a PR, then go onto the release branch with `pick`. Never commit a fix only on a release branch, and never merge a release branch back into `main`.
- **Migrations must be backward compatible.** Production migrates before Apple approves the build, while the current App Store version still runs against it. Add columns, tables and functions in one release; remove the old ones in a later release. Flag any migration that drops, renames or tightens something the shipped app uses. CI checks this against the last three `v*` tags (`released-apps` in the `Supabase migrations` workflow); something a version names but never uses goes in `supabase/released-app-exceptions.txt`.
- **Before `cut`, check the rc tag's End-to-end run.** It runs the App Store version of the app against the rc's backend: `gh run list --workflow End-to-end --event push --limit 3`. A version released before the flow existed (1.2.4 and older) is skipped with a notice. To repeat it: `gh workflow run e2e.yml --ref <rc tag> -f app=<v tag>`.
- `MARKETING_VERSION` on `main` is provisional (the next minor). The released version is fixed at `cut` and must match the version in App Store Connect. The user creates that version in App Store Connect; remind them after `cut` and `hotfix`. Xcode Cloud sets the build number.
- `main` only accepts PRs that pass `verify-database`, `test-functions`, `Build & Test`, `swiftlint` and `localizations`. Merge with rebase to keep atomic commits.

## Typical flows

**New release:** `rc` until TestFlight looks good and its End-to-end run passed → confirm → `cut` → wait for the production deploy run and the Xcode Cloud build → the user submits for review → after approval, confirm → `ship`.

**Rejected by Apple:** fix via PR to `main` → merge → confirm → `pick <sha>` → the user submits the new build.

**Patch:** `hotfix` (safe, no deploy) → fix via PR to `main` → `pick <sha>` → `rc patch/x.y.z` → confirm → `cut x.y.z` → submit → `ship`.

## Checking status

- An rc's tests: `gh run list --workflow iOS --event push --limit 5`. Every test must have passed on the rc before `cut`.
- Deploys: `gh run list --workflow "Supabase migrations" --limit 5`
- Open release branch: `git ls-remote --heads origin 'release/*'`
- Latest tags: `git tag --list 'rc/*' 'v*' --sort=-creatordate | head`
- QA report on an rc: `gh run list --workflow QA --event push --limit 3`; the report is in the run's summary and at the end of its log. Read it before `cut` and tell the user what it found. It doesn't block a release, and a finding counts only once someone has checked it.

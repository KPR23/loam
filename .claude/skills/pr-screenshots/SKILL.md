---
name: pr-screenshots
description: Gets simulator screenshots for a Loam UI PR from CI. Use when a PR changes a screen, when asked for PR screenshots, or when adding a screen to the screenshot flow.
---

# PR screenshots

CI runs when someone adds the `screenshots` label to a same-repo PR, or when `scripts/screenshots/ci.sh <pr>` starts it by hand (below). `scripts/screenshots/capture.sh` on a Mac loads the Mac heavily (Docker, a build and a simulator), so run it only when Kacper asks for a local capture. If CI is stuck, wait for it.

## One command, no agent needed

`scripts/screenshots/ci.sh <pr> [screen ...]` starts the Screenshots workflow for that PR (`workflow_dispatch`, no label needed), waits for it, puts the screenshots in the PR description like a labeled run, and downloads the PNGs to `build/screenshots/out`. Named screens override the PR's `Screenshots:` line for that run. `--no-wait` only starts the run. It needs `gh` signed in; nothing builds on the Mac.

## Locally (macOS, only when asked)

`scripts/screenshots/capture.sh [screen ...]` starts the local Supabase stack if it isn't running, loads the sample data, builds once into `build/screenshots` (later runs are incremental), and runs the same `LoamUITests` flows in light and dark on a dedicated "Loam Screenshots" simulator. PNGs land in `build/screenshots/out/<name>-light.png` and `-dark.png`. With no arguments it takes the standard set; naming screens captures just those (`--list` shows them). `--reseed` resets the database. To keep the Mac usable it builds with `nice` on half the cores (`--jobs N` to change) and stops the backend and simulator it started when done (`--keep` leaves them running for a faster next run; shut them down after your last one). Then `scripts/screenshots/upload.sh <pr>` puts them in the PR description like CI does (`--print` shows the markdown instead; needs a `gh` whose `pr comment` has `--attach`). Needs Xcode, Docker and the Supabase CLI.

## In CI

The **Screenshots** workflow runs for same-repo pull requests only when the `screenshots` label is present: adding the label kicks off a run (drafts included), and while the label stays on, every push runs again after a 60-second wait, so a burst of pushes ends in one run (a newer push cancels the waiting one). Removing the label cancels the run in progress; re-add it for a one-off refresh without a new push. `no-screenshots` skips it. It takes the app the iOS workflow built for the same commit, runs the screenshot flows on a macOS runner against a throwaway local Supabase stack (the PR's own migrations plus `scripts/screenshots/seed.sql`), and puts every screen, light and dark, in a collapsed `<details>` section under `## Screenshots` in the PR description, between `<!-- loam-screenshots:start -->` and `<!-- loam-screenshots:end -->`. Each run replaces that section, so only the latest set shows. Text outside the markers is untouched; don't hand-edit inside them. The images are uploaded by a short-lived comment (`gh pr comment --attach`, so no branch holds them) that the run deletes right after; the hosted images stay up. The run also deletes any `<!-- loam-screenshots -->` comment older runs left, so screenshots never pile up as comments. Don't post screenshots as PR comments by hand either: use `scripts/screenshots/upload.sh`, which does the same.

To stay fast, one test run captures both appearances (`capture` flips the simulator's appearance in place), and the app isn't built again: the Gate job waits on Linux for the iOS workflow's build of the commit, then the Mac downloads it while the simulator boots. The simulator runs without the services the screens don't need (`.github/actions/start-simulator`), because in the first minutes after a stock boot they slow the Mac so much that sign-in times out. If that build failed, Gate fails and links to it. Without one (a stacked PR the iOS workflow skips, or a build older than a week) the Mac builds the app itself, which takes several minutes longer.

## Merging does not wait

The workflow is not a required check. Small PRs can merge without it, and a red Screenshots run never blocks a merge. Request screenshots when the change is visual enough that a reviewer should see it.

## What it needs

- Fork PRs are skipped. The workflow runs the PR's code, so it only runs for branches in this repo.
- No secrets: the sample users (Julia, Philip) and their passwords are fake and only exist in the runner's database.
- The backend runs on Linux and the simulator on macOS (macOS runners have no Docker), joined by a temporary public tunnel. Three providers (Cloudflare, Pinggy, localhost.run) open side by side and the capture uses the first that works, so one provider being down doesn't fail the run. If "Open tunnels" still fails, its log says what each provider answered.

## Which screens get captured

- **By default:** with the `screenshots` label but no `Screenshots:` line, the workflow captures the standard set in `StandardScreenshots.swift` (Expenses, Add expense, Balances, Activity, Profile).
- **By name:** put a line in the PR description, for example `Screenshots: profile-bottom, expense-menu`. The workflow reads the first `Screenshots:` line (lowercase names, comma or space separated) and `RequestedScreenshots` runs each name. An unknown name fails the run and lists the known ones. Add `standard` on the same line to include the standard set as well.
- **A screen that needs setup** (open sheet, pull-down search, long-press menu, scrolling): add an entry to `RequestedScreens.steps` in `LoamUITests/RequestedScreenshots.swift` in the same PR. The closure starts on the Expenses tab, does the taps and gestures the screen needs, and calls `try test.capture("name")`. `expense-menu` (long-press) and `profile-bottom` (scrolling) are examples. For a whole new flow, subclass `ScreenshotTestCase` instead and add the class to the ones `.github/workflows/screenshots.yml` runs.
- Each capture saves `<name>-light.png` and `<name>-dark.png` in one pass. `home`, `add-expense`, `balances`, `activity` and `profile` capture the standard screens one at a time. Screenshot classes skip themselves outside the workflow, so normal `Build & Test` runs are unaffected. New files must be added to `Loam.xcodeproj` (run `xcodegen generate`).

## Scenarios (sample data for a specific state)

The baseline is Julia's everyday data from `scripts/screenshots/seed.sql`. `scripts/screenshots/scenarios.tsv` lists named scenarios, each its own account connected to Philip and filled by `scripts/screenshots/scenarios.sql`: `empty`, `month-up`, `month-down`, `previous-month-only`, `pending`, `paid-for-others`, `shared-with-stranger`, `friend-owes-friend`, `long-names`, `large-amounts`, `multi-currency` (`capture.sh --list` describes them). Pick one per run with a `Scenario: pending` line in the PR description, `ci.sh --scenario pending <pr>` or `capture.sh --scenario pending`; the app signs in to that account in Julia's place and every file name gets the scenario (`home-pending-light.png`). Dates are relative to today, so month comparisons always use the current and previous month. A new state goes into `scenarios.sql` (a `when` branch) and `scenarios.tsv` (name and a new fixed user ID).

The same scenarios work on the shared staging project (loam-demo) for manual testing in Loam Dev and RC: `SUPABASE_DB_URL=… scripts/seed-staging.sh [--yes] <scenario>` replaces the Julia test account's Julia/Philip-only expenses with the scenario (dry run without `--yes`; refuses any project but loam-demo).

Seed data changes go in `scripts/screenshots/seed.sql`. It goes through `save_expense` like the database tests, so it follows the PR's migrations.

## Debugging a run

A failed capture uploads its `.xcresult` as an artifact. To try sample data by hand, load it into loam-demo with `scripts/seed-staging.sh` (above) instead of starting a local backend.

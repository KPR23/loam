---
name: pr-screenshots
description: Gets simulator screenshots for a Loam UI PR from CI. Use when a PR changes a screen, when asked for PR screenshots, or when adding a screen to the screenshot flow.
---

# PR screenshots

CI takes them by default (below). `scripts/screenshots/capture.sh` on a Mac is the fallback when CI can't (it loads the Mac heavily).

## Locally (macOS)

`scripts/screenshots/capture.sh [screen ...]` starts the local Supabase stack if it isn't running, loads the sample data, builds once into `build/screenshots` (later runs are incremental), and runs the same `LoamUITests` flows in light and dark on a dedicated "Loam Screenshots" simulator. PNGs land in `build/screenshots/out/<name>-light.png` and `-dark.png`. With no arguments it takes the standard set; naming screens captures just those (`--list` shows them). `--reseed` resets the database. Then `scripts/screenshots/upload.sh <pr>` puts them in the PR description like CI does (`--print` shows the markdown instead; needs a `gh` whose `pr comment` has `--attach`). Needs Xcode, Docker and the Supabase CLI.

## In CI

The **Screenshots** workflow runs on its own once for every same-repo PR that changes `Loam/`, `LoamUITests/` or `scripts/screenshots/`: when it is opened, or marked ready for review if it was opened as a draft. Later pushes don't run it, so the screenshots can trail the branch (the comment names the commit). Adding the `screenshots` label forces a run on any PR (drafts included), and while the label stays on, every push runs again; remove and re-add it for a one-off refresh. `no-screenshots` skips it. It builds the app on a macOS runner, runs the screenshot flows against a throwaway local Supabase stack (the PR's own migrations plus `scripts/screenshots/seed.sql`), and puts every screen, light and dark, in a `## Screenshots` block of the PR description between `<!-- loam-screenshots:start -->` and `<!-- loam-screenshots:end -->`. Text outside the markers is untouched; don't hand-edit inside them. A comment from the workflow hosts the images (uploaded with `gh pr comment --attach`, so no branch holds them) and is replaced on each run.

To stay fast, one test run captures both appearances (`capture` flips the simulator's appearance in place), the build is incremental from the last run's saved DerivedData, and the simulator boots while the app builds.

## Merging does not wait

The workflow is not a required check. Small PRs can merge without it, and a red Screenshots run never blocks a merge. Request screenshots when the change is visual enough that a reviewer should see it.

## What it needs

- Fork PRs are skipped. The workflow runs the PR's code, so it only runs for branches in this repo.
- No secrets: the sample users (Julia, Philip) and their passwords are fake and only exist in the runner's database.
- The backend runs on Linux and the simulator on macOS (macOS runners have no Docker), joined by a temporary Cloudflare quick tunnel. If the run fails at "Open a tunnel" or "Wait for the backend", re-run it.

## Which screens get captured

- **By default, from the changed files:** the gate maps each changed file to the screens it affects (the `SCREEN_MAP` rules in `.github/workflows/screenshots.yml`), for example `Loam/Features/Balances/` to `balances` and `Loam/Features/Profile/FriendConnectionViews` to `friends`. A changed app file no rule covers (shared code, resources, the flows themselves) adds the standard set in `StandardScreenshots.swift` (Expenses, Add expense, Balances, Activity, Profile). Changes only to screens the flows can't reach (Auth, Onboarding) skip the run. Files other tabs reuse (`HomeTheme`, `SkeletonRows`, `ProfileView`, `FriendConnectionViews`) map to the standard set. When you add a screen, add a rule for the files behind it, and when a feature file starts being used by another tab, move it to the standard set.
- **By name, overriding the mapping:** put a line in the PR description, for example `Screenshots: profile-bottom, expense-menu`. The workflow reads the first `Screenshots:` line (lowercase names, comma or space separated) and `RequestedScreenshots` runs each name. An unknown name fails the run and lists the known ones.
- **A screen that needs setup** (open sheet, pull-down search, long-press menu, scrolling): add an entry to `RequestedScreens.steps` in `LoamUITests/RequestedScreenshots.swift` in the same PR. The closure starts on the Expenses tab, does the taps and gestures the screen needs, and calls `try test.capture("name")`. `expense-menu` (long-press) and `profile-bottom` (scrolling) are examples. For a whole new flow, subclass `ScreenshotTestCase` instead.
- Each capture saves `<name>-light.png` and `<name>-dark.png` in one pass. `home`, `add-expense`, `balances`, `activity` and `profile` capture the standard screens one at a time. Screenshot classes skip themselves outside the workflow, so normal `Build & Test` runs are unaffected. New files must be added to `Loam.xcodeproj` (run `xcodegen generate`).

Seed data changes go in `scripts/screenshots/seed.sql`. It goes through `save_expense` like the database tests, so it follows the PR's migrations.

## Debugging a run

A failed capture uploads its `.xcresult` as an artifact. To try the backend locally: `supabase start`, then `scripts/screenshots/seed-backend.sh`.

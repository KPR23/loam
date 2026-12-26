# Loam

## Commits

- Run `scripts/preflight.sh` before every commit and fix what it reports. It runs the SwiftLint and string-catalog checks that fail CI, in seconds, without a build.
- One commit per concern. Split unrelated changes into separate commits, also when asked to just "commit my changes".
- Leave local agent tooling (`.mcp.json`, `.codex/`, `AGENTS.md`) out of commits unless asked for it.

- Author every commit as the repository owner (the configured git user), never as Claude.
- Don't add AI attribution to commit messages: no `Co-Authored-By:`, `Claude-Session:` or similar trailers.

## Branches

- Name every branch `kz/<short-feature-name>`, not `claude/...` or a bare description.
- Put work on such a branch and open a PR. Push to `main` only when asked to push to `main`.

## Replies

- End a task with a short report, under 600 characters: what changed, and what is left for the user to do. Skip how you investigated and what you left as it was.

## Building and testing

- Build and test with `scripts/xcb.sh build`, `scripts/xcb.sh test -only-testing:…` and, to run tests again without rebuilding, `scripts/xcb.sh retest -only-testing:…`. Don't call `xcodebuild` with your own `-derivedDataPath`: a new path means a cold build.
- Only one `xcb.sh` runs at a time on the Mac, so a call can wait for another session's build first. Start it in the background rather than under a short timeout, and don't call `xcodebuild` directly to skip the wait.
- Locally, test only what the change touches: pass `-only-testing:` with the test classes or methods that cover it, and re-run only what failed while fixing it. Leave the whole unit suite and the UI tests to CI, which runs them on every PR. Run a UI test locally only to write it or to reproduce its failure, and only that one.
- Don't create or clone simulators for a task. `xcb.sh` uses the existing one, and a test run shuts it down again if it booted it. Shut down any simulator you boot yourself once you're done with it.
- Don't pipe its output through `grep`, `tail` or `head`; it already prints only errors and the result, and a pipe hides the exit code.
- Don't write one-off build, test or screenshot runner scripts. For PR screenshots use CI (the `pr-screenshots` skill).

## Migrations

- Create migrations with `supabase migration new <name>`; never hand-write the timestamp prefix. Supabase keys migrations by that prefix alone, so two files sharing it break `db push` even when the names differ.

## Waiting

- Run anything slow (builds, tests, screenshot runs, waiting for CI) with `run_in_background` and wait to be told it ended. Don't poll with `sleep`; `.claude/hooks/block-long-sleep.py` refuses foreground sleeps of 30 s or more and sleep loops.

## Skills

- `.claude/skills/swiftui-pro` is vendored from twostraws/swiftui-agent-skill (pinned in `skills-lock.json`) with local changes: the nested `skills/` copy and `.claude-plugin/` manifest are removed, and `references/api.md` only requires the `Tab` API on iOS 18+. Re-running `npx skills add` overwrites these, so reapply them after updating.

## Simulator

- Take screenshots with `scripts/sim-shot.sh out.png [udid]`, which waits for the screen to settle. Don't chain `sleep` and `simctl io screenshot`.
- To find what is on screen or where to tap, inspect the UI elements first; screenshot to check how something looks.

## Localization

- Every user-facing string must be localizable and translated into Polish in `Loam/Resources/Localizable.xcstrings`; `scripts/check-localizations.py` fails CI otherwise. See `docs/localization.md` for the patterns.

# Loam

Instructions for any coding agent. README.md describes the app, its setup and releases. "Owner" below means the repository owner.

## Working with the owner

- The owner usually writes in Polish: answer in Polish. Code, commits and PRs are in English. Give times in Europe/Warsaw.
- End a task with a short report, under 600 characters, in two parts: "Changed" (a few bullets) and "Your move" (the owner's steps, or "Nothing needed"). Skip how you investigated and what you left as it was.
- Use the default model for routine work and the strongest one for releases, database changes, sync and balances, hard bugs, large redesigns and work across many screens (for Claude: Sonnet and Opus).

## Commits and history

- Run `scripts/preflight.sh` before every commit and fix what it reports. It runs the SwiftLint and string-catalog checks that fail CI, in seconds, without a build.
- Fix what SwiftLint finds by simplifying the code. Don't add entries to `.swiftlint-baseline.json`, which only lists violations older than their rule, and don't write `swiftlint:disable` without a reason beside it. Drop the disable comment from a function, type or file once it fits the limit.
- One commit per concern. Split unrelated changes into separate commits, also when asked to just "commit my changes".
- Fold a fix into the commit it belongs to instead of adding a fix or cleanup commit, then push with `--force-with-lease`. The owner allows this on PR branches at any time. Never force-push `main` or a release branch.
- No merge commits: rebase to sync with `main` or a release branch, and rebase-merge PRs.
- In stacked PRs, put the fix for a review comment into the PR that introduced the code.
- Author every commit as the owner, never as the agent. Cloud containers often default to the agent: set the name and noreply address that the owner's commits in `git log` use.
- Don't add AI attribution to commit messages: no `Co-Authored-By:`, session links or similar trailers.
- Leave local agent settings (`.mcp.json`, `.codex/`) out of commits unless asked for.

## Branches and PRs

- Name every branch `kz/<short-feature-name>`, also when the agent's tool suggests another prefix.
- Put work on such a branch and open a PR. Push to `main` only when asked to push to `main`.
- Push changes to the PR right away.
- Add the `full-tests` label to a PR to `main` that is large or changes behaviour: app logic, data, sync, balances, navigation or a big refactor. It runs every UI test before the merge. Wait for that run before merging: `Build & Test` can still show the earlier run's green until it ends. Leave it off ordinary small PRs (copy, colors, layout tweaks, docs).
- A UI PR includes simulator screenshots taken by CI (the `pr-screenshots` skill).
- Before a rebase or similar push on a PR whose screenshots the owner already accepted, remove the `screenshots` label.

## Review and merging

- Request a Greptile review (comment `@greptileai review`) on every PR that isn't tiny or purely visual (layout, spacing, colors, copy), not while options are still being explored. Re-request after each round of fixes until 5/5.
- Don't spend Greptile on a tiny change: have an independent reviewer (a subagent in the same thread) review it, fix its findings and treat that as the gate. After Greptile gave 5/5, a trivial change needs no new review from either: check it yourself.
- Run at most 3 Greptile rounds on a PR. If the third ends without 5/5, stop, say what is still open and ask the owner how to go on. A 4/5 or higher with only P2 or lower findings ends the review: fix them and check the fix yourself.
- If Greptile doesn't respond (for example out of credits) and CodeRabbit is rate-limited, have an independent reviewer (a separate agent run) review it, fix its findings and treat that as the gate.
- A complex PR also gets one independent review, by a reviewer that hasn't seen the implementation reasoning, when it is ready for final review. A high-risk PR gets a separate review by the strongest model.
- Merge only when CI is green, the review gate above is met and no independent review has open blockers. For a design change, also wait for the owner's OK.

## CI

- After merging an app change, watch the iOS run on `main`: unless the PR ran them all, it is the first one to run every UI test. If it fails, fix it or revert the PR before anything else merges.
- Watch your open PRs: rebase ready PRs that have conflicts, fix real failures and re-run flaky jobs without asking.
- Optimise CI for wall-clock time, not runner minutes.
- Only the owner raises a CI time limit (`timeout-minutes`). Make a slow job faster instead.
- The iOS and Lint workflows run only for PRs whose base is `main` or `release/**`, and not while the PR conflicts with its base. A PR stacked on another branch is not built or tested until it is retargeted.

## Building and testing

- Keep work off the owner's Mac. The only thing to run there is a build for the phone: `XCB_DESTINATION="id=<phone udid>" scripts/xcb.sh build`. Everything below runs in the cloud.
- Tests run in CI: push the branch and open a (draft) PR, which builds the app and runs the unit tests and one UI test. All UI tests run on `main` after the merge and on rc tags, and on a PR that has the `full-tests` label, changes `LoamUITests/` or targets a release branch. Don't run `scripts/xcb.sh test`, `scripts/run-sim.sh` or `scripts/dual-sim.sh` on the Mac unless asked to.
- Don't start Docker or `supabase start` on the Mac. The `Supabase migrations` workflow replays the migrations on a clean database and runs `supabase/tests` on every PR that touches the backend. To try an unmerged backend change in the app, put it on `loam-demo` (the `staging-backend` skill). Until then Loam Dev can look broken. Never test on `loam-prod`.
- For screenshots use CI (the `pr-screenshots` skill). Don't write one-off build, test or screenshot runner scripts.
- Only one `xcb.sh` runs at a time on the Mac, so a call can wait for another session's build first. Start it in the background rather than under a short timeout, and don't call `xcodebuild` directly to skip the wait or with your own `-derivedDataPath`: a new path means a cold build.
- Don't pipe its output through `grep`, `tail` or `head`; it already prints only errors and the result, and a pipe hides the exit code.
- Don't wait for anything with a foreground `sleep`: run the thing itself in the background.
- When asked for a local test or simulator run, pass `-only-testing:` with what the change touches, and `retest` instead of `test` when nothing changed. Don't create or clone simulators.
- Once your screenshots or tests on a local simulator are done, shut down every simulator you used (`xcrun simctl shutdown <udid>`), also one a script left running (`--keep`). A booted one holds about 4 GB of memory. Leave it on only when the owner asks for that, and don't touch one another thread is using.
- When a local simulator run was asked for, take screenshots with `scripts/sim-shot.sh out.png [udid]`, which waits for the screen to settle. Don't chain `sleep` and `simctl io screenshot`.

## Checking on the phone

- The owner checks behaviour and design on their iPhone: install the branch (for a stack, its tip) as Loam Dev and give a short list of what to check.
- A new install replaces the last one, so keep all changes still waiting for a check in one build. Otherwise some silently disappear from the phone.

## Product and design

- Every user-facing string must be localizable and translated into Polish in `Loam/Resources/Localizable.xcstrings`; `scripts/check-localizations.py` fails CI otherwise. See `docs/localization.md` for the patterns.
- A change applies to both English and Polish unless the owner asks to change the wording in one language.
- Put design work on a PR right away, as a draft while the owner is choosing, so nothing exists only as local changes. When there are several solutions to choose between, commit each one separately, with an option in Developer settings to switch between them on the phone. Once the owner picks, remove the other options and the switch before merging.
- Show design work as real changes in the app's code, with screenshots (light and dark) or a phone build, never generated images or mockups.
- For a bigger design change, look up references (Mobbin, if connected) and offer about 3 directions for the owner to choose from before shipping one.
- No header over a section whose only control has its own label, and none that repeats its first row's label. Tell separate functions apart with a larger gap instead (`FieldTileMetrics.groupSpacing`). The expense form keeps "Split" over People: it names the group of People, Paid by and the split method.
- Keep an icon 8 to 12 pt from the body-size text it belongs to, never further, measured from the glyph's visible edge. A `Label` in a List or Form needs `.labelStyle(.iconAndText)`, since the system's style reserves a wide icon column there. Beside footnote or caption text 8 pt already looks far: use `.compactIconAndText` (5 pt). Menus, swipe actions, toolbars and tabs keep the system's layout.
- Explain a field with `.fieldNote(…)`: the text sits 6 pt under its own field, in line with the field's text. A section footer under field tiles lands too far away to look connected.
- Put a `confirmationDialog` on the button or row that opens it, not on the whole screen: iOS 26 draws it as a popup that points at the view it is attached to.
- Keep Undo reachable at the bottom and don't pile elements up there.
- Apply a fix everywhere the same layout appears.

## Migrations

- Create migrations with `supabase migration new <name>`; never hand-write the timestamp prefix. Supabase keys migrations by that prefix alone, so two files sharing it break `db push` even when the names differ.

## Skills

Read the file when its topic comes up, if your agent doesn't load skills itself.

| Skill | Use it for |
|---|---|
| `.claude/skills/pr-screenshots/SKILL.md` | screenshots for a UI PR |
| `.claude/skills/release/SKILL.md` | rc tags, release branches, shipping, hotfixes |
| `.claude/skills/staging-backend/SKILL.md` | trying a backend change on `loam-demo` |
| `.claude/skills/build-variants/SKILL.md` | Loam, Loam RC and Loam Dev, TestFlight, icons |
| `.claude/skills/apple-design/SKILL.md` | design review against the HIG, only when asked |
| `.claude/skills/friction-log/SKILL.md` | logging problems, and the daily review of the log |

## Friction log

- When something blocks you, breaks, wastes time or surprises you, record it right away with the `friction-log` skill. The log is a local file, so there is nothing to commit.

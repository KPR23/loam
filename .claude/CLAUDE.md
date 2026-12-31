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

## Friction log

- When something blocks you, breaks, wastes time or surprises you, record it right away with the `friction-log` skill (`.agents/skills/friction-log/SKILL.md`). The log is a local file, so there is nothing to commit.

## Replies

- End a task with a short report, under 600 characters: what changed, and what is left for the user to do. Skip how you investigated and what you left as it was.

## Building and testing

- Keep work off the Mac. The only thing to run there is a build for the phone: `XCB_DESTINATION="id=<phone udid>" scripts/xcb.sh build`. Everything below runs in the cloud.
- Tests run in CI: push the branch and open a (draft) PR, which builds the app and runs the unit and UI tests. Don't run `scripts/xcb.sh test`, `scripts/run-sim.sh` or `scripts/dual-sim.sh` on the Mac unless asked to.
- Don't start Docker or `supabase start` on the Mac. The `Supabase migrations` workflow replays the migrations on a clean database and runs `supabase/tests` on every PR that touches the backend. To try an unmerged backend change in the app, put it on `loam-demo` (the `staging-backend` skill). Never test on `loam-prod`.
- For screenshots use CI (the `pr-screenshots` skill). Don't write one-off build, test or screenshot runner scripts.
- Only one `xcb.sh` runs at a time on the Mac, so a call can wait for another session's build first. Start it in the background rather than under a short timeout, and don't call `xcodebuild` directly to skip the wait or with your own `-derivedDataPath`: a new path means a cold build.
- Don't pipe its output through `grep`, `tail` or `head`; it already prints only errors and the result, and a pipe hides the exit code.
- When asked for a local test or simulator run, pass `-only-testing:` with what the change touches, and `retest` instead of `test` when nothing changed. Don't create or clone simulators, and shut down any you boot.

## Migrations

- Create migrations with `supabase migration new <name>`; never hand-write the timestamp prefix. Supabase keys migrations by that prefix alone, so two files sharing it break `db push` even when the names differ.

## Simulator

- When a local simulator run was asked for, take screenshots with `scripts/sim-shot.sh out.png [udid]`, which waits for the screen to settle. Don't chain `sleep` and `simctl io screenshot`.

## Localization

- Every user-facing string must be localizable and translated into Polish in `Loam/Resources/Localizable.xcstrings`; `scripts/check-localizations.py` fails CI otherwise. See `docs/localization.md` for the patterns.

## Design

- Show every design proposal, variant or inspiration as a change in the app's code, with screenshots from the simulator. Don't draw mockups or generate images: they don't match what ships.
- No header over a section whose only control has its own label, and none that repeats its first row's label. Tell separate functions apart with a larger gap instead (`FieldTileMetrics.groupSpacing`). The expense form keeps "Split" over People: it names the group of People, Paid by and the split method.
- Keep an icon 8 to 12 pt from the body-size text it belongs to, never further, measured from the glyph's visible edge. A `Label` in a List or Form needs `.labelStyle(.iconAndText)`, since the system's style reserves a wide icon column there. Beside footnote or caption text 8 pt already looks far: use `.compactIconAndText` (5 pt). Menus, swipe actions, toolbars and tabs keep the system's layout.
- Explain a field with `.fieldNote(…)`: the text sits 6 pt under its own field, in line with the field's text. A section footer under field tiles lands too far away to look connected.
- Put a `confirmationDialog` on the button or row that opens it, not on the whole screen: iOS 26 draws it as a popup that points at the view it is attached to.

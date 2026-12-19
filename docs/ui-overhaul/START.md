# Loam handoff

Continue on `kz/ui-overhaul` in [this worktree](/Users/kacperzabludowski/.codex/worktrees/loam-swipe/loam), based on the fetched default `origin/main` at `40fb2dc`. The directory still says loam-swipe. Leave the original checkout and its unrelated edits alone. Always use `kz/{feature}` for new branches. Label any requested PR Codex. No push or PR requested.

## Instructions for the next model

Use GPT-6.2 Sol with low or medium reasoning if available. The user wants to conserve weekly usage. Read [PLAN.md](PLAN.md) and only the relevant part of [DESIGN.md](DESIGN.md). Follow new feedback first. Otherwise start with the first open item when asked to resume. Make one small change, verify it, update the plan and report briefly. Avoid large dumps, repeated builds, broad research and extra agents unless requested.

Open [Loam.xcodeproj](../../Loam.xcodeproj), scheme Loam. Review [16 actual Simulator captures](/Users/kacperzabludowski/.codex/visualizations/2026/12/13/01a270ca-6e2b-7611-9093-c9b35196d1d1/LoamApplication/index.html) and [five icon ideas](/Users/kacperzabludowski/.codex/visualizations/2026/12/13/01a270ca-6e2b-7611-9093-c9b35196d1d1/LoamIcons/index.html) as needed. These are local files outside Git. The earlier prototype lives in the sibling LoamSwipe folder. Offline demo names appear as Partner.

## Focused checks

Run `git status -sb` and `git diff --check`. The dedicated Loam UI Review simulator and cached build are machine-specific. Substitute the relevant test class or method. Demo UI tests reset data, so keep them off personal simulators.

```sh
xcodebuild -project Loam.xcodeproj -scheme Loam -configuration Debug \
  -destination 'id=C9F6B4F5-86FC-49B8-8946-63D9A8953DC0' \
  -derivedDataPath /private/tmp/LoamSwipeApp -disableAutomaticPackageResolution \
  -skipPackageUpdates CODE_SIGNING_ALLOWED=NO SWIFT_EMIT_LOC_STRINGS=YES \
  test -parallel-testing-enabled NO -only-testing:LoamTests/ExpenseSummaryTests \
  > /private/tmp/loam-focused.log 2>&1
tail -10 /private/tmp/loam-focused.log
python3 scripts/check-localizations.py --stringsdata /private/tmp/LoamSwipeApp
```

574 unit tests passed, one unsigned Keychain test skipped. Seven existing demo UI tests passed on an earlier iteration. The spending view test, revised quick entry and a separate item editor walkthrough passed in later runs. Polish localization passed with unused-key warnings. No full rerun after the final sheet fix. Temporary screenshot harnesses were removed. The local demo fixture /private/tmp/loamFixture.py is disposable.

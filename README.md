# Loam

Native iOS expense tracker for personal spending and pairwise shared balances. Spending answers **how much I spent this month**; balances answer **who owes whom**.

## Stack

- SwiftUI, iOS 17+
- Supabase (Postgres + Auth + Realtime + RLS)
- Sign in with Apple
- RevenueCat (StoreKit purchases, paywall, Customer Center)

## Phase status

**Phase 0** — project, schema+RLS, Apple auth / demo, empty Home  
**Phase 1 (done)** — personal expense CRUD, month sum, Supabase sync when secrets are set (local fallback otherwise)

- Xcode project + folder architecture
- `Money` as `Int` minor units
- Supabase SQL schema + RLS (incl. empty `recurring_*`)
- Sign in with Apple (+ demo mode when Supabase is not configured)
- Home led by personal month total + expense list
- `SupabaseExpenseRepository` when configured; `LocalExpenseRepository` demo fallback
- Backend URL + anon key in committed `Loam/Config/Config.xcconfig` (shipped via Info.plist)

## Setup

### 1. Generate / open the Xcode project

```bash
xcodegen generate
open Loam.xcodeproj
```

The Development Team is configured in `project.yml`. Enable **Sign in with Apple** capability (the entitlement is already present).

### 2. Supabase

1. Create a project at [supabase.com](https://supabase.com)
2. Apply the complete, ordered `supabase/migrations/` chain (for example, `supabase link`, then `supabase db push --remote`). Do not run only the initial migration: connections, approvals, and repayments are introduced by later migrations.
3. Auth → Providers → enable **Apple** (Services ID, key, etc.)
4. Put the project URL + **anon / publishable** key in `Loam/Config/Config.xcconfig`

Without a real anon key, the app runs in **demo mode** (Continue without account).

The App Store app has a demo too: **Try without an account** on the sign-in screen opens a month of sample data (`DemoAccount`) with a short tour (`DemoTour`). Loam Pro is unlocked there and marked PRO. It runs on the same on-device storage, never reaches the backend, and is removed when the person leaves, signs in or reopens Loam.

### 3. Environment configuration

Use the environment-specific files:

- `Loam/Config/Staging.xcconfig` for Debug and TestFlight.
- `Loam/Config/Production.xcconfig` for App Store distribution.
- `Loam/Config/Features.xcconfig`, included by both, for the features that aren't released yet.

The staging and production files each contain the corresponding project's URL and publishable key:

```
SUPABASE_URL = https:/$()/abcdxyz.supabase.co
SUPABASE_ANON_KEY = eyJhbGciOi...   # or sb_publishable_…
```

**xcconfig gotcha:** `//` starts a comment, so never write `https://…` literally — use `https:/$()/…`.

Use the anon / publishable key only. Never commit `service_role` / `sb_secret_…` (RLS protects data; the anon key is meant to live in the client).

`Debug.xcconfig` and `TestFlight` deliberately use the staging Supabase project. `Release.xcconfig` and the `Production` configuration use the production project. The staging and production URLs and publishable keys are kept in the committed `Staging.xcconfig` and `Production.xcconfig` files; never put a service-role or secret key there.

### Real test-account switching (non-production only)

The debug account switcher uses real Supabase Auth users and real RLS-protected rows. It never routes test-persona expenses, households, proposals, or balances through `UserDefaults`. Each persona has a separate Supabase auth storage key, which is equivalent to keeping Julia, Philip, and the main account signed in on separate devices.

Keep this away from production with a separate Supabase project:

1. Create a dedicated staging/test Supabase project and apply the same ordered migrations.
2. Create confirmed email/password users for Julia and Philip in that project's Auth dashboard. Never create these users in production.
3. Add accepted `user_connection` rows between the identities that should split expenses. `ensure_split_household` rejects unknown or unconnected UUIDs.
4. Copy `Loam/Config/Secrets.example.xcconfig` to gitignored `Loam/Config/Secrets.xcconfig`, then put the local persona credentials there (it also holds the RevenueCat Test Store key, see Loam Pro below):

   ```text
   LOAM_TEST_JULIA_USER_ID=<Julia auth.users UUID>
   LOAM_TEST_JULIA_EMAIL=<Julia email>
   LOAM_TEST_JULIA_PASSWORD=<Julia password>
   LOAM_TEST_PHILIP_USER_ID=<Philip auth.users UUID>
   LOAM_TEST_PHILIP_EMAIL=<Philip email>
   LOAM_TEST_PHILIP_PASSWORD=<Philip password>
   ```

`Debug.xcconfig` contains the non-secret project allowlist. The switcher is hidden unless all of the following are true: the app is compiled with `DEBUG`, `LOAM_ENVIRONMENT` is exactly `testing`, the active Supabase URL exactly matches `LOAM_TEST_SUPABASE_URL`, and the persona has a complete ID/email/password configuration. `Release.xcconfig` does not include local secrets, and Release builds compile the test-account code out.

Only publishable keys belong in the app. Use a secret/service-role key only in a trusted provisioning script or the Supabase dashboard; never add it to an Xcode setting, plist, scheme, or repository.

### 4. Loam Pro (RevenueCat)

Apple processes payments; RevenueCat validates receipts and owns the `loam_pro` entitlement. Loam Free covers unlimited personal and shared expenses with notes, one person (with or without an account), two repeating expenses and AI receipt scanning on three expenses a month. Pro unlocks more people, unlimited repeating expenses, custom categories, every app icon right away and five scans a day. Only the person creating an invite needs Pro: redeeming a code is always free. The numbers are in `FreePlan.swift`, and the database enforces them too.

- `REVENUECAT_API_KEY`: Debug uses the RevenueCat Test Store key (`test_…`), which goes in gitignored `Secrets.xcconfig`, never a committed file. `Production.xcconfig` needs the public Apple key (`appl_…`). `Staging.xcconfig` (TestFlight) leaves it empty: TestFlight is its own app (`app.loam.Loam.rc`), so it needs its own RevenueCat app and products before it can sell anything. The SDK crashes Release builds that use a `test_` key. With no key, purchases are off and everyone stays on Free.
- Dashboard: products `monthly` and `yearly` (the first-year pay-up-front introductory offer is set in App Store Connect; the paywall also shows free trials), both attached to `loam_pro`, in the current offering as the monthly and annual packages. Pro is subscription-only, with no lifetime purchase; the paywall skips any one-time package. Customer Center is designed there too; the paywall is built in `ProPaywall.swift` and reads prices and trials from the offering.
- Group purchases: the paywall's people stepper shows only when the build uses Xcode 27.3 or later, the iPhone runs iOS 27.3 or later and the plan allows multiseat purchases in App Store Connect (the sandbox always does). The RevenueCat Test Store never sells seats, so Loam Dev can't show it. Each person who accepts Apple's invitation gets `loam_pro` on their own.
- Backend: the app logs customers in with the lowercase Supabase user ID. `create_connection_invitation` checks `private.pro_entitlement`, which the `revenuecat-webhook` and `sync-pro-entitlement` functions fill from RevenueCat's REST API. Set the GitHub secrets `REVENUECAT_SECRET_API_KEY` (a v1 secret key) and `REVENUECAT_WEBHOOK_AUTH`. Point the RevenueCat webhook at `<project>/functions/v1/revenuecat-webhook` and set its Authorization header to the exact `REVENUECAT_WEBHOOK_AUTH` value. Test Store purchases grant Pro only where the GitHub environment variable `REVENUECAT_ALLOW_TEST_STORE` is `true` (staging only); production ignores them, while sandbox (TestFlight) purchases count everywhere.

### 5. Xcode Cloud / TestFlight

The shared `Loam` scheme archives with the `Production` configuration. The `Loam-TestFlight` scheme archives with the `TestFlight` configuration, so TestFlight builds use staging while App Store distribution builds use production.

Each build type is its own app, so all three install side by side on one iPhone and keep their own sign-in. The xcconfig files set the bundle ID, name and icon:

| Build | Configuration | Bundle ID | Name | Icon |
| --- | --- | --- | --- | --- |
| App Store | `Production`, `Release` | `app.loam.Loam` | Loam | `AppIcon` |
| TestFlight | `TestFlight` | `app.loam.Loam.rc` | Loam RC | `AppIcon-RC` (orange) |
| Xcode | `Debug` | `app.loam.Loam.dev` | Loam Dev | `AppIcon-Dev` (blue) |

Each needs its own App ID with Sign in with Apple (grouped with `app.loam.Loam`) and Push Notifications, and TestFlight needs its own App Store Connect app, Loam RC, which the Release candidate workflow uploads to. Loam RC has the same features as the App Store app: `Loam/Config/Features.xcconfig` sets them for both. Only Loam Dev has the unreleased ones, for now Ask Loam and the `LoamMessages` iMessage extension, whose App ID is the app's plus `.messages` (`app.loam.Loam.dev.messages` and so on): explicit, with no capabilities, and it ships inside the app's own App Store Connect record. The staging Supabase project's Apple provider must list `app.loam.Loam.rc` and `app.loam.Loam.dev` as client IDs. Shortcuts and Siri actions belong to one app, so a shortcut made with one build doesn't run another. `.claude/skills/build-variants/SKILL.md` has the full setup (App IDs, the Loam RC record, Xcode Cloud, staging secrets and variables) and a checklist to verify it.

Database migrations and edge functions are deployed by `.github/workflows/supabase.yml`: pushes to `main` that touch the backend deploy staging, and every push to a `release/**` branch deploys production. A secret change alone deploys nothing, so after rotating one, run the workflow manually (Actions, Supabase migrations, Run workflow) on `main` or the release branch. Each GitHub environment (`staging`, `production`) needs:

- the `SUPABASE_PROJECT_REF` variable, naming its Supabase project
- in `staging` only, the `ANALYTICS_ENABLED` variable set to `false`, because only App Store builds send analytics; `production` then needs the PostHog secrets and staging doesn't
- its DB password secret (`SUPABASE_STAGING_DB_PASSWORD` or `SUPABASE_PRODUCTION_DB_PASSWORD`) and the function secrets the deploy job validates
- `SUPABASE_ACCESS_TOKEN`, which can live at the repository level

Every function under `supabase/functions` deploys automatically, so a new function needs no workflow change.

Xcode Cloud sets the build number, so `CURRENT_PROJECT_VERSION` in `project.yml` only applies to local builds. `MARKETING_VERSION` must match the version in App Store Connect.

Xcode Cloud workflows are configured in App Store Connect, not in this repo. Both live under the **Loam** product (the App Store app, `app.loam.Loam`); Xcode Cloud allows one product per repository, so Loam RC has none. Keep them matching the table below:

- **Release candidate**: starts on tags matching `rc/*`, archives the `Loam-TestFlight` scheme, Deployment Preparation **None** and no TestFlight post-action. Xcode Cloud can only publish to the Loam app, so `ci_scripts/upload-rc-archive.sh` exports the `app.loam.Loam.rc` archive and uploads it to Loam RC's TestFlight (internal testing only) itself.
- **Production**: starts on branches matching `release/*`, archives the `Loam` scheme and publishes it as usual.

After each archive, `ci_scripts/ci_post_xcodebuild.sh` first uploads the dSYMs to Sentry, then calls `upload-rc-archive.sh`, which does nothing unless the archive's bundle ID is exactly `app.loam.Loam.rc`, so production archives are never uploaded from there. Secret environment variables:

| Variable | Workflows | Value |
| --- | --- | --- |
| `SENTRY_AUTH_TOKEN` | both | Sentry organization token. Without it the archive fails rather than shipping a build Sentry can't symbolicate. |
| `ASC_KEY_ID` | Release candidate | Key ID of an App Store Connect team API key with the **Admin** role (needed to create distribution signing assets). |
| `ASC_ISSUER_ID` | Release candidate | The team's API issuer ID. |
| `ASC_PRIVATE_KEY_B64` | Release candidate | `base64 -i AuthKey_<id>.p8 \| tr -d '\n'` of that key. |

Without the three `ASC_*` variables the Release candidate archive fails instead of silently not uploading. If Xcode Cloud is down, `scripts/rc-testflight.sh [ref]` builds Loam RC on a Mac and uploads it with the `asc` CLI. Debug builds don't report to Sentry.

### 6. Releasing

`main` is the trunk. Every release is a short-lived branch, and tags mark what shipped. `scripts/release.sh` runs each step.

| Ref | Deploys |
|---|---|
| push to `main` | staging migrations and functions, the support site |
| tag `rc/x.y.z-N` | Xcode Cloud archives `Loam-TestFlight` (staging) for internal TestFlight |
| push to `release/x.y.z` | production migrations and functions, then Xcode Cloud archives `Loam` (production) for the App Store |
| tag `vx.y.z` | a GitHub release with generated notes; marks the build Apple approved |

1. `main` carries a provisional version in `MARKETING_VERSION` (the next minor), so dev and rc builds always have one. The final version is chosen at `cut`.
2. `scripts/release.sh rc` tags the next `rc/x.y.z-N` on `origin/main`. Repeat until the TestFlight build is ready.
3. `scripts/release.sh cut` pushes `release/x.y.z` from the latest `rc/x.y.z-N` tag, so the App Store build is exactly the commit you tested (it refuses if no rc exists). To release `main` as a patch or major instead, run `cut patch` or `cut major`: the version is counted from the newest `vx.y.z` tag (`cut patch` after v1.2.0 gives 1.2.1), and the release branch is the tested rc commit plus one commit setting that version. The push deploys production. Create the version in App Store Connect, and `cut` opens a PR setting `main` to the next provisional minor if it doesn't already carry it. Wait for the deploy and the Xcode Cloud build, then submit that build for review.
4. If Apple rejects it, merge the fix into `main` first, then `scripts/release.sh pick <commit>` cherry-picks it onto the release branch for a new build. Fixes never land on the release branch alone, so it never merges back.
5. Once approved, `scripts/release.sh ship [x.y.z]` (the newest release branch unless you name one) tags `vx.y.z`, publishes the GitHub release and deletes the branch.

`scripts/release.sh rc release/x.y.z` tags an rc on a release branch, so a patch can go to TestFlight without moving `main`'s version. `ship` shows what it will tag and delete and asks before doing it.

Patch releases of only some commits (1.1.1 on top of 1.1.0 while `main` keeps unreleased work for 1.2; to release all of `main` as a patch, use `cut patch`): `scripts/release.sh hotfix [ref]` opens `patch/x.y.(z+1)` from the latest `vx.y.z` tag (or `hotfix 1.1` for the newest 1.1.* tag) with the version set. Nothing deploys and `main` is untouched. Land each fix on `main` first, then `pick <commit>` it onto the patch branch (as often as needed), `rc patch/x.y.z` for TestFlight, and `cut x.y.z` to promote the latest rc to `release/x.y.z` (production deploy) and delete the patch branch. Submit, then `ship`, which also marks the GitHub release Latest only if it is the highest version.

Every push to a release branch migrates production at once. GitHub only offers required reviewers on environments with a paid plan for private repos, so there is no approval gate: push to release branches through the script. Production migrates before Apple approves the build, while the App Store version still runs against it, so migrations must be backward compatible. Add columns, tables and functions in one release and remove the old ones in a later release.

Once a month, check dependencies Dependabot doesn't cover (it only updates GitHub Actions): the Swift packages in `Loam.xcodeproj` (`Package.resolved`), the `npm:` imports in `supabase/functions`, and the Deno and `cloudflared` versions pinned in `.github/workflows`. Update them in a PR to `main`, not on a release branch.

`main` accepts changes through pull requests that pass `verify-database`, `test-functions`, `Build & Test`, `swiftlint` and `localizations`. Merges rebase or squash, so history stays linear, and merged branches are deleted. Release branches reject force pushes.

**Export compliance:** `Info.plist` sets `ITSAppUsesNonExemptEncryption = false` (HTTPS/Supabase only — no custom crypto). That skips the manual “App Encryption Documentation” step in App Store Connect and prevents TestFlight post-actions from hanging while waiting for compliance.

Info.plist keys (via build settings from xcconfig):

- `POSTHOG_PROJECT_TOKEN`
- `POSTHOG_HOST`
- `REVENUECAT_API_KEY`
- `SENTRY_DSN`
- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`

Only `Production.xcconfig` sets the PostHog keys, so Debug and TestFlight builds send no analytics and the PostHog project (216307) holds App Store users only. The `POSTHOG_PROJECT_ID` secret in the `production` environment must name that project, or account deletion erases nothing.


### Push notifications

Every unread Activity event is pushed to the recipient's devices by the `send-push` edge function. A trigger on `activity_event` calls it through `pg_net`; it applies the recipient's per-category switches, sends through APNs and removes tokens APNs reports dead. Pushes stay off until the environment has these (GitHub secrets, plus the optional `APNS_BUNDLE_ID` and `APNS_SANDBOX_BUNDLE_ID` variables, default `app.loam.Loam`; staging sets them to `app.loam.Loam.rc` and `app.loam.Loam.dev`):

| Secret | Value |
| --- | --- |
| `PUSH_NOTIFICATION_KEY` | Random string of 32+ characters shared by the trigger and the function |
| `APNS_KEY_P8` | Contents of the APNs auth key (`.p8`) from the Apple developer account |
| `APNS_KEY_ID` / `APNS_TEAM_ID` | That key's ID and the team ID |

The deploy installs them as function secrets and stores the key in Vault with `configure_push_notifications`. The App ID needs the Push Notifications capability; Debug builds register sandbox tokens and TestFlight/App Store builds production ones, so sandbox tokens are sent to `APNS_SANDBOX_BUNDLE_ID` (the Debug app) and production tokens to `APNS_BUNDLE_ID`.

### Receipt scanning

The `scan-receipt` edge function needs a `GEMINI_API_KEY`. Set it as a secret on the GitHub environment, or directly on the Supabase project; without it every scan fails and the deploy logs a warning. `GEMINI_MODEL` and `GEMINI_FALLBACK_MODEL` optionally override the models and are set on the Supabase project.

## Architecture

```
Loam/
├─ Core/       Money, Category, Formatters, Recurring
├─ Data/       Models, ExpenseStore, LocalExpenseRepository, Supabase client
├─ Domain/     SplitCalculator
├─ Features/   Auth, Home, AddExpense, Balances, Root (+ Profile)
└─ System/     Auth, Notifications, Security, Siri, Subscriptions, Telemetry, Toasts
```

### Repository layout

Everything else at the root either has to live there or is a top-level area of its own:

```
Loam/, LoamTests/, LoamUITests/   App, unit test and UI test targets
Loam.xcodeproj/   Generated by XcodeGen from project.yml, committed because Xcode Cloud builds it as is
project.yml       XcodeGen spec (XcodeGen reads it from the root)
ci_scripts/       Xcode Cloud hooks (Xcode Cloud only looks next to the project)
.github/          GitHub Actions workflows and Dependabot
.swiftlint.yml    SwiftLint config (found from the root by default)
.greptile/        Greptile review config
AGENTS.md         Instructions for coding agents
.claude/          Claude Code entry point (imports AGENTS.md), skills and hooks
.agents/          Link to .claude/skills, for agents that look for skills here
Design/           App icon exports, brand marks, the unused receipt mascot icons, App Store screenshots and the scripts that compose them
docs/             Runbooks and reference notes
scripts/          Local tooling: simulators, release, screenshots, localization check
site/             Public website (privacy, terms, support), deployed to GitHub Pages by deploy-site.yml
supabase/         SQL migrations, edge functions, database tests and local config
```

## Product rule

Home must read as a tracker:

1. You spent X this month  
2. of which Y is your share of shared expenses  
3. balances are independent pairwise debts; repayments never change spending

## Next

**Phase 2** — connections, split approvals, balances, and repayment history.

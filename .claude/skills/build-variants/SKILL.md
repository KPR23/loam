---
name: build-variants
description: Use when adding or changing a build variant, bundle ID, app icon or display name, setting up TestFlight/Loam RC (App IDs, App Store Connect, Xcode Cloud), configuring staging Apple sign-in or push, debugging why an rc/* build never reaches Loam RC's TestFlight, or debugging why the Dev, RC and App Store apps collide or fail to sign in, push or delete accounts. Covers Loam's three side-by-side iOS apps and how to verify them.
---

# Build variants

README.md → "Xcode Cloud / TestFlight" and "Push notifications" are the source of truth; read them if anything here looks out of date.

Each build type is its own app, so all three install side by side on one iPhone and keep their own sign-in and push token.

| Build | Configuration | Scheme | Bundle ID | Name | Icon | Backend |
|---|---|---|---|---|---|---|
| App Store | `Production` (archive), `Release` | `Loam` | `app.loam.Loam` | Loam | `AppIcon` | production |
| TestFlight | `TestFlight` | `Loam-TestFlight` (archive) | `app.loam.Loam.rc` | Loam RC | `AppIcon-RC` (orange) | staging |
| Xcode | `Debug` | `Loam` (run) | `app.loam.Loam.dev` | Loam Dev | `AppIcon-Dev` (blue) | staging |

Debug builds register **sandbox** APNs tokens (`PushEnvironment.current` in `Loam/Data/NotificationRepository.swift` keys off `#if DEBUG`); TestFlight and App Store builds register **production** tokens. Only App Store builds send analytics (only `Production.xcconfig` sets the PostHog keys).

## iMessage extension

`LoamMessages` is embedded in Loam Dev only for now (see below) as `$(LOAM_BUNDLE_ID).messages`, with an iMessage icon set per variant in `LoamMessages/Assets.xcassets`, named like the app's icon. It reads the app's sign-in from the keychain group `$(AppIdentifierPrefix)$(LOAM_BUNDLE_ID).shared`, listed in both entitlements after each target's own group (`Loam/Data/SharedAuthStorage.swift`). Automatic signing registers the `.messages` App IDs and keychain sharing needs no capability on them.

## Unreleased features

Ask Loam and the iMessage app are in Loam Dev only. Loam RC mirrors production, so it always has the same features as the App Store build: `Production.xcconfig` and `Staging.xcconfig` both include `Loam/Config/Features.xcconfig`, which decides, and `Debug.xcconfig` turns everything on again. Never set a feature in `Staging.xcconfig` alone. App Review forbids hidden or dormant features (guideline 2.5.19), so these builds don't contain unreleased ones, instead of hiding them behind a runtime or remote switch:

- **Ask Loam:** its code sits inside `#if ASK_LOAM`. `LOAM_FEATURES` holds the conditions a build compiles with: empty in `Features.xcconfig`, `ASK_LOAM` in `Debug.xcconfig`. New code, What's New entries and Siri, Shortcuts or Spotlight entry points for Ask Loam go inside the same `#if`.
- **iMessage app:** `EXCLUDED_SOURCE_FILE_NAMES = LoamMessages.appex` keeps the extension from being embedded. The target still builds, so its App ID is still needed.

`ci_scripts/check-archive-features.sh` fails an Xcode Cloud archive of the App Store app or Loam RC that contains either while `Features.xcconfig` leaves it out.

To release one, add `ASK_LOAM` or delete the exclusion line in `Features.xcconfig`, test it in Loam RC, announce it in What's New, and describe it in App Store Connect's review notes for that version.

## Which build is installed

`scripts/build-stamp.sh` runs as the "Stamp build info" build phase and writes branch, short commit (`*` = uncommitted changes), checkout folder and build time into the Info.plist of Dev and RC builds (`LoamBuild*` keys); App Store builds are skipped. The line shows at the bottom of Profile. Local Debug builds also get a unique `CFBundleVersion` (`<CURRENT_PROJECT_VERSION>.<unix time>`) and a line in `~/Library/Logs/Loam/builds.tsv`, so `scripts/which-build.sh` can name the build on every booted simulator and connected iPhone (`--log N` lists recent builds).

## Where each value is set

- `Loam/Config/Production.xcconfig` sets `LOAM_BUNDLE_ID`, `LOAM_APP_ICON`, `APP_DISPLAY_NAME`, `LOAM_SIRI_NAME`, `LOAM_SIRI_PRONUNCIATION` for the App Store app. `Release.xcconfig` includes it.
- `Loam/Config/Staging.xcconfig` sets them for TestFlight. `Debug.xcconfig` includes Staging, then overrides them for Loam Dev.
- `project.yml` maps configurations to files (`configFiles`) and sets `PRODUCT_BUNDLE_IDENTIFIER: $(LOAM_BUNDLE_ID)` and `ASSETCATALOG_COMPILER_APPICON_NAME: $(LOAM_APP_ICON)` on the `Loam` target. The `Loam` scheme runs `Debug` and archives `Production`; `Loam-TestFlight` archives `TestFlight`.
- `Loam/Info.plist` reads `$(APP_DISPLAY_NAME)` for `CFBundleDisplayName` and `$(LOAM_SIRI_NAME)` / `$(LOAM_SIRI_PRONUNCIATION)` for the Siri app name. Shortcuts belong to one app, so a shortcut made in one build doesn't run another.
- Icons are Icon Composer bundles in `Loam/Resources/`: `AppIcon.icon`, `AppIcon-RC.icon`, `AppIcon-Dev.icon`. They share `Assets/final.svg`, the two dot arcs. `AppIcon` is cream and ink, `AppIcon-RC` and `AppIcon-Dev` draw the same dots in cream on an orange or blue blueprint PNG layer made by `python3 Design/brand/blueprint.py`, hidden in the tinted appearance.
- `scripts/run-sim.sh` and `scripts/dual-sim.sh` launch `app.loam.Loam.dev`. The unit and UI test targets keep their own fixed bundle IDs.

## Changing an icon or adding a variant

- **Icon:** edit the `.icon` bundle in Icon Composer (or the `fill` color in its `icon.json`). A new icon name must be added to `Loam/Resources/`, referenced in the xcconfig's `LOAM_APP_ICON`, and present in `Loam.xcodeproj` (run `xcodegen generate`; the `.icon` files are in the target's Resources phase).
- **Icon people can pick (Settings > App icon):** add its colors to `Design/brand/app-icons.py` and run it, add a case to `Loam/Core/AppIcon.swift`, and list it in `LOAM_ALTERNATE_APP_ICONS` in `Debug`, `Staging` and `Production.xcconfig`. Every build carries all of them, so the Dev and RC blueprints are pickable in the App Store app. Rerun the script after changing `AppIcon.icon` or a blueprint.
- **Name or bundle ID:** change the xcconfig only, never `project.yml` or the pbxproj directly. A new bundle ID also needs every external step below, plus `scripts/run-sim.sh` / `dual-sim.sh` if it is the Debug one.
- **New variant:** add a configuration under `configs` and `configFiles` in `project.yml`, an xcconfig that sets all five variant values (include Staging or Production for the backend), a scheme if Xcode Cloud should archive it, and an icon. Then do the external setup.

## External setup (not in the repo)

**Apple Developer → Identifiers.** One explicit App ID per bundle ID (`app.loam.Loam`, `app.loam.Loam.rc`, `app.loam.Loam.dev`), each with:
- Push Notifications.
- Sign in with Apple, with `.rc` and `.dev` set to "Group with an existing primary App ID" → `app.loam.Loam`, so a user's Apple ID maps to the same account across apps.

- One more explicit App ID per extension: `app.loam.Loam.messages`, `app.loam.Loam.rc.messages`, `app.loam.Loam.dev.messages`. No capabilities: the keychain group in its entitlements is covered by the team prefix, and there is no App Group. Automatic signing registers a missing one on the first Xcode build, but the Xcode Cloud and `upload-rc-archive.sh` signing can't be counted on to, so register them in the portal before the first rc tag. The extension needs no App Store Connect record.

**App Store Connect.** A separate app record, **Loam RC**, for `app.loam.Loam.rc`. TestFlight builds upload there, not to the Loam record.

**Xcode Cloud** (configured in App Store Connect). Xcode Cloud allows one product per repository, so both workflows live under the **Loam** product (`app.loam.Loam`, ASC app 6809904711) and Loam RC (ASC app 6835553681) has no product.
- **Release candidate**: start condition tags `rc/*`, scheme `Loam-TestFlight` (archives `TestFlight`), Deployment Preparation **None**, no TestFlight post-action. Xcode Cloud can't publish to Loam RC, so `ci_scripts/upload-rc-archive.sh` (run from `ci_post_xcodebuild.sh` after the Sentry upload) exports the archive and uploads it to Loam RC's internal TestFlight with an App Store Connect API key. It skips any archive whose bundle ID isn't exactly `app.loam.Loam.rc`, so production is never uploaded from there.
- **Production**: branches `release/*`, scheme `Loam`, archive `Production`, published by Xcode Cloud.
- Secret env vars: `SENTRY_AUTH_TOKEN` on both. On Release candidate also `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_B64` (`base64 -i AuthKey_<id>.p8 | tr -d '\n'`) of a team API key with the **Admin** role; lower roles can't create the distribution signing assets. Missing ones fail the archive.
- Fallback without Xcode Cloud: `scripts/rc-testflight.sh [ref]` builds Loam RC locally and uploads it with the `asc` CLI. It refuses a ref whose `Staging.xcconfig` doesn't set `LOAM_BUNDLE_ID = app.loam.Loam.rc`.

**RevenueCat.** `Staging.xcconfig` leaves `REVENUECAT_API_KEY` empty, so TestFlight has no purchases. The App Store app's key can't sell from `.rc`; to test purchases on TestFlight, add an `app.loam.Loam.rc` app in RevenueCat and put its `appl_…` key there.

## Staging backend for two bundle IDs

The `staging` Supabase project serves both Loam RC and Loam Dev.

**GitHub `staging` environment** (read by the `deploy` job in `.github/workflows/supabase.yml`):
- Secrets `APPLE_CLIENT_ID` = `app.loam.Loam.rc` and `APPLE_CLIENT_SECRET`, a JWT signed for `.rc`: `node scripts/apple-client-secret.mjs "$key" app.loam.Loam.rc | gh secret set APPLE_CLIENT_SECRET --env staging`. The script defaults to `app.loam.Loam` (production). Renewal and expiry: `docs/account-deletion-runbook.md` → "Renewing the Apple client secret".
- **Variables** (not secrets; the workflow reads `vars.*`): `APNS_BUNDLE_ID` = `app.loam.Loam.rc`, `APNS_SANDBOX_BUNDLE_ID` = `app.loam.Loam.dev`. Unset, both fall back to `app.loam.Loam`, which is right for production only.

Because the client secret is for `.rc`, deleting an Apple-linked account from a Loam Dev build on staging is refused at the confirmation step, before anything is deleted. Test account deletion on TestFlight.

**Supabase staging → Authentication → Providers → Apple → Client IDs:** `app.loam.Loam.rc,app.loam.Loam.dev`. Native sign-in checks the ID token's audience against this list, so a missing ID fails sign-in for that app only.

**How `send-push` picks a topic.** `supabase/functions/send-push/index.ts` builds the config with `topic = APNS_BUNDLE_ID` and reads `APNS_SANDBOX_BUNDLE_ID`. `configForDevice` in `supabase/functions/_shared/apns.ts` uses the sandbox topic for devices registered as `sandbox` (Debug builds) when it is set, otherwise `APNS_BUNDLE_ID`. Sandbox tokens go to `api.sandbox.push.apple.com`, production tokens to `api.push.apple.com`. A wrong topic gets `DeviceTokenNotForTopic`, which the function treats as dead and deletes a valid token, so a misconfigured variable silently unregisters devices. Tests: `deno test supabase/functions/send-push`.

## Verification checklist

- `gh variable list --env staging` shows `APNS_BUNDLE_ID app.loam.Loam.rc` and `APNS_SANDBOX_BUNDLE_ID app.loam.Loam.dev` (plus `SUPABASE_PROJECT_REF`, `ANALYTICS_ENABLED=false`).
- `gh secret list --env staging` lists `APPLE_CLIENT_ID` and `APPLE_CLIENT_SECRET`. The latest `Supabase migrations` run on `main` passed the client secret expiry check.
- Build settings per configuration:
  `for c in Debug TestFlight Production; do xcodebuild -scheme Loam -configuration $c -showBuildSettings 2>/dev/null | grep -E ' (PRODUCT_BUNDLE_IDENTIFIER|LOAM_APP_ICON|APP_DISPLAY_NAME) ='; done`
- After `scripts/run-sim.sh`: `plutil -p "$(xcrun simctl get_app_container booted app.loam.Loam.dev)/Info.plist" | grep -E 'CFBundleIdentifier|CFBundleDisplayName|CFBundleIconName|LOAM_ENVIRONMENT'` shows `.dev`, `Loam Dev`, `AppIcon-Dev`, `testing`. The home screen shows the blue icon.
- Loam RC from TestFlight: orange icon, named Loam RC, installs beside Loam; Sign in with Apple works; a push arrives (proves `APNS_BUNDLE_ID`).
- Loam Dev on a device: Sign in with Apple works and a push arrives (proves the Client IDs list and `APNS_SANDBOX_BUNDLE_ID`).
- `asc bundle-ids list --output table` (needs the `ASC_*` variables) lists the three `.messages` App IDs next to the app ones.
- Apple Developer: all three App IDs have Push and Sign in with Apple, `.rc` and `.dev` grouped under `app.loam.Loam`. App Store Connect has the Loam RC record and the latest `rc/*` build lands there.

# Data collection

What Loam's analytics and crash tools receive. Keep this in sync with `Telemetry.swift`,
`site/privacy/index.html` and the App Store privacy label.

## Identity

PostHog gets only the Supabase account ID: a random UUID. Sentry gets no user identity. No email, name, phone or other
person properties are ever sent. It is *pseudonymous*, not anonymous: the same ID ties one
account's events together (needed for funnels and retention), and it can be matched to an
account in our database. Deleting the account erases the PostHog person
(`supabase/functions/_shared/posthog_delete.ts`).

## PostHog (usage analytics)

Opt-in per account, App Store builds only, nothing sent before consent. No session replay, no
autocapture, no automatic screen views. The only screen events are the two Apple Pay automation
setup screens below, sent by hand.

| Event | Properties | Why |
| --- | --- | --- |
| Application Installed / Opened / Updated / Backgrounded (SDK lifecycle) | app version, build | Activity and retention |
| `onboarding finished` | `furthest_page`, `skipped`, `notifications_allowed` | How onboarding went |
| `expense created` | `shared`, `recurring`, `participant_count`, `source` (`app`, `siri`, `apple_pay`) | Core action; first one is activation |
| `repayment recorded` | none | Uses the split feature |
| `friend connected` | none | Uses the split feature |
| `apple pay intro viewed` | none | Top of the Apple Pay automation funnel |
| `apple pay setup viewed` | `ready_made_shortcut` | Reached the setup steps |
| `apple pay setup button tapped` | `ready_made_shortcut`, `link_opened` | Went to Shortcuts. `link_opened` is only whether iOS opened the link; iOS doesn't tell Loam whether the shortcut was then added |
| `apple pay manual steps opened` | none | The ready-made shortcut didn't work for them |
| `apple pay payment received` | `mode` (`add_now`, `ask_first`), `result` (`added`, `asked`, `refund_skipped`, `missing_amount`, `unsupported_currency`, `failed`) | The automation is set up and runs. Never the amount, currency or merchant |

PostHog also attaches standard device properties (model, OS and app version, locale). Onboarding runs
before sign-in, so its progress is saved on the device and sent once, after the user opts in.
People who leave before sign-in or decline analytics are not counted. The Apple Pay automation runs
in the background, often with the app closed: its events wait on the device and are sent the next
time PostHog flushes, so they can arrive late.

## Sentry (crashes and errors)

Every TestFlight and App Store user who has not turned crash reports off. Crash diagnostics (device model, iOS and app version, stack
traces), not tied to an account (no `setUser`, `sendDefaultPii` off). The SDK only adds its own random per-install ID, so the privacy manifest and the App Store label declare Crash, Performance and Other Diagnostic Data as not linked to the user. Settings > "Send crash reports" turns them off (stored as `loam.crashReports.enabled`, on by default). No PII, no session replay.

## Dashboard

PostHog dashboard "Loam health": new users per week, funnel (onboarding finished, expense
created, friend connected), where onboarding ended, weekly retention, expenses per week.

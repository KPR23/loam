# Data collection

What Loam's analytics, crash tools and receipt reading receive. Keep this in sync with `Telemetry.swift`,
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
| `onboarding finished` | `furthest_page`, `skipped` | How onboarding went |
| `onboarding page viewed` | `page`, `position`, `seconds_in` | Where in onboarding people stop. One per page reached, sent with the summary after sign-in and opt-in |
| `onboarding skipped` | `from_page` | Skip was tapped on this page |
| `first expense created` | `shared`, `source`, `hours_since_install` | Activation: the account's first expense, once per account. Only on installs made after this shipped, so older accounts don't report an old expense as their first |
| `invite created` | none | A friend invitation code was made. Not whether it was shared or used; `friend connected` shows that |
| `paywall viewed` | `source` (the screen that opened it) | Top of the Pro purchase funnel; purchases come from RevenueCat |
| `paywall dismissed` | `source` | The paywall was closed without a purchase or restore |
| `notifications prompt answered` | `trigger` (`shared_expense`, `friend_connected`), `allowed` | Loam asks for notification permission in context, once; the answer to iOS's prompt |
| `expense created` | `shared`, `recurring`, `participant_count`, `source` (`app`, `siri`, `apple_pay`) | Core action; first one is activation |
| `repayment recorded` | none | Uses the split feature |
| `friend connected` | none | Uses the split feature |
| `apple pay intro viewed` | none | Top of the Apple Pay automation funnel |
| `apple pay setup viewed` | `ready_made_shortcut` | Reached the setup steps |
| `apple pay setup button tapped` | `ready_made_shortcut`, `link_opened` | Went to Shortcuts. `link_opened` is only whether iOS opened the link; iOS doesn't tell Loam whether the shortcut was then added |
| `apple pay manual steps opened` | none | The ready-made shortcut didn't work for them |
| `apple pay payment received` | `mode` (`add_now`, `ask_first`), `result` (`added`, `asked`, `refund_skipped`, `missing_amount`, `unsupported_currency`, `failed`) | The automation is set up and runs. Never the amount or merchant. On `missing_amount` and `failed` it also carries `amount_problem` (`nil`, `zero`, `nan`, `rounds_to_zero`, ...), `currency` (a supported code, `other` or `none`), `has_merchant`, `locale` and `device_locked`, and Sentry gets the same as a warning event and breadcrumb |

PostHog also attaches standard device properties (model, OS and app version, locale). Onboarding runs
before sign-in, so its progress (which pages, and seconds into onboarding) is saved on the device and sent once, after the user opts in. `hours_since_install` comes from a date stored on the device at the first launch of a fresh install.
People who leave before sign-in or decline analytics are not counted. The Apple Pay automation runs
in the background, often with the app closed: its events wait on the device and are sent the next
time PostHog flushes, so they can arrive late.

## Sentry (crashes and errors)

Every TestFlight and App Store user who has not turned crash reports off. Crash diagnostics (device model, iOS and app version, stack
traces), not tied to an account (no `setUser`, `sendDefaultPii` off). The SDK only adds its own random per-install ID, so the privacy manifest and the App Store label declare Crash, Performance and Other Diagnostic Data as not linked to the user. Settings > "Send crash reports" turns them off (stored as `loam.crashReports.enabled`, on by default). No PII, no session replay.

The Apple Pay automation also leaves a breadcrumb per run (`mode`, `result`) and, when a payment arrives without a usable amount or fails, a warning event with the diagnostic fields listed under `apple pay payment received`. Never the amount, merchant or card. These go through the same crash-report setting.

## Receipt reading (Google Gemini)

Only after the member agrees: the app asks before the first scan, per account on that device
(`loam.receiptAI.<account id>`), and Settings > "Read receipts with AI" changes it. Without consent a
receipt is read on the device and the photo goes nowhere.

With consent the app sends each page, scaled to at most 1800 px and compressed to JPEG, to the
`scan-receipt` edge function, which passes it to the Gemini API and returns the shop, date, total and
items. The function does not store or log the photo or what was read; it logs how long the model took,
the token counts and the number of items. The request to Google carries no
account details; whatever is printed on the receipt is in the photo.

An account can have 30 photos read per UTC day. `receipt_scan_usage` keeps that day's count per account
(no photo, nothing from the receipt); earlier days are deleted at the next scan and everything goes with
the account. Anonymous accounts are refused.

Google's terms for paid Gemini API use: content is not used to improve their products, and is logged
for a limited time (55 days according to the usage policies) to detect abuse. The API key must belong
to a billed Cloud project: the free tier uses content for training, and offering it to users in the EEA
is not allowed.

App Store privacy label: covered by Photos or Videos (linked, App Functionality), already declared in
`PrivacyInfo.xcprivacy`.

## Dashboard

PostHog dashboard "Loam health": new users per week, funnel (onboarding finished, expense
created, friend connected), where onboarding ended, weekly retention, expenses per week, paywall viewed/dismissed, Apple Pay automation funnel.

## Account counts without consent

PostHog cannot count people who declined analytics. For the real number of accounts, use the views
`private.account_activity` and `private.account_activity_summary` (accounts after exclusions, active in 1/7/30 days, with an
expense, new in 7 days). They come from tables the app already needs (last sign-in, session refresh, expenses added by hand; recurring ones don't count) and
send nothing anywhere; only `postgres` and `service_role` can read them. Placeholder friends, deleted and
anonymous accounts are left out, and so is anything in `private.metrics_excluded_account` (add your own
demo and test accounts there).

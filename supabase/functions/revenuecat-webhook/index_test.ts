import { accountIdsInWebhook, fetchProState, proStateFrom, testStoreAllowed } from "../_shared/revenuecat.ts";
import { matchesSecret } from "../_shared/secret.ts";

const now = new Date("2026-09-30T12:00:00Z");
const account = "5481122e-1e46-4b1c-8453-a55a4cf21189";

function assertEquals(actual: unknown, expected: unknown): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

Deno.test("a non-expiring grant is active with no expiry", () => {
  assertEquals(proStateFrom({ entitlements: { loam_pro: { expires_date: null } } }, now), { active: true, expiresAt: null });
});

Deno.test("a running subscription is active until it expires", () => {
  assertEquals(
    proStateFrom({ entitlements: { loam_pro: { expires_date: "2026-10-30T12:00:00Z" } } }, now),
    { active: true, expiresAt: "2026-10-30T12:00:00.000Z" },
  );
});

Deno.test("an expired subscription is inactive", () => {
  assertEquals(proStateFrom({ entitlements: { loam_pro: { expires_date: "2026-09-01T00:00:00Z" } } }, now), { active: false, expiresAt: null });
});

Deno.test("a billing grace period keeps Pro until it ends", () => {
  assertEquals(
    proStateFrom({ entitlements: { loam_pro: { expires_date: "2026-09-29T00:00:00Z", grace_period_expires_date: "2026-10-05T00:00:00Z" } } }, now),
    { active: true, expiresAt: "2026-10-05T00:00:00.000Z" },
  );
});

Deno.test("other entitlements never grant Pro", () => {
  assertEquals(proStateFrom({ entitlements: { other: { expires_date: null } } }, now), { active: false, expiresAt: null });
  assertEquals(proStateFrom(undefined, now), { active: false, expiresAt: null });
});

Deno.test("Test Store purchases grant Pro only where the Test Store is allowed", () => {
  const subscription = {
    entitlements: { loam_pro: { expires_date: "2026-10-30T12:00:00Z", product_identifier: "monthly" } },
    subscriptions: { monthly: { store: "test_store" } },
  };
  const oneTime = {
    entitlements: { loam_pro: { expires_date: null, product_identifier: "one_time" } },
    non_subscriptions: { one_time: [{ store: "test_store" }] },
  };
  assertEquals(proStateFrom(subscription, now), { active: false, expiresAt: null });
  assertEquals(proStateFrom(oneTime, now), { active: false, expiresAt: null });
  assertEquals(proStateFrom(subscription, now, true), { active: true, expiresAt: "2026-10-30T12:00:00.000Z" });
  assertEquals(proStateFrom(oneTime, now, true), { active: true, expiresAt: null });
});

Deno.test("App Store purchases, sandbox included, always grant Pro", () => {
  const sandbox = {
    entitlements: { loam_pro: { expires_date: "2026-10-30T12:00:00Z", product_identifier: "monthly" } },
    subscriptions: { monthly: { store: "app_store", is_sandbox: true } },
  };
  assertEquals(proStateFrom(sandbox, now), { active: true, expiresAt: "2026-10-30T12:00:00.000Z" });
});

Deno.test("the Test Store is allowed only by an explicit true", () => {
  assertEquals(testStoreAllowed("true"), true);
  assertEquals(testStoreAllowed(undefined), false);
  assertEquals(testStoreAllowed(""), false);
  assertEquals(testStoreAllowed("TRUE"), false);
});

Deno.test("webhooks sync every account they name, skipping anonymous IDs", () => {
  const other = "8b8f3c6a-f7f1-4691-a9ae-d9ada30d6796";
  assertEquals(accountIdsInWebhook({ event: { app_user_id: account, original_app_user_id: "$RCAnonymousID:abc", aliases: [account, "$RCAnonymousID:abc"] } }), [account]);
  assertEquals(accountIdsInWebhook({ event: { type: "TRANSFER", transferred_from: [account], transferred_to: [other] } }), [account, other]);
  assertEquals(accountIdsInWebhook(null), []);
});

Deno.test("the webhook secret must match exactly and cannot be empty", () => {
  assertEquals(matchesSecret("Bearer abc", "Bearer abc"), true);
  assertEquals(matchesSecret("Bearer abd", "Bearer abc"), false);
  assertEquals(matchesSecret("Bearer ab", "Bearer abc"), false);
  assertEquals(matchesSecret("", ""), false);
});

Deno.test("a RevenueCat failure throws so the caller retries", async () => {
  const failing = (() => Promise.resolve(new Response("{}", { status: 500 }))) as typeof fetch;
  try {
    await fetchProState(account, "sk_test", false, failing);
  } catch (error) {
    if (error instanceof Error && error.message === "revenuecat_subscriber_http_500") return;
    throw error;
  }
  throw new Error("Expected a failure");
});

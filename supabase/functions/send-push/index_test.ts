import { classifyApnsResponse, configForDevice, providerToken, resetProviderToken } from "../_shared/apns.ts";
import { pushAlert, pushContent, type PushEvent } from "../_shared/push_content.ts";

function assertEquals(actual: unknown, expected: unknown): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

const viewer = "b0000000-0000-4000-8000-000000000001";
const event = (overrides: Partial<PushEvent>): PushEvent => ({
  kind: "shared", actor_id: "a0000000-0000-4000-8000-000000000001", actor_name: "Anna",
  recipient_id: viewer, recipient_name: "Ben", expense_id: "e0000000-0000-4000-8000-000000000001", repayment_id: null,
  expense_title: "Dinner", affected_share_minor: 2500, currency: "PLN", ...overrides,
});

Deno.test("every activity kind has text", () => {
  const kinds = [
    "shared", "proposal_created",
    "accepted", "rejected", "proposal_accepted", "proposal_rejected", "auto_accepted",
    "edited", "participant_removed", "deleted", "proposal_superseded",
    "refunded", "refund_undone",
    "repayment_recorded", "repayment_reversed", "repayment_received", "managed_repayment_recorded", "managed_repayment_received",
  ];
  for (const kind of kinds) {
    if (pushContent(event({ kind }), viewer) === null) throw new Error(`${kind} has no text`);
  }
});

Deno.test("an expense push names the expense and the actor", () => {
  const shared = pushContent(event({}), viewer);
  assertEquals([shared?.title, shared?.body], ["Dinner", "Anna shared this with you"]);
  assertEquals(pushContent(event({ kind: "deleted" }), viewer)?.body, "Anna deleted this expense");
  assertEquals(pushContent(event({ kind: "participant_removed" }), viewer)?.body, "Anna removed you from this expense");
  assertEquals(
    pushContent(event({ kind: "refunded" }), viewer)?.body,
    "Anna marked this as a refund — check your balance",
  );
  assertEquals(pushContent(event({ kind: "refund_undone" }), viewer)?.body, "Anna undid the refund on this expense");
});

Deno.test("suggestion answers address the proposer", () => {
  assertEquals(pushContent(event({ kind: "proposal_accepted" }), viewer)?.body, "Anna accepted your changes");
  assertEquals(pushContent(event({ kind: "proposal_rejected", recipient_id: "c1", recipient_name: "Chris" }), viewer)?.body, "Anna declined Chris' changes");
  assertEquals(pushContent(event({ kind: "proposal_superseded", actor_name: "Chris" }), viewer)?.body, "Chris' suggested changes were replaced");
});

Deno.test("repayments carry the amount and ignore the expense title", () => {
  const recorded = pushContent(event({ kind: "repayment_recorded", expense_id: null, expense_title: "" }), viewer);
  assertEquals(recorded?.title, "Repayment");
  if (!/25,00/.test(recorded?.body ?? "")) throw new Error(`Amount missing: ${recorded?.body}`);
});

Deno.test("a repayment with someone the viewer added names both people in payment order", () => {
  const managed = { recipient_id: "c1", recipient_name: "Zosia", expense_id: null, expense_title: "Repayment" };
  const received = pushContent(event({ ...managed, kind: "managed_repayment_received" }), viewer);
  assertEquals(received?.title, "Repayment");
  if (!/^Zosia paid Anna back 25,00/.test(received?.body ?? "")) throw new Error(`Wrong text: ${received?.body}`);
  const recorded = pushContent(event({ ...managed, kind: "managed_repayment_recorded" }), viewer);
  if (!/^Anna paid Zosia back 25,00/.test(recorded?.body ?? "")) throw new Error(`Wrong text: ${recorded?.body}`);
  // A build from before this text doesn't have its key.
  assertEquals(pushAlert(recorded!, 1), { title: "Repayment", body: recorded!.body });
  assertEquals(pushAlert(recorded!, 2), { "title-loc-key": "Repayment", "loc-key": "%@ paid %@ back %@", "loc-args": recorded!.locArgs });
});

Deno.test("a blank title falls back and an unknown kind sends nothing", () => {
  assertEquals(pushContent(event({ expense_title: "  " }), viewer)?.title, "Expense");
  assertEquals(pushContent(event({ kind: "from_the_future" }), viewer), null);
});

Deno.test("builds with the push strings get catalog keys, older ones English text", () => {
  const shared = pushContent(event({}), viewer)!;
  assertEquals(pushAlert(shared, 0), { title: "Dinner", body: "Anna shared this with you" });
  assertEquals(pushAlert(shared, 1), { title: "Dinner", "loc-key": "%@ shared this with you", "loc-args": ["Anna"] });
  const theirs = pushContent(event({ kind: "proposal_accepted", recipient_id: "c1", recipient_name: "Chris", expense_title: "" }), viewer)!;
  assertEquals(pushAlert(theirs, 1), { "title-loc-key": "Expense", "loc-key": "%@ accepted %@'s changes", "loc-args": ["Anna", "Chris"] });
  const repaid = pushContent(event({ kind: "repayment_recorded", expense_id: null, expense_title: "" }), viewer)!;
  assertEquals(pushAlert(repaid, 1), { "title-loc-key": "Repayment", "loc-key": "%@ paid you back %@", "loc-args": repaid.locArgs });
  assertEquals(repaid.body, `Anna paid you back ${repaid.locArgs[1]}`);
});

Deno.test("APNs responses are classified for cleanup and retry", () => {
  assertEquals(classifyApnsResponse(200), "sent");
  assertEquals(classifyApnsResponse(410, "Unregistered"), "dead");
  assertEquals(classifyApnsResponse(400, "BadDeviceToken"), "dead");
  assertEquals(classifyApnsResponse(400, "DeviceTokenNotForTopic"), "dead");
  assertEquals(classifyApnsResponse(429, "TooManyRequests"), "retry");
  assertEquals(classifyApnsResponse(503), "retry");
  assertEquals(classifyApnsResponse(403, "InvalidProviderToken"), "failed");
});

Deno.test("the provider token is a reusable ES256 JWT", async () => {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`;
  const config = { keyP8: pem, keyId: "ABC123DEFG", teamId: "TEAM123456", topic: "app.loam.Loam" };
  resetProviderToken();
  const now = Date.UTC(2026, 9, 10);
  const token = await providerToken(config, now);
  const [header, claims] = token.split(".").slice(0, 2).map((part) => JSON.parse(atob(part.replace(/-/g, "+").replace(/_/g, "/"))));
  assertEquals(header, { alg: "ES256", kid: "ABC123DEFG" });
  assertEquals(claims, { iss: "TEAM123456", iat: Math.floor(now / 1000) });
  assertEquals(await providerToken(config, now + 10 * 60_000), token);
  if (await providerToken(config, now + 55 * 60_000) === token) throw new Error("Stale provider token reused");
});

Deno.test("sandbox tokens go to the Debug app's topic and production tokens to the main one", () => {
  const config = { keyP8: "key", keyId: "ABC123DEFG", teamId: "TEAM123456", topic: "app.loam.Loam.rc" };
  const sandbox = { environment: "sandbox" as const }, production = { environment: "production" as const };
  assertEquals(configForDevice(config, sandbox, "app.loam.Loam.dev").topic, "app.loam.Loam.dev");
  assertEquals(configForDevice(config, production, "app.loam.Loam.dev").topic, "app.loam.Loam.rc");
  // Unset or empty, sandbox tokens keep the main topic, as before.
  assertEquals(configForDevice(config, sandbox, undefined).topic, "app.loam.Loam.rc");
  assertEquals(configForDevice(config, sandbox, "").topic, "app.loam.Loam.rc");
  assertEquals(config.topic, "app.loam.Loam.rc");
});

Deno.test("concurrent sends share one signed provider token", async () => {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`;
  const config = { keyP8: pem, keyId: "ABC123DEFG", teamId: "TEAM123456", topic: "app.loam.Loam" };
  resetProviderToken();
  // ECDSA signatures are randomized, so two signings never produce the same token.
  const [first, second] = await Promise.all([providerToken(config), providerToken(config)]);
  assertEquals(first, second);
});

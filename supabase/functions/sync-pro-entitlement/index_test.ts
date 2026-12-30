import { assertEquals, type Call, loadHandler, stubFetch } from "../_shared/handler_harness.ts";

const backend = "https://project.supabase.test";
const account = "5481122e-1e46-4b1c-8453-a55a4cf21189";

const handler = await loadHandler(() => import("../sync-pro-entitlement/index.ts"), {
  SUPABASE_URL: backend,
  SUPABASE_SERVICE_ROLE_KEY: "service-key",
  REVENUECAT_SECRET_API_KEY: "sk_test",
});

async function sync(revenueCat: Response, token = "session") {
  const stub = stubFetch((call: Call) => {
    if (call.url === `${backend}/auth/v1/user`) return Response.json({ id: account });
    if (call.url === `https://api.revenuecat.com/v1/subscribers/${account}`) return revenueCat;
    if (call.url === `${backend}/rest/v1/rpc/record_pro_entitlement`) return new Response(null, { status: 204 });
  });
  try {
    const headers: Record<string, string> = token ? { Authorization: `Bearer ${token}` } : {};
    // The body claims another account and Pro; neither may be believed.
    const response = await handler(new Request(`${backend}/functions/v1/sync-pro-entitlement`, {
      method: "POST",
      headers,
      body: JSON.stringify({ accountId: "someone-else", active: true }),
    }));
    const recorded = stub.calls.filter((call) => call.url.endsWith("/record_pro_entitlement")).map((call) => JSON.parse(call.body));
    return { status: response.status, body: await response.json(), calls: stub.calls.length, recorded };
  } finally {
    stub.restore();
  }
}

Deno.test("syncing Pro needs a session", async () => {
  const result = await sync(Response.json({}), "");
  assertEquals([result.status, result.calls], [401, 0]);
});

Deno.test("Pro comes from RevenueCat, for the caller only", async () => {
  const result = await sync(Response.json({ subscriber: { entitlements: {} } }));
  assertEquals([result.status, result.body], [200, { active: false }]);
  assertEquals(result.recorded, [{ p_account_id: account, p_active: false, p_expires_at: null }]);
});

Deno.test("a running subscription is recorded as Pro until it expires", async () => {
  const expires = "2099-01-01T00:00:00.000Z";
  const result = await sync(Response.json({ subscriber: { entitlements: { loam_pro: { expires_date: expires } } } }));
  assertEquals([result.status, result.body], [200, { active: true }]);
  assertEquals(result.recorded, [{ p_account_id: account, p_active: true, p_expires_at: expires }]);
});

Deno.test("a RevenueCat failure records nothing", async () => {
  const result = await sync(new Response("{}", { status: 500 }));
  assertEquals([result.status, result.recorded.length], [503, 0]);
});

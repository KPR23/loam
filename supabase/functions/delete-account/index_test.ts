import { exportJWK, generateKeyPair, SignJWT } from "npm:jose@5.10.0";
import { assertEquals, type Call, loadHandler, stubFetch } from "../_shared/handler_harness.ts";

const backend = "https://project.supabase.test";
const clientId = "app.loam.test";
const account = "5481122e-1e46-4b1c-8453-a55a4cf21189";
const appleSubject = "apple-subject";
const receiptSecret = "r".repeat(32);

const handler = await loadHandler(() => import("../delete-account/index.ts"), {
  SUPABASE_URL: backend,
  SUPABASE_SERVICE_ROLE_KEY: "service-key",
  APPLE_CLIENT_ID: clientId,
  APPLE_CLIENT_SECRET: "client-secret",
  DELETION_CREDENTIAL_ENCRYPTION_KEY: btoa("k".repeat(32)),
});

const keys = await generateKeyPair("RS256");
const jwks = { keys: [{ ...await exportJWK(keys.publicKey), kid: "test", alg: "RS256", use: "sig" }] };

const appleToken = (subject: string) =>
  new SignJWT({}).setProtectedHeader({ alg: "RS256", kid: "test" }).setIssuer("https://appleid.apple.com")
    .setAudience(clientId).setSubject(subject).setExpirationTime("5m").sign(keys.privateKey);

type World = { identity?: string | null; exchangedSubject?: string; appleStatus?: number; acceptStatus?: number };

async function world({ identity = appleSubject, exchangedSubject = appleSubject, appleStatus = 200, acceptStatus = 200 }: World = {}) {
  const idToken = await appleToken(exchangedSubject);
  return (call: Call): Response | undefined => {
    if (call.url === `${backend}/auth/v1/user`) {
      const identities = identity ? [{ provider: "apple", id: identity }] : [];
      return Response.json({ id: account, email: "a@example.invalid", identities });
    }
    if (call.url === "https://appleid.apple.com/auth/keys") return Response.json(jwks);
    if (call.url === "https://appleid.apple.com/auth/token") {
      return Response.json({ refresh_token: "apple-refresh-token", id_token: idToken }, { status: appleStatus });
    }
    if (call.url === `${backend}/rest/v1/rpc/accept_account_deletion`) {
      return acceptStatus === 200
        ? Response.json([{ operation_id: "operation", complete: false }])
        : Response.json({ message: "boom" }, { status: acceptStatus });
    }
  };
}

async function post(body: Record<string, unknown>, answer: (call: Call) => Response | undefined, token = "session") {
  const stub = stubFetch(answer);
  try {
    const headers: Record<string, string> = token ? { Authorization: `Bearer ${token}` } : {};
    const response = await handler(new Request(`${backend}/functions/v1/delete-account`, {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    }));
    const accepted = stub.calls.filter((call) => call.url.endsWith("/accept_account_deletion"));
    return { status: response.status, body: await response.json(), calls: stub.calls, accepted };
  } finally {
    stub.restore();
  }
}

const confirmation = async (subject = appleSubject) => ({
  operationId: "operation",
  receiptSecret,
  authorizationCode: "code",
  identityToken: await appleToken(subject),
});

Deno.test("deleting needs a session", async () => {
  const result = await post(await confirmation(), () => undefined, "");
  assertEquals([result.status, result.calls.length], [401, 0]);
});

Deno.test("a session Auth rejects deletes nothing", async () => {
  const result = await post(await confirmation(), () => Response.json({ message: "bad token" }, { status: 401 }));
  assertEquals([result.status, result.accepted.length], [401, 0]);
});

Deno.test("deleting needs a fresh Apple confirmation", async () => {
  const result = await post({ operationId: "operation", receiptSecret }, await world());
  assertEquals([result.status, result.accepted.length], [400, 0]);
});

Deno.test("an account without an Apple identity is refused", async () => {
  const result = await post(await confirmation(), await world({ identity: null }));
  assertEquals([result.status, result.accepted.length], [400, 0]);
});

Deno.test("another Apple ID's confirmation deletes nothing", async () => {
  const other = await world({ exchangedSubject: "someone-else" });
  const exchanged = await post(await confirmation(), other);
  assertEquals([exchanged.status, exchanged.accepted.length], [400, 0]);
  const submitted = await post(await confirmation("someone-else"), await world());
  assertEquals([submitted.status, submitted.accepted.length], [400, 0]);
});

Deno.test("a confirmed request queues the signed-in account, never one named in the body", async () => {
  const result = await post({ ...await confirmation(), accountId: "someone-else", p_account_id: "someone-else" }, await world());
  assertEquals([result.status, result.body], [202, { operationId: "operation", status: "processing" }]);
  const sent = JSON.parse(result.accepted[0].body);
  assertEquals(sent.p_account_id, account);
  assertEquals(sent.p_apple_subject, appleSubject);
  assertEquals(sent.p_encrypted_notification_address, "");
  if (sent.p_encrypted_credential.includes("apple-refresh-token")) throw new Error("The Apple token was stored unencrypted");
  if (result.accepted[0].body.includes(receiptSecret)) throw new Error("The receipt secret was stored unhashed");
});

Deno.test("a failure before anything is written is a definite 503", async () => {
  const result = await post(await confirmation(), (call) => {
    if (call.url === `${backend}/auth/v1/user`) {
      return Response.json({ id: account, identities: [{ provider: "apple", id: appleSubject }] });
    }
    if (call.url === "https://appleid.apple.com/auth/token") return new Response("not json", { status: 502 });
  });
  assertEquals([result.status, result.accepted.length], [503, 0]);
});

Deno.test("a failed write is a 500, so the app checks the status before retrying", async () => {
  const result = await post(await confirmation(), await world({ acceptStatus: 500 }));
  assertEquals(result.status, 500);
});

Deno.test("status needs the receipt, and an unknown one is not found", async () => {
  const status = async (receipt: string) => {
    const stub = stubFetch((call) => call.url.endsWith("/rpc/deletion_status") ? Response.json([]) : undefined);
    try {
      const response = await handler(new Request(`${backend}/functions/v1/delete-account?operationId=operation`, {
        headers: { "X-Deletion-Receipt": receipt },
      }));
      await response.body?.cancel();
      return [response.status, stub.calls.length];
    } finally {
      stub.restore();
    }
  };
  assertEquals(await status("short"), [400, 0]);
  assertEquals(await status(receiptSecret), [404, 1]);
});

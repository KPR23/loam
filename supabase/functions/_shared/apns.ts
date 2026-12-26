// Minimal APNs client: ES256 provider tokens over HTTP/2 (fetch negotiates it).

export interface ApnsConfig {
  keyP8: string;
  keyId: string;
  teamId: string;
  topic: string;
}

export type ApnsOutcome = "sent" | "dead" | "retry" | "failed";

// Only Xcode (Debug) builds register sandbox tokens, and they are a separate app from the
// TestFlight and App Store ones, so sandbox tokens can need another topic. A wrong topic makes
// APNs answer DeviceTokenNotForTopic, which removes a valid token.
export function configForDevice(
  config: ApnsConfig,
  device: { environment: "sandbox" | "production" },
  sandboxTopic?: string,
): ApnsConfig {
  return device.environment === "sandbox" && sandboxTopic ? { ...config, topic: sandboxTopic } : config;
}

const HOSTS = { sandbox: "https://api.sandbox.push.apple.com", production: "https://api.push.apple.com" } as const;
// Apple rejects a provider token older than an hour, and a new one made less than 20 minutes after the last.
const TOKEN_TTL_MS = 50 * 60_000;

function base64Url(bytes: Uint8Array | string): string {
  const data = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let binary = "";
  for (const byte of data) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function importKey(pem: string): Promise<CryptoKey> {
  const body = pem.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
}

// The promise is cached, not the finished string: a cold start sends to every device at once, and
// Apple throttles a key that signs many tokens in a row (TooManyProviderTokenUpdates).
let cached: { token: Promise<string>; issuedAt: number; keyId: string } | null = null;

export function providerToken(config: ApnsConfig, now = Date.now()): Promise<string> {
  if (cached && cached.keyId === config.keyId && now - cached.issuedAt < TOKEN_TTL_MS) return cached.token;
  const entry = { token: signProviderToken(config, now), issuedAt: now, keyId: config.keyId };
  cached = entry;
  // A failed signing is not reused.
  entry.token.catch(() => {
    if (cached === entry) cached = null;
  });
  return entry.token;
}

async function signProviderToken(config: ApnsConfig, now: number): Promise<string> {
  const header = base64Url(JSON.stringify({ alg: "ES256", kid: config.keyId }));
  const claims = base64Url(JSON.stringify({ iss: config.teamId, iat: Math.floor(now / 1000) }));
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    await importKey(config.keyP8),
    new TextEncoder().encode(`${header}.${claims}`),
  );
  return `${header}.${claims}.${base64Url(new Uint8Array(signature))}`;
}

export function resetProviderToken(): void {
  cached = null;
}

// 410 and the BadDeviceToken family mean the token will never work again.
const DEAD_REASONS = new Set(["BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"]);

export function classifyApnsResponse(status: number, reason?: string): ApnsOutcome {
  if (status === 200) return "sent";
  if (status === 410 || (reason && DEAD_REASONS.has(reason))) return "dead";
  if (status === 429 || status >= 500 || reason === "ExpiredProviderToken") return "retry";
  return "failed";
}

// The caller only counts deliveries, so this is the one place that says why a push failed.
function logUndelivered(details: Record<string, unknown>): void {
  console.error(JSON.stringify({ event: "apns_send_failed", ...details }));
}

export async function sendApns(
  config: ApnsConfig,
  device: { token: string; environment: "sandbox" | "production" },
  payload: unknown,
  options: { collapseId?: string } = {},
): Promise<ApnsOutcome> {
  let used: Promise<string> | undefined;
  const send = async () => {
    used = providerToken(config);
    const headers: Record<string, string> = {
      authorization: `bearer ${await used}`,
      "apns-topic": config.topic,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 3 * 86_400),
    };
    if (options.collapseId) headers["apns-collapse-id"] = options.collapseId;
    const response = await fetch(`${HOSTS[device.environment]}/3/device/${device.token}`, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
    });
    let reason: string | undefined;
    if (response.status !== 200) reason = (await response.json().catch(() => ({}))).reason;
    else await response.body?.cancel();
    return { status: response.status, reason };
  };
  try {
    let result = await send();
    // An expired provider token is ours to refresh, once.
    if (result.reason === "ExpiredProviderToken") {
      // Another send may have replaced it already; only drop the one Apple refused.
      if (cached?.token === used) resetProviderToken();
      result = await send();
    }
    const outcome = classifyApnsResponse(result.status, result.reason);
    if (outcome !== "sent") {
      logUndelivered({ outcome, status: result.status, reason: result.reason, environment: device.environment });
    }
    return outcome;
  } catch (error) {
    // Fetch errors quote the request URL, which ends in the device token.
    const message = String(error).replaceAll(device.token, "<token>");
    logUndelivered({ outcome: "retry", error: message, environment: device.environment });
    return "retry";
  }
}

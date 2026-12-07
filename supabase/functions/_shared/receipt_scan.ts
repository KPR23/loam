// Reading a receipt photo with a vision model. The model is asked for a strict JSON shape; everything it
// returns is checked here before the app sees it, because the app turns it straight into expense items.

export const MAX_ITEMS = 100;
export const MAX_IMAGE_BASE64_LENGTH = 6_000_000; // about 4.5 MB of JPEG
// The image plus its JSON wrapper, with room for encoders that write "/" as "\/".
export const MAX_BODY_BYTES = 6_600_000;

export type ScannedItem = { name: string; quantity: number | null; amountMinor: number };
export type ScannedReceipt = {
  merchant: string | null;
  date: string | null; // YYYY-MM-DD
  totalMinor: number | null;
  depositMinor: number; // deposits paid that belong to no item
  items: ScannedItem[];
  reconciled: boolean;
};

export const PROMPT = `You read photos of shop receipts (mostly Polish, also English) and return their line items as JSON.

Rules:
- "items" are the things that were bought, in the order printed. "name" is only the product as printed on the receipt: no price, quantity, unit price, tax letter (A, B, C, D) or product code.
- An INDENTED line under an item belongs to the item above it. A discount line (opust, rabat, upust, zniżka, discount) subtracts from the item above it.
- A deposit line (kaucja, opakowanie zwrotne, butelka zwrotna, puszka kaucja) printed under a product adds to that product's amount and is NEVER an item of its own. Take every one of them, for every product that has one, and the whole line total: "3 x 0,50" is 1.50, not 0.50.
- "amount" is what was actually paid for the item after its discounts, with its deposit included, as a plain decimal number with a dot (for example 12.49).
- "quantity" is the number of units or the weight when the receipt prints one, otherwise null.
- Deposits may also be listed together near the bottom, typically after "SUMA PLN" under a heading such as "Opakowania zwrotne". These are NEVER items. If they repeat deposits already added to products, ignore them. Otherwise add each one to the product it clearly belongs to, and put whatever you can't assign in "deposit". Each deposit is counted exactly once. Only a receipt with no product at all may list a deposit as an item.
- Never return tax summary lines (PTU, VAT, "Sp:"), SUMA PLN or other subtotals, DO ZAPŁATY or other totals, payment lines (karta, gotówka, reszta) or loyalty points as items.
- "total" is the amount to pay at the bottom (DO ZAPŁATY / TOTAL / AMOUNT DUE), which includes deposits. "SUMA PLN" is only the products: never use it as the total when DO ZAPŁATY is printed.
- Before answering, add up the amounts of your items and "deposit". The sum must equal "total". If it doesn't, count the deposits again (how many, and at what price), then check each discount and amount, and correct your answer.
- "merchant" is the shop's name, "date" the purchase date as YYYY-MM-DD. Use null for anything that is not on the receipt. Do not invent anything.`;

export const RESPONSE_SCHEMA = {
  type: "OBJECT",
  properties: {
    merchant: { type: "STRING", nullable: true },
    date: { type: "STRING", nullable: true },
    total: { type: "NUMBER", nullable: true },
    deposit: { type: "NUMBER", nullable: true },
    items: {
      type: "ARRAY",
      items: {
        type: "OBJECT",
        properties: {
          name: { type: "STRING" },
          quantity: { type: "NUMBER", nullable: true },
          amount: { type: "NUMBER" },
        },
        required: ["name", "amount"],
      },
    },
  },
  required: ["items"],
};

/** Asked in turn when the chosen model keeps refusing; GEMINI_FALLBACK_MODEL replaces the first. */
export const FALLBACK_MODELS = ["gemini-3.6-flash", "gemini-3.5-flash-lite"];
/** The waits before the chosen model is asked again. */
export const RETRY_DELAYS_MS = [1_500, 3_000];
const BUSY = [429, 500, 503];

/** Why Google refused, in its own words, for the logs. Long unbroken runs are cut in case one echoes the photo. */
export async function googleError(response: Response) {
  const error = await response.json().then((body) => body?.error, () => null);
  const clean = (value: unknown) =>
    typeof value === "string" ? value.replace(/[A-Za-z0-9+/=]{40,}/g, "…").slice(0, 200) : null;
  return { status: response.status, googleStatus: clean(error?.status), googleMessage: clean(error?.message) };
}

/**
 * Asks the chosen model, again after a wait while Google is busy, and then each fallback once. A model
 * that is busy or that the key can't use (404) passes to the next one; any other refusal is final.
 */
export async function askModels(
  primary: string,
  fallbacks: string[],
  ask: (model: string) => Promise<Response>,
  onRefusal: (model: string, error: Awaited<ReturnType<typeof googleError>>) => void,
  wait: (ms: number) => Promise<unknown> = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
): Promise<{ model: string; status: number; response: Response | null }> {
  const rest = fallbacks.filter((model) => model !== primary);
  let model = primary;
  for (let retry = 0;; retry++) {
    const response = await ask(model);
    if (response.ok) return { model, status: response.status, response };
    const error = await googleError(response);
    onRefusal(model, error);
    const busy = BUSY.includes(error.status);
    if (model === primary && busy && retry < RETRY_DELAYS_MS.length) {
      await wait(RETRY_DELAYS_MS[retry]);
      continue;
    }
    const next = busy || error.status === 404 ? rest.shift() : undefined;
    if (!next) return { model, status: error.status, response: null };
    model = next;
  }
}

export function buildRequest(imageBase64: string, mimeType: string) {
  return {
    contents: [{ parts: [{ text: PROMPT }, { inline_data: { mime_type: mimeType, data: imageBase64 } }] }],
    generationConfig: {
      responseMimeType: "application/json",
      responseSchema: RESPONSE_SCHEMA,
      // Copying a receipt out needs little reasoning, and the default level takes too long to answer.
      thinkingConfig: { thinkingLevel: "low" },
      // Receipt print is small.
      mediaResolution: "MEDIA_RESOLUTION_HIGH",
    },
  };
}

/** What a generateContent response says it used, for the logs. */
export function tokenCounts(response: unknown) {
  const usage = (response as { usageMetadata?: Record<string, unknown> })?.usageMetadata ?? {};
  const count = (key: string) => typeof usage[key] === "number" ? usage[key] as number : null;
  return {
    promptTokens: count("promptTokenCount"),
    thoughtsTokens: count("thoughtsTokenCount"),
    outputTokens: count("candidatesTokenCount"),
  };
}

const DEPOSIT_NAME = /kaucj|zwrotn|\bdeposit\b|\bpfand\b/i;

function minor(value: unknown): number | null {
  if (typeof value !== "number" || !Number.isFinite(value)) return null;
  const rounded = Math.round(value * 100);
  return Math.abs(rounded) <= 100_000_000 ? rounded : null;
}

function text(value: unknown, limit: number): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.replace(/\s+/g, " ").trim();
  return trimmed ? trimmed.slice(0, limit) : null;
}

/** Turns what the model said into the shape the app takes, dropping anything that isn't a plausible item. */
export function normalizeReceipt(raw: unknown, today = new Date()): ScannedReceipt {
  const object = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const items: ScannedItem[] = [];
  for (const entry of Array.isArray(object.items) ? object.items : []) {
    if (items.length >= MAX_ITEMS) break;
    const item = (entry && typeof entry === "object" ? entry : {}) as Record<string, unknown>;
    const name = text(item.name, 80);
    const amountMinor = minor(item.amount);
    if (!name || amountMinor === null || amountMinor <= 0) continue;
    const quantity = typeof item.quantity === "number" && Number.isFinite(item.quantity) && item.quantity > 0 &&
        item.quantity < 100_000
      ? item.quantity
      : null;
    items.push({ name, quantity, amountMinor });
  }

  const totalCandidate = minor(object.total);
  const totalMinor = totalCandidate !== null && totalCandidate > 0 ? totalCandidate : null;

  let date: string | null = null;
  const match = typeof object.date === "string" ? /^(\d{4})-(\d{2})-(\d{2})$/.exec(object.date) : null;
  if (match) {
    const parsed = new Date(Date.UTC(+match[1], +match[2] - 1, +match[3]));
    const valid = parsed.getUTCFullYear() === +match[1] && parsed.getUTCMonth() === +match[2] - 1 &&
      parsed.getUTCDate() === +match[3];
    if (valid && +match[1] >= 2000 && parsed.getTime() <= today.getTime() + 86_400_000) date = object.date as string;
  }

  // The model is told not to, but a deposit that still comes back as an item of its own is moved out.
  let depositMinor = Math.max(0, minor(object.deposit) ?? 0);
  const bought = items.filter((item) => !DEPOSIT_NAME.test(item.name));
  if (bought.length > 0) {
    depositMinor += items.filter((item) => DEPOSIT_NAME.test(item.name))
      .reduce((total, item) => total + item.amountMinor, 0);
  }
  const kept = bought.length > 0 ? bought : items;

  const sum = kept.reduce((total, item) => total + item.amountMinor, 0);
  return {
    merchant: text(object.merchant, 80),
    date,
    totalMinor,
    depositMinor,
    items: kept,
    reconciled: totalMinor !== null && kept.length > 0 && sum + depositMinor === totalMinor,
  };
}

/** The model's JSON, from a generateContent response. */
export function extractJson(response: unknown): unknown {
  const parts = (response as { candidates?: { content?: { parts?: { text?: string }[] } }[] })
    ?.candidates?.[0]?.content?.parts;
  const joined = (parts ?? []).map((part) => part.text ?? "").join("");
  if (!joined) throw new Error("empty_model_response");
  try {
    return JSON.parse(joined);
  } catch {
    throw new Error("invalid_model_json");
  }
}

/** The request's body as text, or null once it is known to be over `limit` bytes. */
export async function readBody(request: Request, limit = MAX_BODY_BYTES): Promise<string | null> {
  if (Number(request.headers.get("Content-Length") ?? 0) > limit) return null;
  const decoder = new TextDecoder();
  let size = 0, body = "";
  // Content-Length can be missing or wrong, so the bytes are counted as they arrive.
  for await (const chunk of request.body ?? []) {
    size += chunk.byteLength;
    if (size > limit) return null;
    body += decoder.decode(chunk, { stream: true });
  }
  return body + decoder.decode();
}

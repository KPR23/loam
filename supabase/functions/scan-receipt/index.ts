import { createClient } from "npm:@supabase/supabase-js@2.121.0";
import {
  askModels,
  buildRequest,
  extractJson,
  FALLBACK_MODELS,
  MAX_IMAGE_BASE64_LENGTH,
  normalizeReceipt,
  readBody,
  tokenCounts,
} from "../_shared/receipt_scan.ts";

// Reads a receipt photo for the add-expense form. The app sends one JPEG (base64) and gets back the items,
// merchant, date and total. The photo is passed to the vision model and not stored or logged here.
// Needs GEMINI_API_KEY; GEMINI_MODEL picks the model (a Flash model by default) and
// GEMINI_FALLBACK_MODEL the one asked first when it keeps refusing. Each account gets
// a limited number of expenses scanned, by month on Free and by day on Pro (take_receipt_scan_quota).
const DEFAULT_MODEL = "gemini-3.8-flash";
// Longer than a normal answer by far; the app waits a little longer than this.
const GEMINI_TIMEOUT_MS = 90_000;

Deno.serve(async (request) => {
  if (request.method !== "POST") return Response.json({ error: "Method not allowed" }, { status: 405 });

  const authorization = request.headers.get("Authorization") ?? "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice("Bearer ".length) : "";
  if (!token) return Response.json({ error: "Not authenticated" }, { status: 401 });

  const url = Deno.env.get("SUPABASE_URL"), serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const apiKey = Deno.env.get("GEMINI_API_KEY");
  if (!url || !serviceKey || !apiKey) {
    console.error("Receipt scanning is missing server configuration");
    return Response.json({ error: "Unavailable" }, { status: 503 });
  }

  const admin = createClient(url, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
  const { data: { user }, error: authError } = await admin.auth.getUser(token);
  if (authError || !user) return Response.json({ error: "Not authenticated" }, { status: 401 });
  // An anonymous account costs nothing to make, so it would get around the daily limit.
  if (user.is_anonymous) return Response.json({ error: "Not allowed" }, { status: 403 });

  let body: { image?: unknown; mimeType?: unknown; scanId?: unknown };
  try {
    const text = await readBody(request);
    if (text === null) return Response.json({ error: "Image too large" }, { status: 413 });
    body = JSON.parse(text) ?? {};
  } catch {
    return Response.json({ error: "Invalid request" }, { status: 400 });
  }
  const image = typeof body.image === "string" ? body.image : "";
  const mimeType = body.mimeType === "image/png" ? "image/png" : "image/jpeg";
  if (!image || image.length > MAX_IMAGE_BASE64_LENGTH || !/^[A-Za-z0-9+/=\s]+$/.test(image)) {
    return Response.json({ error: "Invalid image" }, { status: 400 });
  }

  // The photos of one expense share an ID. Without one, as from an older build, each photo is its own.
  const scanId = typeof body.scanId === "string" && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(body.scanId)
    ? body.scanId
    : crypto.randomUUID();

  const { data: chargedDay, error: quotaError } = await admin.rpc("take_receipt_scan_quota", {
    p_user_id: user.id,
    p_scan_id: scanId,
  });
  if (quotaError) {
    console.error(JSON.stringify({ event: "receipt_scan_failed", code: "quota_unavailable" }));
    return Response.json({ error: "Unavailable" }, { status: 503 });
  }
  if (!chargedDay) return Response.json({ error: "Scan limit reached" }, { status: 429 });

  const model = Deno.env.get("GEMINI_MODEL") || DEFAULT_MODEL;
  const started = Date.now();
  let answeredBy = model;
  let answered = false;
  const finish = async (read: boolean) => {
    const { error } = await admin.rpc("finish_receipt_scan", {
      p_user_id: user.id,
      p_scan_id: scanId,
      p_day: chargedDay,
      p_answered: answered,
      p_read: read,
    });
    if (error) console.error(JSON.stringify({ event: "receipt_scan_failed", code: "quota_not_finished" }));
  };
  try {
    const request = JSON.stringify(buildRequest(image.replace(/\s+/g, ""), mimeType));
    // One deadline for all attempts, so the app's wait stays bounded.
    const signal = AbortSignal.timeout(GEMINI_TIMEOUT_MS);
    const { model: used, status, response } = await askModels(
      model,
      [Deno.env.get("GEMINI_FALLBACK_MODEL") || FALLBACK_MODELS[0], ...FALLBACK_MODELS.slice(1)],
      (name) => {
        answeredBy = name;
        return fetch(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(name)}:generateContent`, {
          method: "POST",
          headers: { "Content-Type": "application/json", "x-goog-api-key": apiKey },
          body: request,
          signal,
        });
      },
      (name, error) => console.warn(JSON.stringify({ event: "receipt_scan_refused", model: name, ...error })),
    );
    answeredBy = used;
    if (!response) throw new Error(`model_http_${status}`);
    answered = true;
    const answer = await response.json();
    const receipt = normalizeReceipt(extractJson(answer));
    // How long it took and what it cost, never what was read.
    console.log(JSON.stringify({
      event: "receipt_scan_read",
      model: answeredBy,
      ms: Date.now() - started,
      ...tokenCounts(answer),
      items: receipt.items.length,
      reconciled: receipt.reconciled,
    }));
    await finish(receipt.items.length > 0);
    return Response.json(receipt);
  } catch (error) {
    // Never log the image or what the model read: only what went wrong.
    const code = error instanceof Error ? error.message : "unknown";
    console.error(JSON.stringify({ event: "receipt_scan_failed", model: answeredBy, ms: Date.now() - started, code }));
    await finish(false);
    return Response.json({ error: "Unavailable" }, { status: 503 });
  }
});

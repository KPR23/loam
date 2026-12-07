import { askModels, buildRequest, googleError, extractJson, normalizeReceipt, readBody, tokenCounts } from "../_shared/receipt_scan.ts";

function assertEquals(actual: unknown, expected: unknown): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

const today = new Date("2026-12-07T10:00:00Z");

Deno.test("amounts become minor units and a matching total is reconciled", () => {
  const receipt = normalizeReceipt({
    merchant: "  Biedronka ", date: "2026-12-06", total: 63.18,
    items: [
      { name: "Szynka  wędzona", quantity: 0.535, amount: 24.89 },
      { name: "Napój energetyczny", quantity: 1, amount: 5.49 },
      { name: "Opakowania zwrotne", quantity: 3, amount: 1.5 },
      { name: "Chleb", quantity: null, amount: 31.3 },
    ],
  }, today);
  assertEquals(receipt.merchant, "Biedronka");
  assertEquals(receipt.date, "2026-12-06");
  assertEquals(receipt.totalMinor, 6318);
  assertEquals(receipt.items.map((item) => item.amountMinor), [2489, 549, 3130]);
  assertEquals(receipt.depositMinor, 150);
  assertEquals(receipt.items[0].name, "Szynka wędzona");
  assertEquals(receipt.reconciled, true);
});

Deno.test("deposits that belong to no item count towards the total", () => {
  const items = [{ name: "Woda", amount: 2 }];
  const receipt = normalizeReceipt({ total: 3.5, deposit: 1.5, items }, today);
  assertEquals([receipt.depositMinor, receipt.items.length, receipt.reconciled], [150, 1, true]);
  const onlyDeposit = normalizeReceipt({ total: 0.5, items: [{ name: "Puszka kaucja", amount: 0.5 }] }, today);
  assertEquals([onlyDeposit.depositMinor, onlyDeposit.items.length, onlyDeposit.reconciled], [0, 1, true]);
});

Deno.test("items that don't add up to the total are returned but not reconciled", () => {
  const receipt = normalizeReceipt({ total: 10, items: [{ name: "Tea", amount: 3.5 }] }, today);
  assertEquals(receipt.reconciled, false);
  assertEquals(receipt.items.length, 1);
});

Deno.test("nonsense is dropped", () => {
  const receipt = normalizeReceipt({
    date: "2999-01-01", total: -4,
    items: [{ name: "", amount: 1 }, { name: "Free", amount: 0 }, { name: "Neg", amount: -2 }, { name: "NaN", amount: "x" }, null, { name: "Ok", amount: 1.005 }],
  }, today);
  assertEquals(receipt.date, null);
  assertEquals(receipt.totalMinor, null);
  assertEquals(receipt.items.map((item) => item.name), ["Ok"]);
  assertEquals(normalizeReceipt("garbage", today).items, []);
});

Deno.test("an impossible calendar date is dropped", () => {
  assertEquals(normalizeReceipt({ date: "2026-02-31", items: [] }, today).date, null);
});

Deno.test("the item list is capped", () => {
  const items = Array.from({ length: 150 }, (_, index) => ({ name: `Item ${index}`, amount: 1 }));
  assertEquals(normalizeReceipt({ items }, today).items.length, 100);
});

Deno.test("the model's JSON is read from the response", () => {
  const response = { candidates: [{ content: { parts: [{ text: '{"items":[]}' }] } }] };
  assertEquals(extractJson(response), { items: [] });
  let failed = false;
  try {
    extractJson({ candidates: [] });
  } catch {
    failed = true;
  }
  assertEquals(failed, true);
});

Deno.test("the request carries the image and asks for JSON", () => {
  const request = buildRequest("QUJD", "image/jpeg");
  assertEquals(request.contents[0].parts[1], { inline_data: { mime_type: "image/jpeg", data: "QUJD" } });
  assertEquals(request.generationConfig.responseMimeType, "application/json");
  assertEquals(request.generationConfig.thinkingConfig, { thinkingLevel: "low" });
  assertEquals(request.generationConfig.mediaResolution, "MEDIA_RESOLUTION_HIGH");
});

Deno.test("token counts are read for the logs", () => {
  const response = { usageMetadata: { promptTokenCount: 1200, thoughtsTokenCount: 300, candidatesTokenCount: 450 } };
  assertEquals(tokenCounts(response), { promptTokens: 1200, thoughtsTokens: 300, outputTokens: 450 });
  assertEquals(tokenCounts({}), { promptTokens: null, thoughtsTokens: null, outputTokens: null });
});

Deno.test("a body over the limit is refused, declared or not", async () => {
  const post = (body: BodyInit, headers: HeadersInit = {}) =>
    new Request("http://localhost/scan-receipt", { method: "POST", body, headers });
  assertEquals(await readBody(post("zażółć"), 100), "zażółć");
  assertEquals(await readBody(post("x".repeat(101)), 100), null);
  assertEquals(await readBody(post("x", { "Content-Length": "101" }), 100), null);
  const chunks = new ReadableStream({
    start(controller) {
      for (let index = 0; index < 3; index++) controller.enqueue(new Uint8Array(50));
      controller.close();
    },
  });
  assertEquals(await readBody(post(chunks), 100), null);
});

async function asking(statuses: number[]) {
  const asked: string[] = [], waited: number[] = [], refused: number[] = [];
  const result = await askModels(
    "first",
    ["second", "third"],
    (model) => {
      asked.push(model);
      return Promise.resolve(new Response("{}", { status: statuses[asked.length - 1] }));
    },
    (_, error) => refused.push(error.status),
    (ms) => Promise.resolve(waited.push(ms)),
  );
  return { model: result.model, status: result.status, answered: result.response !== null, asked, waited, refused };
}

Deno.test("a busy model is asked twice more before the fallback", async () => {
  const result = await asking([503, 429, 500, 200]);
  assertEquals([result.model, result.answered], ["second", true]);
  assertEquals(result.asked, ["first", "first", "first", "second"]);
  assertEquals(result.waited, [1500, 3000]);
  assertEquals(result.refused, [503, 429, 500]);
});

Deno.test("a retry that works stays with the chosen model", async () => {
  const result = await asking([503, 200]);
  assertEquals([result.model, result.asked, result.waited], ["first", ["first", "first"], [1500]]);
});

Deno.test("a model the key can't use is skipped, other refusals are final", async () => {
  assertEquals((await asking([404, 200])).asked, ["first", "second"]);
  const rejected = await asking([400]);
  assertEquals([rejected.status, rejected.answered, rejected.asked], [400, false, ["first"]]);
  const allBusy = await asking([503, 503, 503, 503, 503]);
  assertEquals([allBusy.status, allBusy.answered], [503, false]);
  assertEquals(allBusy.asked, ["first", "first", "first", "second", "third"]);
});

Deno.test("Google's reason is logged without long runs of data", async () => {
  const body = { error: { status: "UNAVAILABLE", message: `The model is overloaded. ${"QUJD".repeat(20)}` } };
  assertEquals(await googleError(Response.json(body, { status: 503 })), {
    status: 503,
    googleStatus: "UNAVAILABLE",
    googleMessage: "The model is overloaded. …",
  });
  assertEquals((await googleError(new Response("<html>", { status: 502 }))).googleMessage, null);
});

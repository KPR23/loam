// Runs an edge function's own request handler in a test: `Deno.serve` hands the handler over instead of
// listening, `Deno.env` reads from a plain object and `fetch` answers from the test. Test files only.
export type Handler = (request: Request) => Promise<Response>;

export type Call = { method: string; url: string; body: string };

export async function loadHandler(load: () => Promise<unknown>, env: Record<string, string>): Promise<Handler> {
  let handler: Handler | undefined;
  const serve = Deno.serve;
  Object.defineProperty(Deno, "serve", { configurable: true, writable: true, value: (h: Handler) => { handler = h; } });
  Object.defineProperty(Deno.env, "get", { configurable: true, writable: true, value: (name: string) => env[name] });
  try {
    // The caller imports by a literal path, which needs no read permission.
    await load();
  } finally {
    Object.defineProperty(Deno, "serve", { configurable: true, writable: true, value: serve });
  }
  if (!handler) throw new Error("The module never called Deno.serve");
  return handler;
}

// Every request the function makes goes to `answer`. One it doesn't expect makes `restore` throw: the
// handlers catch a failed fetch and answer with an error status, which a failure test would accept.
export function stubFetch(answer: (call: Call) => Response | undefined): { calls: Call[]; restore: () => void } {
  const real = globalThis.fetch;
  const calls: Call[] = [];
  const unexpected: string[] = [];
  globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const call = { method: request.method, url: request.url, body: await request.text() };
    calls.push(call);
    const response = answer(call);
    if (!response) {
      unexpected.push(`${call.method} ${call.url}`);
      throw new Error(`Unexpected request: ${call.method} ${call.url}`);
    }
    return response;
  };
  return {
    calls,
    restore: () => {
      globalThis.fetch = real;
      assertEquals(unexpected, [], "Unexpected requests:");
    },
  };
}

export function assertEquals(actual: unknown, expected: unknown, message = ""): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${message} Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`.trim());
  }
}

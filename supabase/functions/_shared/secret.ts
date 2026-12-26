// Constant-time comparison for a shared key sent in a request header. An empty expected key never matches.
export function matchesSecret(received: string, expected: string): boolean {
  const a = new TextEncoder().encode(received), b = new TextEncoder().encode(expected);
  let difference = a.length ^ b.length;
  for (let index = 0; index < b.length; index++) difference |= (a[index] ?? 0) ^ b[index];
  return expected.length > 0 && difference === 0;
}

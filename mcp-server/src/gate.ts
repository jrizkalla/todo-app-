import { gateway } from "./cloudkit";
import { type Env, allowedRedirectURIs } from "./env";

// What is checked before a request reaches the OAuth library.
//
// The library's endpoints answer anyone, and two of the things they do for a
// stranger cost something:
//
// * Registering a client and opening the consent page each write to KV, which
//   has a small daily write allowance on the free plan. Spent, it stops token
//   refreshes — so a stranger with a loop could disconnect the owner. Those
//   requests draw on a daily budget instead, kept well under the allowance.
// * A client id that is a URL makes the Worker fetch it (a Client ID Metadata
//   Document). Only Claude's own hosts are fetched; any other is refused first.
//
// Neither check admits anyone. They only bound what a stranger can make the
// server spend.

/** The largest request body read, here and at /mcp. */
export const BODY_LIMIT = 1_000_000;

/**
 * A request's body, or `undefined` if it is longer than `limit`.
 *
 * Counts the bytes as they arrive: `Content-Length` is absent on a chunked
 * request, so the header alone is not a limit.
 */
export async function readLimited(request: Request, limit = BODY_LIMIT): Promise<Uint8Array | undefined> {
  if (Number(request.headers.get("content-length") ?? "0") > limit) return undefined;
  if (!request.body) return new Uint8Array();
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let length = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    length += value.byteLength;
    if (length > limit) {
      await reader.cancel().catch(() => undefined);
      return undefined;
    }
    chunks.push(value);
  }
  const body = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return body;
}

const refusal = (status: number, error: string, description: string, headers: Record<string, string> = {}) =>
  Response.json({ error, error_description: description }, { status, headers: { "Cache-Control": "no-store", ...headers } });

// MARK: - Client metadata documents

/** The hosts Claude's OAuth callbacks live on: the only ones a client's metadata may come from. */
export function claudeHosts(env: Env): Set<string> {
  const hosts = new Set<string>();
  for (const uri of allowedRedirectURIs(env)) {
    try {
      hosts.add(new URL(uri).hostname.toLowerCase());
    } catch {
      // Not a URL: it can never match a redirect either.
    }
  }
  return hosts;
}

/** Whether `clientID` is a URL the library would fetch, on a host that is not Claude's. */
export function isForeignMetadataClient(clientID: string, hosts: Set<string>): boolean {
  let url: URL;
  try {
    url = new URL(clientID.trim());
  } catch {
    return false; // An opaque id from registration, looked up in KV.
  }
  return url.protocol === "https:" && !hosts.has(url.hostname.toLowerCase());
}

/** The username of an HTTP Basic `Authorization` header, which OAuth uses for the client id. */
function basicClientID(header: string | null): string | undefined {
  const match = /^Basic\s+(\S+)/i.exec(header ?? "");
  if (!match) return undefined;
  try {
    const user = atob(match[1] ?? "").split(":")[0] ?? "";
    return decodeURIComponent(user.replace(/\+/g, " "));
  } catch {
    return undefined;
  }
}

/**
 * Refuse a request that names a client by a metadata URL on someone else's host.
 *
 * The client id can arrive in the query (/authorize), in a form body or a
 * Basic header (/token), so all three are read. A client assertion names its
 * client inside a signed token; no client of this server uses one, so a
 * request carrying one is refused outright rather than parsed.
 */
export async function refuseForeignClient(request: Request, url: URL, env: Env): Promise<Response | undefined> {
  const hosts = claudeHosts(env);
  const ids = url.searchParams.getAll("client_id");
  const basic = basicClientID(request.headers.get("Authorization"));
  if (basic) ids.push(basic);
  let assertion = url.searchParams.has("client_assertion");

  if (request.method === "POST") {
    const body = await readLimited(request.clone());
    if (!body) return refusal(413, "invalid_request", "The request body is too large.");
    // Read as a form whatever the Content-Type says, so a mislabelled body
    // cannot carry a client id past this check.
    const form = new URLSearchParams(new TextDecoder().decode(body));
    ids.push(...form.getAll("client_id"));
    assertion ||= form.has("client_assertion");
  }

  if (assertion || ids.some((id) => isForeignMetadataClient(id, hosts))) {
    return refusal(400, "invalid_client", "This server only accepts Claude as a client.");
  }
  return undefined;
}

// MARK: - The daily budget

/**
 * Who a request counts against: its IPv4 address, or its IPv6 /64, since one
 * subscriber holds a whole /64 and could otherwise be a new address each time.
 */
export function addressKey(ip: string | null | undefined): string {
  const address = (ip ?? "").trim().toLowerCase();
  if (!address) return "unknown";
  if (!address.includes(":")) return address;
  const [head, tail] = address.split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array<string>(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return `${groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, "")).join(":")}::/64`;
}

/** Whether this request is one that writes to KV for a caller who has proven nothing. */
export function drawsOnBudget(method: string, pathname: string): boolean {
  if (pathname === "/register") return method === "POST";
  return pathname === "/authorize" && (method === "GET" || method === "POST");
}

/** The UTC day whose budget is known to be spent, so later requests skip the Durable Object. */
let spentDay: string | undefined;

/** Refuse a registration or consent request once the day's budget for them is spent. */
export async function refuseOverBudget(request: Request, url: URL, env: Env, now = Date.now()): Promise<Response | undefined> {
  if (!drawsOnBudget(request.method, url.pathname)) return undefined;
  const day = new Date(now).toISOString().slice(0, 10);
  const verdict = spentDay === day ? "spent" : await gateway(env).admitAnonymous(addressKey(request.headers.get("CF-Connecting-IP")));
  if (verdict === "ok") return undefined;
  if (verdict === "spent") spentDay = day;
  const untilMidnight = Math.ceil((Date.parse(`${day}T00:00:00Z`) + 86_400_000 - now) / 1000);
  return refusal(429, "temporarily_unavailable", "Too many connection attempts today. Try again tomorrow (UTC).", {
    "Retry-After": String(untilMidnight),
  });
}

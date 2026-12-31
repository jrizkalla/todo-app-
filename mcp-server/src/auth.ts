import {
  AuthorizationError,
  type AuthRequest,
  CimdFetchError,
  type ConsentDescription,
  authorizationErrorRedirect,
} from "@cloudflare/workers-oauth-provider";
import { gateway, signInURL } from "./cloudkit";
import { type Env, allowedRedirectURIs } from "./env";

// Who may connect: the owner, from Claude, and nobody else.
//
// An MCP client is admitted only when every one of these holds:
//
// 1. Its OAuth redirect URI is one of Claude's (`ALLOWED_REDIRECT_URIS`), so
//    the authorization code — and with it the tokens — can only be delivered
//    to Claude. Checked at registration and again on every authorization.
// 2. The person in the browser approves it on the consent page, which the
//    OAuth library binds to that browser so it cannot be forged or framed.
// 3. They then sign in to iCloud with Apple, and CloudKit reports the signed-in
//    account as `OWNER_USER_RECORD_NAME`. Anyone else's Apple ID is refused,
//    and their CloudKit token is discarded unused.
//
// And each new connection revokes every earlier one: at most one Claude
// connection holds access at a time, so connecting your account disconnects
// any other.
//
// What this cannot see is *which* Claude account is connecting — Claude does
// not tell the server. It is bound instead to the person who can sign in to
// your Apple ID, which only you can.

export const OWNER = "owner";
const UPSTREAM_COOKIE = "__Host-todo-apple-state";

const escape = (value: string) => value.replace(/[&<>"']/g, (char) => `&#${char.charCodeAt(0)};`);

function page(title: string, body: string, status = 200, headers = new Headers()): Response {
  headers.set("Content-Type", "text/html; charset=utf-8");
  headers.set("Cache-Control", "no-store");
  // No form-action: Chrome applies it to the redirect after the consent form
  // posts, and that redirect goes to Apple's sign-in page.
  headers.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'");
  headers.set("X-Frame-Options", "DENY");
  return new Response(
    `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title)}</title>
<style>
  :root { color-scheme: light dark; --fg: #1d1d1f; --muted: #6e6e73; --bg: #f5f5f7; --card: #fff; --accent: #0071e3; }
  @media (prefers-color-scheme: dark) { :root { --fg: #f5f5f7; --muted: #a1a1a6; --bg: #000; --card: #1c1c1e; --accent: #2997ff; } }
  body { margin: 0; font: 16px/1.5 -apple-system, system-ui, sans-serif; color: var(--fg); background: var(--bg); }
  main { max-width: 440px; margin: 10vh auto; padding: 32px 24px; background: var(--card); border-radius: 16px; }
  h1 { font-size: 22px; margin: 0 0 12px; }
  p, li { color: var(--muted); } strong { color: var(--fg); }
  code { font-size: 14px; word-break: break-all; }
  .actions { display: flex; gap: 12px; margin-top: 24px; }
  button { flex: 1; font: inherit; padding: 10px; border-radius: 10px; border: 1px solid var(--muted); background: none; color: var(--fg); cursor: pointer; }
  button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
</style></head>
<body><main>${body}</main></body></html>`,
    { status, headers },
  );
}

function errorPage(message: string, status = 400): Response {
  return page("Can’t connect", `<h1>Can’t connect</h1><p>${escape(message)}</p>`, status);
}

function consentPage(details: ConsentDescription, handle: string): string {
  const name = escape(details.clientName || "An app");
  const origin = details.clientDomain
    ? `Published by <strong>${escape(details.clientDomain)}</strong>.`
    : "It registered itself, so its name is not verified.";
  return `<h1>Connect ${name} to your to-dos?</h1>
<p>${origin} Access will be sent to <strong>${escape(details.redirectHost)}</strong>.</p>
<p>It will be able to:</p>
<ul>
  <li>read every to-do, with its notes, dates, project, and reminders</li>
  <li>add to-dos, one at a time</li>
  <li>edit, complete, or delete only the to-dos it added, and only until you edit them in the app</li>
  <li>mark as cancelled any to-do it added</li>
</ul>
<p>Next you’ll sign in to iCloud with Apple. Only the account this server belongs to is accepted. Tick <strong>Keep me signed in</strong> so the connection lasts two weeks instead of thirty minutes.</p>
<p>Connecting disconnects any earlier connection.</p>
<form method="post" action="/authorize">
  <input type="hidden" name="handle" value="${escape(handle)}">
  <div class="actions">
    <button name="decision" value="deny">Cancel</button>
    <button class="primary" name="decision" value="approve">Continue with Apple</button>
  </div>
</form>`;
}

/** Reject any authorization whose tokens would go somewhere other than Claude. */
function checkRedirect(env: Env, request: AuthRequest): Response | undefined {
  if (allowedRedirectURIs(env).has(request.redirectUri)) return undefined;
  return errorPage(`This server only connects to Claude. The app asking to connect wanted to send access to ${request.redirectUri}.`, 403);
}

function handleAuthorizationError(error: unknown): Response {
  if (error instanceof AuthorizationError && error.redirectTo) return Response.redirect(error.redirectTo, 302);
  if (error instanceof AuthorizationError) return errorPage(`${error.description} Start connecting again from Claude.`);
  if (error instanceof CimdFetchError) return errorPage("The app asking to connect could not be verified.");
  throw error;
}

/** GET /authorize: check the client, then ask the person in the browser. */
export async function showConsent(request: Request, env: Env): Promise<Response> {
  try {
    const oauth = env.OAUTH_PROVIDER;
    const authRequest = await oauth.parseAuthRequest(request);
    const refused = checkRedirect(env, authRequest);
    if (refused) return refused;
    const details = await oauth.describeConsent(authRequest);
    const consent = await oauth.beginConsent(authRequest);
    return page("Connect to TODO", consentPage(details, consent.handle), 200, consent.headers);
  } catch (error) {
    return handleAuthorizationError(error);
  }
}

/** POST /authorize: approved or declined. Approval goes on to Apple's sign-in. */
export async function submitConsent(request: Request, env: Env): Promise<Response> {
  try {
    const oauth = env.OAUTH_PROVIDER;
    const form = await request.formData();
    const handle = String(form.get("handle") ?? "");

    if (form.get("decision") !== "approve") {
      const denied = await oauth.denyConsent(request, handle);
      return new Response(null, { status: 302, headers: denied.headers });
    }

    const approved = await oauth.approveConsent(request, handle);
    const refused = checkRedirect(env, approved.request);
    if (refused) return refused;

    const { state, headers } = await oauth.beginUpstream(approved.request, { headers: approved.headers });
    // Apple returns to a fixed callback URL and carries no state of ours, so
    // the state rides in a cookie of its own — bound to this browser like the
    // library's, and useless without the library's binding cookie beside it.
    headers.append("Set-Cookie", `${UPSTREAM_COOKIE}=${state}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=600`);
    headers.set("Location", await signInURL(env));
    return new Response(null, { status: 302, headers });
  } catch (error) {
    if (error instanceof AuthorizationError || error instanceof CimdFetchError) return handleAuthorizationError(error);
    console.error("Sign-in could not start", error);
    return errorPage(error instanceof Error ? error.message : "Sign-in could not start.", 502);
  }
}

/**
 * The raw `ckWebAuthToken` query value, percent-decoded but with `+` kept.
 *
 * `URLSearchParams` reads `+` as a space, which would corrupt a base64 token
 * if Apple ever sends one unencoded.
 */
export function webAuthTokenFrom(url: URL): string | undefined {
  for (const pair of url.search.replace(/^\?/, "").split("&")) {
    const [key, ...rest] = pair.split("=");
    if (key === "ckWebAuthToken" || key === "ckSession") {
      const value = rest.join("=");
      try {
        return decodeURIComponent(value);
      } catch {
        return value;
      }
    }
  }
  return undefined;
}

function cookie(request: Request, name: string): string | undefined {
  for (const part of (request.headers.get("Cookie") ?? "").split(";")) {
    const [key, ...rest] = part.trim().split("=");
    if (key === name) return rest.join("=");
  }
  return undefined;
}

/** GET /apple/callback: Apple has signed the person in. Admit them only if they are the owner. */
export async function appleCallback(request: Request, env: Env): Promise<Response> {
  const oauth = env.OAUTH_PROVIDER;
  const url = new URL(request.url);

  const state = cookie(request, UPSTREAM_COOKIE);
  if (!state) return errorPage("This sign-in page expired or was opened in another browser. Start connecting again from Claude.");

  let original: AuthRequest;
  let headers: Headers;
  try {
    const resumeURL = new URL(url);
    resumeURL.search = `?state=${encodeURIComponent(state)}`;
    const resumed = await oauth.finishUpstream(new Request(resumeURL, { headers: request.headers }));
    original = resumed.request;
    headers = resumed.headers;
  } catch (error) {
    return handleAuthorizationError(error);
  }
  headers.append("Set-Cookie", `${UPSTREAM_COOKIE}=; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=0`);

  const deny = (description: string) => {
    headers.set("Location", authorizationErrorRedirect(original, "access_denied", description));
    return new Response(null, { status: 302, headers });
  };

  const token = webAuthTokenFrom(url);
  if (!token) return deny("Apple sign-in did not complete.");

  const owner = (env.OWNER_USER_RECORD_NAME ?? "").trim();
  const verdict = await gateway(env).verifyAndAdopt(token, owner);
  if (!verdict.userRecordName) {
    console.error("CloudKit rejected the sign-in token", verdict.error);
    return errorPage(`iCloud did not accept the sign-in: ${verdict.error ?? "unknown error"}.`, 502);
  }

  if (!owner) {
    // First-time setup: nothing is admitted, but the owner learns the value to
    // configure. Only someone who just signed in to this Apple ID sees it.
    return page(
      "Finish setting up",
      `<h1>One more setup step</h1>
<p>You’re signed in to iCloud. To make this account the only one allowed, set this as the server’s owner:</p>
<p><code>${escape(verdict.userRecordName)}</code></p>
<p>Run <code>npx wrangler secret put OWNER_USER_RECORD_NAME</code> in <code>mcp-server</code>, paste it, then connect again from Claude.</p>`,
      200,
      headers,
    );
  }
  if (!verdict.adopted) return deny("This server belongs to a different iCloud account.");

  // One connection at a time: anything connected earlier loses access now.
  let cursor: string | undefined;
  do {
    const grants = await oauth.listUserGrants(OWNER, { cursor });
    for (const grant of grants.items) await oauth.revokeGrant(grant.id, OWNER);
    cursor = grants.cursor;
  } while (cursor);

  const { redirectTo } = await oauth.completeAuthorization({
    request: original,
    userId: OWNER,
    metadata: { connectedAt: new Date().toISOString() },
    scope: original.scope,
    props: { owner: true },
  });
  headers.set("Location", redirectTo);
  return new Response(null, { status: 302, headers });
}

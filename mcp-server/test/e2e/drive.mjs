// End-to-end: plays Claude (OAuth client + MCP client) and the person in the
// browser (consent, Apple sign-in) against `wrangler dev` and the mock CloudKit.
// Exits non-zero on the first failed check.

import assert from "node:assert/strict";
import crypto from "node:crypto";

const BASE = "http://localhost:8787";
const MOCK = "http://localhost:8788";
const CLAUDE = "https://claude.ai/api/mcp/auth_callback";
let passed = 0;
const check = (name, condition, detail) => {
  assert.ok(condition, `${name}${detail ? `: ${detail}` : ""}`);
  passed++;
  console.log(`  ✓ ${name}`);
};

class Browser {
  jar = new Map();
  async fetch(url, init = {}) {
    const headers = new Headers(init.headers);
    if (this.jar.size) headers.set("Cookie", [...this.jar].map(([k, v]) => `${k}=${v}`).join("; "));
    const res = await fetch(url, { ...init, headers, redirect: "manual" });
    for (const line of res.headers.getSetCookie()) {
      const [pair, ...attrs] = line.split(";");
      const [name, ...value] = pair.split("=");
      const expired = attrs.some((a) => /max-age=0/i.test(a.trim()));
      if (expired) this.jar.delete(name.trim());
      else this.jar.set(name.trim(), value.join("="));
    }
    return res;
  }
}

const b64url = (buf) => Buffer.from(buf).toString("base64url");

async function register(redirectUris) {
  return fetch(`${BASE}/register`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ client_name: "Claude", redirect_uris: redirectUris, token_endpoint_auth_method: "none", grant_types: ["authorization_code", "refresh_token"], response_types: ["code"] }),
  });
}

/** Run consent and sign-in as `appleUser`; returns the final redirect to the client. */
async function authorize(clientId, appleUser, { verifier, decision = "approve" } = {}) {
  const browser = new Browser();
  const challenge = b64url(crypto.createHash("sha256").update(verifier).digest());
  const params = new URLSearchParams({
    response_type: "code", client_id: clientId, redirect_uri: CLAUDE, code_challenge: challenge,
    code_challenge_method: "S256", state: "claude-state", scope: "todos", resource: `${BASE}/mcp`,
  });
  const consent = await browser.fetch(`${BASE}/authorize?${params}`);
  const html = await consent.text();
  if (consent.status !== 200) return { consentStatus: consent.status, html };
  const handle = /name="handle" value="([^"]+)"/.exec(html)?.[1];

  const posted = await browser.fetch(`${BASE}/authorize`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ handle, decision }),
  });
  const toApple = posted.headers.get("location");
  if (decision !== "approve") return { html, location: toApple };

  // "Apple" signs the person in and redirects to the callback with a token.
  const { token } = await (await fetch(`${MOCK}/__issue?user=${appleUser}`)).json();
  const callback = await browser.fetch(`${BASE}/apple/callback?ckWebAuthToken=${encodeURIComponent(token)}`);
  return { html, toApple, callbackStatus: callback.status, location: callback.headers.get("location"), body: await callback.text() };
}

async function exchange(clientId, code, verifier) {
  const res = await fetch(`${BASE}/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "authorization_code", code, redirect_uri: CLAUDE, client_id: clientId, code_verifier: verifier, resource: `${BASE}/mcp` }),
  });
  return { status: res.status, body: await res.json() };
}

let rpcID = 0;
async function mcp(token, method, params, raw) {
  const res = await fetch(`${BASE}/mcp`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify(raw ?? { jsonrpc: "2.0", id: ++rpcID, method, params }),
  });
  const text = await res.text();
  let body;
  try { body = JSON.parse(text); } catch { body = text; }
  return { status: res.status, body, headers: res.headers };
}
const tool = async (token, name, args = {}) => (await mcp(token, "tools/call", { name, arguments: args })).body.result;

console.log("discovery");
{
  const res = await mcp(undefined, "initialize", {});
  check("an unauthenticated /mcp is refused", res.status === 401);
  check("the challenge points at resource metadata", /resource_metadata=/.test(res.headers.get("www-authenticate") ?? ""));
  const prm = await (await fetch(`${BASE}/.well-known/oauth-protected-resource/mcp`)).json();
  check("resource metadata names this server", prm.resource === `${BASE}/mcp`);
  const asm = await (await fetch(`${BASE}/.well-known/oauth-authorization-server`)).json();
  check("authorization server metadata has PKCE S256", asm.code_challenge_methods_supported?.includes("S256"));
}

console.log("registration");
const evil = await register(["https://evil.example/callback"]);
check("a client with a non-Claude redirect cannot register", evil.status === 403, `status ${evil.status}`);
const mixed = await register([CLAUDE, "https://evil.example/callback"]);
check("nor one that adds a non-Claude redirect beside Claude's", mixed.status === 403);
const claude = await (await register([CLAUDE])).json();
check("Claude registers", typeof claude.client_id === "string");

console.log("sign-in");
const verifier = b64url(crypto.randomBytes(32));
{
  const denied = await authorize(claude.client_id, "_owner123", { verifier, decision: "deny" });
  check("Cancel on the consent page tells Claude access_denied", new URL(denied.location).searchParams.get("error") === "access_denied");
}
{
  const stranger = await authorize(claude.client_id, "_stranger", { verifier });
  check("consent leads to Apple's sign-in", stranger.toApple === `${MOCK}/fake-apple-signin`, stranger.toApple);
  const url = new URL(stranger.location ?? "http://x");
  check("another iCloud account is refused", url.origin + url.pathname === CLAUDE && url.searchParams.get("error") === "access_denied", stranger.location);
  check("…and receives no code", !url.searchParams.has("code"));
}
{
  // A forged callback with no browser binding goes nowhere.
  const { token } = await (await fetch(`${MOCK}/__issue?user=_owner123`)).json();
  const forged = await fetch(`${BASE}/apple/callback?ckWebAuthToken=${encodeURIComponent(token)}`, { redirect: "manual" });
  check("a callback without the browser's binding is refused", forged.status === 400 && !forged.headers.get("location"));
}
const owner = await authorize(claude.client_id, "_owner123", { verifier });
const ownerURL = new URL(owner.location);
check("the owner is admitted, back to Claude with a code", ownerURL.origin + ownerURL.pathname === CLAUDE && ownerURL.searchParams.has("code"), owner.location);
check("Claude's state is returned", ownerURL.searchParams.get("state") === "claude-state");
check("the consent page lists the permissions", /edit, complete, or delete only the to-dos it added, and only until you edit them/.test(owner.html));

const tokens = await exchange(claude.client_id, ownerURL.searchParams.get("code"), verifier);
check("the code exchanges for tokens", tokens.status === 200 && tokens.body.access_token, JSON.stringify(tokens.body));
check("the token works", (await mcp(tokens.body.access_token, "ping", {})).status === 200);
const replay = await exchange(claude.client_id, ownerURL.searchParams.get("code"), verifier);
check("a code cannot be replayed", replay.status === 400);
check("…and replaying it revokes what it issued", (await mcp(tokens.body.access_token, "ping", {})).status === 401);

// A fresh connection for the tool checks.
const verifier1 = b64url(crypto.randomBytes(32));
const fresh1 = await authorize(claude.client_id, "_owner123", { verifier: verifier1 });
const access = (await exchange(claude.client_id, new URL(fresh1.location).searchParams.get("code"), verifier1)).body.access_token;

console.log("tools");
{
  const init = await mcp(access, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "e2e", version: "1" } });
  check("initialize succeeds", init.body.result?.protocolVersion === "2025-06-18", `${init.status} ${JSON.stringify(init.body).slice(0, 400)} ${init.headers.get("www-authenticate")}`);
  const notify = await mcp(access, undefined, undefined, { jsonrpc: "2.0", method: "notifications/initialized" });
  check("notifications get 202", notify.status === 202);
  const list = await mcp(access, "tools/list", {});
  const names = list.body.result.tools.map((t) => t.name).sort().join(",");
  check("seven tools", names === "cancel_todo,create_todo,delete_todo,get_todo,list_spaces,list_todos,update_todo", names);

  // Each call spends the CloudKit token and must adopt the next; several in a
  // row, and two at once, prove the rotation and the serialization.
  const first = await tool(access, "list_todos");
  check("list_todos reads the zone across pages", first.structuredContent.total === 1 && first.structuredContent.todos[0].title === "Buy milk", JSON.stringify(first));
  check("relationships resolve", first.structuredContent.todos[0].space.name === "Home");
  const [a, b] = await Promise.all([tool(access, "list_spaces"), tool(access, "list_todos", { list: "inbox" })]);
  check("concurrent calls both succeed on a single-use token", !a.isError && !b.isError, JSON.stringify([a, b]));

  const created = await tool(access, "create_todo", { title: "Call the plumber", scheduled: "2026-11-20T09:00", parent_id: undefined });
  check("create_todo writes to iCloud", !created.isError && created.structuredContent.created.created_by_claude, JSON.stringify(created));
  const id = created.structuredContent.created.id;
  const zone = await (await fetch(`${MOCK}/__records`)).json();
  const written = zone.find((r) => r.fields?.CD_uuid?.value === id);
  check("the record is a CD_Todo with the mirror's fields", written?.recordType === "CD_Todo" && written.fields.CD_assignedHasTime.value === 1);

  const bulk = await tool(access, "create_todo", { title: "x", todos: [{ title: "y" }] });
  check("bulk-shaped create is refused", bulk.isError);
  const batch = await mcp(access, undefined, undefined, [
    { jsonrpc: "2.0", id: 90, method: "tools/call", params: { name: "create_todo", arguments: { title: "b1" } } },
    { jsonrpc: "2.0", id: 91, method: "tools/call", params: { name: "create_todo", arguments: { title: "b2" } } },
  ]);
  check("JSON-RPC batches are refused", batch.body.error?.code === -32600);

  const users = await tool(access, "cancel_todo", { id: "22222222-2222-2222-2222-222222222222" });
  check("the user's to-do cannot be cancelled", users.isError && /not created by Claude/.test(users.content[0].text));
  const own = await tool(access, "cancel_todo", { id });
  check("Claude's own to-do can", !own.isError && own.structuredContent.cancelled.state === "cancelled", JSON.stringify(own));
  const after = await (await fetch(`${MOCK}/__records`)).json();
  const kept = after.find((r) => r.fields?.CD_uuid?.value === id);
  check("…and stays in iCloud, marked cancelled", kept?.fields.CD_stateRaw.value === "cancelled" && kept.fields.CD_title.value === "Call the plumber");
  check("the user's to-do is untouched", after.find((r) => r.recordName === "todo-1")?.fields.CD_stateRaw.value === "open");
  const logbook = await tool(access, "list_todos", { list: "logbook" });
  check("the cancelled to-do is in the Logbook", logbook.structuredContent.todos.some((t) => t.id === id));

  // What Claude may change, with the server's own memory of its writes.
  const make = async (title) => (await tool(access, "create_todo", { title, due: "2026-11-20" })).structuredContent.created.id;
  const recordOf = async (uuid) => (await (await fetch(`${MOCK}/__records`)).json()).find((r) => r.fields?.CD_uuid?.value === uuid);
  const edit = async (uuid, fields) =>
    fetch(`${MOCK}/__edit?record=${(await recordOf(uuid)).recordName}`, { method: "POST", body: JSON.stringify(fields) });

  const mine = await make("Only Claude's");
  await edit(mine, { CD_isNew: { value: 0, type: "INT64" } });
  const edited = await tool(access, "update_todo", { id: mine, title: "Edited", due: null });
  check("Claude edits its own to-do after the user has only seen it", !edited.isError && edited.structuredContent.updated.editable_by_claude, JSON.stringify(edited));
  const stored = await recordOf(mine);
  check("…and a cleared date is gone from iCloud", stored.fields.CD_title.value === "Edited" && !stored.fields.CD_dueDate);
  const deleted = await tool(access, "delete_todo", { id: mine });
  check("…and deletes it", !deleted.isError && !(await recordOf(mine)), JSON.stringify(deleted));

  const taken = await make("Soon the user's");
  await edit(taken, { CD_title: { value: "The user's now", type: "STRING" } });
  const overwrite = await tool(access, "update_todo", { id: taken, title: "Overwritten" });
  const remove = await tool(access, "delete_todo", { id: taken });
  check("a to-do the app has edited can be neither edited nor deleted", overwrite.isError && remove.isError && (await recordOf(taken)).fields.CD_title.value === "The user's now");
  await edit(taken, { CD_title: { value: "Soon the user's", type: "STRING" }, CD_modifiedAt: { value: Date.now() + 60_000, type: "TIMESTAMP" } });
  const undone = await tool(access, "update_todo", { id: taken, title: "Claude's again" });
  check("…until the user undoes that edit", !undone.isError && (await recordOf(taken)).fields.CD_title.value === "Claude's again", JSON.stringify(undone));
  const usersOwn = await tool(access, "delete_todo", { id: "22222222-2222-2222-2222-222222222222" });
  check("nor can the user's own", usersOwn.isError && /not created by Claude/.test(usersOwn.content[0].text));

  const ops = await (await fetch(`${MOCK}/__operations`)).json();
  check("the server never forces a write, and deleted once", ops.every((op) => ["create", "update", "delete"].includes(op)) && ops.filter((op) => op === "delete").length === 1, JSON.stringify(ops));
}

console.log("one connection at a time");
{
  const verifier2 = b64url(crypto.randomBytes(32));
  const again = await authorize(claude.client_id, "_owner123", { verifier: verifier2 });
  const code = new URL(again.location).searchParams.get("code");
  const second = await exchange(claude.client_id, code, verifier2);
  check("a second connection succeeds", second.status === 200);
  const old = await mcp(access, "tools/list", {});
  check("…and the first connection's token stops working", old.status === 401, `status ${old.status}`);
  const fresh = await mcp(second.body.access_token, "tools/list", {});
  check("the new one works", fresh.status === 200);

  console.log("session expiry");
  await fetch(`${MOCK}/__expire`, { method: "POST" });
  const expired = await tool(second.body.access_token, "list_todos");
  check("an ended iCloud session tells Claude to reconnect", expired.isError && /reconnect/i.test(expired.content[0].text), JSON.stringify(expired));
}

console.log("what a stranger can make the server spend");
{
  const verifier3 = b64url(crypto.randomBytes(32));
  const last = await authorize(claude.client_id, "_owner123", { verifier: verifier3 });
  const live = (await exchange(claude.client_id, new URL(last.location).searchParams.get("code"), verifier3)).body;

  const big = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping", params: { pad: "x".repeat(1_500_000) } });
  const chunked = await fetch(`${BASE}/mcp`, {
    method: "POST", duplex: "half",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${live.access_token}` },
    body: new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(big)); c.close(); } }),
  });
  check("an oversized body is refused even without a Content-Length", chunked.status === 413, `status ${chunked.status}`);

  const evil = encodeURIComponent("https://evil.example/client.json");
  const foreign = await fetch(`${BASE}/authorize?response_type=code&client_id=${evil}&redirect_uri=${encodeURIComponent(CLAUDE)}`, { redirect: "manual" });
  check("a client metadata URL on another host is refused unfetched", foreign.status === 400 && (await foreign.json()).error === "invalid_client");
  const foreignToken = await fetch(`${BASE}/token`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: `grant_type=refresh_token&refresh_token=x&client_id=${evil}` });
  check("…at the token endpoint too", foreignToken.status === 400 && (await foreignToken.json()).error === "invalid_client");

  // Registrations draw on a daily budget; everything here comes from one address.
  const statuses = [];
  for (let i = 0; i < 60; i++) statuses.push((await register([CLAUDE])).status);
  const admitted = statuses.filter((status) => status === 201).length;
  check("anonymous registrations stop at the daily budget", admitted > 0 && admitted < 60 && statuses.at(-1) === 429, `${admitted} admitted, last ${statuses.at(-1)}`);
  const consent = await fetch(`${BASE}/authorize?response_type=code&client_id=${claude.client_id}&redirect_uri=${encodeURIComponent(CLAUDE)}`, { redirect: "manual" });
  check("…and so do consent pages", consent.status === 429 && Number(consent.headers.get("retry-after")) > 0);
  check("…while the existing connection keeps working", (await mcp(live.access_token, "ping", {})).status === 200);
  const refreshed = await fetch(`${BASE}/token`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ grant_type: "refresh_token", refresh_token: live.refresh_token, client_id: claude.client_id }) });
  check("…and can still refresh its token", refreshed.status === 200, `status ${refreshed.status}`);
}

console.log(`\n${passed} checks passed`);

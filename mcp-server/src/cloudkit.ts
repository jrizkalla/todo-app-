import { DurableObject } from "cloudflare:workers";
import type { Env } from "./env";
import { type CKField, type CKRecord, ZONE_NAME } from "./records";

// CloudKit Web Services, signed in as the owner.
//
// The private database can only be read with a user's web auth token, and
// that token is single-use: Apple's documentation says every response carries
// a new one and the one just sent stops working. Two consequences shape this
// file:
//
// * The token lives in a Durable Object, not KV. KV is eventually consistent,
//   so a token written after one call could still read as the old one on the
//   next — which CloudKit would refuse.
// * Calls run strictly one at a time, through `queue`. Two in flight would
//   both send the same token, and whichever answered second would be holding
//   a token the first already spent.
//
// The same object keeps the record of which to-dos Claude created and what it
// last wrote to each, because what Claude may change depends on it and it must
// never read stale.
//
// Every update and delete names the version it read, so CloudKit refuses one
// aimed at a to-do that has changed since. There is no forced form of either.

const API = "https://api.apple-cloudkit.com/database/1";

export interface CloudKitResult {
  ok: boolean;
  status: number;
  body: any;
  /** The owner must sign in again: there is no token, or Apple refused it. */
  authRequired?: boolean;
  /** With `authRequired`: how the last session ended, if one did. */
  ended?: SessionEnd;
}

/** What a session did, kept so its end can be explained. Times are epoch milliseconds. */
export interface SessionJournal {
  signedInAt: number;
  /** Requests Apple accepted, the sign-in check included. */
  calls: number;
  /** How many of those answers carried a replacement token. */
  rotations: number;
  lastCallAt: number;
  /** Times a refused token was replaced by the sign-in token, which still worked. */
  recoveries?: number;
}

/** How a session ended: what Apple said to the request it refused. Never a token. */
export interface SessionEnd {
  at: number;
  path: string;
  status: number;
  code?: string;
  reason?: string;
  /** Whether the token from sign-in was tried as well, and refused too. */
  signInTokenRefused?: boolean;
  journal?: SessionJournal;
}

const duration = (ms: number) => {
  const minutes = Math.max(0, Math.round(ms / 60_000));
  if (minutes < 90) return `${minutes} min`;
  return minutes < 48 * 60 ? `${Math.round(minutes / 6) / 10} h` : `${Math.round(minutes / 144) / 10} days`;
};

/** One line saying how a session ended, for the owner and the logs. */
export function describeSessionEnd(end: SessionEnd): string {
  const said = `Apple answered HTTP ${end.status}${end.code ? ` ${end.code}` : ""}${end.reason ? ` (${end.reason.slice(0, 200)})` : ""} to ${end.path}`;
  const journal = end.journal;
  if (!journal) return `${said}.`;
  return `${said}, ${duration(end.at - journal.signedInAt)} after sign-in and ${duration(end.at - journal.lastCallAt)} after the last request that worked; ${journal.calls} requests had worked, ${journal.rotations} of them returning a new token${journal.recoveries ? `, and the sign-in token had rescued it ${journal.recoveries} times` : ""}.${end.signInTokenRefused ? " The token from sign-in was refused as well." : ""}`;
}

/** A request to one CloudKit endpoint, relative to the private database. */
export interface CloudKitCall {
  method: "GET" | "POST";
  /** e.g. `records/modify`, `changes/zone`, `users/current`. */
  path: string;
  body?: unknown;
}

/**
 * Encode a web auth token for a query string.
 *
 * Apple asks for `+`, `/` and `=` to be percent-encoded; `encodeURIComponent`
 * does that and everything else a token might contain.
 */
export function encodeToken(token: string): string {
  return encodeURIComponent(token);
}

/** The private-database URL for `path`, carrying the API token and, if given, the web auth token. */
export function cloudKitURL(env: Env, path: string, webAuthToken?: string): string {
  const base = `${env.CLOUDKIT_API_URL || API}/${env.CLOUDKIT_CONTAINER}/${env.CLOUDKIT_ENVIRONMENT}/private/${path}`;
  let url = `${base}?ckAPIToken=${encodeURIComponent(env.CLOUDKIT_API_TOKEN)}`;
  if (webAuthToken) url += `&ckWebAuthToken=${encodeToken(webAuthToken)}`;
  return url;
}

/**
 * The replacement token in a response, if there is one.
 *
 * Apple documents *that* a response carries the next token but not *where*,
 * and reports differ — so this looks in the JSON body under both names that
 * have been seen (`ckWebAuthToken`, `ckSession`) and in any header whose name
 * mentions the web auth token or session.
 */
export function rotatedToken(headers: Headers, body: unknown): string | undefined {
  if (body && typeof body === "object") {
    for (const key of ["ckWebAuthToken", "ckSession"]) {
      const value = (body as Record<string, unknown>)[key];
      if (typeof value === "string" && value.length > 0) return value;
    }
  }
  for (const [name, value] of headers) {
    const lower = name.toLowerCase();
    if ((lower.includes("webauthtoken") || lower.includes("web-auth-token") || lower.includes("cksession")) && value) {
      return value;
    }
  }
  return undefined;
}

export function isAuthFailure(status: number, body: unknown): boolean {
  const code = (body as { serverErrorCode?: unknown } | undefined)?.serverErrorCode;
  return status === 421 || status === 401 || code === "AUTHENTICATION_REQUIRED" || code === "AUTHENTICATION_FAILED";
}

/**
 * Ask CloudKit where the owner should sign in.
 *
 * An unauthenticated request for the current user is refused with a
 * `redirectURL` to Apple's sign-in page; after signing in there, Apple sends
 * the browser to the API token's sign-in callback with `ckWebAuthToken`.
 */
export async function signInURL(env: Env): Promise<string> {
  const response = await fetch(cloudKitURL(env, "users/current"));
  const body = (await response.json().catch(() => ({}))) as { redirectURL?: string; reason?: string };
  if (!body.redirectURL) {
    throw new Error(`CloudKit did not return a sign-in URL (HTTP ${response.status}${body.reason ? `: ${body.reason}` : ""}). Check CLOUDKIT_API_TOKEN, CLOUDKIT_CONTAINER and CLOUDKIT_ENVIRONMENT.`);
  }
  return body.redirectURL;
}

export class CloudKitGateway extends DurableObject<Env> {
  private queue: Promise<unknown> = Promise.resolve();

  /** Run `work` after every call already queued, never alongside one. */
  private serialized<T>(work: () => Promise<T>): Promise<T> {
    const run = this.queue.then(work, work);
    this.queue = run.catch(() => undefined);
    return run;
  }

  /**
   * Send one request with `token`, returning the result and the token to use
   * next. Does not touch storage.
   */
  private async send(call: CloudKitCall, token: string): Promise<{ result: CloudKitResult; next?: string }> {
    const response = await fetch(cloudKitURL(this.env, call.path, token), {
      method: call.method,
      headers: call.body === undefined ? undefined : { "Content-Type": "application/json" },
      body: call.body === undefined ? undefined : JSON.stringify(call.body),
    });
    const text = await response.text();
    let body: any = {};
    try {
      body = text ? JSON.parse(text) : {};
    } catch {
      body = { reason: text.slice(0, 500) };
    }
    const next = rotatedToken(response.headers, body);
    if (!next) {
      // Names only, never values: enough to see where Apple put the new
      // token if this ever stops finding it.
      console.log("CloudKit response carried no rotated token; headers:", [...response.headers.keys()].join(", "));
    }
    const authRequired = isAuthFailure(response.status, body);
    return { result: { ok: response.ok && !authRequired, status: response.status, body, authRequired }, next };
  }

  /** Call CloudKit as the owner. */
  async call(call: CloudKitCall): Promise<CloudKitResult> {
    return this.serialized(async () => {
      const token = await this.ctx.storage.get<string>("webAuthToken");
      if (!token) {
        return { ok: false, status: 421, body: {}, authRequired: true, ended: await this.ctx.storage.get<SessionEnd>("sessionEnded") };
      }

      let { result, next } = await this.send(call, token);
      let journal = await this.ctx.storage.get<SessionJournal>("session");

      // A replacement token turned out to stop working within hours, long
      // before the two weeks the sign-in was good for. The token Apple issued
      // at sign-in is kept for that case and tried before giving up.
      let signInTokenRefused: boolean | undefined;
      if (result.authRequired) {
        const original = await this.ctx.storage.get<string>("signInToken");
        if (original && original !== token) {
          const second = await this.send(call, original);
          if (second.result.authRequired) {
            signInTokenRefused = true;
          } else {
            console.warn("The iCloud token was refused; the sign-in token still works.");
            ({ result, next } = second);
            next ??= original;
            if (journal) journal = { ...journal, recoveries: (journal.recoveries ?? 0) + 1 };
          }
        }
      }

      if (result.authRequired) {
        // The session ended (it lasts two weeks at most). Keep nothing that
        // could be mistaken for a working token — but keep what Apple said,
        // so an end that came early can be explained.
        const ended: SessionEnd = {
          at: Date.now(),
          path: call.path,
          status: result.status,
          code: typeof result.body?.serverErrorCode === "string" ? result.body.serverErrorCode : undefined,
          reason: typeof result.body?.reason === "string" ? result.body.reason : undefined,
          signInTokenRefused,
          journal,
        };
        console.warn("The iCloud session ended:", describeSessionEnd(ended));
        await this.ctx.storage.put("sessionEnded", ended);
        await this.ctx.storage.delete("webAuthToken");
        await this.ctx.storage.delete("signInToken");
        return { ...result, ended };
      }
      if (next) await this.ctx.storage.put("webAuthToken", next);
      if (journal) {
        await this.ctx.storage.put("session", { ...journal, calls: journal.calls + 1, rotations: journal.rotations + (next ? 1 : 0), lastCallAt: Date.now() });
      }
      return result;
    });
  }

  /**
   * Check a freshly issued token, and adopt it only if it belongs to the owner.
   *
   * The token arrives at a public callback URL, so anyone could present one
   * for *their own* iCloud account. It replaces the stored token only when
   * CloudKit says it is `expectedOwner`'s — otherwise it is dropped unused.
   */
  async verifyAndAdopt(token: string, expectedOwner: string): Promise<{ userRecordName?: string; adopted: boolean; error?: string }> {
    return this.serialized(async () => {
      const { result, next } = await this.send({ method: "GET", path: "users/current" }, token);
      const userRecordName = typeof result.body?.userRecordName === "string" ? result.body.userRecordName : undefined;
      if (!result.ok || !userRecordName) {
        return { adopted: false, error: result.body?.reason ?? `HTTP ${result.status}` };
      }
      const adopted = expectedOwner !== "" && constantTimeEqual(userRecordName, expectedOwner);
      if (adopted) {
        await this.ctx.storage.put("webAuthToken", next ?? token);
        await this.ctx.storage.put("signInToken", token);
        const now = Date.now();
        await this.ctx.storage.put("session", { signedInAt: now, calls: 1, rotations: next ? 1 : 0, lastCallAt: now } satisfies SessionJournal);
        await this.ctx.storage.delete("sessionEnded");
      }
      return { userRecordName, adopted };
    });
  }

  /**
   * Use the session, so it is never idle for long. Run on a schedule: a
   * session left alone for some hours was refused, and if one still ends,
   * this narrows down when to the schedule's interval.
   */
  async keepAlive(): Promise<void> {
    if (await this.hasSession()) await this.call({ method: "GET", path: "users/current" });
  }

  async hasSession(): Promise<boolean> {
    return (await this.ctx.storage.get<string>("webAuthToken")) !== undefined;
  }

  // MARK: Ownership

  /** Note that Claude created the to-do with this `uuid`, and the fingerprint of what it wrote. */
  async recordCreation(todoID: string, fingerprint: string): Promise<void> {
    const id = todoID.toUpperCase();
    await this.ctx.storage.put({ [`created:${id}`]: Date.now(), [`written:${id}`]: [fingerprint] });
  }

  /**
   * Note the fingerprint of a version Claude is about to write.
   *
   * Kept beside the last one until `settleWrite`, because the write may be
   * refused, or land without the server hearing of it.
   */
  async recordWrite(todoID: string, fingerprint: string): Promise<void> {
    const key = `written:${todoID.toUpperCase()}`;
    const earlier = (await this.ctx.storage.get<string[]>(key)) ?? [];
    await this.ctx.storage.put(key, [...earlier, fingerprint].slice(-FINGERPRINTS_KEPT));
  }

  /**
   * Note that a write landed, so its version is now the only one of Claude's.
   *
   * The earlier ones are dropped: a to-do that reads like one of them again is
   * one where the user changed Claude's edit back.
   */
  async settleWrite(todoID: string, fingerprint: string): Promise<void> {
    await this.ctx.storage.put(`written:${todoID.toUpperCase()}`, [fingerprint]);
  }

  /**
   * Start keeping track of to-dos Claude created before fingerprints were,
   * given the fingerprint each has now. One already tracked is left alone.
   */
  async adoptTodos(fingerprints: Record<string, string>): Promise<void> {
    const tracked = await this.writtenByClaude(Object.keys(fingerprints));
    const entries = Object.entries(fingerprints).filter(([id]) => !tracked[id.toUpperCase()]);
    // storage.put takes at most 128 pairs at a time.
    for (let i = 0; i < entries.length; i += 128) {
      await this.ctx.storage.put(Object.fromEntries(entries.slice(i, i + 128).map(([id, print]) => [`written:${id.toUpperCase()}`, [print]])));
    }
  }

  /** Drop what is kept about a to-do that was deleted. */
  async forgetTodo(todoID: string): Promise<void> {
    const id = todoID.toUpperCase();
    await this.ctx.storage.delete([`created:${id}`, `written:${id}`]);
  }

  /** Which of these to-do ids Claude created. */
  async createdByClaude(todoIDs: string[]): Promise<string[]> {
    const found = await this.lookUp("created:", todoIDs);
    return todoIDs.filter((id) => found.has(id.toUpperCase()));
  }

  /** The fingerprints of what Claude last wrote to each of these to-dos, by uppercase id. */
  async writtenByClaude(todoIDs: string[]): Promise<Record<string, string[]>> {
    return Object.fromEntries(await this.lookUp<string[]>("written:", todoIDs));
  }

  /** What is stored under `prefix` for each id, by uppercase id. */
  private async lookUp<T>(prefix: string, todoIDs: string[]): Promise<Map<string, T>> {
    const keys = todoIDs.map((id) => prefix + id.toUpperCase());
    const found = new Map<string, T>();
    // storage.get takes at most 128 keys at a time.
    for (let i = 0; i < keys.length; i += 128) {
      const batch = await this.ctx.storage.get<T>(keys.slice(i, i + 128));
      for (const [key, value] of batch) found.set(key.slice(prefix.length), value);
    }
    return found;
  }

  // MARK: Anonymous budget

  private budget?: AnonymousBudget;

  /**
   * Count one registration or consent request from `address` against today's
   * budget (see gate.ts). "limited" is this address's share used up; "spent"
   * is the whole day's.
   *
   * Kept here rather than in KV because KV writes are what it protects, and
   * because a counter has to read its own last write.
   */
  async admitAnonymous(address: string): Promise<"ok" | "limited" | "spent"> {
    const day = new Date().toISOString().slice(0, 10);
    if (!this.budget) {
      const stored = await this.ctx.storage.get<AnonymousBudget>("anonymousBudget");
      this.budget ??= stored ?? { day, total: 0, byAddress: {} };
    }
    if (this.budget.day !== day) this.budget = { day, total: 0, byAddress: {} };
    const budget = this.budget;
    if (budget.total >= ANONYMOUS_DAILY_LIMIT) return "spent";
    if ((budget.byAddress[address] ?? 0) >= ANONYMOUS_DAILY_LIMIT_PER_ADDRESS) return "limited";
    budget.total += 1;
    budget.byAddress[address] = (budget.byAddress[address] ?? 0) + 1;
    await this.ctx.storage.put("anonymousBudget", budget);
    return "ok";
  }
}

/** How many versions of a to-do are kept while writes to it are unsettled. */
const FINGERPRINTS_KEPT = 8;

/**
 * Registrations and consent requests admitted per UTC day, in all and from
 * one address. Each costs at most one KV write, so the total bounds what
 * strangers can take from the day's KV write allowance; connecting once uses
 * three.
 */
export const ANONYMOUS_DAILY_LIMIT = 300;
export const ANONYMOUS_DAILY_LIMIT_PER_ADDRESS = 40;

interface AnonymousBudget {
  day: string;
  total: number;
  byAddress: Record<string, number>;
}

/**
 * Whether `downloadURL` is on iCloud's asset hosts — the only place an
 * asset's contents are fetched from.
 */
export function isAssetURL(downloadURL: string): boolean {
  try {
    const url = new URL(downloadURL);
    return url.protocol === "https:" && /(^|\.)icloud-content\.com(\.cn)?$/.test(url.hostname.toLowerCase());
  } catch {
    return false;
  }
}

export function constantTimeEqual(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  let difference = left.length ^ right.length;
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    difference |= (left[i] ?? 0) ^ (right[i] ?? 0);
  }
  return difference === 0;
}

/** What callers use of the gateway over RPC. */
export interface Gateway {
  call(call: CloudKitCall): Promise<CloudKitResult>;
  verifyAndAdopt(token: string, expectedOwner: string): Promise<{ userRecordName?: string; adopted: boolean; error?: string }>;
  hasSession(): Promise<boolean>;
  keepAlive(): Promise<void>;
  recordCreation(todoID: string, fingerprint: string): Promise<void>;
  recordWrite(todoID: string, fingerprint: string): Promise<void>;
  settleWrite(todoID: string, fingerprint: string): Promise<void>;
  adoptTodos(fingerprints: Record<string, string>): Promise<void>;
  forgetTodo(todoID: string): Promise<void>;
  createdByClaude(todoIDs: string[]): Promise<string[]>;
  writtenByClaude(todoIDs: string[]): Promise<Record<string, string[]>>;
  admitAnonymous(address: string): Promise<"ok" | "limited" | "spent">;
}

/**
 * The single gateway object: there is one owner, so one session.
 *
 * Typed as `Gateway` rather than the stub's generated RPC type, whose
 * recursive serialization types are too deep for the compiler with a
 * `body: any` in the result.
 */
export function gateway(env: Env): Gateway {
  return env.CLOUDKIT.get(env.CLOUDKIT.idFromName("owner")) as unknown as Gateway;
}

// MARK: - Zone access

export class CloudKitAuthError extends Error {
  constructor(ended?: SessionEnd) {
    super(
      "The connection to iCloud has expired. Disconnect and reconnect the TODO connector in Claude, and sign in with Apple again (tick “Keep me signed in” so it lasts two weeks)." +
        (ended ? ` How it ended: ${describeSessionEnd(ended)}` : ""),
    );
  }
}

export class CloudKitError extends Error {}

/** The record changed since it was read: its change tag no longer matches. */
export class CloudKitConflictError extends CloudKitError {}

/** The operations the tools need, over a gateway. Split out so tests can fake it. */
export interface TodoStoreBackend {
  fetchRecords(recordTypes: string[]): Promise<CKRecord[]>;
  createRecord(record: CKRecord): Promise<CKRecord>;
  /**
   * Change only the given fields of an existing record. `recordChangeTag` is
   * the version that was read; a newer one on the server is a conflict.
   */
  updateRecord(recordName: string, recordChangeTag: string, fields: Record<string, CKField>): Promise<CKRecord>;
  /** Delete one record, for good. Refused as a conflict if it changed since `recordChangeTag`. */
  deleteRecord(recordName: string, recordChangeTag: string): Promise<void>;
  recordCreation(todoID: string, fingerprint: string): Promise<void>;
  recordWrite(todoID: string, fingerprint: string): Promise<void>;
  settleWrite(todoID: string, fingerprint: string): Promise<void>;
  adoptTodos(fingerprints: Record<string, string>): Promise<void>;
  forgetTodo(todoID: string): Promise<void>;
  createdByClaude(todoIDs: string[]): Promise<string[]>;
  writtenByClaude(todoIDs: string[]): Promise<Record<string, string[]>>;
  /** Download an asset's contents, for a long text field the mirror moved out of the record. */
  fetchAsset(downloadURL: string): Promise<string | undefined>;
}

export function cloudKitBackend(env: Env): TodoStoreBackend {
  const stub = gateway(env);
  const zoneID = { zoneName: ZONE_NAME };

  async function call(call: CloudKitCall): Promise<any> {
    const result = await stub.call(call);
    if (result.authRequired) throw new CloudKitAuthError(result.ended);
    if (!result.ok) {
      const reason = result.body?.reason ?? result.body?.serverErrorCode ?? `HTTP ${result.status}`;
      throw new CloudKitError(`iCloud refused the request: ${reason}`);
    }
    return result.body;
  }

  return {
    async fetchRecords(recordTypes) {
      // Zone changes from no sync token is "everything in the zone". Unlike a
      // query, it needs no queryable indexes — and the mirror's record types
      // have none, since the app itself never queries CloudKit.
      const records: CKRecord[] = [];
      let syncToken: string | undefined;
      for (let page = 0; page < 200; page++) {
        const body = await call({
          method: "POST",
          path: "changes/zone",
          body: {
            zones: [{ zoneID, ...(syncToken ? { syncToken } : {}), desiredRecordTypes: recordTypes, resultsLimit: 200 }],
          },
        });
        const zone = body?.zones?.[0];
        if (zone?.serverErrorCode) throw new CloudKitError(`iCloud refused the zone read: ${zone.reason ?? zone.serverErrorCode}`);
        for (const record of (zone?.records ?? []) as CKRecord[]) {
          if (!record.deleted && (!record.recordType || recordTypes.includes(record.recordType))) records.push(record);
        }
        if (!zone?.moreComing) return records;
        syncToken = zone.syncToken;
      }
      throw new CloudKitError("The iCloud zone is too large to read in one go.");
    },

    async createRecord(record) {
      const body = await call({
        method: "POST",
        path: "records/modify",
        body: { zoneID, atomic: true, operations: [{ operationType: "create", record }] },
      });
      const saved = body?.records?.[0] as CKRecord | undefined;
      if (!saved || saved.serverErrorCode) {
        throw new CloudKitError(`iCloud did not save the to-do: ${saved?.reason ?? saved?.serverErrorCode ?? "no record returned"}`);
      }
      return saved;
    },

    async updateRecord(recordName, recordChangeTag, fields) {
      // "update" changes only the fields sent and requires the change tag, so a
      // to-do edited on a device since it was read is refused, not overwritten.
      const body = await call({
        method: "POST",
        path: "records/modify",
        body: { zoneID, atomic: true, operations: [{ operationType: "update", record: { recordName, recordChangeTag, fields } }] },
      });
      const saved = body?.records?.[0] as CKRecord | undefined;
      if (saved?.serverErrorCode === "CONFLICT") throw new CloudKitConflictError("The to-do changed in iCloud while it was being updated.");
      if (!saved || saved.serverErrorCode) {
        throw new CloudKitError(`iCloud did not update the to-do: ${saved?.reason ?? saved?.serverErrorCode ?? "no record returned"}`);
      }
      return saved;
    },

    async deleteRecord(recordName, recordChangeTag) {
      // "delete", not "forceDelete": the change tag makes CloudKit refuse it
      // if a device has changed the to-do since it was read.
      const body = await call({
        method: "POST",
        path: "records/modify",
        body: { zoneID, atomic: true, operations: [{ operationType: "delete", record: { recordName, recordChangeTag } }] },
      });
      const deleted = body?.records?.[0] as CKRecord | undefined;
      if (deleted?.serverErrorCode === "CONFLICT") throw new CloudKitConflictError("The to-do changed in iCloud while it was being deleted.");
      if (!deleted || deleted.serverErrorCode) {
        throw new CloudKitError(`iCloud did not delete the to-do: ${deleted?.reason ?? deleted?.serverErrorCode ?? "no record returned"}`);
      }
    },

    recordCreation: (todoID, fingerprint) => stub.recordCreation(todoID, fingerprint),
    recordWrite: (todoID, fingerprint) => stub.recordWrite(todoID, fingerprint),
    settleWrite: (todoID, fingerprint) => stub.settleWrite(todoID, fingerprint),
    adoptTodos: (fingerprints) => stub.adoptTodos(fingerprints),
    forgetTodo: (todoID) => stub.forgetTodo(todoID),
    createdByClaude: (todoIDs) => stub.createdByClaude(todoIDs),
    writtenByClaude: (todoIDs) => stub.writtenByClaude(todoIDs),

    async fetchAsset(downloadURL) {
      // The URL comes out of a record, so it is data: fetched only from
      // iCloud's asset hosts, never wherever a record happens to point.
      if (!isAssetURL(downloadURL)) {
        let host = "an unreadable URL";
        try {
          host = new URL(downloadURL).host;
        } catch {}
        console.warn("Skipped a notes asset that is not on an iCloud asset host:", host);
        return undefined;
      }
      const response = await fetch(downloadURL.replace("${f}", "asset"));
      return response.ok ? response.text() : undefined;
    },
  };
}

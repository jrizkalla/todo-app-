# TODO MCP server

A remote [MCP](https://modelcontextprotocol.io) server that lets Claude read and add to-dos in the TODO app, and change the ones it added. It runs on Cloudflare Workers and reaches your data through **CloudKit Web Services** (the HTTP API that CloudKit JS wraps), signed in to your iCloud account. It works whether or not any of your devices is on: Claude reads and writes iCloud, and your devices pick up changes the next time they sync.

## What Claude can do

| Tool | |
|---|---|
| `list_todos` | Every to-do with all its metadata, filtered by list (inbox, today, this week, logbook…), space, project, or text |
| `get_todo` | One to-do, with its subtasks and parent chain |
| `list_spaces` | Spaces and their projects, for filing new to-dos |
| `create_todo` | **One** to-do per call. There is no bulk form, unknown arguments are rejected, and JSON-RPC batches are refused |
| `update_todo` | Changes a to-do **only Claude has touched**: title, notes, dates, week, duration, space, parent, project or not, and state, including completing and reopening |
| `delete_todo` | Permanently deletes a to-do **only Claude has touched**, once it has no subtasks |
| `cancel_todo` | Marks a to-do Claude created as cancelled, the way the app's Cancel does, even if you have edited it since. Only once its subtasks are resolved. Repeating to-dos are left to you |

Claude can never change a to-do you made.

### When a to-do stops being Claude's

A to-do Claude created is Claude's to change until the app edits it. Then it is yours, unless you undo the edit: Claude can still cancel it, which leaves it in your Logbook, but not edit or delete it. `editable_by_claude` says which it is.

The server keeps a fingerprint of the content it last wrote. If what is in iCloud matches, the to-do is as Claude left it.

- **These make it yours:** any change to its text, dates, state, place, color or repeat, and having a reminder. So does the app itself moving an unfinished to-do out of a week that has ended.
- **Undoing gives it back.** Once it reads as Claude left it, it is Claude's again, whether you used Undo (a delete included) or put it back by hand. Changing Claude's own edit back to what was there before is not an undo; that is your edit.
- **These don't make it yours:** looking at it, the app's summary of its notes, dragging it or its neighbors into another order, and adding a subtask. A subtask you add is yours, though, and Claude can't delete the to-do while it has one.
- **Older to-dos.** For one Claude created before the server kept fingerprints, there is nothing to compare. If it is open, has no reminder, and hasn't been modified since it was created, the server takes it as Claude's and starts keeping its fingerprint. Any other is yours, and Claude can only cancel it.

The server only sees what has reached iCloud. An edit made on a device that hasn't synced yet can't protect the to-do.

## Who can connect

Access requires all of these:

1. **Claude's OAuth callback.** Clients may only register or authorize with `https://claude.ai/api/mcp/auth_callback` or `https://claude.com/api/mcp/auth_callback` (`ALLOWED_REDIRECT_URIS`), so codes and tokens can only be delivered to Claude.
2. **Your consent**, on a page the OAuth library binds to your browser so it can't be forged or framed.
3. **Your Apple ID.** You sign in to iCloud with Apple, and the server checks that the signed-in account's user record name is `OWNER_USER_RECORD_NAME`. Any other Apple ID is refused, and its token is thrown away unused.
4. **One connection at a time.** Each successful connection revokes every earlier one.

What the server can't see is *which* Claude account is connecting, because Claude doesn't tell it. Access is bound to whoever can sign in to your Apple ID, and connecting your Claude account disconnects any other.

Tokens, codes and client secrets are stored only as hashes. The CloudKit session lives in a Durable Object, not in KV or the OAuth grant.

### What a stranger can make it spend

The OAuth endpoints answer anyone, so what they do for someone who has proven nothing is bounded ([`src/gate.ts`](src/gate.ts)):

- **Registrations and consent pages draw on a daily budget**: 300 a day in all, 40 from one address (an IPv6 /64 counts as one). Each writes to KV, and the free plan's daily KV write allowance is small. Without the budget, a loop of anonymous requests could use it up and stop your token refreshes. Past the budget those requests get a 429 until midnight UTC. An existing connection keeps working and refreshing. Only *new* connections wait, so if you ever see "Too many connection attempts today" while reconnecting, someone spent the budget.
- **Client metadata is fetched only from Claude's hosts.** A client id that is a URL makes the server fetch it. Any URL not on a host in `ALLOWED_REDIRECT_URIS` is refused without a fetch.
- **Request bodies are capped at 1 MB**, counted as they arrive, not by `Content-Length`.
- **Note assets are fetched only from iCloud's asset hosts** (`*.icloud-content.com`), never wherever a record points.

## Setup

You need a Cloudflare account (the free plan is enough) and access to the app's container in [CloudKit Console](https://icloud.developer.apple.com/dashboard), the same Apple Developer membership the app's iCloud sync uses.

Run everything from this directory:

```bash
cd mcp-server && npm install
```

### 1. Deploy once to get the URL

```bash
npx wrangler login
```

```bash
npx wrangler kv namespace create OAUTH_KV
```

Paste the printed `id` into `wrangler.jsonc` under `kv_namespaces`, then deploy:

```bash
npx wrangler deploy
```

It prints the Worker's URL, like `https://todo-mcp.<your-subdomain>.workers.dev`. Set that as `PUBLIC_URL` in `wrangler.jsonc` (no trailing slash). Until that and the API token are set, the Worker answers every request with a 503 that says what's missing.

### 2. Create the CloudKit API token

In CloudKit Console, open **iCloud.johnrizkalla.app.todo** → **Development** (or Production, see below) → **Tokens & Keys** → **API Tokens** → **+**:

- **Sign in Callback:** URL Redirect, `<PUBLIC_URL>/apple/callback`
- **Allowed Origins:** any domain. The server calls CloudKit server-side, so there's no browser origin to restrict.

Store the token as a secret and deploy again:

```bash
npx wrangler secret put CLOUDKIT_API_TOKEN
```

```bash
npx wrangler deploy
```

### 3. Connect Claude

In Claude, go to **Settings → Connectors → Add custom connector** and enter `<PUBLIC_URL>/mcp`. Claude opens the consent page. Choose **Continue with Apple** and sign in. Tick **Keep me signed in**, otherwise the session lasts only 30 minutes.

The first time, no owner is configured, so the server admits nobody and instead shows your iCloud **user record name**. Set it:

```bash
npx wrangler secret put OWNER_USER_RECORD_NAME
```

Then connect again from Claude. From then on only that Apple ID is accepted.

## Things to know

- **Reconnect every two weeks.** Apple's web sign-in lasts at most two weeks (with "Keep me signed in"). When it ends, the tools tell Claude to reconnect. Disconnect and reconnect the connector and sign in again. A session left unused for some hours was refused by Apple, so a cron trigger uses it every 15 minutes, and a refused token is retried with the one from sign-in. If it still ends sooner, the tool's error says how: what Apple answered, how long after sign-in, and how many requests had worked. The same line is in the Worker's logs.
- **Development vs. production.** Builds you run from Xcode sync to CloudKit's *development* environment, which is the default here. If you install from TestFlight or the App Store, set `CLOUDKIT_ENVIRONMENT` to `production` and create the API token in the Production environment.
- **Time zone.** Dates are read and written in `TIME_ZONE` (America/Denver, from your Mac). Set `WEEK_STARTS_ON_MONDAY` to match the app's setting.
- **Lists are close to, not identical to, the app's.** The app's list rules live in Swift. Here, "today" is work scheduled or due today plus anything overdue, "anytime" is filed work with no date, and Focus filters don't apply. `list_todos` documents each list for Claude.
- **Changes are updates, not rewrites.** An edit sends only the fields that differ. Every edit, cancel and delete names the version it read, so if the to-do changed on a device in the meantime CloudKit refuses it, and the server re-reads and re-checks before trying once more.
- **Each call reads the whole zone.** That's fine for a personal to-do list. If it grows large, cache it with a sync token.

## How it maps to the app's data

SwiftData syncs through `NSPersistentCloudKitContainer`, which stores each model as a `CD_<Entity>` record in the private database's `com.apple.coredata.cloudkit.zone`, with fields named `CD_<property>`. [`src/records.ts`](src/records.ts) is the only file that knows those names. **If you add, rename or remove a stored property on `Todo`, `Space` or `Reminder`, update it there.** A new non-optional property in particular must be written by `encodeNewTodo`, or devices may fail to import to-dos Claude creates. One that you can edit in the app must be added to `fingerprint`, or Claude won't notice that you did. Changing what `fingerprint` covers makes every earlier to-do of Claude's count as edited.

## Development

```bash
npm test
```

```bash
npm run e2e
```

`npm test` runs unit tests for the tools, protocol, dates and record encoding. `npm run e2e` runs the real Worker under `wrangler dev` against a mock CloudKit ([`test/e2e/mock-cloudkit.mjs`](test/e2e/mock-cloudkit.mjs)) and drives the full OAuth flow and every tool. The mock enforces single-use tokens the way Apple documents them, checks change tags on updates and deletes, and refuses the forced forms of both.

## Not yet verified against Apple

The mock follows Apple's documentation, but these points can only be confirmed against real iCloud. They're the first things to check if something fails:

- **Where the rotated token arrives.** Apple says every response carries a new web-auth token and the old one stops working, but not which field holds it. `rotatedToken` in `src/cloudkit.ts` checks the body (`ckWebAuthToken`, `ckSession`) and any matching header. If calls start failing with "reconnect" after the first one, `npx wrangler tail` logs the response header *names* (never values) to show where it went.
- **Where long notes are downloaded from.** A note too long for a record is stored as an asset, and the server downloads it only from `*.icloud-content.com`. If a long note reads as empty, `npx wrangler tail` logs the host that was skipped. Add it to `isAssetURL` in `src/cloudkit.ts` if it is Apple's.
- **Devices importing Claude's records.** A record created over the web API must look exactly like one the app wrote. The server copies field types, including whether relationships are strings or references, from your existing records. After the first `create_todo`, check that the to-do appears on a device, after the first `cancel_todo`, that it moves to the Logbook there, and after the first `delete_todo`, that it disappears.
- **Clearing a field.** `update_todo` clears a date or a parent by sending the field as null. Apple's documentation doesn't spell this out for updates. After the first cleared date, check that it is gone on a device too.

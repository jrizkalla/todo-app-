import { CloudKitAuthError, CloudKitError } from "./cloudkit";
import { readLimited } from "./gate";
import { ToolError, type TodoTools, toolDefinitions, toolNames } from "./tools";

// The Model Context Protocol over Streamable HTTP, statelessly: one JSON-RPC
// message per POST, answered with one JSON body (or 202 for a notification).
// This server offers tools only, so it needs no session, no server-to-client
// stream, and no resources or prompts.

export const supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"];

export const instructions =
  "This server is the user's to-do app, read and written through their iCloud. You can read every to-do " +
  "with all of its metadata and create to-dos one at a time. A to-do you created stays yours to edit, " +
  "complete, move, or delete until the user edits it in the app (editable_by_claude is true). After that it " +
  "is theirs, and you can only mark it as cancelled (created_by_claude is true). You cannot change the " +
  "user's own to-dos. Use list_spaces to find where to file a new to-do. " +
  "Dates are in the user's time zone; list_todos reports the current time as as_of. A change reaches the " +
  "user's devices when they next sync with iCloud.";

type Reply = { kind: "json"; body: unknown } | { kind: "accepted" };

const result = (id: unknown, value: unknown) => ({ jsonrpc: "2.0", id, result: value });
const failure = (id: unknown, code: number, message: string) => ({ jsonrpc: "2.0", id, error: { code, message } });

export async function handleMessage(message: unknown, tools: TodoTools): Promise<Reply> {
  // Batches are refused outright. MCP dropped them in 2025-06-18, and a batch
  // is also a way to put many create_todo calls in one request — the bulk
  // creation this server is designed not to offer.
  if (Array.isArray(message)) {
    return { kind: "json", body: failure(null, -32600, "Batch requests are not supported. Send one JSON-RPC message per request.") };
  }
  if (!message || typeof message !== "object") {
    return { kind: "json", body: failure(null, -32600, "A JSON-RPC message must be an object.") };
  }
  const object = message as Record<string, unknown>;
  const method = object.method;
  if (typeof method !== "string") {
    if ("result" in object || "error" in object) return { kind: "accepted" };
    return { kind: "json", body: failure(object.id ?? null, -32600, "Missing method.") };
  }
  // No id: a notification, which never gets a reply.
  if (object.id === undefined || object.id === null) return { kind: "accepted" };
  const id = object.id;
  const params = (object.params && typeof object.params === "object" ? object.params : {}) as Record<string, unknown>;

  switch (method) {
    case "initialize": {
      const requested = typeof params.protocolVersion === "string" ? params.protocolVersion : undefined;
      const version = requested && supportedProtocolVersions.includes(requested) ? requested : supportedProtocolVersions[0];
      return {
        kind: "json",
        body: result(id, {
          protocolVersion: version,
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: "todo", title: "TODO", version: "1.0.0" },
          instructions,
        }),
      };
    }
    case "ping":
      return { kind: "json", body: result(id, {}) };
    case "tools/list":
      return { kind: "json", body: result(id, { tools: toolDefinitions }) };
    case "tools/call":
      return { kind: "json", body: await callTool(id, params, tools) };
    default:
      return { kind: "json", body: failure(id, -32601, `Method not found: ${method}`) };
  }
}

async function callTool(id: unknown, params: Record<string, unknown>, tools: TodoTools) {
  const name = params.name;
  if (typeof name !== "string") return failure(id, -32602, "tools/call needs a tool name.");
  if (!toolNames.has(name)) return failure(id, -32602, `Unknown tool: ${name}`);
  const args = params.arguments ?? {};
  if (typeof args !== "object" || Array.isArray(args) || args === null) {
    return failure(id, -32602, "Tool arguments must be an object.");
  }

  // Tool failures are results, not protocol errors: the spec routes them back
  // to the model with isError so it can read the reason and try again.
  try {
    const output = await tools.call(name, args as Record<string, unknown>);
    return result(id, {
      content: [{ type: "text", text: JSON.stringify(output, null, 2) }],
      structuredContent: output,
      isError: false,
    });
  } catch (error) {
    if (error instanceof ToolError || error instanceof CloudKitAuthError || error instanceof CloudKitError) {
      return result(id, { content: [{ type: "text", text: error.message }], isError: true });
    }
    console.error("Tool failed", name, error);
    return result(id, { content: [{ type: "text", text: "The tool failed unexpectedly." }], isError: true });
  }
}

/** The `/mcp` endpoint, behind the OAuth provider's token check. */
export async function handleMCPRequest(request: Request, tools: TodoTools): Promise<Response> {
  if (request.method !== "POST") {
    // GET would open a server-to-client stream and DELETE would end a session;
    // this server has neither, which the spec allows.
    return new Response("Only POST is supported.", { status: 405, headers: { Allow: "POST" } });
  }
  const body = await readLimited(request);
  if (!body) return new Response("Body too large.", { status: 413 });

  let message: unknown;
  try {
    message = JSON.parse(new TextDecoder().decode(body));
  } catch {
    return Response.json(failure(null, -32700, "Parse error: the body is not JSON."), { status: 400 });
  }
  const reply = await handleMessage(message, tools);
  if (reply.kind === "accepted") return new Response(null, { status: 202 });
  return Response.json(reply.body);
}

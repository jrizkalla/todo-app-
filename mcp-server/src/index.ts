import { OAuthProvider } from "@cloudflare/workers-oauth-provider";
import { appleCallback, showConsent, submitConsent } from "./auth";
import { cloudKitBackend, gateway } from "./cloudkit";
import { type Env, allowedRedirectURIs } from "./env";
import { refuseForeignClient, refuseOverBudget } from "./gate";
import { handleMCPRequest } from "./mcp";
import { TodoTools } from "./tools";

export { CloudKitGateway } from "./cloudkit";

// The Worker: an OAuth 2.1 authorization server for Claude, and the MCP
// endpoint it protects. Requests to /mcp reach `apiHandler` only with a valid
// access token; everything else — /authorize and Apple's callback — is
// `defaultHandler`. Discovery, token, registration and revocation endpoints
// are the library's.

const apiHandler = {
  async fetch(request: Request, env: Env): Promise<Response> {
    const tools = new TodoTools(cloudKitBackend(env), {
      timeZone: env.TIME_ZONE,
      weekStartsOnMonday: env.WEEK_STARTS_ON_MONDAY === "true",
    });
    return handleMCPRequest(request, tools);
  },
};

const defaultHandler = {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/authorize" && request.method === "GET") return showConsent(request, env);
    if (url.pathname === "/authorize" && request.method === "POST") return submitConsent(request, env);
    if (url.pathname === "/apple/callback" && request.method === "GET") return appleCallback(request, env);
    if (url.pathname === "/") return new Response("TODO MCP server. Add it in Claude as a custom connector at /mcp.\n");
    return new Response("Not found.\n", { status: 404 });
  },
};

/** Refuse to configure a Worker that is missing what its security depends on. */
function configurationProblem(env: Env): string | undefined {
  if (!env.PUBLIC_URL || env.PUBLIC_URL === "SET ME") return "PUBLIC_URL is not set in wrangler.jsonc.";
  if (!env.CLOUDKIT_API_TOKEN) return "The CLOUDKIT_API_TOKEN secret is not set.";
  if (allowedRedirectURIs(env).size === 0) return "ALLOWED_REDIRECT_URIS is empty.";
  return undefined;
}

let cached: { key: string; provider: OAuthProvider<Env> } | undefined;

function provider(env: Env): OAuthProvider<Env> {
  const origin = env.PUBLIC_URL.replace(/\/+$/, "").toLowerCase();
  if (cached?.key === origin) return cached.provider;
  const allowed = allowedRedirectURIs(env);
  const instance = new OAuthProvider<Env>({
    apiRoute: "/mcp",
    apiHandler,
    defaultHandler,
    authorizeEndpoint: "/authorize",
    tokenEndpoint: "/token",
    clientRegistrationEndpoint: "/register",
    scopesSupported: ["todos"],
    resourceMetadata: {
      resource: `${origin}/mcp`,
      authorization_servers: [origin],
      bearer_methods_supported: ["header"],
      resource_name: "TODO",
    },
    clientIdMetadataDocumentEnabled: true,
    // Access tokens are short; Claude refreshes them. A refresh token unused
    // for 30 days lapses, so an abandoned connection does not stay open.
    accessTokenTTL: 3600,
    refreshTokenIdleTTL: 30 * 24 * 3600,
    // Registration is refused for any client that names a redirect URI other
    // than Claude's. /authorize checks again, which also covers clients that
    // arrive by metadata document rather than registration.
    clientRegistrationCallback: ({ clientMetadata }) => {
      const uris = Array.isArray(clientMetadata.redirect_uris) ? clientMetadata.redirect_uris : [];
      if (uris.length === 0 || !uris.every((uri) => typeof uri === "string" && allowed.has(uri))) {
        return { code: "invalid_redirect_uri", description: "This server only accepts Claude as a client.", status: 403 };
      }
    },
  });
  cached = { key: origin, provider: instance };
  return instance;
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const problem = configurationProblem(env);
    if (problem) return new Response(`This server is not configured: ${problem}\n`, { status: 503 });

    // Everything but /mcp answers strangers, so what they can make it spend
    // is bounded before the OAuth library sees the request. /mcp is behind
    // the library's token check and limits its own body.
    const url = new URL(request.url);
    if (url.pathname !== "/mcp" && !url.pathname.startsWith("/mcp/")) {
      const refused = (await refuseForeignClient(request, url, env)) ?? (await refuseOverBudget(request, url, env));
      if (refused) return refused;
    }
    return provider(env).fetch(request, env, ctx);
  },

  /** The cron trigger in wrangler.jsonc: keep the iCloud session in use. */
  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    if (!configurationProblem(env)) await gateway(env).keepAlive();
  },
} satisfies ExportedHandler<Env>;

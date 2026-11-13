import type { OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import type { CloudKitGateway } from "./cloudkit";

export interface Env {
  OAUTH_KV: KVNamespace;
  CLOUDKIT: DurableObjectNamespace<CloudKitGateway>;
  /** Injected by the OAuth provider into the default handler. */
  OAUTH_PROVIDER: OAuthHelpers;

  PUBLIC_URL: string;
  CLOUDKIT_CONTAINER: string;
  CLOUDKIT_ENVIRONMENT: string;
  TIME_ZONE: string;
  WEEK_STARTS_ON_MONDAY: string;
  ALLOWED_REDIRECT_URIS: string;
  /** Only for local end-to-end tests against a mock; unset in deployment, which uses Apple's. */
  CLOUDKIT_API_URL?: string;

  // Secrets.
  CLOUDKIT_API_TOKEN: string;
  OWNER_USER_RECORD_NAME?: string;
}

export function allowedRedirectURIs(env: Env): Set<string> {
  return new Set(
    (env.ALLOWED_REDIRECT_URIS ?? "")
      .split(",")
      .map((uri) => uri.trim())
      .filter(Boolean),
  );
}

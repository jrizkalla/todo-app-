import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

// Unit tests run in Node. The one Workers-only import, the Durable Object base
// class, is swapped for a stub; nothing under test constructs one.
export default defineConfig({
  resolve: {
    alias: { "cloudflare:workers": fileURLToPath(new URL("./test/workers-stub.ts", import.meta.url)) },
  },
  test: {
    include: ["test/**/*.test.ts"],
    // Bundled through Vite rather than loaded by Node, so the alias above reaches its import too.
    server: { deps: { inline: ["@cloudflare/workers-oauth-provider"] } },
  },
});

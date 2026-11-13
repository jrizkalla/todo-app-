// `npm run e2e`: start the mock CloudKit and `wrangler dev`, run the driver, stop both.
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const state = mkdtempSync(join(tmpdir(), "todo-mcp-e2e-"));
const mock = spawn("node", ["test/e2e/mock-cloudkit.mjs"], { stdio: "ignore" });
const worker = spawn("npx", ["wrangler", "dev", "-c", "test/e2e/wrangler.e2e.jsonc", "--port", "8787", "--persist-to", state], {
  stdio: "ignore",
  env: { ...process.env, WRANGLER_SEND_METRICS: "false" },
});
const stop = () => { worker.kill(); mock.kill(); rmSync(state, { recursive: true, force: true }); };

let ready = false;
for (let i = 0; i < 60 && !ready; i++) {
  ready = await fetch("http://localhost:8787/").then(() => true, () => false);
  if (!ready) await new Promise((r) => setTimeout(r, 1000));
}
if (!ready) { stop(); console.error("wrangler dev did not start"); process.exit(1); }

const driver = spawn("node", ["test/e2e/drive.mjs"], { stdio: "inherit" });
driver.on("exit", (code) => { stop(); process.exit(code ?? 1); });

import { spawnSync } from "node:child_process";
import { copyFile, mkdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const output = new URL("../web/engine.wasm", import.meta.url);
const build = spawnSync(
  "moon",
  ["build", "bridge", "--target", "wasm", "--release", "--output-json"],
  { cwd: root, encoding: "utf8" },
);

if (build.error) {
  throw build.error;
}
if (build.status !== 0) {
  process.stderr.write(build.stdout);
  process.stderr.write(build.stderr);
  process.exit(build.status ?? 1);
}

const artifact = build.stdout
  .split(/\r?\n/)
  .filter(line => line.startsWith("{"))
  .map(line => JSON.parse(line))
  .find(record => record.$message_type === "artifact"
    && record.target_backend === "wasm"
    && record.package === "sunlight87/moon_hybrid_search/bridge");
if (!artifact) {
  throw new Error("MoonBit did not report the WebAssembly bridge artifact");
}

await mkdir(new URL("./", output), { recursive: true });
await copyFile(artifact.path, output);
console.log("Built web/engine.wasm");

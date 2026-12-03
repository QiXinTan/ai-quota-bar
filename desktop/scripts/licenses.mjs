import { execFileSync } from "node:child_process";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const [target, output] = process.argv.slice(2);
if (!target || !output) throw new Error("Usage: node scripts/licenses.mjs <rust-target> <output-file>");

const manifest = fileURLToPath(new URL("../src-tauri/Cargo.toml", import.meta.url));
const args = ["metadata", "--locked", "--filter-platform", target, "--format-version", "1", "--manifest-path", manifest];
const meta = JSON.parse(execFileSync("cargo", args, { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 }));
const packages = new Map(meta.packages.map((item) => [item.id, item]));
const nodes = new Map(meta.resolve.nodes.map((item) => [item.id, item]));
const found = new Set();
const queue = [meta.resolve.root];
while (queue.length) {
  const id = queue.pop();
  if (found.has(id)) continue;
  found.add(id);
  for (const dep of nodes.get(id).deps) {
    if (dep.dep_kinds.some(({ kind }) => kind === null)) queue.push(dep.pkg);
  }
}

const notes = [
  "AI Quota Bar desktop · Third-party Rust dependency notices · " + target,
  readFileSync(new URL("../../LICENSE", import.meta.url), "utf8").trimEnd(),
];
const entries = [...found].map((id) => packages.get(id)).filter((item) => item.source);
entries.sort((a, b) => a.name.localeCompare(b.name) || a.version.localeCompare(b.version));
const supplemental = new Map([
  ["alloc-stdlib@0.3.0", "alloc-stdlib-0.3.0.txt"],
  ["dlopen2@0.8.2", "dlopen2-MIT.txt"],
  ["dlopen2_derive@0.4.3", "dlopen2-MIT.txt"],
  ["libappindicator-sys@0.10.0", "libappindicator-rs-MIT.txt"],
  ["selectors@0.41.0", "MPL-2.0.txt"],
  ["webview2-com-macros@0.8.1", "webview2-rs-0.39.1.txt"],
  ...["webview2-com", "webview2-com-sys"]
    .map((name) => [name + "@0.39.1", "webview2-rs-0.39.1.txt"]),
]);

for (const item of entries) {
  const dir = dirname(item.manifest_path);
  const matching = readdirSync(dir, { withFileTypes: true })
    .filter((entry) => entry.isFile() && /^(license|licence|copying|copyright|notice|unlicense)([_.-]|$)/i.test(entry.name))
    .map((entry) => entry.name);
  if (item.license_file) matching.push(item.license_file);
  notes.push("=".repeat(72), item.name + " " + item.version, item.license ?? "See included license file", item.repository ?? "https://crates.io/crates/" + item.name);
  notes.push("Published source: https://crates.io/crates/" + item.name + "/" + item.version);
  for (const path of [...new Set(matching)].sort()) {
    notes.push("[" + path + "]\n" + readFileSync(join(dir, path), "utf8").trimEnd());
  }
  const extra = supplemental.get(item.name + "@" + item.version);
  if (!matching.length && extra) {
    notes.push(readFileSync(new URL("../licenses/" + extra, import.meta.url), "utf8").trimEnd());
  } else if (!matching.length) {
    notes.push("License text is available in the upstream crate or repository.");
    console.warn("Review license for " + item.name + " " + item.version + " (" + item.license + ")");
  }
}

if (target.includes("-linux-")) {
  notes.push("=".repeat(72), "gst-plugin-tauri 0.0.2",
    "Bundled by Tauri for Debian. Source: https://github.com/tauri-apps/tauri-gstreamer-plugin/tree/gst-plugin-tauri-v0.0.2",
    readFileSync(new URL("../licenses/gst-plugin-tauri-MIT.txt", import.meta.url), "utf8").trimEnd());
}
if (target.includes("-windows-")) {
  notes.push("=".repeat(72), "NSIS 3.13",
    "Source: https://github.com/NSIS-Dev/nsis/tree/v313",
    readFileSync(new URL("../licenses/NSIS-3.13.txt", import.meta.url), "utf8").trimEnd(),
    "Tauri NSIS utilities 0.6.1 (MIT OR Apache-2.0)",
    "Source: https://github.com/tauri-apps/nsis-tauri-utils/tree/nsis_tauri_utils-v0.6.1");
}

writeFileSync(output, notes.join("\n\n") + "\n");

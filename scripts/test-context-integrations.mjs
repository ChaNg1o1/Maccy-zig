import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const root = fileURLToPath(new URL("../", import.meta.url));
const read = path => readFileSync(join(root, "integrations", path), "utf8");
const manifest = JSON.parse(read("chrome/manifest.json"));
assert.deepEqual(manifest.permissions, ["activeTab", "scripting", "nativeMessaging"]);
assert.equal(manifest.host_permissions, undefined);
assert.equal(manifest.content_scripts, undefined);
const events = {};
const hints = [];
const field = {
  type: "email", name: "billing_email", labels: [{ textContent: "Work email" }],
  get value() { throw new Error("Form values must never be read"); },
  closest: () => null, getAttribute: () => null,
};
const context = vm.createContext({
  document: { activeElement: field, hasFocus: () => true },
  window: {
    addEventListener(name, fn, options) {
      events[name] = fn;
      options.signal.addEventListener("abort", () => delete events[name]);
    },
    getSelection: () => ({ anchorNode: { nodeType: 1, closest: () => ({
      cellIndex: 0, parentElement: { rowIndex: 42 },
      closest: () => ({ tHead: { rows: [{ cells: [{ textContent: "Order ID" }] }] } }),
    }) } }),
  },
  location: { hostname: "shop.example", pathname: "/order/4821", search: "?token=not-for-export" },
  chrome: { runtime: { sendMessage: async hint => hints.push(hint) } },
  AbortController,
});
const script = new vm.Script(read("chrome/hints.js"));
assert.equal(script.runInContext(context), true);
assert.equal(hints.length, 1);
assert.match(hints[0].field, /billing_email/);
assert(!JSON.stringify(hints).includes("not-for-export"));
events.copy({ type: "copy" });
assert.equal(hints[1].column, "Order ID");
assert.equal(hints[1].record, "row-42");
field.type = "password";
events.focusin();
field.type = "text";
field.autocomplete = "one-time-code";
events.focusin();
assert.equal(hints.length, 2);
assert.equal(script.runInContext(context), false);
assert.deepEqual(Object.keys(events), []);

const [task] = JSON.parse(read("zed/tasks.json"));
assert.deepEqual(task.args, ["context", "zed"]);
assert(!JSON.stringify(task).includes("ZED_SELECTED_TEXT"));
const scratch = mkdtempSync(join(tmpdir(), "maccyzig-adapters-"));
try {
  const launch = (bin, args, options = {}) => spawnSync(bin, args, {
    cwd: root, env: { PATH: process.env.PATH, HOME: scratch, ...options.env },
    input: options.input, encoding: null,
  });
  const id = "abcdefghijklmnopabcdefghijklmnop";
  const args = ["integrations/chrome-host.sh", id];
  const host = launch("/bin/bash", args);
  assert.equal(host.status, 0, host.stderr.toString());
  const config = JSON.parse(readFileSync(host.stdout.toString().trim(), "utf8"));
  assert.deepEqual(config.allowed_origins, ["chrome-extension://" + id + "/"]);
  assert.equal(config.type, "stdio");
  assert.notEqual(launch("/bin/bash", args).status, 0);
  assert.notEqual(launch("/bin/bash", ["integrations/chrome-host.sh", "invalid"]).status, 0);
  const bin = resolve(root, process.env.BIN || "zig-out/bin/maccy-zig");
  // An invalid schema never reaches the user's local message port.
  const payload = Buffer.from(JSON.stringify({ adapter: "invalid", value: "ignored" }));
  const size = Buffer.alloc(4);
  size.writeUInt32LE(payload.length);
  const result = launch(bin, config.allowed_origins, { input: Buffer.concat([size, payload]) });
  assert.equal(result.status, 0, result.stderr.toString());
  assert.equal(result.stdout.readUInt32LE(0), result.stdout.length - 4);
  assert.deepEqual(JSON.parse(result.stdout.subarray(4)), { ok: false });
  size.writeUInt32LE(4097);
  assert.notEqual(launch(bin, config.allowed_origins, { input: size }).status, 0);
  const zsh = launch("/bin/zsh", ["-fic",
    "source integrations/zsh/context.zsh; maccyzig_classify_command 'git status'; " +
    "[[ $_maccyzig_family == vcs ]] || exit 1; maccyzig_classify_command 'psql private'; " +
    "[[ $_maccyzig_family == database ]] || exit 2; maccyzig_classify_command 'other secret'; " +
    "[[ $_maccyzig_family == other ]]"], { env: { MACCYZIG_BIN: "/nonexistent" } });
  assert.equal(zsh.status, 0, zsh.stderr.toString());
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
console.log("Context integrations OK: tab scope, sensitive fields, table headers, native framing, Zed and zsh");

"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");
const test = require("node:test");
const { hookHash, pluginContentHash, updateConfig, collectStates } = require("./hook-trust-updater.js");

test("hook trust updates once and is idempotent", () => {
  const state = {
    key: "test:one",
    trustedHash: hookHash("SessionStart", null, { type: "command", command: "echo ok", timeout: 600 }, "echo ok"),
  };
  const initial = "toplevel = true\n";
  const updated = updateConfig(initial, [state]);
  assert.match(updated, /trusted_hash = "sha256:/u);
  assert.equal(updateConfig(updated, [state]), updated);
});

test("hook collection shares filtering and event labels", () => {
  const raw = { hooks: { SessionStart: [{ hooks: [
    { type: "command", command: "echo skip", async: true },
    { type: "command", command: "echo ok" },
  ] }] } };
  const states = collectStates(raw, (label, group, handler) => label + ":" + group + ":" + handler,
    (handler) => handler.command.endsWith("ok"));
  assert.deepEqual(states.map((state) => state.key), ["session_start:0:1"]);
});

test("OMO activation delegates plugin approval handling after bootstrap", () => {
  const source = fs.readFileSync(path.join(__dirname, "omo.nix"), "utf8");
  const trustBlock = source.match(
    /trustOmoHooks = lib\.hm\.dag\.entryAfter \[ "installOmo" \] ''(?<body>.*?)\n\s*'';/su,
  )?.groups?.body;
  assert.ok(trustBlock, "the OMO trust activation must exist");
  assert.match(source, /hookTrustUpdater = pkgs\.writeScript/u);
  assert.match(trustBlock, /hookTrustUpdater.*?plugin/su);
  assert.match(trustBlock, /PLUGIN_ROOT.*?config\.toml.*?omoPluginId/su);
});

test("plugin mode preserves prior approvals and requests Codex review", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "hook-trust-updater-"));
  try {
    const configPath = path.join(dir, "config.toml");
    const before = "[hooks.state.\"ponytail@ponytail:hooks/hooks.json:session_start:0:0\"]\n" +
      "trusted_hash = \"sha256:old-declaration\"\n" +
      "trusted_content_hash = \"sha256:approved-content\"\n";
    fs.writeFileSync(configPath, before, { mode: 0o600 });
    const result = spawnSync(process.execPath, [
      path.join(__dirname, "hook-trust-updater.js"),
      "plugin",
      path.join(dir, "unreviewed-plugin"),
      configPath,
      "ponytail@ponytail",
    ], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.readFileSync(configPath, "utf8"), before);
    assert.match(result.stderr, /preserved existing approvals/iu);
    assert.match(result.stderr, /review and approve/iu);
    assert.doesNotMatch(result.stdout, /trust updated/iu);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("pinned plugin trust writes both hashes only on exact reference match", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pinned-hook-trust-"));
  try {
    const referenceRoot = path.join(dir, "reference");
    const pluginRoot = path.join(dir, "installed");
    fs.mkdirSync(path.join(referenceRoot, ".codex-plugin"), { recursive: true });
    fs.mkdirSync(path.join(referenceRoot, "hooks"), { recursive: true });
    fs.writeFileSync(path.join(referenceRoot, ".codex-plugin", "plugin.json"), JSON.stringify({
      hooks: "./hooks/hooks.json",
    }));
    fs.writeFileSync(path.join(referenceRoot, "hooks", "hooks.json"), JSON.stringify({
      hooks: {
        SessionStart: [{ hooks: [{ type: "command", command: "echo pinned-start" }] }],
        UserPromptSubmit: [{ hooks: [{ type: "command", command: "echo pinned-prompt" }] }],
      },
    }));
    fs.cpSync(referenceRoot, pluginRoot, { recursive: true });
    const pluginId = "ponytail@ponytail";
    const oldKey = pluginId + ":hooks/hooks.json:session_start:0:0";
    const configPath = path.join(dir, "config.toml");
    fs.writeFileSync(configPath,
      "toplevel = true\n\n[hooks.state." + JSON.stringify(oldKey) + "]\n" +
      "enabled = false\ntrusted_hash = \"sha256:old\"\ntrusted_content_hash = \"sha256:old-content\"\n",
      { mode: 0o600 });
    const updater = path.join(__dirname, "hook-trust-updater.js");
    const first = spawnSync(process.execPath, [updater, "plugin", pluginRoot, configPath, pluginId, referenceRoot], { encoding: "utf8" });
    assert.equal(first.status, 0, first.stderr);
    assert.doesNotMatch(first.stderr, /differs|preserved/iu);
    const contentHash = pluginContentHash(referenceRoot);
    const updated = fs.readFileSync(configPath, "utf8");
    assert.match(updated, /toplevel = true/u);
    assert.match(updated, /enabled = false/u);
    assert.equal((updated.match(/trusted_hash = "sha256:/gu) ?? []).length, 2);
    assert.equal((updated.match(new RegExp(`trusted_content_hash = "${contentHash}"`, "gu")) ?? []).length, 2);
    assert.match(updated, /user_prompt_submit:0:0/u);

    const second = spawnSync(process.execPath, [updater, "plugin", pluginRoot, configPath, pluginId, referenceRoot], { encoding: "utf8" });
    assert.equal(second.status, 0, second.stderr);
    assert.equal(fs.readFileSync(configPath, "utf8"), updated);

    fs.appendFileSync(path.join(pluginRoot, "hooks", "hooks.json"), "\n");
    const mismatch = spawnSync(process.execPath, [updater, "plugin", pluginRoot, configPath, pluginId, referenceRoot], { encoding: "utf8" });
    assert.equal(mismatch.status, 0, mismatch.stderr);
    assert.match(mismatch.stderr, /installed content differs/iu);
    assert.equal(fs.readFileSync(configPath, "utf8"), updated);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

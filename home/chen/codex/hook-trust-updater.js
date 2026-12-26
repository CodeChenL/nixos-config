"use strict";

const fs = require("fs");
const crypto = require("crypto");
const path = require("path");

const EVENT_LABELS = {
  PreToolUse: "pre_tool_use",
  PermissionRequest: "permission_request",
  PostToolUse: "post_tool_use",
  PreCompact: "pre_compact",
  PostCompact: "post_compact",
  SessionStart: "session_start",
  SessionEnd: "session_end",
  UserPromptSubmit: "user_prompt_submit",
  SubagentStart: "subagent_start",
  SubagentStop: "subagent_stop",
  Stop: "stop",
  Interrupt: "interrupt",
};

function canonicalJson(value) {
  if (Array.isArray(value)) return value.map(canonicalJson);
  if (value && typeof value === "object") {
    const out = {};
    for (const key of Object.keys(value).sort()) out[key] = canonicalJson(value[key]);
    return out;
  }
  return value;
}

function hookHash(eventName, matcher, handler, command) {
  const timeout = Math.max(Number(handler.timeout ?? 600), 1);
  const normalized = { type: "command", command, timeout, async: false };
  if (typeof handler.statusMessage === "string") normalized.statusMessage = handler.statusMessage;
  const limit = handler.additionalContextLimit ?? 2500;
  if (limit !== 2500) normalized.additionalContextLimit = limit;
  const identity = { event_name: eventName, hooks: [normalized] };
  if (typeof matcher === "string") identity.matcher = matcher;
  const raw = JSON.stringify(canonicalJson(identity));
  return "sha256:" + crypto.createHash("sha256").update(raw).digest("hex");
}

function hashLength(hash, value) {
  const encoded = Buffer.alloc(8);
  encoded.writeBigUInt64LE(BigInt(value));
  hash.update(encoded);
}

// Mirror Codex 0.179.0's codex-plugin-bundle-v1 fingerprint, including its
// generated-file exclusions and changing-file detection.
function pluginContentHash(root) {
  const hash = crypto.createHash("sha256");
  hash.update("codex-plugin-bundle-v1");
  const pending = [root];
  while (pending.length > 0) {
    const current = pending.pop();
    const relative = path.relative(root, current);
    const basename = path.basename(relative);
    if (basename === "__pycache__" || basename === ".venv"
        || basename.endsWith(".pyc") || basename.endsWith(".egg-info")) continue;
    const name = Buffer.from(relative, "utf8");
    hashLength(hash, name.length);
    hash.update(name);
    const stat = fs.lstatSync(current);
    if (stat.isDirectory()) {
      hash.update("directory");
      const entries = fs.readdirSync(current)
        .sort((left, right) => Buffer.compare(Buffer.from(left), Buffer.from(right)));
      for (let index = entries.length - 1; index >= 0; index -= 1) {
        pending.push(path.join(current, entries[index]));
      }
      continue;
    }
    if (!stat.isFile()) throw new Error("unsupported plugin entry type: " + current);
    hash.update("file");
    hashLength(hash, stat.size);
    const descriptor = fs.openSync(current, "r");
    const buffer = Buffer.alloc(64 * 1024);
    let bytesRead = 0;
    try {
      while (bytesRead <= stat.size) {
        const count = fs.readSync(
          descriptor, buffer, 0, Math.min(buffer.length, stat.size + 1 - bytesRead), null
        );
        if (count === 0) break;
        hash.update(buffer.subarray(0, count));
        bytesRead += count;
      }
    } finally {
      fs.closeSync(descriptor);
    }
    if (bytesRead !== stat.size) throw new Error("plugin file changed while fingerprinting: " + current);
  }
  return "sha256:" + hash.digest("hex");
}

function stateBlock(state) {
  let text = "[hooks.state." + JSON.stringify(state.key) + "]\n" +
    "trusted_hash = " + JSON.stringify(state.trustedHash) + "\n";
  if (typeof state.trustedContentHash === "string") {
    text += "trusted_content_hash = " + JSON.stringify(state.trustedContentHash) + "\n";
  }
  return text;
}

function updateConfig(config, states) {
  let text = config;
  for (const state of states) {
    const header = "[hooks.state." + JSON.stringify(state.key) + "]";
    const hasContentHash = typeof state.trustedContentHash === "string";
    const marker = text.indexOf(header);
    if (marker === -1) {
      if (text.length > 0 && !text.endsWith("\n")) text += "\n";
      if (text.length > 0 && !text.endsWith("\n\n")) text += "\n";
      text += stateBlock(state) + "\n";
      continue;
    }
    const headerEnd = marker + header.length;
    let sectionEnd = text.indexOf("\n[", headerEnd);
    if (sectionEnd === -1) sectionEnd = text.length;
    const kept = text.slice(headerEnd, sectionEnd)
      .split("\n")
      .map((line) => line.trimEnd())
      .filter((line) => line.trim() !== ""
        && !/^\s*trusted_hash\s*=/.test(line)
        && !(hasContentHash && /^\s*trusted_content_hash\s*=/.test(line)));
    let replacement = header + "\n" +
      (kept.length > 0 ? kept.join("\n") + "\n" : "") +
      "trusted_hash = " + JSON.stringify(state.trustedHash) + "\n";
    if (hasContentHash) {
      replacement += "trusted_content_hash = " + JSON.stringify(state.trustedContentHash) + "\n";
    }
    let after = text.slice(sectionEnd);
    if (after.startsWith("\n")) after = after.slice(1);
    text = text.slice(0, marker) + replacement + "\n" + after;
  }
  return text;
}

function collectStates(raw, keyFor, accept) {
  const states = [];
  for (const [eventName, groups] of Object.entries(raw?.hooks ?? {})) {
    const label = EVENT_LABELS[eventName];
    if (!label || !Array.isArray(groups)) continue;
    groups.forEach((group, groupIndex) => {
      if (!group || !Array.isArray(group.hooks)) return;
      group.hooks.forEach((handler, handlerIndex) => {
        if (handler?.type !== "command" || handler.async === true) return;
        if (typeof handler.command !== "string" || !accept(handler)) return;
        states.push({
          key: keyFor(label, groupIndex, handlerIndex),
          trustedHash: hookHash(label, group.matcher, handler, handler.command),
        });
      });
    });
  }
  return states;
}

function pluginStates(pluginRoot, pluginId, trustedContentHash) {
  const manifest = JSON.parse(
    fs.readFileSync(path.join(pluginRoot, ".codex-plugin", "plugin.json"), "utf8")
  );
  const hookPaths = (Array.isArray(manifest.hooks) ? manifest.hooks : [manifest.hooks])
    .filter((entry) => typeof entry === "string" && entry.trim() !== "")
    .map((entry) => entry.replace(/^\.\//, ""));
  const states = [];
  for (const relativePath of hookPaths) {
    const raw = JSON.parse(fs.readFileSync(path.join(pluginRoot, relativePath), "utf8"));
    states.push(...collectStates(
      raw,
      (label, groupIndex, handlerIndex) =>
        pluginId + ":" + relativePath + ":" + label + ":" + groupIndex + ":" + handlerIndex,
      (handler) => handler.command.trim() !== ""
    ));
  }
  return states.map((state) => ({ ...state, trustedContentHash }));
}

function hooksStates(hooksFile, marker) {
  const raw = JSON.parse(fs.readFileSync(hooksFile, "utf8"));
  return collectStates(
    raw,
    (label, groupIndex, handlerIndex) => hooksFile + ":" + label + ":" + groupIndex + ":" + handlerIndex,
    (handler) => handler.command.includes(marker)
  );
}

function main(mode, args) {
  let states;
  let label;
  if (mode === "plugin") {
    const [pluginRoot, configPath, pluginId, referenceRoot] = args;
    if (!pluginRoot || !configPath || !pluginId) {
      throw new Error("usage: hook-trust-updater.js plugin <plugin-root> <config.toml> <plugin-id> [reference-root]");
    }
    // Existing callers without a pinned official reference keep Codex's
    // approval boundary instead of trusting arbitrary writable content.
    if (referenceRoot === undefined) {
      console.warn(
        "plugin hook trust updater: no verified pinned installation for " + pluginId +
        "; preserved existing approvals; review and approve hooks in Codex."
      );
      return;
    }
    const installedHash = pluginContentHash(pluginRoot);
    const referenceHash = pluginContentHash(referenceRoot);
    if (installedHash !== referenceHash) {
      console.warn(
        "plugin hook trust updater: installed content differs from the verified pinned installation for " +
        pluginId + "; preserved existing approvals; reinstall or review the changed hooks in Codex."
      );
      return;
    }
    states = pluginStates(referenceRoot, pluginId, referenceHash);
    label = "plugin";
  } else if (mode === "hooks") {
    const [hooksFile, configPath, marker] = args;
    if (!hooksFile || !configPath || !marker) throw new Error("usage: hook-trust-updater.js hooks <hooks.json> <config.toml> <marker>");
    if (!fs.existsSync(hooksFile)) return;
    states = hooksStates(hooksFile, marker);
    label = "desktop";
  } else {
    throw new Error("unknown mode: " + mode);
  }
  if (states.length === 0) throw new Error(label + " hook trust updater: no trustable command hooks found");

  const configPath = args[1];
  const current = fs.readFileSync(configPath, "utf8");
  const next = updateConfig(current, states);
  if (next !== current) {
    const dir = path.dirname(configPath);
    const tmp = path.join(
      dir, ".config.toml." + label + "-trust." + crypto.randomBytes(6).toString("hex") + ".tmp"
    );
    try {
      fs.writeFileSync(tmp, next, { mode: 0o600, flag: "wx" });
      fs.renameSync(tmp, configPath);
    } finally {
      fs.rmSync(tmp, { force: true });
    }
  }
  if (label === "plugin") {
    console.log("plugin hook trust updated for verified pinned installation: " + states.length + " hook(s)");
  } else {
    console.log(label + " hook trust updated: " + states.length + " hook(s)");
  }
}

if (require.main === module) {
  main(process.argv[2], process.argv.slice(3));
}

module.exports = {
  canonicalJson, hookHash, pluginContentHash, updateConfig, collectStates, pluginStates, hooksStates,
};

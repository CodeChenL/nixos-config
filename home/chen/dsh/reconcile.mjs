// Reconcile DSH's mutable runtime configuration with the declaration in Nix.
//
// Home Manager activation runs this once per switch. It merges the managed
// sections and MCP insert rows into $DSH_HOME/profiles/<profile>/cordis.patch.yml
// while preserving entries written by the DSH Web UI, then materializes the API
// keys into $DSH_HOME/.credentials.yaml. DSH 0.3 no longer reads the legacy
// ~/.dsh/settings.yaml document, and its credential store is a version-1
// document whose records (browser sessions, OAuth grants) must be preserved.

import { constants } from "node:fs";
import { chmod, lstat, mkdir, open, readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { pathToFileURL } from "node:url";

const credentialSources = Object.freeze([
  ["deepseek.key", "DEEPSEEK_API_KEY"],
  ["and.key", "OPENAI_API_KEY"],
  ["kimi.key", "KIMI_CODING_API_KEY"],
  ["xiaomi.key", "XIAOMI_TOKEN_PLAN_CN_API_KEY"],
  ["minimax.key", "MINIMAX_CN_API_KEY"],
  ["context7.key", "CONTEXT7_API_KEY"],
]);

class ReconcileError extends Error {
  constructor(message) {
    super(message);
    this.name = "ReconcileError";
  }
}

function isRecord(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function sourceError(filename, reason) {
  return new ReconcileError(`credential source ${filename} ${reason}`);
}

function validateSourceStat(stat, filename, currentUid) {
  if (!stat.isFile() || stat.isSymbolicLink()) throw sourceError(filename, "must be a non-symlink regular file");
  if ((stat.mode & 0o7777) !== 0o600) throw sourceError(filename, "must have mode 0600");
  if (stat.uid !== currentUid) throw sourceError(filename, "must be owned by the current user");
}

function decodeCredential(contents, filename) {
  let value;
  try {
    value = new TextDecoder("utf-8", { fatal: true }).decode(contents);
  } catch {
    throw sourceError(filename, "must contain UTF-8 text");
  }
  if (value.endsWith("\n")) value = value.slice(0, -1);
  if (value.length === 0 || /[\r\n\0]/.test(value)) {
    throw sourceError(filename, "must contain one non-empty line with an optional final LF");
  }
  return value;
}

async function readCredential(filename, currentUid) {
  let before;
  try {
    before = await lstat(filename);
  } catch (error) {
    if (error?.code === "ENOENT") return undefined;
    throw error;
  }
  validateSourceStat(before, filename, currentUid);
  const handle = await open(filename, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const after = await handle.stat();
    validateSourceStat(after, filename, currentUid);
    if (after.dev !== before.dev || after.ino !== before.ino) throw sourceError(filename, "changed while opening");
    return decodeCredential(await handle.readFile(), filename);
  } finally {
    await handle.close();
  }
}

async function readCredentials(secretsDir, currentUid) {
  const credentials = {};
  for (const [sourceName, credentialName] of credentialSources) {
    const value = await readCredential(join(secretsDir, sourceName), currentUid);
    if (value !== undefined) credentials[credentialName] = value;
  }
  return credentials;
}

async function readTextIfPresent(filename) {
  try {
    return await readFile(filename, "utf8");
  } catch (error) {
    if (error?.code === "ENOENT") return undefined;
    throw error;
  }
}

async function targetHasContent(filename, content) {
  try {
    const stat = await lstat(filename);
    return stat.isFile() && (await readFile(filename, "utf8")) === content;
  } catch (error) {
    if (error?.code === "ENOENT") return false;
    throw error;
  }
}

async function writeIfChanged(filename, content, atomicWrite, mode = 0o600) {
  if (await targetHasContent(filename, content)) {
    await chmod(filename, mode);
    return;
  }
  await atomicWrite(filename, content, { mode, dirMode: 0o700 });
}

const profilePatchTemplate = `# Your patch layer for this dsh profile, applied after every bundle layer:
# a top-level YAML array of loader patch entries (id-targeted config
# overrides, disables, and insert lists; \`!!js\` expressions allowed).
[]
`;

// modelOverrides is generated from the installed pi-ai catalog. Replace it as a
// whole so that models removed by an upgrade cannot leave stale entries that
// DSH rejects when it validates the provider profile.
const replaceObjectKeys = new Set([ "modelOverrides" ]);
const managedProfileFile = ".nixos-managed-profile.json";

function collectLeafPaths(value, prefix = [], paths = []) {
  if (isRecord(value) && Object.keys(value).length > 0) {
    for (const [key, child] of Object.entries(value)) {
      collectLeafPaths(child, [...prefix, key], paths);
    }
  } else {
    paths.push(prefix);
  }
  return paths;
}

function managedEntry(entry) {
  return {
    row: Object.keys(entry).filter((key) => key !== "config").sort(),
    config: collectLeafPaths(entry.config ?? {}),
  };
}

function buildManagedProfileState(sections, inserts) {
  return {
    sections: Object.fromEntries(Object.entries(sections).map(([id, entry]) => [id, managedEntry(entry)])),
    inserts: Object.fromEntries(Object.entries(inserts).map(([id, entry]) => [id, managedEntry(entry)])),
  };
}

function isManagedEntry(value) {
  return isRecord(value)
    && Array.isArray(value.row)
    && value.row.every((key) => typeof key === "string")
    && Array.isArray(value.config)
    && value.config.every((path) => Array.isArray(path) && path.every((key) => typeof key === "string"));
}

async function readManagedProfile(filename) {
  const text = await readTextIfPresent(filename);
  if (text === undefined) return { sections: {}, inserts: {} };
  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new ReconcileError(`DSH managed profile state at ${filename} is invalid JSON`);
  }
  if (!isRecord(parsed) || !isRecord(parsed.sections) || !isRecord(parsed.inserts)
      || !Object.values(parsed.sections).every(isManagedEntry)
      || !Object.values(parsed.inserts).every(isManagedEntry)) {
    throw new ReconcileError(`DSH managed profile state at ${filename} has invalid entries`);
  }
  return { sections: parsed.sections, inserts: parsed.inserts };
}

// Merge Nix-owned keys into an existing YAML node without round-tripping
// untouched siblings through toJSON(). DSH profile patches allow custom
// `!!js` tags; converting the whole map would silently degrade them into
// plain strings.
function mergeConfigNode(yaml, document, current, desired, key) {
  if (replaceObjectKeys.has(key) || !yaml.isMap(current) || !isRecord(desired)) {
    return document.createNode(desired);
  }
  for (const [childKey, childDesired] of Object.entries(desired)) {
    const currentChild = current.get(childKey, true);
    current.set(childKey, mergeConfigNode(yaml, document, currentChild, childDesired, childKey));
  }
  return current;
}

function deletePath(yaml, node, path) {
  if (path.length === 0 || !yaml.isMap(node)) return;
  const [key, ...rest] = path;
  if (rest.length === 0) {
    node.delete(key);
    return;
  }
  const child = node.get(key, true);
  if (!yaml.isMap(child)) return;
  deletePath(yaml, child, rest);
  if (child.items.length === 0) node.delete(key);
}

// Remove keys that were previously written by Nix but are no longer declared,
// while preserving unrelated keys written by the DSH Web UI.
function cleanupManagedRow(yaml, row, previous, desired) {
  const desiredRowKeys = new Set(Object.keys(desired).filter((key) => key !== "config"));
  for (const key of previous.row) {
    if (!desiredRowKeys.has(key)) row.delete(key);
  }
  const desiredPaths = new Set(collectLeafPaths(desired.config ?? {}).map((path) => JSON.stringify(path)));
  for (const path of previous.config) {
    if (desiredPaths.has(JSON.stringify(path))) continue;
    deletePath(yaml, row.get("config", true), path);
  }
}

function parseProfilePatch(yaml, text, filename) {
  const document = yaml.parseDocument(text, { prettyErrors: true });
  if (document.errors.length > 0) throw new ReconcileError(`DSH profile patch at ${filename} is invalid YAML`);
  if (document.contents == null) document.contents = document.createNode([]);
  if (!yaml.isSeq(document.contents)) {
    throw new ReconcileError(`DSH profile patch at ${filename} must be a YAML array`);
  }
  return document;
}

const managedInsertPrefix = "nixos-config-";
const managedPackagesFile = ".nixos-managed-packages.json";

function findOverrideRow(yaml, rows, id) {
  for (const item of rows.items) {
    if (yaml.isMap(item) && item.get("id") === id) return item;
  }
  return undefined;
}

function setRowConfig(yaml, document, row, entry) {
  for (const [key, value] of Object.entries(entry)) {
    if (key === "config") continue;
    row.set(key, value);
  }
  const existing = row.has("config") ? row.get("config", true) : undefined;
  row.set("config", mergeConfigNode(yaml, document, existing, entry.config, "config"));
}

function applySections(yaml, document, sections, previous) {
  const rows = document.contents;
  for (const [id, previousEntry] of Object.entries(previous.sections)) {
    const desired = sections[id];
    if (desired === undefined) {
      rows.items = rows.items.filter((item) => !(yaml.isMap(item) && item.get("id") === id));
      continue;
    }
    const row = findOverrideRow(yaml, rows, id);
    if (row !== undefined) cleanupManagedRow(yaml, row, previousEntry, desired);
  }
  for (const [id, section] of Object.entries(sections)) {
    const row = findOverrideRow(yaml, rows, id);
    if (row === undefined) {
      rows.items.push(document.createNode({ id, ...section }));
      continue;
    }
    setRowConfig(yaml, document, row, section);
  }
}

function insertedEntryId(yaml, row) {
  if (!yaml.isMap(row)) return undefined;
  const id = row.get("id");
  return typeof id === "string" ? id : undefined;
}

function collectInsertedRows(yaml, rows) {
  const inserted = [];
  for (const item of rows.items) {
    if (!yaml.isMap(item)) continue;
    const insert = item.get("insert");
    if (!yaml.isSeq(insert)) continue;
    for (const row of insert.items) {
      const id = insertedEntryId(yaml, row);
      if (id !== undefined) inserted.push({ id, row });
    }
  }
  return inserted;
}

function removeStaleInserts(yaml, rows, inserts) {
  const desired = new Set(Object.keys(inserts));
  const kept = [];
  for (const item of rows.items) {
    if (!yaml.isMap(item)) {
      kept.push(item);
      continue;
    }
    const insert = item.get("insert");
    if (!yaml.isSeq(insert)) {
      kept.push(item);
      continue;
    }
    const before = insert.items.length;
    const rowsKept = insert.items.filter((row) => {
      const id = insertedEntryId(yaml, row);
      return id === undefined || !id.startsWith(managedInsertPrefix) || desired.has(id);
    });
    if (rowsKept.length === 0 && before > 0) continue;
    insert.items = rowsKept;
    kept.push(item);
  }
  rows.items = kept;
}

function applyInserts(yaml, document, inserts, previous) {
  const rows = document.contents;
  removeStaleInserts(yaml, rows, inserts);
  const inserted = collectInsertedRows(yaml, rows);
  const byId = new Map(inserted.map((entry) => [entry.id, entry.row]));
  for (const [id, previousEntry] of Object.entries(previous.inserts)) {
    const desired = inserts[id];
    const row = byId.get(id);
    if (desired !== undefined && row !== undefined) cleanupManagedRow(yaml, row, previousEntry, desired);
  }
  const missing = [];
  for (const [id, entry] of Object.entries(inserts)) {
    const row = byId.get(id);
    if (row === undefined) {
      missing.push({ id, ...entry });
      continue;
    }
    // The manager enables credential expansion internally. Its server rows
    // do not take the standalone client's expandTemplates option.
    if (row.get("name") === "@deepseek-ai/dsh-mcp-client" && entry.name === "@deepseek-ai/dsh-mcp-manager/server") {
      row.deleteIn(["config", "expandTemplates"]);
    }
    setRowConfig(yaml, document, row, entry);
  }
  if (missing.length > 0) rows.items.push(document.createNode({ insert: missing }));
}

function renderProfilePatch(yaml, text, sections, inserts, previous, filename) {
  const document = parseProfilePatch(yaml, text, filename);
  applySections(yaml, document, sections, previous);
  applyInserts(yaml, document, inserts, previous);
  return document.toString();
}

function validateEntries(entries, kind, filename) {
  for (const [id, entry] of Object.entries(entries)) {
    if (!isRecord(entry) || typeof entry.name !== "string" || entry.name.length === 0 || !isRecord(entry.config)) {
      throw new ReconcileError(`generated DSH profile ${kind} ${id} must have a plugin name and a config map`);
    }
    if (entry.inject !== undefined && (!Array.isArray(entry.inject) || !entry.inject.every((name) => typeof name === "string" && name.length > 0))) {
      throw new ReconcileError(`generated DSH profile ${kind} ${id} has an invalid inject list`);
    }
  }
}

async function readConfigSource(filename) {
  let source;
  try {
    source = JSON.parse(await readFile(filename, "utf8"));
  } catch {
    throw new ReconcileError(`generated DSH profile config source ${filename} is invalid JSON`);
  }
  if (!isRecord(source) || !isRecord(source.sections) || !isRecord(source.inserts)) {
    throw new ReconcileError(`generated DSH profile config source ${filename} must be a map with sections and inserts maps`);
  }
  validateEntries(source.sections, "section", filename);
  validateEntries(source.inserts, "insert", filename);
  const packages = source.packages === undefined ? {} : source.packages;
  if (!isRecord(packages)) {
    throw new ReconcileError(`generated DSH profile config source ${filename} packages must be a map`);
  }
  for (const [name, entry] of Object.entries(packages)) {
    if (name.length === 0 || !isRecord(entry) || typeof entry.spec !== "string" || entry.spec.length === 0) {
      throw new ReconcileError(`generated DSH profile package ${JSON.stringify(name)} must have a non-empty spec`);
    }
    if (entry.bundle !== undefined && typeof entry.bundle !== "boolean") {
      throw new ReconcileError(`generated DSH profile package ${JSON.stringify(name)} has an invalid bundle flag`);
    }
  }
  for (const id of Object.keys(source.inserts)) {
    if (!id.startsWith(managedInsertPrefix)) {
      throw new ReconcileError(`generated DSH profile insert ${id} must start with ${managedInsertPrefix}`);
    }
  }
  const builtinBundles = source.builtinBundles ?? [];
  if (!isNameList(builtinBundles)) {
    throw new ReconcileError(`generated DSH profile config source ${filename} has an invalid builtinBundles list`);
  }
  return { sections: source.sections, inserts: source.inserts, packages, builtinBundles };
}

// Called with the profile package.json lock held. DSH's config editor uses
// that lock for profile UI writes; cordis.patch.yml has no separate UI lock.
async function reconcileProfilePatch(options) {
  const profileDir = join(options.dshHome, "profiles", options.profile);
  const target = join(profileDir, "cordis.patch.yml");
  const stateTarget = join(profileDir, managedProfileFile);
  const previous = await readManagedProfile(stateTarget);
  const existing = (await readTextIfPresent(target)) ?? profilePatchTemplate;
  const next = renderProfilePatch(options.yaml, existing, options.sections, options.inserts, previous, target);
  await writeIfChanged(target, next, options.writeFileAtomic);
  const state = buildManagedProfileState(options.sections, options.inserts);
  await writeIfChanged(stateTarget, JSON.stringify(state, undefined, 2) + "\n", options.writeFileAtomic);
}

function isNameList(value) {
  return Array.isArray(value) && value.every((name) => typeof name === "string" && name.length > 0);
}

async function readManagedPackages(filename) {
  const text = await readTextIfPresent(filename);
  if (text === undefined) return { packages: [], builtinBundles: [] };
  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new ReconcileError(`DSH managed package state at ${filename} is invalid JSON`);
  }
  if (!isRecord(parsed) || !isNameList(parsed.packages) || !isNameList(parsed.builtinBundles ?? [])) {
    throw new ReconcileError(`DSH managed package state at ${filename} has invalid package or bundle names`);
  }
  return { packages: parsed.packages, builtinBundles: parsed.builtinBundles ?? [] };
}

// Keep Nix-declared profile dependencies and bundle selections alongside
// entries written by the DSH Web UI. Built-ins are owned only as selections.
async function reconcileProfileManifest(options) {
  const profileDir = join(options.dshHome, "profiles", options.profile);
  const target = join(profileDir, "package.json");
  const stateTarget = join(profileDir, managedPackagesFile);
  await mkdir(profileDir, { recursive: true, mode: 0o700 });
  await chmod(profileDir, 0o700);
  await options.withFileLock(target, async () => {
    let current = await readTextIfPresent(target);
    // initProfile does not lock internally. Keep its first writes in the same
    // critical section as the subsequent patch, manifest and state updates.
    if (current === undefined && options.profile === "web" && options.appBootModulePath) {
      const { initProfile } = await import(pathToFileURL(options.appBootModulePath).href);
      initProfile(profileDir, ["@deepseek-ai/dsh-base", "@deepseek-ai/dsh-web-app"]);
      current = await readFile(target, "utf8");
    }
    await reconcileProfilePatch(options);
    if (current === undefined) return;
    let manifest;
    try {
      manifest = JSON.parse(current);
    } catch {
      throw new ReconcileError(`DSH profile manifest at ${target} is invalid JSON`);
    }
    if (!isRecord(manifest)) throw new ReconcileError(`DSH profile manifest at ${target} must hold a JSON object`);
    if (manifest.dependencies !== undefined && !isRecord(manifest.dependencies)) {
      throw new ReconcileError(`DSH profile manifest at ${target} has a non-object dependencies field`);
    }
    if (manifest.dsh !== undefined && !isRecord(manifest.dsh)) {
      throw new ReconcileError(`DSH profile manifest at ${target} has a non-object dsh field`);
    }
    const dsh = isRecord(manifest.dsh) ? manifest.dsh : {};
    if (dsh.profile !== undefined && !isRecord(dsh.profile)) {
      throw new ReconcileError(`DSH profile manifest at ${target} has a non-object dsh.profile field`);
    }
    const profile = isRecord(dsh.profile) ? dsh.profile : {};
    if (profile.bundles !== undefined && !isNameList(profile.bundles)) {
      throw new ReconcileError(`DSH profile manifest at ${target} has an invalid dsh.profile.bundles list`);
    }
    const dependencies = { ...(isRecord(manifest.dependencies) ? manifest.dependencies : {}) };
    const previous = await readManagedPackages(stateTarget);
    const desired = options.packages;
    const managed = { packages: Object.keys(desired).sort(), builtinBundles: options.builtinBundles };
    const selected = new Set([
      ...managed.packages.filter((name) => desired[name].bundle),
      ...managed.builtinBundles,
    ]);
    const owned = new Set([...previous.packages, ...previous.builtinBundles, ...managed.packages]);
    const original = profile.bundles ?? [];
    const bundles = original.filter((name) => !owned.has(name) || selected.has(name));
    for (const name of selected) {
      if (!bundles.includes(name)) bundles.push(name);
    }
    let changed = bundles.length !== original.length || bundles.some((name, index) => name !== original[index]);
    for (const name of previous.packages) {
      if (!Object.hasOwn(desired, name) && Object.hasOwn(dependencies, name)) {
        delete dependencies[name];
        changed = true;
      }
    }
    for (const [name, entry] of Object.entries(desired)) {
      if (dependencies[name] !== entry.spec) {
        dependencies[name] = entry.spec;
        changed = true;
      }
    }
    if (changed) {
      const next = {
        ...manifest,
        dependencies,
        dsh: { ...dsh, profile: { ...profile, bundles } },
      };
      await writeIfChanged(target, JSON.stringify(next, undefined, 2) + "\n", options.writeFileAtomic, 0o644);
    }
    await writeIfChanged(
      stateTarget,
      JSON.stringify(managed, undefined, 2) + "\n",
      options.writeFileAtomic,
    );
  });
}

function parseCredentialsDocument(yaml, text, filename) {
  if (text === undefined) return new yaml.Document({ version: 1, refs: {} });
  const document = yaml.parseDocument(text, { prettyErrors: true, uniqueKeys: true });
  if (document.errors.length > 0) throw new ReconcileError(`DSH credentials at ${filename} are invalid YAML`);
  if (document.contents == null) return new yaml.Document({ version: 1, refs: {} });
  if (!yaml.isMap(document.contents)) throw new ReconcileError(`DSH credentials at ${filename} must be a YAML map`);
  const version = document.contents.get("version");
  if (version === undefined) {
    // DSH's credential store upgrades the pre-release flat layout on boot. Do
    // the same here so a switch never leaves a pre-release document behind.
    const legacy = document.contents.toJSON();
    if (!isRecord(legacy)) throw new ReconcileError(`DSH credentials at ${filename} must be a YAML map`);
    return new yaml.Document({ version: 1, refs: legacy });
  }
  if (version !== 1) {
    throw new ReconcileError(`DSH credentials at ${filename} declares unsupported version ${JSON.stringify(version)}`);
  }
  return document;
}

function applyCredentialRefs(yaml, document, credentials) {
  const root = document.contents;
  let refs = root.get("refs");
  if (refs === undefined || refs === null) {
    refs = document.createNode({});
    root.set("refs", refs);
  } else if (!yaml.isMap(refs)) {
    throw new ReconcileError("DSH credentials refs must be a YAML map");
  }
  // Missing local sources can simply mean this host has not synced them.
  // Revocation requires removing the source and the corresponding DSH ref.
  for (const [name, value] of Object.entries(credentials)) refs.set(name, value);
}

async function reconcileCredentials(options) {
  if (Object.keys(options.credentials).length === 0) return;
  const target = join(options.dshHome, ".credentials.yaml");
  await options.withFileLock(target, async () => {
    const existing = await readTextIfPresent(target);
    const document = parseCredentialsDocument(options.yaml, existing, target);
    applyCredentialRefs(options.yaml, document, options.credentials);
    await writeIfChanged(target, document.toString(), options.writeFileAtomic);
  });
}

async function loadDshModules(options) {
  const [atomicWrite, yaml] = await Promise.all([
    import(pathToFileURL(options.atomicWriteModulePath).href),
    import(pathToFileURL(options.yamlModulePath).href),
  ]);
  return { withFileLock: atomicWrite.withFileLock, writeFileAtomic: atomicWrite.writeFileAtomic, yaml };
}

export async function reconcile(options) {
  const currentUid = (options.getUid ?? process.getuid)();
  const [modules, credentials, config] = await Promise.all([
    loadDshModules(options),
    readCredentials(options.secretsDir, currentUid),
    readConfigSource(options.configJsonPath),
  ]);
  await mkdir(options.dshHome, { recursive: true, mode: 0o700 });
  await chmod(options.dshHome, 0o700);
  await reconcileProfileManifest({ ...modules, ...options, ...config });
  await reconcileCredentials({ ...modules, ...options, credentials });
}

function requiredOption(values, name) {
  const value = values[name];
  if (typeof value !== "string" || value.length === 0) throw new ReconcileError(`missing --${name}`);
  return value;
}

function commandOptions(argumentsList) {
  const { values } = parseArgs({
    args: argumentsList,
    options: {
      "dsh-home": { type: "string" },
      "profile": { type: "string" },
      "config-json": { type: "string" },
      "secrets-dir": { type: "string" },
      "app-boot-module": { type: "string" },
      "atomic-write-module": { type: "string" },
      "yaml-module": { type: "string" },
    },
  });
  return {
    dshHome: requiredOption(values, "dsh-home"),
    profile: requiredOption(values, "profile"),
    configJsonPath: requiredOption(values, "config-json"),
    secretsDir: requiredOption(values, "secrets-dir"),
    appBootModulePath: values["app-boot-module"],
    atomicWriteModulePath: requiredOption(values, "atomic-write-module"),
    yamlModulePath: requiredOption(values, "yaml-module"),
  };
}

export async function main(argumentsList = process.argv.slice(2), environment = process.env) {
  if (Object.hasOwn(environment, "DRY_RUN")) {
    process.stdout.write("Would reconcile the DSH profile patch and credentials.\n");
    return;
  }
  await reconcile(commandOptions(argumentsList));
}

if (process.argv[1] !== undefined && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main().catch((error) => {
    process.stderr.write(`${error instanceof Error ? error.message : "DSH reconciliation failed"}\n`);
    process.exitCode = 1;
  });
}

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import vm from "node:vm";

const bundle = process.env.MEM_BUNDLE;
assert.equal(typeof bundle, "string", "MEM_BUNDLE must name the built plugin");
const source = String(readFileSync(bundle, "utf8"));
// 2.39.0 起 formatMemoriesForCompaction 依赖 bundle 外部的纯函数模块
// memory-provenance.js：2.x 在 services/，3.0.3 移到 memory/。3.2.0 起
// compaction / session 逻辑进一步拆到 runtime/events.js 与 runtime/sessions.js。
// 按实际布局加载真实源码，以保持测试对发行物的忠实。
const distDir = dirname(bundle);
const provenancePath = [
  join(distDir, "memory", "memory-provenance.js"),
  join(distDir, "services", "memory-provenance.js"),
].find((candidate) => existsSync(candidate));
assert.ok(provenancePath, "memory-provenance.js not found next to the bundle");
const provenanceSource = String(readFileSync(provenancePath, "utf8")).replace(/^export /gm, "");
const modularEventsPath = join(distDir, "runtime", "events.js");
const modularSessionsPath = join(distDir, "runtime", "sessions.js");
const modularLayout = existsSync(modularEventsPath) && existsSync(modularSessionsPath);
const eventsSource = modularLayout ? String(readFileSync(modularEventsPath, "utf8")) : source;
const sessionsSource = modularLayout ? String(readFileSync(modularSessionsPath, "utf8")) : source;
const sessionID = "compacted-fixture";
const directory = "/fixture/project";
const model = { providerID: "session-provider", id: "session-model" };
const fallback = {
  agent: "fallback-agent",
  model: { providerID: "fallback-provider", modelID: "fallback-model" },
  variant: "xhigh",
};
const agentMessages = [{ info: { role: "user", ...fallback } }];
const session = { agent: "session-agent", model: { ...model, variant: "default" } };
const memories = [{ memory: "Keep the selected model and variant", tags: [] }];
const functions = [
  "unwrapSdkData", "resolveSessionAgent", "resolveSessionModel",
  "normalizeTagsKey", "stripMatchingEmbeddedTagsFooter", "formatMemoriesForCompaction",
].map((name) => {
  const candidates = [sessionsSource, eventsSource];
  const found = candidates
    .map((text) => ({ text, match: new RegExp(`^(?:export )?(?:async )?function ${name}\\(`, "m").exec(text) }))
    .find(({ match }) => match);
  assert.ok(found, `missing bundled function ${name}`);
  const { text, match } = found;
  const end = text.indexOf("\n}", match.index);
  assert.ok(end > match.index, `missing closing brace for ${name}`);
  return text.slice(match.index, end + 2).replace(/^export /, "");
}).join("\n");
// event hook 的两种发行物形态（2.x bundle 内对象属性 / 3.0.3 起 startMemoryRuntime 内的
// `if (event.type === ...)` 分支），都归一化为可直接调用的 `async ({ event }) => {...}`。
let eventHook;
const legacyStart = eventsSource.indexOf("        event: async (input) => {");
if (legacyStart >= 0) {
  // 2.x：`event: async (input) => { ... },` 是对象属性，input.event 即事件本体。
  const legacyEnd = eventsSource.indexOf("\n        },\n    };\n};", legacyStart);
  assert.ok(legacyEnd > legacyStart, "missing end of bundled event hook");
  eventHook = `({${eventsSource.slice(legacyStart, legacyEnd + "\n        },".length)}}).event`;
} else if (modularLayout) {
  // 3.2.0：createEventHandler 返回 async (input) => { const event = input.event; ... }，
  // compaction 分支在该函数内，使用闭包里的 ctx/directory/CONFIG 等，故包一层
  // `({ event }) =>` 并保留分支代码。
  const branchStart = eventsSource.indexOf('        if (event.type === "session.compaction.ended") {');
  assert.ok(branchStart >= 0, "missing compaction branch in the modular runtime");
  const branchEnd = eventsSource.indexOf(
    '\n            catch (error) {\n                log("Compaction handler error", { error: String(error) });\n            }\n        }',
    branchStart,
  );
  assert.ok(branchEnd > branchStart, "missing end of compaction branch");
  const block = eventsSource.slice(
    branchStart,
    branchEnd + '\n            catch (error) {\n                log("Compaction handler error", { error: String(error) });\n            }\n        }'.length,
  );
  eventHook = `async ({ event }) => {\n${block}\n}`;
} else {
  // 3.0.3：compaction 逻辑位于 `if (event.type === "session.compaction.ended") {` 分支，
  // 事件由外层 handleEvent 解构传入，故包一层 `({ event }) =>` 并直接调用。
  const branchStart = eventsSource.indexOf('            if (event.type === "session.compaction.ended") {');
  assert.ok(branchStart >= 0, "missing compaction branch in the runtime");
  const branchEnd = eventsSource.indexOf(
    '\n                    log("Compaction handler error", { error: String(error) });\n                }\n            }\n        },',
    branchStart,
  );
  assert.ok(branchEnd > branchStart, "missing end of compaction branch");
  const block = eventsSource.slice(
    branchStart,
    branchEnd + '\n                    log("Compaction handler error", { error: String(error) });\n                }\n            }'.length,
  );
  eventHook = `async ({ event }) => {\n${block}\n}`;
}

function fixture(current = session, options = {}) {
  const effects = { requests: [], logs: [], searches: [], reads: [], messages: [], toasts: [] };
  const client = { tui: {
    showToast: async (input) => { effects.toasts.push(structuredClone(input)); },
  }, session: {
    get: async (input) => {
      effects.reads.push(structuredClone(input));
      if (options.getError) throw options.getError;
      return options.rawResponse ? current : { data: current };
    },
    messages: async (input) => {
      effects.messages.push(structuredClone(input));
      return { data: options.messages ?? [] };
    },
    prompt: async (input) => { effects.requests.push(structuredClone(input)); },
  } };
  if (options.noGet) delete client.session.get;
  const context = vm.createContext({
    ctx: { client }, directory,
    // 必须是可构造的 Date 子类：memory-provenance 里有 `value instanceof Date` / `new Date(...)`。
    Date: class extends globalThis.Date { static now() { return 123; } },
    CONFIG: { compaction: { enabled: options.enabled ?? true, memoryLimit: 7 } },
    // 2.41.1+ 的 event hook 头部读取 setup 作用域的清理守卫；桩为"未清理"。
    // （CONFIG.autoCaptureEnabled 缺省为假，捕获/看门狗特性路径在本测试中不进入。）
    cleanedUp: false,
    isConfigured: () => options.configured ?? true,
    getTags: (path) => {
      assert.equal(path, directory);
      return { project: { tag: "fixture-project" } };
    },
    memoryClient: {
      searchMemoriesBySessionID: async (...args) => {
        effects.searches.push(args);
        return options.memoriesResult ?? { success: true, results: memories };
      },
    },
    log: (...args) => effects.logs.push(structuredClone(args)),
  });
  vm.runInContext(`${provenanceSource}\n${functions}\nconst EMBEDDED_TAGS_FOOTER_RE = /\\n*Tags: ([^\\n]*)\\s*$/;`, context);
  const event = vm.runInContext(`(${eventHook})`, context);
  // 2.x 的 hook 对任意 event.type 都进入注入路径；3.0.3 只认 session.compaction.ended，
  // 故默认类型按发行物形态选择，其余用例显式传入的类型照旧。
  const compactionType = legacyStart >= 0 ? "session.compacted" : "session.compaction.ended";
  return {
    effects,
    compact: (properties = { sessionID }, type = compactionType) => event({ event: { type, properties } }),
  };
}

function injectedBody(effects, agent = session.agent) {
  assert.equal(effects.requests.length, 1);
  const { path, body } = effects.requests[0];
  assert.deepEqual(path, { id: sessionID });
  assert.equal(body.agent, agent);
  assert.equal(body.noReply, true);
  assert.equal(body.parts.length, 1);
  assert.equal(body.parts[0].id, "prt-compaction-123");
  assert.equal(body.parts[0].type, "text");
  assert.equal(body.parts[0].synthetic, true);
  assert.equal(typeof body.parts[0].text, "string");
  assert.ok(body.parts[0].text.trim().length > 0);
  assert.deepEqual(effects.searches, [[sessionID, "fixture-project", 7]]);
  assert.equal(effects.toasts.length, 1);
  assert.equal(effects.toasts[0].body.variant, "success");
  return body;
}

// 上游（PR #326）在模型无法解析时"behaves as before"：仍按 agent 注入但绝不带 model/variant，
// 保证 fallback agent 的模型永远不会顶掉会话模型。
function injectedWithoutModel(effects, agent = fallback.agent) {
  assert.equal(effects.requests.length, 1, "model-less injection still happens (upstream keeps pre-patch behaviour)");
  const { path, body } = effects.requests[0];
  assert.deepEqual(path, { id: sessionID });
  assert.equal(body.agent, agent);
  assert.equal(Object.hasOwn(body, "model"), false, "an unresolved model must never inject the agent's fallback model");
  assert.equal(Object.hasOwn(body, "variant"), false);
  assert.equal(body.noReply, true);
  assert.equal(body.parts.length, 1);
  assert.equal(body.parts[0].id, "prt-compaction-123");
  assert.equal(body.parts[0].type, "text");
  assert.equal(body.parts[0].synthetic, true);
  assert.equal(typeof body.parts[0].text, "string");
  assert.ok(body.parts[0].text.trim().length > 0);
  assert.deepEqual(effects.searches, [[sessionID, "fixture-project", 7]]);
  assert.equal(effects.toasts.length, 1);
  assert.equal(effects.toasts[0].body.variant, "success");
  assert.ok(effects.logs.some(([message, data]) =>
    message === "Compaction memory injected" &&
    data.sessionID === sessionID && data.model === null));
  assert.equal(effects.logs.some(([message]) => message === "Compaction handler error"), false);
}

for (const rawResponse of [false, true]) {
  test(`compaction preserves the session model in the injection request (${rawResponse ? "raw" : "SDK data"})`, async () => {
    const { compact, effects } = fixture(session, { rawResponse });
    await compact();
    const body = injectedBody(effects);
    assert.deepEqual(body.model, { providerID: model.providerID, modelID: model.id });
    assert.notDeepEqual(body.model, fallback.model);
    // 上游（PR #326）按 OpenCode 自身的归一化省略 "default" variant，省略即默认 variant。
    assert.equal(Object.hasOwn(body, "variant"), false);
    assert.notEqual(body.agent, fallback.agent);
    assert.deepEqual(effects.reads, [{ path: { id: sessionID } }, { path: { id: sessionID } }]);
    assert.ok(effects.logs.some(([message]) => message === "Compaction memory injected"));
  });
}

test("compaction keeps a non-default variant", async () => {
  const { compact, effects } = fixture({ ...session, model: { ...model, variant: "medium" } });
  await compact();
  const body = injectedBody(effects);
  assert.deepEqual(body.model, { providerID: model.providerID, modelID: model.id });
  assert.equal(body.variant, "medium");
});

for (const variant of [undefined, "", null, 0, false, {}, []]) {
  test(`compaction omits missing, empty or invalid variant ${JSON.stringify(variant)}`, async () => {
    const currentModel = variant === undefined ? model : { ...model, variant };
    const { compact, effects } = fixture({ ...session, model: currentModel });
    await compact();
    const body = injectedBody(effects);
    assert.deepEqual(body.model, { providerID: model.providerID, modelID: model.id });
    assert.equal(Object.hasOwn(body, "variant"), false);
  });
}

for (const invalidModel of [
  undefined, null, {}, { providerID: model.providerID, modelID: model.id },
  { providerID: 42, id: model.id }, { providerID: model.providerID, id: false },
]) {
  test(`compaction omits an unresolved model ${JSON.stringify(invalidModel)} despite a message agent`, async () => {
    const { compact, effects } = fixture({ model: invalidModel }, { messages: agentMessages });
    await compact();
    injectedWithoutModel(effects);
    assert.deepEqual(effects.messages, [{ path: { id: sessionID } }]);
    assert.deepEqual(effects.reads, [{ path: { id: sessionID } }, { path: { id: sessionID } }]);
  });
}

// 上游 resolveSessionModel 只校验 typeof 为 string，空/空白 providerID 与 id 视为已解析并原样透传。
for (const oddModel of [
  { providerID: "", id: model.id }, { providerID: model.providerID, id: "" },
  { providerID: " \t", id: model.id }, { providerID: model.providerID, id: " \t" },
]) {
  test(`compaction passes the session model through verbatim for ${JSON.stringify(oddModel)}`, async () => {
    const { compact, effects } = fixture({ model: oddModel }, { messages: agentMessages });
    await compact();
    const body = injectedBody(effects, fallback.agent);
    assert.deepEqual(body.model, { providerID: oddModel.providerID, modelID: oddModel.id });
    assert.equal(Object.hasOwn(body, "variant"), false);
  });
}

test("session.get failure falls back to a model-less injection and logs the resolver error", async () => {
  const { compact, effects } = fixture(session, {
    getError: new Error("fixture read failed"),
    messages: agentMessages,
  });
  await compact();
  injectedWithoutModel(effects);
  assert.deepEqual(effects.messages, [{ path: { id: sessionID } }]);
  assert.deepEqual(effects.reads, [{ path: { id: sessionID } }, { path: { id: sessionID } }]);
  assert.ok(effects.logs.some(([message, data]) =>
    message === "resolveSessionModel: session.get failed" &&
    data.sessionID === sessionID && data.error === "Error: fixture read failed"));
});

test("unavailable session.get falls back to a model-less injection", async () => {
  const { compact, effects } = fixture(session, {
    noGet: true, messages: agentMessages,
  });
  await compact();
  injectedWithoutModel(effects);
  assert.deepEqual(effects.reads, []);
  assert.deepEqual(effects.messages, [{ path: { id: sessionID } }]);
});

test("SDK error-only response falls back to a model-less injection", async () => {
  const { compact, effects } = fixture(
    { error: { name: "SessionReadError", message: "fixture SDK read failed" } },
    { rawResponse: true, messages: agentMessages },
  );
  await compact();
  injectedWithoutModel(effects);
  assert.deepEqual(effects.reads, [{ path: { id: sessionID } }, { path: { id: sessionID } }]);
});

test("SDK error with data still resolves the model from the data payload", async () => {
  const { compact, effects } = fixture(
    { data: session, error: { name: "SessionReadError", message: "fixture SDK read failed" } },
    { rawResponse: true, messages: agentMessages },
  );
  await compact();
  const body = injectedBody(effects);
  assert.deepEqual(body.model, { providerID: model.providerID, modelID: model.id });
  assert.equal(Object.hasOwn(body, "variant"), false);
  assert.deepEqual(effects.reads, [{ path: { id: sessionID } }, { path: { id: sessionID } }]);
});

test("unresolved session agent skips injection rather than selecting the fallback agent", async () => {
  const { compact, effects } = fixture({ model: session.model });
  await compact();
  assert.deepEqual(effects.requests, []);
  assert.deepEqual(effects.toasts, []);
  assert.ok(effects.logs.some(([message]) =>
    message === "Compaction: skipped memory injection because session agent could not be resolved"));
});

test("non-compaction events and compaction guards do not inject memory", async () => {
  for (const options of [
    { configured: false }, { enabled: false },
    { memoriesResult: { success: true, results: [] } },
    { memoriesResult: { success: false, results: memories } },
  ]) {
    const { compact, effects } = fixture(session, options);
    await compact();
    assert.deepEqual(effects.requests, []);
    assert.deepEqual(effects.toasts, []);
    assert.deepEqual(effects.reads, []);
  }
  const { compact, effects } = fixture();
  await compact({});
  await compact({ sessionID }, "message.updated");
  assert.deepEqual(effects.requests, []);
  assert.deepEqual(effects.toasts, []);
  assert.deepEqual(effects.searches, []);
});

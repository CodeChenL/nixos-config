"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

function createStyle(values = {}) {
  const properties = new Map(Object.entries(values));
  const priorities = new Map();
  return {
    properties,
    get width() { return properties.get("width") ?? ""; },
    get inlineSize() { return properties.get("inline-size") ?? ""; },
    get overflow() { return properties.get("overflow") ?? ""; },
    get visibility() { return properties.get("visibility") ?? ""; },
    setProperty(name, value, priority = "") {
      properties.set(name, String(value));
      priorities.set(name, priority);
    },
    removeProperty(name) {
      properties.delete(name);
      priorities.delete(name);
    },
    getPropertyPriority(name) { return priorities.get(name) ?? ""; },
  };
}

function createAttributes(values = {}) {
  const attributes = new Map(Object.entries(values));
  return {
    getAttribute(name) { return attributes.has(name) ? attributes.get(name) : null; },
    setAttribute(name, value) { attributes.set(name, String(value)); },
    removeAttribute(name) { attributes.delete(name); },
    hasAttribute(name) { return attributes.has(name); },
    toggleAttribute(name, force) {
      if (force) attributes.set(name, "");
      else attributes.delete(name);
    },
  };
}

function loadResizeFunctions(document, HTMLElement, frames) {
  const source = fs.readFileSync(require.resolve("../workspace-resize-patch.js"), "utf8");
  const start = source.indexOf("function prepareOffscreenMarkdown");
  const end = source.indexOf("function endWorkspaceResize");
  assert.ok(start >= 0 && end > start);
  return vm.runInNewContext(source.slice(start, end) + "\n({ createWorkspaceResizePreview, resizeWorkspace })", {
    document,
    HTMLElement,
    getComputedStyle: () => ({ contentVisibility: "visible" }),
    requestAnimationFrame: callback => {
      const id = ++frames.id;
      frames.callbacks.set(id, callback);
      return id;
    },
    cancelAnimationFrame: id => frames.callbacks.delete(id),
  });
}

test("full-width layout does not mount a duplicate overlay composer", () => {
  const source = fs.readFileSync(require.resolve("../workspace-resize-patch.js"), "utf8");
  const edit = source.match(/'const retainResizeComposer=([^']+)'/);
  assert.ok(edit);
  const expression = edit[1].match(/useWorkspaceResizeComposer\(d,(.+)\);let ed=/)[1];
  const evaluate = fullWidth => vm.runInNewContext(expression, { $: fullWidth, T: null, k: true, E: false, j: "thread", z: "host" });
  assert.equal(evaluate(true), false);
  assert.equal(evaluate(false), "host");
});

function createFixture() {
  const frames = { id: 0, callbacks: new Map() };
  const pane = Object.assign(createAttributes(), {
    style: createStyle({ width: "430px" }),
  });
  const paneContent = { style: createStyle({ width: "430px" }) };
  const container = { style: createStyle({ overflow: "hidden" }) };
  const content = Object.assign(createAttributes(), {
    style: createStyle({ width: "1170px" }),
    parentElement: container,
    querySelector: () => null,
    contains: () => false,
  });
  const titlebar = { style: createStyle() };
  const shell = { querySelector: () => titlebar };
  const row = { querySelector: () => content };
  const handle = Object.assign(createAttributes({ "aria-valuenow": "430" }), {
    closest(selector) {
      if (selector.startsWith("aside")) return pane;
      return null;
    },
  });
  Object.assign(pane, {
    parentElement: row,
    querySelector: () => paneContent,
    closest: selector => selector === "[data-app-shell-unified-tab-strip]" ? shell : null,
  });
  const overlay = Object.assign(createAttributes(), {
    querySelector: selector => selector === '[contenteditable="true"]' ? {} : null,
  });
  const composer = Object.assign(createAttributes({ "data-codex-resize-composer": "preview" }), {
    closest: () => overlay,
    dataset: { codexResizeComposer: "preview" },
  });
  class HTMLElement {
    blur() { document.activeElement = null; }
  }
  const document = {
    activeElement: null,
    querySelectorAll: selector => selector === "[data-codex-resize-composer]" ? [composer] : [],
  };
  const functions = loadResizeFunctions(document, HTMLElement, frames);
  const flush = () => {
    while (frames.callbacks.size) {
      const pending = [...frames.callbacks.values()];
      frames.callbacks.clear();
      for (const callback of pending) callback();
    }
  };
  return { ...functions, flush, handle, pane, paneContent, content, container, titlebar, overlay, document, HTMLElement };
}

test("workspace preview keeps titlebar, pane and composer synchronized through repeated transitions", () => {
  const fixture = createFixture();
  const preview = fixture.createWorkspaceResizePreview(fixture.handle);
  assert.ok(preview);

  preview.resize(700);
  fixture.flush();
  assert.equal(fixture.pane.style.inlineSize, "700px");
  assert.equal(fixture.paneContent.style.inlineSize, "700px");
  assert.equal(fixture.content.style.inlineSize, "100%");
  assert.equal(fixture.titlebar.style.properties.get("--codex-workspace-resize-titlebar-width"), "700px");
  assert.equal(fixture.handle.getAttribute("aria-valuenow"), "700");

  const editor = new fixture.HTMLElement();
  fixture.document.activeElement = editor;
  fixture.content.contains = node => node === editor;
  preview.resize(1820, fixture.overlay, true);
  fixture.flush();
  assert.equal(fixture.content.style.inlineSize, "900px");
  assert.equal(fixture.container.style.properties.get("overflow"), "clip");
  assert.equal(fixture.document.activeElement, null);
  assert.ok(fixture.overlay.hasAttribute("data-codex-resize-show-composer"));
  assert.ok(fixture.content.hasAttribute("data-codex-resize-hide-thread-composer"));

  preview.resize(620, undefined, false);
  fixture.flush();
  assert.equal(fixture.content.style.inlineSize, "100%");
  assert.equal(fixture.container.style.properties.get("overflow"), "hidden");
  assert.equal(fixture.titlebar.style.properties.get("--codex-workspace-resize-titlebar-width"), "620px");
  assert.equal(fixture.overlay.hasAttribute("data-codex-resize-show-composer"), false);
  assert.equal(fixture.content.hasAttribute("data-codex-resize-hide-thread-composer"), false);

  preview.finish();
  preview.finish();
  assert.equal(fixture.pane.style.inlineSize, "");
  assert.equal(fixture.paneContent.style.inlineSize, "");
  assert.equal(fixture.content.style.inlineSize, "");
  assert.equal(fixture.titlebar.style.properties.has("--codex-workspace-resize-titlebar-width"), false);
  assert.equal(fixture.handle.getAttribute("aria-valuenow"), "430");
});

test("full-width handoff returns to one controlled split-width preview", () => {
  const fixture = createFixture();
  const committed = [];
  const gesture = {
    captureTarget: fixture.handle,
    lastSize: 1800,
    workspaceLimits: {
      fullWidth: 1500,
      minimum: 320,
      isFullWidth: () => false,
    },
  };

  fixture.resizeWorkspace(gesture, 320, 1600, width => committed.push(width));
  fixture.flush();
  assert.equal(gesture.resumeWithNativeSize, undefined);
  assert.equal(fixture.pane.style.inlineSize, "1820px");
  assert.ok(fixture.overlay.hasAttribute("data-codex-resize-show-composer"));

  gesture.lastSize = 600;
  fixture.resizeWorkspace(gesture, 320, 1600, width => committed.push(width));
  assert.deepEqual(committed, []);
  fixture.resizeWorkspace(gesture, 320, 1600, width => committed.push(width));
  fixture.flush();
  assert.equal(fixture.pane.style.inlineSize, "600px");
  assert.equal(fixture.titlebar.style.properties.get("--codex-workspace-resize-titlebar-width"), "600px");
  assert.equal(fixture.overlay.hasAttribute("data-codex-resize-show-composer"), false);
  assert.deepEqual(committed, []);

  gesture.preview.finish();
  assert.equal(fixture.pane.style.inlineSize, "");
  assert.equal(fixture.content.hasAttribute("data-codex-resize-hide-thread-composer"), false);
});


function loadPinMainStyleProperties() {
  const source = fs.readFileSync(require.resolve("../workspace-resize-patch.js"), "utf8");
  const start = source.indexOf("function pinMainStyleProperties");
  const end = source.indexOf("const assets = process.argv[2]", start);
  assert.ok(start >= 0 && end > start);
  return vm.runInNewContext(source.slice(start, end) + "\npinMainStyleProperties", {
    fs,
    path,
    createHash: () => ({
      update() { return this; },
      digest: () => "d562dcb3f307904b0d6820b670692f6756c6e7218b08ccf1a6deb3543fd96403",
    }),
  });
}

test("style property pinning runs before minified resize anchor matching", () => {
  const source = fs.readFileSync(require.resolve("../workspace-resize-patch.js"), "utf8");
  const pinCall = source.indexOf("pinMainStyleProperties(assets);");
  const patches = source.indexOf("const patches =");
  assert.ok(pinCall >= 0 && patches > pinCall);
});

test("style property pinning is content addressed and ignores Chromium versions", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "codex-style-pin-"));
  try {
    const renderer = path.join(root, "webview");
    const assets = path.join(renderer, "assets", "async");
    fs.mkdirSync(assets, { recursive: true });
    const rules = Array.from({ length: 119 }, (_, index) =>
      `@property --pin-${index}{syntax:"<length>";inherits:false;initial-value:0}`).join("");
    const edgeFade = '@property --edge-fade-distance{syntax:"<length>";inherits:false;initial-value:1rem}';
    const css = `${rules}${edgeFade}body{color:red}`;
    fs.writeFileSync(path.join(assets, "6b01a35fad9b.css"), css);
    for (const document of ["index.html", "detached-window.html"]) {
      fs.writeFileSync(path.join(renderer, document), "<html><head></head><body></body></html>");
    }

    loadPinMainStyleProperties()(assets, "0.0.0");

    const script = fs.readFileSync(path.join(renderer, "assets", "workspace-style-properties.js"), "utf8");
    assert.match(script, /CSS\.registerProperty/u);
    assert.equal((script.match(/"name":"--pin-/gu) ?? []).length, 119);
    assert.doesNotMatch(script, /--edge-fade-distance/u);
    for (const document of ["index.html", "detached-window.html"]) {
      assert.match(fs.readFileSync(path.join(renderer, document), "utf8"),
        /workspace-style-properties\.js/u);
    }
    const pinnedCss = fs.readFileSync(path.join(assets, "6b01a35fad9b.css"), "utf8");
    assert.doesNotMatch(pinnedCss, /@property --pin-/u);
    assert.match(pinnedCss, /@property --edge-fade-distance/u);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

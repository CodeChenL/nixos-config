"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const patchPath = path.resolve(__dirname, "..", "dreamskin-patch.js");

function patchSource() {
  return fs.readFileSync(patchPath, "utf8");
}

test("Linux keeps the legacy tab paint-through exception off the unified titlebar", () => {
  const source = patchSource();
  const headerCss = source.match(/const linuxFramelessHeaderCss = \x60([\s\S]*?)\x60;/u)?.[1];
  assert.ok(headerCss);
  const tick = String.fromCharCode(96);
  assert.doesNotMatch(source, /linuxNativeTabCss/u);
  assert.ok(source.includes(
    "const combinedCss = " + tick +
      "${coreCss}\\n${safeCssRuntime}\\n${linuxFramelessHeaderCss}\\n${linuxNativeSurfacesCss}\\n" + tick + ";",
  ));
  assert.match(headerCss, /main:is\([\s\S]*?:has\(\[data-app-shell-tab-strip-controller="right"\]\) > header:is\(/u);
  assert.match(headerCss, /:not\(\[data-app-shell-titlebar\]\)/u);
  assert.match(headerCss, /background:\s*transparent\s*!important/u);
  assert.match(headerCss, /backdrop-filter:\s*none\s*!important/u);
  assert.doesNotMatch(headerCss, /data-app-shell-tab-close-button/u);
  assert.doesNotMatch(headerCss, /(?:visibility|opacity|color):[^;]*!important/u);
  assert.ok(source.includes(
    'linuxCompatibilityExceptions: ["right-panel-tabs-header-paint-through"]',
  ));
});

test("Linux adds native fade, home suggestions and composer utility selectors", () => {
  const source = patchSource();
  const overrides = source.match(/const linuxSelectorOverrides = \{([\s\S]*?)\n  \};/u)?.[1];
  assert.ok(overrides, "linuxSelectorOverrides block missing");
  assert.match(overrides, /"main-content-top-fade"/u);
  assert.match(overrides, /"home-suggestions"/u);
  assert.match(overrides, /"home-utility":[^\n]*\[data-composer-utility-rail\]\[data-composer-rail-placement="above"\]/u);
  assert.match(overrides, /\[data-app-shell-main-content-top-fade\]:not\(:has\(\*\)\)/u);
  assert.doesNotMatch(overrides, /"(?:header-tint|markdown|overlay-dialog)":/u);
  assert.doesNotMatch(overrides, /"(?:left-panel|message)"/u);
  assert.match(overrides, /"main-content-top-fade":[^\n]*:where\(div\[aria-hidden="true"\]\[class~="top-0"\]\[class\*="--app-shell-content-fade-height"\]\)\[class\*="--app-shell-content-fade,"\]/u);
  assert.ok(source.includes(
    "linuxSelectorOverrides: Object.keys(linuxSelectorOverrides)",
  ));
});

test("native shell aliases retain upstream declarations and scope header matching to the original rules", () => {
  const source = patchSource();
  const helpers = source.slice(source.indexOf("function replaceRuntimeAnchor"), source.indexOf("async function buildPayload"));
  const mapSelectors = vm.runInNewContext(helpers + "\nmapNativeShellSelectors");
  const input = `
__DREAM_SELECTOR_SHELL_MAIN__:has(__DREAM_SELECTOR_HOME_ROUTE_CSS__)
  > __DREAM_SELECTOR_HEADER_TINT__ { color: var(--ds-text); }
__DREAM_SELECTOR_SHELL_MAIN__ article { padding: 2px; }
:is(div, section, aside)[class~="bg-token-main-surface-primary"] { background: transparent !important; }
div[class~="bg-token-main-surface-primary"][class~="border-l"] { backdrop-filter: blur(10px) saturate(106%) !important; }
__DREAM_SELECTOR_HOME_ROUTE__ __DREAM_SELECTOR_PROJECT_SELECTOR__ > button { background: inherit; }
__DREAM_SELECTOR_HOME_ROUTE__ div:has(> .horizontal-scroll-fade-mask __DREAM_SELECTOR_PROJECT_SELECTOR__) { padding-top: 28px; }
__DREAM_SELECTOR_HOME_SUGGESTIONS__ button:hover { transform: translateY(-2px); }
html[data-dream-shell="dark"] :is([class~="group/application-menu-top-bar"], [class*="_ApplicationMenuTopBar_"]) { backdrop-filter: blur(24px); }
html[data-dream-shell="dark"] :is([class~="group/application-menu-top-bar"], [class*="_ApplicationMenuTopBar_"]) :is(button, svg) { color: inherit; }
html[data-dream-skin="active"][style*="--ds-upload-panel-alpha:"] [role="menu"] { color: inherit; }
`;
  const output = mapSelectors(input);
  assert.match(output, /\[data-app-shell-unified-tab-strip\]\):has\(__DREAM_SELECTOR_HOME_ROUTE_CSS__\)/u);
  assert.match(output, /^__DREAM_SELECTOR_SHELL_MAIN__ article /mu);
  assert.match(output, /\[data-codex-xterm\]/u);
  assert.match(output, /\[data-app-shell-tabs\] > div/u);
  assert.match(output, /\[data-composer-navigation-target="workspace-project"\]/u);
  assert.match(output, /div:has\(> \.horizontal-scroll-fade-mask :is\(__DREAM_SELECTOR_PROJECT_SELECTOR__, \[data-ds-part="project-list"\]\)\)/u);
  assert.match(output, /button:not\(:where\(\[class~="group\/home-suggestions-header"\] \*\)\):hover/u);
  const applicationMenu = ':where([data-app-shell-frame][data-app-shell-application-menu-bar="true"] > div):has(> [role="menubar"])';
  assert.equal(output.split(applicationMenu).length, 3);
  assert.equal(output.split('[class*="_ApplicationMenuTopBar_"]').length, 3);
  assert.ok(output.includes('html[data-dream-skin="active"][data-dream-upload-alpha="true"] [role="menu"]'));
  assert.deepEqual(output.match(/\{[^{}]*\}/gu), input.match(/\{[^{}]*\}/gu));
});

test("the skin uses upstream art and message paint, with a fallback for nested thread footers", () => {
  const css = patchSource().match(/const linuxNativeSurfacesCss = \x60([\s\S]*?)\x60;/u)?.[1];
  assert.ok(css);
  assert.doesNotMatch(css, /--dream-skin-art|data-user-message-bubble|data-local-conversation-final-assistant/u);
  assert.match(css, /\.thread-scroll-container\[data-ds-part="thread"\]:has\(\[data-thread-scroll-footer\]\) \{\s*backdrop-filter: none !important;/u);
  assert.match(css, /\[data-ds-part="dialog"\]\[popover="hint"\]:has\(> \[data-anchor-positioning\]\) \{\s*background: transparent !important;\s*border-color: transparent !important;\s*box-shadow: none !important;/u);
});

test("Linux uses the upstream Windows shell declarations on its application shell", () => {
  const source = patchSource();
  assert.doesNotMatch(source, /^\s*"composer-chrome":/mu);
  assert.match(source, /selector:\s*linuxSelectorOverrides\[entry\.key\]\s*\?\?\s*entry\.selector/u);
  assert.match(source, /path\.join\(options\.source, "tools\/windows-shell\.css"\)/u);
  assert.match(source, /mapNativeShellSelectors\(adaptWindowsReducedMotionCss\(adaptWindowsHomeCss\(sourceCss\)\) \+ windowsShellCss\)/u);
  const helpers = source.slice(source.indexOf("function replaceRuntimeAnchor"), source.indexOf("async function buildPayload"));
  const mapWindowsShellCss = vm.runInNewContext(helpers + "\nmapWindowsShellCss");
  const input = `
html[data-codex-os="win32"] [data-app-shell-titlebar="true"]::after { content: none !important; }
html[data-codex-os="win32"] [data-app-shell-workspace-row] > aside.app-shell-left-panel { border-top-right-radius: 0 !important; }
html[data-codex-os="win32"] [data-codex-composer-root][data-composer-placement="thread"] [data-ds-part="composer"] { backdrop-filter: blur(16px) saturate(108%) !important; }
`;
  const output = mapWindowsShellCss(input);
  assert.match(output, /html\[data-codex-os="linux"\] \[data-app-shell-titlebar="true"\]::after/u);
  assert.match(output, /:is\(\[data-app-shell-workspace-row\], \[data-app-shell-workspace-row\] > \[data-app-shell-workspace\]\) > aside\.app-shell-left-panel/u);
  assert.deepEqual(output.match(/\{[^{}]*\}/gu), input.match(/\{[^{}]*\}/gu));
});

test("the integrated home project selector gets its theme part without changing the legacy layout selector", () => {
  const source = patchSource();
  const start = source.indexOf("  const runtimeContract = {");
  const end = source.indexOf("\n  };", start) + "\n  };".length;
  assert.ok(start >= 0 && end > start);
  const project = { key: "project-selector", selector: ".group\\/project-selector" };
  const { selectors } = vm.runInNewContext(source.slice(start, end) + "\nruntimeContract", {
    selectorContract: {}, selectors: [project],
  });
  assert.match(selectors[0].selector, /^\.group\\\/project-selector, /u);
  assert.match(selectors[0].selector, /\[data-composer-placement="home"\].*\[data-composer-rail-placement="above"\].*ClearableSelectorTrigger.*:has\(> button\[data-composer-navigation-target="workspace-project"\]\)/u);
  assert.equal(project.selector, ".group\\/project-selector");
});

test("DreamSkin disable flag crosses the preload bridge into the sandboxed renderer", () => {
  const source = patchSource();
  assert.match(source, /isDreamSkinDisabled:\(\)=>process\.env\.CODEX_DREAMSKIN_DISABLE==="1"/u);
  const injection = source.match(/const injection = `([\s\S]*?)`;\n/u)?.[1];
  assert.ok(injection, "DreamSkin injection block missing");
  assert.ok(injection.includes("globalThis.electronBridge?.isDreamSkinDisabled?.()"));
  assert.doesNotMatch(injection, /globalThis\.process\?\.env\?\.CODEX_DREAMSKIN_DISABLE/u);
});

test("DreamSkin uses the upstream predicate manifest and refreshes it before the deferred scan", () => {
  const source = patchSource();
  assert.match(source, /tools\/css-predicate-cache\.mjs/u);
  assert.match(source, /"__DREAM_SKIN_CSS_PREDICATES_JSON__"/u);
  assert.match(source, /selector !== ":has\(\*\)"/u);
  assert.match(source, /if \(predicatesChanged\) refreshPredicates\(\);\s*if \(predicatesChanged \|\| elementsChanged\) scheduleEnsure\(\{ scope: true, parts: true \}, 80\);/u);

  const onChildren = source.match(/if \(record.type !== "attributes"\) \{[\s\S]*?\n        \}/u)?.[0]
    ?.replaceAll('${mutationLandmarks}', '"table"');
  assert.ok(onChildren);
  const check = vm.runInNewContext("(record) => { let elementsChanged = false; const predicatesChanged = (() => {" +
    onChildren + "})(); return [predicatesChanged, elementsChanged]; }");
  const mutation = (addedNodes, removedNodes) => Array.from(check({ type: "childList", addedNodes, removedNodes }));
  const element = (tag, descendants = []) => ({
    nodeType: 1, matches: (selector) => tag === selector,
    querySelector: (selector) => descendants.find((node) => node.matches(selector)),
  });
  assert.deepEqual(mutation([{ nodeType: 3 }], [{ nodeType: 8 }]), [false, false]);
  assert.deepEqual(mutation([element("p")], []), [false, true]);
  assert.deepEqual(mutation([], [element("div", [element("table")])]), [true, true]);

  const builder = source.match(/^function predicateMutationLandmarks[\s\S]*?^\}/mu)?.[0];
  const landmarks = vm.runInNewContext("(" + builder + ")");
  const manifest = (selector, relation = "descendant") => [{ branches: [{ selector, relation }] }];
  assert.equal(landmarks(manifest("table")), "table");
  assert.equal(landmarks(manifest("table", "adjacent")), "*");
  assert.equal(landmarks(manifest("li + li")), "*");
});

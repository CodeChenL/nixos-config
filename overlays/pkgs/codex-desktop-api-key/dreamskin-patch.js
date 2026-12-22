"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");
const sourceMapModule = process.env.CODEX_BUNDLE_SOURCE_MAP
  ?? path.join(__dirname, "bundle-source-map.js");
const { withSourceMap } = require(sourceMapModule);

const root = path.resolve(process.argv[2] ?? process.cwd());

function fail(message) {
  throw new Error(`DreamSkin Linux patch: ${message}`);
}

function parseArguments(argv) {
  const options = {
    source: null,
    theme: null,
    allowPlatformMismatch: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index];
    if (argument === "--allow-platform-mismatch") {
      options.allowPlatformMismatch = true;
      continue;
    }
    if (argument === "--source" || argument === "--theme") {
      const value = argv[index + 1];
      if (!value || value.startsWith("--")) fail(`${argument} requires a path`);
      options[argument === "--source" ? "source" : "theme"] = path.resolve(value);
      index += 1;
      continue;
    }
    fail(`unknown argument: ${argument}`);
  }
  if (!options.source || !options.theme) fail("--source and --theme are required");
  return options;
}

const DREAM_SKIN_DISABLE_BRIDGE = 'isDreamSkinDisabled:()=>process.env.CODEX_DREAMSKIN_DISABLE==="1",';
const DREAM_SKIN_DISABLE_RENDERER_CHECK = "globalThis.electronBridge?.isDreamSkinDisabled?.()";
const DREAM_SKIN_DISABLE_LEGACY_CHECK = 'globalThis.process?.env?.CODEX_DREAMSKIN_DISABLE==="1"';

function patchPreloadBridge() {
  const preloadPath = path.join(root, ".vite", "build", "preload.js");
  regularFile(preloadPath, "Electron preload");
  const source = fs.readFileSync(preloadPath, "utf8");
  if (source.includes(DREAM_SKIN_DISABLE_BRIDGE)) return;
  const anchor = "buildFlavor:ef,deviceCheckSupported";
  if (source.split(anchor).length !== 2) fail("expected exactly one Electron preload bridge anchor");
  const patchedSource = source.replace(anchor, `${DREAM_SKIN_DISABLE_BRIDGE}${anchor}`);
  try {
    new Function(patchedSource);
  } catch (error) {
    fail(`Electron preload bridge syntax validation failed: ${error.message}`);
  }
  const mapped = withSourceMap({
    assetName: path.basename(preloadPath),
    originalSource: source,
    patchedSource,
  });
  fs.writeFileSync(preloadPath, mapped.source);
  fs.writeFileSync(path.join(path.dirname(preloadPath), mapped.mapName), mapped.mapText);
}

function readJson(filePath, label) {
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch (error) {
    fail(`${label} is not valid JSON: ${error.message}`);
  }
}

function hash(bytes) {
  return crypto.createHash("sha256").update(bytes).digest("hex");
}

function compareSemver(left, right) {
  const a = left.split(".").map(Number);
  const b = right.split(".").map(Number);
  for (let index = 0; index < 3; index += 1) {
    if (a[index] !== b[index]) return a[index] - b[index];
  }
  return 0;
}

function regularFile(filePath, label) {
  const stat = fs.lstatSync(filePath);
  if (!stat.isFile() || stat.isSymbolicLink()) fail(`${label} must be a regular file`);
  return stat;
}

function listFiles(directory) {
  const files = [];
  const walk = (current, prefix) => {
    for (const entry of fs.readdirSync(current, { withFileTypes: true })) {
      const relative = prefix ? `${prefix}/${entry.name}` : entry.name;
      const absolute = path.join(current, entry.name);
      if (entry.isSymbolicLink()) fail(`theme package contains a symlink: ${relative}`);
      if (entry.isDirectory()) walk(absolute, relative);
      else if (entry.isFile()) files.push(relative);
      else fail(`theme package contains a non-file entry: ${relative}`);
    }
  };
  walk(directory, "");
  return files.sort();
}

function resolveThemeRoot(directory) {
  const entries = fs.readdirSync(directory, { withFileTypes: true });
  if (entries.some((entry) => entry.isFile() && entry.name === "manifest.json")) return directory;
  const directories = entries.filter((entry) => entry.isDirectory());
  const files = entries.filter((entry) => entry.isFile());
  if (directories.length === 1 && files.length === 0) {
    const nested = path.join(directory, directories[0].name);
    if (fs.existsSync(path.join(nested, "manifest.json"))) return nested;
  }
  fail("theme package must contain manifest.json at its root or one wrapper directory below it");
}

function compileSelectorTokens(source, selectorMap, label) {
  const compiled = source.replace(/__DREAM_SELECTOR_([A-Z0-9_]+)__/gu, (token, identifier) => {
    const key = identifier.toLowerCase().replaceAll("_", "-");
    const selector = selectorMap.get(key);
    if (!selector) fail(`${label} references unknown selector token ${token}`);
    return selector;
  });
  const unresolved = compiled.match(/__DREAM_SELECTOR_[A-Za-z0-9_]+__/u);
  if (unresolved) fail(`${label} contains unresolved selector token ${unresolved[0]}`);
  return compiled;
}

function replaceRuntimeAnchor(source, anchor, replacement) {
  if (source.split(anchor).length !== 2) fail("pinned DreamSkin runtime contract changed");
  return source.replace(anchor, () => replacement);
}

function mapNativeShellSelectors(css) {
  // The unified titlebar sits beside main. Keep the original route predicates and declarations.
  const headerParent = /__DREAM_SELECTOR_SHELL_MAIN__(?=(?::has\(__DREAM_SELECTOR_HOME_ROUTE_CSS__\)|:not\(:has\(__DREAM_SELECTOR_HOME_ROUTE_CSS__\)\))?\s*>\s*__DREAM_SELECTOR_HEADER_TINT__)/gu;
  const withTitlebar = css.replace(headerParent,
    ":is(__DREAM_SELECTOR_SHELL_MAIN__, [data-app-shell-unified-tab-strip])");
  const rightPane = 'aside[data-app-shell-focus-area="right-panel"]';
  const nativeRightSurface = `${rightPane} [data-app-shell-tabs] > div[class*="--app-shell-panel-background"]`;
  // The terminal paints its own background over the shell surface.
  const legacyOpaqueSurface = ':is(div, section, aside)[class~="bg-token-main-surface-primary"]';
  const legacyRightSurface = 'div[class~="bg-token-main-surface-primary"][class~="border-l"]';
  const withRightPane = replaceRuntimeAnchor(
    replaceRuntimeAnchor(withTitlebar, legacyOpaqueSurface,
      `:is(${legacyOpaqueSurface}, :where(${rightPane} [data-codex-xterm]))`),
    legacyRightSurface,
    `:is(${legacyRightSurface}, :where(${nativeRightSurface}))`,
  );
  // The project button now lives in the composer utility rail.
  const withProjectPicker = replaceRuntimeAnchor(withRightPane, "__DREAM_SELECTOR_PROJECT_SELECTOR__ > button",
    ':is(__DREAM_SELECTOR_PROJECT_SELECTOR__ > button, [data-composer-utility-rail] button[data-composer-navigation-target="workspace-project"])');
  const withProjectLabel = withProjectPicker.replaceAll(
    "> .horizontal-scroll-fade-mask __DREAM_SELECTOR_PROJECT_SELECTOR__",
    '> .horizontal-scroll-fade-mask :is(__DREAM_SELECTOR_PROJECT_SELECTOR__, [data-ds-part="project-list"])',
  );
  const legacyMenuBar = ':is([class~="group/application-menu-top-bar"], [class*="_ApplicationMenuTopBar_"])';
  const nativeMenuBar = ':where([data-app-shell-frame][data-app-shell-application-menu-bar="true"] > div):has(> [role="menubar"])';
  const withMenuBar = withProjectLabel.replaceAll(legacyMenuBar, `:is(${legacyMenuBar}, ${nativeMenuBar})`);
  // Inline style checks invalidate themed descendants during pane resize.
  const withTransparency = withMenuBar.replaceAll('[style*="--ds-upload-panel-alpha:"]', '[data-dream-upload-alpha="true"]');
  // The suggestion header contains dismiss and refresh controls, outside the cards.
  return withTransparency.replaceAll("__DREAM_SELECTOR_HOME_SUGGESTIONS__ button",
    '__DREAM_SELECTOR_HOME_SUGGESTIONS__ button:not(:where([class~="group/home-suggestions-header"] *))');
}

function mapWindowsShellCss(css) {
  return css
    .replaceAll('[data-codex-os="win32"]', '[data-codex-os="linux"]')
    .replaceAll(
      "[data-app-shell-workspace-row] > aside.app-shell-left-panel",
      ":is([data-app-shell-workspace-row], [data-app-shell-workspace-row] > [data-app-shell-workspace]) > aside.app-shell-left-panel",
    );
}

function predicateMutationLandmarks(predicates) {
  // Match the rightmost compound even in a detached subtree. Unknown
  // selectors keep the original synchronous refresh path.
  const complexLeaves = new Map([
    ['main:is(.main-surface, [data-app-shell-main-surface], [class*="_MainContentSurface_"])', "main"],
    ['main:is(.main-surface, [data-app-shell-main-surface], [class*="_MainContentSurface_"]):not([data-app-shell-active-page="false"], [data-app-shell-active-page="false"] *) [role="main"]', '[role="main"]'],
    [':is([class*="_homeUtilityBar_"], [class*="_ComposerHomeUtilityBar_"], [data-codex-composer-root][data-composer-placement="home"] [data-composer-utility-rail][data-composer-rail-placement="above"])', '[class*="_homeUtilityBar_"], [class*="_ComposerHomeUtilityBar_"], [data-composer-utility-rail][data-composer-rail-placement="above"]'],
    ['.horizontal-scroll-fade-mask :is(.group\\/project-selector, [data-ds-part="project-list"])', '.group\\/project-selector, [data-ds-part="project-list"]'],
    ['.horizontal-scroll-fade-mask [data-ds-part="project-list"]', '[data-ds-part="project-list"]'],
    ['[role="dialog"] [data-testid="image-preview-dismiss-area"] table', "table"],
    ['[data-testid="image-preview-dismiss-area"] table', "table"],
  ]);
  const simpleLeaf = /^(?:[a-z][\w-]*)?(?:\.[\w-]+|\[[\w-]+(?:="[\w-]+")?\])*$/iu;
  const landmarks = new Set();
  for (const { branches } of predicates) {
    for (const { selector, relation } of branches) {
      // Insertion between adjacent siblings can change a match by itself.
      if (relation === "adjacent") return "*";
      const leaf = complexLeaves.get(selector) ?? (simpleLeaf.test(selector) ? selector : null);
      if (!leaf) return "*";
      landmarks.add(leaf);
    }
  }
  return [...landmarks].join(", ") || "*";
}

async function buildPayload(options, assetName) {
  const themeRoot = resolveThemeRoot(options.theme);
  const manifestPath = path.join(themeRoot, "manifest.json");
  const themePath = path.join(themeRoot, "theme.json");
  const cssPath = path.join(themeRoot, "theme.css");
  regularFile(manifestPath, "manifest.json");
  regularFile(themePath, "theme.json");
  regularFile(cssPath, "theme.css");

  const upstreamInjector = pathToFileURL(path.join(options.source, "macos/scripts/injector.mjs")).href;
  const { SKIN_VERSION, loadTheme } = await import(upstreamInjector);
  const manifest = readJson(manifestPath, "manifest.json");
  if (manifest.packageVersion !== 1 || manifest.skinApiVersion !== 1) {
    fail("unsupported DreamSkin package or skin API version");
  }
  if (typeof manifest.version !== "string" || !/^\d+\.\d+\.\d+$/u.test(manifest.version)) {
    fail("manifest.version must be a semantic version");
  }
  if (typeof manifest.minClientVersion !== "string" || !/^\d+\.\d+\.\d+$/u.test(manifest.minClientVersion)) {
    fail("manifest.minClientVersion must be a semantic version");
  }
  if (compareSemver(manifest.minClientVersion, SKIN_VERSION) > 0) {
    fail(`theme requires DreamSkin client ${manifest.minClientVersion}, Linux adapter is ${SKIN_VERSION}`);
  }
  if (typeof manifest.themeId !== "string") fail("manifest.themeId is required");
  if (!Array.isArray(manifest.platforms) || manifest.platforms.length === 0) {
    fail("manifest.platforms must be a non-empty array");
  }
  const platformMismatch = !manifest.platforms.includes("linux");
  if (platformMismatch && !options.allowPlatformMismatch) {
    fail(`theme declares ${JSON.stringify(manifest.platforms)}; explicit Linux compatibility override is required`);
  }
  if (platformMismatch) {
    console.warn(
      `DreamSkin Linux patch: accepting non-Linux declaration ${JSON.stringify(manifest.platforms)} ` +
      "through the explicit Nix compatibility override",
    );
  }
  const capabilities = new Set(Array.isArray(manifest.capabilities) ? manifest.capabilities : []);
  if (!Array.isArray(manifest.capabilities) || capabilities.size !== manifest.capabilities.length ||
      capabilities.size === 0 || [...capabilities].some((value) => !["background", "tokens", "safe-css"].includes(value))) {
    fail("manifest.capabilities contains unsupported capabilities");
  }
  if (!capabilities.has("safe-css")) fail("DreamSkin Linux consumer requires the safe-css capability");

  const actualFiles = listFiles(themeRoot)
    .filter((name) => name !== "manifest.json" && name !== "manifest.sig")
    .sort();
  const declaredFiles = Array.isArray(manifest.files) ? manifest.files : [];
  const declaredNames = declaredFiles.map((entry) => entry?.path).sort();
  if (JSON.stringify(actualFiles) !== JSON.stringify(declaredNames)) {
    fail("manifest.files does not exactly match the theme payload");
  }
  const backgrounds = declaredNames.filter((name) => /^background\.(?:png|jpe?g|webp)$/iu.test(name));
  if (backgrounds.length !== 1) fail("DreamSkin package must contain exactly one background image");
  const expectedMediaTypes = {
    "theme.json": "application/json",
    "theme.css": "text/css",
    "LICENSE.txt": "text/plain",
  };
  for (const entry of declaredFiles) {
    if (!entry || typeof entry.path !== "string" || path.basename(entry.path) !== entry.path) {
      fail("manifest.files contains an unsafe path");
    }
    if (!/^(?:theme\.json|theme\.css|LICENSE\.txt|background\.(?:png|jpe?g|webp))$/iu.test(entry.path)) {
      fail(`manifest.files contains an unsupported payload: ${entry.path}`);
    }
    if (!Number.isInteger(entry.bytes) || entry.bytes < 1 ||
        typeof entry.sha256 !== "string" || !/^[0-9a-f]{64}$/u.test(entry.sha256)) {
      fail(`manifest.files has invalid metadata for ${entry.path}`);
    }
    const expectedMediaType = expectedMediaTypes[entry.path] ??
      (/\.png$/iu.test(entry.path) ? "image/png" : /\.webp$/iu.test(entry.path) ? "image/webp" : "image/jpeg");
    if (entry.mediaType !== expectedMediaType) fail(`${entry.path} has an invalid mediaType`);
    const bytes = fs.readFileSync(path.join(themeRoot, entry.path));
    if (bytes.length !== entry.bytes || hash(bytes) !== entry.sha256) {
      fail(`${entry.path} does not match its manifest hash or byte length`);
    }
  }

  const rawTheme = readJson(themePath, "theme.json");
  if (!rawTheme || typeof rawTheme.id !== "string" || !/^[a-z0-9]+(?:[.-][a-z0-9]+)*$/u.test(rawTheme.id)) {
    fail("theme.json id is invalid");
  }
  if (manifest.themeId !== rawTheme.id) fail("manifest.themeId does not match theme.json id");
  const imageName = rawTheme.image;
  if (typeof imageName !== "string" || path.basename(imageName) !== imageName ||
      !/^background\.(?:png|jpe?g|webp)$/iu.test(imageName)) {
    fail("theme.json image must name one background image at the package root");
  }
  if (imageName !== backgrounds[0]) fail("theme.json image does not match the package background");
  const { art: imageBytes, extension, safeCssRuntime, theme: normalizedTheme } = await loadTheme(themeRoot);
  const imageModule = await import(pathToFileURL(path.join(options.source, "runtime/image-metadata.mjs")).href);
  const imageMetadata = imageModule.readImageMetadata(imageBytes, extension);
  if (!imageMetadata) fail("theme background image metadata is invalid or exceeds safety limits");
  normalizedTheme.artMetadata = imageMetadata;
  normalizedTheme.artKey = hash(imageBytes).slice(0, 20);

  const selectorContract = readJson(path.join(options.source, "tools/selectors.json"), "DreamSkin selectors.json");
  if (selectorContract.schema !== "codex-dream-skin-selectors/1" || !Array.isArray(selectorContract.selectors)) {
    fail("unsupported DreamSkin selector contract");
  }
  const linuxSelectorOverrides = {
    "main-content-top-fade": ':is(.app-shell-main-content-top-fade, [data-app-shell-main-content-top-fade]:not(:has(*)), [class*="_MainContentTopFade_"], [class*="MainContentTopFade-"], :where(div[aria-hidden="true"][class~="top-0"][class*="--app-shell-content-fade-height"])[class*="--app-shell-content-fade,"])',
    "home-suggestions": ':is([data-home-ambient-suggestions], .group\\/home-suggestions)',
    "home-utility": ':is([class*="_homeUtilityBar_"], [class*="_ComposerHomeUtilityBar_"], [data-codex-composer-root][data-composer-placement="home"] [data-composer-utility-rail][data-composer-rail-placement="above"])',
  };
  const selectors = selectorContract.selectors.map((entry) => ({
    ...entry,
    selector: linuxSelectorOverrides[entry.key] ?? entry.selector,
  }));
  const selectorMap = new Map();
  for (const entry of selectors) {
    if (!entry?.key || !entry?.selector || selectorMap.has(entry.key)) fail("invalid DreamSkin selector contract");
    selectorMap.set(entry.key, entry.selector);
  }
  const runtimeContract = {
    schema: selectorContract.schema,
    selectors: selectors.map(({ key, selector, tier, scope, required }) => ({
      key,
      // The modern chip uses the theme's project surface inside an existing utility rail.
      selector: key === "project-selector"
        ? `${selector}, [data-codex-composer-root][data-composer-placement="home"] [data-composer-utility-rail][data-composer-rail-placement="above"] div[class*="ClearableSelectorTrigger-"]:has(> button[data-composer-navigation-target="workspace-project"])`
        : selector,
      tier,
      scope,
      required: Boolean(required),
    })),
    stableTestids: Array.isArray(selectorContract.stableTestids) ? [...selectorContract.stableTestids] : [],
  };

  // Linux also mounts the native home composer wrapper guarded by upstream.
  const { adaptWindowsHomeCss } = await import(
    pathToFileURL(path.join(options.source, "tools/windows-home-css.mjs")).href
  );
  const { adaptWindowsReducedMotionCss } = await import(
    pathToFileURL(path.join(options.source, "tools/windows-motion-css.mjs")).href
  );
  const sourceCss = fs.readFileSync(path.join(options.source, "runtime/dream-skin.css"), "utf8");
  const windowsShellCss = mapWindowsShellCss(
    fs.readFileSync(path.join(options.source, "tools/windows-shell.css"), "utf8"),
  );
  const coreCss = compileSelectorTokens(
    mapNativeShellSelectors(adaptWindowsReducedMotionCss(adaptWindowsHomeCss(sourceCss)) + windowsShellCss),
    selectorMap,
    "DreamSkin core CSS",
  );
  let runtimeTemplate = fs.readFileSync(path.join(options.source, "runtime/renderer-inject.js"), "utf8");
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate, "__DREAM_SKIN_SELECTORS_JSON__", JSON.stringify(runtimeContract));
  // Chromium's app-resource path changed JPEG and WebP pixels relative to the upstream Blob path.
  const imageAsset = extension === ".png" ? `dreamskin-${normalizedTheme.artKey}${extension}` : null;
  if (imageAsset) {
    const blobLoader = runtimeTemplate.match(/  const artUrl = \(\(\) => \{[\s\S]*?\n  \}\)\(\);/u)?.[0];
    if (!blobLoader || !blobLoader.includes("URL.createObjectURL")) fail("pinned DreamSkin image loader changed");
    runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate, blobLoader,
      "  const artUrl = new URL(artDataUrl, location.href).href;");
    runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate,
      "    if (state?.artUrl) URL.revokeObjectURL(state.artUrl);\n", "");
  }
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate, 'group\\/project-selector/;',
    'group\\/project-selector|ClearableSelectorTrigger-/;');
  // Older Linux headers could cover the tab row in a lower stacking context.
  // The unified titlebar owns the tabs and can use the theme's header surface.
  const linuxFramelessHeaderCss = `
@layer dreamskin-accessibility {
  html[data-dream-skin="active"] main:is(
    .main-surface,
    [data-app-shell-main-surface],
    [class*="_MainContentSurface_"]
  ):has([data-app-shell-tab-strip-controller="right"]) > header:is(
    .app-header-tint,
    [data-app-shell-header-edge-scroll],
    [class*="_Header_"]
  ):not([data-app-shell-titlebar]) {
    background: transparent !important;
    backdrop-filter: none !important;
  }
}
`;
  const linuxNativeSurfacesCss = `
/* Compatibility for builds that still mount the absolute footer in the scroller. */
@layer dreamskin-accessibility {
  html[data-dream-skin="active"] .thread-scroll-container[data-ds-part="thread"]:has([data-thread-scroll-footer]) {
    backdrop-filter: none !important;
  }
  /* The native hint host sits at the viewport origin. Upstream styles its anchored child. */
  html[data-dream-skin="active"] [data-ds-part="dialog"][popover="hint"]:has(> [data-anchor-positioning]) {
    background: transparent !important;
    border-color: transparent !important;
    box-shadow: none !important;
  }
}

/* Keep the upstream window artwork visible beneath the sidebar and titlebar. */
html[data-dream-skin="active"][data-dream-art-wide="true"]
  [data-app-shell-frame][data-app-shell-application-menu-bar="true"] {
  background-image: none !important;
}

/* Match the native Windows clip on panes below the application menu. */
html[data-dream-skin="active"][data-codex-os="linux"][data-codex-window-chrome="application-menu"]
  [class~="windows:rounded-tl-lg"][class~="electron:overflow-hidden"][class~="electron:bg-surface"] {
  border-top-left-radius: var(--radius-lg);
}

/* The native full-width pane clears its backing surface below the themed panel. */
html[data-dream-skin="active"][data-codex-os="linux"]
  aside[data-app-shell-focus-area="right-panel"][class~="windows:[--app-shell-panel-background:transparent]"] {
  --app-shell-panel-background: transparent;
}

/* Add the upstream border outside the width measured by the responsive footer. */
html[data-dream-skin="active"] [data-codex-composer-root][data-composer-placement="home"]
  [data-composer-utility-rail][data-composer-rail-placement="above"]
  [data-composer-footer-responsive]:has(> .horizontal-scroll-fade-mask [data-ds-part="project-list"]) {
  margin-inline: -1px;
}

`;
  const combinedCss = `${coreCss}\n${safeCssRuntime}\n${linuxFramelessHeaderCss}\n${linuxNativeSurfacesCss}\n`;
  const { cssPredicateManifest } = await import(
    pathToFileURL(path.join(options.source, "tools/css-predicate-cache.mjs")).href
  );
  // The childless guard is scoped to the native fade. Avoid scanning every element.
  const predicates = cssPredicateManifest(combinedCss).filter(({ selector }) => selector !== ":has(*)");
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate, "__DREAM_SKIN_CSS_PREDICATES_JSON__", JSON.stringify(predicates));
  const mutationLandmarks = JSON.stringify(predicateMutationLandmarks(predicates));
  // Keep synchronous refresh for structural changes and batch the part scan.
  // Transcript markup often changes during resize without touching a landmark.
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate,
    "      const changed = records.some((record) => {",
    `      let elementsChanged = false;
      const predicatesChanged = records.some((record) => {`);
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate,
    '        if (record.type !== "attributes") return true;',
    `        if (record.type !== "attributes") {
          return [...record.addedNodes, ...record.removedNodes].some((node) => {
            if (node.nodeType !== 1) return false;
            elementsChanged = true;
            return node.matches(${mutationLandmarks}) || Boolean(node.querySelector(${mutationLandmarks}));
          });
        }`);
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate,
    "      if (changed) scheduleEnsure({ scope: true, parts: true }, 80);",
    `      if (predicatesChanged) refreshPredicates();
      if (predicatesChanged || elementsChanged) scheduleEnsure({ scope: true, parts: true }, 80);`);
  const observedAttributes = new Set(predicates.flatMap(({ selector }) =>
    [...selector.matchAll(/\[([\w-]+)/gu)].map(([, name]) => name)));
  observedAttributes.delete("data-ds-part");
  const attributeFilter = runtimeTemplate.match(/      attributeFilter: \[\n[\s\S]*?\n      \],/u)?.[0];
  if (!attributeFilter?.includes('"data-rail-home-surface"')) fail("pinned DreamSkin observer contract changed");
  for (const [, name] of attributeFilter.matchAll(/"([\w-]+)"/gu)) observedAttributes.add(name);
  runtimeTemplate = replaceRuntimeAnchor(runtimeTemplate, attributeFilter,
    `      attributeFilter: ${JSON.stringify([...observedAttributes])},`);
  const styleRevision = hash(Buffer.from(combinedCss, "utf8")).slice(0, 20);
  const payloadRevision = hash(Buffer.from(
    `codex-linux-dreamskin-v1\0${combinedCss}\0${runtimeTemplate}\0${JSON.stringify(normalizedTheme)}`,
    "utf8",
  )).slice(0, 20);
  const artMediaType = declaredFiles.find(({ path: filename }) => filename === imageName).mediaType;
  const artSource = imageAsset ? `/assets/${imageAsset}` : `data:${artMediaType};base64,${imageBytes.toString("base64")}`;
  const payload = runtimeTemplate
    .replace("__DREAM_SKIN_CSS_JSON__", () => JSON.stringify(combinedCss))
    .replace("__DREAM_SKIN_ART_JSON__", () => JSON.stringify(artSource))
    .replace("__DREAM_SKIN_THEME_JSON__", () => JSON.stringify(normalizedTheme))
    .replace("__DREAM_SKIN_VERSION_JSON__", () => JSON.stringify(SKIN_VERSION))
    .replace("__DREAM_SKIN_STYLE_REVISION_JSON__", () => JSON.stringify(styleRevision))
    .replace("__DREAM_SKIN_PAYLOAD_REVISION_JSON__", () => JSON.stringify(payloadRevision));
  if (/__DREAM_(?:SKIN|SELECTOR)_[A-Z0-9_]+__/u.test(payload)) fail("unresolved DreamSkin payload placeholder");
  try {
    new Function(payload);
  } catch (error) {
    fail(`DreamSkin payload syntax validation failed: ${error.message}`);
  }

  const injection = `
;(()=>{
  if(globalThis.__codexLinuxDreamSkinInstalled===${JSON.stringify(payloadRevision)})return;
  if(globalThis.electronBridge?.isDreamSkinDisabled?.())return;
  try{
    const result=${payload};
    globalThis.__codexLinuxDreamSkinInstalled=${JSON.stringify(payloadRevision)};
    globalThis.__codexLinuxDreamSkin={themeId:${JSON.stringify(normalizedTheme.id)},themeName:${JSON.stringify(normalizedTheme.name)},revision:${JSON.stringify(payloadRevision)},result,cleanup:globalThis.__CODEX_DREAM_SKIN_STATE__?.cleanup};
  }catch(error){console.error("[codex-linux-dreamskin] failed to apply theme",error)}
})();
`;
  return {
    injection,
    imageBytes,
    report: {
      schemaVersion: 1,
      asset: assetName,
      themeId: normalizedTheme.id,
      themeName: normalizedTheme.name,
      themeVersion: manifest.version,
      linuxClientVersion: SKIN_VERSION,
      packagePlatforms: manifest.platforms,
      platformCompatibilityOverride: platformMismatch,
      linuxSelectorOverrides: Object.keys(linuxSelectorOverrides),
      linuxCompatibilityExceptions: ["right-panel-tabs-header-paint-through"],
      payloadRevision,
      styleRevision,
      image: imageName,
      imageAsset,
      imageMetadata,
    },
  };
}

async function main() {
  const options = parseArguments(process.argv.slice(3));
  const assetsDir = path.join(root, "webview", "assets");
  // 26.1111 rspack webview: entry naming collapsed to content hashes. The
  // main-window entry is the eager chunk that both hosts the rspack runtime
  // (`export{... as __webpack_require__}`) and bootstraps the app runtime
  // (`assets/dotnet.js`) — the rspack parallel of the vite-era double proof
  // (`__vite__mapDeps` + `app-main-`). The detached-window entry exports the
  // runtime too but never loads the app runtime, keeping the pick unique.
  const indexAssetNames = fs.readdirSync(assetsDir).filter((name) => /\.js$/u.test(name));
  const entryAssets = indexAssetNames.filter((name) => {
    const candidate = fs.readFileSync(path.join(assetsDir, name), "utf8");
    return candidate.includes("as __webpack_require__") && candidate.includes("assets/dotnet.js");
  });
  if (entryAssets.length !== 1) {
    fail(`expected exactly one webview entry asset, found ${entryAssets.length}: ${entryAssets.join(", ")}`);
  }

  const assetName = entryAssets[0];
  const assetPath = path.join(assetsDir, assetName);
  let source = fs.readFileSync(assetPath, "utf8");
  if (source.includes("__codexLinuxDreamSkinInstalled")) {
    if (source.includes(DREAM_SKIN_DISABLE_LEGACY_CHECK)) {
      const upgradedSource = source.replace(
        DREAM_SKIN_DISABLE_LEGACY_CHECK,
        DREAM_SKIN_DISABLE_RENDERER_CHECK,
      );
      const mapped = withSourceMap({ assetName, originalSource: source, patchedSource: upgradedSource });
      fs.writeFileSync(assetPath, mapped.source);
      fs.writeFileSync(path.join(assetsDir, mapped.mapName), mapped.mapText);
      source = upgradedSource;
    }
    if (!source.includes(DREAM_SKIN_DISABLE_RENDERER_CHECK)) {
      fail("existing DreamSkin patch has an unknown disable contract");
    }
    patchPreloadBridge();
    console.log("DreamSkin Linux patch is already present");
    return;
  }

  const bundleText = ["", "async"].flatMap((directory) => {
    const dir = path.join(assetsDir, directory);
    if (!fs.existsSync(dir)) return [];
    return fs.readdirSync(dir, { withFileTypes: true })
      .filter((entry) => entry.isFile() && /\.js$/u.test(entry.name))
      .map((entry) => fs.readFileSync(path.join(dir, entry.name), "utf8"));
  })
    .join("\n");
  for (const anchor of [
    "data-app-shell-main-surface",
    "app-shell-left-panel",
    // 26.1117 起 data-app-shell-header-edge-scroll 被上游移除；换用同期
    // app-shell header 渲染面标记（33 处）保持"确系 codex webview"的校验意图。
    "data-app-shell-header-toolbar",
    "data-codex-composer-root",
    "data-home-ambient-suggestions",
    "data-marker-message",
  ]) {
    if (!bundleText.includes(anchor)) fail(`Linux renderer anchor is missing: ${anchor}`);
  }

  const result = await buildPayload(options, assetName);
  patchPreloadBridge();
  if (result.report.imageAsset) {
    fs.writeFileSync(path.join(assetsDir, result.report.imageAsset), result.imageBytes);
  }
  const sourceMapMarker = source.lastIndexOf("\n//# sourceMappingURL=");
  const patchedSource = sourceMapMarker >= 0
    ? `${source.slice(0, sourceMapMarker)}\n${result.injection}${source.slice(sourceMapMarker)}`
    : `${source}\n${result.injection}`;
  const mapped = withSourceMap({ assetName, originalSource: source, patchedSource });
  fs.writeFileSync(assetPath, mapped.source);
  fs.writeFileSync(path.join(assetsDir, mapped.mapName), mapped.mapText);
  const reportPath = path.join(root, ".codex-linux", "dreamskin-native-patch.json");
  fs.mkdirSync(path.dirname(reportPath), { recursive: true });
  fs.writeFileSync(reportPath, `${JSON.stringify(result.report, null, 2)}\n`);
}

main().catch((error) => {
  console.error(error?.stack ?? error);
  process.exitCode = 1;
});

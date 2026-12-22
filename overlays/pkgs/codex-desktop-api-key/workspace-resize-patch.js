"use strict";

const { createHash } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

function prepareOffscreenMarkdown(content) {
  const transcript = content.querySelector(".thread-scroll-container");
  if (!transcript || transcript.scrollHeight - transcript.clientHeight - transcript.scrollTop > 2) return;
  const blocks = transcript.querySelectorAll(
    '[data-markdown-text-style="assistant-message"] :is(p, pre, ul, ol, table, blockquote)',
  );
  if (blocks.length < 64) return;

  const viewport = transcript.getBoundingClientRect();
  const offscreen = [];
  // Read all bounds before applying containment to avoid forcing a layout per block.
  for (const block of blocks) {
    if (block.parentElement.closest("pre, ul, ol, table, blockquote")) continue;
    const rect = block.getBoundingClientRect();
    if (rect.height <= 0 ||
        (rect.bottom >= viewport.top - viewport.height && rect.top <= viewport.bottom + viewport.height)) continue;
    const style = getComputedStyle(block);
    if (style.contentVisibility !== "visible") continue;
    const padding = parseFloat(style.paddingTop) + parseFloat(style.paddingBottom);
    const border = parseFloat(style.borderTopWidth) + parseFloat(style.borderBottomWidth);
    const height = rect.height / (block.currentCSSZoom || 1) - padding - border;
    offscreen.push([block, Math.max(0, height)]);
  }
  for (const [block, height] of offscreen) {
    block.style.setProperty("--codex-resize-block-size", height + "px");
    block.setAttribute("data-codex-resize-offscreen", "");
  }
  transcript.setAttribute("data-codex-resize-pinned", "");
  function restore() {
    transcript.removeAttribute("data-codex-resize-pinned");
    transcript.removeEventListener("wheel", restoreBeforeScroll, true);
    for (const [block] of offscreen) {
      block.removeAttribute("data-codex-resize-offscreen");
      block.style.removeProperty("--codex-resize-block-size");
    }
    offscreen.length = 0;
  }
  function restoreBeforeScroll() {
    const atBottom = transcript.scrollHeight - transcript.clientHeight - transcript.scrollTop <= 2;
    restore();
    if (atBottom) transcript.scrollTop = transcript.scrollHeight;
  }
  transcript.addEventListener("wheel", restoreBeforeScroll, { capture: true, passive: true });
  return restore;
}

function createWorkspaceResizePreview(handle) {
  const pane = handle.closest('aside[data-app-shell-focus-area="right-panel"]');
  const row = pane?.parentElement;
  const content = row?.querySelector(':scope > [data-app-shell-main-content-layout] [class~="@container/app-shell-main-content"]')
    ?? row?.parentElement?.querySelector(':scope > * > [class~="@container/app-shell-main-content"]');
  const paneContent = pane?.querySelector("div.absolute.inset-0 > div.absolute[style]");
  if (!content || !paneContent) return;
  const titlebar = pane.closest('[data-app-shell-unified-tab-strip]')
    ?.querySelector(':scope > header[data-app-shell-titlebar]');
  const titlebarWidth = "--codex-workspace-resize-titlebar-width";

  const nodes = [pane, paneContent, content];
  if (nodes.some(({ style }) => !style.width.endsWith("px") || parseFloat(style.width) <= 0)) return;
  // Motion still writes width when its last scheduled frame runs.
  const widths = nodes.map(({ style }) => [style.inlineSize, style.getPropertyPriority("inline-size")]);
  const visibility = [pane.style.visibility, pane.style.getPropertyPriority("visibility")];
  const initialPaneWidth = pane.style.width;
  const initialWidth = parseFloat(initialPaneWidth);
  const workspaceWidth = initialWidth + parseFloat(content.style.width);
  const container = content.parentElement;
  const overflow = [container.style.overflow, container.style.getPropertyPriority("overflow")];
  const initialValue = handle.getAttribute("aria-valuenow");
  let restoreMarkdown = prepareOffscreenMarkdown(content);

  let frame = null;
  let latest;
  let applied;
  let pendingOverlay;
  let visibleOverlay;
  let pendingFullWidth = false;
  let fullWidth = false;
  let active = false;
  let collapsed = false;

  function showComposerOverlay(overlay) {
    const focused = document.activeElement;
    const outgoing = visibleOverlay ?? content;
    if (focused instanceof HTMLElement && outgoing.contains(focused)) focused.blur();
    visibleOverlay?.removeAttribute("data-codex-resize-show-composer");
    if (overlay) {
      overlay.setAttribute("data-codex-resize-show-composer", "");
    }
    content.toggleAttribute("data-codex-resize-hide-thread-composer", Boolean(overlay));
    visibleOverlay = overlay;
  }

  return {
    resize(width, overlay, fullWidthPreview = false) {
      latest = width;
      pendingOverlay = overlay;
      pendingFullWidth = fullWidthPreview;
      if (frame !== null) return;
      frame = requestAnimationFrame(() => {
        frame = null;
        if (latest === applied && pendingOverlay === visibleOverlay && pendingFullWidth === fullWidth) return;
        const previousWidth = applied ?? initialWidth;
        applied = latest;
        if (!active) {
          // The flex row can size the conversation from the live right-pane width.
          content.style.setProperty("inline-size", "100%", "important");
          active = true;
        }
        if (pendingFullWidth !== fullWidth) {
          // Keep the last split width while the transcript is clipped behind the full-width pane.
          const splitWidth = workspaceWidth - previousWidth;
          fullWidth = pendingFullWidth;
          content.style.setProperty("inline-size", fullWidth ? splitWidth + "px" : "100%", "important");
          container.style.setProperty("overflow", ...(fullWidth ? ["clip", "important"] : overflow));
        }
        if (pendingOverlay !== visibleOverlay) showComposerOverlay(pendingOverlay);
        pane.style.setProperty("inline-size", latest + "px", "important");
        // The native titlebar reads the committed Motion width. Share the live split width with its CSS.
        titlebar?.style.setProperty(titlebarWidth, latest + "px");
        if (latest > 0) paneContent.style.setProperty("inline-size", latest + "px", "important");
        else if (!collapsed && !paneContent.style.inlineSize) {
          paneContent.style.setProperty("inline-size", initialPaneWidth, "important");
        }
        if (collapsed !== (latest === 0)) {
          collapsed = latest === 0;
          if (collapsed) pane.style.setProperty("visibility", "hidden", "important");
          else pane.style.setProperty("visibility", ...visibility);
        }
        if (initialValue !== null) {
          const value = String(Math.round(latest));
          if (handle.getAttribute("aria-valuenow") !== value) handle.setAttribute("aria-valuenow", value);
        }
      });
    },
    finish() {
      if (frame !== null) cancelAnimationFrame(frame);
      frame = null;
      restoreMarkdown?.();
      restoreMarkdown = undefined;
      if (!active) return;
      nodes.forEach(({ style }, index) => style.setProperty("inline-size", ...widths[index]));
      titlebar?.style.removeProperty(titlebarWidth);
      if (fullWidth) {
        container.style.setProperty("overflow", ...overflow);
        fullWidth = false;
      }
      if (visibleOverlay) showComposerOverlay(undefined);
      if (collapsed) pane.style.setProperty("visibility", ...visibility);
      if (initialValue !== null) handle.setAttribute("aria-valuenow", initialValue);
      active = false;
    },
  };
}

function resizeWorkspace(gesture, minimum, maximum, setSize) {
  const width = gesture.lastSize;
  if (width > maximum && width > gesture.workspaceLimits.fullWidth) {
    if (gesture.resumeWithNativeSize && gesture.workspaceLimits.isFullWidth()) return;
    const composers = document.querySelectorAll("[data-codex-resize-composer]");
    const composer = composers.length === 1 ? composers[0] : undefined;
    const overlay = composer?.closest("[data-right-panel-composer-overlay-content]") ?? undefined;
    if (composer?.dataset.codexResizeComposer === "read-only" || overlay?.querySelector('[contenteditable="true"]')) {
      gesture.preview ??= createWorkspaceResizePreview(gesture.captureTarget);
      if (gesture.preview) {
        gesture.preview.resize(gesture.workspaceLimits.fullWidth + gesture.workspaceLimits.minimum, overlay, true);
        return;
      }
    }
    gesture.preview?.finish();
    gesture.preview = undefined;
    gesture.resumeWithNativeSize = true;
  } else if (gesture.resumeWithNativeSize) {
    // Let the shell reopen or leave full width before taking over the split.
    gesture.resumeWithNativeSize = false;
  } else {
    gesture.preview ??= createWorkspaceResizePreview(gesture.captureTarget);
    if (gesture.preview) {
      gesture.preview.resize(width < gesture.workspaceLimits.minimum ? 0 : Math.min(maximum, Math.max(minimum, width)));
      return;
    }
  }
  setSize(width);
}

function endWorkspaceResize(gesture) {
  if (gesture && window.__codexWorkspaceResizeGesture === gesture) {
    delete window.__codexWorkspaceResizeGesture;
    window.dispatchEvent(new Event("codex-workspace-resize-end"));
  }
}

function isWorkspaceDragMove(gesture, event) {
  if (gesture.pointerId === event.pointerId) return true;
  // XWayland can report absolute mouse motion as pen input during a captured mouse drag.
  return gesture.workspaceMouseDrag && event.isTrusted && event.pointerType === "pen" &&
    (event.buttons & 1) !== 0 && event.target === gesture.captureTarget &&
    gesture.captureTarget.hasPointerCapture(gesture.pointerId);
}

function scheduleStartupPrefetch(callback) {
  let cancel;
  function schedule() {
    if (window.__codexWorkspaceResizeGesture) {
      window.addEventListener("codex-workspace-resize-end", schedule, { once: true });
      cancel = () => window.removeEventListener("codex-workspace-resize-end", schedule);
      return;
    }
    const run = () => {
      if (window.__codexWorkspaceResizeGesture) schedule();
      else callback();
    };
    if (window.requestIdleCallback && window.cancelIdleCallback) {
      const id = window.requestIdleCallback(run, { timeout: 2000 });
      cancel = () => window.cancelIdleCallback(id);
    } else {
      const id = window.setTimeout(run, 0);
      cancel = () => window.clearTimeout(id);
    }
  }
  schedule();
  return () => cancel();
}

function useWorkspaceResizeComposer(react, eligible) {
  const [ready, setReady] = react.useState(false);
  react.useEffect(() => {
    if (eligible) setReady(true);
  }, [eligible]);
  return eligible && ready;
}

function pinMainStyleProperties(assets) {
  // The exact stylesheet hash and definition count below are the compatibility gate.
  // Chromium versions can change without invalidating this content-addressed contract.
  const filename = path.join(assets, "6b01a35fad9b.css");
  if (!fs.existsSync(filename)) return;
  const source = fs.readFileSync(filename, "utf8");
  // These definitions are unconditional, top-level, and unique across the bundled app stylesheets.
  if (createHash("sha256").update(source).digest("hex") !==
      "d562dcb3f307904b0d6820b670692f6756c6e7218b08ccf1a6deb3543fd96403") return;

  const renderer = path.join(assets, "..", "..");
  const documents = ["index.html", "detached-window.html"].map((file) => {
    const filename = path.join(renderer, file);
    return { filename, html: fs.readFileSync(filename, "utf8") };
  });
  if (documents.some(({ html }) => html.split("</head>").length !== 2)) return;

  const definitions = [];
  const css = source.replace(/@property\s+(--[\w-]+)\{syntax:"([^"]+)";inherits:(true|false)(?:;initial-value:([^{};]+))?\}/g,
    (rule, name, syntax, inherits, initialValue) => {
      // A typed initial value of 1rem is not computationally independent. Blink ignores this rule.
      if (name === "--edge-fade-distance") return rule;
      definitions.push({ name, syntax, inherits: inherits === "true", initialValue });
      return "";
    });
  if (definitions.length !== 119) return;

  const script = "workspace-style-properties.js";
  fs.writeFileSync(path.join(renderer, "assets", script),
    `for (const definition of ${JSON.stringify(definitions)}) CSS.registerProperty(definition);\n`);
  for (const { filename, html } of documents) {
    fs.writeFileSync(filename, html.replace("</head>", `<script src="/assets/${script}"></script></head>`));
  }
  fs.writeFileSync(filename, css);
}

const assets = process.argv[2];

// Keep this independent from the minified resize anchors below. A changed anchor
// must not disable the content-addressed registered-property compatibility fix.
pinMainStyleProperties(assets);

const patches = [
  {
    label: "viewport-anchored thread footer",
    edits: [
      [
        ')}):null]}),"compact"===tI?null:nw]}),"compact"===tI?nw:null,nh&&null!=ng&&',
        ')}):null]})]}),nw,nh&&null!=ng&&',
      ],
    ],
  },
  {
    label: "virtualized turn measurements",
    edits: [
      [
        't.size>0&&n3(t,!0,n?"controller":"measured"),r&&nW(),l&&n2(),nZ(),(r||l)&&t0?.()',
        [
          "if (t.size > 0) {",
          // The observer writes measured heights immediately. Let React batch the resulting range update.
          "  const defer = window.__codexWorkspaceResizeGesture?.preview &&",
          '    tX.getScrollElement()?.classList.contains("thread-scroll-container");',
          '  n3(t, !defer, n ? "controller" : "measured");',
          "}",
          "r&&nW(),l&&n2(),nZ(),(r||l)&&t0?.()",
        ].join("\n"),
      ],
    ],
  },
  {
    label: "thread composer",
    edits: [
      [
        'function tb(e){let t,n,o,c,h,g,f,m,p,x=(0,r.c)(69),{clientThreadId:C,conversationId:j,chatTitle:b',
        `${useWorkspaceResizeComposer.toString()}\nfunction tb(e){let t,n,o,c,h,g,f,m,p,x=(0,r.c)(69),{clientThreadId:C,conversationId:j,chatTitle:b`,
      ],
      [
        'let ed=(0,i.No)((0,a.WT)(null==T&&k&&!E?ep.hL:null,o)),ec=I??e2.o,',
        'const retainResizeComposer=useWorkspaceResizeComposer(d,!$&&null==T&&k&&!E&&null!=j&&z);let ed=(0,i.No)((0,a.WT)(null==T&&k&&!E?ep.hL:null,o)),ec=I??e2.o,',
      ],
      [
        'x=(0,r.c)(69),{clientThreadId:C,conversationId:j,chatTitle:b',
        'x=(0,r.c)(70),{clientThreadId:C,conversationId:j,chatTitle:b',
      ],
      [
        'x[40]!==er||x[41]!==el||x[42]!==Z?(m=e=>null!=T?T({showComposer:',
        'x[40]!==er||x[41]!==el||x[42]!==Z||x[69]!==retainResizeComposer?(m=e=>null!=T?T({showComposer:',
      ],
      [
        'renderComposerOverlay:k&&(er||ed)&&!N?e=>(0,l.jsx)(ei.Y,{mode:er?"visible":"hidden",',
        'renderComposerOverlay:k&&(er||ed||retainResizeComposer)&&!N?(e,{isReadOnly})=>isReadOnly?(retainResizeComposer?(0,l.jsx)("span",{hidden:!0,"data-codex-resize-composer":"read-only"}):null):(0,l.jsx)(ei.Y,{mode:er||retainResizeComposer?"visible":"hidden",',
      ],
      [
        'resumeState:e,renderComposer:ec,onNewChat:A',
        'resumeState:e,renderComposer:retainResizeComposer?(...args)=>(0,l.jsx)("div",{className:"contents","data-codex-resize-composer":er?"native":"preview",children:ec(...args)}):ec,onNewChat:A',
      ],
      [
        'x[40]=er,x[41]=el,x[42]=Z,x[43]=m):m=x[43]',
        'x[40]=er,x[41]=el,x[42]=Z,x[43]=m,x[69]=retainResizeComposer):m=x[43]',
      ],
    ],
  },
  {
    label: "workspace pane",
    edits: [
      [
        'allowPointerOverflow:!0,ariaLabel:Y.formatMessage({id:"codex.appShell.resizeWorkspacePanes"',
        'allowPointerOverflow:!0,workspaceResizeHandle:!0,getWorkspaceResizeLimits:H&&!eh?()=>({minimum:(0,O.B7)(320),fullWidth:X.get(tK.dX)&&!X.get(c.eN)&&X.get(ep.It.activeTab$)?.tabType.allowFullWidth!==!1?V.get()-(0,O.B7)(320):Infinity,isFullWidth:()=>X.get(c.kF)}):void 0,ariaLabel:Y.formatMessage({id:"codex.appShell.resizeWorkspacePanes"',
      ],
      [
        'minimumSize:320,hitArea:"after",layer:"document"',
        'minimumSize:320,hitArea:"centered",layer:"document"',
      ],
      [
        'T=e=>tA?e_?"0px":`calc(${e}px + ${tz})`:"auto"',
        'T=e=>tA?e_?"0px":`calc(var(--codex-workspace-resize-titlebar-width, ${e}px) + ${tz})`:"auto"',
      ],
      [
        'P=()=>{let e=(eq?ek:eV).get();return tA&&e_&&e$?`max(0px, calc(${e}px + ${tz} - ${tO.get()}))`:`calc(${e}px + ${tz})`}',
        'P=()=>{let e=(eq?ek:eV).get();return tA&&e_&&e$?`max(0px, calc(${e}px + ${tz} - ${tO.get()}))`:tA&&!e_?`calc(var(--codex-workspace-resize-titlebar-width, ${e}px) + ${tz})`:`calc(${e}px + ${tz})`}',
      ],
      [
        'function el(e){return`${e}px`}function ea',
        'function el(e){return`var(--codex-workspace-resize-titlebar-width, ${e}px)`}function ea',
      ],
    ],
  },
  {
    label: "left sidebar resize",
    edits: [
      [
        'extendIntoToolbar:!w&&!C,hitArea:"outside",pointerHoverDelay:150,getCurrentSize:',
        'extendIntoToolbar:!w&&!C,hitArea:"centered",pointerHoverDelay:150,workspaceResizeHandle:!0,getCurrentSize:',
      ],
    ],
  },
  {
    label: "pane resize gesture",
    edits: [
      [
        'function p(e){let t,n,o,s,u,h,f,p,y,w,b=(0,a.c)(61),{allowPointerOverflow',
        `${prepareOffscreenMarkdown.toString()}\n${createWorkspaceResizePreview.toString()}\n${resizeWorkspace.toString()}\n${endWorkspaceResize.toString()}\n${isWorkspaceDragMove.toString()}\nfunction p(e){let t,n,o,s,u,h,f,p,y,w,b=(0,a.c)(63),{allowPointerOverflow`,
      ],
      [
        't=()=>()=>ee.current?.cancel(),n=[]',
        't=()=>()=>{J.current?.preview?.finish();endWorkspaceResize(J.current);ee.current?.cancel()},n=[]',
      ],
      [
        'O?void 0:U),D(n.lastSize),null==n.firstMove',
        'O?void 0:U),null==n.workspaceLimits?D(n.lastSize):resizeWorkspace(n,L,U,D),null==n.firstMove',
      ],
      [
        'let n=J.current;if(null==n||n.pointerId!==t.pointerId)return;t.preventDefault();let r=e(t);',
        'let n=J.current;if(null==n||!isWorkspaceDragMove(n,t))return;t.preventDefault();let r=e(t);',
      ],
      [
        'J.current=null,e.didMove&&$?.(e.lastSize)',
        'J.current=null,e.preview&&(e.preview.finish(),e.didMove&&D(e.lastSize)),endWorkspaceResize(e),e.didMove&&$?.(e.lastSize)',
      ],
      [
        'O?void 0:U),D(r.lastSize)),null!=ee.current',
        'O?void 0:U),r.preview?.finish(),r.preview=void 0,D(r.lastSize)),null!=ee.current',
      ],
      [
        'let et="x"===d[G].axis,en=null!=x&&null!=L&&null!=U;',
        'const {getWorkspaceResizeLimits,workspaceResizeHandle}=e;let et="x"===d[G].axis,en=null!=x&&null!=L&&null!=U;',
      ],
      [
        'b[16]!==M||b[17]!==_||b[18]!==N||b[19]!==Z?(u=e=>',
        'b[16]!==M||b[17]!==_||b[18]!==N||b[19]!==Z||b[61]!==getWorkspaceResizeLimits||b[62]!==workspaceResizeHandle?(u=e=>',
      ],
      [
        'lastSize:t,pointerId:e.pointerId,startPointer:',
        'lastSize:t,workspaceLimits:getWorkspaceResizeLimits?.(),workspaceMouseDrag:workspaceResizeHandle&&e.pointerType==="mouse",pointerId:e.pointerId,startPointer:',
      ],
      [
        'startSize:t},X(!0),N?.(!0),null!=_)',
        'startSize:t},null!=J.current.workspaceLimits&&(window.__codexWorkspaceResizeGesture=J.current),X(!0),N?.(!0),null!=_)',
      ],
      [
        '},b[16]=M,b[17]=_,b[18]=N,b[19]=Z,b[20]=u)',
        '},b[16]=M,b[17]=_,b[18]=N,b[19]=Z,b[20]=u,b[61]=getWorkspaceResizeLimits,b[62]=workspaceResizeHandle)',
      ],
    ],
  },
  {
    label: "startup prefetch",
    edits: [
      [
        'function ea(){let e,t,n,a=(0,d.c)(5),[r,l]=(0,h.useState)(1);',
        `${scheduleStartupPrefetch.toString()}\nfunction ea(){let e,t,n,a=(0,d.c)(5),[r,l]=(0,h.useState)(0);`,
      ],
      [
        'e=()=>{let e;if(!(r>=6))return(()=>{let t=window.requestIdleCallback?.bind(window),n=window.cancelIdleCallback?.bind(window);if(t&&n){let a=t(()=>{l(r+1)},{timeout:2e3});e=()=>{n(a)};return}let a=globalThis.setTimeout(()=>{l(r+1)},0);e=()=>{globalThis.clearTimeout(a)}})(),()=>{e?.()}}',
        'e=()=>r<6?scheduleStartupPrefetch(()=>l(r+1)):void 0',
      ],
      [
        'a[3]!==r?(n=(0,i.jsx)(ee,{stage:r})',
        'a[3]!==r?(n=r===0?null:(0,i.jsx)(ee,{stage:r})',
      ],
    ],
  },
];

const patchedSources = new Map();
for (const file of fs.readdirSync(assets)) {
  if (!file.endsWith(".js")) continue;
  const filename = path.join(assets, file);
  let source = fs.readFileSync(filename, "utf8");
  let changed = false;
  for (const patch of patches) {
    if (!source.includes(patch.edits[0][0])) continue;
    if (patch.filename || patch.edits.some(([anchor]) => source.split(anchor).length !== 2)) {
      throw new Error(`workspace resize optimization: changed ${patch.label} contract`);
    }
    patch.filename = filename;
    source = patch.edits.reduce((result, [anchor, replacement]) =>
      result.replace(anchor, () => replacement), source);
    changed = true;
  }
  if (changed) patchedSources.set(filename, source);
}

const missing = patches.find((patch) => !patch.filename);
if (missing) {
  throw new Error(`workspace resize optimization: missing ${missing.label}`);
}
{
  const index = path.join(assets, "..", "..", "index.html");
  const link = '<link rel="stylesheet" href="/assets/workspace-resize.css">';
  const html = fs.readFileSync(index, "utf8");
  if (html.split("</head>").length !== 2) {
    throw new Error("workspace resize optimization: changed renderer document");
  }
  for (const [filename, source] of patchedSources) fs.writeFileSync(filename, source);
  fs.writeFileSync(index, html.replace("</head>", link + "</head>"));
  fs.writeFileSync(path.join(assets, "..", "workspace-resize.css"), `
[data-request-input-activity-root]:has(> div [data-thread-scroll-footer]:focus-within)
  > .thread-scroll-container {
  scroll-padding-bottom: 0;
}
[data-app-shell-frame][data-app-shell-application-menu-bar="true"] > [data-app-shell-workspace-row]
  > [data-app-shell-workspace] > aside.app-shell-left-panel {
  margin-block-start: 0 !important;
  padding-block-start: calc(var(--app-shell-titlebar-height) / 2) !important;
}
html[data-dream-skin="active"] [data-app-shell-frame][data-app-shell-application-menu-bar="true"]
  > [data-app-shell-workspace-row] > [data-app-shell-workspace] > aside.app-shell-left-panel {
  padding-block-start: calc(var(--app-shell-titlebar-height) / 2 - 1px) !important;
}
aside.app-shell-left-panel > div:has(> [role="separator"][aria-orientation="vertical"]) {
  inset-block-start: 0;
}
aside.app-shell-left-panel [role="separator"][aria-orientation="vertical"] {
  pointer-events: auto;
}
[data-codex-resize-offscreen] {
  content-visibility: auto;
  contain-intrinsic-block-size: auto var(--codex-resize-block-size);
}
[data-quick-chat-drag-handle]:has([data-codex-resize-composer]) {
  will-change: opacity;
}
[data-quick-chat-drag-handle]:has([data-codex-resize-composer="preview"]):not(:has([data-codex-resize-show-composer])) {
  visibility: hidden !important;
  opacity: 0 !important;
  interactivity: inert;
}
[data-codex-resize-hide-thread-composer] [data-codex-composer-root][data-composer-placement="thread"],
[data-codex-resize-composer="preview"]:not([data-codex-resize-show-composer] *) [data-codex-composer-root] {
  visibility: hidden !important;
  interactivity: inert;
}
`);
}

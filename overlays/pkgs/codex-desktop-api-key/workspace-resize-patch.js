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

function pinMainStyleProperties(assets, chromiumVersion) {
  // Chromium 158 reregisters all declared properties and invalidates document styles when layers change order.
  if (chromiumVersion !== "158.0.8127.89") return;
  const filename = path.join(assets, "c3db79ed303e.css");
  if (!fs.existsSync(filename)) return;
  const source = fs.readFileSync(filename, "utf8");
  // These definitions are unconditional, top-level, and unique across the bundled app stylesheets.
  if (createHash("sha256").update(source).digest("hex") !==
      "203b3c27ee053e2e42bdfc2b52526e7f1727e62dbf3934c33f0e3c9dde125f5b") return;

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
  if (definitions.length !== 113) return;

  const script = "workspace-style-properties.js";
  fs.writeFileSync(path.join(renderer, "assets", script),
    `for (const definition of ${JSON.stringify(definitions)}) CSS.registerProperty(definition);\n`);
  for (const { filename, html } of documents) {
    fs.writeFileSync(filename, html.replace("</head>", `<script src="/assets/${script}"></script></head>`));
  }
  fs.writeFileSync(filename, css);
}

const assets = process.argv[2];

const patches = [
  {
    label: "viewport-anchored thread footer",
    edits: [
      [
        ')}):null]}),"compact"===tv?null:rJ]}),"compact"===tv?rJ:null,rY&&null!=rQ&&',
        ')}):null]})]}),rJ,rY&&null!=rQ&&',
      ],
    ],
  },
  {
    label: "virtualized turn measurements",
    edits: [
      [
        't.size>0&&nv(t,!0,n?"controller":"measured"),r&&nc(),l&&np(),nh(),(r||l)&&tM?.()',
        [
          "if (t.size > 0) {",
          // The observer writes measured heights immediately. Let React batch the resulting range update.
          "  const defer = window.__codexWorkspaceResizeGesture?.preview &&",
          '    tR.getScrollElement()?.classList.contains("thread-scroll-container");',
          '  nv(t, !defer, n ? "controller" : "measured");',
          "}",
          "r&&nc(),l&&np(),nh(),(r||l)&&tM?.()",
        ].join("\n"),
      ],
    ],
  },
  {
    label: "thread composer",
    edits: [
      [
        'let tx=s.Fragment;function ty(e){',
        `${useWorkspaceResizeComposer.toString()}\nlet tx=s.Fragment;function ty(e){`,
      ],
      [
        'let eR=(0,i._U)(null==L&&N&&!K?eh.hL:null,a),eD=O??e3.o,',
        'const retainResizeComposer=useWorkspaceResizeComposer(s,null==L&&N&&!K&&null!=M&&em&&eu!=null&&eu.tabType.allowFullWidth!==!1&&eu.tabType.showComposerInFullWidth?.(eu.props)!==!1);let eR=(0,i._U)(null==L&&N&&!K?eh.hL:null,a),eD=O??e3.o,',
      ],
      [
        'E,T,P=(0,r.c)(99),{clientThreadId:k,conversationId:M,chatTitle:R',
        'E,T,P=(0,r.c)(100),{clientThreadId:k,conversationId:M,chatTitle:R',
      ],
      [
        'P[38]!==ep?(v=null!=L?L({showComposer:',
        'P[38]!==ep||P[99]!==retainResizeComposer?(v=null!=L?L({showComposer:',
      ],
      [
        'renderComposerOverlay:N&&(eS||eR)&&!K?e=>(0,l.jsx)(en.Y,{mode:eS?"visible":"hidden",',
        'renderComposerOverlay:N&&(eS||eR||retainResizeComposer)&&!K?(e,{isReadOnly})=>isReadOnly?(retainResizeComposer?(0,l.jsx)("span",{hidden:!0,"data-codex-resize-composer":"read-only"}):null):(0,l.jsx)(en.Y,{mode:eS||retainResizeComposer?"visible":"hidden",',
      ],
      [
        'resumeState:e,renderComposer:eD,onNewChat:F',
        'resumeState:e,renderComposer:retainResizeComposer?(...args)=>(0,l.jsx)("div",{className:"contents","data-codex-resize-composer":eS?"native":"preview",children:eD(...args)}):eD,onNewChat:F',
      ],
      [
        'P[37]=eC,P[38]=ep,P[39]=v):v=P[39]',
        'P[37]=eC,P[38]=ep,P[39]=v,P[99]=retainResizeComposer):v=P[39]',
      ],
    ],
  },
  {
    label: "workspace pane",
    edits: [
      [
        'allowPointerOverflow:!0,ariaLabel:en.formatMessage({id:"codex.appShell.resizeWorkspacePanes"',
        'allowPointerOverflow:!0,workspaceResizeHandle:!0,getWorkspaceResizeLimits:Z&&!eS?()=>({minimum:(0,x.B7)(320),fullWidth:et.get(ne)&&!et.get(y.eN)&&et.get(w.It.activeTab$)?.tabType.allowFullWidth!==!1?J.get()-(0,x.B7)(320):Infinity,isFullWidth:()=>et.get(y.kF)}):void 0,ariaLabel:en.formatMessage({id:"codex.appShell.resizeWorkspacePanes"',
      ],
      [
        'maximumSize:eE,minimumSize:320,hitArea:"after",layer:"document"',
        'maximumSize:eE,minimumSize:320,hitArea:"centered",layer:"document"',
      ],
      [
        'T=e=>tk?tj?"0px":`calc(${e}px + ${tU})`:"auto"',
        'T=e=>tk?tj?"0px":`calc(var(--codex-workspace-resize-titlebar-width, ${e}px) + ${tU})`:"auto"',
      ],
      [
        'E=e=>tk&&tj&&e_?`max(0px, calc(${e}px + ${tU} - ${tW.get()}))`:`calc(${e}px + ${tU})`',
        'E=e=>tk&&tj&&e_?`max(0px, calc(${e}px + ${tU} - ${tW.get()}))`:tk&&!tj?`calc(var(--codex-workspace-resize-titlebar-width, ${e}px) + ${tU})`:`calc(${e}px + ${tU})`',
      ],
      [
        'function ej(e){return`${e}px`}function eC',
        'function ej(e){return`var(--codex-workspace-resize-titlebar-width, ${e}px)`}function eC',
      ],
    ],
  },
  {
    label: "left sidebar resize",
    edits: [
      [
        'extendIntoToolbar:!E,hitArea:"outside",getCurrentSize:',
        'extendIntoToolbar:!E,hitArea:"centered",workspaceResizeHandle:!0,getCurrentSize:',
      ],
      [
        'defaultSize:340,getCurrentSize:()=>f.get(),indicator:_',
        'defaultSize:340,workspaceResizeHandle:!0,getCurrentSize:()=>f.get(),indicator:_',
      ],
    ],
  },
  {
    label: "pane resize gesture",
    edits: [
      [
        'function c(e){let t,n,a,l,d,c,m,g,_,v,y=(0,i.c)(60),{allowPointerOverflow',
        `${prepareOffscreenMarkdown.toString()}\n${createWorkspaceResizePreview.toString()}\n${resizeWorkspace.toString()}\n${endWorkspaceResize.toString()}\n${isWorkspaceDragMove.toString()}\nfunction c(e){let t,n,a,l,d,c,m,g,_,v,y=(0,i.c)(62),{allowPointerOverflow`,
      ],
      [
        't=()=>()=>Z.current?.cancel(),n=[]',
        't=()=>()=>{X.current?.preview?.finish();endWorkspaceResize(X.current);Z.current?.cancel()},n=[]',
      ],
      [
        'F?void 0:k),G(n.lastSize),null==n.firstMove',
        'F?void 0:k),null==n.workspaceLimits?G(n.lastSize):resizeWorkspace(n,N,k,G),null==n.firstMove',
      ],
      [
        'let n=X.current;if(null==n||n.pointerId!==t.pointerId)return;t.preventDefault();let r=e(t);',
        'let n=X.current;if(null==n||!isWorkspaceDragMove(n,t))return;t.preventDefault();let r=e(t);',
      ],
      [
        'X.current=null,e.didMove&&D?.(e.lastSize)',
        'X.current=null,e.preview&&(e.preview.finish(),e.didMove&&G(e.lastSize)),endWorkspaceResize(e),e.didMove&&D?.(e.lastSize)',
      ],
      [
        'F?void 0:k),G(r.lastSize)),null!=Z.current',
        'F?void 0:k),r.preview?.finish(),r.preview=void 0,G(r.lastSize)),null!=Z.current',
      ],
      [
        'let J="left"===j||"right"===j,ee=null!=E&&null!=N&&null!=k;',
        'const {getWorkspaceResizeLimits,workspaceResizeHandle}=e;let J="left"===j||"right"===j,ee=null!=E&&null!=N&&null!=k;',
      ],
      [
        'y[18]!==M||y[19]!==z?(d=e=>',
        'y[18]!==M||y[19]!==z||y[60]!==getWorkspaceResizeLimits||y[61]!==workspaceResizeHandle?(d=e=>',
      ],
      [
        'lastSize:t,pointerId:e.pointerId,startPointer:',
        'lastSize:t,workspaceLimits:getWorkspaceResizeLimits?.(),workspaceMouseDrag:workspaceResizeHandle&&e.pointerType==="mouse",pointerId:e.pointerId,startPointer:',
      ],
      [
        'startSize:t},Q(!0),M?.(!0),null!=x)',
        'startSize:t},null!=X.current.workspaceLimits&&(window.__codexWorkspaceResizeGesture=X.current),Q(!0),M?.(!0),null!=x)',
      ],
      [
        '},y[16]=S,y[17]=x,y[18]=M,y[19]=z,y[20]=d)',
        '},y[16]=S,y[17]=x,y[18]=M,y[19]=z,y[20]=d,y[60]=getWorkspaceResizeLimits,y[61]=workspaceResizeHandle)',
      ],
    ],
  },
  {
    label: "startup prefetch",
    edits: [
      [
        'function H(){let e,t,n,a=(0,d.c)(5),[r,s]=(0,h.useState)(1);',
        `${scheduleStartupPrefetch.toString()}\nfunction H(){let e,t,n,a=(0,d.c)(5),[r,s]=(0,h.useState)(0);`,
      ],
      [
        'e=()=>{let e;if(!(r>=6))return(()=>{let t=window.requestIdleCallback?.bind(window),n=window.cancelIdleCallback?.bind(window);if(t&&n){let a=t(()=>{s(r+1)},{timeout:2e3});e=()=>{n(a)};return}let a=globalThis.setTimeout(()=>{s(r+1)},0);e=()=>{globalThis.clearTimeout(a)}})(),()=>{e?.()}}',
        'e=()=>r<6?scheduleStartupPrefetch(()=>s(r+1)):void 0',
      ],
      [
        'a[3]!==r?(n=(0,i.jsx)(V,{stage:r})',
        'a[3]!==r?(n=r===0?null:(0,i.jsx)(V,{stage:r})',
      ],
    ],
  },
];

for (const file of fs.readdirSync(assets)) {
  if (!file.endsWith(".js")) continue;
  const filename = path.join(assets, file);
  const source = fs.readFileSync(filename, "utf8");
  for (const patch of patches) {
    if (!source.includes(patch.edits[0][0])) continue;
    if (patch.filename || patch.edits.some(([anchor]) => source.split(anchor).length !== 2)) {
      console.warn(`Skipping workspace resize optimization: changed ${patch.label} contract`);
      process.exit(0);
    }
    patch.filename = filename;
    patch.source = patch.edits.reduce((result, [anchor, replacement]) =>
      result.replace(anchor, () => replacement), source);
  }
}

const missing = patches.find((patch) => !patch.filename);
if (missing) {
  console.warn(`Skipping workspace resize optimization: missing ${missing.label}`);
} else {
  const index = path.join(assets, "..", "..", "index.html");
  const link = '<link rel="stylesheet" href="/assets/workspace-resize.css">';
  const html = fs.readFileSync(index, "utf8");
  if (html.split("</head>").length !== 2) {
    console.warn("Skipping workspace resize optimization: changed renderer document");
    process.exit(0);
  }
  for (const { filename, source } of patches) fs.writeFileSync(filename, source);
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
  pinMainStyleProperties(assets, process.argv[3]);
}

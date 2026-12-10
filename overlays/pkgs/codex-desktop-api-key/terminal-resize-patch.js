"use strict";

const fs = require("node:fs");
const path = require("node:path");

function primeWidths(scan) {
  const pending = new Map();
  scan((text, bold, italic) => {
    const index = text.charCodeAt(0);
    const flat = !bold && !italic && text.length === 1 && index < 256;
    const key = flat ? index : text + (bold ? "B" : "") + (italic ? "I" : "");
    if (pending.has(key) || (flat ? this._flat[index] !== -9999 : this._holey.has(key))) return;
    pending.set(key, { text, style: (bold ? 1 : 0) | (italic ? 2 : 0) });
  });
  if (pending.size === 0) return;

  // Use xterm's own measurement nodes and populate them before reading widths.
  const fragment = this._container.ownerDocument.createDocumentFragment();
  for (const entry of pending.values()) {
    const span = this._measureElements[entry.style].cloneNode(false);
    span.textContent = entry.text.repeat(32);
    fragment.appendChild(span);
    entry.span = span;
  }
  this._container.appendChild(fragment);
  for (const [key, { span }] of pending) {
    const width = span.offsetWidth / 32;
    if (width <= 0) continue;
    if (typeof key === "number") this._flat[key] = width;
    else this._holey.set(key, width);
  }
  for (const { span } of pending.values()) span.remove();
}

const assets = process.argv[2];
const patches = [
  {
    name: "terminal resize observer",
    anchor: "let J=new ResizeObserver(()=>{j()});return J.observe(e),()=>{i=!0,",
    replacement: [
      "let lastTerminalFit = -Infinity, terminalFitTimer = null;",
      "const fitTerminal = () => {",
      "  terminalFitTimer = null;",
      "  lastTerminalFit = performance.now();",
      "  j();",
      "};",
      // Fit causes another layout pass. Coalesce bursts and deliver the last size.
      "let J = new ResizeObserver(() => {",
      "  if (terminalFitTimer !== null) return;",
      "  const delay = 40 - (performance.now() - lastTerminalFit);",
      "  if (delay <= 0) fitTerminal();",
      "  else terminalFitTimer = setTimeout(fitTerminal, delay);",
      "});",
      "return J.observe(e),()=>{i=!0,clearTimeout(terminalFitTimer),",
    ].join(" "),
  },
  {
    name: "xterm dimensions stylesheet",
    anchor: "this._dimensionsStyleElement.textContent=t,this._selectionContainer.style.height",
    replacement: "(this._dimensionsStyleElement.textContent!==t&&(this._dimensionsStyleElement.textContent=t)),this._selectionContainer.style.height",
  },
  {
    name: "xterm resize glyphs",
    anchor: "handleResize(e,t){this._refreshRowElements(e,t),this._updateDimensions(),this.handleSelectionChanged",
    replacement: "handleResize(e,t){this._refreshRowElements(e,t),this._updateDimensions(),this._primeResizeWidths=!0,this.handleSelectionChanged",
  },
  {
    name: "xterm render pass",
    anchor: "a=this._optionsService.rawOptions.cursorInactiveStyle;for(let h=e;h<=t;h++){let e=h+i.ydisp,t=this._rowElements[h],l=i.lines.get(e);if(!t||!l)break;t.replaceChildren(...this._rowFactory.createRow(l,e,e===r,o,a,s,n,this.dimensions.css.cell.width,this._widthCache,-1,-1))}}get _terminalSelector",
    replacement: [
      "a=this._optionsService.rawOptions.cursorInactiveStyle;",
      "const resizingWorkspace = Boolean(window.__codexWorkspaceResizeGesture);",
      "const renderRows = (collect) => {",
      "  for (let row = e; row <= t; row++) {",
      "    const index = row + i.ydisp, node = this._rowElements[row], line = i.lines.get(index);",
      "    if (!node || !line) break;",
      "    const cells = this._rowFactory.createRow(line,index,index===r,o,a,s,n,this.dimensions.css.cell.width,this._widthCache,-1,-1,collect);",
      "    if (collect) continue;",
      // xterm resolves the glyphs and their styles before comparing the row.
      "    const unchanged = resizingWorkspace && node.childNodes.length === cells.length &&",
      "      cells.every((cell, index) => cell.isEqualNode(node.childNodes[index]));",
      "    if (!unchanged) node.replaceChildren(...cells);",
      "  }",
      "};",
      "if (this._primeResizeWidths || resizingWorkspace) {",
      "  this._primeResizeWidths = false;",
      "  this._widthCache.primeWidths(renderRows);",
      "}",
      "renderRows();",
      "}get _terminalSelector",
    ].join(" "),
  },
  {
    name: "xterm glyph collection parameter",
    anchor: "createRow(e,t,i,r,s,a,h,c,_,f,p){let g=[]",
    replacement: "createRow(e,t,i,r,s,a,h,c,_,f,p,collect){let g=[]",
  },
  {
    name: "xterm glyph collection",
    anchor: 'let H=this._isCellInSelection(M,t),F=i&&M===a,W=T&&M>=f&&M<=p,N=!1;this._decorationService.forEachDecorationAtCell(M,t,void 0,e=>{N=!0});let U=I.getChars()||o.WHITESPACE_CELL_CHAR;if(" "===U&&(I.isUnderline()||I.isOverline())&&(U="\\xa0"),B=b*c-_.get(U,I.isBold(),I.isItalic()),C)',
    replacement: [
      "let U=I.getChars()||o.WHITESPACE_CELL_CHAR;",
      'if (" "===U && (I.isUnderline() || I.isOverline())) U="\\xa0";',
      "if (collect) { collect(U,I.isBold(),I.isItalic()); M=P; continue; }",
      "let H=this._isCellInSelection(M,t),F=i&&M===a,W=T&&M>=f&&M<=p,N=!1;",
      "this._decorationService.forEachDecorationAtCell(M,t,void 0,e=>{N=!0});",
      "if (B=b*c-_.get(U,I.isBold(),I.isItalic()),C)",
    ].join(" "),
  },
  {
    name: "xterm glyph width cache",
    anchor: "_measure(e,t){let i=this._measureElements[t];return i.textContent=e.repeat(32),i.offsetWidth/32}",
    replacement: `${primeWidths.toString().replace(/^function /u, "").replace(/^  \/\/.*$/mu, "").replace(/\n\s*/gu, " ")} _measure(e,t){let i=this._measureElements[t];return i.textContent=e.repeat(32),i.offsetWidth/32}`,
  },
];

const pending = new Map();
for (const file of fs.readdirSync(assets)) {
  if (!file.endsWith(".js")) continue;
  const filename = path.join(assets, file);
  let source = fs.readFileSync(filename, "utf8");
  for (const patch of patches) {
    const occurrences = source.split(patch.anchor).length - 1;
    if (!occurrences) continue;
    if (occurrences !== 1 || patch.file) {
      console.warn(`Skipping terminal resize optimization: ambiguous ${patch.name}`);
      process.exit(0);
    }
    patch.file = filename;
    source = source.replace(patch.anchor, () => patch.replacement);
    pending.set(filename, source);
  }
}

const missing = patches.find((patch) => !patch.file);
if (missing) {
  console.warn(`Skipping terminal resize optimization: missing ${missing.name}`);
} else {
  for (const [file, source] of pending) fs.writeFileSync(file, source);
}

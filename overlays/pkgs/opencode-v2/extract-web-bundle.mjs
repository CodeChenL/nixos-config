// 从官方 release 二进制内嵌的 AppArchive 还原 Rune Web 前端目录。
//
// 格式见上游 packages/cli/src/app-archive.ts：
//   u32 LE（JSON 索引字节数）+ JSON 索引（{path: [offset, length]}）+ 各文件 brotli 压缩体
// 二进制里其余部分也是数据，所以按“长度前缀 + 可解析 JSON 且含 index.html 等键”定位。
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";

const [binPath, outDir] = process.argv.slice(2);
if (!binPath || !outDir) {
  console.error("usage: extract-web-bundle.mjs <opencode-binary> <out-dir>");
  process.exit(2);
}
const REQUIRED = ["index.html", "boot.js", "app.js", "app_bg.wasm"];
const data = fs.readFileSync(binPath);

function findIndex() {
  let from = data.length;
  for (;;) {
    const keyPos = data.lastIndexOf('"index.html":', from);
    if (keyPos < 0) return null;
    for (let brace = data.lastIndexOf("{", keyPos); brace > 4; brace = data.lastIndexOf("{", brace - 1)) {
      const len = data.readUInt32LE(brace - 4);
      if (len < 8 || brace + len > data.length) continue;
      let index;
      try {
        index = JSON.parse(data.subarray(brace, brace + len).toString("utf8"));
      } catch {
        continue;
      }
      if (
        index &&
        typeof index === "object" &&
        !Array.isArray(index) &&
        REQUIRED.every((k) => Array.isArray(index[k]) && index[k].length === 2)
      ) {
        return { index, body: brace + len };
      }
    }
    from = keyPos - 1;
  }
}

const found = findIndex();
if (!found) throw new Error(`embedded web app archive not found in ${binPath}`);
const { index, body } = found;
const root = path.resolve(outDir);
let count = 0;
let bytes = 0;
for (const [rel, spec] of Object.entries(index)) {
  if (!Array.isArray(spec) || spec.length !== 2) throw new Error(`bad archive entry: ${rel}`);
  const [off, size] = spec;
  const target = path.resolve(root, rel);
  if (!target.startsWith(root + path.sep)) throw new Error(`unsafe archive path: ${rel}`);
  if (body + off + size > data.length) throw new Error(`truncated archive entry: ${rel}`);
  const packed = data.subarray(body + off, body + off + size);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, zlib.brotliDecompressSync(packed));
  count++;
  bytes += size;
}
for (const k of REQUIRED) {
  const p = path.join(root, k);
  if (!fs.existsSync(p) || fs.statSync(p).size === 0) throw new Error(`missing web asset: ${k}`);
}
console.log(`extracted ${count} web assets (${bytes} compressed bytes) from ${path.basename(binPath)}`);

{ pkgs, src, version, cargoDeps, webAssets, optimizeWasm ? true }:

let
  buildPkgs = pkgs.buildPackages;
  # 复刻上游 scripts/web.ps1 的 PSBC_PACKS / index.json / PSBP 帧结构与 FNV-1a 64 位校验，
  # 确保 staged 的 plugins/*.psbcpack 与本次编译出的 opencode_web.wasm 内嵌哈希一一对应。
  verifyPacksJs = ''
    const fs = require("node:fs");
    const path = require("node:path");
    const [stagedDir, indexPath, builtinsPath] = process.argv.slice(1);
    const MAX_PACK_BYTES = 4 * 1024 * 1024;
    const MAX_PACK_MODULES = 1024;
    const FNV_OFFSET = 0xcbf29ce484222325n;
    const FNV_PRIME = 0x0100000001b3n;
    const MASK64 = 0xffffffffffffffffn;
    const ID_RE = /^[a-z][a-z0-9-]{0,63}$/;
    const fail = (msg) => { console.error("web plugin packs verify failed: " + msg); process.exit(1); };
    const fnv64 = (buf) => {
      let h = FNV_OFFSET;
      for (let i = 0; i < buf.length; i++) h = ((h ^ BigInt(buf[i])) * FNV_PRIME) & MASK64;
      return h.toString(16).padStart(16, "0");
    };
    const index = JSON.parse(fs.readFileSync(indexPath, "utf8"));
    if (!Array.isArray(index) || index.length === 0) fail("index.json must be a non-empty array");
    const builtins = fs.readFileSync(builtinsPath, "utf8");
    const blockMatch = builtins.match(/pub static PSBC_PACKS:\s*&\[\(&str,\s*&str\)\]\s*=\s*&\[([\s\S]*?)\r?\n\];/);
    if (!blockMatch) fail("PSBC_PACKS not found in " + builtinsPath);
    const embedded = new Map();
    for (const m of blockMatch[1].matchAll(/\("([^"]+)",\s*"([0-9a-f]{16})"\)/g)) {
      if (embedded.has(m[1])) fail("duplicate PSBC_PACKS entry: " + m[1]);
      embedded.set(m[1], m[2]);
    }
    const expectedFiles = new Set();
    const seenIds = new Set();
    for (const entry of index) {
      if (!entry || typeof entry.id !== "string" || typeof entry.file !== "string" || typeof entry.hash !== "string") {
        fail("malformed index.json entry");
      }
      if (!ID_RE.test(entry.id)) fail("invalid plugin id: " + entry.id);
      if (!/^[0-9a-f]{16}$/.test(entry.hash)) fail("invalid hash for " + entry.id + ": " + entry.hash);
      if (entry.file !== entry.id + ".psbcpack") fail("unexpected pack filename for " + entry.id + ": " + entry.file);
      if (seenIds.has(entry.id)) fail("duplicate index.json id: " + entry.id);
      seenIds.add(entry.id);
      if (embedded.get(entry.id) !== entry.hash) {
        fail("hash mismatch vs PSBC_PACKS for " + entry.id + " (index=" + entry.hash + ", psbc_packs=" + embedded.get(entry.id) + ")");
      }
      expectedFiles.add(entry.file);
      const srcFile = path.join(path.dirname(indexPath), entry.file);
      if (!fs.existsSync(srcFile)) fail("missing built pack: " + srcFile);
      const dstFile = path.join(stagedDir, entry.file);
      fs.copyFileSync(srcFile, dstFile);
      const buf = fs.readFileSync(dstFile);
      if (buf.length < 12 || buf.length > MAX_PACK_BYTES) fail(entry.file + " size out of bounds: " + buf.length);
      if (buf.subarray(0, 4).toString("ascii") !== "PSBP") fail(entry.file + " bad magic");
      if (buf.readUInt32LE(4) !== 1) fail(entry.file + " unsupported version");
      const count = buf.readUInt32LE(8);
      if (count > MAX_PACK_MODULES) fail(entry.file + " module count exceeds " + MAX_PACK_MODULES);
      let pos = 12;
      for (let i = 0; i < count; i++) {
        if (pos + 4 > buf.length) fail(entry.file + " truncated path_len");
        const plen = buf.readUInt32LE(pos); pos += 4;
        if (pos + plen > buf.length) fail(entry.file + " truncated path");
        pos += plen;
        if (pos + 4 > buf.length) fail(entry.file + " truncated psbc_len");
        const blen = buf.readUInt32LE(pos); pos += 4;
        if (pos + blen > buf.length) fail(entry.file + " truncated psbc");
        pos += blen;
      }
      if (pos !== buf.length) fail(entry.file + " has trailing bytes");
      const actual = fnv64(buf);
      if (actual !== entry.hash) fail(entry.file + " FNV-1a mismatch (expected=" + entry.hash + ", actual=" + actual + ")");
    }
    if (embedded.size !== seenIds.size) fail("PSBC_PACKS count (" + embedded.size + ") != index.json count (" + seenIds.size + ")");
    if (!seenIds.has("media")) fail("missing expected media plugin pack");
    const actualFiles = fs.readdirSync(stagedDir).sort();
    if (actualFiles.length !== expectedFiles.size || actualFiles.some((f) => !expectedFiles.has(f))) {
      fail("staged plugins/ file set mismatch");
    }
    console.log("web plugin packs: verified " + actualFiles.length + " packs against index.json and PSBC_PACKS");
  '';

  # 用上游 scripts/web.ps1 的非分块路径，保留 release-quick 低内存配置（lto=false, 16 CGU），
  # 叠加单轮 wasm-opt -Oz -g（保留 name 段供 web-warm.mjs 消费后再剥离）。
  # Nixpkgs 的 rustc（x86_64 与 aarch64）均内置 wasm32-unknown-unknown 标准库；
  # Cargo.lock 与离线依赖复用同版本 Desktop。
  wasm = buildPkgs.stdenv.mkDerivation {
    pname = "opencode-rune-wasm";
    inherit version src cargoDeps;
    sourceRoot = "${src.name}/packages/desktop";
    strictDeps = true;
    patchFlags = [ "-p1" "--fuzz=0" ];
    nativeBuildInputs = with buildPkgs; [
      cargo
      rustc
      rustPlatform.cargoSetupHook
      llvmPackages.lld
      wasm-bindgen-cli_0_2_129
      nodejs
    ] ++ pkgs.lib.optional optimizeWasm buildPkgs.binaryen;

    patches = [
      ./web-reply.patch
      ./web-files.patch
      ./web-panel.patch
    ];

    env = {
      OPENCODE_RUNE_VERSION = version;
      OPENCODE_RUNE_BUILD_CHANNEL = "stable";
      CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_LINKER = "wasm-ld";
    };
    buildPhase = ''
      runHook preBuild
      patchShebangs apps/desktop/scripts/link-order-linux.sh
      vendor_dir="$NIX_BUILD_TOP/$(stripHash "$cargoDeps")"
      rustc_sysroot="$(rustc --print sysroot)"
      export CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS="--cfg getrandom_backend=\"wasm_js\" -C target-feature=+simd128 -C link-arg=-zstack-size=2097152 --remap-path-prefix=$NIX_BUILD_TOP=/build-top --remap-path-prefix=$vendor_dir=/cargo --remap-path-prefix=$PWD=/app --remap-path-prefix=$rustc_sysroot=/rustc"
      cargo build --frozen -j "$NIX_BUILD_CORES" --profile release-quick \
        --target wasm32-unknown-unknown --lib -p opencode-web \
        --config 'profile.release-quick.opt-level="z"' \
        --config 'profile.release-quick.package.zeno.opt-level=3' \
        --config 'profile.release-quick.package.rune-paint.opt-level=3' \
        --config 'profile.release-quick.package.rune-cpu-boot.opt-level=3'
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      target=target/wasm32-unknown-unknown/release-quick
      wasm-bindgen --target web --no-typescript --out-dir "$out" \
        --out-name app "$target/opencode_web.wasm"
      ${pkgs.lib.optionalString optimizeWasm ''
        # 与 scripts/web.ps1 一致的基线 Wasm 特性集（兼容 Chrome 114+ / Firefox 112+ / Safari 17.4+）；
        # 保留 -g name 段，由后续 web-warm.mjs 写入预热表后再剥离 name/producers。
        wasm-opt -Oz -g \
          --enable-simd \
          --enable-bulk-memory \
          --enable-nontrapping-float-to-int \
          --enable-sign-ext \
          --enable-mutable-globals \
          --enable-reference-types \
          --enable-multivalue \
          --enable-extended-const \
          -o "$out/app_bg.opt.wasm" "$out/app_bg.wasm"
        mv "$out/app_bg.opt.wasm" "$out/app_bg.wasm"
      ''}
      # 定位唯一的 opencode-desktop build.rs 输出目录，按 index.json 与 PSBC_PACKS 逐包校验 FNV-1a 哈希。
      out_dirs=("$target"/build/opencode-desktop-*/out)
      matched=()
      for d in "''${out_dirs[@]}"; do
        if [ -f "$d/web-plugins/index.json" ] && [ -f "$d/js_builtins.rs" ]; then
          matched+=("$d")
        fi
      done
      if [ "''${#matched[@]}" -ne 1 ]; then
        echo "expected exactly 1 opencode-desktop out dir with web-plugins, found ''${#matched[@]}" >&2
        exit 1
      fi
      mkdir "$out/plugins"
      node -e ${pkgs.lib.escapeShellArg verifyPacksJs} \
        "$out/plugins" \
        "''${matched[0]}/web-plugins/index.json" \
        "''${matched[0]}/js_builtins.rs"
      runHook postInstall
    '';
    dontFixup = true;
  };
in
buildPkgs.runCommand "opencode-rune-web-${version}" {
  nativeBuildInputs = [ buildPkgs.nodejs ];
  passthru = { inherit wasm; };
} ''
  cd ${src}/packages/desktop
  mkdir "$out"
  cp -r ${webAssets}/{assets,fonts,i18n,icons,math,sounds,spell,LICENSE,THIRD_PARTY_NOTICES.md,manifest.webmanifest,themes.json,highlights.wasm,mermaid.wasm,spell.wasm,terminal.wasm} "$out/"
  cp -r ${wasm}/. "$out/"
  chmod -R u+w "$out"
  node scripts/web-warm.mjs "$out/app_bg.wasm" apps/web/warm.txt
  node scripts/web-page.mjs "$out"
''

# opencode-v2：基于 nixpkgs 官方 opencode 的 bun 源码构建配方，跟踪上游正式版。
#
# 迁移背景（2026-12-06）：此前自打包 npm 预编译二进制 @opencode/cli-linux-<arch>
# （autoPatchelf + dontStrip + wrapProgram 注入 libstdc++）。改为直接用 nixpkgs
# 官方包，减少一个需要手工维护 hash 的 overlay：
#   - 官方包从源码用 bun 构建（fetchFromGitHub tag + fetchBunDeps），产物是
#     dist/cli-*/bin/opencode；不涉及 npm 平台二进制的 .bun 载荷段，故无需 dontStrip。
#   - 官方包已显式 wrap OpenTUI 运行时 dlopen 的库（wayland / alsa-lib /
#     libpulseaudio / libxcb），并强制 PATH 带 ripgrep、内嵌 models.dev 数据
#     （OPENCODE_DISABLE_MODELS_FETCH）——这几点自打包版都缺。
#
# 版本：上游 2.6.7。本仓库锁定的 nixpkgs-master 仍偏旧，这里沿用其 bun
# 构建配方，更新 tag 与源码 hash；bunDeps 输出与 2.6.4/2.6.6 相同（与 nixpkgs master 一致）。
#
# 兼容名：官方包只提供 bin/opencode；稳定通道 26.11 的 opencode 本身已是 v2，两者
# bin/opencode 同名冲突（必须替换而非并存，见 packages-cli.nix）。历史自打包版同时
# 提供 opencode2 入口名，这里用 symlinkJoin 补回 opencode2，避免既有调用路径失效。
{ prev ? import <nixpkgs> { }, final ? prev, inputs ? { } }:


let
  # master 由 overlays/default.nix 注入到 final（不是 prev）：overlay 自身的产出
  # attrset，用 final.master 才能拿到；用 prev.master 会报 attribute missing。
  version = "2.6.7";
  src = final.master.fetchFromGitHub {
    owner = "anomalyco";
    repo = "opencode";
    tag = "v${version}";
    hash = "sha256-pkiPyOek0zTL6rzXarDC2mvJOozJckXx/H6IpHxELoc=";
  };
  # 目录快照改用仓库锁定的 models-dev 输入（TOML 源 -> upstream models-dev 构建产物），
  # 避免 OpenCode 内嵌快照落后于新增模型（例如 MiniMax Token Plan 的 DeepSeek-Flash）。
  modelsDev =
    if builtins.hasAttr "models-dev" inputs
    then final.master.models-dev.overrideAttrs (old: {
      src = inputs.models-dev;
      # The node_modules FOD inside nixpkgs keeps a pinned hash for the nixpkgs
      # models-dev revision. Including the input revision in the version gives
      # the FOD a distinct output path so a lockfile change fails loudly instead
      # of silently reusing the old node_modules store path.
      version = "${old.version}-${inputs.models-dev.shortRev or "input"}";
    })
    else final.master.models-dev;
  modelsSnapshot = "${modelsDev}/dist/_experimental_v2.0_api-include-openai-chatgpt-openai-codex.json";
  # 与 nixpkgs 的 fetchBunDeps 同构：缓存全部平台的 Bun 依赖，供离线构建。
  bunDeps = final.master.stdenv.mkDerivation {
    pname = "opencode-bun-deps";
    inherit version src;

    __structuredAttrs = true;
    strictDeps = true;

    impureEnvVars = final.master.lib.fetchers.proxyImpureEnvVars ++ [
      "GIT_PROXY_COMMAND"
      "SOCKS_SERVER"
    ];

    nativeBuildInputs = [
      final.master.bun
      final.master.writableTmpDirAsHomeHook
      final.master.zstd
    ];

    dontConfigure = true;

    buildPhase = ''
      runHook preBuild

      export BUN_INSTALL_CACHE_DIR=$(mktemp -d)/bun-cache
      bun pm fetch --os='*' --cpu='*' --libc='*'
      find "$BUN_INSTALL_CACHE_DIR" -mindepth 2 -maxdepth 3 -type l -delete
      find "$BUN_INSTALL_CACHE_DIR" -mindepth 1 -maxdepth 2 -type d -empty -delete

      mkdir -p $out
      LC_ALL=C tar \
        --sort=name \
        --mtime="@$SOURCE_DATE_EPOCH" \
        --owner=0 --group=0 --numeric-owner \
        --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
        --zstd -cf $out/bun-cache.tar.zst \
        -C "$BUN_INSTALL_CACHE_DIR" .

      runHook postBuild
    '';

    outputHash = "sha256-7kLQ0Jzj/itC3SIMnw899GAYEfnXFN37RNgq3cadj7g=";
    outputHashMode = "recursive";
  };
  # Rune Web 前端（packages/desktop/apps/web）：上游 CI 用 scripts/web.ps1 走
  # Rust wasm32 + wasm-bindgen + pwsh + binaryen 构建；nix 沙箱里重建这套 wasm 工具链
  # 代价不成比例（fat LTO + 整套 cargo 依赖 + PowerShell 脚本）。改从同版本官方 release
  # 二进制里取出内嵌的 AppArchive（u32 LE 索引长 + JSON 索引 + brotli 压缩体），还原前端
  # 目录，再经 OPENCODE_WEB_DIR 交给 build.ts —— 与上游 CI 传 OPENCODE_WEB_DIR 的路径
  # 相同，最终产物内嵌的 Web UI 与官方二进制一致。
  webBundle = final.master.stdenvNoCC.mkDerivation {
    pname = "opencode-web-bundle";
    inherit version;

    src = final.master.fetchurl {
      url = "https://github.com/anomalyco/opencode/releases/download/v${version}/opencode-linux-x64.tar.gz";
      # 官方 release SHA256SUMS：528ca8f31e1260ac12e3a1898227637fec5254fd0286f0b56dbe740b8ba87217
      hash = "sha256-Uoyo8x4SYKwS46GJgidjf+xSVP0ChvC1bb50C4uochc=";
    };

    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    nativeBuildInputs = [ final.master.nodejs ];

    installPhase = ''
      runHook preInstall
      mkdir -p work "$out"
      tar -xzf "$src" -C work opencode
      node ${./extract-web-bundle.mjs} work/opencode "$out"
      runHook postInstall
    '';
  };
  # 上游未合并 PR #67971（fix(core): expose MiniMax effort levels as variants，
  # 对应 issue #54801、#71609）的两个提交，按 commit 用 Nix 标准 fetchpatch 导入。
  upstreamCommit = rev: hash: final.master.fetchpatch {
    url = "https://github.com/anomalyco/opencode/commit/${rev}.patch";
    inherit hash;
  };
  upstreamPatches = [
    (upstreamCommit "1518e6d147ff70dc769a236ea7566acdd3f8906d" "sha256-p00Q12iWf6aRMpKYhhE2OVghVWY7Usbftu3YDsX3hnI=")
    (upstreamCommit "30dd47814ebe42dfdcb7c9958cd8653630c7bf8f" "sha256-L3RRtothR5gVyGp8rQi967m/deMVVrPjYGSyNKutgv0=")
  ];
  upstream = final.master.opencode.overrideAttrs (old: {
    inherit version src;
    bunDeps = bunDeps;
    # MiniMax Messages 协议把 models.dev 的 effort 列表映射为 thinking adaptive +
    # output_config.effort，因而 MiniMax-M4 / M3.1-Flash 以及 MiniMax Token Plan
    # 代理的 DeepSeek-Flash 都能在 OpenCode 里选思考档位（原版 deepseek/* 不受影响）。
    # PR #67971 未包含的 MessagesOptionsInput.effort 类型与测试补丁放在本地 patch。
    patches = (old.patches or [ ]) ++ upstreamPatches ++ [ ./minimax-effort-types.patch ];
    # 2.6.x 的 CLI 构建不再依赖 desktop/app workspace，但默认要求 Rune Web 产物
    # （缺失时 build.ts 报错，除非显式 --skip-web-ui）。这里只安装 CLI workspace，
    # 并用 webBundle 提供 OPENCODE_WEB_DIR，不再跳过 Web UI。
    configurePhase = ''
      runHook preConfigure

      export BUN_INSTALL_CACHE_DIR="$(mktemp -d)"
      tar --zstd --no-same-owner \
        -xf "$bunDeps/bun-cache.tar.zst" \
        -C "$BUN_INSTALL_CACHE_DIR"

      bun install \
        --filter './' \
        --filter './packages/cli' \
        --offline \
        --frozen-lockfile \
        --ignore-scripts
      patchShebangs node_modules
      patchShebangs packages/*/node_modules

      runHook postConfigure
    '';
    buildPhase = ''
      runHook preBuild

      cd ./packages/cli
      bun --bun ./script/build.ts --single --skip-install --skip-ripgrep
      bun --bun ./script/schema.ts cli.json
      bun --bun ../schema/script/config-schema.ts config.json

      runHook postBuild
    '';
    env = (old.env or { }) // {
      OPENCODE_VERSION = version;
      OPENCODE_WEB_DIR = "${webBundle}";
      OPENCODE_MODELS_SNAPSHOT = modelsSnapshot;
    };
    meta = (old.meta or { }) // {
      changelog = "https://github.com/anomalyco/opencode/releases/tag/v${version}";
    };
  });
in
prev.symlinkJoin {
  name = "opencode-v2-${upstream.version}";
  paths = [ upstream ];

  postBuild = ''
    ln -s opencode "$out/bin/opencode2"
  '';

  # 保留上游 meta 的关键字段，便于 nixpkgs 的检查与 `nix run` 推断 mainProgram。
  passthru = {
    # Rune 桌面从同一份源码构建，并将这里的 CLI 作为 sidecar。
    inherit (upstream) version src;
    mainProgram = "opencode";
  };

  meta = upstream.meta // {
    description = "OpenCode v2 CLI (nixpkgs upstream build) + opencode2 compat name";
  };
}

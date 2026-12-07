# opencode-v2：指向 nixpkgs 官方 opencode 包（不再自打包 npm 平台二进制）。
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
# 版本：nixpkgs-master 通道（inputs.nixpkgs-master）当前为 2.4.4，比上游最新 2.4.5
# 落后一个版本；nixos-unstable 通道更旧（2.4.1）。要跟进上游需等 nixpkgs 更新，
# 或临时改回自打包（见 git 历史）。
#
# 兼容名：官方包只提供 bin/opencode；稳定通道 26.11 的 opencode 本身已是 v2，两者
# bin/opencode 同名冲突（必须替换而非并存，见 packages-cli.nix）。历史自打包版同时
# 提供 opencode2 入口名，这里用 symlinkJoin 补回 opencode2，避免既有调用路径失效。
{ prev ? import <nixpkgs> { }, final ? prev }:

let
  # master 由 overlays/default.nix 注入到 final（不是 prev）：overlay 自身的产出
  # attrset，用 final.master 才能拿到；用 prev.master 会报 attribute missing。
  upstream = final.master.opencode;
in
prev.symlinkJoin {
  name = "opencode-v2-${upstream.version}";
  paths = [ upstream ];

  postBuild = ''
    ln -s opencode "$out/bin/opencode2"
  '';

  # 保留上游 meta 的关键字段，便于 nixpkgs 的检查与 `nix run` 推断 mainProgram。
  passthru = {
    inherit (upstream) version;
    mainProgram = "opencode";
  };

  meta = upstream.meta // {
    description = "OpenCode v2 CLI (nixpkgs upstream build) + opencode2 compat name";
  };
}

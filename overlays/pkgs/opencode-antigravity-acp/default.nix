{ inputs, final, prev }:

# opencode-antigravity-acp：把 Google Antigravity 的**官方** ACP 服务接进 OpenCode。
#
# 产物是 npm tarball（不是可执行包），由 opencode.json 的 plugins 条目以
# `opencode-antigravity-acp@file:<tgz>` 引用；opencode 仍按 npm 流程安装它的
# 依赖（peerDependencies: effect ^4.1.0 / @opencode/plugin ^2.3.2），所以这里
# 不 vendor node_modules —— 与 opencode-mem 同一套路。
#
# 上游行为（README + npm 元数据核对过）：
#   * 主入口 exports["."] = ./src/index.ts，是 **TypeScript 源码**，由 opencode
#     的 Bun 运行时直接加载；只有 ./gui-experimental 是编译好的 CJS。
#   * 只拉起官方 `agy acp --stdio --process-per-session`，不抽 OAuth token、
#     不伪造 IDE 头、不打私有 HTTP 端点。
#   * 前置：opencode >= 2.3.2（本仓库 opencode-v2 2.4.2 满足）+ agy 已装并登录
#     （home/chen/packages-cli.nix 的 programs.antigravity-cli 提供；找不到时
#     可用 AGY_BIN 指定绝对路径）。
#   * 合规：Antigravity 团队口径（antigravity-cli#1701）是「不修改的 acp runtime
#     + 单用户交互式开发」才合规；Code Mode（opencode 驱动工具循环）在消费者
#     账号下有争议，需要时切 Pure ACP 或改用 GEMINI_API_KEY 认证路径。
let
  version = "0.2.2";
in
prev.runCommand "opencode-antigravity-acp-${version}.tgz"
  {
    src = prev.fetchurl {
      url = "https://registry.npmjs.org/opencode-antigravity-acp/-/opencode-antigravity-acp-${version}.tgz";
      # npm 官方 integrity: sha512-wqj3A0GsZBQEIdnXlpO6uJ6e3RP08fID3fdN8E8ZPKq072Cj1cM39SzzN0fr7mpkXmN440K6NiaN5CEpbzP52g==
      hash = "sha256-ByNZ5kifKjNWxk5zTRsaPkIN1zScdRX8/ofJI0YYhFg=";
    };
    nativeBuildInputs = [ prev.gnutar prev.gzip prev.nodejs ];
    passthru = { inherit version; };
  }
  ''
    tar xzf $src
    # 主入口是 TS 源码（node --check 过不了），这里只校验 CJS 产物与入口存在。
    node --check package/dist/gui-experimental.cjs
    test -f package/src/index.ts
    test -f package/src/rpc.ts
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - package | gzip -n > $out
  ''

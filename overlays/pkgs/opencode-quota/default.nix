{ inputs, final, prev }:

# opencode-quota：@slkiser/opencode-quota OpenCode 套餐额度/用量插件。
# 产物是 npm tarball（不是可执行包），由 opencode.json 的 plugins 条目以
# `@slkiser/opencode-quota@file:<tgz>` 引用；opencode 仍按 npm 流程安装它的
# 依赖（jsonc-parser / @opentelemetry/api 及可选 peer 依赖），这里不 vendor node_modules。
#
# 一个条目同时由 exports["."] 提供 server 插件（Web/Desktop 的 /quota 聊天报告、
# quota RPC、诊断工具）和 exports["./tui"] 提供 TUI 面板；OpenCode v2 要求 >= 2.0.28，
# 本仓库 opencode-v2 2.6.7 满足。Web UI 没有插件侧栏接口，Web 端只通过斜杠命令
# 在聊天中输出报告。
let
  version = "6.7.0";
in
prev.runCommand "opencode-quota-${version}.tgz"
  {
    src = prev.fetchurl {
      url = "https://registry.npmjs.org/@slkiser/opencode-quota/-/opencode-quota-${version}.tgz";
      # npm 官方 integrity: sha512-XupPVMDcwResRoWdTjSAiJ+jqQIMC4WoTQNuT6J4mdCHT+lgO3NcRG/N9/B30dbWD068WYy5Jb31MbU7IxXrAA==
      hash = "sha256-NiS6dEUM4Mg3hszo8o8n9pjs9mtkqwjvjnK7ihqtVkE=";
    };
    nativeBuildInputs = [ prev.gnutar prev.gzip prev.nodejs ];
    passthru = { inherit version; };
  }
  ''
    tar xzf $src
    node --check package/dist/index.js
    node --check package/dist/plugin.js
    node --check package/dist/tui.js
    test -f package/dist/gui-experimental/plugin.toml
    test -f package/dist/gui-experimental/init.js
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - package | gzip -n > $out
  ''

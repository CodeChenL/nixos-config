{ inputs, final, prev }:

# opencode-antigravity-acp：把 Google Antigravity 的**官方** ACP 服务接进 OpenCode。
#
# 产物是 npm tarball（不是可执行包），由 opencode.json 的 plugins 条目以
# `opencode-antigravity-acp@file:<tgz>` 引用；opencode 仍按 npm 流程安装它的
# 依赖（peerDependencies: effect ^4.1.0 / @opencode/plugin ^2.3.2），所以这里
# 不 vendor node_modules —— 与 opencode-mem 同一套路。
#
# 上游行为（README + 源码核对过）：
#   * 主入口 exports["."] = ./src/index.ts，是 **TypeScript 源码**，由 opencode
#     的 Bun 运行时直接加载；GUI 入口为 Psychoscript gui/plugin.toml + gui/init.ts
#     （OpenCode 2.6.7 起不再支持旧 .cjs GUI bundle）。
#   * 只拉起官方 `agy acp --stdio --process-per-session`，不抽 OAuth token、
#     不伪造 IDE 头、不打私有 HTTP 端点。
#   * 前置：opencode >= 2.3.2（本仓库 opencode-v2 2.6.7 满足）+ agy 已装并登录
#     （home/chen/packages-cli.nix 的 programs.antigravity-cli 提供；找不到时
#     可用 AGY_BIN 指定绝对路径）。
#   * 合规：Antigravity 团队口径（antigravity-cli#1701）是「不修改的 acp runtime
#     + 单用户交互式开发」才合规；Code Mode（opencode 驱动工具循环）在消费者
#     账号下有争议，需要时切 Pure ACP 或改用 GEMINI_API_KEY 认证路径。
#
# 版本固定在包含上游 PR #12/#13/#7 的 main commit e3818c96（npm 0.2.2 尚未包含这些修复），
# 并在本地 backport 上游未合并 PR：
#   #8  Linux flock 会话单写锁
#   #14 权限请求校验并强制 allow_once
#   #16 懒加载 call_mcp_tool(oc) 的 MCP relay 死锁
#   #17 跨模型 handoff 保留 compaction 摘要与最近工具证据
#   #18 启动不再二次拉起 agy 刷新模型目录
#   #21 默认 Code Mode/Pure ACP 可通过插件选项或环境变量配置
#   #22 可选 ANTIGRAVITY_ACP_PRUNE_ENV 子进程环境白名单
#   #23 prompt 超时与 stdin 关闭后的子进程清理
#   #24 idle child reaper、辅助请求隔离、死 turn 防重放
#   #25 事件处理器故障隔离与冷会话删除清理
#   #30 仅匹配 agy 重试横幅，避免正文误触发配额错误/冷却
#   #31 多步工具 turn usage 上下文占用钳制
#   #32 title hook 解包 OpenCode <message> 并跳过重命名提示
#   #33 延迟 ACP worker 启动到首个真实 turn
#   #34 并发 OAuth 个人登录门控，避免重复弹窗
#   #35 Code Mode 默认启用 OpenCode shell 控件（权限/工具目录重构）
#   #36 迁移 GUI 到 OpenCode 2.6.7 的 Psychoscript gui/plugin.toml API
#   #37 支持 ANTIGRAVITY_ACP_TITLE_SYNC=off 关闭 session_info_update 标题同步
# 合并后的源码差异见 upstream-fixes.patch、pr36-gui-psychoscript.patch、
# local-race-fixes.patch、pr37-title-sync-optout.patch 与 local-retry-optimization.patch；
# 本地补充 primary 排队后的取消复检、GUI 写入排序、启动/退出屏障、辅助会话隔离、过期事件保护，
# 以及弱网重试路径优化（区分瞬态网络/5xx 与配额/鉴权熔断、透传 POSIX 网络错误码给 OpenCode Core
# 退避重试、工具执行后禁止盲目重放、本地 session/resume 瞬态重试与 pendingFreshHandoff 重武装）。
# 升级时使用与宿主匹配的 @opencode/plugin 运行 bun test 和两份 tsconfig 的类型检查。
let
  version = "0.2.2-unstable-2026-12-28";
  rev = "e3818c966bbcf5e9d18e8bfd7ca5a8a25999c1e6";
in
prev.runCommand "opencode-antigravity-acp-${version}.tgz"
  {
    src = prev.fetchFromGitHub {
      owner = "system1970";
      repo = "opencode-antigravity-acp";
      inherit rev;
      hash = "sha256-Ft6U95TioySJfZGWQzNyvzRkOhcPzL2Zm8Kl/FriADk=";
    };
    nativeBuildInputs = [ prev.gnutar prev.gzip prev.nodejs prev.patch ];
    passthru = { inherit version rev; };
  }
  ''
    cp -r $src work
    chmod -R u+w work
    patch --directory=work --strip=1 --batch < ${./upstream-fixes.patch}
    patch --directory=work --strip=1 --batch < ${./pr36-gui-psychoscript.patch}
    patch --directory=work --strip=1 --batch --fuzz=0 < ${./local-race-fixes.patch}
    patch --directory=work --strip=1 --batch --fuzz=0 < ${./pr37-title-sync-optout.patch}
    patch --directory=work --strip=1 --batch --fuzz=0 < ${./local-retry-optimization.patch}

    # 只打包 npm tarball 的发布文件（package.json files 字段），保持顶层 package/ 布局。
    mkdir package
    cp -r work/src work/gui package/
    cp work/package.json work/README.md work/LICENSE package/
    # 主入口与 GUI 入口均为 TS/TOML 源码，OpenCode 运行期加载；校验入口存在与 JSON 可解析。
    node -e 'JSON.parse(require("node:fs").readFileSync("package/package.json", "utf8"))'
    test -f package/src/index.ts
    test -f package/src/rpc.ts
    test -f package/gui/plugin.toml
    test -f package/gui/init.ts
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - package | gzip -n > $out
  ''

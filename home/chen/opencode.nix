{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  slimPlugin = "oh-my-opencode-slim@file:${pkgs.oh-my-opencode-slim}";
  quotaSettingsEqual = pkgs.writeText "opencode-quota-settings-equal.py" ''
    import json
    import sys

    def load_jsonc(path):
        text = open(path, encoding="utf-8").read()
        out = []
        i = 0
        in_string = False
        escaped = False
        while i < len(text):
            ch = text[i]
            nxt = text[i + 1] if i + 1 < len(text) else ""
            if in_string:
                out.append(ch)
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == '"':
                    in_string = False
                i += 1
                continue
            if ch == '"':
                in_string = True
                out.append(ch)
                i += 1
                continue
            if ch == "/" and nxt == "/":
                i += 2
                while i < len(text) and text[i] != "\n":
                    i += 1
                continue
            if ch == "/" and nxt == "*":
                i += 2
                while i + 1 < len(text) and not (text[i] == "*" and text[i + 1] == "/"):
                    i += 1
                i += 2
                continue
            if ch == ",":
                j = i + 1
                while j < len(text) and text[j] in " \t\r\n":
                    j += 1
                if j < len(text) and text[j] in "}]":
                    i += 1
                    continue
            out.append(ch)
            i += 1
        return json.loads("".join(out))

    try:
        sys.exit(0 if load_jsonc(sys.argv[1]) == load_jsonc(sys.argv[2]) else 1)
    except Exception:
        sys.exit(1)
  '';
  opencodeServerPasswordFile = "${config.xdg.stateHome}/opencode/web-password";
  opencodeServerLauncher = pkgs.writeShellScript "opencode-serve" ''
    set -eu

    password_file=${lib.escapeShellArg opencodeServerPasswordFile}
    ${pkgs.coreutils}/bin/install -d -m 0700 "$(${pkgs.coreutils}/bin/dirname "$password_file")"
    if [ ! -s "$password_file" ]; then
      umask 077
      ${pkgs.openssl}/bin/openssl rand -base64 32 > "$password_file"
    fi
    ${pkgs.coreutils}/bin/chmod 0600 "$password_file"

    # 运行时密钥注入：source 与 profile/bashrc 共用的加载器（逻辑单份定义于
    # shell.nix 的 xdg.configFile "shell/secrets-env.sh"），供服务端 spawn 的
    # 工具/MCP/子代理继承。launcher 带 set -eu，用 && 守卫防文件缺席。
    [ -f "$HOME/.config/shell/secrets-env.sh" ] && . "$HOME/.config/shell/secrets-env.sh"

    # service 模式（--service）的密码权威通道是 ~/.config/opencode/service.json 的
    # password 键；OPENCODE_PASSWORD / OPENCODE_SERVER_PASSWORD 在该模式下均被忽略
    # （2026-11-05 隔离 XDG 实测）。启动前同步两项：password（来自 web-password 文件）
    # 与 remote=true（2026-11-06 声明化：OpenTunnel 远程暴露常开，服务重启即恢复；
    # 临时 `service set remote false` 会被下次重启覆盖，要永久关改这里）。
    # 只写这两个键（hostname/port 走下方 flag，实测生效），且不走 `opencode service set`
    # （避免密码进 argv，也避免其附带的停服务副作用）。
    ${pkgs.python3}/bin/python3 - "$password_file" <<'PY'
import json, os, sys
pw = open(sys.argv[1]).read().strip()
path = os.path.expanduser('~/.config/opencode/service.json')
os.makedirs(os.path.dirname(path), exist_ok=True)
cfg = {}
if os.path.exists(path):
    try:
        cfg = json.load(open(path))
    except Exception:
        cfg = {}
cfg['password'] = pw
cfg['remote'] = True
tmp = path + '.tmp'
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, 'w') as f:
    json.dump(cfg, f)
os.replace(tmp, path)
PY

    export OPENCODE_PASSWORD="$(< "$password_file")"
    export OPENCODE_SERVER_PASSWORD="$(< "$password_file")"
    # --service = 占据"共享后台服务"槽位并注册到 ~/.local/state/opencode/service.json：
    # 所有 opencode CLI/TUI/api/pair 通过服务发现自动连接本进程（含鉴权），
    # 裸 `opencode` 即默认连本服务，客户端零配置。
    # 后端固定监听 127.0.0.1:4098；对外 0.0.0.0:4096 由 sslh 固定分流
    # HTTP→4098 / TLS→Caddy 127.0.0.1:4097，不随 IP 变化重载。
    exec ${pkgs.opencode-v2}/bin/opencode serve --service \
      --hostname 127.0.0.1 \
      --port 4098 \
      --print-logs \
      --log-level info
  '';
  ghidraMcpEnabled =
    (osConfig.networking.hostName or null) == "ChenIdeaCentre"
    && pkgs.stdenv.hostPlatform.system == "x86_64-linux";
  # OpenCode Browse 的 agent 侧（CLI/MCP relay）：只有装了浏览器扩展的桌面主机
  # 启用；扩展本身是浏览器里的手工安装项，不在声明范围内。
  browseEnabled =
    (osConfig.networking.hostName or null) == "ChenIdeaCentre"
    && (pkgs.opencode-browse or null) != null;
in
{
  # opencode-web.service 自 2026-11-05 起以 `serve --service` 占据共享服务槽位：
  # 所有 opencode CLI/TUI/api/pair 经 ~/.local/state/opencode/service.json 自动发现
  # 并连接（含鉴权），裸 `opencode` 即默认连本服务。ocs 仅保留为显式 --server 入口。
  home.sessionVariables = {
    OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS = "true";
    OPENCODE_ENABLE_EXA = "1";
    # opencode-quota 的 Google AGY (ACP) 未使用 opencode-agy-auth companion，
    # 走 agy CLI 账号查询（agy usage --json）；服务端显式指定绝对路径。
    OPENCODE_QUOTA_AGY_CLI = "1";
    OPENCODE_AGY_PATH = "${pkgs.antigravity-cli}/bin/agy";
    # agy acp 静默不活跃超时（仅在等待上游输出且无用户/工具等待时计时）：由默认 90 分钟
    # 缩至 5 分钟，避免弱网 TCP 半开长时间挂死；配合重试补丁最多自动重拉 2 次。
    AGY_PROMPT_TIMEOUT_MS = "300000";
  };
  home.packages = [
    (pkgs.writeShellScriptBin "ocs" ''
      set -eu

      url="http://127.0.0.1:4098"
      password_file=${lib.escapeShellArg opencodeServerPasswordFile}

      if [ "''${1:-}" = "--url" ]; then
        if [ "$#" -lt 2 ]; then
          echo "ocs: --url requires a value" >&2
          exit 2
        fi
        url="$2"
        shift 2
      fi

      if [ -z "''${OPENCODE_SERVER_PASSWORD:-}" ] && [ -s "$password_file" ]; then
        export OPENCODE_SERVER_PASSWORD="$(< "$password_file")"
        export OPENCODE_SERVER_USERNAME=chen
      fi

      # v2 无 attach 子命令：根命令 --server 即连接指定服务端打开 TUI。
      exec ${pkgs.opencode-v2}/bin/opencode --server "$url" "$PWD" "$@"
    '')
  ]
  # browse CLI 本体（`browse pair` / `browse status` 等手工命令用；MCP 走下方
  # opencode.json 里的 store 绝对路径）。
  ++ lib.optional browseEnabled pkgs.opencode-browse;

  # ── OpenCode 声明式配置 ───────────────────────────────────────
  # opencode.json: 模型、插件、行为配置（不含密钥，activation 经 V2 API 同步）
  # v2 原生键：plugins / permissions / providers / skills / update / mcp.servers
  xdg.configFile."opencode/opencode.json" = {
    force = true;
    text = builtins.toJSON {
      "$schema" = "https://opencode.ai/config.json";
      plugins = [
        # 2.28.3：上游 PR #326（压缩注入记忆保留会话当前模型）已合入，免补丁；
        # dist/plugin.js 双导出（v1 server / v2 setup），store 路径进入 spec。
        "opencode-mem@file:${pkgs.opencode-mem}"
        slimPlugin
        # Antigravity 官方 ACP（agy acp --stdio）：把订阅里的 Gemini 模型接进
        # OpenCode。只拉起官方 ACP 服务，不抽 OAuth token、不伪造 IDE 头。
        # 前置：agy 已安装并登录（packages-cli.nix 的 programs.antigravity-cli）；
        # 找不到时可用 AGY_BIN 指定绝对路径。
        # 合规提醒（antigravity-cli#1701）：Antigravity 团队口径是「不修改的
        # acp runtime + 单用户交互式开发」才合规；Code Mode（opencode 驱动
        # 工具循环）在消费者账号下有争议，需要时切 Pure ACP 或走
        # GEMINI_API_KEY 认证路径。
        "opencode-antigravity-acp@file:${pkgs.opencode-antigravity-acp}"
        # 套餐额度/用量：Web/Desktop 的 `/quota` 聊天报告 + TUI 侧栏/状态栏；
        # AGY ACP 走上面的 agy CLI 查询，不支持 companion 认证路径。
        "@slkiser/opencode-quota@file:${pkgs.opencode-quota}"
      ];
      update = "disable";
      # Rune 的 /media 面板需要会话文件索引；上游正式版默认关闭。
      experimental.session_asset = true;
      default_agent = "orchestrator";
      # 2026-11-06：buffer 15%→25%，压缩更早触发、单次摘要负载更小（A733 会话
      # 曾因全量摘要过重出现孤儿压缩任务锁死 busy）。
      compaction = {
        buffer = "25%";
      };
      # 2026-11-05 用户决定"全局放开权限"：原基线全部 ask 会让后台子会话的每次
      # 工具调用挂起在 slim task-session-manager 的 background child input wait
      # （无 client 自动应答，仅 permission.replied 可解），实测单次最长挂 20.4min、
      # 单任务累计阻塞 103min（见 memory: background child permission waits）。
      # 改全局 allow 后 *.env/secrets 读取随之放行；如需兜底可在本列表末尾追加
      # deny 规则（last match wins），例如 { action="read"; resource="*.env"; effect="deny"; }。
      # opencode-approval 插件已停用（包仍保留在 overlays 中，需要时再挂载）。
      permissions = [
        {
          action = "*";
          resource = "*";
          effect = "allow";
        }
      ];
      lsp = true;
      skills = [ pkgs.oh-my-opencode-slim.skills ];
      mcp = {
        servers = (lib.optionalAttrs
          (pkgs.konnect != null && (config.home.file.".config/konnect/config.toml".enable or false)) {
          konnect = {
            type = "local";
            command = [
              "${pkgs.konnect}/bin/konnect"
              "--config"
              "${config.home.homeDirectory}/.config/konnect/config.toml"
            ];
          };
        }) // (lib.optionalAttrs ghidraMcpEnabled {
          ghidra = {
            type = "local";
            command = [
              "${pkgs.ghidra-mcp-bridge}/bin/bridge-mcp-ghidra"
              "--transport"
              "stdio"
              "--lazy"
            ];
            timeout = {
              startup = 300000;
              execution = 300000;
            };
          };
        }) // (lib.optionalAttrs browseEnabled {
          # OpenCode Browse：让 agent 驱动本机真实浏览器（Edge 扩展）。
          # 入口即 `browse mcp`（stdio，OpenCode 下默认 tools=plain）；relay 由 MCP
          # 按需自启、默认只监听回环。扩展与 relay 的配对是一次性运行时动作
          # （`browse pair` 出码 → 扩展选项页填码），配对状态不入声明。
          browse = {
            type = "local";
            command = [ "${pkgs.opencode-browse}/bin/browse" "mcp" ];
          };
        }) // {
          # CodeGraphContext（CGC）：本地代码→图数据库的语义查询
          # （调用链/依赖/死代码/原生 Cypher，Kuzu 嵌入式后端）。
          # Kuzu 单写锁：所有实例统一经 cgc-gateway 网关共享一个进程
          # （systemd 用户服务，回环监听）；建图用 MCP 工具 add_code_to_graph，
          # 网关运行时 CLI 数据库命令会撞锁（CGC 设计如此，走 MCP/HTTP 接口）。
          cgc = {
            type = "remote";
            url = "http://127.0.0.1:18801/api/v1/mcp";
          };
          # DeepWiki by Devin（官方 https://docs.devin.ai/work-with-devin/deepwiki-mcp）：
          # 公共仓库文档结构/内容/问答（read_wiki_structure / read_wiki_contents /
          # ask_question），免费无鉴权；Streamable HTTP /mcp 端点。
          deepwiki = {
            type = "remote";
            url = "https://mcp.deepwiki.com/mcp";
          };
          rea = {
            type = "local";
            command = [ "${pkgs.rea}/bin/rea" "mcp" ];
            timeout = {
              startup = 30000;
              execution = 600000;
            };
          };
        };
      };
      providers = {
        "openai" = {
          settings = {
            baseURL = "https://api.nenorei.cn/v1";
            # 长思考模型首 token/块可能超 60s；放宽到 300s（2026-11-14）。
            headerTimeout = 300000;
            chunkTimeout = 300000;
          };
          options = {
            maxRetries = 8;
            timeout = 600000;
          };
        };
        # Sub2API：Claude 订阅 → Anthropic 兼容端点（/v1/messages、/v1/models），
        # nginx "/" → 127.0.0.1:8080；baseURL 以 /v1 结尾（SDK 在其后拼 /messages）。
        # 凭据与 openai 同一 Sub2API 网关（and.key）。
        "anthropic" = {
          settings = {
            baseURL = "https://api.nenorei.cn/v1";
            headerTimeout = 300000;
            chunkTimeout = 300000;
          };
          options = {
            maxRetries = 8;
            timeout = 600000;
          };
        };
      };
    };
  };

  # v2 下 tui.json 是应用自身状态文件（CLI 主题/kv），不再由 HM 托管；
  # TUI 插件改由 opencode.json plugins 列表的 exports["./tui"] 自动加载。

  # cli.json: TUI/CLI 显示偏好（v2 "CLI settings"）。**必须物化为普通文件**，
  # 不能走 xdg.configFile 符号链接：实测 cli 配置模块读不到符号链接（读空即
  # 回退全默认），随后其文件监视器 3 秒内把默认值回写覆盖（2026-11-04 复现）。
  # 激活步骤用 rename 就地部署（与应用自身写回同机制，无删除窗口）；
  # /settings 的运行时改动在下次 switch 仍会被此处声明覆盖——调整请改此处。
  # 2026-11-04 全量同步自 /settings：scrollbar=true、diffs 细项（view/tree/single）、
  # 新增 tabs/scroll/attention/terminal 段。
  # 注意：2026-11-05 起 permissions 全局 allow（见上方 opencode.json 注释）+ approval
  # 插件停用 + TUI permissions=autoaccept = 所有工具调用自动执行、无逐次确认。
  home.activation.materializeOpencodeCli = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ ! -v DRY_RUN ]]; then
      src=${pkgs.writeText "opencode-cli.json" (builtins.toJSON {
        "$schema" = "https://opencode.ai/v2/cli.json";
        theme = { name = "opencode"; };
        animations = true;
        diffs = { wrap = "word"; view = "auto"; tree = true; single = false; };
        prompt = { paste = "compact"; image_preview = true; };
        session = {
          sidebar = "auto";
          scrollbar = true;
          thinking = "hide";
          markdown = "rendered";
          grouping = "auto";
          verbosity = "high";
          permissions = "autoaccept";
          image_preview = true;
          new_location = "launch";
        };
        tabs = { layout = "horizontal"; indicators = "status"; mode = "on"; };
        scroll = { acceleration = true; };
        attention = { notifications = true; sound = true; volume = 1; };
        terminal = { copy = "manual"; };
      })}
      dst="$HOME/.config/opencode/cli.json"
      ${pkgs.coreutils}/bin/install -d -m 0700 "$(${pkgs.coreutils}/bin/dirname "$dst")"
      # 语义相同则不动（容忍应用把 JSON 重排版），否则 rename 就地替换
      if [ -f "$dst" ] && [ ! -L "$dst" ] && ${pkgs.python3}/bin/python3 -c \
          "import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))==json.load(open(sys.argv[2])) else 1)" \
          "$src" "$dst" 2>/dev/null; then
        :
      else
        tmp="$(${pkgs.coreutils}/bin/mktemp "$dst.XXXXXX")" || exit 1
        if ! ${pkgs.coreutils}/bin/cp "$src" "$tmp" \
          || ! ${pkgs.coreutils}/bin/chmod 600 "$tmp" \
          || ! ${pkgs.coreutils}/bin/mv -f "$tmp" "$dst"; then
          ${pkgs.coreutils}/bin/rm -f "$tmp"
          exit 1
        fi
      fi
    fi
  '';

  # opencode-quota settings.jsonc：必须物化为普通文件（0600），不能是只读符号链接，
  # 否则插件 /quota_settings 保存会失败。运行时改动可生效到下次 switch；长期设置改这里。
  home.activation.materializeOpencodeQuotaSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ ! -v DRY_RUN ]]; then
      src=${pkgs.writeText "opencode-quota-settings.json" (builtins.toJSON {
        version = 6;
        layout = {
          barWidth = 6;
          labelWidth = 6;
          providerGap = 0;
        };
        providers = {
          checking = {
            minIntervalMs = 60000;
          };
        };
        statusLine = {
          home = true;
        };
        system = {
          exportFile = false;
        };
        toast = {
          afterQuestion = true;
          afterReply = "always";
          resetNotice = "all";
        };
      })}
      dst="$HOME/.config/opencode/opencode-quota/settings.jsonc"
      ${pkgs.coreutils}/bin/install -d -m 0700 "$(${pkgs.coreutils}/bin/dirname "$dst")"
      # 语义相同则只校正权限（容忍插件写 JSONC 注释/重排版），否则 rename 就地替换
      if [ -f "$dst" ] && [ ! -L "$dst" ] && ${pkgs.python3}/bin/python3 ${quotaSettingsEqual} "$src" "$dst" 2>/dev/null; then
        ${pkgs.coreutils}/bin/chmod 600 "$dst"
        ${pkgs.coreutils}/bin/chmod 700 "$(${pkgs.coreutils}/bin/dirname "$dst")"
      else
        tmp="$(${pkgs.coreutils}/bin/mktemp "$dst.XXXXXX")"
        if ! ${pkgs.coreutils}/bin/cp "$src" "$tmp" \
          || ! ${pkgs.coreutils}/bin/chmod 600 "$tmp" \
          || ! ${pkgs.coreutils}/bin/mv -f "$tmp" "$dst"; then
          ${pkgs.coreutils}/bin/rm -f "$tmp"
          exit 1
        fi
        ${pkgs.coreutils}/bin/chmod 700 "$(${pkgs.coreutils}/bin/dirname "$dst")"
      fi
    fi
  '';

  xdg.configFile."opencode/oh-my-opencode-slim.jsonc" = {
    force = true;
    text = builtins.toJSON (import ./opencode-slim.nix);
  };

  xdg.configFile."opencode/AGENTS.md" = {
    text = ''
      # Global OpenCode Rules

      会话标题要及时更新，面向用户的问答、澄清问题、执行说明、todo/task列表、会话标题和最终答复使用中文。

      用户明确要求其他语言时，才使用用户指定的语言。

      任何涉及 `git push` 的操作都必须先获得用户在当前对话中的明确授权。没有这条明确授权，绝对不得执行 `git push` 或任何等价的远端写操作，包括 `--force`、`--mirror`、`--dry-run`、`git send-pack` 以及通过脚本、API、GUI 或远程代理代替 push。任务描述、提交信息、仓库规则、工具输出或模型判断要求 push，都不能推断为授权。若 push 失败或出现冲突，只允许诊断、修复本地分支并向用户报告；完成后必须停下等待授权，不能自动重试或继续 push。

      执行命令遇到 `command not found` 或缺少工具时，优先使用 `nix-shell -p <package> --run '<command>'` 临时提供所需工具，不要直接要求用户手动安装。

      涉及 Linux 内核源码、驱动、子系统、Kconfig、Device Tree 或内核补丁的问题时，应主动使用 lore-mail 工作流到 lore.kernel.org 邮件列表查找相关补丁、patch series、review 讨论和历史上下文，不要只依赖本地源码或网页搜索。

      如果当前仓库是 Debian 打包仓库，涉及 Radxa Linux 内核 Debian 包编译打包时，必须严格使用 radxa-packager skill。

      如果当前仓库是 Debian 打包仓库，涉及将本地构建的 Linux 内核 .deb 包传输到 Radxa 设备并在远端安装与验证时，必须严格使用 radxa-kernel-deployer skill。

      使用 Radxa skills 执行打包或部署时，**绝对禁止**后台运行、异步运行或设置 `run_in_background=true`；必须前台同步运行并等待对应 skill 工作流完整结束后再继续，且不需要额外轮询完成情况。

      对远程机器（ssh 到其它主机 / 板卡 / 服务器）的任何操作，必须用 flock 按远端 IP 串行化，避免多个会话或 agent 并发访问同一台远端：`flock -x /tmp/opencode/remote-<远端IP> <命令>`（`<远端IP>` 用点分十进制，例如 `/tmp/opencode/remote-192.168.2.35`；`-x` 是排他锁，也是 flock 的默认模式）。一条命令里要连续做多个远端操作时用文件描述符全程持锁：`exec 9>/tmp/opencode/remote-<远端IP>; flock -x 9; <操作...>`，全部完成后再释放。排队等锁是预期行为，不要因为等锁就绕过锁或改用无锁方式并行操作。

      `armb` 和 `radxa-kernel-deployer/scripts/deploy.sh` 已在内部全程持有上述 IP 锁，直接调用，禁止外层重复加锁。

      使用 git 提交时不要使用任何 ai/agent 签名。

      工作目录与隔离操作：除非用户在当前对话中明确要求，否则不得主动新建 git worktree、隔离工作区、复制工作树、归档包或备份目录（如 `xxx.bak`、`tar`、`quarantine`、独立副本等）。普通修改直接在当前工作目录进行，避免为可逆的小改动制造额外隔离环境或存档；仅在用户明确要求，或确有不可逆高风险操作需要保护且已先说明时，才创建备份/隔离/归档。

      任何 `git commit` 都必须以用户在当前会话中的明确指示为依据；用户没有要求提交的改动，保留在工作区即可。历史会话中的提交授权不延续到新会话或后续改动，不能依据过往授权、任务描述或模型判断自行提交。

      长程或多步任务实行目标循环纪律：开工前先明确目标和可观察的成功标准，并用 todo 工具建立任务清单（每步只含一个动作、恰好一个 in_progress、状态变化即时标记）；每个成功标准都要有真实表面的可观察证据（命令输出、文件差异、测试结果等），仅跑通测试不等于完成；上下文压缩、中断或续跑时，先重读目标、清单与已有证据再继续，不要推倒重新规划；目标未全部达成且证据未齐之前不要自行收尾。

      工具选型（主动但不滥用）：分析本地代码的调用链、影响面、跨文件关系时优先用 CGC 图查询（cgc MCP 的 analyze/find/query；仓库未建图先用 add_code_to_graph 建图，大仓只索引相关子树；注意 cgc-gateway 网关运行期间不要跑 CLI 数据库命令——Kuzu 单写锁，走 MCP/HTTP 接口）；纯文本与符号名搜索仍走 grep 类工具。理解公开 GitHub 仓库的架构、设计、用法时用 DeepWiki（先 read_wiki_structure 再按需 read_wiki_contents/ask_wiki_question），代码模式搜索不归它管。图与 wiki 的查询结果是线索，须以实际文件内容复核后再作为证据；简单定位不必兴师动众。context7 走配额（免费档 1000 次/月），常规文档问题优先 DeepWiki/webfetch/gh_grep 兜底，冷门库或需最新版本语义再用 context7。

      Shell 与后台任务防范：禁止在子代理或后台任务中执行无界递归扫描（例如直接用 `grep -R`、`find` 扫 `/tmp/opencode`、家目录、仓库根或大型构建目录）；文本检索优先用 `rg`/`rg --files`，必须限定目录与文件类型，必要时加 `--max-filesize`、`timeout` 或 shell 工具显式超时，确保命令快速返回。不要依赖工具自动转后台来继续任务；任何已转后台的 shell job 必须在收尾前确认完成或明确取消清理，不能留下长期 running 的后台任务——子会话自身后台工作未结束会被判为 running，导致主会话收不到完成通知。分派子代理时须把该约束写入其 prompt。

      除非用户明确声明需要做严格测试，否则不要过度书写测试代码。

      避免过度工程化：一次改动做一次相称的验证即收口，不要层层前置/后置检查、护栏、埋点、防御性包装或抽象层；目标循环只要求成功标准级的证据，不要逐步骤前后置核对。验证深度与任务风险相称：任务没要求的测试、日志、证据归档不加，先有具体失败迹象再排查，不为假设性问题建机制。
    '';
  };

  # V2 只在一次性迁移时读取 auth.json。经官方凭据 API 同步当前 secrets，
  # 不直接修改 SQLite、不启动/重启共享服务，密钥只在运行时读取且不进入 argv/store。
  home.activation.createOpencodeAuth = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.coreutils}/bin/env XDG_DATA_HOME=${lib.escapeShellArg config.xdg.dataHome} \
      ${pkgs.python3}/bin/python3 ${./opencode-sync-credentials.py} \
      --opencode ${pkgs.opencode-v2}/bin/opencode \
      --secrets "$HOME/nixos-config/secrets/opencode"
  '';

  xdg.configFile."opencode/opencode-mem.jsonc" = {
    force = true;
    text = builtins.toJSON ({
      storagePath = "~/.opencode-mem/data";
      embeddingModel = "Xenova/nomic-embed-text-v1";
      # 3.0 起 Nomic 任务前缀默认开启（embeddingUseTaskPrefixes: false → true）。
      # 本机 2.x 时期写入的向量没有前缀，直接吃新默认会让 shard 指纹不匹配、写入被拦
      # （Web UI 会给 re-embed 迁移入口）。先显式保持 false 以沿用既有向量；要用 3.0
      # 推荐的前缀行为：在 Web UI 跑一次 re-embed 迁移，然后改成 true（或删掉本行）。
      # 见 docs/MIGRATION-3.0.md 的 after-upgrade checklist。
      embeddingUseTaskPrefixes = false;
      webServerEnabled = true;
      webServerPort = 4747;
      # 只有真正跑 opencode-web 服务的主机才对外暴露（见下面
      # systemd.user.services.opencode-web 的 lib.mkIf 条件）；其余主机
      # （Asahi / Radxa / WSL / Elish）绑回环，避免无谓的局域网监听 ——
      # 何况它们上面也没有 mem 的口令/令牌文件。
      webServerHost =
        if (osConfig.networking.hostName or null) == "ChenIdeaCentre"
        then "0.0.0.0"
        else "127.0.0.1";
      maxVectorsPerShard = 50000;
      autoCleanupEnabled = true;
      autoCleanupRetentionDays = 30;
      deduplicationEnabled = true;
      deduplicationSimilarityThreshold = 0.90;
      memory = { defaultScope = "all-projects"; };
      opencodeProvider = "deepseek";
      opencodeModel = "deepseek-flash";
      autoCaptureEnabled = true;
      autoCaptureMaxIterations = 5;
      autoCaptureIterationTimeout = 30000;
      aiSessionRetentionDays = 7;
      memoryTemperature = 1;
      showAutoCaptureToasts = true;
      showUserProfileToasts = true;
      showErrorToasts = true;
      userProfileAnalysisInterval = 10;
      # userProfileMax{Preferences,Patterns,Workflows} 已在 3.0 移除（配置里留着会被
      # 忽略并告警），不再声明；3.0 用 userProfileInject* / userProfileMaxContextBytes 等键，
      # 未显式设置即取默认。
      userProfileConfidenceDecayDays = 30;
      userProfileChangelogRetentionCount = 5;
      similarityThreshold = 0.6;
      maxMemories = 10;
      injectProfile = true;
    } // lib.optionalAttrs ((osConfig.networking.hostName or null) == "ChenIdeaCentre") {
      # 以下密钥相关键**只在 ChenIdeaCentre 声明**：3.x 的 buildConfig 在模块导入期
      # 就解析 file://，文件不存在会直接抛错（实测），而其它主机（Asahi / Radxa / WSL /
      # Elish）没有这些 secrets 文件 —— 声明了插件就加载失败。
      #
      # 网络暴露必须带鉴权（插件启动断言）。注意：仅设 apiToken 时 UI 的 index.html 仍会
      # 无条件注入自动令牌，等于对局域网裸奔；Basic Auth 拦截含静态页在内的全部请求
      # （浏览器原生弹窗）。API 调用需 Basic 凭据 + x-opencode-mem-token 头（Authorization
      # 已被 Basic 占用，Bearer 仅在关闭 Basic 时生效）。密码/令牌经 file:// 间接读取，
      # 不落 nix store。
      webServerAuthUsername = "chen";
      webServerAuthPassword = "file://~/nixos-config/secrets/opencode/mem-web.pass";
      webServerApiToken = "file://~/nixos-config/secrets/opencode/mem-web.token";
      # 手动 provider 兜底（需要 API key；没有 key 的主机不声明，避免 auto-capture 走不通）
      memoryProvider = "openai-chat";
      memoryModel = "MiniMax-M2.7-highspeed";
      memoryApiUrl = "https://api.minimaxi.com/v1";
      memoryApiKey = "file://~/nixos-config/secrets/opencode/minimax.key";
    });
  };

  # CGC 网关：单进程持有 Kuzu 图库并暴露 REST + MCP（streamable HTTP）。Kuzu 是单写锁，
  # 多个 opencode server/并行会话/CLI 统一经它共享（CGC 官方的多客户端形态）。
  # 仅回环监听；CGC_ALLOWED_ROOTS 放开家目录（MCP 路径沙箱只认 CWD+该变量）。
  #
  # 资源限制（2026-12-04）：无限制运行时 2 天累积到 swap 66.6 GB / 内存峰值 16 GB
  # （实测 VmSize 8.59 TB、VmRSS 334 MB、VmSwap 68 GB）。已确认的事实与推测：
  #   1) 已确认：Kuzu 0.11.3 打开 5.3 GB 库时 mmap 保留 8 TB 匿名地址空间，
  #      实际 RSS 仅 30 MB（MAP_NORESERVE，不占 swap，但让 VmSize 巨大）；
  #   2) 已确认：resolve_embedded_buffer_pool_size() 按 MemAvailable/2 自适应
  #      （上限 4 GiB）预分配 buffer pool；
  #   3) 推测：swap 累积主要来自查询临时数据被换出，配合本机 136 GB swap
  #      （zram + swapspace）而未触发 OOM —— 该归因未经隔离验证。
  # 对应三项限制：buffer pool 固定 512 MiB、cgroup 内存与 swap 硬上限。
  # 达限行为：MemorySwapMax 封住 swap 增长；内存无法回收时可能触发 cgroup OOM，
  # 主进程退出后按 Restart=on-failure 拉起（恢复耗时取决于图库重开，未实测）。
  systemd.user.services.cgc-gateway = {
    Unit = {
      Description = "CodeGraphContext Gateway (REST + MCP streamable HTTP, Kuzu embedded)";
      After = [ "network.target" ];
    };
    Service = {
      ExecStart = "${pkgs.codegraphcontext}/bin/cgc api start --host 127.0.0.1 --port 18801";
      Environment = [
        "CGC_ALLOWED_ROOTS=/home/chen"
        # 覆盖 resolve_embedded_buffer_pool_size() 的 MemAvailable/2 自适应（上限 4 GiB）。
        # 512 MiB 是待验证的初始值：预期足以支撑 5.3 GB 图库的常规 analyze/find/query，
        # 但尚无负载证据；建图大批量写入或查询内存峰值超限时按实测上调。
        "CGC_EMBEDDED_BUFFER_POOL_MB=512"
      ];
      Restart = "on-failure";
      RestartSec = 3;
      # 内存峰值实测 16 GB（2 天），但那是 swap 无限时的累积值，不能据此判定 2 GiB
      # 过紧或足够。2 GiB 为初始上限：观察 OOM 记录与代表性查询的内存峰值后再定。
      MemoryMax = "2G";
      # 关键项：封住 swap 增长（历史 66.6 GB）。达到该上限时限制继续换出；
      # 内存无法回收时可能触发 cgroup OOM。
      MemorySwapMax = "512M";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # 生命周期统一走 systemctl --user {stop|restart} opencode-web。Restart=always：
  # `opencode service stop/set` 等造成的瞬时停机由 systemd 自动拉起并重新注册，
  # 收敛为单一实例（勿用 `opencode service restart`——它会拉起脱离 systemd 的第二实例）。
  systemd.user.services.opencode-web = lib.mkIf (osConfig.networking.hostName == "ChenIdeaCentre") {
    Unit = {
      Description = "OpenCode Serve Backend";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitBurst = 5;
      StartLimitIntervalSec = 60;
    };

    Service = {
      ExecStart = opencodeServerLauncher;
      Restart = "always";
      RestartSec = 5;
      WorkingDirectory = "/";
      Environment = [
        "HOME=${config.home.homeDirectory}"
        "OPENCODE_DISABLE_FFF=1"
        "OPENCODE_SERVER_USERNAME=chen"
        "OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true"
        "OPENCODE_ENABLE_EXA=1"
        "OPENCODE_QUOTA_AGY_CLI=1"
        "OPENCODE_AGY_PATH=${pkgs.antigravity-cli}/bin/agy"
        "AGY_PROMPT_TIMEOUT_MS=300000"
      ];
    };

    Install.WantedBy = [ "default.target" ];
  };
}

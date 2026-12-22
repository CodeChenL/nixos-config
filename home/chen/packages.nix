{ config, pkgs, lib, inputs, osConfig ? { }, ... }:

let
  dshPackage = pkgs.llm-agents.dsh;
  dshHome = "${config.home.homeDirectory}/.dsh";
  dshProfile = "web";
  dshReconciler = ./dsh/reconcile.mjs;
  dshSecretsDir = "${config.home.homeDirectory}/nixos-config/secrets/opencode";
  dshModules = "${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules";
  dshAtomicWriteModule = "${dshModules}/@deepseek-ai/dsh-atomic-write/lib/index.js";
  dshYamlModule = "${dshModules}/yaml/dist/index.js";
  # DSH 插件以只读 Nix store 包的形式放进 profile 的 node_modules；reconciler
  # 会把依赖与 bundle 选择写进 profile 的 package.json。包内的
  # dsh.bundle.patch 插入 Host 插件行，dsh.client 清单让浏览器端自动加载。
  dshShellToBackground = pkgs.runCommand "dsh-shell-to-background-0.1.0" { } ''
    mkdir -p "$out"
    cp -r ${./dsh/plugins/shell-to-background}/. "$out/"
  '';
  # 从本次部署的 Web 预设生成 bundle 覆盖层，原包和其他 profile 不变。
  dshSubagentModels = pkgs.runCommand "dsh-subagent-models-0.1.0" { } ''
    modules=${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules
    mkdir -p "$out/node_modules/@deepseek-ai"
    cp -r ${./dsh/plugins/subagent-models}/. "$out/"
    for dep in cordis dsh-tools; do
      ln -s "$modules/@deepseek-ai/$dep" "$out/node_modules/@deepseek-ai/$dep"
    done
    ${pkgs.nodejs}/bin/node "$out/build.mjs" "$modules"
  '';
  dshThemeEva = pkgs.callPackage ./dsh/plugins/theme-eva { inherit dshPackage; };
  dshHistoryLimit = pkgs.callPackage ./dsh/plugins/history-limit { };
  dshRewind = pkgs.callPackage ./dsh/plugins/dsh-rewind { };
  dshAutoContinue = pkgs.callPackage ./dsh/plugins/dsh-auto-continue { };
  dshVideoPreview = pkgs.callPackage ./dsh/plugins/dsh-video-preview { };
  # DSH 0.3 起 settings.yaml 只是旧版的一次性导入格式；当前 profile 的
  # profiles/<profile>/cordis.patch.yml 才是用户配置层。reconciler 会按 id
  # 合并显式管理的 override section，并按 id 插入/更新 MCP 行，保留 Web UI
  # 写入的其它条目。
  dshGptContextWindow = 500000;
  dshPiAiOpenAiModels =
    (builtins.fromJSON (builtins.readFile
      "${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules/@earendil-works/pi-ai/dist/providers/data/openai.json"))."openai-responses";
  dshGptModelOverrides = lib.listToAttrs (
    map
      (id: lib.nameValuePair id { contextWindow = dshGptContextWindow; })
      (lib.unique (
        map (model: model.id)
          (lib.filter (model: lib.hasPrefix "gpt-" model.id)
            (builtins.attrValues dshPiAiOpenAiModels))
      ))
  );

  # DSH 的 MCP 条目，对齐 Codex/OpenCode 当前主机的可用服务：konnect、rea、
  # deepwiki、cgc、ghidra，以及 OpenCode slim 内置的 context7/gh_grep。Codex
  # 的 node_repl 绑定 ChatGPT 桌面内置资源，不迁移。
  # 「插件 → 连接器」只枚举 MCP 管理器的独立服务器行，保留原来的行 id 和工具命名空间。
  dshMcpServer = "@deepseek-ai/dsh-mcp-manager/server";
  dshMcpEntries =
    (lib.optionalAttrs (pkgs.konnect != null && (config.home.file.".config/konnect/config.toml".enable or false)) {
      "nixos-config-mcp-konnect" = {
        name = dshMcpServer;
        config = {
          serverName = "konnect";
          transport = "stdio";
          command = "${pkgs.konnect}/bin/konnect";
          args = [
            "--config"
            "${config.home.homeDirectory}/.config/konnect/config.toml"
          ];
          startupTimeoutMs = 120000;
          toolCallTimeoutMs = 600000;
        };
      };
    })
    // {
      "nixos-config-mcp-rea" = {
        name = dshMcpServer;
        config = {
          serverName = "rea";
          transport = "stdio";
          command = "${pkgs.rea}/bin/rea";
          args = [ "mcp" ];
          startupTimeoutMs = 30000;
          toolCallTimeoutMs = 600000;
        };
      };
      "nixos-config-mcp-deepwiki" = {
        name = dshMcpServer;
        config = {
          serverName = "deepwiki";
          transport = "streamable-http";
          url = "https://mcp.deepwiki.com/mcp";
          startupTimeoutMs = 60000;
          toolCallTimeoutMs = 600000;
        };
      };
      "nixos-config-mcp-cgc" = {
        name = dshMcpServer;
        config = {
          serverName = "cgc";
          transport = "streamable-http";
          url = "http://127.0.0.1:18801/api/v1/mcp";
          startupTimeoutMs = 30000;
          toolCallTimeoutMs = 600000;
        };
      };
      "nixos-config-mcp-context7" = {
        name = dshMcpServer;
        inject = [ "credentials" ];
        config = {
          serverName = "context7";
          transport = "streamable-http";
          url = "https://mcp.context7.com/mcp";
          # 密钥由 reconciler 写入 .credentials.yaml 的 CONTEXT7_API_KEY ref；
          # MCP 管理器在运行时展开模板，密钥不进入 Nix store。
          headers.CONTEXT7_API_KEY = "\${credential:CONTEXT7_API_KEY}";
          startupTimeoutMs = 30000;
          toolCallTimeoutMs = 600000;
        };
      };
      "nixos-config-mcp-gh-grep" = {
        name = dshMcpServer;
        config = {
          serverName = "gh_grep";
          transport = "streamable-http";
          url = "https://mcp.grep.app";
          startupTimeoutMs = 30000;
          toolCallTimeoutMs = 600000;
        };
      };
    }
    // lib.optionalAttrs ghidraMcpEnabled {
      "nixos-config-mcp-ghidra" = {
        name = dshMcpServer;
        config = {
          serverName = "ghidra";
          transport = "stdio";
          command = "${pkgs.ghidra-mcp-bridge}/bin/bridge-mcp-ghidra";
          args = [ "--transport" "stdio" "--lazy" ];
          startupTimeoutMs = 300000;
          toolCallTimeoutMs = 300000;
        };
      };
    };

  # A transient connect timeout should not end the open turn immediately:
  # retry it for roughly half an hour before delegating to auto-continue.
  dshTransientRetryPolicy = {
    mode = "normal";
    maxRetries = 40;
    backoff = {
      initialDelayMs = 1000;
      maxDelayMs = 60000;
      jitterRatio = 0.2;
    };
  };

  dshProfileConfigJson = pkgs.writeText "dsh-profile-config.json" (builtins.toJSON {
    sections = {
      "agent-default-model" = {
        name = "@deepseek-ai/dsh-agent-default-model";
        config = {
          provider = "deepseek-official";
          model = "deepseek-flash";
          reasoningEffort = "max";
        };
      };

      # 子代理树共享同一个并发池：默认 maxActiveSubagents=8、maxDepth=1。
      # 放宽到 24 个并发、4 层嵌套。UI 里的临时修改会在下次 switch 被这里覆盖。
      "subagent" = {
        name = "@deepseek-ai/dsh-subagent";
        config = {
          maxActiveSubagents = 24;
          maxDepth = 4;
        };
      };

      # 会话历史冷读缓存。默认只保留 5 个已解压的会话观察结果；这里放宽到 128，
      # 避免在多个长会话间切换时反复解压 zstd 和重建投影（代价是更多常驻内存）。
      # 覆盖层会整组替换 config，所以这里一并重述 path 与 openAt。
      "session-query-sqlite" = {
        name = "@deepseek-ai/dsh-session-query-sqlite";
        config = {
          path = ":memory:";
          openAt = "never";
          preparedSessionCacheSize = 128;
        };
      };

      "ui-conversation" = {
        name = "@deepseek-ai/dsh-client-ui-conversation";
        config.busyEnter = "steer";
      };

      # 回合因网络/超时失败后自动续跑；开启后同时重新武装被宿主 disarm 的 active goal。
      "auto-continue" = {
        name = "dsh-client-auto-continue";
        config = {
          resumeGoals = true;
        };
      };

      # 从 DSH Web UI 手动调整后同步回 Nix 的偏好。
      "ui-sidebar-documentpreview" = {
        name = "@deepseek-ai/dsh-client-ui-sidebar-documentpreview";
        config.newFilePreview = true;
      };

      "session-log-deepseek" = {
        name = "@deepseek-ai/dsh-session-log-deepseek";
        config.enabled = false;
      };

      "llm-pi-ai" = {
        name = "@deepseek-ai/dsh-llm-pi-ai";
        config.providers = {
          # Sub2API OpenAI passthrough must remain disabled for Responses API compatibility.
          openai = {
            baseURL = "https://api.nenorei.cn/v1";
            apiKeyEnv = "OPENAI_API_KEY";
            retryPolicy = dshTransientRetryPolicy;
            # 所有 GPT 模型统一按 500k 上下文处理（DSH 内置目录多为 272k/400k，
            # 少数为 1.05M；对齐 codex 目录的口径）。modelOverrides 由当前
            # pi-ai 目录动态生成，目录更新时自动跟随，不手写模型列表。
            modelOverrides = dshGptModelOverrides;
          };

          # Kimi For Coding（pi-ai 内置 catalog 路由，端点/模型随 catalog）
          "kimi-coding" = {
            apiKeyEnv = "KIMI_CODING_API_KEY";
            retryPolicy = dshTransientRetryPolicy;
          };

          # Xiaomi Token Plan (CN)
          "xiaomi-token-plan-cn" = {
            apiKeyEnv = "XIAOMI_TOKEN_PLAN_CN_API_KEY";
            retryPolicy = dshTransientRetryPolicy;
          };

          # MiniMax (CN)
          "minimax-cn" = {
            apiKeyEnv = "MINIMAX_CN_API_KEY";
            retryPolicy = dshTransientRetryPolicy;
          };
        };
      };

      "llm-deepseek" = {
        name = "@deepseek-ai/dsh-llm-deepseek-api-key";
        config.retryPolicy = dshTransientRetryPolicy;
      };
    };
    # 只把工具摘要放进系统提示词，完整参数定义由各 agent 按需加载。
    inserts = builtins.mapAttrs (_: entry: entry // {
      config = entry.config // { toolLoading = "on-demand"; };
    }) dshMcpEntries;
    # Web 的实验性插件随 DSH 提供，只管理 bundle 选择，不额外安装依赖。
    builtinBundles = [
      "@deepseek-ai/dsh-client-ui-connectors" # 连接器
      "@deepseek-ai/dsh-experimental-forge-bundle" # 变更请求与工作树
      "@deepseek-ai/dsh-experimental-plugin-market-bundle" # 自定义插件索引
      "@deepseek-ai/dsh-experimental-voice-input-bundle" # 语音输入
      "@deepseek-ai/dsh-read-aloud-bundle" # 语音朗读
    ];
    packages = {
      "@local/shell-to-background" = {
        spec = "link:${dshShellToBackground}";
        bundle = true;
      };
      "@local/subagent-models" = {
        spec = "link:${dshSubagentModels}";
        bundle = true;
      };
      "dsh-theme-eva" = {
        spec = "link:${dshThemeEva}";
        bundle = true;
      };
      "@local/history-limit" = {
        spec = "link:${dshHistoryLimit}";
        bundle = true;
      };
      "dsh-rewind-plugin" = {
        spec = "link:${dshRewind}";
        bundle = true;
      };
      "dsh-client-auto-continue" = {
        spec = "link:${dshAutoContinue}";
        bundle = true;
      };
      "@orderg-x/dsh-video-preview" = {
        spec = "link:${dshVideoPreview}";
        bundle = true;
      };
    };
  });

  # Keep only packages that can actually be instantiated on the current
  # system.  `meta.platforms`（正规途径）先剔除一批；但它**不代表传递依赖的
  # 平台支持**，例如 wimlib 自称 platforms.unix，依赖的 ntfs-3g 却只有
  # x86_64 → aarch64 上求值期就抛 "Unsupported system"。所以还需要
  # tryEval 兜底（symlinkJoin 类 overlay 会丢掉 platforms meta，更必须靠它）。
  #
  # tryEval 的代价：失败时 Nix 只给出 false、**不带错误详情**，所以无法区分
  # "平台不支持" 与"真实错误"（overlay 写坏 / assert 失败 / insecure 包未许可）。
  # 这里不再静默吞掉：按 meta 是否支持分两类 trace 记录，被跳过的包名会出现在
  # 求值日志里。真实错误里最常见的一类（insecure 包未许可）已改成显式的
  # 主机条件（见 ventoyEnabled），不必再靠 tryEval 掩盖。
  supportedOnCurrentSystem = p:
    let
      metaOk = lib.meta.availableOn pkgs.stdenv.hostPlatform p;
      r = builtins.tryEval p.drvPath;
      # 用 toString 而不是字符串插值：个别 overlay 产物的 pname 是布尔值
      # （插值会直接抛 "cannot coerce a Boolean to a string"）。
      label =
        if (p ? pname) && (p.pname or null) != null then builtins.toString p.pname
        else if (p ? name) && (p.name or null) != null then builtins.toString p.name
        else "<unknown>";
    in
      if r.success then true
      else if metaOk then
        builtins.trace "packages.nix: 求值失败被跳过（meta 说支持当前平台，多为依赖的平台限制）：${label}" false
      else
        builtins.trace "packages.nix: 跳过当前平台不支持的包：${label}" false;

  # ventoy 在 nixpkgs 里被标记为 insecure（已知漏洞），要用必须由系统配置
  # 显式许可 permittedInsecurePackages。许可它的只有部分主机（ChenIdeaCentre /
  # ChenRadxaOrionO6N）；其它主机（Elish / Asahi / WSL / Aliyun）没许可，
  # 求值会直接失败 —— 以前被包过滤的 tryEval 静默吞掉了。
  ventoyEnabled =
    lib.any (lib.hasPrefix "ventoy-") (osConfig.nixpkgs.config.permittedInsecurePackages or [ ]);

  ghidraMcpEnabled =
    (osConfig.networking.hostName or null) == "ChenIdeaCentre"
    && pkgs.stdenv.hostPlatform.system == "x86_64-linux";

  # nixpkgs marks qq as aarch64-capable, but this override pins an amd64-only
  # deb download; reflect the real support so ARM hosts filter it out.
  # 腾讯已从 CDN 下架 3.2.29+ 的全部 Linux deb（原 URL 404，新目录 403），
  # 改用 Wayback Machine 的官方存档（同 nixpkgs wechat 的做法）：
  # https://web.archive.org/web/<timestamp>if_/<原URL>（if_ 避免存档站插入工具栏）。
  # 存档清单里最新可用的是 3.2.28（2026-04-29）；3.2.27 的快照抓取时已 404。
  linuxqq = pkgs.master.qq.overrideAttrs (old: {
    version = "3.2.28-2026-04-29";
    src = pkgs.fetchurl {
      url = "https://web.archive.org/web/20260518050040if_/https://dldir1v6.qq.com/qqfile/qq/QQNT/Linux/QQ_3.2.28_260429_amd64_01.deb";
      hash = "sha256-aOeddKzcDFpw76jqHYtkELUaIZBoQ3dNOC8y4OOh8Nc=";
    };
    meta = (old.meta or { }) // {
      platforms = [ "x86_64-linux" ];
    };
  });

  # Edge 的 VA-API 硬件解码：Chromium 默认不在 NVIDIA GPU 上启用 VA-API，
  # 需显式打开 kVaapiOnNvidiaGPUs，否则 edge://gpu 的
  # "Video Acceleration Information → Decoding" 为空、Video Decode 为
  # "Software only. Hardware acceleration disabled"。
  # 实测（NVIDIA RTX 5060 Ti，renderD129）：打开后 GPU 进程才会 dlopen
  # nvidia_drv_video.so，Decoding 列出 h264/vp8/vp9/hevc/av1 硬件 profile，
  # Video Decode 变为 "Hardware accelerated"。
  # 编码仍为空：NVIDIA 的 VA-API 驱动只暴露 NVDEC 解码，NVENC 编码不走 VA 路径。
  # 用 nixpkgs microsoft-edge 包的官方 commandLineArgs 参数传入（其 wrapper
  # 以 --add-flags 追加），非 hack。commandLineArgs 是包的函数参数而非
  # derivation attr，只能经包级 override 传递。
  edge = pkgs.microsoft-edge.override { commandLineArgs = "--enable-features=VaapiOnNvidiaGPUs"; };
in

{
  imports = [
    ./packages-cli.nix
    ./codex
    inputs.hex.homeManagerModules.hex
  ];

  # ── HEX 本地语音听写（桌面主机：ChenIdeaCentre / ChenXiaomiElish）──
  # 只声明启动与模型安装；热键/模型/语言不在此钉死，
  # 保留 Hex 窗口内改的值（模块只覆盖显式声明的键）。
  # hex-model 服务等 network-online 后自动下载转写模型，switch 不等下载。
  programs.hex = {
    enable = true;
    autostart = true;
    installModel = true;
  };

  # ── ChatGPT 桌面（nixpkgs master 官方打包，2026-12-06 起）──────────────
  # 替代原社区版 codex-desktop-api-key（同一份官方 ChatGPT deb 的二次打包：
  # 51 个特性开关 + DreamSkin 主题 + computer-use UI + Ultra UI 补丁）。
  # 桌面包和应用资源路径由 codex/default.nix 统一管理。

  # DSH Web 目前只给桌面主机 ChenIdeaCentre 暴露；Elish 虽然共用 packages.nix，
  # 但不应继承桌面机的 0.0.0.0 监听地址和 trusted-host 列表。
  # 默认不随 default.target 启动，需要时手动 `systemctl --user start dsh-web`。
  systemd.user.services.dsh-web = lib.mkIf ((osConfig.networking.hostName or null) == "ChenIdeaCentre") {
    Unit = {
      Description = "DeepSeek Harness Web";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitBurst = 5;
      StartLimitIntervalSec = 60;
    };

    Service = {
      # overlay 放开上游的通配监听限制；WireGuard / 局域网入口显式列入 Host 栅栏。
      # 远程推荐入口：http://10.0.33.3:3080/ ，局域网可用
      # http://chenideacentre.local:3080/ 或当前 LAN IP。
      ExecStart = "${dshPackage}/bin/dsh web --host 0.0.0.0 --port 3080 --no-open --public-url http://10.0.33.3:3080/ --trusted-host 10.0.33.3 192.168.2.237 192.168.31.63 chenideacentre.local chenideacentre";
      WorkingDirectory = config.home.homeDirectory;
      Restart = "always";
      RestartSec = 5;
      TimeoutStartSec = 30;
      TimeoutStopSec = 10;
      KillMode = "control-group";
      Environment = [
        "HOME=${config.home.homeDirectory}"
        "DSH_HOME=${dshHome}"
      ];
    };
  };

  home.activation.dshConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    ${pkgs.nodejs}/bin/node ${lib.escapeShellArgs [
      "${dshReconciler}"
      "--dsh-home" dshHome
      "--profile" dshProfile
      "--config-json" dshProfileConfigJson
      "--secrets-dir" dshSecretsDir
      "--app-boot-module" "${dshModules}/@deepseek-ai/dsh-app-boot/lib/index.js"
      "--atomic-write-module" dshAtomicWriteModule
      "--yaml-module" dshYamlModule
    ]}
  '';

  # DSH 的 standard preset 默认挂载 agent-instructions，会自动读取
  # $DSH_HOME/AGENTS.md（以及共享的 ~/.agents/AGENTS.md 和项目级文件）。
  home.file.".dsh/AGENTS.md" = {
    force = true;
    source = ./dsh/AGENTS.md;
  };

  # 本机 Web profile 的插件包入口。目录由 Home Manager 链到 Nix store；
  # 是否启用由上面的 package.json 依赖与 bundle 选择决定。
  home.file.".dsh/profiles/${dshProfile}/node_modules/@local/shell-to-background".source =
    dshShellToBackground;
  home.file.".dsh/profiles/${dshProfile}/node_modules/@local/subagent-models".source =
    dshSubagentModels;
  home.file.".dsh/profiles/${dshProfile}/node_modules/dsh-theme-eva".source =
    dshThemeEva;
  home.file.".dsh/profiles/${dshProfile}/node_modules/@local/history-limit".source =
    dshHistoryLimit;
  home.file.".dsh/profiles/${dshProfile}/node_modules/dsh-rewind-plugin".source =
    dshRewind;
  home.file.".dsh/profiles/${dshProfile}/node_modules/dsh-client-auto-continue".source =
    dshAutoContinue;
  home.file.".dsh/profiles/${dshProfile}/node_modules/@orderg-x/dsh-video-preview".source =
    dshVideoPreview;

  home.packages = lib.filter supportedOnCurrentSystem (with pkgs; [
    # armb —— ChenAsahiLinux（asahi，aarch64 8核）远程构建包装器：
    # rsync 增量同步当前源码树 + 远端执行构建命令 + 产物回传。
    (writeShellScriptBin "armb" ''
      set -euo pipefail
      REMOTE=chen@192.168.2.35
      DEST="armbuilds/$(basename "$PWD")"
      SSH="ssh -o ControlMaster=auto -o ControlPath=/tmp/ssh-%r@%h:%p -o ControlPersist=300 -o BatchMode=yes"

      sync() { $SSH "$REMOTE" "mkdir -p $DEST"; rsync -az --exclude='.git/' -e "$SSH" "$PWD/" "$REMOTE:$DEST/"; }

      case "''${1:-}" in
        ""|-h|--help)
          echo '用法: armb <命令...> | sync | shell | pull <远端路径...>'
          echo '  armb make -j8 modules   同步并远端构建'
          echo '  armb pull vmlinux        回传产物'
          exit 2 ;;
        sync) sync ;;
        shell) sync; exec $SSH -t "$REMOTE" "cd $DEST && exec bash -l" ;;
        pull) shift; [ $# -gt 0 ] || { echo "armb pull: 缺少远端路径" >&2; exit 2; }
              rsync -av -e "$SSH" "$REMOTE:$DEST/$1" . ;;
        *) sync; exec $SSH "$REMOTE" "cd $DEST && $*" ;;
      esac
    '')
    # ── 浏览器 ────────────────────────────────────────────────
    firefox
    google-chrome
    chromium
    edge

    # ── 下载 ───────────────────────────────────────────────────
    freedownloadmanager

    # ── 通讯 ─────────────────────────────────────────────────
    # dingtalk（NUR xddxdd）依赖 openssl_1_1，26.11 已移除该属性 → 求值失败并被
    # supportedOnCurrentSystem 过滤掉（本机实际已不再安装）。显式注释掉，避免继续
    # 依赖 tryEval 静默丢包；修好 overlay（改用 openssl 3）后可恢复。
    # pkgs.nur.repos.xddxdd.dingtalk
    feishu
    telegram-desktop
    linuxqq
    unstable.wechat                 # 微信
    element-desktop
    thunderbird

    # ── 办公 ──────────────────────────────────────────────────
    # 26.11 起 libreoffice-fresh 已弃用（会打印 evaluation warning）；libreoffice 与它
    # 是同一个 derivation（drvPath 相同，26.8.3.1），换成 libreoffice 行为不变。
    libreoffice
    wpsoffice-cn

    # ── 媒体 ──────────────────────────────────────────────────
    obs-studio
    gimp
    darktable
    rawtherapee
    haruna
    mediainfo
    ffmpeg-full
    mpv
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-good

    # ── 游戏 ──────────────────────────────────────────────────
    # Steam 在系统级配置 (programs.steam)
    # proton-ge-bin 通过 Steam 的 Proton 管理或 ProtonUp-Qt 安装
    moonlight-qt
    mangohud
    protonup-qt
    wineWow64Packages.stable
    winetricks
    dxvk

    # ── 3D 打印 / CAD ─────────────────────────────────────────────
    orca-slicer
    freecad
    librecad

    # ── 远程桌面 ──────────────────────────────────────────────
    remmina
    freerdp
    scrcpy
    putty

    # ── 代理 / VPN（桌面专用）──────────────────────────────────
    clash-verge-rev

    # ── 网络工具（桌面专用）──────────────────────────────────────
    aircrack-ng
    wakeonlan

    # ── 系统监控（桌面专用）──────────────────────────────────────
    s-tui
    i7z
    linuxPackages_latest.cpupower
    intel-gpu-tools

    # ── 文件工具（桌面专用）──────────────────────────────────────
    meld
    grsync

    # ── 磁盘 / 文件系统 ───────────────────────────────────────────
    hdparm
    gptfdisk
    dosfstools
    e2fsprogs
    exfatprogs
    squashfsTools
    testdisk
    foremost
    cdrtools
    wimlib
    mtools
    multipath-tools
    read-edid

    # ── 硬件工具 ─────────────────────────────────────────────────
    lshw
    evtest
    v4l-utils
    picocom
    minicom

    # ── 多媒体 CLI ────────────────────────────────────────────
    asciinema
    optipng
    gnuplot

    # ── 其他 CLI（桌面专用）──────────────────────────────────────
    efibootmgr
    kdotool
    libnotify
    yq
    jq
    pandoc

    # ── AI / LLM ─────────────────────────────────────────────────
    ollama
    # 桌面 GUI 客户端（bin/opencode-desktop）：只给有桌面的主机 —— 本文件被
    # ChenIdeaCentre 与 ChenXiaomiElish（平板）import，共享的 packages-cli.nix
    # 还被无头构建机（Asahi / Radxa / WSL）import，GUI 运行时不该拖进去。
    unstable.opencode-desktop
    # reclaude 在 packages-cli.nix（AI CLI 区）声明 —— 本文件 import 了它，
    # 不要重复列。
  ] ++ lib.optionals ventoyEnabled [
    # ventoy 是 insecure 包（见上面 ventoyEnabled）：没许可的主机不能装。
    ventoy
  ] ++ pkgs.lib.optionals (!(osConfig.services.linyaps.enable or false)) [
    # 容器化应用运行环境
    linyaps
  ] ++ pkgs.lib.optionals (pkgs.stdenv.hostPlatform.system == "x86_64-linux") [
    # llama.cpp with OpenVINO, CUDA, Vulkan, OpenCL, BLAS support;
    # heavy native build chain, desktop-only host packages.
    # llama-cpp-full
    # Bambu Studio and RustDesk are desktop-only host packages.
    bambu-studio
    rustdesk
  ] ++ lib.optionals ghidraMcpEnabled [
    pkgs.ghidra-with-mcp
  ]);
}

{
  config,
  lib,
  osConfig ? { },
  pkgs,
  ...
}:

let
  hostName = osConfig.networking.hostName or null;
  # 仅桌面主机（ChenIdeaCentre / ChenXiaomiElish）安装 Antigravity App（antigravity-hub），
  # 其余无头/WSL 主机只使用 CLI，不开启 GUI 专用开关也不写入 ~/.config/Antigravity。
  guiEnabled = builtins.elem hostName [
    "ChenIdeaCentre"
    "ChenXiaomiElish"
  ];
  ghidraMcpEnabled =
    hostName == "ChenIdeaCentre"
    && pkgs.stdenv.hostPlatform.system == "x86_64-linux";
  konnectMcpEnabled =
    pkgs.konnect != null
    && (config.home.file.".config/konnect/config.toml".enable or false);

  # 与 OpenCode / DSH 对齐当前主机可用的通用 MCP 集合；Antigravity 默认对所有
  # MCP 工具启用按需懒加载（写入 <app-data-dir>/mcp/<server>/），不撑爆上下文。
  mcpServers =
    lib.optionalAttrs konnectMcpEnabled {
      konnect = {
        command = "${pkgs.konnect}/bin/konnect";
        args = [
          "--config"
          "${config.home.homeDirectory}/.config/konnect/config.toml"
        ];
        timeoutSeconds = 600;
      };
    }
    // lib.optionalAttrs ghidraMcpEnabled {
      ghidra = {
        command = "${pkgs.ghidra-mcp-bridge}/bin/bridge-mcp-ghidra";
        args = [
          "--transport"
          "stdio"
          "--lazy"
        ];
        timeoutSeconds = 300;
      };
    }
    // {
      rea = {
        command = "${pkgs.rea}/bin/rea";
        args = [ "mcp" ];
        timeoutSeconds = 600;
      };
      # CGC 网关由 opencode.nix（经 base.nix 导入）以回环常驻服务提供，
      # 多个客户端共享 Kuzu 单写锁，不直接走 CLI 数据库命令。
      cgc = {
        serverUrl = "http://127.0.0.1:18801/api/v1/mcp";
        timeoutSeconds = 600;
      };
      deepwiki = {
        serverUrl = "https://mcp.deepwiki.com/mcp";
        timeoutSeconds = 600;
      };
      gh_grep = {
        serverUrl = "https://mcp.grep.app";
        timeoutSeconds = 600;
      };
    };

  # Antigravity App / CLI 共享的 ~/.gemini/config/config.json（userSettings）。
  # 运行时由 reconcile.py 就地合并，保留 sidecars、plugins、各主机生成的
  # remoteControlHostname 以及迁移标记等运行期状态。
  userSettings = {
    # 权限预设：Turbo（自动执行命令、关闭终端沙箱、允许访问工作区外文件）
    permissionPreset = "AGENT_PERMISSION_PRESET_TURBO";
    autoExecutionPolicy = "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER";
    enableTerminalSandbox = false;
    nonWorkspaceFileAccessPolicy = "AGENT_SETTING_POLICY_ALLOW";
    # GUI 将默认组合（当前 Neon High / Helium High）保存为双 UNSPECIFIED，跟随上游默认。
    orchestratorModel = "MODEL_UNSPECIFIED";
    orchestratorExecutorModel = "MODEL_UNSPECIFIED";
    useAiCredits = true;
    # 交互、外观与通知
    queuedMessageDeliveryStrategy = "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION";
    contextUsageIndicatorEnabled = true;
    verboseConversationSteps = true;
    themeMode = "THEME_MODE_INHERIT";
    contrast = "CONTRAST_LEVEL_DEFAULT";
    conversationWidth = "CONVERSATION_WIDTH_DEFAULT";
    fontSize = 16;
    enableSoundsForSpecialEvents = true;
    voiceName = "Tari";
  } // lib.optionalAttrs guiEnabled {
    remoteControlEnabled = true;
  };

  # Electron 桌面壳偏好（~/.config/Antigravity/app_storage.json）：仅合并下列键，
  # 保留登录账号、侧栏布局、项目排序等运行期状态。
  appStorage = {
    onboardingPersonaId = "engineering";
    keepComputerAwake = "true";
    runInBackground = "true";
    "jetski.contrast" = "1";
    "jetski.fontSize" = "16";
    contextUsageIndicatorEnabled = "true";
  };

  # Antigravity 插件启用状态（合并写入 ~/.gemini/config/config.json 的 plugins 映射，
  # 保留用户在 CLI/UI 手工安装的其它插件）。
  managedPlugins =
    {
      agy-fast = {
        enabled = true;
      };
    }
    // lib.optionalAttrs guiEnabled {
      agy-powertools = {
        enabled = true;
      };
    };

  # Nix 声明式管理插件版本，关闭 agy-fast 后台自更新避免只读 store 报错或向会话注入升级提示；
  # 写入真实 0600 文件（agy-fast 使用 O_NOFOLLOW 拒绝 symlink）。
  agyFastConfig = {
    autoUpdate = "off";
    # 保留 SessionStart 快照和 Worker CLI，不向项目写 GEMINI.md 或 .git/info/exclude。
    swarmRules = false;
  };

  # 保留面板偏好；外部子代理需同时对包设置 enableExternalSubagents = true，
  # 仅切换面板开关无法向只读插件目录添加 MCP、hook 和 skill。
  agyPowertoolsSettings = {
    autoInstallUpdates = false;
  };

  reconcileSpec = pkgs.writeText "antigravity-reconcile-spec.json" (
    builtins.toJSON (
      {
        inherit userSettings mcpServers agyFastConfig;
        plugins = managedPlugins;
        agyFastConfigPath = "${config.home.homeDirectory}/.gemini/cache/agy-fast/config.json";
        # Context7 密钥只在激活期从 ~/nixos-config/secrets/opencode/context7.key
        # 读取并写入 0600 的 mcp_config.json，不进入 Nix store；密钥撤下时仅清理原托管项。
        context7 = {
          serverUrl = "https://mcp.context7.com/mcp";
          timeoutSeconds = 600;
          secretFile = "${config.home.homeDirectory}/nixos-config/secrets/opencode/context7.key";
        };
      }
      // lib.optionalAttrs guiEnabled {
        appStoragePath = "${config.xdg.configHome}/Antigravity/app_storage.json";
        inherit appStorage;
        agyPowertoolsSettingsPath = "${config.home.homeDirectory}/.gemini/antigravity/plugin_data/agy-powertools/settings.json";
        inherit agyPowertoolsSettings;
      }
    )
  );
in
{
  # Antigravity CLI（Google 的 Go TUI agent 客户端，命令名 agy）。
  # 走 HM 声明式模块；包复用 nixpkgs-unstable 构建逻辑并在 overlay 中追新至 1.6.5。
  # context.AGENTS 写入 ~/.gemini/AGENTS.md，Antigravity CLI 与 App 均会自动加载
  # 为全局常驻规则（skills 已通过 base.nix 的 ~/.agents/skills 自动共享）。
  # mcp_config.json 改由下方 activation 合并管理，以便运行时安全注入 context7 密钥
  # 并保留用户在 UI 或 `agy mcp` 中手工添加的条目。
  programs.antigravity-cli = {
    enable = true;
    package = pkgs.antigravity-cli;
    context.AGENTS = ./antigravity/AGENTS.md;
  };

  # 暴露 agy-fast 与 agy-fast-mcp 命令（供 Swarm Worker CLI 与 doctor/status 使用）。
  home.packages = [ pkgs.agy-fast ];

  # 声明式挂载 Antigravity 插件到 ~/.gemini/config/plugins/<name>：
  #   - agy-fast：CLI 与 App 通用（全 5 台启用 antigravity-cli 的主机）
  #   - agy-powertools：仅桌面主机（依赖 Antigravity 2.0 App 与本地回环 CDP）
  home.file =
    {
      ".gemini/config/plugins/agy-fast".source = pkgs.agy-fast.pluginDir;
    }
    // lib.optionalAttrs guiEnabled {
      ".gemini/config/plugins/agy-powertools".source = pkgs.agy-powertools.pluginDir;
    };

  home.activation.reconcileAntigravityConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    if [[ ! -v DRY_RUN ]]; then
      run ${pkgs.python3}/bin/python3 ${./antigravity/reconcile.py} \
        --gemini-config-dir ${lib.escapeShellArg "${config.home.homeDirectory}/.gemini/config"} \
        --spec ${reconcileSpec}
    fi
  '';
}

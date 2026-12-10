# Codex config.toml rendering (everything except OMO-specific sections).
#
# Renders the full config.toml template: provider declarations (rendered
# from attributed data), profiles, feature/history/desktop/memories
# sections, openai-bundled plugin sections, node_repl MCP, and injectable
# `${omoSection}` / `${ponytailSection}` sections (empty when their switches
# are disabled).
#
# Inputs:
#   catalogs        — store paths from catalog.nix
#   omoSection      — OMO TOML section string (may be empty)
#   ponytailSection — Ponytail TOML section string (may be empty)
#   codex*          — Codex Desktop resource paths (from default.nix)
# Output: { codexConfigTemplate, profileFiles }

{ lib, pkgs, config, catalogs, omoSection, ponytailSection, codexDesktopResources, codexBundledMarketplace, codexNodeRepl, codexNodeReplModules, codexBrowserService, codexAppVersion }:

let
  secretDirectory = "${config.home.homeDirectory}/nixos-config/secrets/opencode";
  providerAuth = secretName: {
    command = "/run/current-system/sw/bin/cat";
    args = [ "${secretDirectory}/${secretName}" ];
    timeout_ms = 5000;
    refresh_interval_ms = 300000;
  };
  providers = {
    ChenIdeaCentre = {
      name = "ChenIdeaCentre";
      base_url = "https://api.nenorei.cn/v1";
      wire_api = "responses";
      auth = providerAuth "and.key";
      http_headers = { "x-openai-actor-authorization" = "local-image-extension"; };
    };
    deepseek = { name = "DeepSeek"; base_url = "https://api.deepseek.com"; wire_api = "responses"; auth = providerAuth "deepseek.key"; };
    xiaomi = { name = "Xiaomi MiMo Token Plan (China)"; base_url = "https://token-plan-cn.xiaomimimo.com/v1"; wire_api = "responses"; auth = providerAuth "xiaomi.key"; };
    minimax = { name = "MiniMax"; base_url = "https://api.minimaxi.com/v1"; wire_api = "responses"; auth = providerAuth "minimax.key"; };
  };
  toml = pkgs.formats.toml { };
  profiles = {
    "openai-proxy" = { model_provider = "ChenIdeaCentre"; model_reasoning_effort = "max"; model_catalog_json = catalogs.proxy; };
    deepseek = { model_provider = "deepseek"; model = "deepseek-flash"; model_reasoning_effort = "high"; model_catalog_json = catalogs.deepseek; };
    xiaomi = { model_provider = "xiaomi"; model = "mimo-v2.6-pro"; model_reasoning_effort = "high"; model_catalog_json = catalogs.xiaomi; };
    minimax = { model_provider = "minimax"; model = "MiniMax-M3"; model_reasoning_effort = "high"; model_catalog_json = catalogs.minimax; };
  };
  profileFiles = lib.mapAttrs' (name: profile: lib.nameValuePair ".codex/${name}.config.toml" {
    force = true;
    source = toml.generate "codex-${name}-profile.toml" profile;
  }) profiles;

  staticConfig = {
    model_provider = "ChenIdeaCentre";
    # 不写 model / review_model：codex 会从生效目录里按 priority 升序取第一个
    # visibility = "list" 的模型作为默认（当前是官方目录排第一的 gpt-6.2-sol），
    # review_model 缺省回退到当前生效模型。默认模型因此随 codex 官方目录自动更新，
    # 本仓库不再手写模型名。
    model_catalog_json = catalogs.proxy;
    # 不再静态覆盖 model_context_window / model_supports_reasoning_summaries：
    # GPT 条目现在来自 Codex 官方目录（见 catalog.nix 的 codexBundledModels），
    # 让官方参数生效。
    model_reasoning_effort = "xhigh";
    personality = "pragmatic";
    # 已移除三个 codex 0.174.0 不认识的键（`codex doctor` 会报 "ignoring N
    # unrecognized configuration settings"）：
    #   disable_response_storage        — 响应存储由 codex 固定为 store = false，无需配置
    #   network_access                  — 顶层无效；网络开关是下面的 sandbox_workspace_write.network_access
    #   windows_wsl_setup_acknowledged  — Windows/WSL 专用，Linux 上无意义
    cli_auth_credentials_store = "file";
    sandbox_mode = "danger-full-access";
    web_search = "live";
    model_verbosity = "high";
    model_reasoning_summary = "detailed";
    model_providers = providers;

    sandbox_workspace_write = { network_access = true; };
    features = {
      # 不写 `multi_agent`：该键已弃用，codex 启动时会打印弃用警告。它对应的 Collab
      # 特性默认即为 true，而目录里声明 multi_agent_version = "v2" 的模型本来就走 V2
      # 运行时，所以删掉它不改变行为。
      plugin_hooks = true;
      goals = true;
      js_repl = false;
      memories = true;
      plugins = true;
      enable_mcp_apps = true;
      remote_compaction_v2 = false;
      multi_agent_v2 = { max_concurrent_threads_per_session = 16; };
    };
    history = { persistence = "none"; };
    desktop = {
      followUpQueueMode = "steer";
      localeOverride = "zh-CN";
      preventSleepWhileRunning = true;
      autoArchiveAfterDays = 30;
      "default-workspace-full-view" = true;
      "show-context-window-usage" = true;
      "enabled-reasoning-efforts" = [ "low" "medium" "high" "xhigh" "ultra" "max" "none" ];
      "browser-show-full-url" = true;
      "external-agent-import-sync-enabled" = true;
      "notifications-turn-mode" = "always";
      "toys-confetti-enabled" = true;
      "avatar-overlay-mascot-width-px" = 80;
      selected-avatar-id = "dewey";
      "open-link-in-target-preference" = "external-browser";
      "open-local-url-in-target-preference" = "external-browser";
      "git-pull-request-merge-method" = "merge";
      reviewDelivery = "detached";
      usePointerCursors = true;
      codeFontSize = 20;
      sansFontSize = 16;
      pagesFontSize = 16;
      appearanceTheme = "light";
      appearanceDiffMarkerStyle = "symbols";
      appearanceLightChromeTheme = {
        accent = "#339cff";
        accentSource = "chatgpt";
        contrast = 45;
        fonts.ui = ''"Ubuntu Mono"'';
        ink = "#1a1c1f";
        opaqueWindows = false;
        semanticColors = {
          diffAdded = "#00a240";
          diffRemoved = "#ba2623";
          skill = "#924ff7";
        };
        surface = "#ffffff";
      };
    };
    memories = {
      generate_memories = true;
      use_memories = true;
    };

    marketplaces."openai-bundled" = {
      source_type = "local";
      source = codexBundledMarketplace;
    };
    plugins."codex-app-tools@openai-bundled" = { enabled = true; };
    plugins."browser@openai-bundled" = { enabled = true; };
    plugins."visualize@openai-bundled" = { enabled = true; };

    mcp_servers.node_repl = {
      args = [ ];
      command = codexNodeRepl;
      startup_timeout_sec = 120;
      env = {
        NODE_REPL_NATIVE_PIPE_CONNECT_TIMEOUT_MS = "1000";
        NODE_REPL_NODE_MODULE_DIRS = codexNodeReplModules;
        NODE_REPL_NODE_PATH = "${codexDesktopResources}/cua_node/bin/node";
        NODE_REPL_TRUSTED_CODE_PATHS = "${config.home.homeDirectory}/.codex:${codexNodeReplModules}";
        CODEX_HOME = "${config.home.homeDirectory}/.codex";
        BROWSER_USE_AVAILABLE_BACKENDS = "chrome,iab";
        BROWSER_USE_TINYSKY_ENABLED = "0";
        NODE_REPL_INSTRUCTIONS_USE_CASE_BROWSER = "Control the in-app browser in conjunction with the Browser Plugin.";
        NODE_REPL_INSTRUCTIONS_USE_CASE_CHROME = "Control the Chrome browser in conjunction with the Chrome Plugin. Prefer this method of controlling Chrome over alternatives (such as Computer Use) unless the user explicitly mentions an alternative.";
        BROWSER_USE_CODEX_APP_BUILD_FLAVOR = "prod";
        BROWSER_USE_CODEX_APP_VERSION = codexAppVersion;
        NODE_REPL_TRUSTED_SERVICES = "{\"browser\":\"${codexBrowserService}\",\"sky\":\"@oai/sky/service\"}";
        CODEX_CLI_PATH = "${pkgs.master.codex}/bin/codex";
      };
    };
    mcp_servers.konnect = {
      args = [ "--config" "${config.home.homeDirectory}/.config/konnect/config.toml" ];
      command = "${pkgs.konnect}/bin/konnect";
      startup_timeout_sec = 120;
      env = { RUST_LOG = "info"; };
    };
    mcp_servers.rea = {
      command = "${pkgs.rea}/bin/rea";
      args = [ "mcp" ];
      startup_timeout_sec = 30;
      tool_timeout_sec = 600;
    };
    # DeepWiki by Devin（官方 https://docs.devin.ai/work-with-devin/deepwiki-mcp）：
    # 公共仓库文档结构/内容/问答（read_wiki_structure / read_wiki_contents /
    # ask_question），免费无鉴权；Streamable HTTP /mcp 端点（SSE /sse 已弃用）。
    mcp_servers.deepwiki = {
      url = "https://mcp.deepwiki.com/mcp";
      startup_timeout_sec = 60;
      tool_timeout_sec = 600;
    };
  };

  codexConfigTemplate = pkgs.concatText "codex-config.toml" [
    (toml.generate "codex-config-static.toml" staticConfig)
    (pkgs.writeText "codex-config-extras.toml" (omoSection + ponytailSection))
  ];
in
{
  inherit codexConfigTemplate profileFiles;
}

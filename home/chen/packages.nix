{ config, pkgs, lib, inputs, osConfig ? { }, ... }:

let
  # 全部非 internal 特性（上游 52 个特性均为 defaultEnabled:false，按用户要求全开；
  # nix-store-bundled-marketplace-permissions 为 internal 自动处理，不列入）。
  codexDesktopLinuxFeatures = [
    "account-switcher"
    "agent-workspace"
    "api-key-model-visibility"
    "api-key-service-tier"
    "appshots"
    "authenticated-proxy"
    "authored-message-visibility"
    "automation-extensions"
    "browser-proxy"
    "chatgpt-dil-markdown-fallback"
    "chatgpt-dots-any-country"
    "chatgpt-sidebar-separate-history"
    "chronicle-skysight"
    "codex-micro"
    "community-features-in-gui-settings"
    "community-profile-isolation"
    "computer-use-linux"
    "copilot-reasoning-effort"
    "desktop-identity"
    "desktop-new-window"
    # watchbound 原因沙盒 EACCES 曾移除（上游 watchbound-package.js staging-root
    # 清理）；上游后续改过该脚本（stage from read-only sources 一类修复），按
    # "全开"要求重新加入，构建若再报 EACCES 再按证据处置。
    "directory-only-working-tree-watch"
    "filesystem-root-follow-ups"
    "flatpak-chrome-native-messaging"
    "fork-sidebar-fallback"
    "frameless-titlebar"
    "global-dictation"
    "global-dictation-gnome"
    "linux-performance-workarounds"
    "mcp-helper-reaper"
    "model-picker-default-presets"
    "node-repl-reaper"
    "omarchy-theme"
    "persistent-status-panel"
    "pet-overlay"
    "preferred-editor-file-links"
    "project-group-last-updated-sort"
    "project-task-sort"
    "read-aloud"
    "read-aloud-mcp"
    "reasoning-visibility"
    "record-and-replay"
    "remote-control-ui"
    "remote-mobile-control"
    # 互斥取舍（三组冲突各取一方）：弃 shallow-repository-watches 取
    # directory-only-working-tree-watch（d 节）；弃 shared-app-server-socket 取
    # account-switcher + community-profile-isolation（2>1 且隔离语义更贴用法）。
    "start-minimized-to-tray"
    "thorium-chrome-plugin"
    "tray-usage"
    "ui-tweaks"
    "usage-limit-send-attempt"
    "wayland-global-shortcuts"
  ];
  # Keep the authored ZIP in the flake so theme changes are reproducible and
  # do not depend on a runtime DreamSkin download/import. The package still
  # declares Windows/macOS, so the Linux adapter keeps the explicit mismatch
  # override below instead of mutating the upstream manifest.
  oneLastKissDreamSkinPackage = ./codex-themes/i-think-you-should-just-laugh-0.0.1.zip;
  codexDesktopPackage = pkgs."codex-desktop-api-key" {
    linuxFeatureIds = codexDesktopLinuxFeatures;
    enableComputerUseUi = true;
    # 仅解锁上游已有的 Ultra catalog/slider gates。
    # 26.1027 bundle 重构了 ultra 机制（effort 枚举原生含 ultra、service tier 改
    # ultrafast），原锚点整体失效；上游默认已倾向放开 includeUltraReasoningEffort。
    # 待确认 V1 端实际可见性后再决定是否按新契约重写补丁。
    enableApiKeyUltraUiPatch = false;
    dreamSkinThemePackage = oneLastKissDreamSkinPackage;
    dreamSkinAllowPlatformMismatch = true;
  };
  dshPackage = pkgs.llm-agents.dsh;
  dshHome = "${config.home.homeDirectory}/.dsh";
  dshReconciler = ./dsh/reconcile.mjs;
  dshSecretsDir = "${config.home.homeDirectory}/nixos-config/secrets/opencode";
  dshAtomicWriteModule = "${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-atomic-write/lib/index.js";
  dshYamlModule = "${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules/yaml/dist/index.js";
  dshSettingsJson = pkgs.writeText "dsh-settings.json" (builtins.toJSON {
    "agent-default-model" = {
      provider = "deepseek-official";
      model = "deepseek-v4-flash";
      reasoningEffort = "max";
    };

    "ui-conversation".busyEnter = "steer";

    # Sub2API OpenAI passthrough must remain disabled for Responses API compatibility.
    "llm-pi-ai".providers.openai = {
      baseURL = "https://api.nenorei.cn/v1";
      apiKeyEnv = "OPENAI_API_KEY";
    };

    # Kimi For Coding（pi-ai 内置 catalog 路由，端点/模型随 catalog）
    "llm-pi-ai".providers."kimi-coding" = {
      apiKeyEnv = "KIMI_CODING_API_KEY";
    };

    # Xiaomi Token Plan (CN)
    "llm-pi-ai".providers."xiaomi-token-plan-cn" = {
      apiKeyEnv = "XIAOMI_TOKEN_PLAN_CN_API_KEY";
    };

    # MiniMax (CN)
    "llm-pi-ai".providers."minimax-cn" = {
      apiKeyEnv = "MINIMAX_CN_API_KEY";
    };
  });

  # Keep only packages that can actually be instantiated on the current
  # system.  This is more reliable than reading `meta.platforms`: overlays
  # like wpsoffice-cn (a symlinkJoin) drop the upstream platforms metadata,
  # while the underlying package still throws for unsupported systems.
  supportedOnCurrentSystem = p:
    (builtins.tryEval p.drvPath).success;

  # codex-desktop-linux only ships x86_64 outputs; keep the desktop client
  # enabled where it is buildable and skip it elsewhere.
  codexDesktopEnabled = lib.elem pkgs.stdenv.hostPlatform.system [ "x86_64-linux" ];

  ghidraMcpEnabled =
    (osConfig.networking.hostName or null) == "ChenIdeaCentre"
    && pkgs.stdenv.hostPlatform.system == "x86_64-linux";

  # nixpkgs marks qq as aarch64-capable, but this override pins an amd64-only
  # deb download; reflect the real support so ARM hosts filter it out.
  linuxqq = (pkgs.master.qq.overrideAttrs (_: {
    version = "3.2.32-2026-07-30";
    src = pkgs.fetchurl {
      url = "https://qqdl.gtimg.cn/qqfile/QQNT/9.9.33/release/c97651b2/QQ_3.2.32_260730_amd64_01.deb";
      hash = "sha256-ga4rhULvUxH8cuz1PJpSOSPINFacew2lLgv0Nguctfk=";
    };
  })).overrideAttrs (old: {
    meta = (old.meta or { }) // {
      platforms = [ "x86_64-linux" ];
    };
  });
in

{
  imports = [
    ./packages-cli.nix
    ./codex
    inputs.codex-desktop-linux.homeManagerModules.default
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
  # 官方包不含这些二次修改，bin 名也从 codex-desktop 变为 chatgpt。
  # 上面 codexDesktopLinuxFeatures / codexDesktopPackage / oneLastKissDreamSkinPackage
  # 与 overlays/pkgs/codex-desktop-api-key 仍保留（let 惰性，未引用即不求值），
  # 回滚只需恢复下面的 programs.codexDesktopLinux 块并删掉 home.packages 里的
  # master.chatgpt。
  #
  # 旧块（社区版）：
  #   programs.codexDesktopLinux = lib.mkIf codexDesktopEnabled {
  #     enable = true;
  #     package = codexDesktopPackage;
  #     cliPackage = pkgs.llm-agents.codex;
  #   };
  #
  # 实际安装见下面 home.packages 的 `++ lib.optionals codexDesktopEnabled
  # [ pkgs.master.chatgpt ]`；~/.codex 模块改用官方包路径（见 codex/default.nix）。

  systemd.user.services.dsh-web = {
    Unit = {
      Description = "DeepSeek Harness Web";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      StartLimitBurst = 5;
      StartLimitIntervalSec = 60;
    };

    Service = {
      ExecStart = "${dshPackage}/bin/dsh web --host 127.0.0.1 --port 3080";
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

    Install.WantedBy = [ "default.target" ];
  };

  home.activation.dshConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${pkgs.nodejs}/bin/node ${lib.escapeShellArgs [
      "${dshReconciler}"
      "--dsh-home" dshHome
      "--settings-json" dshSettingsJson
      "--secrets-dir" dshSecretsDir
      "--atomic-write-module" dshAtomicWriteModule
      "--yaml-module" dshYamlModule
    ]}
  '';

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
    microsoft-edge

    # ── 下载 ───────────────────────────────────────────────────
    freedownloadmanager

    # ── 通讯 ─────────────────────────────────────────────────
    pkgs.nur.repos.xddxdd.dingtalk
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
    ventoy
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
  ] ++ lib.optionals codexDesktopEnabled [
    # ChatGPT 桌面（nixpkgs master 官方打包；见上面「ChatGPT 桌面」说明）。
    pkgs.master.chatgpt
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

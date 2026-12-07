{ pkgs, ... }:

{
  # Antigravity CLI（Google 的 Go TUI agent 客户端，命令名 agy）。
  # 走 HM 声明式模块以便后续 settings/skills/MCP 全部进 Nix；包来源沿用
  # nixpkgs-unstable（26.11 稳定通道也已打包，换稳定通道前需确认 aarch64 可用）。
  # 注意：agy 本体在 /nix/store 只读，
  # 官方 install.sh 的自升级路径（~/.local/bin）天然失效，无需额外禁用。
  programs.antigravity-cli = {
    enable = true;
    package = pkgs.unstable.antigravity-cli;
  };

  home.packages = with pkgs; [
    # ── AI CLI ──────────────────────────────────────────────────
    radxa-linkr-debuggerctl
    rea
    # reclaude（reclaude.cat 官方预编译二进制，见 overlays/pkgs/reclaude）：
    # 上游发布 linux-amd64 与 linux-arm64 两个构建，本文件被 x86_64 与
    # aarch64 主机共用。装好后需自行跑一次
    # `reclaude setup -y --base-url https://www.recode.cat` —— setup 会下载
    # 上游 Claude Code、建命令别名并改用户 PATH，只能在运行期做。
    reclaude
    # opencode v2：nixpkgs master 官方包 + opencode2 兼容名（见 overlays/pkgs/opencode-v2）。
    # 稳定通道 26.11 的 opencode 本身已是 v2（2.3.0），两者 bin/opencode 同名冲突，
    # 必须替换而非并存；opencode2 是给旧脚本留的兼容入口。
    opencode-v2
    # codex CLI：nixpkgs master，不打补丁（见 overlays/default.nix 的 llm-agents）。
    # 桌面内置 CLI、node_repl 的 CODEX_CLI_PATH、omo/ponytail 插件安装都用同一个包，
    # 不再装未打补丁的 unstable.codex。
    pkgs.llm-agents.codex
    pkgs.llm-agents.dsh
    poppler-utils
    qpdf
    mupdf

    # ── 代理 / VPN ─────────────────────────────────────────────
    wireguard-tools
    proxychains-ng
    natfrp-service

    # ── 下载 ───────────────────────────────────────────────────
    aria2
    axel
    baidupcs-go

    # ── 网络工具 ───────────────────────────────────────────────
    nmap
    iperf3
    traceroute
    bind
    inetutils
    net-tools
    sshpass

    # ── 系统监控 ───────────────────────────────────────────────
    btop
    sysstat

    # ── 文件工具 ────────────────────────────────────────────────
    bat
    dust
    yazi
    vifm
    lazygit
    tmux
    fastfetch
    most
    bc
    pv
    dos2unix
    mmv
    rsync
    ripgrep
    ast-grep

    # ── 压缩工具 ─────────────────────────────────────────────────
    lrzip
    lzip
    lzop
    cpio

    # ── 其他 CLI ────────────────────────────────────────────────
    shellcheck
    yamlfmt
    b4
    public-inbox
    debian-devscripts
    dpkg
    rustty
  ];
}

# User-level Codex Desktop feature hook trust.
#
# Codex Desktop's `mcp-helper-reaper` feature writes `CODEX_HOME/hooks.json`
# on cold start. Home Manager regenerates `config.toml` on every switch and
# would otherwise drop the `hooks.state` trust entry for that user-level hook.

{ lib, pkgs, chatgptPackage }:

let
  # 2026-12-06 起桌面端是 nixpkgs master 的官方 chatgpt 包（bin/chatgpt，应用目录
  # lib/chatgpt）。社区版专属的 mcp-helper-reaper 安装脚本在该包里不存在，下面的
  # [ -x ] 判断会直接跳过。
  appDir = "${chatgptPackage}/lib/chatgpt";
  reaperHookMarker = "codex-mcp-helper-reaper-session";
  installScript = "${appDir}/.codex-linux/mcp-helper-reaper/install-session-hook.sh";
  hookTrustUpdater = pkgs.writeScript "hook-trust-updater.js" (builtins.readFile ./hook-trust-updater.js);

  activations = {
    trustDesktopReaperHook = lib.hm.dag.entryAfter [ "materializeCodexConfig" ] ''
      if [ -n "$DRY_RUN_CMD" ]; then
        printf '%s\n' "Would refresh and trust the Desktop mcp-helper-reaper hook"
      elif [ -x "${installScript}" ]; then
        export PATH=${lib.escapeShellArg (lib.makeBinPath [ pkgs.python3 pkgs.nodejs ])}:$PATH
        CODEX_LINUX_APP_DIR=${lib.escapeShellArg appDir} "${installScript}"
        ${pkgs.nodejs}/bin/node "${hookTrustUpdater}" hooks \
          "$HOME/.codex/hooks.json" "$HOME/.codex/config.toml" "${reaperHookMarker}"
      else
        # 这里**不能**用 `exit 0`：HM 把所有 home.activation 片段拼进同一个
        # `set -eu` 脚本，exit 会中止后续 activation（实测被跳过的是
        # trustPonytailHooks（固定源校验）/ writeClashProxyScript / writeHtoprc）并让末尾的
        # GC root 不更新（current-home 停在旧代数）。
        printf '%s\n' "Desktop mcp-helper-reaper feature is absent; skipping user hook trust" >&2
      fi
    '';
  };
in
{
  inherit activations;
}

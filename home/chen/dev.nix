{ pkgs, lib, ... }:

let
  vscodeRuntimeLibPath = pkgs.lib.makeLibraryPath [
    pkgs.stdenv.cc.cc.lib
    pkgs.icu
  ];

  wrapVSCode = package: binaryName:
    pkgs.symlinkJoin {
      name = "${package.pname or package.name}-with-runtime-libs";
      paths = [ package ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        rm -f $out/bin/${binaryName}
        makeWrapper ${lib.getExe' package binaryName} $out/bin/${binaryName} \
          --prefix LD_LIBRARY_PATH : ${vscodeRuntimeLibPath}
      '';
      meta = package.meta // {
        mainProgram = binaryName;
      };
    };

  dotnetDnx = pkgs.writeShellScriptBin "dnx" ''
    exec ${lib.getExe' pkgs.dotnet-sdk_10 "dotnet"} dnx "$@"
  '';
in

{
  imports = [
    ./lsp.nix
  ];

  # WakaTime: 从 secrets 文件读取 API key，避免密钥进入 Git 和 nix store。
  home.activation.createWakaTimeConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ ! -v DRY_RUN ]]; then
      WAKATIME_DIR="''${WAKATIME_HOME:-$HOME}"
      WAKATIME_CFG="$WAKATIME_DIR/.wakatime.cfg"
      WAKATIME_KEY_FILE="$HOME/nixos-config/secrets/wakatime.api_key"
      if [ -f "$WAKATIME_KEY_FILE" ]; then
        ${pkgs.coreutils}/bin/mkdir -p "$WAKATIME_DIR"
        WAKATIME_KEY="$(${pkgs.coreutils}/bin/tr -d '\n' < "$WAKATIME_KEY_FILE")"
        WAKATIME_CFG_TMP="$(${pkgs.coreutils}/bin/mktemp "$WAKATIME_CFG.XXXXXX")" || exit 1
        if ! (
          umask 077
          builtin printf '[settings]\napi_key = %s\n' "$WAKATIME_KEY" > "$WAKATIME_CFG_TMP"
        ) || ! ${pkgs.coreutils}/bin/chmod 600 "$WAKATIME_CFG_TMP" \
          || ! ${pkgs.coreutils}/bin/mv -f "$WAKATIME_CFG_TMP" "$WAKATIME_CFG"; then
          ${pkgs.coreutils}/bin/rm -f "$WAKATIME_CFG_TMP"
          exit 1
        fi
      fi
    fi
  '';

  # dev.nix 声明并包装了 VS Code；仅这些配置覆盖 git.nix 的 CLI 编辑器默认值。
  programs.git.settings.core.editor = "code --wait";

  home.packages = with pkgs; [
    # ── 编辑器 ─────────────────────────────────────────────────
    (wrapVSCode unstable.vscode "code") # 使用 unstable 最新版 VS Code
    (pipx.overridePythonAttrs (old: { doCheck = false; }))
    # python2 已从 nixpkgs 26.11 移除（EOL），不再声明。

    # ── .NET ────────────────────────────────────────────────────
    dotnet-sdk
    dotnetDnx
    wakatime-cli

    # ─ 图形调试 / 基准 ─────────────────
    glmark2

    # ─ 其他开发工具 ─────────────────
    pulseview
  ];
}

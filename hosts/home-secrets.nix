{ config, lib, pkgs, ... }:

let
  home = config.home-manager.users.chen;
  services = home.systemd.user.services;
  keys = map (name: "opencode/${name}.key") [
    "and" "deepseek" "kimi" "xiaomi" "minimax" "context7"
  ];
  # 只有运行中的长驻服务需要重新读取。Codex、Git 等由 HM 激活本身同步。
  consumers = lib.filterAttrs (unit: _: builtins.hasAttr unit services) {
    opencode-web = keys ++ [
      "opencode/mem-web.pass" "opencode/mem-web.token" "linkr/ip" "linkr/token"
    ];
    dsh-web = keys;
    openclaw-gateway = [ "opencode/minimax.key" "openclaw/gateway-token" ];
  };
  refresh = pkgs.writeShellScript "home-secret-consumers" ''
    set -euo pipefail
    umask 077
    export XDG_RUNTIME_DIR="/run/user/$UID"
    systemctl=${pkgs.systemd}/bin/systemctl

    reconcile() {
      local phase=$1 unit=$2 file digest stamp
      shift 2
      stamp="$RUNTIME_DIRECTORY/$unit"
      digest=$(
        for file in "$@"; do
          file="$HOME/nixos-config/secrets/$file"
          if [[ $unit == openclaw-gateway && ! -s "$file" ]]; then
            echo "HM: OpenClaw 缺少必需输入或文件为空：$file" >&2
            exit 1
          fi
          if [[ -f "$file" ]]; then
            sha256sum -- "$file"
          fi
        done | sha256sum
      )
      if [[ $phase == before ]]; then
        printf '%s\n' "$digest" > "$stamp.next"
        return
      fi
      if [[ $(<"$stamp.next") != "$digest" ]]; then
        echo "HM: $unit 输入在激活期间发生变化，未确认应用" >&2
        exit 1
      fi
      if [[ ! -f "$stamp" || $(<"$stamp") != "$digest" ]]; then
        # 未登录时服务将在首次登录读取新配置；不要拉起手动停用的 DSH。
        if [[ -S "$XDG_RUNTIME_DIR/bus" ]]; then
          if "$systemctl" --user is-failed --quiet "$unit.service"; then
            "$systemctl" --user restart "$unit.service"
          else
            "$systemctl" --user try-restart "$unit.service"
          fi
        fi
        mv -f "$stamp.next" "$stamp"
      else
        rm -f "$stamp.next"
      fi
    }
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (unit: files:
      ''reconcile "$1" ${lib.escapeShellArgs ([ unit ] ++ files)}''
    ) consumers)}
  '';
in
{
  # gitignored 输入不会改变 activationPackage。同一代 switch 也需执行激活；
  # 失败不提交本次指纹，下一次 switch 自动重试。指纹只存于用户私有 /run。
  config = lib.mkIf (home.home.activation ? createOpencodeAuth) {
    systemd.services.home-manager-chen.serviceConfig = {
      RemainAfterExit = lib.mkForce false;
    } // lib.optionalAttrs (consumers != { }) {
      RuntimeDirectory = "home-manager-chen-inputs";
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = "yes";
      ExecStartPre = [ "${refresh} before" ];
      ExecStartPost = [ "${refresh} after" ];
    };
  };
}

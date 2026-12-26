{
  lib,
  pkgs,
  config,
  ...
}:

let
  cfg = config.services.natfrp;
  package = pkgs.natfrp-service;
  user = "natfrp";
  group = "natfrp";
  workDir = "/var/lib/natfrp";
  apiBaseUrl = "https://api.natfrp.com/v4";
  tokenFile = "${workDir}/token";
  remotePasswordFile = "${workDir}/remote-password";
  remoteManagementEnabled = if cfg.remoteManagement.enable then "true" else "false";
  startAllTunnelsEnabled = if cfg.startAllTunnels then "true" else "false";
  stateDir = "${workDir}/.reconcile";
  # 仅配置语义变化才重新生成；包升级由主服务自身重启处理，不额外请求 API。
  generationId = "v1:${startAllTunnelsEnabled}:${remoteManagementEnabled}:${apiBaseUrl}";
  generateConfig = pkgs.writeShellScript "natfrp-generate-config" ''
    set -euo pipefail

    install -d -m 0700 -o ${user} -g ${group} ${lib.escapeShellArg workDir}
    install -d -m 0700 ${lib.escapeShellArg stateDir}
    exec 9>${lib.escapeShellArg stateDir}/lock
    ${pkgs.util-linux}/bin/flock -x 9

    tmp=$(mktemp -d ${lib.escapeShellArg stateDir}/snapshot.XXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT

    hash_file() {
      local sum
      sum=$(${pkgs.coreutils}/bin/sha256sum "$1")
      printf '%s' "''${sum%% *}"
    }

    token_source=${lib.escapeShellArg cfg.tokenSourceFile}
    if [ -n "$token_source" ]; then
      token_input=$token_source
    else
      token_input=${lib.escapeShellArg tokenFile}
    fi
    if [ ! -f "$token_input" ]; then
      echo "natfrp token file not found: $token_input" >&2
      exit 1
    fi
    install -m 0600 "$token_input" "$tmp/token"
    token=$(tr -d '\r\n' < "$tmp/token")
    if [ -z "$token" ]; then
      echo "natfrp token file is empty: $token_input" >&2
      exit 1
    fi

    remote_password=""
    if [ ${remoteManagementEnabled} = true ]; then
      remote_password_source=${lib.escapeShellArg cfg.remoteManagement.passwordSourceFile}
      if [ -n "$remote_password_source" ]; then
        remote_password_input=$remote_password_source
      else
        remote_password_input=${lib.escapeShellArg remotePasswordFile}
      fi
      if [ ! -f "$remote_password_input" ]; then
        echo "natfrp remote password file not found: $remote_password_input" >&2
        exit 1
      fi
      install -m 0600 "$remote_password_input" "$tmp/remote-password"
      remote_password=$(tr -d '\r\n' < "$tmp/remote-password")
      if [ -z "$remote_password" ]; then
        echo "natfrp remote password file is empty: $remote_password_input" >&2
        exit 1
      fi
    fi

    token_hash=$(hash_file "$tmp/token")
    remote_hash=disabled
    if [ ${remoteManagementEnabled} = true ]; then
      remote_hash=$(hash_file "$tmp/remote-password")
    fi
    fingerprint_material=$(printf '%s:%s:%s' ${lib.escapeShellArg generationId} "$token_hash" "$remote_hash" | \
      ${pkgs.coreutils}/bin/sha256sum)
    fingerprint=''${fingerprint_material%% *}
    config_hash=
    if [ -f ${lib.escapeShellArg workDir}/config.json ]; then
      config_hash=$(hash_file ${lib.escapeShellArg workDir}/config.json)
    fi

    prepared=false
    if [ -f ${lib.escapeShellArg stateDir}/pending ]; then
      read -r pending_fingerprint pending_config_hash _ < ${lib.escapeShellArg stateDir}/pending
      if [ "$pending_fingerprint" = "$fingerprint" ] && [ "$pending_config_hash" = "$config_hash" ]; then
        prepared=true
      fi
    fi
    delivered=false
    if [ -f ${lib.escapeShellArg stateDir}/delivered ]; then
      read -r delivered_fingerprint delivered_config_hash < ${lib.escapeShellArg stateDir}/delivered
      if [ "$delivered_fingerprint" = "$fingerprint" ] && [ "$delivered_config_hash" = "$config_hash" ]; then
        delivered=true
      fi
    fi

    # 指纹来自实际输入；手动维护的 token 文件变化也会触发生成。
    if [ "$prepared" = false ] && [ "$delivered" = false ]; then
      auto_start_tunnels='[]'
      if [ ${startAllTunnelsEnabled} = true ]; then
        tunnels_json=""
        for attempt in 1 2 3 4 5; do
          if tunnels_json=$(printf 'Authorization: Bearer %s\n' "$token" | \
            ${pkgs.curl}/bin/curl -fsSL --connect-timeout 5 --max-time 20 -H @- \
            ${lib.escapeShellArg "${apiBaseUrl}/tunnels"}); then
            break
          fi
          if [ "$attempt" -eq 5 ]; then
            echo "Failed to fetch natfrp tunnel list after $attempt attempts" >&2
            exit 1
          fi
          sleep "$attempt"
        done
        auto_start_tunnels=$(printf '%s' "$tunnels_json" | ${pkgs.jq}/bin/jq -e -c '
          if type == "array" and all(.[];
            type == "object" and (.id | type == "number") and (.id == (.id | floor)))
          then map(.id)
          else error("expected an array of tunnels with integer ids")
          end
        ')
      fi

      remote_key=""
      if [ ${remoteManagementEnabled} = true ]; then
        # 上游 remote-kdf 仅提供位置密码参数，没有 stdin/file 输入接口。
        remote_key=$(${package}/bin/natfrp-service remote-kdf "$remote_password" | tr -d '\r\n')
        if [ -z "$remote_key" ]; then
          echo "natfrp remote-kdf returned an empty key" >&2
          exit 1
        fi
      fi

      NATFRP_TOKEN=$token NATFRP_REMOTE_KEY=$remote_key \
        ${pkgs.jq}/bin/jq -n \
        --argjson autoStartTunnels "$auto_start_tunnels" \
        --argjson remoteManagement ${remoteManagementEnabled} \
        '
          {
            token: env.NATFRP_TOKEN,
            auto_start_tunnels: $autoStartTunnels,
            update_interval: -1,
            log_stdout: true,
            remote_management: $remoteManagement
          }
          + (if $remoteManagement then { remote_management_key: env.NATFRP_REMOTE_KEY } else {} end)
        ' > "$tmp/config.json"

      main_active=0
      if ${pkgs.systemd}/bin/systemctl is-active --quiet natfrp.service; then
        main_active=1
      fi
      generated_config_hash=$(hash_file "$tmp/config.json")
      # 先登记待交付配置，再提交运行文件；提交失败会由配置哈希检出不匹配。
      printf '%s %s %s\n' "$fingerprint" "$generated_config_hash" "$main_active" > ${lib.escapeShellArg stateDir}/pending.tmp
      mv -f ${lib.escapeShellArg stateDir}/pending.tmp ${lib.escapeShellArg stateDir}/pending

      install_if_changed() {
        local source=$1
        local target=$2
        if ! ${pkgs.diffutils}/bin/cmp -s "$source" "$target"; then
          install -m 0600 -o ${user} -g ${group} "$source" "$target.tmp"
          mv -f "$target.tmp" "$target"
        fi
      }
      install_if_changed "$tmp/token" ${lib.escapeShellArg tokenFile}
      if [ ${remoteManagementEnabled} = true ]; then
        install_if_changed "$tmp/remote-password" ${lib.escapeShellArg remotePasswordFile}
      fi
      install_if_changed "$tmp/config.json" ${lib.escapeShellArg workDir}/config.json
    elif [ "$delivered" = true ]; then
      rm -f ${lib.escapeShellArg stateDir}/pending
    fi
  '';

  applyConfig = pkgs.writeShellScript "natfrp-config-apply" ''
    set -euo pipefail
    ${generateConfig}

    # pending 只在主服务成功接收配置后转为 delivered。
    if [ -f ${lib.escapeShellArg stateDir}/pending ]; then
      read -r pending_fingerprint pending_config_hash main_was_active < ${lib.escapeShellArg stateDir}/pending
      if ${pkgs.systemd}/bin/systemctl is-active --quiet natfrp.service; then
        if [ "$main_was_active" = 1 ]; then
          ${pkgs.systemd}/bin/systemctl restart natfrp.service
        fi
      else
        ${pkgs.systemd}/bin/systemctl start natfrp.service
      fi
      ${pkgs.systemd}/bin/systemctl is-active --quiet natfrp.service
      printf '%s %s\n' "$pending_fingerprint" "$pending_config_hash" > ${lib.escapeShellArg stateDir}/delivered.tmp
      mv -f ${lib.escapeShellArg stateDir}/delivered.tmp ${lib.escapeShellArg stateDir}/delivered
      rm -f ${lib.escapeShellArg stateDir}/pending
    fi
  '';
in
{
  options.services.natfrp = {
    enable = lib.mkEnableOption "SakuraFrp launcher service";

    tokenSourceFile = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Source file path containing the natfrp access token. Copied to workDir by prepare after validation.";
    };

    startAllTunnels = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "If enabled, query the natfrp API at runtime and auto-start all tunnels owned by the configured token.";
    };

    remoteManagement.enable = lib.mkEnableOption "natfrp remote management";

    remoteManagement.passwordSourceFile = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Source file path containing the plain-text natfrp remote management password. Copied to workDir by prepare after validation.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${group} = { };

    users.users.${user} = {
      isSystemUser = true;
      group = group;
      home = workDir;
      createHome = true;
    };

    systemd.tmpfiles.rules = [
      "d ${workDir} 0700 ${user} ${group} -"
    ];

    # prepare/apply 共用 generateConfig，是运行凭据及 config.json 的唯一写入者。
    systemd.services.natfrp-prepare = {
      description = "Prepare natfrp declarative config";
      # 前置单元变更不连带停现役服务；新版本由 apply 独立执行。
      restartIfChanged = false;
      stopIfChanged = false;
      wantedBy = [ "natfrp.service" ];
      before = [ "natfrp.service" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        # 保持 active，主服务重启时不会重复 prepare；apply 独立运行同一脚本。
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 10;
        TimeoutStartSec = 180;
        Environment = [
          "NATFRP_SERVICE_WD=${workDir}"
          "HOME=${workDir}"
        ];
      };
      script = ''
        ${generateConfig}
      '';
    };

    # 非持久 oneshot：每次 boot/switch 检查，未变化时不访问外部 API。
    systemd.services.natfrp-config-apply = {
      description = "Reconcile natfrp credentials";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" "natfrp-prepare.service" "natfrp.service" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = false;
        TimeoutStartSec = 180;
        Environment = [
          "NATFRP_SERVICE_WD=${workDir}"
          "HOME=${workDir}"
        ];
        ExecStart = applyConfig;
      };
    };

    systemd.services.natfrp = {
      description = "SakuraFrp Launcher";
      # Use a single restart in the new configuration. The default stop/start
      # switch path can leave this unit inactive after natfrp-prepare changes.
      stopIfChanged = false;
      after = [
        "network-online.target"
        "natfrp-prepare.service"
      ];
      wants = [ "network-online.target" ];
      requires = [ "natfrp-prepare.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        User = user;
        Group = group;
        WorkingDirectory = workDir;
        ExecStart = "${package}/bin/natfrp-service --daemon";
        Restart = "always";
        RestartSec = 5;
        TimeoutStopSec = 20;
        Environment = [
          "NATFRP_SERVICE_WD=${workDir}"
          "NATFRP_FRPC_PATH=${package}/bin/frpc"
        ];
      };
    };
  };
}

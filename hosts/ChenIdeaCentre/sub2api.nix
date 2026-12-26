{ config, pkgs, lib, ... }:

let
  cfg = config.services.sub2api;
  package = pkgs.sub2api;
  port = 8080;
  adminEmail = "chenjiali@radxa.com";
  secretSourceDir = "${config.users.users.chen.home}/nixos-config/secrets/sub2api";
  adminPasswordSourceFile = "${secretSourceDir}/admin-password";
  databasePasswordSourceFile = "${secretSourceDir}/database-password";
  jwtSecretSourceFile = "${secretSourceDir}/jwt-secret";
  redisPasswordSourceFile = "${secretSourceDir}/redis-password";
  totpEncryptionKeySourceFile = "${secretSourceDir}/totp-encryption-key";
  secretsDir = "/var/lib/sub2api/secrets";
  stateDir = "/var/lib/sub2api/reconcile";
  redisConfigPasswordFile = "${secretsDir}/redis-password.conf";

  # setup/apply 共用同一快照准备过程；服务操作在锁外由 apply 完成。
  setupScript = pkgs.writeShellScript "sub2api-setup" ''
    set -euo pipefail

    mkdir -p ${secretsDir} ${stateDir}
    chmod 700 ${secretsDir} ${stateDir}
    exec 9>${stateDir}/lock
    ${pkgs.util-linux}/bin/flock -x 9

    tmp=$(mktemp -d ${stateDir}/snapshot.XXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT

    validate_secret() {
      local source=$1
      local name=$2
      local -a lines=()

      if [ ! -s "$source" ]; then
        echo "sub2api $name source file is missing or empty: $source" >&2
        exit 1
      fi
      mapfile -t lines < "$source"
      lines[0]=''${lines[0]%$'\r'}
      if [ "''${#lines[@]}" -ne 1 ] || [ -z "''${lines[0]}" ] || [[ "''${lines[0]}" == *$'\r'* ]]; then
        echo "sub2api $name source must contain exactly one non-empty line: $source" >&2
        exit 1
      fi
    }

    snapshot_secret() {
      local source=$1
      local name=$2
      local target=$3
      if [ ! -f "$source" ]; then
        echo "sub2api $name source file is missing: $source" >&2
        exit 1
      fi
      install -m 0600 "$source" "$target"
      validate_secret "$target" "$name"
    }

    snapshot_secret ${lib.escapeShellArg adminPasswordSourceFile} "admin password" "$tmp/admin-password"
    snapshot_secret ${lib.escapeShellArg databasePasswordSourceFile} "database password" "$tmp/db-password"
    snapshot_secret ${lib.escapeShellArg jwtSecretSourceFile} "JWT secret" "$tmp/jwt-secret"
    snapshot_secret ${lib.escapeShellArg redisPasswordSourceFile} "Redis password" "$tmp/redis-password"
    snapshot_secret ${lib.escapeShellArg totpEncryptionKeySourceFile} "TOTP encryption key" "$tmp/totp-encryption-key"

    ADMIN_PASSWORD=$(tr -d '\r\n' < "$tmp/admin-password")
    DB_PASSWORD=$(tr -d '\r\n' < "$tmp/db-password")
    JWT_SECRET=$(tr -d '\r\n' < "$tmp/jwt-secret")
    REDIS_PASSWORD=$(tr -d '\r\n' < "$tmp/redis-password")
    TOTP_ENCRYPTION_KEY=$(tr -d '\r\n' < "$tmp/totp-encryption-key")

    ${lib.optionalString (!cfg.externalDatabase) ''
      db_password_matches() {
        PGCONNECT_TIMEOUT=5 PGPASSWORD=$DB_PASSWORD ${pkgs.coreutils}/bin/timeout 10 \
          ${config.services.postgresql.package}/bin/psql -X -w \
          -h 127.0.0.1 -U sub2api -d sub2api \
          --set=ON_ERROR_STOP=1 -c 'SELECT 1' >/dev/null 2>&1
      }

      # 每次检查真实角色状态；仅登录验证失败时修复，避免重复重写未变密码。
      if ! db_password_matches; then
        # root 下 runuser 保留普通环境变量，避免 sudo 的策略和环境过滤依赖。
        PGCONNECT_TIMEOUT=5 SUB2API_DB_PASSWORD=$DB_PASSWORD \
          ${pkgs.util-linux}/bin/runuser --user postgres -- \
          ${config.services.postgresql.package}/bin/psql -X -w --set=ON_ERROR_STOP=1 <<'PSQL'
SELECT 'CREATE ROLE sub2api LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'sub2api') \gexec
\getenv sub2api_db_password SUB2API_DB_PASSWORD
ALTER ROLE sub2api WITH LOGIN PASSWORD :'sub2api_db_password';
ALTER DATABASE sub2api OWNER TO sub2api;
PSQL
        db_password_matches
      fi
    ''}

    escape_double_quoted() {
      local value=$1
      value=''${value//\\/\\\\}
      value=''${value//\"/\\\"}
      printf '%s' "$value"
    }

    install_if_changed() {
      local source=$1
      local target=$2
      if ! ${pkgs.diffutils}/bin/cmp -s "$source" "$target"; then
        install -m 0600 -o root -g root "$source" "$target.tmp"
        mv -f "$target.tmp" "$target"
      fi
    }

    {
      printf 'ADMIN_PASSWORD="%s"\n' "$(escape_double_quoted "$ADMIN_PASSWORD")"
      printf 'DATABASE_PASSWORD="%s"\n' "$(escape_double_quoted "$DB_PASSWORD")"
      printf 'JWT_SECRET="%s"\n' "$(escape_double_quoted "$JWT_SECRET")"
      printf 'REDIS_PASSWORD="%s"\n' "$(escape_double_quoted "$REDIS_PASSWORD")"
      printf 'TOTP_ENCRYPTION_KEY="%s"\n' "$(escape_double_quoted "$TOTP_ENCRYPTION_KEY")"
    } > "$tmp/env"
    # NixOS 将 requirePassFile 内容插入 requirepass 指令，故单独保存 Redis 引号形式。
    printf '"%s"\n' "$(escape_double_quoted "$REDIS_PASSWORD")" > "$tmp/redis-password.conf"

    # 先记录是否要重启已在运行的进程，再替换环境文件。只有服务成功
    # 接收新环境后才删除标记；不在状态目录额外保存一份秘密。
    if ! ${pkgs.diffutils}/bin/cmp -s "$tmp/env" ${secretsDir}/env; then
      if ${pkgs.systemd}/bin/systemctl is-active --quiet sub2api.service; then
        printf '1\n' > ${stateDir}/pending-main-active
      else
        printf '0\n' > ${stateDir}/pending-main-active
      fi
    fi

    for name in admin-password db-password jwt-secret redis-password totp-encryption-key; do
      install_if_changed "$tmp/$name" "${secretsDir}/$name"
    done
    install_if_changed "$tmp/redis-password.conf" ${redisConfigPasswordFile}
    install_if_changed "$tmp/env" ${secretsDir}/env
  '';

  applyScript = pkgs.writeShellScript "sub2api-secrets-apply" ''
    set -euo pipefail
    ${setupScript}

    ${lib.optionalString (!cfg.externalDatabase) ''
      REDIS_PASSWORD=$(tr -d '\r\n' < ${secretsDir}/redis-password)
      redis_matches() {
        local reply
        reply=$(REDISCLI_AUTH=$REDIS_PASSWORD ${pkgs.coreutils}/bin/timeout 10 \
          ${config.services.redis.package}/bin/redis-cli -h 127.0.0.1 -p 6379 \
          -e --raw PING 2>/dev/null) || return 1
        [ "$reply" = "PONG" ]
      }

      if ! ${pkgs.systemd}/bin/systemctl is-active --quiet redis.service; then
        ${pkgs.systemd}/bin/systemctl start redis.service
      fi
      # 每次都探测实际实例。即使上次 Redis 重启失败、磁盘上的文件已是
      # 新值，下次仍会启动或重启 Redis，并在确认成功之前保留主服务标记。
      if ! redis_matches; then
        ${pkgs.systemd}/bin/systemctl restart redis.service
        if ! redis_matches; then
          echo "sub2api: Redis authentication check failed" >&2
          exit 1
        fi
      fi
    ''}

    if [ -f ${stateDir}/pending-main-active ]; then
      main_was_active=$(cat ${stateDir}/pending-main-active)
      if ${pkgs.systemd}/bin/systemctl is-active --quiet sub2api.service; then
        if [ "$main_was_active" = 1 ]; then
          ${pkgs.systemd}/bin/systemctl restart sub2api.service
        fi
      else
        ${pkgs.systemd}/bin/systemctl start sub2api.service
      fi
      ${pkgs.systemd}/bin/systemctl is-active --quiet sub2api.service
      rm -f ${stateDir}/pending-main-active
    fi
  '';

  reloadScript = pkgs.writeShellScript "sub2api-reload" ''
    set -eu
    # Refuse to signal legacy binaries (pre-0.2.31) which do not handle SIGUSR2 safely.
    if [ "$(/run/current-system/sw/bin/sub2api -graceful-check 2>/dev/null || true)" != "sub2api-graceful-v1" ]; then
      echo "sub2api: target binary does not support graceful reload; run 'systemctl restart sub2api' in a maintenance window" >&2
      exit 1
    fi
    exec ${pkgs.coreutils}/bin/kill -USR2 "$1"
  '';

  # systemd service 配置
  sub2apiConfig = {
    Type = "simple";
    User = "sub2api";
    Group = "sub2api";
    # The supervisor resolves this symlink again for each new worker.
    ExecStart = "/run/current-system/sw/bin/sub2api";
    ExecReload = "${reloadScript} $MAINPID";
    WorkingDirectory = "/var/lib/sub2api";
    KillMode = "mixed";
    Restart = "always";
    RestartSec = 5;

    # 安全加固
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    ReadWritePaths = [ "/var/lib/sub2api" ];

    # 从 setup script 生成的环境文件加载 DATABASE_PASSWORD
    EnvironmentFile = [ "${secretsDir}/env" ];
  };

  # setup service 配置（主服务启动前运行）
  setupServiceConfig = {
    Type = "oneshot";
    User = "root";
    Group = "root";
    # 保持 active，主服务重启时不会重复 setup；apply 独立运行同一脚本。
    RemainAfterExit = true;
    ExecStart = setupScript;
  };
in
{
  options.services.sub2api = {
    enable = lib.mkEnableOption "Sub2API AI API Gateway";

    externalDatabase = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Use a remote database backend instead of local PostgreSQL/Redis";
    };

    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Additional environment variables to set";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ package ];

    # PostgreSQL
    services.postgresql = lib.mkIf (!cfg.externalDatabase) {
      enable = true;
      ensureDatabases = [ "sub2api" ];
      ensureUsers = [
        {
          name = "sub2api";
          ensureDBOwnership = true;
        }
      ];
    };

    # Redis
    services.redis.servers."" = lib.mkIf (!cfg.externalDatabase) {
      enable = true;
      port = 6379;
      # Redis 使用独立转义后的运行副本。
      requirePassFile = redisConfigPasswordFile;
    };

    # Setup service：初始化 secrets 和数据库
    systemd.services.sub2api-setup = {
      description = "Sub2API Setup";
      # 前置单元变更不连带停现役服务；新版本由 apply 独立执行。
      restartIfChanged = false;
      stopIfChanged = false;
      after = lib.optionals (!cfg.externalDatabase) [ "postgresql.service" "postgresql-setup.service" ];
      requires = lib.optionals (!cfg.externalDatabase) [ "postgresql.service" "postgresql-setup.service" ];
      before = [ "sub2api.service" ] ++ lib.optional (!cfg.externalDatabase) "redis.service";
      serviceConfig = setupServiceConfig // { TimeoutStartSec = 120; };
    };

    # 本地 Redis 冷启动必须先取得转义后的运行凭据。
    systemd.services.redis = lib.mkIf (!cfg.externalDatabase) {
      after = [ "sub2api-setup.service" ];
      requires = [ "sub2api-setup.service" ];
    };

    # 非持久 oneshot：multi-user.target 在 boot 和每次 switch 都会拉起检查。
    systemd.services.sub2api-secrets-apply = {
      description = "Reconcile Sub2API credentials";
      wantedBy = [ "multi-user.target" ];
      after = [ "sub2api-setup.service" "sub2api.service" ]
        ++ lib.optionals (!cfg.externalDatabase) [ "postgresql.service" "postgresql-setup.service" ];
      requires = lib.optionals (!cfg.externalDatabase) [ "postgresql.service" "postgresql-setup.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = false;
        TimeoutStartSec = 120;
        User = "root";
        Group = "root";
        ExecStart = applyScript;
      };
    };

    # Main service
    systemd.services.sub2api = {
      description = "Sub2API AI API Gateway";
      after = (lib.optional (!cfg.externalDatabase) "postgresql.service")
        ++ lib.optional (!cfg.externalDatabase) "redis.service"
        ++ [ "sub2api-setup.service" ];
      wants = (lib.optional (!cfg.externalDatabase) "postgresql.service")
        ++ lib.optional (!cfg.externalDatabase) "redis.service";
      requires = [ "sub2api-setup.service" ];
      wantedBy = [ "multi-user.target" ];
      # Package-only changes reload workers; unit/environment changes restart the supervisor.
      reloadTriggers = [ package ];

      path = [
        pkgs.openssl
        pkgs.postgresql
      ];

      serviceConfig = sub2apiConfig;

      environment = {
        GIN_MODE = "release";
        # AUTO_SETUP 让 sub2api 自动创建 admin 用户和 config.yaml
        AUTO_SETUP = "true";
        ADMIN_EMAIL = adminEmail;
        SERVER_PORT = toString port;
        # DATABASE_* 变量由 sub2api 从环境变量读取
        DATABASE_HOST = "localhost";
        DATABASE_PORT = "5432";
        DATABASE_USER = "sub2api";
        # DATABASE_PASSWORD 从 EnvironmentFile 加载
        DATABASE_DBNAME = "sub2api";
        DATABASE_SSLMODE = "disable";
        REDIS_HOST = "localhost";
        REDIS_PORT = "6379";
        # JWT_SECRET 由 EnvironmentFile 加载
      } // cfg.environment;
    };

    # Create user and group
    users.users.sub2api = {
      isSystemUser = true;
      group = "sub2api";
      home = "/var/lib/sub2api";
      createHome = true;
    };
    users.groups.sub2api = {};
  };
}

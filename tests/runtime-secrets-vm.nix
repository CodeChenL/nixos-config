{ pkgs, homeManager }:

# 同一闭包反复 switch：真实 systemd、Home Manager、PostgreSQL、Redis；
# 只替换外部 API 和业务进程，观测它们启动时实际读取的配置。
let
  inherit (pkgs) lib;
  input = "/home/chen/nixos-config/secrets";
  sleep = "exec ${pkgs.coreutils}/bin/sleep infinity";
  fixture = pkgs // {
    sub2api = pkgs.writeShellScriptBin "sub2api" ''
      set -eu
      umask 077
      printf '%s' "$DATABASE_PASSWORD" > /var/lib/sub2api/observed-db
      printf '%s' "$REDIS_PASSWORD" > /var/lib/sub2api/observed-redis
      printf '%s' "$JWT_SECRET" > /var/lib/sub2api/observed-jwt
      ${sleep}
    '';
    kiro-rs = pkgs.writeShellScriptBin "kiro-rs" ''
      ${pkgs.jq}/bin/jq -er .adminApiKey config.json > observed-admin
      ${sleep}
    '';
    natfrp-service = pkgs.writeShellScriptBin "natfrp-service" ''
      if [[ $1 == remote-kdf ]]; then printf 'fixture-%s\n' "$2"; exit; fi
      ${pkgs.jq}/bin/jq -er .token,.remote_management_key config.json > observed
      ${sleep}
    '';
    curl = pkgs.writeShellScriptBin "curl" ''
      cat >/dev/null
      echo call >>/run/nat-queries
      if test -e /run/invalid-nat; then echo '{}'; else echo '[{"id":42}]'; fi
    '';
  };
  load = file: { config, ... }: import file { inherit config lib; pkgs = fixture; };
in
pkgs.testers.runNixOSTest {
  name = "runtime-secrets-same-generation";
  nodes.machine = {
    imports = [
      (load ../hosts/ChenIdeaCentre/sub2api.nix)
      (load ../hosts/Aliyun/kiro-rs.nix)
      (load ../hosts/natfrp.nix)
      homeManager
      ../hosts/home-secrets.nix
    ];
    virtualisation.memorySize = 1800;
    system.switch.enable = true;
    # 直接引导的测试机没有用于安装 GRUB 的分区。
    boot.loader.grub.enable = lib.mkForce false;
    boot.loader.external = { enable = true; installHook = "${pkgs.coreutils}/bin/true"; };
    users.users.chen = { isNormalUser = true; linger = true; uid = 1000; };
    home-manager.useGlobalPkgs = true;
    home-manager.users.chen = { lib, ... }: {
      home.stateVersion = "26.11";
      home.activation.createOpencodeAuth = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.coreutils}/bin/cp "${input}/opencode/and.key" "$HOME/.synced"
      '';
      systemd.user.services.opencode-web = {
        Unit.Description = "Mock consumer";
        Service.ExecStart = pkgs.writeShellScript "observe-secret" ''
          cp "$HOME/.synced" "$HOME/.observed"
          echo started >> "$HOME/.starts"
          ${sleep}
        '';
        Install.WantedBy = [ "default.target" ];
      };
    };
    services.postgresql = { enableTCPIP = true; package = pkgs.postgresql_18; };
    services.sub2api.enable = true;
    services.kiro-rs.enable = true;
    services.natfrp = {
      enable = true;
      tokenSourceFile = "${input}/natfrp/token";
      remoteManagement.enable = true;
      remoteManagement.passwordSourceFile = "${input}/natfrp/remote-password";
      startAllTunnels = true;
    };
    system.activationScripts.fixture = lib.stringAfter [ "users" ] ''
      if ! test -e /run/seeded; then (
        umask 077
        d=${input}
        install -d -m 0700 -o chen -g users /home/chen/nixos-config
        mkdir -p "$d"/{sub2api,natfrp,opencode}
        echo admin-A > "$d/sub2api/admin-password"
        printf '%s\r\n' ' password"A\trail\' > "$d/sub2api/database-password"
        printf '%s\r\n' ' redis"A\trail\ ' > "$d/sub2api/redis-password"
        echo jwt-A > "$d/sub2api/jwt-secret"
        echo totp-A > "$d/sub2api/totp-encryption-key"
        echo token-A > "$d/natfrp/token"
        echo remote-A > "$d/natfrp/remote-password"
        echo user-A > "$d/opencode/and.key"
        chown -R chen:users "$d"
        touch /run/seeded
      ); fi
    '';
    systemd.services.redis.serviceConfig.ExecStartPre = lib.mkBefore [
      "${pkgs.coreutils}/bin/test ! -e /run/refuse-redis"
    ];
    environment.systemPackages = [ pkgs.jq pkgs.redis ];
  };
  testScript = ''
    start_all()
    d = "${input}"
    switch = "/run/current-system/bin/switch-to-configuration switch"
    services = ["sub2api", "redis", "kiro-rs", "natfrp"]
    def pids() -> list[str]:
        return [machine.succeed(f"systemctl show -p MainPID --value {name}.service").strip() for name in services]
    def verify(phase: str) -> None:
        machine.wait_until_succeeds(f"grep -Fxq admin-{phase} /var/lib/kiro-rs/observed-admin",timeout=15)
        machine.wait_until_succeeds(f"grep -Fxq user-{phase} /home/chen/.observed",timeout=15)
        machine.wait_until_succeeds(f"grep -Fxq token-{phase} /var/lib/natfrp/observed && grep -Fxq fixture-remote-{phase} /var/lib/natfrp/observed",timeout=15)
        for name, target in [("database-password","db"),("redis-password","redis"),("jwt-secret","jwt")]:
            machine.succeed(f"tr -d '\\r\\n' < {d}/sub2api/{name} | cmp - /var/lib/sub2api/observed-{target}")
        machine.succeed(f"export PGPASSWORD=$(tr -d '\\r\\n' < {d}/sub2api/database-password); psql -h 127.0.0.1 -U sub2api -d sub2api -w -c 'SELECT 1'")
        machine.succeed(f"export REDISCLI_AUTH=$(tr -d '\\r\\n' < {d}/sub2api/redis-password); redis-cli -e --raw PING | grep -Fx PONG")
    machine.wait_for_unit("multi-user.target", timeout=120)
    machine.succeed("systemctl --failed --no-legend; test -x /run/current-system/bin/switch-to-configuration")
    verify("A")
    before = pids()
    starts = machine.succeed("cat /home/chen/.starts")
    machine.succeed(switch,timeout=100)
    assert before == pids() and "0" not in before
    assert machine.succeed("cat /home/chen/.starts") == starts
    machine.succeed("test $(wc -l </run/nat-queries) = 1")
    print("UNCHANGED_SWITCH_OK",before,flush=True)
    machine.succeed(f"cd {d}; echo admin-B > sub2api/admin-password; echo jwt-B > sub2api/jwt-secret; echo db-B > sub2api/database-password; echo redis-B > sub2api/redis-password; echo token-B > natfrp/token; echo remote-B > natfrp/remote-password; echo user-B > opencode/and.key")
    machine.succeed(switch,timeout=100)
    verify("B")
    rotated = pids()
    assert all(a != b for a,b in zip(before,rotated))
    machine.succeed("test $(wc -l </run/nat-queries) = 2")
    print("ROTATION_SWITCH_OK",rotated,flush=True)
    machine.succeed("runuser -u postgres -- psql -c 'ALTER ROLE sub2api PASSWORD NULL'")
    machine.succeed(switch,timeout=100)
    verify("B")
    assert rotated == pids()
    print("DATABASE_DRIFT_OK",flush=True)
    machine.succeed(f"touch /run/invalid-nat; echo token-C > {d}/natfrp/token; : > {d}/sub2api/admin-password")
    machine.fail(switch,timeout=100)
    assert rotated == pids()
    machine.succeed("grep -Fxq jwt-B /var/lib/sub2api/observed-jwt; grep -Fxq token-B /var/lib/natfrp/observed")
    print("INVALID_PRESERVED_OK",flush=True)
    machine.succeed(f"rm /run/invalid-nat; echo token-B > {d}/natfrp/token; echo admin-B > {d}/sub2api/admin-password; echo redis-C > {d}/sub2api/redis-password; touch /run/refuse-redis")
    machine.fail(switch,timeout=100)
    machine.succeed("test -e /var/lib/sub2api/reconcile/pending-main-active; rm /run/refuse-redis")
    machine.succeed(switch,timeout=100)
    verify("B")
    assert pids()[2:] == rotated[2:]
    machine.succeed("test ! -e /var/lib/sub2api/reconcile/pending-main-active")
    print("REDIS_RETRY_OK",flush=True)
  '';
}

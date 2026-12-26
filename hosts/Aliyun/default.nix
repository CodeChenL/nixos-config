{ inputs, lib, pkgs, config, ... }:

let
  adminKey = lib.trim (builtins.readFile ./authorized_keys.pub);
  rootPasswordHash = "$6$QU/kJXfPjVw8a1.O$f/pDLBGqZHYpidI5PAz1cJ7n4Is.m1QUbEmvcmC9yjPQhBGmv0AeLpWuAVcLHxWbDLcff3c8ilvqzA4Jt.YJV.";
in
{
  imports = [
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./hardware-configuration.nix
    ./kiro-rs.nix
    ./https.nix
    # 双代理已于 2026-11-18 停用（mixed-proxy 8443 与 vless 8444 全撤），
    # 文件保留待日后重新挂载；nginx 分流已同步清理。
    # ./mixed-proxy.nix
    # ./vless.nix
    ../ChenIdeaCentre/sub2api.nix
  ];

  networking.hostName = "ChenAliyun";
  networking.useDHCP = true;
  # chen 可作为部署通道（trusted-user 允许导入未签名的本地构建产物，
  # 否则 nixos-rebuild --target-host chen@… 报 lacks a signature）。
  nix.settings.trusted-users = [ "chen" ];
  # Aliyun 不导入 ../common.nix，故在此单独声明：防火墙禁用，所有接口全部放行。
  # 注意：公网暴露仅限于阿里云安全组层面，请妥善维护安全组规则。
  networking.firewall.enable = false;

  # TCP 调优（长肥有损路径）：Aliyun→韩国网关 43.133.254.201 实测 135ms RTT +
  # ~1% 重传，CUBIC 下单流仅 ~0.2-0.7Mbps 且流式"停顿→突发"每次空闲重置慢启动。
  # BBR 不以丢包为拥塞信号；slow_start_after_idle=0 保持突发流的 cwnd。
  boot.kernelModules = [ "tcp_bbr" ];
  boot.kernel.sysctl = {
    "net.ipv4.tcp_congestion_control" = "bbr";
    "net.core.default_qdisc" = "fq";
    "net.ipv4.tcp_slow_start_after_idle" = 0;
  };

  # WireGuard：Aliyun 作为 OpenWrt `chen` 隧道的 ALIYUN peer。
  # 本端私钥使用 OpenWrt secret 中的 WG_CHEN_PEER1_PRIVATE_KEY。
  networking.wireguard.interfaces.chen = {
    ips = [ "10.0.33.2/32" ];
    privateKeyFile = "/run/secrets/wireguard-chen.key";
    dynamicEndpointRefreshSeconds = 300;
    peers = [
      {
        publicKey = "hoJX1qGLQ2M2k7YjwXUAVTPCROhyUawLj1zIs6iewXQ=";
        allowedIPs = [
          "10.0.33.0/24"
          "192.168.33.0/24"
        ];
        endpoint = "frp-ski.com:51888";
        persistentKeepalive = 25;
      }
    ];
  };

  # 只改仓库里的私钥时，switch 也会检查；现有接口原地更新，不拆隧道。
  systemd.services.chen-wireguard-key = {
    wantedBy = [ "multi-user.target" ];
    requiredBy = [ "wireguard-chen.service" ];
    before = [ "wireguard-chen.service" ];
    serviceConfig.Type = "oneshot";
    path = [ pkgs.wireguard-tools pkgs.gnused ];
    script = ''
      set -euo pipefail
      umask 077
      source_file=${lib.escapeShellArg "${config.users.users.chen.home}/nixos-config/secrets/o6n-openwrt.env"}
      destination=/run/secrets/wireguard-chen.key
      install -d -m 0700 /run/secrets
      tmp=$(mktemp /run/secrets/.wireguard-chen.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      key=$(sed -n 's/^WG_CHEN_PEER1_PRIVATE_KEY=//p' "$source_file" | tr -d '\r')
      [[ -n $key && $key != *$'\n'* ]] || { echo "Expected a single WireGuard key" >&2; exit 1; }
      printf '%s\n' "$key" > "$tmp"
      expected=$(wg pubkey < "$tmp")
      if [ -e /sys/class/net/chen ] && [ "$(wg show chen public-key)" != "$expected" ]; then
        wg set chen private-key "$tmp"
      fi
      mv -fT "$tmp" "$destination"
    '';
  };

  # Sub2API 已启用；使用本机 PostgreSQL/Redis 后端。
  services.sub2api.enable = true;

  # kiro-rs：Kiro 订阅 → Anthropic API 反代（模型目录已补齐 kiro.dev 最新版）。
  # 凭据准备见 ./kiro-rs.nix 头注释（secrets/kiro-rs/credentials.json）。
  services.kiro-rs.enable = true;

  services.postgresql = {
    enableTCPIP = true;
    authentication = ''
      host all all 0.0.0.0/0 md5
    '';
    # 显式钉住大版本：默认跟随 system.stateVersion（26.11 → postgresql_18），钉住后
    # "主版本升级"变成可评审的一行改动，而不是 stateVersion 的隐式副作用。
    package = pkgs.postgresql_18;
    # 固定数据目录：默认是 /var/lib/postgresql/<package 大版本>，升级 PG 大版本时
    # 会静默换目录并 initdb 一个空集群（旧数据留在旧目录不再被使用）。钉成与版本
    # 无关的路径后，升级必须显式做 pg_upgrade。
    # 注意：这只保证「固定目录里已有集群」时版本不匹配会显式失败；若固定目录为空而
    # 旧集群仍在 /var/lib/postgresql/17，模块会 initdb 空集群（应用面对空库）——
    # 由下面的 preStart 守卫拦住。迁移步骤见 hosts/Aliyun/README.md。
    dataDir = "/var/lib/postgresql/data";
    # pg_upgrade 要求新旧集群的 locale / encoding 一致（旧集群 PG 17.12 实测：
    # datcollate/datctype = en_US.UTF-8、server_encoding = UTF8），所以这两项钉死。
    # checksums 不再钉：initdbArgs 只在数据目录为空、真正 initdb 时才生效，对现有集群
    # （/var/lib/postgresql/data，2026-12-06 迁移时为匹配旧集群建成 checksums off）
    # 没有任何影响。将来若目录丢失：旧集群 /var/lib/postgresql/17 已删 → 新集群按 PG 18
    # 默认（checksums on）初始化；17 还在 → 迁移守卫直接失败，按 README 手工 initdb。
    # 若要从现有（checksums off）集群再做 pg_upgrade：手工 initdb 时显式传
    # `--no-data-checksums`（PG 18 专属参数），或先给现有集群离线开 checksums
    # （pg_checksums --enable，见 hosts/Aliyun/README.md）。
    initdbArgs = [
      "--locale=en_US.UTF-8"
      "--encoding=UTF8"
    ];
  };

  # postgresql.service 是 ProtectSystem=strict + ReadWritePaths=<dataDir>；目录不存在时
  # systemd 在 NAMESPACE 阶段就失败（226/NAMESPACE），负责 initdb 的 ExecStartPre 根本
  # 跑不到 —— 2026-12-06 首次部署 26.11 时遇到（当时手动 install -d 后才起来）。
  # 用 tmpfiles 预先建好目录，避免下次部署/目录丢失时重演。
  systemd.tmpfiles.rules = [ "d /var/lib/postgresql/data 0700 postgres postgres -" ];

  # 迁移保护：固定 dataDir 后，若旧集群仍在而固定目录是空的，模块自带的 preStart 会
  # initdb 一个空集群（应用面对空库、旧数据留在旧目录）—— 静默"丢数据"。这里用
  # mkBefore 抢在模块 preStart 之前检查并直接失败，强制先按 README 手工 initdb +
  # pg_upgrade。
  # 用模块导出的 $PGDATA 判断（而不是硬编码路径）：把 dataDir 临时改回
  # /var/lib/postgresql/17 做回滚时，守卫不会把自己人拦下。
  # 这是一次性的 17 → 18 守卫；迁移收尾删掉 /var/lib/postgresql/17 后即失效。
  systemd.services.postgresql.preStart = lib.mkBefore ''
    if [ "$PGDATA" = /var/lib/postgresql/data ] \
       && [ ! -e "$PGDATA/PG_VERSION" ] && [ -e /var/lib/postgresql/17/PG_VERSION ]; then
      echo "postgresql: $PGDATA 为空但旧集群 /var/lib/postgresql/17 仍在；" >&2
      echo "            先按 hosts/Aliyun/README.md 手工 initdb + pg_upgrade（或把 dataDir 改回 /var/lib/postgresql/17）。" >&2
      exit 1
    fi
  '';

  services.redis.servers."".bind = "0.0.0.0";

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = true;
      KbdInteractiveAuthentication = true;
    };
  };

  users.users.root.hashedPassword = rootPasswordHash;
  users.users.root.openssh.authorizedKeys.keys = [ adminKey ];
  users.users.chen = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    hashedPassword = rootPasswordHash;
    openssh.authorizedKeys.keys = [ adminKey ];
  };
  # 声明式密码，确保 root/chen 每次 activation 都强制为同一密码。
  users.mutableUsers = false;

  boot.loader = {
    efi = {
      canTouchEfiVariables = true;
      efiSysMountPoint = "/boot/efi";
    };
    grub = {
      enable = true;
      device = "nodev";
      efiSupport = true;
      efiInstallAsRemovable = false;
      configurationLimit = 5;
      # 关闭 GRUB 图形 splash，优先使用文本/串口控制台。
      splashImage = null;
      font = null;
      gfxpayloadEfi = "text";
    };
  };
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
    "net.ifnames=0"
  ];

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 100;
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  environment.systemPackages = with pkgs; [
    curl
    git
    htop
    vim
    wget
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  system.stateVersion = "26.11";
}

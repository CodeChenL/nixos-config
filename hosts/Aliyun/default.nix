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

  # 从 OpenWrt secrets 文件提取 Aliyun 私钥，而不是把密钥写进 Nix store。
  systemd.services.wireguard-chen.preStart = ''
    set -euo pipefail
    source_file=/home/chen/nixos-config/secrets/o6n-openwrt.env
    destination=/run/secrets/wireguard-chen.key
    [ -r "$source_file" ] || {
      echo "missing WireGuard secret source: $source_file" >&2
      exit 1
    }
    install -d -m 0700 "$(dirname "$destination")"
    key=$(sed -n 's/^WG_CHEN_PEER1_PRIVATE_KEY=//p' "$source_file" | head -n1 | tr -d '\r\n')
    [ -n "$key" ] || {
      echo "WG_CHEN_PEER1_PRIVATE_KEY is missing or empty" >&2
      exit 1
    }
    umask 077
    tmp=$(mktemp /run/secrets/.wireguard-chen.XXXXXX)
    printf '%s\n' "$key" > "$tmp"
    mv "$tmp" "$destination"
  '';

  # Sub2API 已启用；Aliyun 是共享 PostgreSQL/Redis 后端。
  services.sub2api.enable = true;

  # kiro-rs：Kiro 订阅 → Anthropic API 反代（模型目录已补齐 kiro.dev 最新版）。
  # 凭据准备见 ./kiro-rs.nix 头注释（secrets/kiro-rs/credentials.json）。
  services.kiro-rs.enable = true;

  services.postgresql = {
    enableTCPIP = true;
    authentication = ''
      host all all 0.0.0.0/0 md5
    '';
  };

  services.redis.servers."" = {
    bind = "0.0.0.0";
    requirePassFile = "${config.users.users.chen.home}/nixos-config/secrets/sub2api/redis-password";
  };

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
  system.stateVersion = "25.11";
}

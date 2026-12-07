{
  lib,
  inputs,
  ...
}:

{
  imports = [
    ../common.nix
    inputs.nixos-apple-silicon.nixosModules.apple-silicon-support
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./hardware-configuration.nix
  ];

  networking.hostName = "ChenAsahiLinux";

  # sudo：按用户名直授绕开组解析，NOPASSWD 沿用此前 Debian 习惯。
  # （原注释提到的 /etc/group gid 1 wheel/daemon 冲突已随机器迁到 nixpkgs
  # 默认 ID 表消解 —— 现在 gid 1 只有 wheel，daemon 组已不存在。）
  security.sudo.extraRules = [
    {
      users = [ "chen" ];
      commands = [ { command = "ALL"; options = [ "NOPASSWD" ]; } ];
    }
  ];

  # 有线网卡：这台是选配 10G 口（Aquantia AQC113, PCI 1d6a:04c0），上游内核
  # 配置没开驱动（CONFIG_NET_VENDOR_AQUANTIA is not set），补开 atlantic。
  boot.kernelPatches = [
    {
      name = "aquantia-atlantic-10g";
      patch = null;
      structuredExtraConfig = with lib.kernel; {
        NET_VENDOR_AQUANTIA = yes;
        AQTION = module;
      };
    }
  ];

  # WiFi/有线/USB 统一交 NetworkManager：接口名在 wlan0/wl0/wld0 间漂移
  # （asahi altname 与 udev 改名打架），NM 按 MAC 管理不受影响。
  # WiFi 后端用官方推荐的 iwd（broadcom 芯片的 wpa_supplicant 不支持 WPA3）。
  networking.networkmanager.enable = true;
  networking.networkmanager.wifi.backend = "iwd";
  networking.useDHCP = lib.mkForce false;

  # 保数据改装：Debian 侧 chen 是 uid=101，NixOS 这边保持标准 uid=1000，
  # 安装后重启前需执行（Debian 侧 root）：chown -R 1000:100 /home/chen
  users.users.chen.extraGroups = [
    "audio"
    "docker"
    "input"
    "networkmanager"
    "render"
    "video"
  ];
  users.users.chen.linger = true;

  nixpkgs.config.allowUnsupportedSystem = true;

  # 26.11 已自带 avd-fw 0.2（与 unstable 同版本/同 src），原先从 nixpkgs-unstable
  # 桥接的 overlay 已无必要，2026-12-06 移除（少评估/少拉一份 nixpkgs）。
  hardware.asahi = {
    enable = true;
    # 官方机制（docs/uefi-standalone.md）：Asahi installer 把非自由固件
    # （firmware.cpio）放在 ESP 上，initrd 每次开机从 ESP 抽取到
    # /lib/firmware/vendor，永不进仓库。此前失效是 Debian usrmerge 的
    # /lib 软链让 initrd 的 tmpfs 挂载扑空；清掉软链后本路即官方正道。
    # 备选：peripheralFirmwareDirectory = ./firmware（构建期解包进闭包，
    # 固件进 flake 树）；仅在 initrd 路不可用时使用。
    extractPeripheralFirmware = true;
    setupAsahiSound = true;
  };

  boot.loader = {
    systemd-boot.enable = true;
    efi = {
      canTouchEfiVariables = false;
      efiSysMountPoint = "/boot/efi";
    };
  };

  # logrotate：NixOS 默认开启，但这台机构建机只有 wtmp/btmp 两条默认规则，
  # 日志归 journald；且 /nix/store 只读挂载导致 chen 时代的 conf 路径属主
  # 永久是 101，logrotate-checkconf 每次激活必失败。本机关闭。
  services.logrotate.enable = lib.mkForce false;

  services.openssh.enable = true;

  # Docker：构建工作流需要。
  virtualisation.docker.enable = true;

  # 账户声明式化：/etc/passwd|group 改由 NixOS 全权管理，chen 回到默认
  # uid 1000 + NixOS 组表（Debian 遗留 GID 合并与 gid 1 wheel/daemon 冲突
  # 随之消解）。root 口令入配（ChenIdeaCentre 家规）。
  # 切换后需执行：chown -R 1000:100 /home/chen
  users.mutableUsers = false;
  users.users.root.hashedPassword = "$6$U08NL8VYdyU0hMhR$4i9/rR2QE2oDJw7SC6nT7.0/Dw5sR77kk02sVqxBF.R4oORCgaUpvBv6QeZXVR5xK2wCNeYURWN2l4kdDQ/iz/";
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
  services.pulseaudio.enable = false;

  nix.settings = {
    substituters = [
      "https://nixos-apple-silicon.cachix.org"
    ];
    trusted-public-keys = [
      "nixos-apple-silicon.cachix.org-1:8psDu5SA5dAD7qA0zMy5UT292TxeEPzIz8VVEr2Js20="
    ];
    cores = 8;
    max-jobs = 2;
    max-substitution-jobs = 32;
  };

  boot.loader.systemd-boot.configurationLimit = 30;
  system.stateVersion = "26.11";
}

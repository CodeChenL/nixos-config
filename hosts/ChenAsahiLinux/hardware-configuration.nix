{ lib, modulesPath, ... }:

{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  boot.initrd.availableKernelModules = [
    "nvme"
    "usbhid"
    "xhci_pci"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ ];
  boot.extraModulePackages = [ ];

  # Apple、Asahi 和 Recovery 共用现有 GPT。这里只声明挂载点，不生成整盘
  # 分区/格式化脚本；重建 Linux 文件系统也不改变 PARTUUID。
  fileSystems."/" = {
    device = "/dev/disk/by-partuuid/4815c1fe-58f9-4369-ae82-a4a86858f3e4";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-partuuid/ebe4f8eb-0c48-42c7-8e87-473a7ff87886";
    fsType = "ext4";
  };
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/30E1-58BA";
    fsType = "vfat";
    options = [
      "fmask=0022"
      "dmask=0022"
    ];
  };

  swapDevices = [ ];

  nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
}

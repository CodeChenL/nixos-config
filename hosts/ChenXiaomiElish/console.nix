{ pkgs, ... }:

{
  boot = {
    # 26.11 起 scripted stage 1 已移除，boot.initrd.verbose 不再有效果（保留会在
    # 求值期报错：mkRemovedOptionModule）；initrd 阶段的状态输出由下面 kernelParams
    # 里的 systemd.show_status=1 控制。
    kernelParams = [
      "console=tty0"
      "fbcon=rotate:1"
      "systemd.show_status=1"
      "rd.systemd.show_status=1"
    ];
    plymouth.enable = false;
  };

  console = {
    enable = true;
    earlySetup = true;
    font = "ter-v24n";
    keyMap = "us";
    packages = [ pkgs.terminus_font ];
  };

  services.getty.autologinUser = null;

  # SDDM owns tty1; keep a recovery login on tty2 instead.
  systemd.services."getty@tty2" = {
    enable = true;
    wantedBy = [ "getty.target" ];
  };
}

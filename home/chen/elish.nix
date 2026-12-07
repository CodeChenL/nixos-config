{ pkgs, ... }:

{
  imports = [
    ./default.nix
    ./packages-cli.nix
    ./lsp.nix
  ];

  disabledModules = [
    ./dev.nix
    ./kicad.nix
  ];

  home.packages = with pkgs; [
    firefox
    chromium
    # 26.11 起 libreoffice-fresh 已弃用；libreoffice 与它同一 derivation（见 packages.nix）。
    libreoffice
    gimp
    mpv
    remmina
    scrcpy
    kdePackages.yakuake
    kicad
    unstable.vscode
  ];
}

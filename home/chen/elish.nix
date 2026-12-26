{ pkgs, ... }:

{
  imports = [
    ./default.nix
    ./lsp.nix
  ];

  disabledModules = [
    ./dev.nix
    ./kicad.nix
  ];

  # 本机禁用 dev.nix，但下面仍安装了 VS Code。
  programs.git.settings.core.editor = "code --wait";

  home.packages = with pkgs; [
    # 浏览器、办公和媒体软件由 default.nix 导入的 packages.nix 提供。
    kdePackages.yakuake
    kicad
    unstable.vscode
  ];
}

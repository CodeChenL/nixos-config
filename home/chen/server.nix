{ pkgs, ... }:

{
  home.username = "chen";
  home.homeDirectory = "/home/chen";
  home.stateVersion = "26.11";

  programs.home-manager.enable = true;
  programs.bash.enable = true;

  home.packages = with pkgs; [
    tmux
  ];
}

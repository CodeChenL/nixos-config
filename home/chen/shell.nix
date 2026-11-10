{ config, pkgs, lib, ... }:

{
  # 运行时密钥加载器（纯声明、不含秘密）：profileExtra / bashrcExtra /
  # opencode-web launcher 三口 source 同一文件，加载逻辑只此一份。
  # 密钥只从 secrets/ 运行时读取（不落 nix store），无文件则不设
  # （空值变量会顶掉匿名回退）。
  xdg.configFile."shell/secrets-env.sh".text = ''
    if [ -s "$HOME/nixos-config/secrets/opencode/context7.key" ]; then
      export CONTEXT7_API_KEY="$(cat "$HOME/nixos-config/secrets/opencode/context7.key")"
    fi
    if [ -s "$HOME/nixos-config/secrets/linkr/ip" ]; then
      export Linkr_IP="$(cat "$HOME/nixos-config/secrets/linkr/ip")"
    fi
    if [ -s "$HOME/nixos-config/secrets/linkr/token" ]; then
      export Linkr_TOKEN="$(cat "$HOME/nixos-config/secrets/linkr/token")"
    fi
  '';

  programs.bash = {
    enable = true;
    historyControl = [ "ignoredups" ];

    shellAliases = {
      copilot = "${config.home.profileDirectory}/bin/copilot";
      prock = "reset && picocom -q -b 1500000 /dev/ttyUSB0";
      paml = "reset && picocom -q -b 115200 /dev/ttyUSB0";
    };

    profileExtra = ''
      export LANGUAGE=en_US
      export LANG=en_US.UTF-8
      [ -f "$HOME/.config/shell/secrets-env.sh" ] && . "$HOME/.config/shell/secrets-env.sh"
      export PATH="$PATH:$HOME/.cargo/bin:$HOME/.local/bin"
    '';

    bashrcExtra = ''
      [ -f "$HOME/.config/shell/secrets-env.sh" ] && . "$HOME/.config/shell/secrets-env.sh"
      export PS1="[\u@\h \A]\n[\$? \w]\$ "

      _flash_require_path() {
        if [ ! -e "$1" ]; then
          echo "$1 not found"
          return 1
        fi
      }

      _flash_stream() {
        local src="$1" dst="$2" decompress="$3"
        _flash_require_path "$src" || return 1
        _flash_require_path "$dst" || return 1
        echo "Flash $src to $dst"
        (
          set -o pipefail
          {
            case "$decompress" in
              xz) ${pkgs.xz}/bin/xzcat "$src" ;;
              gz) ${pkgs.gzip}/bin/zcat "$src" ;;
              *) ${pkgs.coreutils}/bin/cat "$src" ;;
            esac
          } | sudo ${pkgs.coreutils}/bin/dd of="$dst" bs=52M status=progress oflag=direct iflag=fullblock
        ) && sudo ${pkgs.coreutils}/bin/sync
      }

      _flash_url() {
        local url="$1" dst="$2" decompress="$3"
        _flash_require_path "$dst" || return 1
        echo "Flash $url to $dst"
        (
          set -o pipefail
          ${pkgs.curl}/bin/curl -L --fail "$url" \
            | "$decompress" \
            | sudo ${pkgs.coreutils}/bin/dd of="$dst" bs=5M status=progress oflag=direct iflag=fullblock
        ) && sudo ${pkgs.coreutils}/bin/sync
      }

      fxz() { _flash_stream "$1" "$2" xz; }
      fgz() { _flash_stream "$1" "$2" gz; }
      fimg() { _flash_stream "$1" "$2" cat; }
      fxzu() {
        if [ -z "$1" ]; then
          echo "usage: fxzu <url> <dest>" >&2
          return 1
        fi
        _flash_url "$1" "$2" "${pkgs.xz}/bin/xzcat"
      }
      fgzu() {
        if [ -z "$1" ]; then
          echo "usage: fgzu <url> <dest>" >&2
          return 1
        fi
        _flash_url "$1" "$2" "${pkgs.gzip}/bin/zcat"
      }
      fimgu() {
        if [ -z "$1" ]; then
          echo "usage: fimgu <url> <dest>" >&2
          return 1
        fi
        _flash_url "$1" "$2" "${pkgs.coreutils}/bin/cat"
      }
    '';
  };
}

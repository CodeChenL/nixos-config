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
      # ~/.local/bin：reclaude 等按官方 install.sh 装到这里的工具（reclaude setup
      # 会自己往 rc 里塞同样的 PATH 块，那会让 HM 认为 ~/.bashrc 被外部改过 → 触发
      # 备份冲突。声明式写在这里，外部就不用再动 rc 文件了）。
      # 用去重守卫：profileExtra 已经追加过一次，而 ~/.bashrc 每个交互 shell 都会
      # source 一次，不去重会让 PATH 每开一个 shell 就多一截。
      case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) export PATH="$PATH:$HOME/.local/bin" ;;
      esac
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

      # 开关 OpenCode 的 openai-context-caps 插件（改了 ~/.config/opencode/opencode.jsonc
      # 后 OpenCode 会自动热重载；支持带注释的 JSONC，修改时规范化为 JSON）。
      # 用法：opencode-caps on|off|toggle|status
      opencode-caps() {
        local node=${pkgs.nodejs}/bin/node
        local f="$HOME/.config/opencode/opencode.jsonc"
        local r="-opencode.provider.openai-context-caps"
        local cmd="status"
        [ $# -gt 0 ] && cmd="$1"
        case "$cmd" in
          on|off|toggle|status) ;;
          *)
            echo "usage: opencode-caps <on|off|toggle|status>" >&2
            return 2
            ;;
        esac
        "$node" - "$f" "$r" "$cmd" <<'NODE'
const fs = require("node:fs");
const path = require("node:path");
const [file, plugin, cmd] = process.argv.slice(2);

function parseJsonc(text) {
  let stripped = "";
  let inString = false;
  let escaped = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    const next = text[i + 1];
    if (inString) {
      stripped += ch;
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') {
      inString = true;
      stripped += ch;
      continue;
    }
    if (ch === "/" && next === "/") {
      i += 2;
      while (i < text.length && text[i] !== "\n") i += 1;
      i -= 1;
      continue;
    }
    if (ch === "/" && next === "*") {
      i += 2;
      while (i + 1 < text.length && !(text[i] === "*" && text[i + 1] === "/")) i += 1;
      i += 1;
      continue;
    }
    stripped += ch;
  }
  let out = "";
  inString = false;
  escaped = false;
  for (let i = 0; i < stripped.length; i += 1) {
    const ch = stripped[i];
    if (inString) {
      out += ch;
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') {
      inString = true;
      out += ch;
      continue;
    }
    if (ch === ",") {
      let j = i + 1;
      while (j < stripped.length && /\s/.test(stripped[j])) j += 1;
      if (stripped[j] === "}" || stripped[j] === "]") continue;
    }
    out += ch;
  }
  return JSON.parse(out);
}

let raw = "";
let exists = false;
try {
  raw = fs.readFileSync(file, "utf8");
  exists = raw.trim().length > 0;
} catch (error) {
  if (error.code !== "ENOENT") throw error;
}
let data = {};
if (exists) {
  try {
    data = parseJsonc(raw);
  } catch (error) {
    console.error("opencode-caps: " + file + " is not valid JSONC: " + error.message);
    process.exit(1);
  }
  if (data === null || typeof data !== "object" || Array.isArray(data)) {
    console.error("opencode-caps: " + file + " must contain a JSON object");
    process.exit(1);
  }
}
const plugins = Array.isArray(data.plugins) ? data.plugins : [];
const disabled = plugins.includes(plugin);
if (cmd === "status") {
  console.log(disabled
    ? "openai-context-caps: disabled (full models.dev window)"
    : "openai-context-caps: enabled (GPT caps active)");
  process.exit(0);
}
let next = data;
let changed = false;
const action = cmd === "toggle" ? (disabled ? "on" : "off") : cmd;
if (action === "on" && disabled) {
  next = { ...data, plugins: plugins.filter((entry) => entry !== plugin) };
  if (next.plugins.length === 0) delete next.plugins;
  changed = true;
} else if (action === "off" && !disabled) {
  next = { ...data, plugins: [...plugins.filter((entry) => entry !== plugin), plugin] };
  changed = true;
}
if (changed) {
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  let mode = 0o600;
  try {
    mode = fs.statSync(file).mode & 0o777;
  } catch {}
  const tmp = file + ".tmp-" + process.pid;
  try {
    fs.writeFileSync(tmp, JSON.stringify(next, null, 2) + "\n", { mode });
    fs.renameSync(tmp, file);
  } catch (error) {
    try { fs.unlinkSync(tmp); } catch {}
    console.error("opencode-caps: failed to update " + file + ": " + error.message);
    process.exit(1);
  }
}
console.log(action === "on"
  ? "openai-context-caps enabled (GPT caps active)"
  : "openai-context-caps disabled (full models.dev window)");
NODE
      }
      complete -W "on off toggle status" opencode-caps
    '';
  };
}

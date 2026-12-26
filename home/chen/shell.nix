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

  # 不放在 plugins/ 下：只有 `opencode-caps 500k` 显式选择时才加载。
  # 跟随 OpenCode 2.6.7 的 openai-context-caps，限制输入并为回复留出空间。
  # 仅修改本次运行的模型对象，切换策略无需覆盖或回滚用户的 limit。
  xdg.configFile."opencode/nixos-gpt-500k".source = pkgs.writeTextDir "server.js" ''
    export default {
      id: "nixos.gpt-500k",
      async setup(ctx) {
        // OpenCode 2.6.7 先折叠 provider，再构建模型。ConfigProviderPlugin
        // 会为显式 limit（即使只配一个字段）替换整个 limit 对象。
        // 比较 provider 中的原始引用，不比较 model editor 的可写副本。
        const defaults = new Map();
        await ctx.provider.transform((providers) => {
          defaults.clear();
          for (const [id, model] of providers.get("openai")?.models ?? []) {
            defaults.set(id, model.limit);
          }
        });
        await ctx.model.transform((editor) => {
          const source = editor.provider.get("openai")?.models;
          for (const model of editor.list("openai")) {
            if (!model.id.startsWith("gpt-") || (model.type ?? "chat") !== "chat") continue;
            if (defaults.has(model.id)) {
              if (defaults.get(model.id) !== source?.get(model.id)?.limit) continue;
            } else {
              // 别名继承的是深拷贝。只限制仍沿用目录窗口的别名，
              // 不给自定义模型猜测上限，也不截断用户指定的部分字段。
              const base = defaults.get(model.modelID);
              if (!base || ["context", "input", "output"].some((k) => base[k] !== model.limit[k])) continue;
            }
            const { context, input, output } = model.limit;
            const window = input && context ? Math.min(input, context) : input || context;
            if (!(window > 500000)) continue;
            model.limit.input = 500000;
            if (context) model.limit.context = Math.min(context, 500000 + (output || 0));
          }
        });
      },
    };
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

      # 控制 OpenCode 的 GPT 上下文策略（改了 ~/.config/opencode/opencode.jsonc
      # 后 OpenCode 会自动热重载；支持带注释的 JSONC，修改时规范化为 JSON）。
      # 用法：
      #   on     启用内置 openai-context-caps 插件（GPT caps active）
      #   off    禁用内置限额，保留手工配置
      #   500k   用本地插件限制 GPT 输入上限，不放大小窗口，不改用户 limit
      #   toggle 在内置插件启用/禁用之间切换
      #   migrate-500k  确认旧版写入的 500000/500000 配对后显式迁移
      #   status 查看当前状态
      opencode-caps() {
        local node=${pkgs.nodejs}/bin/node
        local f="''${XDG_CONFIG_HOME:-$HOME/.config}/opencode/opencode.jsonc"
        local r="-opencode.provider.openai-context-caps"
        local cmd="status"
        [ $# -gt 0 ] && cmd="$1"
        case "$cmd" in
          on|off|500k|migrate-500k|toggle|status) ;;
          *)
            echo "usage: opencode-caps <on|off|500k|migrate-500k|toggle|status>" >&2
            return 2
            ;;
        esac
        "$node" - "$f" "$r" "$cmd" <<'NODE'
const fs = require("node:fs");
const path = require("node:path");
const [file, plugin, cmd] = process.argv.slice(2);
const localCap = "./nixos-gpt-500k";

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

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
  if (!isObject(data)) {
    console.error("opencode-caps: " + file + " must contain a JSON object");
    process.exit(1);
  }
}
if (data.plugins !== undefined && !Array.isArray(data.plugins)) {
  console.error("opencode-caps: plugins 必须是数组，未修改配置");
  process.exit(1);
}
const plugins = data.plugins ?? [];
const disabled = plugins.includes(plugin);
const legacy = Object.entries(data.providers?.openai?.models ?? {}).filter(([id, entry]) =>
  id.startsWith("gpt-") && entry?.limit?.context === 500000 && entry.limit.input === 500000);
if (legacy.length && cmd !== "migrate-500k") {
  console.error("保留 " + legacy.length + " 组已有 500000/500000 限额。确认全为旧工具生成后可运行 opencode-caps migrate-500k。");
}
if (cmd === "status") {
  console.log("openai-context-caps: " + (plugins.includes(localCap) ? "500k" : disabled ? "off" : "on"));
  if (legacy.length) console.log(legacy.map(([id]) => id).join(", "));
  process.exit(0);
}
const action = cmd === "toggle" ? (disabled ? "on" : "off") : cmd === "migrate-500k" ? "500k" : cmd;
if (action === "500k" && !fs.existsSync(path.resolve(path.dirname(file), localCap, "server.js"))) {
  console.error("opencode-caps: 未找到 Home Manager 部署的 500k 插件，未修改配置");
  process.exit(1);
}
const before = JSON.stringify(data);
if (cmd === "migrate-500k" && legacy.length) {
  const models = data.providers.openai.models;
  for (const [id, entry] of legacy) {
    delete entry.limit.context;
    delete entry.limit.input;
    if (!Object.keys(entry.limit).length) delete entry.limit;
    if (!Object.keys(entry).length) delete models[id];
  }
  if (!Object.keys(models).length) delete data.providers.openai.models;
  if (!Object.keys(data.providers.openai).length) delete data.providers.openai;
  if (!Object.keys(data.providers).length) delete data.providers;
}
const nextPlugins = plugins.filter((entry) => entry !== plugin && entry !== localCap);
if (action !== "on") nextPlugins.push(plugin);
if (action === "500k") nextPlugins.push(localCap);
if (nextPlugins.length === 0) delete data.plugins;
else data.plugins = nextPlugins;
if (before !== JSON.stringify(data)) {
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  let mode = 0o600;
  try {
    mode = fs.statSync(file).mode & 0o777;
  } catch {}
  const tmp = file + ".tmp-" + process.pid;
  try {
    fs.writeFileSync(tmp, JSON.stringify(data, null, 2) + "\n", { mode, flag: "wx" });
    fs.renameSync(tmp, file);
  } catch (error) {
    if (error.code !== "EEXIST") try { fs.unlinkSync(tmp); } catch {}
    console.error("opencode-caps: failed to update " + file + ": " + error.message);
    process.exit(1);
  }
}
console.log("openai-context-caps: " + action);
NODE
      }
      complete -W "on off 500k migrate-500k toggle status" opencode-caps
    '';
  };
}

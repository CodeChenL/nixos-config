{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  nodejs,
  python3,
  makeBinaryWrapper,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "agy-fast";
  version = "0.4.1";

  src = fetchFromGitHub {
    owner = "INK-Q";
    repo = "agy-fast";
    rev = "801003b732c1017b6cfc9020ff28dec38fad2426";
    hash = "sha256-qGWwk2Wql2b2XekNSTxdtJBFJoHLXpJwTPsEXD83nCI=";
  };

  nativeBuildInputs = [
    python3
    makeBinaryWrapper
  ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall

    pluginDir="$out/share/antigravity/plugins/agy-fast"
    mkdir -p "$pluginDir/rules" "$pluginDir/assets" "$pluginDir/dist" "$pluginDir/scripts"

    # 按上游 scripts/install.mjs 的 RUNTIME_FILES 列表打包运行期文件，避免将
    # 文档、测试与开发源码带入插件目录。
    install -m 0644 plugin.json mcp_config.json hooks.json LICENSE "$pluginDir/"
    install -m 0644 rules/AGENTS.md "$pluginDir/rules/"
    install -m 0644 assets/logo.svg "$pluginDir/assets/"
    install -m 0644 \
      dist/mcp-server.mjs \
      dist/session-start.mjs \
      dist/benchmark.mjs \
      dist/updater.mjs \
      "$pluginDir/dist/"
    install -m 0755 scripts/install.mjs "$pluginDir/scripts/"

    # 固定 Node.js 绝对路径，避免 GUI / 非登录 shell / 无全局 nodejs 的无头主机
    # 找不到 node 或命中旧版本。SessionStart 直接执行同一构建内的脚本，不搜索工作区副本。
    python3 - "$pluginDir" "${nodejs}/bin/node" <<'PY'
import json
import pathlib
import shlex
import sys

plugin_dir = pathlib.Path(sys.argv[1])
node_bin = sys.argv[2]

mcp_path = plugin_dir / "mcp_config.json"
mcp_cfg = json.loads(mcp_path.read_text(encoding="utf-8"))
fast_srv = mcp_cfg.get("mcpServers", {}).get("fast")
if not isinstance(fast_srv, dict) or fast_srv.get("command") != "node":
    raise SystemExit("agy-fast: unexpected mcp_config.json structure")
fast_srv["command"] = node_bin
mcp_path.write_text(json.dumps(mcp_cfg, indent=2) + "\n", encoding="utf-8")

hooks_path = plugin_dir / "hooks.json"
hooks_cfg = json.loads(hooks_path.read_text(encoding="utf-8"))
entries = hooks_cfg.get("agy-fast-snapshot", {}).get("SessionStart")
if not isinstance(entries, list) or not entries:
    raise SystemExit("agy-fast: unexpected hooks.json structure")
cmd = entries[0].get("command")
if not isinstance(cmd, str) or not cmd.startswith("node -e "):
    raise SystemExit("agy-fast: unexpected SessionStart hook command")
entries[0]["command"] = shlex.join([node_bin, str(plugin_dir / "dist/session-start.mjs")])
hooks_path.write_text(json.dumps(hooks_cfg, indent=2) + "\n", encoding="utf-8")
PY

    # 暴露 CLI 包装命令：agy-fast-mcp 可供 Swarm Worker CLI 直接调用，
    # 无需在上游 scripts/install.mjs 中向 ~/.local/bin 写入命令式 shim。
    makeBinaryWrapper "${nodejs}/bin/node" "$out/bin/agy-fast" \
      --add-flags "$pluginDir/scripts/install.mjs"
    makeBinaryWrapper "${nodejs}/bin/node" "$out/bin/agy-fast-mcp" \
      --add-flags "$pluginDir/dist/mcp-server.mjs"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    pluginDir="$out/share/antigravity/plugins/agy-fast"
    "${nodejs}/bin/node" --check "$pluginDir/dist/mcp-server.mjs"
    "${nodejs}/bin/node" --check "$pluginDir/dist/session-start.mjs"
    "${nodejs}/bin/node" --check "$pluginDir/scripts/install.mjs"
    "$out/bin/agy-fast-mcp" --help >/dev/null

    runHook postInstallCheck
  '';

  passthru = {
    pluginDir = "${finalAttrs.finalPackage}/share/antigravity/plugins/agy-fast";
  };

  meta = {
    description = "Non-invasive Antigravity MCP and SessionStart plugin for batched search, edits, outlines, and checks";
    homepage = "https://github.com/INK-Q/agy-fast";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
})

{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  nodejs,
  python3,
  # 与上游 scripts/install.mjs 默认行为一致：DEFAULT_SETTINGS.externalSubagents=false 时
  # 不安装 hooks.json / mcp_config.json / skills/external-subagent，避免无谓常驻
  # external MCP 进程与 PreToolUse hook；如需启用外部 Codex/Claude 子代理再覆写为 true。
  enableExternalSubagents ? false,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "agy-powertools";
  version = "2.20.27";

  src = fetchFromGitHub {
    owner = "WhiteBr1ck";
    repo = "agy-powertools";
    rev = "6c88fbd34f427f8c012b1d886dc41f1250f983ad";
    hash = "sha256-4iFKCQ9AwZvjs5+JS6u+7eZYXpYUjNeSGEEE16w+eXE=";
  };

  nativeBuildInputs = [
    python3
  ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall

    pluginDir="$out/share/antigravity/plugins/agy-powertools"
    mkdir -p \
      "$pluginDir/assets" \
      "$pluginDir/docs" \
      "$pluginDir/plugins" \
      "$pluginDir/scripts" \
      "$pluginDir/sidecars/inspector" \
      "$pluginDir/skills"

    install -m 0644 plugin.json package.json project.json LICENSE "$pluginDir/"
    install -m 0644 assets/logo.svg "$pluginDir/assets/"
    install -m 0644 docs/{COMPANION_PLUGINS,CUSTOM_CSS_AGENT,SYNC_AGENT}.md "$pluginDir/docs/"
    install -m 0644 plugins/registry.json "$pluginDir/plugins/"

    cp -r lib "$pluginDir/lib"
    cp -r skills/branch-session "$pluginDir/skills/branch-session"
    cp -r sidecars/inspector/. "$pluginDir/sidecars/inspector/"

    # 按上游 lib/package.mjs 的 runtimeScripts 集合保留运行期脚本。
    for script in \
      install.mjs \
      uninstall.mjs \
      update-worker.mjs \
      relaunch-worker.mjs \
      telemetry-hook.mjs \
      external-agent-mcp.mjs \
      external-worker-hook.mjs \
      fork-session.mjs \
      build-release.mjs \
      sync.mjs; do
      install -m 0644 "scripts/$script" "$pluginDir/scripts/"
    done

    ${lib.optionalString enableExternalSubagents ''
      install -m 0644 hooks.json mcp_config.json "$pluginDir/"
      cp -r skills/external-subagent "$pluginDir/skills/external-subagent"
    ''}

    # 固定 sidecar（以及可选 externalSubagents 组件）的 Node.js 绝对路径，
    # 避免桌面会话 PATH 差异或非登录 shell 找不到 >= 22.13 的 node。
    python3 - "$pluginDir" "${nodejs}/bin/node" "${lib.boolToString enableExternalSubagents}" <<'PY'
import json
import pathlib
import shlex
import sys

plugin_dir = pathlib.Path(sys.argv[1])
node_bin = sys.argv[2]
enable_ext = sys.argv[3] == "true"

sidecar_path = plugin_dir / "sidecars" / "inspector" / "sidecar.json"
sidecar_cfg = json.loads(sidecar_path.read_text(encoding="utf-8"))
if sidecar_cfg.get("command") != "node":
    raise SystemExit("agy-powertools: unexpected sidecar.json command")
sidecar_cfg["command"] = node_bin
sidecar_path.write_text(json.dumps(sidecar_cfg, indent=2) + "\n", encoding="utf-8")

if enable_ext:
    mcp_path = plugin_dir / "mcp_config.json"
    mcp_cfg = json.loads(mcp_path.read_text(encoding="utf-8"))
    ext_srv = mcp_cfg.get("mcpServers", {}).get("external")
    if not isinstance(ext_srv, dict) or ext_srv.get("command") != "node":
        raise SystemExit("agy-powertools: unexpected mcp_config.json structure")
    ext_srv["command"] = node_bin
    ext_srv["args"] = ["''${PLUGIN_ROOT}/scripts/external-agent-mcp.mjs"]
    mcp_path.write_text(json.dumps(mcp_cfg, indent=2) + "\n", encoding="utf-8")

    hooks_path = plugin_dir / "hooks.json"
    hooks_cfg = json.loads(hooks_path.read_text(encoding="utf-8"))
    wakeup_hook = (
        hooks_cfg.get("agy-powertools/external-wakeup", {})
        .get("PreToolUse", [{}])[0]
        .get("hooks", [{}])[0]
    )
    if wakeup_hook.get("command") != "node ./scripts/external-worker-hook.mjs":
        raise SystemExit("agy-powertools: unexpected external-wakeup hook command")
    wakeup_hook["command"] = (
        f"{shlex.quote(node_bin)} "
        f"{shlex.quote(str(plugin_dir / 'scripts' / 'external-worker-hook.mjs'))}"
    )
    telemetry = hooks_cfg.get("agy-powertools-telemetry", {})
    for phase in ("PreInvocation", "PostInvocation"):
        items = telemetry.get(phase, [])
        if items and isinstance(items[0], dict):
            cmd = items[0].get("command", "")
            prefix = "node ./scripts/telemetry-hook.mjs "
            if cmd.startswith(prefix):
                items[0]["command"] = (
                    f"{shlex.quote(node_bin)} "
                    f"{shlex.quote(str(plugin_dir / 'scripts' / 'telemetry-hook.mjs'))} "
                    + cmd[len(prefix):]
                )
    hooks_path.write_text(json.dumps(hooks_cfg, indent=2) + "\n", encoding="utf-8")
PY

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    pluginDir="$out/share/antigravity/plugins/agy-powertools"
    "${nodejs}/bin/node" --check "$pluginDir/sidecars/inspector/main.mjs"
    "${nodejs}/bin/node" --check "$pluginDir/scripts/fork-session.mjs"
    "${nodejs}/bin/node" --check "$pluginDir/scripts/external-agent-mcp.mjs"
    "${nodejs}/bin/node" --check "$pluginDir/scripts/external-worker-hook.mjs"

    runHook postInstallCheck
  '';

  passthru = {
    pluginDir = "${finalAttrs.finalPackage}/share/antigravity/plugins/agy-powertools";
  };

  meta = {
    description = "Native UI enhancements, session branching, context telemetry, and usage dashboard for Antigravity 2.0 Desktop App";
    homepage = "https://github.com/WhiteBr1ck/agy-powertools";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
})

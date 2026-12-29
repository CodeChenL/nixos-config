{ final, prev }:

# nixpkgs-unstable 的 antigravity-hub 落后上游（锁定 2.38.0）；这里只替换
# 二进制来源与版本元数据，复用 nixpkgs 的 autoPatchelf / 桌面项 / 图标提取 /
# Wayland wrapper 逻辑。来源清单对应上游 2.43.1（buildId 4643048328658944）。
let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
  system = prev.stdenv.hostPlatform.system;
  source =
    sources.platforms.${system}
      or (throw "Unsupported system for antigravity-hub: ${system}");
in
final.unstable.antigravity-hub.overrideAttrs (old: {
  version = sources.version;
  src = final.fetchurl {
    inherit (source) url hash;
  };
  # 2.43.1 起上游 Linux 归档内主可执行文件由 antigravity 更名为 antigravity-app；
  # 保留上游 postFixup 的 gappsWrapperArgs 与 Wayland 参数，对外命令仍为 bin/antigravity。
  # 同时为 agy-powertools 注入仅监听本机回环随机端口的 --remote-debugging-port=0
  # （写入 ~/.config/Antigravity/DevToolsActivePort），跳过 ELECTRON_RUN_AS_NODE、
  # --version/--help 及调用方已显式指定调试端口的场景。
  postFixup =
    let
      renamed = final.lib.strings.trim (
        builtins.replaceStrings
          [ "$out/share/antigravity/antigravity " ]
          [ "$out/share/antigravity/antigravity-app " ]
          (old.postFixup or "")
      );
    in
    ''
      ${renamed} \
        --run '
          _agy_skip_cdp=0
          if [ -n "''${ELECTRON_RUN_AS_NODE:-}" ]; then
            _agy_skip_cdp=1
          else
            for _agy_arg in "$@"; do
              case "$_agy_arg" in
                --remote-debugging-port|--remote-debugging-port=*|--version|-v|--help|-h)
                  _agy_skip_cdp=1
                  break
                  ;;
              esac
            done
          fi
          if [ "$_agy_skip_cdp" = 0 ]; then
            set -- --remote-debugging-port=0 "$@"
          fi
        '
    '';
  passthru = (old.passthru or { }) // {
    buildId = sources.buildId;
    inherit sources;
  };
  meta = (old.meta or { }) // {
    platforms = builtins.attrNames sources.platforms;
  };
})

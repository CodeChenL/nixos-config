{ final, prev }:

# nixpkgs-unstable 的 antigravity-cli 落后上游；这里只替换二进制来源，
# 复用 nixpkgs 的 autoPatchelf/安装校验逻辑。来源清单对应上游 1.6.5（上游已不再发布 musl 构建，仅保留 glibc/darwin 平台）。
let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
  platform = prev.stdenv.hostPlatform;
  source =
    if platform.isDarwin
    then sources.platforms.${platform.system}.libSystem
    else sources.platforms.${platform.system}.${platform.libc};
in
final.unstable.antigravity-cli.overrideAttrs (old: {
  version = sources.version;
  src = final.fetchurl {
    inherit (source) url hash;
  };
  passthru = (old.passthru or { }) // {
    inherit sources;
  };
})

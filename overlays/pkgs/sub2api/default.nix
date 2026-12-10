{ inputs, final, prev }:
let
  version = "0.2.28";
  src = prev.fetchurl {
    url = "https://github.com/Wei-Shaw/sub2api/releases/download/v${version}/sub2api_${version}_linux_amd64.tar.gz";
    # 2026-12-08：官方 checksums.txt 校验 sha256=f6c603fcc6b4f98db85105cf2479ffacb36629d361eb1c27f1d758b58c31b75d，
    # 与 nix store prefetch-file 实测一致（下载中途断过一次、续传后仍与官方一致）。
    hash = "sha256-9sYD/Ma0+Y24UQXPJHn/rLNmKdNh6xwn8ddYtYwxt10=";
  };
in
prev.stdenv.mkDerivation {
    pname = "sub2api";
    inherit version src;

    nativeBuildInputs = [ prev.gnutar prev.gzip ];

    dontBuild = true;
    dontConfigure = true;

    unpackPhase = ''
      mkdir -p source
      tar xzf $src -C source
    '';

    installPhase = ''
      mkdir -p $out/bin
      cp source/sub2api $out/bin/
      chmod +x $out/bin/sub2api
    '';

    meta = with prev.lib; {
      description = "AI API Gateway Platform for Subscription Quota Distribution";
      homepage = "https://github.com/Wei-Shaw/sub2api";
      license = licenses.lgpl3Only;
      platforms = [ "x86_64-linux" ];
    };
  }

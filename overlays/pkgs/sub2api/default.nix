{ inputs, final, prev }:
let
  version = "0.2.33";
  src = prev.fetchurl {
    url = "https://github.com/Wei-Shaw/sub2api/releases/download/v${version}/sub2api_${version}_linux_amd64.tar.gz";
    # 官方 checksums.txt：sha256=221100a8ceda174b6a7d315b5c353906757350d9ffdc859a04a2b3c59aeffb97。
    hash = "sha256-IhEAqM7aF0tqfTFbXDU5BnVzUNn/3IWaBKKzxZrv+5c=";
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

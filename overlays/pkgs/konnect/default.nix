{ inputs, final, prev }:

let
  # v0.13.0 的 tag commit（0.11.0 时 pin 的是 a22ad21）。
  konnectRev = "6bbe3e4f890ba1d37c0e5d5f38ccd03d90958c9e";
  # fetchzip 的 hash 是解包后 NAR 的 hash，不是 tarball 字节的 hash；
  # 用 `nix store prefetch-file` 量会得到错的字节哈希（实测 tarball 字节为
  # sha256-yl1NWeTT…，fetchzip 需要的是下面这个）。
  skillSrc = final.fetchzip {
    url = "https://github.com/mixelpixx/Konnect/archive/${konnectRev}.tar.gz";
    hash = "sha256-8grXUwq5L25TFBSylB36yAaEPfNV7dos9kf+1UH6xDg=";
  };
in

final.callPackage (
  {
    lib,
    stdenv,
    fetchurl,
    autoPatchelfHook,
    patchelf,
    unzip,
    cairo,
    dbus,
    gdk-pixbuf,
    glib,
    gtk3,
    libsoup_3,
    webkitgtk_4_1,
    skillSrc,
  }:

  stdenv.mkDerivation (finalAttrs: {
    pname = "konnect";
    version = "0.13.0";

    src = fetchurl {
      url = "https://github.com/mixelpixx/Konnect/releases/download/v${finalAttrs.version}/konnect-pcm-v${finalAttrs.version}-linux.zip";
      hash = "sha256-JM9gA9KGBFKMtAsx3ikTeH2xW7+o0R/lfF5QcNdS0RM=";
    };

    nativeBuildInputs = [
      autoPatchelfHook
      patchelf
      unzip
    ];

    buildInputs = [
      cairo
      dbus
      gdk-pixbuf
      glib
      gtk3
      libsoup_3
      stdenv.cc.cc.lib
      webkitgtk_4_1
    ];

    unpackPhase = ''
      runHook preUnpack
      ${unzip}/bin/unzip -q "$src"
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall

      mkdir -p "$out/bin" "$out/share/kicad/plugins/konnect" "$out/share/kicad/konnect" "$out/share/agents/skills"

      cp -a plugins/bin/konnect "$out/bin/konnect"
      cp -a plugins/bin/schematic-viewer "$out/bin/schematic-viewer"
      cp -a plugins/. "$out/share/kicad/plugins/konnect/"
      cp -a metadata.json "$out/share/kicad/konnect/metadata.json"
      cp -a "${skillSrc}/crates/konnect/assets/skills/." "$out/share/agents/skills/"

      # konnect skill 的 SKILL.md 引用 references/reliability-contract.md，但该文件
      # 不在 assets/skills 里——上游 crates/konnect/src/manifest.rs:35-40 用
      # include_str!("../../../docs/RELIABILITY_CONTRACT.md") 在编译期注入。nix 侧
      # 必须手工补齐，否则安装出的 skill 链接失效（0.11.0 无此引用，0.13.0 引入）。
      # 上面的 cp -a 保留了源树的只读权限，需先放开才能建子目录。
      chmod -R u+w "$out/share/agents/skills/konnect"
      install -Dm644 "${skillSrc}/docs/RELIABILITY_CONTRACT.md" \
        "$out/share/agents/skills/konnect/references/reliability-contract.md"

      runHook postInstall
    '';

    meta = {
      description = "Native KiCad MCP server for AI-assisted PCB design";
      homepage = "https://github.com/mixelpixx/Konnect";
      license = lib.licenses.agpl3Only;
      mainProgram = "konnect";
      platforms = [ "x86_64-linux" ];
    };
  })
  ) { inherit skillSrc; }

{ final, prev, ... }:

let
  version = "0.13.0";
  konnectRev = "6bbe3e4f890ba1d37c0e5d5f38ccd03d90958c9e";
  # 只复用同版本的 Tauri 查看器；独立 MCP 和 KiCad 插件必须使用同一份打过补丁的服务端。
  pcm = final.fetchurl {
    url = "https://github.com/mixelpixx/Konnect/releases/download/v${version}/konnect-pcm-v${version}-linux.zip";
    hash = "sha256-JM9gA9KGBFKMtAsx3ikTeH2xW7+o0R/lfF5QcNdS0RM=";
  };
in
prev.rustPlatform.buildRustPackage {
  pname = "konnect";
  inherit version;
  src = final.fetchzip {
    url = "https://github.com/mixelpixx/Konnect/archive/${konnectRev}.tar.gz";
    hash = "sha256-8grXUwq5L25TFBSylB36yAaEPfNV7dos9kf+1UH6xDg=";
  };
  cargoHash = "sha256-q/cWeNORFjPp3YFoiICGQVGolL7hd+oCu3Fvj+8IhUc=";

  # PR #910：list_zones / delete_zone，按 UUID、来源和整板 revision 删除单个区域。
  # 0.13.0 的 handler.rs 末尾少了一组无关测试，追加分派测试时首行上下文不同。
  patches = [
    (final.fetchpatch {
      url = "https://github.com/mixelpixx/Konnect/commit/19b55e7ca671cf15ff17ee4cfb873589d123734c.patch";
      hash = "sha256-Rjuhx4/BM6TFGroxV3tv4Mi18HCZz/zFjXzev+l48FA=";
    })
  ];
  patchFlags = [ "-p1" "--fuzz=1" ];

  nativeBuildInputs = with prev; [
    cmake
    pkg-config
    protobuf
    autoPatchelfHook
    unzip
    jq
  ];
  buildInputs = with prev; [
    aws-lc
    sqlite
    # 官方 schematic-viewer 的运行库。
    cairo
    dbus
    gdk-pixbuf
    glib
    gtk3
    libsoup_3
    stdenv.cc.cc.lib
    webkitgtk_4_1
  ];
  env = {
    KONNECT_BUILD_COMMIT = konnectRev;
    PROTOC = "${prev.protobuf}/bin/protoc";
    PROTOC_INCLUDE = "${prev.protobuf}/include";
  };
  cargoBuildFlags = [ "-p" "konnect" "--bin" "konnect" ];
  cargoTestFlags = [ "-p" "konnect-core" "--lib" ];
  # 保存态板卡即使只读也需要创建文档锁，不能使用 Nix 沙箱的只读 HOME。
  preCheck = ''
    export KONNECT_STATE_DIR="$TMPDIR/konnect-state"
    mkdir -p "$KONNECT_STATE_DIR"
  '';
  checkFlags = [
    "pcb_board_zones::"
    "zone_deletion_dispatch_tests::"
    "reliability_contract_inventory_is_reviewed_and_bounded"
  ];

  postInstall = ''
    unzip -p ${pcm} plugins/bin/schematic-viewer > "$out/bin/schematic-viewer"
    chmod +x "$out/bin/schematic-viewer"

    pluginDir="$out/share/kicad/plugins/konnect"
    mkdir -p "$pluginDir/bin" "$out/share/kicad/konnect" "$out/share/agents/skills"
    install -m644 plugin/{__init__,native_bridge,settings_dialog}.py "$pluginDir/"
    install -Dm644 packaging/resources/icon.png "$pluginDir/resources/icon.png"
    jq '.actions[].entrypoint = "bin/konnect"' plugin/plugin.json > "$pluginDir/plugin.json"
    cp -r crates/konnect/assets/skills/. "$out/share/agents/skills/"
    # 与上游 manifest.rs 的 include_str! 一致，使用补丁后的可靠性约定。
    install -Dm644 docs/RELIABILITY_CONTRACT.md \
      "$out/share/agents/skills/konnect/references/reliability-contract.md"

    # autoPatchelfHook 完成后再复制 ELF，按上游 build-pcm.sh 计入 PCM 顶层图标。
    installKonnectAddon() {
      local pluginDir="$out/share/kicad/plugins/konnect" size
      cp "$out/bin/"{konnect,schematic-viewer} "$pluginDir/bin/"
      size=$(find "$pluginDir" packaging/resources/icon.png -type f -printf '%s\n' | awk '{sum += $1} END {print sum}')
      jq --argjson size "$size" \
        '.versions[0] += {platforms: ["linux"], install_size: $size}' \
        packaging/metadata.json > "$out/share/kicad/konnect/metadata.json"
    }
    postFixupHooks+=(installKonnectAddon)
  '';

  meta = {
    description = "Native KiCad MCP server with revision-bound zone deletion (PR #910)";
    homepage = "https://github.com/mixelpixx/Konnect";
    license = prev.lib.licenses.agpl3Only;
    mainProgram = "konnect";
    platforms = [ "x86_64-linux" ];
  };
}

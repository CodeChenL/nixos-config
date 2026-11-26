# overlays/pkgs/natfrp-service/default.nix
{ inputs, final, prev }:

final.callPackage (
    { lib, stdenvNoCC, fetchzip, zstd }:
    let
      version = "3.1.8";
      arch = if final.stdenv.hostPlatform.isAarch64 then "arm64" else "amd64";
      hash = if final.stdenv.hostPlatform.isAarch64
        # 2026-10-07 厂商整目录重传资产后 arm64 内容变更；2026-11-18 以
        # nix-prefetch-url --unpack 实测更新（amd64 未变，仍与原钉版一致）。
        # 新包经 binfmt 验证：frpc 0.51.0-sakura-15 / natfrp-service 3.1.8。
        then "sha256-SoTbGmCdxbStCn/gxW0Xq4VCUH1kIF1KK1vqU1+5GyA="
        else "sha256-H9pWNr4gOYk2fYMRUpKyGDHVA5d6ur9Jr6sbReab3vI=";
    in
    stdenvNoCC.mkDerivation {
      pname = "natfrp-service";
      inherit version;

      src = fetchzip {
        url = "https://nya.globalslb.net/natfrp/client/launcher-unix/${version}/natfrp-service_linux_${arch}.tar.zst";
        inherit hash;
        nativeBuildInputs = [ zstd ];
        stripRoot = false;
      };

      installPhase = ''
        runHook preInstall

        install -Dm755 frpc $out/bin/frpc
        install -Dm755 natfrp-service $out/bin/natfrp-service

        runHook postInstall
      '';

      dontPatchELF = true;
      dontStrip = true;

      meta = {
        description = "SakuraFrp launcher service";
        homepage = "https://www.natfrp.com";
        license = lib.licenses.unfree;
        sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
        mainProgram = "natfrp-service";
        platforms = [ "x86_64-linux" "aarch64-linux" ];
      };
    }
  ) { }

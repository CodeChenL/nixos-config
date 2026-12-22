# overlays/pkgs/natfrp-service/default.nix
{ inputs, final, prev }:

final.callPackage (
    { lib, stdenvNoCC, fetchzip, zstd }:
    let
      version = "3.1.9";
      arch = if final.stdenv.hostPlatform.isAarch64 then "arm64" else "amd64";
      hash = if final.stdenv.hostPlatform.isAarch64
        # 2026-12-22 更新到 3.1.9，以 nix store prefetch-file --unpack 实测。
        then "sha256-vkMyY8BHb7eK3eeVWv/ndT8dyx3j14msrSz3iflM5zY="
        else "sha256-ELu0+t1T18pQuXR98QQWRZ6Xd114bj/2vsZ+UDsN4Yg=";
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

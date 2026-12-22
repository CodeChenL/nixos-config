{ stdenvNoCC }:

stdenvNoCC.mkDerivation {
  pname = "dsh-history-limit";
  version = "0.1.0";
  src = ./.;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp index.js client.js cordis.patch.yml package.json "$out/"
    runHook postInstall
  '';
}

{ final, ... }:

# nixpkgs 26.11 的 Ghidra 升到 12.2；ghidra-mcp 7.2.0 是针对 Ghidra 12.2 发布的
# （6.0.0 对应 12.1.4，已随 nixpkgs 更新失效）。
assert final.unstable.ghidra.version == "12.2";

let
  version = "7.2.0";

  bridge = final.unstable.python3Packages.buildPythonApplication {
    pname = "ghidra-mcp-bridge";
    inherit version;
    format = "wheel";

    src = final.fetchurl {
      url = "https://github.com/bethington/ghidra-mcp/releases/download/v${version}/ghidra_mcp_bridge-${version}-py3-none-any.whl";
      hash = "sha256-9GPruoe3JKJTadkWFjEpHE9h5u0HeVU1rAVVI8+7xKw=";
    };

    dependencies = with final.unstable.python3Packages; [
      mcp
      mcp-types
      pydantic
    ];
    pythonImportsCheck = [ "bridge_mcp_ghidra" ];

    meta = {
      description = "MCP bridge for Ghidra";
      homepage = "https://github.com/bethington/ghidra-mcp";
      license = final.lib.licenses.asl20;
      mainProgram = "bridge-mcp-ghidra";
      platforms = [ "x86_64-linux" ];
    };
  };

  extension = final.stdenvNoCC.mkDerivation {
    pname = "ghidra-mcp-extension";
    inherit version;

    src = final.fetchurl {
      url = "https://github.com/bethington/ghidra-mcp/releases/download/v${version}/GhidraMCP-${version}.zip";
      hash = "sha256-au1fp/p+HtIGzJ3pLJcpJT3mYcr1x49agKhMpJ9eKpQ=";
    };

    nativeBuildInputs = [ final.unzip ];
    dontUnpack = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      extensions_root="$out/lib/ghidra/Ghidra/Extensions"
      mkdir -p "$extensions_root"
      unzip -q "$src" -d "$extensions_root"
      test -d "$extensions_root/GhidraMCP"
      touch "$extensions_root/GhidraMCP/.dbDirLock"

      runHook postInstall
    '';

    meta = {
      description = "Ghidra extension for ghidra-mcp";
      homepage = "https://github.com/bethington/ghidra-mcp";
      license = final.lib.licenses.asl20;
      platforms = [ "x86_64-linux" ];
    };
  };

  ghidraWithExtension = final.symlinkJoin {
    name = "ghidra-with-mcp-${final.unstable.ghidra.version}";
    paths = [ (final.unstable.ghidra.withExtensions (_: [ extension ])) ];
    nativeBuildInputs = [ final.makeWrapper ];
    # ghidra-mcp >= v5.4.1 gates /run_script_inline and /run_ghidra_script
    # behind GHIDRA_MCP_ALLOW_SCRIPTS. The flag is read by the GhidraMCP
    # extension inside the Ghidra JVM, so it must be set on the Ghidra
    # launcher itself (the MCP bridge never inspects it).
    postBuild = ''
      wrapProgram $out/bin/ghidra --set GHIDRA_MCP_ALLOW_SCRIPTS 1
      wrapProgram $out/bin/ghidra-analyzeHeadless --set GHIDRA_MCP_ALLOW_SCRIPTS 1
    '';
  };
in
{
  inherit bridge extension ghidraWithExtension;
}

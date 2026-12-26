# Ponytail plugin encapsulation.
#
# `enable` is the single switch: when false, `tomlSection` is empty and no
# activations are registered.

{ lib, pkgs, enable }:

let
  ponytailMarketplaceName = "ponytail";
  ponytailPluginName = "ponytail";
  ponytailPluginId = "${ponytailPluginName}@${ponytailMarketplaceName}";
  ponytailPluginVersion = "5.4.0";
  ponytailRevision = "4b36f09c2754e7663f93afe1ee8b79b684e59356";
  ponytailSource = pkgs.fetchFromGitHub {
    owner = "DietrichGebert";
    repo = "ponytail";
    rev = ponytailRevision;
    sha256 = "025qyfsiymgrwvi9rhg39v0j14ji998xmdsvqh8ca8zlw4rlkm4h";
  };
  # The upstream marketplace entry itself points at floating main. Replace only
  # that selector with Codex's official local-source form, rooted at this fixed
  # Nix snapshot, so `codex plugin add` cannot fetch a moving revision.
  ponytailMarketplace = pkgs.runCommand "ponytail-marketplace-${ponytailPluginVersion}" { } ''
    mkdir -p "$out"
    cp -r ${ponytailSource}/. "$out/"
    chmod -R u+w "$out"
    manifest="$out/.agents/plugins/marketplace.json"
    ${pkgs.jq}/bin/jq -e '.plugins | (length == 1) and (.[0].name == "ponytail")' "$manifest" >/dev/null
    ${pkgs.jq}/bin/jq '.plugins[0].source = { source: "local", path: "." }' \
      "$manifest" > "$manifest.tmp"
    mv "$manifest.tmp" "$manifest"
  '';
  # Build the reference through the same official installer and marketplace.
  # Only the migrated plugin directory is retained; no config, credentials or
  # second runtime installation is needed during Home Manager activation.
  ponytailReference = pkgs.runCommand "ponytail-reference-${ponytailPluginVersion}" { } ''
    export HOME="$TMPDIR"
    export CODEX_HOME="$TMPDIR"
    ${pkgs.coreutils}/bin/cat > "$CODEX_HOME/config.toml" << EOF
[marketplaces.${ponytailMarketplaceName}]
source_type = "local"
source = "${ponytailMarketplace}"

[plugins."${ponytailPluginId}"]
enabled = true

[features]
plugins = true
EOF
    ${pkgs.master.codex}/bin/codex plugin add ${ponytailPluginId}
    mkdir -p "$out"
    cp -r "$CODEX_HOME/plugins/cache/${ponytailMarketplaceName}/${ponytailPluginName}/${ponytailPluginVersion}/." "$out/"
  '';
  hookTrustUpdater = pkgs.writeScript "hook-trust-updater.js" (builtins.readFile ./hook-trust-updater.js);

  tomlSection = lib.optionalString enable ''
    [marketplaces.${ponytailMarketplaceName}]
    source_type = "local"
    source = "${ponytailMarketplace}"

    [plugins."${ponytailPluginId}"]
    enabled = true
  '';

  activations = lib.optionalAttrs enable {
    installPonytail = lib.hm.dag.entryAfter [ "materializeCodexConfig" ] ''
      if [ -n "$DRY_RUN_CMD" ]; then
        printf '%s\n' "Would install Ponytail ${ponytailPluginVersion} from pinned Nix source ${ponytailRevision}"
      else
        ${pkgs.master.codex}/bin/codex plugin add ${ponytailPluginId}
      fi
    '';

    trustPonytailHooks = lib.hm.dag.entryAfter [ "installPonytail" ] ''
      if [ -n "$DRY_RUN_CMD" ]; then
        printf '%s\n' "Would verify Ponytail hook trust against the Nix-built official reference for ${ponytailRevision}"
      else
        PLUGIN_ROOT="$HOME/.codex/plugins/cache/${ponytailMarketplaceName}/${ponytailPluginName}/${ponytailPluginVersion}"
        ${pkgs.nodejs}/bin/node "${hookTrustUpdater}" plugin \
          "$PLUGIN_ROOT" "$HOME/.codex/config.toml" "${ponytailPluginId}" ${ponytailReference}
      fi
    '';
  };
in
{
  inherit tomlSection activations;
}

{ masterPrev }:
let
  adapter = ../codex-desktop-api-key;
  dreamSkinSource = import (adapter + "/dreamskin-source.nix") masterPrev.fetchFromGitHub;
  dreamSkinTheme = ../../../home/chen/codex-themes/i-think-you-should-just-laugh-0.0.1.zip;
  version = "26.1209.32027";
  src = masterPrev.fetchurl {
    url = "https://persistent.oaistatic.com/codex-app-prod/linux/deb/pool/main/c/chatgpt/chatgpt_${version}_amd64.deb";
    hash = "sha256-g11ucJ+moXHLZvdMSyBMCAUFOdydc5Y/MM2eHLT3U2E=";
  };
in
if masterPrev.stdenv.hostPlatform.system != "x86_64-linux"
then masterPrev.chatgpt
else masterPrev.chatgpt.overrideAttrs (old: {
  inherit version src;

  passthru = old.passthru // {
    source = old.passthru.source // {
      inherit version;
      src = {
        url = "https://persistent.oaistatic.com/codex-app-prod/linux/deb/pool/main/c/chatgpt/chatgpt_${version}_amd64.deb";
        hash = "sha256-g11ucJ+moXHLZvdMSyBMCAUFOdydc5Y/MM2eHLT3U2E=";
      };
      primaryRuntime = old.passthru.source.primaryRuntime // {
        version = "26.1210.11222";
        src = {
          url = "https://persistent.oaistatic.com/codex-primary-runtime/26.1210.11222/codex-primary-runtime-linux-x64-26.1210.11222.tar.xz";
          hash = "sha256-89wvE9QvJOpdH3S4yk/lWYxATr7wPZTp9wFsNIeSVYM=";
        };
      };
    };
  };

  nativeBuildInputs = old.nativeBuildInputs ++ [
    masterPrev.nodejs-slim
    masterPrev.unzip
  ];

  postPatch = (old.postPatch or "") + ''
    resources=usr/lib/chatgpt/resources
    stage="$TMPDIR/dreamskin"
    mkdir -p "$stage"/{theme,renderer}
    unzip -qn ${dreamSkinTheme} -d "$stage/theme"

    # Test the patch against the pristine upstream ASAR. Per-edit postconditions
    # in durable-login-patch.js also allow an already patched package to upgrade.
    mkdir -p "$stage/original"
    dpkg-deb -x ${src} "$stage/original"
    asar extract "$stage/original/usr/lib/chatgpt/resources/app.asar" "$stage/original/app"
    CODEX_DURABLE_LOGIN_BUNDLE="$stage/original/app/.vite/build/app-server-host.js" node --test ${adapter}/tests/durable-login.test.js

    asar extract "$resources/app.asar" "$stage/app"
    asar extract "$resources/webview.asar" "$stage/app"
    CODEX_BUNDLE_SOURCE_MAP=${adapter + "/bundle-source-map.js"} node ${adapter}/durable-login-patch.js "$stage/app"
    node --test ${adapter}/tests/workspace-resize.test.js
    CODEX_BUNDLE_SOURCE_MAP=${adapter + "/bundle-source-map.js"} node ${adapter}/dreamskin-patch.js "$stage/app" --source ${dreamSkinSource} --theme "$stage/theme" --allow-platform-mismatch
    node ${adapter}/terminal-resize-patch.js "$stage/app/webview/assets/async"
    node ${adapter}/workspace-resize-patch.js "$stage/app/webview/assets/async"
    # workspace-resize-patch.js skips its content-addressed CSS compatibility fix
    # on a hash/count mismatch; fail the build instead of silently losing it.
    test -f "$stage/app/webview/assets/workspace-style-properties.js"
    grep -Fq '/assets/workspace-style-properties.js' "$stage/app/webview/index.html"
    grep -Fq '/assets/workspace-style-properties.js' "$stage/app/webview/detached-window.html"
    mv "$stage/app/webview" "$stage/renderer/"
    asar pack "$stage/renderer" "$resources/webview.asar"
    unpackedDirs="$(find "$resources/app.asar.unpacked/node_modules" -mindepth 1 -maxdepth 2 ! -name '@*' -printf '%P\n' -prune | paste -sd,)"
    asar pack "$stage/app" "$resources/app.asar" --unpack-dir "node_modules/{$unpackedDirs}"
    install -Dm0644 ${dreamSkinSource}/LICENSE "$resources/dreamskin-LICENSE"
    if [[ -f "$stage/theme/LICENSE.txt" ]]; then
      install -Dm0644 "$stage/theme/LICENSE.txt" "$resources/dreamskin-theme-LICENSE"
    fi
  '';
})

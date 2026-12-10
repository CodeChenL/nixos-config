{ pkgs }:
let
  adapter = ../../../overlays/pkgs/codex-desktop-api-key;
  source = import (adapter + "/dreamskin-source.nix") pkgs.fetchFromGitHub;
  theme = ../codex-themes/i-think-you-should-just-laugh-0.0.1.zip;
in
pkgs.master.chatgpt.overrideAttrs (old: {
  nativeBuildInputs = old.nativeBuildInputs ++ [
    pkgs.nodejs-slim
    pkgs.unzip
  ];

  postPatch = old.postPatch + ''
    resources=usr/lib/chatgpt/resources
    stage="$TMPDIR/dreamskin"
    mkdir -p "$stage"/{theme,renderer}
    unzip -qn ${theme} -d "$stage/theme"

    asar extract "$resources/app.asar" "$stage/app"
    asar extract "$resources/webview.asar" "$stage/app"
    CODEX_BUNDLE_SOURCE_MAP=${adapter + "/bundle-source-map.js"} \
      node ${adapter + "/durable-login-patch.js"} "$stage/app"
    CODEX_DURABLE_LOGIN_BUNDLE="$stage/app/.vite/build/app-server-host.js" \
      node --test ${adapter}/tests/durable-login.test.js
    node --test ${adapter}/tests/workspace-resize.test.js
    CODEX_BUNDLE_SOURCE_MAP=${adapter + "/bundle-source-map.js"} \
      node ${adapter + "/dreamskin-patch.js"} "$stage/app" \
        --source ${source} --theme "$stage/theme" --allow-platform-mismatch
    node ${adapter + "/terminal-resize-patch.js"} "$stage/app/webview/assets/async"
    node ${adapter + "/workspace-resize-patch.js"} "$stage/app/webview/assets/async" "$(cat usr/lib/chatgpt/version)"
    mv "$stage/app/webview" "$stage/renderer/"
    asar pack "$stage/renderer" "$resources/webview.asar"
    unpackedDirs="$(
      find "$resources/app.asar.unpacked/node_modules" -mindepth 1 -maxdepth 2 \
        ! -name '@*' -printf '%P\n' -prune | paste -sd,
    )"
    asar pack "$stage/app" "$resources/app.asar" \
      --unpack-dir "node_modules/{$unpackedDirs}"
    install -Dm0644 ${source}/LICENSE "$resources/dreamskin-LICENSE"
    if [[ -f "$stage/theme/LICENSE.txt" ]]; then
      install -Dm0644 "$stage/theme/LICENSE.txt" "$resources/dreamskin-theme-LICENSE"
    fi
  '';
})

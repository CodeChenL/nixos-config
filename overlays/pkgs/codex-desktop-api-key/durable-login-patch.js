"use strict";

const fs = require("node:fs");
const path = require("node:path");

function patchDurableLogin(source) {
  const edits = [
    // Missing credentials are known before the WebSocket emits its usual 401.
    ["let s=(0,bQ.e4)(r);throw a instanceof bx.Wp", `
      const missingDurableToken = this.options.hostId === "durable" &&
        this.transportAuthentication != null &&
        r === "Sign in to ChatGPT to start a durable thread.";
      if (missingDurableToken) {
        this.hostedLogin.handshakeDenied = true;
        this.hostedLogin.missingToken = true;
        this.clientRequestQueue.finishLoginFileReadRecovery(false);
      }
      let s = missingDurableToken ? Ru : (0,bQ.e4)(r);
      throw a instanceof bx.Wp`],
    // Keep the host and its login state alive so renderer requests cannot recreate it.
    ["if(!h.connection.isSshAuthenticationPaused())throw e", `
      if (!h.connection.isSshAuthenticationPaused() &&
        !(this.hostId === "durable" && h.connection.getConnectionError()?.code === "login-required")) throw e`],
    // The desktop supplies a new confirmation signal after a successful login.
    ["i&&(this.hostedLogin={confirmation:t,handshakeDenied:!1});let s=this.connection;", `
      const reconnectAfterSignIn = i && this.hostedLogin.missingToken === true;
      if (i) this.hostedLogin = { confirmation: t, handshakeDenied: false };
      if (reconnectAfterSignIn) return this.connect();
      let s=this.connection;`],
  ];

  for (const [anchor, replacement] of edits) {
    if (source.split(anchor).length !== 2) {
      throw new Error(`Unexpected durable login bundle anchor: ${anchor}`);
    }
    source = source.replace(anchor, replacement);
  }
  return source;
}

if (require.main === module) {
  const file = path.join(process.argv[2], ".vite", "build", "app-server-host.js");
  const originalSource = fs.readFileSync(file, "utf8");
  const patchedSource = patchDurableLogin(originalSource);
  new Function(patchedSource);
  const { withSourceMap } = require(process.env.CODEX_BUNDLE_SOURCE_MAP ?? "./bundle-source-map.js");
  const mapped = withSourceMap({ assetName: path.basename(file), originalSource, patchedSource });
  fs.writeFileSync(file, mapped.source);
  fs.writeFileSync(path.join(path.dirname(file), mapped.mapName), mapped.mapText);
}

module.exports = { patchDurableLogin };

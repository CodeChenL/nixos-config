"use strict";

const fs = require("node:fs");
const path = require("node:path");

function patchDurableLogin(source) {
  const edits = [
    // Missing credentials are known before the WebSocket emits its usual 401.
    ["let s=(0,tp.e4)(r);throw o instanceof e6.Wp", `
      const missingDurableToken = this.options.hostId === "durable" &&
        this.transportAuthentication != null &&
        r === "Sign in to ChatGPT to start a durable thread.";
      if (missingDurableToken) {
        this.hostedLogin.handshakeDenied = true;
        this.hostedLogin.missingToken = true;
        this.clientRequestQueue.finishLoginFileReadRecovery(false);
      }
      let s = missingDurableToken ? uY : (0,tp.e4)(r);
      throw o instanceof e6.Wp`,
      'const missingDurableToken = this.options.hostId === "durable"'],
    // A missing durable token is a login state, not a reconnectable transport failure.
    ["if(this.connectionError?.code===\"restart-required\")throw this.finishConnectionAttemptAsError(\"restart_requires_user_action\"),e;", `
      if (this.options.hostId === "durable" && this.connectionError?.code === "login-required") {
        throw this.finishConnectionAttemptAsError("login_required"), e;
      }
      if(this.connectionError?.code==="restart-required")throw this.finishConnectionAttemptAsError("restart_requires_user_action"),e;`,
      'this.finishConnectionAttemptAsError("login_required")'],
    // The desktop supplies a new confirmation signal after a successful login.
    ["i&&(this.hostedLogin={confirmation:t,handshakeDenied:!1});let s=this.connection;", `
      const reconnectAfterSignIn = i && this.hostedLogin.missingToken === true;
      if (i) this.hostedLogin = { confirmation: t, handshakeDenied: false };
      if (reconnectAfterSignIn) return this.connect();
      let s=this.connection;`,
      'const reconnectAfterSignIn = i && this.hostedLogin.missingToken === true'],
  ];

  // Each edit carries its own postcondition. This upgrades partially patched
  // bundles without reapplying anchors that an older patch already consumed.
  for (const [anchor, replacement, marker] of edits) {
    if (source.includes(marker)) continue;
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

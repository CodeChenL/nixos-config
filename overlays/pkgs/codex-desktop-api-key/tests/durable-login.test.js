"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { patchDurableLogin } = require("../durable-login-patch");

const fixture = `
  const bQ = { e4: message => ({ code: "connection-failed", message }) };
  const bx = { Wp: class extends Error {} };
  const Ru = { code: "login-required" };
  return class Connection {
    constructor(hostId) {
      this.options = { hostId };
      this.hostId = hostId;
      this.transportAuthentication = {};
      this.hostedLogin = { handshakeDenied: false };
      this.clientRequestQueue = { finishLoginFileReadRecovery: result => { this.recovery = result; } };
      this.attempts = 0;
    }
    getConnectionError() { return this.connectionError; }
    isSshAuthenticationPaused() { return false; }
    connect() { this.attempts++; }
    start(r) {
      try {
        const a = Error(r);
        let s=(0,bQ.e4)(r);throw a instanceof bx.Wp, this.connectionError = s, a;
      } catch (e) {
        const h = { connection: this };
        if(!h.connection.isSshAuthenticationPaused())throw e;
      }
    }
    refresh(t) {
      const i = t != null && !t.aborted && this.hostedLogin.confirmation !== t;
      i&&(this.hostedLogin={confirmation:t,handshakeDenied:!1});let s=this.connection;
      return s;
    }
  };
`;

test("durable host survives missing credentials and reconnects once after confirmed login", () => {
  const Connection = new Function(patchDurableLogin(fixture))();
  const host = new Connection("durable");
  host.start("Sign in to ChatGPT to start a durable thread.");
  assert.equal(host.getConnectionError().code, "login-required");
  assert.equal(host.hostedLogin.handshakeDenied, true);
  assert.equal(host.recovery, false);

  host.refresh(undefined);
  host.refresh({ aborted: true });
  assert.equal(host.attempts, 0);
  assert.equal(host.hostedLogin.handshakeDenied, true);
  const confirmation = { aborted: false };
  host.refresh(confirmation);
  host.refresh(confirmation);
  assert.equal(host.attempts, 1);
  assert.equal(host.hostedLogin.handshakeDenied, false);

  const other = new Connection("local");
  assert.throws(() => other.start("Sign in to ChatGPT to start a durable thread."), /Sign in/);
  assert.throws(() => host.start("Network timeout"), /Network timeout/);
  assert.equal(host.getConnectionError().code, "connection-failed");
});

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, resolve, reject };
}

function loadConnectionClass(source) {
  const method = "async connectAndWaitForOpen(";
  const methodIndex = source.indexOf(method);
  assert.notEqual(methodIndex, -1, "real bundle contains the transport connection method");
  const classStart = source.lastIndexOf("class ", methodIndex);
  const classEnd = source.indexOf("}class ", methodIndex);
  assert.notEqual(classStart, -1);
  assert.notEqual(classEnd, -1);
  const declaration = source.slice(classStart, classEnd + 1);
  assert.match(declaration, /async ensureReady\(\)/);
  assert.match(declaration, /refreshTransportAuthentication\(e,t\)/);

  class TransportError extends Error {
    constructor({ message, originalError }) {
      super(message);
      this.originalError = originalError;
    }
  }
  class SshError extends Error {}
  class RemoteClosedError extends Error {}
  const dependencies = {
    bK: deferred,
    R9: ({ request }) => request(),
    bQ: {
      e4: message => ({ code: "connection-failed", message }),
      qc: "remote restart probe",
    },
    bx: {
      Wp: SshError,
      K7: () => "test-connection",
      vj: { Closing: 2 },
    },
    Ru: { code: "login-required" },
    k2: TransportError,
    nW: { rs: () => false },
    Rd: RemoteClosedError,
  };
  const names = Object.keys(dependencies);
  return new Function(...names, `return (${declaration});`)(
    ...names.map(name => dependencies[name]),
  );
}

function createRealDurableHost(Connection, events) {
  const host = Object.create(Connection.prototype);
  Object.assign(host, {
    options: {
      hostId: "durable",
      hostConfig: { kind: "durable" },
      transport: {
        kind: "websocket",
        connect: async () => {
          events.transportConnections += 1;
          throw Error("Sign in to ChatGPT to start a durable thread.");
        },
        supportsReconnect: () => true,
        dispose: () => {
          events.transportDisposals += 1;
        },
      },
    },
    transportAuthentication: {
      pending: null,
      signal: new AbortController().signal,
      revoke() {},
      confirm() {},
    },
    hostedLogin: { handshakeDenied: false },
    connection: null,
    connectionState: "disconnected",
    connectionError: null,
    initializingPromise: null,
    initializationGeneration: 0,
    initialized: false,
    disposed: false,
    isAppQuitting: false,
    remoteConnectionRetryExhausted: null,
    reconnectTimer: null,
    reconnectAttempt: 0,
    reconnectDelayMs: 1000,
    nonRetryableFatalError: null,
    connectionAttemptIntent: null,
    recoveryInvalidation: new AbortController(),
    workspaceRoot: { clear() {} },
    messageDelivery: { clearConfigNotices() {} },
    logger: { info() {}, debug() {}, warning() {}, error() {} },
    clientRequestQueue: {
      finishLoginFileReadRecovery(result) {
        events.recoveryResults.push(result);
      },
    },
    setConnectionState(state) {
      host.connectionState = state;
    },
    setConnectionProgress() {},
    stopReconnectTimer() {
      host.reconnectTimer = null;
    },
    resetIncomingLineQueue() {},
    getRetryDisplayState: () => "error",
    scheduleReconnect() {
      events.reconnectSchedules += 1;
    },
    stopProcess() {
      events.hostStops += 1;
      host.disposed = true;
    },
    publishConnectionState() {},
  });
  return host;
}

const realBundle = process.env.CODEX_DURABLE_LOGIN_BUNDLE;

test(
  "real app-server bundle keeps durable host alive and reconnects once",
  { skip: !realBundle },
  async () => {
    const fs = require("node:fs");
    const Connection = loadConnectionClass(fs.readFileSync(realBundle, "utf8"));
    const events = {
      transportConnections: 0,
      transportDisposals: 0,
      recoveryResults: [],
      reconnectSchedules: 0,
      hostStops: 0,
      readyAttempts: 0,
      tokenReads: 0,
      connectCalls: 0,
    };
    const host = createRealDurableHost(Connection, events);
    const connect = host.connect;
    host.connect = function (...args) {
      events.connectCalls += 1;
      return connect.apply(this, args);
    };

    await assert.rejects(host.connect(), /Sign in to ChatGPT/);
    assert.equal(host.connectionError.code, "login-required");
    assert.equal(host.hostedLogin.handshakeDenied, true);
    assert.equal(host.hostedLogin.missingToken, true);
    assert.equal(host.disposed, false);
    assert.equal(events.hostStops, 0);
    assert.equal(events.transportDisposals, 0);
    assert.equal(events.transportConnections, 1);
    assert.deepEqual(events.recoveryResults, [false, false]);

    host.ensureReady = async () => {
      events.readyAttempts += 1;
    };
    const confirmation = { aborted: false };
    const readToken = async () => {
      events.tokenReads += 1;
      return null;
    };
    await host.refreshTransportAuthentication(readToken, confirmation);
    await host.refreshTransportAuthentication(readToken, confirmation);

    assert.equal(events.connectCalls, 2);
    assert.equal(events.readyAttempts, 1);
    assert.equal(events.tokenReads, 0);
    assert.equal(host.hostedLogin.handshakeDenied, false);
    assert.equal(host.disposed, false);
    assert.equal(events.hostStops, 0);
  },
);

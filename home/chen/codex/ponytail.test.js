"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const test = require("node:test");
const path = require("node:path");

const nixSource = fs.readFileSync(path.join(__dirname, "ponytail.nix"), "utf8");
const installBlock = nixSource.match(
  /installPonytail = lib\.hm\.dag\.entryAfter \[ "materializeCodexConfig" \] ''(?<body>.*?)\n\s*'';/su,
)?.groups?.body;
const trustBlock = nixSource.match(
  /trustPonytailHooks = lib\.hm\.dag\.entryAfter \[ "installPonytail" \] ''(?<body>.*?)\n\s*'';/su,
)?.groups?.body;
const referenceBlock = nixSource.match(
  /ponytailReference = pkgs\.runCommand[^'']*''(?<body>.*?)\n\s*'';/su,
)?.groups?.body;

test("Ponytail uses a fixed verified release and local Nix marketplace", () => {
  assert.match(nixSource, /ponytailPluginVersion = "5\.4\.0"/u);
  assert.match(nixSource, /4b36f09c2754e7663f93afe1ee8b79b684e59356/u);
  assert.match(nixSource, /025qyfsiymgrwvi9rhg39v0j14ji998xmdsvqh8ca8zlw4rlkm4h/u);
  assert.match(nixSource, /source_type = "local"/u);
  assert.match(nixSource, /\.plugins\[0\]\.source = \{ source: "local", path: "\." \}/u);
  assert.doesNotMatch(nixSource, /ref = "main"|--ref main|plugin marketplace add/);
});

test("Ponytail builds its official reference in Nix and only verifies during activation", () => {
  assert.ok(installBlock, "the official install activation must exist");
  assert.ok(referenceBlock, "the Nix-built official reference must exist");
  assert.ok(trustBlock, "the pinned trust activation must exist");
  assert.match(installBlock, /codex plugin add \$\{ponytailPluginId\}/u);
  assert.match(referenceBlock, /export HOME="\$TMPDIR"/u);
  assert.match(referenceBlock, /export CODEX_HOME="\$TMPDIR"/u);
  assert.match(referenceBlock, /codex plugin add \$\{ponytailPluginId\}/u);
  assert.match(referenceBlock, /plugins\/cache\/\$\{ponytailMarketplaceName\}.*?\/\." "\$out\/"/su);
  assert.match(trustBlock, /\$\{ponytailReference\}/u);
  assert.doesNotMatch(trustBlock, /codex plugin add|mktemp|REFERENCE_HOME|REFERENCE_ROOT/u);
});

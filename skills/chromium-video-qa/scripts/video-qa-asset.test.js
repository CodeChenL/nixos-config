'use strict';

const assert = require('node:assert/strict');
const {test} = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function loadAsset(search) {
  const html = fs.readFileSync(path.join(__dirname, '..', 'assets', 'video-qa.html'), 'utf8');
  const source = html.match(/<script>([\s\S]*)<\/script>/)[1];
  const listeners = new Map();
  let frameCallback;
  let frameCallbackRegistrations = 0;
  let qualityReads = 0;
  let renders = 0;
  let titleWrites = 0;
  const status = {hidden: false, _text: 'loading'};
  Object.defineProperty(status, 'textContent', {
    get: () => status._text,
    set(value) { status._text = value; renders++; },
  });
  const video = {
    currentTime: 1,
    duration: 10,
    videoWidth: 1920,
    videoHeight: 1080,
    readyState: 4,
    paused: false,
    ended: false,
    error: null,
    canPlayType: () => 'probably',
    getVideoPlaybackQuality() {
      qualityReads++;
      return {totalVideoFrames: 60, droppedVideoFrames: 0, corruptedVideoFrames: 0};
    },
    addEventListener(name, callback) { listeners.set(name, callback); },
    requestVideoFrameCallback(callback) {
      frameCallbackRegistrations++;
      frameCallback = callback;
    },
    play: async () => {},
  };
  const document = {
    querySelector(selector) { return selector === '#video' ? video : status; },
  };
  Object.defineProperty(document, 'title', {
    get: () => '',
    set() { titleWrites++; },
  });
  const context = {
    URLSearchParams,
    location: {search},
    document,
    navigator: {},
    performance: {now: () => 100},
    setTimeout: () => 0,
    window: {},
  };
  vm.runInNewContext(source, context);
  return {
    context, video, status, listeners,
    frame: () => frameCallback(),
    frameCallbackRegistrations: () => frameCallbackRegistrations,
    qualityReads: () => qualityReads,
    renders: () => renders,
    titleWrites: () => titleWrites,
  };
}

test('hud=0 has no frame callback loop or playback-time rendering and samples quality at EOS', async () => {
  const asset = loadAsset('?src=file:///video.mp4&hud=0&fullscreenRequested=1');
  assert.equal(asset.status.hidden, true);
  assert.equal(asset.context.window.qa.hudEnabled, false);
  assert.equal(asset.context.window.qa.frameCallbackEnabled, false);
  assert.equal(asset.context.window.qa.fullscreenRequested, true);
  await asset.listeners.get('loadedmetadata')();
  assert.equal(asset.frameCallbackRegistrations(), 0);
  assert.equal(asset.qualityReads(), 0);
  assert.equal(asset.renders(), 0);
  assert.equal(asset.titleWrites(), 0);
  asset.listeners.get('timeupdate')();
  assert.equal(asset.qualityReads(), 0);
  assert.equal(asset.renders(), 0);
  assert.equal(asset.context.window.qa.presentedFrames, 0);

  asset.video.ended = true;
  asset.listeners.get('ended')();
  assert.equal(asset.context.window.qa.state, 'ended');
  assert.equal(asset.context.window.qa.totalVideoFrames, 60);
  assert.equal(asset.context.window.qa.hudEnabled, false);
  assert.equal(asset.qualityReads(), 1);
  assert.equal(asset.renders(), 0);
  assert.equal(asset.titleWrites(), 0);
});

for (const [name, search] of [
  ['default', '?src=file:///video.mp4'],
  ['hud=1', '?src=file:///video.mp4&hud=1'],
]) {
  test(`${name} keeps visible per-frame HUD updates`, async () => {
    const asset = loadAsset(search);
    assert.equal(asset.status.hidden, false);
    assert.equal(asset.context.window.qa.hudEnabled, true);
    assert.equal(asset.context.window.qa.frameCallbackEnabled, true);
    assert.equal(asset.context.window.qa.fullscreenRequested, false);
    await asset.listeners.get('loadedmetadata')();
    assert.equal(asset.frameCallbackRegistrations(), 1);
    const qualityReads = asset.qualityReads();
    const renders = asset.renders();
    asset.frame();
    assert.equal(asset.qualityReads(), qualityReads + 1);
    assert.equal(asset.renders(), renders + 1);
  });
}

'use strict';

const assert = require('node:assert/strict');
const {test} = require('node:test');
const {validatePlayback} = require('./playback-validation');

function completed(overrides = {}) {
  return {
    state: 'ended',
    mode: 'full',
    frameCallbackEnabled: true,
    presentedFrames: 10,
    totalVideoFrames: 10,
    droppedVideoFrames: 0,
    corruptedVideoFrames: 0,
    duration: 10,
    currentTime: 10,
    seekEvents: [],
    ...overrides,
  };
}

test('HUD1 callback gate requires a positive presentedFrames count', () => {
  assert.throws(
      () => validatePlayback(completed({presentedFrames: 0}), 'full'),
      /no decoded frames/);
  assert.equal(validatePlayback(completed(), 'full'), 10);
});

test('HUD0 quality gate accepts decoded non-dropped frames without callback count', () => {
  const qa = completed({frameCallbackEnabled: false, presentedFrames: 0,
    totalVideoFrames: 12, droppedVideoFrames: 2});
  assert.equal(validatePlayback(qa, 'full'), 10);
});

test('HUD0 quality gate rejects zero effective presented frames', () => {
  assert.throws(() => validatePlayback(completed({frameCallbackEnabled: false,
    presentedFrames: 0, totalVideoFrames: 12, droppedVideoFrames: 12}), 'full'),
  /no decoded frames/);
});

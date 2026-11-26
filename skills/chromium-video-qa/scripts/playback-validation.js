'use strict';

function effectivePresentedFrames(qa) {
  return qa.frameCallbackEnabled ?
    qa.presentedFrames : qa.totalVideoFrames - qa.droppedVideoFrames;
}

function validatePlayback(qa, expectedMode) {
  if (qa.state !== 'ended')
    throw new Error('playback did not reach EOS: ' + JSON.stringify(qa));
  if (qa.mode !== expectedMode) {
    throw new Error(
        'mode mismatch: expected ' + expectedMode + ', got ' + qa.mode);
  }
  const effectivePresented = effectivePresentedFrames(qa);
  if (!(qa.totalVideoFrames > 0 && effectivePresented > 0))
    throw new Error('no decoded frames: ' + JSON.stringify(qa));
  if (qa.corruptedVideoFrames !== 0)
    throw new Error('corrupted frames: ' + JSON.stringify(qa));
  if (!(qa.duration > 0 && Number.isFinite(qa.duration) &&
      Number.isFinite(qa.currentTime) &&
      Math.abs(qa.currentTime - qa.duration) < 0.25)) {
    throw new Error('invalid EOS timing: ' + JSON.stringify(qa));
  }
  if (expectedMode === 'seek' &&
      !qa.seekEvents.some((event) => event.event === 'seeked')) {
    throw new Error('seek did not complete: ' + JSON.stringify(qa));
  }
  return effectivePresented;
}

module.exports = {effectivePresentedFrames, validatePlayback};

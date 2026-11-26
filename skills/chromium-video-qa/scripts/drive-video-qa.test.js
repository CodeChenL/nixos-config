'use strict';

const assert = require('node:assert/strict');
const {test} = require('node:test');
const fs = require('node:fs');
const path = require('node:path');

test('all waitForFunction calls use one-second numeric polling', () => {
  const source = fs.readFileSync(
      path.join(__dirname, 'drive-video-qa.js'), 'utf8');
  assert.equal(source.match(/waitForFunction\s*\(/g)?.length, 3);
  assert.equal(source.match(/polling:\s*1000/g)?.length, 3);
});

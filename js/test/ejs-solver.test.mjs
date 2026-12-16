// The vendored yt-dlp EJS solver (Core/Sources/YTAssets/scripts/ejs, PLAN.md §6.8). Owner: Module D.
// It isn't an injected script: DownloadController runs it in JavaScriptCore. Here it runs in a bare
// vm context (no URL, structuredClone, console or require: like a fresh JSContext) wrapped the
// way VideoDownload.solverScript wraps it.

import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { PATHS } from './harness.mjs';

const DIR = path.join(PATHS.scripts, 'ejs');
// yt-dlp 2026.12.06 jsc/_builtin/vendor/_info.py HASHES (yt-dlp-ejs 0.9.0).
const HASHES = {
  'yt.solver.lib.min.js': '598d95a352b2dbdd2717ae55345ecb3518a1477dcec6793146871981c499bafe2febc192374db02084c9be17b6f79be63d77ce5bf891ea05a621b7f4c8a7fbbb',
  'yt.solver.core.min.js': 'cd871f794977551e678f0a4ab4be2200210ebdc6a577778c66ffc93b890ed95ace74f4c861d308e8624fd53330bb658ef2a593b2c84a636bab2bfa945ceb9ac2',
};

// Same text as VideoDownload.solverScript (YTCore/Download/SignedInDownload.swift).
function solverScript(lib, core) {
  return lib + `
function require(name) {
  const result = (lib?.lib ?? lib)[name];
  if (!result) {
    throw \`Missing library: \${name}\`;
  }
  return result;
}
if (typeof structuredClone !== "function") {
  function structuredClone(x) { return JSON.parse(JSON.stringify(x)); }
}
` + core;
}

const read = (name) => fs.readFileSync(path.join(DIR, name), 'utf8');

test('ejs › vendored files › match yt-dlp\'s hashes', () => {
  for (const [name, hash] of Object.entries(HASHES)) {
    assert.equal(crypto.createHash('sha3-512').update(fs.readFileSync(path.join(DIR, name))).digest('hex'), hash, name);
  }
});

test('ejs › bare context › defines jsc.default; a bad player throws or answers an error (ChallengeSolver catches both)', () => {
  const context = vm.createContext({});
  vm.runInContext(solverScript(read('yt.solver.lib.min.js'), read('yt.solver.core.min.js')), context);
  assert.equal(vm.runInContext('typeof jsc.default', context), 'function');
  context.__input = { type: 'player', player: 'var x = 1;', output_preprocessed: false,
    requests: [{ type: 'n', challenges: ['abc'] }, { type: 'sig', challenges: [] }] };
  let out;
  try {
    out = JSON.parse(vm.runInContext('JSON.stringify(jsc.default(__input))', context));
  } catch (e) {
    assert.match(String(e), /unexpected structure/);
    return;
  }
  assert.ok(out.type === 'error' || out.responses?.[0]?.type === 'error', JSON.stringify(out).slice(0, 200));
});

test('ejs › manifest › the solver is never injected', () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(PATHS.scripts, '..', 'manifest.json'), 'utf8'));
  assert.ok(manifest.scripts.every((s) => !s.file.includes('ejs')));
});

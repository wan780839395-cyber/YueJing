// Invoke the parent-built, single-process decoder, never a reference decoder.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { closeSync, openSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { cases, fixture, scratch } from './generate.mjs';
import { verify } from './oracle.mjs';

if (process.argv.length !== 3) throw Error('Usage: node run.mjs <decoder.exe>');
const exe = resolve(process.argv[2]);
assert(statSync(exe).isFile(), 'expected a decoder executable');
const dir = scratch(); console.log(`Evidence: ${dir}`);
let passed = 0;
for (const id of cases) {
  let stage = 'generate';
  try {
    const { woff, otf, original } = fixture(id), input = `${id}.woff2`, output = `${id}.sfnt`;
    const wide = id === 'tt-glyf-wide';
    const expected = verify(original, otf, wide);
    writeFileSync(join(dir, input), woff, { flag: 'wx' });
    stage = 'decode';
    const fd = openSync(join(dir, `${id}.log`), 'wx');
    let r;
    try {
      r = spawnSync(exe, [input, output], { cwd: dir, stdio: ['ignore', fd, fd],
        windowsHide: true, timeout: 30000, env: { ...process.env, TMP: dir, TEMP: dir, TMPDIR: dir } });
    } finally { closeSync(fd); }
    if (r.error) throw r.error;
    if (r.status !== 0) throw Error(`exit=${r.status} signal=${r.signal}`);
    stage = 'oracle';
    const file = join(dir, output);
    assert(statSync(file).size <= 65536, 'unexpected output size for this tiny fixture');
    const actual = verify(readFileSync(file), otf, wide);
    for (const tag of Object.keys(expected)) {
      // Reconstructed glyf encoding and offsets need not be byte-identical.
      if (id.startsWith('tt-glyf') && (tag === 'glyf' || tag === 'loca')) continue;
      if (tag === 'head') {
        assert(actual.head.subarray(0,8).equals(expected.head.subarray(0,8)) &&
          actual.head.subarray(12).equals(expected.head.subarray(12)), 'head (except adjustment)');
      } else assert(actual[tag].equals(expected[tag]), `${tag}: reconstructed bytes differ`);
    }
    passed++; console.log(`PASS ${id}`);
  } catch (err) {
    const message = `FAIL ${id} [${stage}] ${err.stack ?? err}`;
    writeFileSync(join(dir, `${id}.failure.txt`), message); console.error(message);
    process.exitCode = 1;
  }
}
console.log(`${passed}/${cases.length} passed`);

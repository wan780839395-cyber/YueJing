// Original, fixed synthetic outlines. Node built-ins only, no input fonts.
import { brotliCompressSync, constants } from 'node:zlib';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { verify } from './oracle.mjs';

const bytes = (...v) => Buffer.from(v);
const cat = (...v) => Buffer.concat(v);
const ascii = s => Buffer.from(s, 'ascii');
const zeros = n => Buffer.alloc(n);
const words = (...v) => cat(...v.map(x => bytes(x >> 8, x)));
const longs = (...v) => cat(...v.map(x => words(x >>> 16, x)));
const pad = b => cat(b, zeros((-b.length) & 3));
const moved = wide => wide ? words(110, 60, 446, 396) : words(110, 60, 190, 140);
const component = words(3, 1, 100, 40); // word-sized XY translation of glyph 1

function truetype(wide) {
  // One unhinted, on-curve rectangle, then its translated component.
  const rect = wide ? words(10, 20, 346, 356) : words(10, 20, 90, 100);
  // Side 336 requires signed 16-bit deltas on both axes, including a negative Y.
  const points = wide ? cat(bytes(55, 17, 33, 17, 10), words(336), bytes(20), words(336, -336))
                      : bytes(55, 53, 51, 21, 10, 80, 20, 80, 80);
  const simple = pad(cat(words(1), rect, words(3, 0), points));
  const glyf = cat(simple, pad(cat(words(-1), moved(wide), component)));
  return { glyf, loca: words(0, 0, simple.length / 2, glyf.length / 2) };
}

function transformedGlyf(wide) {
  // Seven WOFF2 streams; empty .notdef, four triplets, one component.
  const flags = wide ? bytes(27, 3, 13, 2) : bytes(27, 1, 11, 0);
  const streams = [words(0, 1, -1), bytes(4), flags,
    bytes(0x93, 80, 80, 80, 0), component, cat(bytes(0x20, 0, 0, 0), moved(wide)), zeros(0)];
  return cat(words(0, 0, 3, 0), longs(...streams.map(s => s.length)), ...streams);
}

function cffIndex(...objects) {
  if (!objects.length) return words(0);
  let off = 1;
  return cat(words(objects.length), bytes(1, 1, ...objects.map(x => off += x.length)), ...objects);
}

function cff() {
  const header = bytes(1, 0, 4, 1), name = cffIndex(ascii('YJBox-Regular'));
  const empty = cffIndex(), charset = cat(bytes(0), words(34)); // Standard SID A
  const number = x => x <= 107 && x >= -107 ? bytes(139 + x) : cat(bytes(28), words(x));
  const operands = (...xs) => cat(...xs.map(number));
  const chars = cffIndex(cat(number(400), bytes(14)), cat(operands(540, 10, 20), bytes(21),
    operands(80, 0, 0, 80, -80, 0), bytes(5, 14)));
  // Fixed-width DICT operands make layout independent of offset values.
  const offset = x => cat(bytes(29), longs(x));
  const top = p => cffIndex(cat(operands(10, 20, 90, 100), bytes(5), offset(p), bytes(15),
    offset(p + charset.length), bytes(17), number(0), offset(p + charset.length + chars.length), bytes(18)));
  const p = header.length + name.length + top(0).length + 2 * empty.length;
  return cat(header, name, top(p), empty, empty, charset, chars);
}

function names() {
  const values = [[1, 'YJ Box'], [2, 'Regular'], [3, 'YJBox 1.0'], [4, 'YJ Box Regular'],
    [5, 'Version 1.0'], [6, 'YJBox-Regular']];
  const records = [], strings = [];
  let pos = 0;
  for (const [id, s] of values) {
    const text = words(...Array.from(s, ch => ch.charCodeAt(0)));
    records.push(words(3, 1, 0x409, id, text.length, pos)); strings.push(text); pos += text.length;
  }
  return cat(words(0, values.length, 6 + 12 * values.length), ...records, ...strings);
}

function tables(otf, wide) {
  const last = otf ? 65 : 66;
  const [right, top] = otf ? [90, 100] : wide ? [446, 396] : [190, 140];
  const fmt4 = words(4, 32, 0, 4, 4, 1, 0, last, 0xffff, 0, 65, 0xffff, -64, 1, 0, 0);
  return {
    'head': cat(longs(0x10000, 0x10000, 0, 0x5f0f3cf5), words(0x803, 1000),
      longs(0, 3660681600, 0, 3660681600), words(10, 20, right, top, 0, 8, 2, 0, 0)),
    'hhea': cat(longs(0x10000), words(800, -200, 0, 540, 10, 540 - right, right,
      1, 0, 0, 0, 0, 0, 0, 0, 2)),
    'maxp': otf ? cat(longs(0x5000), words(2)) : cat(longs(0x10000),
      words(3, 4, 1, 4, 1, 1, 0, 0, 0, 0, 0, 0, 1, 1)),
    'hmtx': otf ? words(400, 0, 540, 10) : words(400, 0, 540, 10, 110),
    'cmap': cat(words(0, 1, 3, 1), longs(12), fmt4),
    'name': names(),
    'post': cat(longs(0x30000, 0), words(-75, 50), zeros(20)),
    'OS/2': cat(words(0, 540, 400, 5, 0, 650, 600, 0, 75, 650, 600, 0, 350, 50, 300, 0),
      zeros(10), longs(1, 0, 0, 0), ascii('YJFX'), words(0x40, 65, last, 800, -200, 0, 800, 200)),
    ...(otf ? { 'CFF ': cff() } : truetype(wide))
  };
}

function sum(b) {
  let s = 0; const p = pad(b);
  for (let i = 0; i < p.length; i += 4) s = (s + p.readUInt32BE(i)) >>> 0;
  return s;
}

function sfnt(t, flavor) {
  const tags = Object.keys(t).sort(), n = tags.length, e = Math.floor(Math.log2(n));
  let off = 12 + n * 16, head;
  const dir = [], body = [];
  for (const tag of tags) {
    dir.push(cat(ascii(tag), longs(sum(t[tag]), off, t[tag].length)));
    if (tag === 'head') head = off;
    body.push(pad(t[tag])); off += body.at(-1).length;
  }
  const b = cat(flavor, words(n, 16 << e, e, 16 * n - (16 << e)), ...dir, ...body);
  b.writeUInt32BE((0xb1b0afba - sum(b)) >>> 0, head + 8);
  b.copy(t.head, 8, head + 8, head + 12); // carry the source adjustment in the WOFF2 head
  return b;
}

function base128(n) {
  const v = [n & 127];
  while ((n >>>= 7)) v.unshift(128 | (n & 127));
  return bytes(...v);
}

export const cases = ['tt-null', 'tt-glyf', 'tt-glyf-wide', 'tt-glyf-hmtx', 'tt-null-glyf-hmtx', 'otf-cff'];
export function fixture(id) {
  const otf = id === 'otf-cff', wide = id === 'tt-glyf-wide', g = id.startsWith('tt-glyf'), h = id.endsWith('-hmtx');
  const t = tables(otf, wide), flavor = otf ? ascii('OTTO') : longs(0x10000), original = sfnt(t, flavor);
  const keys = ['cmap','head','hhea','hmtx','maxp','name','OS/2','post','cvt ','fpgm','glyf','loca','prep','CFF '];
  const tags = ['head','hhea','maxp',...(otf ? ['CFF '] : ['glyf','loca']),'hmtx','cmap','name','OS/2','post'];
  const dir = [], data = [];
  for (const tag of tags) {
    const outline = tag === 'glyf' || tag === 'loca';
    const version = outline ? (g ? 0 : 3) : (tag === 'hmtx' && h ? 1 : 0);
    const x = outline && g ? (tag === 'glyf' ? transformedGlyf(wide) : zeros(0)) :
      tag === 'hmtx' && h ? cat(bytes(3), words(400, 540)) : null;
    dir.push(bytes(version * 64 + keys.indexOf(tag)), base128(t[tag].length));
    if (x !== null) dir.push(base128(x.length));
    data.push(x ?? t[tag]);
  }
  const compressed = brotliCompressSync(cat(...data), { params: { [constants.BROTLI_PARAM_QUALITY]: 5 } });
  const body = cat(...dir, compressed);
  const woff = cat(ascii('wOF2'), flavor, longs(48 + body.length), words(tags.length, 0),
    longs(original.length, compressed.length), words(1, 0), zeros(20), body);
  return { original, woff, otf };
}

export function scratch() {
  if (!process.env.PI_SCRATCH_DIR) throw Error('PI_SCRATCH_DIR must name a scratch directory');
  return mkdtempSync(join(process.env.PI_SCRATCH_DIR, 'cwoff2-fixtures-'));
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const dest = scratch(); console.log(dest);
  for (const id of cases) {
    try {
      const { original, woff, otf } = fixture(id);
      writeFileSync(join(dest, id + '.woff2'), woff);
      writeFileSync(join(dest, id + '.sfnt'), original);
      verify(original, otf, id === 'tt-glyf-wide');
      console.log(`PASS source ${id} (${woff.length} WOFF2 bytes)`);
    } catch (err) { console.error(`FAIL source ${id}`, err); process.exitCode = 1; }
  }
}

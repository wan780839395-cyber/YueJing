// Fixture-specific SFNT reader. No encoder, decoder, font library or WOFF2 input.
import assert from 'node:assert/strict';
const eq = assert.deepStrictEqual;
const range = n => Array.from({ length: n }, (_, i) => i);
const box = [[10,20], [10,100], [90,100], [90,20]];

function checksum(b, head = false) {
  let sum = 0;
  for (let i = 0; i < b.length; i++) {
    if (!(head && i >= 8 && i < 12)) sum = (sum + (b[i] << (24 - 8 * (i % 4)))) >>> 0;
  }
  return sum;
}

function directory(b, otf) {
  const n = b.readUInt16BE(4), endDir = 12 + 16 * n, tables = new Map(), spans = [];
  eq(b.readUInt32BE(0), otf ? 0x4f54544f : 0x10000, 'flavor');
  eq(n, otf ? 9 : 10, 'table count');
  eq([6,8,10].map(i => b.readUInt16BE(i)), [128,3,16*n-128], 'directory search fields');
  for (const i of range(n)) {
    const p = 12 + 16*i, tag = b.toString('latin1', p, p+4), declared = b.readUInt32BE(p+4);
    const off = b.readUInt32BE(p+8), len = b.readUInt32BE(p+12), end = off + len;
    const aligned = 4 * Math.ceil(end / 4);
    assert(off % 4 === 0 && off >= endDir && len > 0 && aligned <= b.length, `${tag}: extent ${off}+${len}`);
    assert(b.subarray(end, aligned).every(x => x === 0), `${tag}: nonzero padding`);
    const data = b.subarray(off, end);
    eq(declared, checksum(data, tag === 'head'), `${tag}: directory checksum`);
    tables.set(tag, data); spans.push([off, aligned]);
  }
  eq([...tables.keys()], ['OS/2','cmap','head','hhea','hmtx','maxp','name','post',
    ...(otf ? ['CFF '] : ['glyf','loca'])].sort(), 'sorted unique table set');
  let prev = endDir;
  for (const [start, end] of spans.sort((a,c) => a[0]-c[0])) {
    assert(start >= prev, 'overlapping tables'); prev = end;
  }
  eq(prev, b.length, 'end of final table');
  eq(checksum(b), 0xb1b0afba, 'whole-font checksum adjustment');
  return Object.fromEntries(tables);
}

function trueType(t, wide) {
  const fmt = t.head.readInt16BE(50);
  assert(fmt === 0 || fmt === 1, 'loca format');
  eq(t.loca.length, fmt ? 16 : 8, 'loca length');
  const loc = range(4).map(i => fmt ? t.loca.readUInt32BE(4*i) : t.loca.readUInt16BE(2*i)*2);
  eq(loc.slice(0,2), [0,0], 'empty .notdef');
  assert(0 < loc[2] && loc[2] < loc[3] && loc[3] === t.glyf.length, 'glyph extents');
  const a = t.glyf.subarray(loc[1], loc[2]), c = t.glyf.subarray(loc[2]);
  const header = b => range(5).map(i => b.readInt16BE(i*2));
  eq(header(a), wide ? [1,10,20,346,356] : [1,10,20,90,100], 'simple contour count and bounds');
  eq(a.readUInt16BE(10), 3, 'end point'); eq(a.readUInt16BE(12), 0, 'instruction length');
  const flags = []; let p = 14;
  while (flags.length < 4) {
    const f = a.readUInt8(p++), n = f & 8 ? a.readUInt8(p++) + 1 : 1;
    assert(flags.length+n <= 4 && (f & 1), 'on-curve point run');
    for (let i = 0; i < n; i++) flags.push(f);
  }
  function axis(short, same) {
    let v = 0;
    return flags.map(f => {
      if (f & short) v += a.readUInt8(p++) * (f & same ? 1 : -1);
      else if (!(f & same)) { v += a.readInt16BE(p); p += 2; }
      return v;
    });
  }
  const xs = axis(2,16), ys = axis(4,32), points = xs.map((x,i) => [x,ys[i]]);
  eq(points, wide ? [[10,20],[10,356],[346,356],[346,20]] : box, 'simple on-curve contour');
  const padding = (b, pos) => assert(b.length-pos <= 3 && b.subarray(pos).every(x => x === 0), 'glyph padding');
  padding(a, p);
  eq(header(c), wide ? [-1,110,60,446,396] : [-1,110,60,190,140], 'composite contour and bounds');
  eq(c.readUInt16BE(10), 3, 'single unscaled component with signed word XY offsets');
  eq(c.readUInt16BE(12), 1, 'component glyph ID');
  const dx = c.readInt16BE(14), dy = c.readInt16BE(16); padding(c, 18);
  eq(points.map(([x,y]) => [x+dx,y+dy]), wide ? [[110,60],[110,396],[446,396],[446,60]]
    : [[110,60],[110,140],[190,140],[190,60]], 'component contour');
}

function cff(b) {
  function index(p) {
    const n = b.readUInt16BE(p); if (!n) return { list: [], end: p+2 };
    const w = b.readUInt8(p+2); assert(w >= 1 && w <= 4, 'CFF offSize');
    const base = p+3+(n+1)*w-1, offsets = range(n+1).map(i => b.readUIntBE(p+3+i*w,w));
    eq(offsets[0], 1); const end = base+offsets[n]; assert(end <= b.length, 'CFF INDEX extent');
    const list = range(n).map(i => {
      assert(offsets[i] <= offsets[i+1]); return b.subarray(base+offsets[i],base+offsets[i+1]);
    });
    return { list, end };
  }
  // The fixture uses integer DICT operands and a single Type 2 move/line path (no subrs).
  function operations(data, dict) {
    let args = []; const ops = [];
    for (let i = 0; i < data.length;) {
      const op = data.readUInt8(i++);
      if (op >= 32 && op <= 246) args.push(op-139);
      else if (op >= 247 && op <= 254) {
        const positive = op < 251;
        args.push((positive ? 1 : -1) * (108 + 256*(op-(positive ? 247 : 251)) + data.readUInt8(i++)));
      } else if (op === 28) { args.push(data.readInt16BE(i)); i += 2; }
      else if (dict && op === 29) { args.push(data.readInt32BE(i)); i += 4; }
      else { ops.push([op,args]); args = []; }
    }
    eq(args, [], 'unterminated operand stack'); return ops;
  }
  eq(b[0], 1, 'CFF1'); const name = index(b[2]), top = index(name.end);
  eq(name.list.map(x => x.toString('ascii')), ['YJBox-Regular']); eq(top.list.length, 1);
  const d = new Map(operations(top.list[0], true));
  eq(d.get(5), [10,20,90,100], 'FontBBox');
  const [charset] = d.get(15); eq([b.readUInt8(charset), b.readUInt16BE(charset+1)], [0,34]);
  const cs = index(d.get(17)[0]); eq(cs.list.length, 2, 'CharStrings count');
  eq(d.get(18), [0,cs.end], 'empty Private DICT: default and nominal widths zero');
  eq(operations(cs.list[0], false), [[14,[400]]], '.notdef width/endchar');
  const ops = operations(cs.list[1], false); eq(ops.map(([op]) => op), [21,5,14], 'Type 2 operators');
  const [width,x,y] = ops[0][1]; eq(width, 540, 'Type 2 explicit width'); eq(ops[0][1].length,3);
  const points = [[x,y]], delta = ops[1][1]; eq(delta.length,6); eq(ops[2][1],[]);
  for (let i=0; i<delta.length; i+=2) {
    const [px,py] = points.at(-1); points.push([px+delta[i],py+delta[i+1]]);
  }
  eq(points, [[10,20],[90,20],[90,100],[10,100]], 'implicitly closed Type 2 contour');
}

export function verify(b, otf, wide = false) {
  const t = directory(b, otf);
  eq(t.head.length,54); eq(t.head.readUInt32BE(12),0x5f0f3cf5); eq(t.head.readUInt16BE(18),1000);
  eq(t.maxp.length,otf ? 6 : 32); eq(t.maxp.readUInt32BE(0),otf ? 0x5000 : 0x10000);
  const n = t.maxp.readUInt16BE(4); eq(n,otf ? 2 : 3);
  eq(t.hhea.length,36); const k = t.hhea.readUInt16BE(34); eq(k,2);
  eq(t.hmtx.length,4*k+2*(n-k));
  const metrics = range(n).map(i => [t.hmtx.readUInt16BE(4*Math.min(i,k-1)),
    t.hmtx.readInt16BE(i < k ? 4*i+2 : 4*k+2*(i-k))]);
  eq(metrics, (otf ? [[400,0],[540,10]] : [[400,0],[540,10],[540,110]]), 'advance widths and LSBs');
  const map = t.cmap.subarray(t.cmap.readUInt32BE(8));
  eq(map.readUInt16BE(0),4); eq(map.readUInt16BE(6),4); eq(map.readUInt16BE(14),otf ? 65 : 66);
  eq(map.readUInt16BE(20),65); eq(map.readInt16BE(24),-64); eq(map.readUInt16BE(28),0);
  if (otf) cff(t['CFF ']); else trueType(t, wide);
  return t;
}

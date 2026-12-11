// Exercise the standalone ABI with a real file and deliberately delayed reads.
import assert from 'node:assert/strict';
import {readFile, open} from 'node:fs/promises';
import {openEphemeris} from './wasm-kernel.mjs';

const [kernel, reference, pastEnd] = process.argv.slice(2);
const file = await open(kernel, 'r');
const module = await WebAssembly.compile(await readFile('_build/wasm/release/build/bridge/bridge.wasm'));
assert.deepEqual(WebAssembly.Module.imports(module), []);
const {size} = await file.stat();
let truncate = false;
async function range(offset, count) {
  const data = new Uint8Array(count + 7);
  const {bytesRead} = await file.read(data, 3, count, offset);
  assert.equal(bytesRead, count);
  if (truncate) return data.subarray(3, count + 2);
  return data.subarray(3, count + 3);
}
function compare(actual, expected) {
  const values = actual.position_km.concat(actual.velocity_km_s);
  assert.equal(values.length, 6);
  for (let i=0; i<6; i++) {
    const scale = Math.abs(expected[i]);
    const limit = i < 3 ? 1e-6 + 2e-15 * scale : 2e-12 + 2e-14 * scale;
    assert.ok(Math.abs(values[i]-expected[i]) <= limit, [i, values[i], expected[i]].join(' '));
  }
}

try {
  const {exports: raw} = await WebAssembly.instantiate(module, {});
  assert.equal(raw.open_kernel(size), 1);
  const old = raw.request_id();
  assert.equal(raw.finish_range(old), -9);
  assert.equal(raw.supply_word(old, 4, 0), -9);
  assert.equal(raw.supply_word(old, 0, 0), 4);
  assert.equal(raw.supply_word(old, 0, 0), -9);
  assert.equal(raw.open_kernel(size), 1);
  assert.equal(raw.supply_word(old, 0, 0), -9);
  assert.equal(raw.begin_state(399,0,0,1), -9);
  assert.ok(Number.isNaN(raw.component(0)));
  assert.equal(raw.open_kernel(1024.5), -1);

  const reader = await openEphemeris(module, size, range);
  const rows = JSON.parse(await readFile(reference, 'utf8'));
  const states = await Promise.all(rows.map(({query:q}) => Object.hasOwn(q,'segment')
    ? reader.segmentState(q.segment,q.tdb)
    : reader.state(q.target,q.observer,q.tdb,q.frame ?? 1)));
  states.forEach((state,i) => compare(state,rows[i].state));
  const io = reader.stats();
  const {queries: outside} = JSON.parse(await readFile(pastEnd, 'utf8'));
  assert.equal(outside.length, 15);
  for (const q of outside) {
    await assert.rejects(reader.segmentState(q.segment, q.tdb), {kind:'OutOfRange'});
  }
  assert.deepEqual(reader.stats(), io, 'outside coverage must not read a record');
  await assert.rejects(reader.state(399.5,0,0), {kind:'Malformed'});
  await assert.rejects(reader.state(4294967695,0,0), {kind:'Malformed'});
  assert.throws(() => reader.state('399',0,0), TypeError);
  await assert.rejects(reader.state(123456789,0,0), {kind:'NoSegment'});
  truncate = true;
  await assert.rejects(reader.state(301,399,0), /Incomplete range/);
  truncate = false;
  const recovered = await reader.state(301,399,0);
  const same = rows.find(({query:q}) => q.target === 301 && q.observer === 399 && q.tdb === 0);
  compare(recovered,same.state);
  assert.ok(io.bytesRead < size);
  console.log(JSON.stringify({imports:0, queries:rows.length, rejectedPastEnd:outside.length,
    ...io, shortReadRetry:true, staleReplyRejected:true}));
} finally {
  await file.close();
}

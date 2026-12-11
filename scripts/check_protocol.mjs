// No Python or external kernels. Exercise the actual scalar exports and the
// adapter independently, including a failed reopen after an interrupted read.
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {openEphemeris} from './wasm-kernel.mjs';

const load = path => readFile(new URL('../' + path, import.meta.url));
const compiled = await WebAssembly.compile(await load('_build/wasm/release/build/bridge/bridge.wasm'));
assert.deepEqual(WebAssembly.Module.imports(compiled), []);

async function checkRaw(data) {
  const {exports: api} = await WebAssembly.instantiate(compiled, {});
  const file = new DataView(data.buffer, data.byteOffset, data.length);
  const requests = new Set();
  function drive(status, done) {
    while (status === 1) {
      const id = api.request_id();
      const length = api.request_length();
      const start = api.request_offset();
      assert.ok(id > 0 && !requests.has(id) && length > 0 && length % 4 === 0);
      requests.add(id);
      assert.equal(api.finish_range(id), -9);
      const first = file.getInt32(start, true);
      // An i32 import would turn every one of these into an apparently
      // well-formed 32-bit word, index or reply ID before validation.
      for (const bad of [0.5, -0.5, 2**32, NaN, Infinity, -Infinity]) {
        assert.equal(api.supply_word(id + bad, 0, first), -9);
        assert.equal(api.supply_word(id, bad, first), -9);
      }
      for (const bad of [0.125, -2147483649, 2147483648, NaN, Infinity]) {
        assert.equal(api.supply_word(id, 0, bad), -9);
      }
      assert.equal(api.request_id(), id);
      for (let offset = 0; offset < length; offset += 4) {
        const result = api.supply_word(id, offset, file.getInt32(start + offset, true));
        assert.equal(result, offset + 4);
      }
      assert.equal(api.finish_range(id + 0.25), -9);
      assert.equal(api.finish_range(id + 2**32), -9);
      assert.equal(api.request_id(), id);
      status = api.finish_range(id);
    }
    assert.equal(status, done);
  }
  drive(api.open_kernel(data.length), 2);
  drive(api.begin_state(399, 0, 0, 1), 3);
  assert.ok(Math.abs(api.component(0)-122.32) < 1e-10);
  for (const bad of [-1, 6, 0.25, 2**32, NaN, Infinity]) {
    assert.ok(Number.isNaN(api.component(bad)));
  }
  assert.equal(api.begin_state(901,902,0,1), -6);
  assert.ok(Number.isNaN(api.component(0)), 'a failed query must clear the previous state');
  drive(api.begin_segment(0,0), 3);
  assert.ok(Math.abs(api.component(0)-11.16) < 1e-10);
  return requests.size;
}

async function checkRecovery(data) {
  let fault;
  let headers = 0;
  const kernel = await openEphemeris(compiled, data.length, async (offset, n) => {
    if (offset === 0) headers++;
    if (fault === 'short') return data.subarray(offset, offset+n-1);
    if (fault === 'bad header') return new Uint8Array(n);
    if (fault === 'offline') throw new Error('host offline');
    return data.subarray(offset, offset+n);
  });
  const query = () => kernel.state(399,0,0);
  const expected = await query();
  for (const [a,b] of [[901,902],[902,901]]) {
    await assert.rejects(kernel.state(a,b,0), {kind:'CenterCycle'});
  }
  assert.equal(headers, 1);
  fault = 'short';
  await assert.rejects(query(), /Incomplete range/);
  fault = 'bad header';
  await assert.rejects(query(), {kind:'Malformed'});
  fault = 'offline';
  await assert.rejects(query(), /host offline/);
  fault = undefined;
  const results = await Promise.all([query(), kernel.state(399,399,0), query()]);
  assert.deepEqual(results[0],expected);
  assert.deepEqual(results[1].position_km,[0,0,0]);
  assert.deepEqual(results[2],expected);
  assert.equal(headers, 4);
}

for (const name of ['synthetic-le.bsp','synthetic-be.bsp']) {
  const bytes = await load('testdata/'+name);
  const count = await checkRaw(bytes);
  await checkRecovery(bytes);
  console.log(name, count, 'ranges checked, rejected invalid words and cycle, recovered after three failed reads');
}

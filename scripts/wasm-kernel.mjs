// A host for the standalone MoonBit WebAssembly module. No Node APIs here.
// A reader returns exactly the requested Uint8Array, synchronously or via Promise.
const kinds = ['Idle', 'Malformed', 'Unsupported', 'OutOfRange', 'NoSegment',
  'FrameMismatch', 'CenterCycle', 'LimitExceeded', 'InvalidTime', 'Protocol'];

export class EphemerisError extends Error {
  constructor(code, detail) {
    super((kinds[-code] ?? 'Unexpected status') + ' (' + detail + ')');
    this.code = code;
    this.kind = kinds[-code];
    this.detail = detail;
  }
}

export async function openEphemeris(moduleBytes, size, read) {
  const module = moduleBytes instanceof WebAssembly.Module
    ? moduleBytes : await WebAssembly.compile(moduleBytes);
  if (WebAssembly.Module.imports(module).length) throw new Error('Expected standalone Wasm');
  if (!Number.isSafeInteger(size) || size < 0 || size > 268435456) throw new RangeError('kernel size');
  const {exports: api} = await WebAssembly.instantiate(module, {});
  let calls = 0, bytesRead = 0, largestRange = 0;
  function stats() { return {calls, bytesRead, largestRange}; }

  async function pump(code, done) {
    while (code === 1) {
      const offset = api.request_offset(), length = api.request_length(), id = api.request_id();
      if (offset < 0 || length <= 0 || offset + length > size || length % 4 !== 0) {
        throw new RangeError('Unexpected request extent');
      }
      const data = await read(offset, length);
      if (!(data instanceof Uint8Array) || data.byteLength !== length) {
        throw new RangeError('Incomplete range at ' + offset);
      }
      calls++;
      bytesRead += data.length;
      largestRange = Math.max(largestRange, length);
      const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
      for (let i = 0; i < length; i += 4) {
        if (api.supply_word(id, i, view.getInt32(i, true)) !== i + 4) {
          throw new EphemerisError(-9, offset + i);
        }
      }
      code = api.finish_range(id);
    }
    if (code !== done) throw new EphemerisError(code, api.error_detail());
  }

  let directoryReady = false;
  async function open() {
    // open_kernel discards the old directory. A failed reopen (including
    // a full-length but invalid header) must be retried on the next job.
    directoryReady = false;
    await pump(api.open_kernel(size), 2);
    directoryReady = true;
  }
  await open();
  // A directory belongs to one file and a request to one cursor. Serialize
  // calls even when the caller dispatches several promises concurrently.
  let tail = Promise.resolve();
  function submit(start) {
    const task = tail.then(async () => {
      if (!directoryReady || api.status() === 1) await open();
      await pump(start(), 3);
      const get = (_, i) => api.component(i);
      const state = Array.from({length:6}, get);
      if (!state.every(Number.isFinite)) throw new RangeError('Non-finite state');
      return {position_km:state.slice(0,3), velocity_km_s:state.slice(3)};
    });
    tail = task.catch(() => {});
    return task;
  }
  function numeric(values) {
    if (!values.every(Number.isFinite)) throw new TypeError('Finite numeric arguments required');
  }
  return Object.freeze({
    stats,
    state(target, observer, tdb, frame = 1) {
      numeric([target,observer,tdb,frame]);
      return submit(() => api.begin_state(target,observer,tdb,frame));
    },
    segmentState(index, tdb) {
      numeric([index,tdb]);
      return submit(() => api.begin_segment(index,tdb));
    },
  });
}

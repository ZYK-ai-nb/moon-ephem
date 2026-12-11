///|
/// Host block boundaries are multiples of block_bytes starting at byte 0.
/// Both cache bounds are hard limits on retained polynomial payloads. Set
/// either limit to zero to disable caching without changing the I/O protocol.
#derive(Debug, Eq)
pub(all) struct RangePolicy {
  block_bytes : Int32
  cache_bytes : Int32
  max_entries : Int32
}

///|
pub fn RangePolicy::default() -> RangePolicy {
  { block_bytes: 65536, cache_bytes: 1048576, max_entries: 128, }
}

///|
/// Counters cover one immutable source, including directory construction.
/// accepted_bytes excludes all failed and wrong-length callback responses.
#derive(Debug, Eq)
pub(all) struct RangeStats {
  reads : Int64
  requested_bytes : Int64
  accepted_bytes : Int64
  failed_reads : Int64
  metadata_bytes : Int64
  record_bytes : Int64
  cache_hits : Int64
  cache_misses : Int64
  evictions : Int64
  bypasses : Int64
  cached_bytes : Int32
  peak_cached_bytes : Int32
  cached_records : Int32
}

///|
priv struct RangeCounters {
  mut calls : Int64
  mut requested : Int64
  mut accepted : Int64
  mut failed : Int64
  mut metadata : Int64
  mut records : Int64
  mut hits : Int64
  mut misses : Int64
  mut evictions : Int64
  mut bypassed : Int64
  mut peak : Int32
}

///|
fn RangeCounters::new() -> RangeCounters {
  {
    calls: 0L,
    requested: 0L,
    accepted: 0L,
    failed: 0L,
    metadata: 0L,
    records: 0L,
    hits: 0L,
    misses: 0L,
    evictions: 0L,
    bypassed: 0L,
    peak: 0,
  }
}

///|
/// A page is identified by its exact offset AND size. Cache links use keys,
/// avoiding reference cycles and O(n) searches on eviction. No unrelated
/// read-ahead is performed at either edge of a selected polynomial.
priv struct CachedRecord {
  bytes : Bytes
  mut older : (Int32, Int32)?
  mut newer : (Int32, Int32)?
}

///|
priv struct RecordCache {
  policy : RangePolicy
  records : Map[(Int32, Int32), CachedRecord]
  mut oldest : (Int32, Int32)?
  mut newest : (Int32, Int32)?
  mut size : Int32
}

///|
fn RecordCache::new(policy : RangePolicy) -> RecordCache raise EphemError {
  require(policy.block_bytes > 0, 0, "block size must be positive")
  require(
    policy.cache_bytes >= 0 && policy.max_entries >= 0,
    0,
    "negative cache limit",
  )
  { policy, records: Map([]), oldest: None, newest: None, size: 0, }
}

///|
fn RecordCache::clear(self : RecordCache) -> Unit {
  self.records.clear()
  self.oldest = None
  self.newest = None
  self.size = 0
}

///|
fn RecordCache::unlink(self : RecordCache, entry : CachedRecord) -> Unit {
  match entry.older {
    None => self.oldest = entry.newer
    Some(key) => self.records[key].newer = entry.newer
  }
  match entry.newer {
    None => self.newest = entry.older
    Some(key) => self.records[key].older = entry.older
  }
  entry.older = None
  entry.newer = None
}

///|
fn RecordCache::touch(
  self : RecordCache,
  key : (Int32, Int32),
  entry : CachedRecord,
) -> Unit {
  entry.older = self.newest
  if self.newest is Some(previous) {
    self.records[previous].newer = Some(key)
  } else {
    self.oldest = Some(key)
  }
  self.newest = Some(key)
}

///|
fn RecordCache::lookup(
  self : RecordCache,
  request : RangeRequest,
  meters : RangeCounters,
) -> Bytes? {
  let key = (request.offset, request.length)
  guard self.records.get(key) is Some(entry) else {
    meters.misses += 1L
    return None
  }
  if self.newest != Some(key) {
    self.unlink(entry)
    self.touch(key, entry)
  }
  meters.hits += 1L
  Some(entry.bytes)
}

///|
/// Called only on a miss, after the supplied record passed validation.
/// The subtraction in the capacity check avoids overflow near Int::MAX.
fn RecordCache::insert(
  self : RecordCache,
  request : RangeRequest,
  bytes : Bytes,
  meters : RangeCounters,
) -> Unit {
  if self.policy.max_entries == 0 || bytes.length() > self.policy.cache_bytes {
    meters.bypassed += 1L
    return
  }
  while self.size > self.policy.cache_bytes - bytes.length() ||
        self.records.length() >= self.policy.max_entries {
    guard self.oldest is Some(key) else { break }
    let entry = self.records[key]
    self.unlink(entry)
    self.records.remove(key)
    self.size -= entry.bytes.length()
    meters.evictions += 1L
  }
  let key = (request.offset, request.length)
  let entry = { bytes, older: None, newer: None, }
  self.records[key] = entry
  self.touch(key, entry)
  self.size += bytes.length()
  if self.size > meters.peak {
    meters.peak = self.size
  }
}

///|
priv struct ByteSource {
  read : (Int32, Int32) -> Bytes raise EphemError
  size : Int32
  block : Int32
  meters : RangeCounters
}

///|
/// Exact short reads are never inferred as EOF or silently padded.
fn ByteSource::read_piece(
  self : ByteSource,
  offset : Int32,
  length : Int32,
  metadata : Bool,
) -> Bytes raise EphemError {
  let stats = self.meters
  stats.calls += 1L
  stats.requested += length.to_int64()
  errdefer {
    stats.failed += 1L
  }
  let data = (self.read)(offset, length)
  require(data.length() == length, offset, "short or oversized range response")
  stats.accepted += length.to_int64()
  if metadata {
    stats.metadata += length.to_int64()
  } else {
    stats.records += length.to_int64()
  }
  data
}

///|
/// A single record can cross any number of physical transport blocks.
/// Assemble only the requested bytes. Never round the last read past EOF.
fn ByteSource::fetch(
  self : ByteSource,
  request : RangeRequest,
) -> Bytes raise EphemError {
  let metadata = match request.purpose {
    PolynomialRecord(_, _) => false
    _ => true
  }
  self.fetch_span(request.offset, request.length, metadata)
}

///|
fn ByteSource::fetch_span(
  self : ByteSource,
  start : Int32,
  count_bytes : Int32,
  metadata : Bool,
) -> Bytes raise EphemError {
  require(
    start >= 0 && count_bytes > 0 && start <= self.size - count_bytes,
    start,
    "requested range outside file",
  )
  let first_room = self.block - start % self.block
  if count_bytes <= first_room {
    return self.read_piece(start, count_bytes, metadata)
  }
  let out : FixedArray[Byte] = FixedArray::make(count_bytes, b'\x00')
  let mut written = 0
  while written < count_bytes {
    let offset = start + written
    let room = self.block - offset % self.block
    let remaining = count_bytes - written
    let count = if remaining < room { remaining } else { room }
    let piece = self.read_piece(offset, count, metadata)
    out.blit_from_bytes(written, piece, 0, count)
    written += count
  }
  Bytes::from_array(out[:])
}

///|
/// Synchronous adapter around the same request transitions available to
/// asynchronous callers. The callback must read a single immutable DAF file.
struct RangeKernel {
  directory : RangeDirectory
  source : ByteSource
  cache : RecordCache
  mut busy : Bool
}

///|
pub fn RangeKernel::open(
  size : Int32,
  read : (Int32, Int32) -> Bytes raise EphemError,
  limits~ : Limits = Limits::default(),
  policy~ : RangePolicy = RangePolicy::default(),
) -> RangeKernel raise EphemError {
  let cache = RecordCache::new(policy)
  let reader = DirectoryReader::new(size, limits~)
  let source = {
    read,
    size,
    block: policy.block_bytes,
    meters: RangeCounters::new(),
  }
  while reader.next_request() is Some(request) {
    reader.supply(request, source.fetch(request))
  }
  { directory: reader.finish(), source, cache, busy: false, }
}

///|
pub fn RangeKernel::segments(self : RangeKernel) -> Array[SegmentInfo] {
  self.directory.segments()
}

///|
/// Metadata-only planning, with no additional byte requests or cache effects.
pub fn RangeKernel::directory(self : RangeKernel) -> RangeDirectory {
  self.directory
}

///|
/// Drop all retained raw records without resetting the lifetime I/O counters.
pub fn RangeKernel::clear_cache(self : RangeKernel) -> Unit {
  self.cache.clear()
}

///|
pub fn RangeKernel::stats(self : RangeKernel) -> RangeStats {
  let counts = self.source.meters
  {
    reads: counts.calls,
    requested_bytes: counts.requested,
    accepted_bytes: counts.accepted,
    failed_reads: counts.failed,
    metadata_bytes: counts.metadata,
    record_bytes: counts.records,
    cache_hits: counts.hits,
    cache_misses: counts.misses,
    evictions: counts.evictions,
    bypasses: counts.bypassed,
    cached_bytes: self.cache.size,
    peak_cached_bytes: counts.peak,
    cached_records: self.cache.records.length(),
  }
}

///|
/// No partial read or ill-formed coefficient set enters the cache. A failed
/// center edge may leave earlier, independently verified edges reusable.
fn RangeKernel::run_plan(
  self : RangeKernel,
  plan : RecordPlan,
) -> State raise EphemError {
  require(!self.busy, 0, "reentrant range callback")
  self.busy = true
  defer {
    self.busy = false
  }
  // Preserve hits before the first miss can evict a later center edge.
  // Bytes are immutable; this only pins references for the current query.
  let cached = plan.requests.map(fn(request) {
    self.cache.lookup(request, self.source.meters)
  })
  for i, request in plan.requests {
    if cached[i] is Some(bytes) {
      plan.supply(request, bytes)
    } else {
      let bytes = self.source.fetch(request)
      plan.supply(request, bytes)
      self.cache.insert(request, bytes, self.source.meters)
    }
  }
  plan.finish()
}

///|
/// Resolve one target relative to an observer, in km and km/s.
pub fn RangeKernel::state(
  self : RangeKernel,
  target : Int32,
  observer : Int32,
  tdb : Double,
  frame~ : Int32 = 1,
) -> State raise EphemError {
  self.run_plan(self.directory.plan_state(target, observer, tdb, frame~))
}

///|
/// Evaluate the record of a single zero-based segment, with no chain selection.
pub fn RangeKernel::segment_state(
  self : RangeKernel,
  index : Int32,
  tdb : Double,
) -> State raise EphemError {
  self.run_plan(self.directory.plan_segment(index, tdb))
}

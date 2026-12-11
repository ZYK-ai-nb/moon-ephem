///|
/// Times are TDB seconds after J2000. Relative queries explicitly include the
/// requested frame. Direct queries address one zero-based segment.
#derive(Debug, Eq)
pub(all) enum RangeQuery {
  Relative(Int32, Int32, Double, Int32)
  Direct(Int32, Double)
}

///|
/// Work is bounded independently of deduplication. A long series can reuse
/// one record many times, yet still require many polynomial evaluations.
#derive(Debug, Eq)
pub(all) struct RangeBudget {
  max_queries : Int32
  max_evaluations : Int32
  max_unique_bytes : Int64
  max_window_bytes : Int32
}

///|
pub fn RangeBudget::default() -> RangeBudget {
  {
    max_queries: 4096,
    max_evaluations: 65536,
    max_unique_bytes: 67108864L,
    max_window_bytes: 1048576,
  }
}

///|
/// One group of adjacent records. Windows never skip an unrequested gap.
/// Index identifies the group in the current plan; lengths are byte counts.
#derive(Debug, Eq)
pub(all) struct RangeWindow {
  index : Int32
  offset : Int32
  length : Int32
  records : Int32
}

///|
/// Accounting before consulting any host cache. The number of transfers may
/// differ because the callback adapter splits at transport block boundaries.
#derive(Debug, Eq)
pub(all) struct RangeCost {
  queries : Int32
  evaluations : Int32
  distinct_records : Int32
  windows : Int32
  unique_bytes : Int64
  unshared_bytes : Int64
}

///|
priv struct RecordUse {
  plan : RecordPlan
  request : RangeRequest
}

///|
priv struct BatchRecord {
  offset : Int32
  length : Int32
  users : Array[RecordUse]
}

///|
priv struct BatchWindow {
  span : RangeWindow
  records : Array[BatchRecord]
  mut done : Bool
}

///|
/// Metadata-only until the host supplies each window. Completed windows retain
/// state vectors only; their raw payloads are not retained in this plan.
struct RangeBatch {
  plans : Array[RecordPlan]
  groups : Array[BatchWindow]
  cost : RangeCost
  mut remaining : Int32
}

///|
fn group_adjacent(
  records : Array[BatchRecord],
  capacity : Int32,
) -> Array[BatchWindow] {
  records.sort_by(fn(a, b) {
    if a.offset != b.offset {
      a.offset.compare(b.offset)
    } else {
      a.length.compare(b.length)
    }
  })
  let groups = []
  let mut start = 0
  while start < records.length() {
    let first = records[start]
    let mut length = first.length
    let mut next = start + 1
    while next < records.length() {
      let item = records[next]
      if item.offset != first.offset + length || item.length > capacity - length {
        break
      }
      length += item.length
      next += 1
    }
    let span = {
      index: groups.length(),
      offset: first.offset,
      length,
      records: next - start,
    }
    groups.push({ span, records: records[start:next].to_owned(), done: false, })
    start = next
  }
  groups
}

///|
/// Resolve every path before issuing a data transfer, then deduplicate by
/// exact (offset,length). Identical requests can refer to different epochs,
/// so each dependent query gets its own evaluation from one shared record.
pub fn RangeDirectory::plan_queries(
  self : RangeDirectory,
  queries : Array[RangeQuery],
  budget~ : RangeBudget = RangeBudget::default(),
) -> RangeBatch raise EphemError {
  require(
    budget.max_queries >= 0 &&
    budget.max_evaluations >= 0 &&
    budget.max_unique_bytes >= 0L &&
    budget.max_window_bytes > 0,
    0,
    "invalid range batch limits",
  )
  if queries.length() > budget.max_queries {
    raise LimitExceeded("batch query count")
  }
  let plans = []
  let distinct : Array[BatchRecord] = []
  let seen : Map[(Int32, Int32), BatchRecord] = Map([])
  let mut evaluations = 0
  let mut unshared = 0L
  let mut unique = 0L
  for query in queries {
    let plan = match query {
      Relative(target, observer, tdb, frame) =>
        self.plan_state(target, observer, tdb, frame~)
      Direct(segment, tdb) => self.plan_segment(segment, tdb)
    }
    if plan.requests.length() > budget.max_evaluations - evaluations {
      raise LimitExceeded("batch polynomial evaluations")
    }
    evaluations += plan.requests.length()
    for request in plan.requests {
      if request.length > budget.max_window_bytes {
        raise LimitExceeded("record exceeds transfer window")
      }
      let key = (request.offset, request.length)
      unshared += request.length.to_int64()
      let item = match seen.get(key) {
        Some(existing) => existing
        None => {
          unique += request.length.to_int64()
          if unique > budget.max_unique_bytes {
            raise LimitExceeded("batch record bytes")
          }
          let entry = {
            offset: request.offset,
            length: request.length,
            users: [],
          }
          seen[key] = entry
          distinct.push(entry)
          entry
        }
      }
      item.users.push({ plan, request, })
    }
    plans.push(plan)
  }
  let groups = group_adjacent(distinct, budget.max_window_bytes)
  let cost = {
    queries: plans.length(),
    evaluations,
    distinct_records: distinct.length(),
    windows: groups.length(),
    unique_bytes: unique,
    unshared_bytes: unshared,
  }
  { plans, groups, cost, remaining: groups.length(), }
}

///|
pub fn RangeBatch::cost(self : RangeBatch) -> RangeCost {
  self.cost
}

///|
pub fn RangeBatch::remaining(self : RangeBatch) -> Int32 {
  self.remaining
}

///|
pub fn RangeBatch::pending(self : RangeBatch) -> Array[RangeWindow] {
  let windows = []
  for group in self.groups {
    if !group.done {
      windows.push(group.span)
    }
  }
  windows
}

///|
fn RangeBatch::lookup(
  self : RangeBatch,
  span : RangeWindow,
) -> BatchWindow raise EphemError {
  require(
    span.index >= 0 && span.index < self.groups.length(),
    span.offset,
    "unknown batch window",
  )
  let group = self.groups[span.index]
  require(group.span == span, span.offset, "window offset or size mismatch")
  require(!group.done, span.offset, "duplicate window response")
  group
}

///|
/// Validate all records, including the final one, before committing any
/// dependent state. A rejected window remains wholly pending and retryable.
fn RangeBatch::accept(
  self : RangeBatch,
  group : BatchWindow,
  blocks : Array[Bytes],
) -> Unit raise EphemError {
  let staged : Array[(RecordPlan, Int32, State)] = []
  for i, record in group.records {
    for item in record.users {
      let (slot, state) = item.plan.decode_reply(item.request, blocks[i])
      staged.push((item.plan, slot, state))
    }
  }
  for (plan, slot, value) in staged {
    plan.values[slot] = Some(value)
    plan.remaining -= 1
  }
  group.done = true
  self.remaining -= 1
}

///|
/// Windows may arrive in any order. If one is damaged, earlier independent
/// windows remain available, but finish() cannot publish an incomplete result.
pub fn RangeBatch::supply(
  self : RangeBatch,
  window : RangeWindow,
  payload : Bytes,
) -> Unit raise EphemError {
  let group = self.lookup(window)
  require(
    payload.length() == window.length,
    window.offset,
    "wrong window length",
  )
  let blocks = []
  for record in group.records {
    let start = record.offset - window.offset
    blocks.push(payload[start:start + record.length].to_owned())
  }
  self.accept(group, blocks)
}

///|
/// Return results in query order, not file order or delivery order.
pub fn RangeBatch::finish(self : RangeBatch) -> Array[State] raise EphemError {
  if self.remaining != 0 {
    for group in self.groups {
      if !group.done {
        raise Malformed(group.span.offset, "batch window pending")
      }
    }
  }
  let results = []
  for plan in self.plans {
    results.push(plan.finish())
  }
  results
}

///|
/// For synchronous hosts, serve cached records first. Keep each run of
/// consecutive misses in one fetch, splitting at actual transport boundaries.
/// Cached bytes must not cause their neighbours to be read a second time.
fn RangeKernel::serve_window(
  self : RangeKernel,
  batch : RangeBatch,
  group : BatchWindow,
  cached : Array[Bytes?],
) -> Unit raise EphemError {
  let counters = self.source.meters
  let blocks : Array[Bytes] = []
  let mut start = 0
  while start < group.records.length() {
    if cached[start] is Some(found) {
      blocks.push(found)
      start += 1
      continue
    }
    let first = group.records[start].offset
    let mut end = start + 1
    while end < group.records.length() && cached[end] is None {
      end += 1
    }
    let last = group.records[end - 1]
    let length = last.offset + last.length - first
    let data = self.source.fetch_span(first, length, false)
    for i in start..<end {
      let block = group.records[i]
      let offset = block.offset - first
      blocks.push(data[offset:offset + block.length].to_owned())
    }
    start = end
  }
  batch.accept(group, blocks)
  for i, record in group.records {
    if cached[i] is None {
      self.cache.insert(record.users[0].request, blocks[i], counters)
    }
  }
}

///|
/// A synchronous batch returns every requested state or raises. As with
/// individual reads, earlier verified records can be retained after failure.
pub fn RangeKernel::states(
  self : RangeKernel,
  queries : Array[RangeQuery],
  budget~ : RangeBudget = RangeBudget::default(),
) -> Array[State] raise EphemError {
  require(!self.busy, 0, "reentrant range callback")
  self.busy = true
  defer {
    self.busy = false
  }
  let batch = self.directory.plan_queries(queries, budget~)
  // A miss in an early window may evict a hit in a later window. Pin
  // existing immutable payloads before fetching, then release each window
  // as soon as its values have been staged. The plan already deduplicated
  // records, so each hit is pinned at most once.
  let cached = batch.groups.map(fn(group) {
    group.records.map(fn(record) {
      self.cache.lookup(record.users[0].request, self.source.meters)
    })
  })
  for i, group in batch.groups {
    self.serve_window(batch, group, cached[i])
    cached[i] = []
  }
  batch.finish()
}

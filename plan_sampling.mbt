///|
/// One independent geometric state or the reason it could not be evaluated.
/// A fault in a record never invalidates another sample's slot.
#derive(Debug)
pub struct PlannedSample {
  tdb : Double
  result : Result[State, EphemError]
}

///|
/// A cursor belongs to a single call. Reusing a plan concurrently or in a
/// callback does not share a mutable last-query index with any other call.
priv struct SampleCursor {
  plan : QueryPlan
  mut hint : Int32
  mut allowance : Int32
}

///|
fn QueryPlan::new_cursor(
  self : QueryPlan,
  count : Int32,
) -> SampleCursor raise EphemError {
  if count < 0 || count > self.budget.max_samples {
    raise LimitExceeded("plan sample count")
  }
  { plan: self, hint: 0, allowance: self.budget.max_edge_visits, }
}

///|
/// Local hits, including a single boundary crossing in either direction,
/// avoid a binary search. Unordered input falls back to logarithmic lookup.
fn SampleCursor::find(
  self : SampleCursor,
  tdb : Double,
) -> PlanCell raise EphemError {
  let entries = self.plan.entries
  let current = entries[self.hint]
  if current.window.contains(tdb) {
    return current
  }
  let step = if tdb <= current.window.start_tdb { -1 } else { 1 }
  let next = self.hint + step
  if next >= 0 && next < entries.length() && entries[next].window.contains(tdb) {
    self.hint = next
  } else {
    self.hint = self.plan.seek(tdb)
  }
  entries[self.hint]
}

///|
fn QueryPlan::sum_leg(
  self : QueryPlan,
  indices : Array[Int32],
  tdb : Double,
  shared : Map[Int32, Result[State, EphemError]]?,
) -> State raise EphemError {
  let mut state = zero_state()
  for index in indices {
    let actual = self.kernel.segments[index].info.frame
    if actual != self.frame {
      raise FrameMismatch(actual)
    }
    let edge = match shared {
      None => self.kernel.segment_state(index, tdb)
      Some(cache) => {
        let value = cache.get_or_init(index, fn() {
          Ok(self.kernel.segment_state(index, tdb)) catch {
            e => Err(e)
          }
        })
        match value {
          Ok(value) => value
          Err(e) => raise e
        }
      }
    }
    state = add_state(state, edge, 1.0)
  }
  state
}

///|
fn QueryPlan::evaluate_entry(
  self : QueryPlan,
  entry : PlanCell,
  tdb : Double,
  shared~ : Map[Int32, Result[State, EphemError]]? = None,
) -> State raise EphemError {
  guard entry.route is Some(route) else {
    match entry.gap {
      Some(Cycle(body)) => raise CenterCycle(body)
      Some(DepthLimit) => raise LimitExceeded("center chain depth")
      Some(WrongFrame(_, actual)) => raise FrameMismatch(actual)
      Some(UnavailableType(_, kind)) =>
        raise Unsupported("SPK data type \{kind}")
      Some(Disconnected(_, _)) | None => raise NoSegment(self.target)
    }
  }
  checked_difference(
    self.sum_leg(route.target_segments, tdb, shared),
    self.sum_leg(route.observer_segments, tdb, shared),
  )
}

///|
/// Evaluate one epoch using the preselected route. Coverage is clipped to
/// the plan horizon even when the underlying kernel has a wider range.
pub fn QueryPlan::state(
  self : QueryPlan,
  tdb : Double,
) -> State raise EphemError {
  self.evaluate_entry(self.entries[self.seek(tdb)], tdb)
}

///|
/// Charge the entire route before reading any coefficients. The batch work
/// budget is independent of the number of descriptors visited at plan time.
fn SampleCursor::evaluate(
  self : SampleCursor,
  tdb : Double,
) -> PlannedSample raise EphemError {
  let entry = self.find(tdb) catch { err => return { tdb, result: Err(err), } }
  if entry.route is Some(route) {
    let cost = route.target_segments.length() + route.observer_segments.length()
    if cost > self.allowance {
      raise LimitExceeded("batch edge visits")
    }
    self.allowance -= cost
  }
  let result = Ok(self.plan.evaluate_entry(entry, tdb)) catch {
    err => Err(err)
  }
  { tdb, result, }
}

///|
/// Stop at the first missing, invalid or numerically unusable epoch.
/// The returned states have the exact order and multiplicity of the input.
pub fn QueryPlan::states(
  self : QueryPlan,
  times : Array[Double],
) -> Array[State] raise EphemError {
  let cursor = self.new_cursor(times.length())
  let states = Array(capacity=times.length())
  for epoch in times {
    match cursor.evaluate(epoch).result {
      Ok(state) => states.push(state)
      Err(err) => raise err
    }
  }
  states
}

///|
/// Keep a success or error for every epoch, including duplicates and
/// out-of-horizon times. Excess work is reported once for the entire batch.
pub fn QueryPlan::sample(
  self : QueryPlan,
  times : Array[Double],
) -> Array[PlannedSample] raise EphemError {
  let cursor = self.new_cursor(times.length())
  let rows = Array(capacity=times.length())
  for epoch in times {
    rows.push(cursor.evaluate(epoch))
  }
  rows
}

///|
/// Compute t[i] from i, never from t[i-1]. Adjacent requested samples
/// must remain distinguishable in binary64, including a descending grid.
priv struct SamplingGrid {
  first_tdb : Double
  step : Double
  count : Int32
}

///|
fn SamplingGrid::epoch(self : SamplingGrid, i : Int32) -> Double {
  self.first_tdb + i.to_double() * self.step
}

///|
/// Do not call a visitor or read a record on a malformed time grid.
fn SamplingGrid::validate(self : SamplingGrid) -> Unit raise EphemError {
  if !finite(self.first_tdb) || !finite(self.step) || self.step == 0.0 {
    raise InvalidTime
  }
  let mut prev = self.first_tdb
  for i in 1..<self.count {
    let current = self.epoch(i)
    if !finite(current) ||
      (self.step > 0.0 && current <= prev) ||
      (self.step < 0.0 && current >= prev) {
      raise InvalidTime
    }
    prev = current
  }
}

///|
/// Visits grid entries in input order without storing the whole output.
/// Return false to stop after the current row. The returned count includes
/// that row. Resource exhaustion during iteration can leave a visited prefix.
pub fn QueryPlan::visit_grid(
  self : QueryPlan,
  first_tdb : Double,
  step : Double,
  count : Int32,
  visit : (PlannedSample) -> Bool,
) -> Int32 raise EphemError {
  let cursor = self.new_cursor(count)
  let series : SamplingGrid = { first_tdb, step, count, }
  series.validate()
  for i in 0..<count {
    if !visit(cursor.evaluate(series.epoch(i))) {
      return i + 1
    }
  }
  count
}

///|
/// Evaluate a regular TDB grid. Returns all states or raises the first error.
pub fn QueryPlan::grid(
  self : QueryPlan,
  first_tdb : Double,
  step : Double,
  count : Int32,
) -> Array[State] raise EphemError {
  let cursor = self.new_cursor(count)
  let series : SamplingGrid = { first_tdb, step, count, }
  series.validate()
  let states = Array(capacity=count)
  for i in 0..<count {
    match cursor.evaluate(series.epoch(i)).result {
      Ok(state) => states.push(state)
      Err(err) => raise err
    }
  }
  states
}

///|
/// Collect a regular TDB grid without discarding rows which lie in gaps.
pub fn QueryPlan::sample_grid(
  self : QueryPlan,
  first_tdb : Double,
  step : Double,
  count : Int32,
) -> Array[PlannedSample] raise EphemError {
  let rows = []
  ignore(
    self.visit_grid(first_tdb, step, count, fn(sample) {
      rows.push(sample)
      true
    }),
  )
  rows
}

///|
/// One requested column of a multi-body state table, kept in caller order.
#derive(Debug, Eq)
pub(all) struct StateRequest {
  target : Int32
  observer : Int32
  frame : Int32
}

///|
/// Multiple relative states at the same epoch. Geometric segment values
/// are reused only within this row; no value is carried to another time.
#derive(Debug)
pub struct JointSample {
  tdb : Double
  results : Array[Result[State, EphemError]]
  evaluated_segments : Int32
}

///|
/// A set of requests sharing one SPK, one horizon and one resource budget.
struct JointPlan {
  columns : Array[QueryPlan]
  limits : PlanLimits
}

///|
/// Sweep all required boundaries once. Limit the total number of retained
/// spans and graph traversals across all columns, including duplicate queries.
pub fn Kernel::plan_group(
  self : Kernel,
  requests : Array[StateRequest],
  start_tdb : Double,
  end_tdb : Double,
  limits~ : PlanLimits = PlanLimits::default(),
) -> JointPlan raise EphemError {
  let domain = TimeSpan::new(start_tdb, end_tdb)
  limits.check(self)
  if requests.is_empty() ||
    requests.length() > 256 ||
    requests.length() > limits.max_spans {
    raise LimitExceeded("group size must be 1..256 within span budget")
  }
  let seeds = []
  let columns : Array[QueryPlan] = []
  for req in requests {
    if req.target != req.observer {
      seeds.push(req.target)
      seeds.push(req.observer)
    }
    columns.push({
      kernel: self,
      target: req.target,
      observer: req.observer,
      frame: req.frame,
      domain,
      entries: [],
      budget: limits,
    })
  }
  let events = self.coverage_events(domain, seeds, true)
  let mut remaining_spans = limits.max_spans
  // Unreachable requests can require no edges. Charge each resolution too,
  // to cap combinations of numerous intervals with mostly missing bodies.
  let mut resolutions = limits.max_edge_visits
  self.sweep_events(events, limits, fn(window, active) raise EphemError {
    if resolutions < columns.length() {
      raise LimitExceeded("joint plan resolution count")
    }
    resolutions -= columns.length()
    for col in columns {
      let span : PlanCell = if col.target == col.observer {
        {
          window,
          route: Some({
            ancestor: col.target,
            target_segments: [],
            observer_segments: [],
          }),
          gap: None,
        }
      } else {
        active.resolve(window, col.target, col.observer, col.frame)
      }
      let old = col.entries.length()
      store_plan_span(col.entries, span, limits.max_spans)
      if col.entries.length() > old {
        if remaining_spans == 0 {
          raise LimitExceeded("joint plan span count")
        }
        remaining_spans -= 1
      }
    }
  })
  { columns, limits, }
}

///|
/// Isolate the outer array; individual plans are immutable and reusable.
pub fn JointPlan::plans(self : JointPlan) -> Array[QueryPlan] {
  self.columns.copy()
}

///|
/// A boundary carries separate deltas for the value at the epoch and
/// immediately afterwards. This handles a switch of coverage between two
/// columns with no positive-duration overlap but a simultaneous endpoint.
priv struct CountEvent {
  epoch : Double
  at : Int32
  after : Int32
}

///|
fn joint_boundaries(columns : Array[QueryPlan]) -> Array[CountEvent] {
  let events : Array[CountEvent] = []
  for col in columns {
    for window in col.coverage().parts {
      if window.start_closed {
        events.push({ epoch: window.start_tdb, at: 1, after: 0, })
      } else {
        events.push({ epoch: window.start_tdb, at: 0, after: 1, })
      }
      if window.end_closed {
        events.push({ epoch: window.end_tdb, at: 0, after: -1, })
      } else {
        events.push({ epoch: window.end_tdb, at: -1, after: 0, })
      }
    }
  }
  events.sort_by(fn(a, b) {
    if a.epoch < b.epoch {
      -1
    } else if a.epoch > b.epoch {
      1
    } else {
      0
    }
  })
  events
}

///|
/// A simultaneous schedule. Duplicate requests count as separate columns.
/// The count concerns descriptor routes; evaluating the selected records can
/// still reveal invalid data. Use the full column count for all-body coverage.
pub fn JointPlan::at_least(
  self : JointPlan,
  count : Int32,
) -> TimeWindows raise EphemError {
  if count < 1 || count > self.columns.length() {
    raise LimitExceeded("invalid simultaneous coverage count")
  }
  let events = joint_boundaries(self.columns)
  let parts = []
  let mut cursor = 0
  let mut active = 0
  while cursor < events.length() {
    let tdb = events[cursor].epoch
    let mut after = 0
    while cursor < events.length() && events[cursor].epoch == tdb {
      let change = events[cursor]
      active += change.at
      after += change.after
      cursor += 1
    }
    if active >= count {
      append_window(parts, {
        start_tdb: tdb,
        end_tdb: tdb,
        start_closed: true,
        end_closed: true,
      })
    }
    active += after
    if active >= count && cursor < events.length() {
      append_window(parts, {
        start_tdb: tdb,
        end_tdb: events[cursor].epoch,
        start_closed: false,
        end_closed: false,
      })
    }
  }
  { parts, }
}

///|
/// Compute a row using a shared cache of good and rejected segment values.
/// Shared errors affect only columns depending on that particular edge.
fn JointPlan::row(
  self : JointPlan,
  tdb : Double,
  budget : Int32,
) -> (JointSample, Int32) raise EphemError {
  let shared : Map[Int32, Result[State, EphemError]] = Map([])
  let results = []
  let mut remaining = budget
  for col in self.columns {
    let slot = col.seek(tdb) catch {
      problem => {
        results.push(Err(problem))
        continue
      }
    }
    let span = col.entries[slot]
    if span.route is Some(route) {
      let used = route.target_segments.length() +
        route.observer_segments.length()
      if remaining < used {
        raise LimitExceeded("joint query edge visits")
      }
      remaining -= used
    }
    let result = Ok(col.evaluate_entry(span, tdb, shared=Some(shared))) catch {
      problem => Err(problem)
    }
    results.push(result)
  }
  ({ tdb, results, evaluated_segments: shared.length(), }, remaining)
}

///|
/// Return one result per column, including a typed refusal for an invalid
/// epoch or missing route. A budget error rejects the full request.
pub fn JointPlan::sample_at(
  self : JointPlan,
  tdb : Double,
) -> JointSample raise EphemError {
  if self.columns.length() > self.limits.max_samples {
    raise LimitExceeded("joint sample count")
  }
  let (row, _) = self.row(tdb, self.limits.max_edge_visits)
  row
}

///|
/// Each time generates one row, in the input order. The sample bound
/// covers all row-column pairs rather than just the number of epochs.
pub fn JointPlan::sample(
  self : JointPlan,
  times : Array[Double],
) -> Array[JointSample] raise EphemError {
  if times.length() > self.limits.max_samples / self.columns.length() {
    raise LimitExceeded("joint sample count")
  }
  let mut budget = self.limits.max_edge_visits
  let rows = []
  for epoch in times {
    let (row, remaining) = self.row(epoch, budget)
    rows.push(row)
    budget = remaining
  }
  rows
}

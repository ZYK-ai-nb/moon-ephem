///|
/// Scalar functions of a simultaneous geometric state. A plane offset is
/// measured along the unit normal, independently of the supplied magnitude.
/// Range rate is computed from the encoded velocity, including for type 3.
#derive(Debug, Eq)
pub(all) enum EventCondition {
  RangeLevel(Double)
  PlaneLevel(Vec3, Double)
  RadialSpeedLevel(Double)
}

///|
#derive(Debug, Eq)
pub(all) enum EventSense {
  Increasing
  Decreasing
  SampledZero
}

///|
/// A sign-changing bracket or an exactly sampled zero. The two times are
/// never on opposite sides of a polynomial boundary.
#derive(Debug, Eq)
pub struct EventBracket {
  left_tdb : Double
  right_tdb : Double
  left_value : Double
  right_value : Double
  sense : EventSense
  iterations : Int32
}

///|
/// Boundary crossings need separate interpretation. A step between two
/// independent polynomial approximations need not pass through zero.
#derive(Debug, Eq)
pub struct BoundaryChange {
  before_tdb : Double
  after_tdb : Double
  before_value : Double
  after_value : Double
  route_changed : Bool
}

///|
pub struct EventSearch {
  brackets : Array[EventBracket]
  boundary_changes : Array[BoundaryChange]
  gaps : TimeWindows
  evaluations : Int32
  pieces : Int32
}

///|
pub(all) struct SearchOptions {
  step_seconds : Double
  tolerance_seconds : Double
  max_evaluations : Int32
  max_iterations : Int32
  max_pieces : Int32
}

///|
pub fn SearchOptions::new(
  step_seconds : Double,
  tolerance_seconds : Double,
) -> SearchOptions {
  {
    step_seconds,
    tolerance_seconds,
    max_evaluations: 100000,
    max_iterations: 96,
    max_pieces: 16384,
  }
}

///|
fn SearchOptions::validate(self : SearchOptions) -> Unit raise EphemError {
  require(
    finite(self.step_seconds) &&
    self.step_seconds > 0.0 &&
    finite(self.tolerance_seconds) &&
    self.tolerance_seconds > 0.0 &&
    self.tolerance_seconds <= self.step_seconds,
    0,
    "require finite positive tolerance <= event step",
  )
  if self.max_evaluations <= 0 ||
    self.max_evaluations > 1000000 ||
    self.max_iterations <= 0 ||
    self.max_iterations > 2048 ||
    self.max_pieces <= 0 ||
    self.max_pieces > 100000 {
    raise LimitExceeded("event search options")
  }
}

///|
fn EventCondition::prepared(
  self : EventCondition,
) -> EventCondition raise EphemError {
  match self {
    PlaneLevel(normal, offset) =>
      PlaneLevel(
        normal.unit_vector(),
        checked_scalar(offset, "invalid plane offset"),
      )
    RangeLevel(distance) => {
      require(finite(distance) && distance >= 0.0, 0, "invalid range threshold")
      self
    }
    RadialSpeedLevel(speed) => {
      require(finite(speed), 0, "invalid speed threshold")
      self
    }
  }
}

///|
fn EventCondition::residual(
  self : EventCondition,
  state : State,
) -> Double raise EphemError {
  let difference = match self {
    PlaneLevel(normal, offset) => state.position.project_on(normal) - offset
    RangeLevel(distance) => state.position.length() - distance
    RadialSpeedLevel(speed) =>
      state.velocity.project_on(state.position.unit_vector()) - speed
  }
  checked_scalar(difference, "event residual overflow")
}

///|
/// The next representable time handles open bounds without an arbitrary
/// epsilon, which could completely erase a short interval at a large epoch.
fn adjacent_tdb(t : Double, forward : Bool) -> Double {
  if t == 0.0 {
    let tiny = 1L.reinterpret_as_double()
    return if forward { tiny } else { -tiny }
  }
  let bits = t.reinterpret_as_int64()
  if (t > 0.0) == forward {
    (bits + 1L).reinterpret_as_double()
  } else {
    (bits - 1L).reinterpret_as_double()
  }
}

///|
fn TimeSpan::representable_pair(self : TimeSpan) -> (Double, Double)? {
  let a = if self.start_closed {
    self.start_tdb
  } else {
    adjacent_tdb(self.start_tdb, true)
  }
  let b = if self.end_closed {
    self.end_tdb
  } else {
    adjacent_tdb(self.end_tdb, false)
  }
  if a > b || !finite(a) || !finite(b) {
    None
  } else {
    Some((a, b))
  }
}

///|
priv struct EventPoint {
  time : Double
  value : Double
}

///|
priv struct SearchCursor {
  plan : QueryPlan
  condition : EventCondition
  options : SearchOptions
  found : Array[EventBracket]
  boundaries : Array[BoundaryChange]
  mut evaluations : Int32
  mut pieces : Int32
  mut visits : Int32
  mut edge_count : Int32
  mut previous : EventPoint?
}

///|
fn SearchCursor::evaluate(
  self : SearchCursor,
  t : Double,
) -> EventPoint raise EphemError {
  if self.evaluations >= self.options.max_evaluations {
    raise LimitExceeded("event sample evaluations")
  }
  if self.edge_count > self.plan.budget.max_edge_visits - self.visits {
    raise LimitExceeded("event route visits")
  }
  self.visits += self.edge_count
  self.evaluations += 1
  let value = self.condition.residual(self.plan.state(t))
  { time: t, value, }
}

///|
fn EventPoint::opposite(self : EventPoint, other : EventPoint) -> Bool {
  (self.value < 0.0 && other.value > 0.0) ||
  (self.value > 0.0 && other.value < 0.0)
}

///|
fn EventPoint::exact_hit(self : EventPoint, iterations : Int32) -> EventBracket {
  {
    left_tdb: self.time,
    right_tdb: self.time,
    left_value: self.value,
    right_value: self.value,
    iterations,
    sense: SampledZero,
  }
}

///|
/// Stop at the requested width or when no representable interior time
/// exists. Never return a wide bracket merely because the budget ran out.
fn SearchCursor::refine(
  self : SearchCursor,
  first : EventPoint,
  last : EventPoint,
) -> EventBracket raise EphemError {
  let mut left = first
  let mut right = last
  let mut rounds = 0
  while right.time - left.time > self.options.tolerance_seconds {
    let mid = if left.time < 0.0 && right.time > 0.0 {
      left.time * 0.5 + right.time * 0.5
    } else {
      left.time + (right.time - left.time) * 0.5
    }
    if mid <= left.time || mid >= right.time {
      break
    }
    if rounds >= self.options.max_iterations {
      raise LimitExceeded("event bisection iterations")
    }
    let trial = self.evaluate(mid)
    rounds += 1
    if trial.value == 0.0 {
      return trial.exact_hit(rounds)
    }
    if left.opposite(trial) {
      right = trial
    } else {
      left = trial
    }
  }
  {
    left_tdb: left.time,
    right_tdb: right.time,
    left_value: left.value,
    right_value: right.value,
    iterations: rounds,
    sense: if left.value < 0.0 {
      Increasing
    } else {
      Decreasing
    },
  }
}

///|
fn SearchCursor::piece(
  self : SearchCursor,
  start : Double,
  stop : Double,
  route_changed : Bool,
) -> Unit raise EphemError {
  if self.pieces >= self.options.max_pieces {
    raise LimitExceeded("event polynomial pieces")
  }
  self.pieces += 1
  let mut a = self.evaluate(start)
  if self.previous is Some(prior) && prior.opposite(a) {
    self.boundaries.push({
      before_tdb: prior.time,
      after_tdb: a.time,
      before_value: prior.value,
      after_value: a.value,
      route_changed,
    })
  }
  if a.value == 0.0 {
    self.found.push(a.exact_hit(0))
  }
  while a.time < stop {
    let next = (a.time + self.options.step_seconds).min(stop)
    require(next > a.time, 0, "event grid cannot advance at this epoch")
    let b = self.evaluate(next)
    if b.value == 0.0 {
      self.found.push(b.exact_hit(0))
    } else if a.opposite(b) {
      self.found.push(self.refine(a, b))
    }
    a = b
  }
  self.previous = Some(a)
}

///|
/// Return the first binary64 epoch owned by a new record. Rounding down at
/// the break would put the very last sample of the left record in the right
/// search piece. Use the same split arithmetic as the record selector.
fn first_record_epoch(layout : Layout, k : Int32) -> Double raise EphemError {
  let boundary = split_scalar(layout.initial).plus(
    split_product(layout.interval, k.to_double()),
  )
  if !boundary.valid() {
    raise InvalidTime
  }
  if boundary.low > 0.0 {
    adjacent_tdb(boundary.high, true)
  } else {
    boundary.high
  }
}

///|
fn SearchCursor::split_leg(
  self : SearchCursor,
  edges : Array[Int32],
  start : Double,
  stop : Double,
  seen : Map[Double, Bool],
  cuts : Array[Double],
) -> Unit raise EphemError {
  let first = TdbInstant::seconds(start)
  let last = TdbInstant::seconds(stop)
  for index in edges {
    let segment = self.plan.kernel.segments[index]
    guard segment.layout is Some(layout) else {
      raise Unsupported("event search requires type 2/3 records")
    }
    let begin = precise_record_index(layout, first)
    let end = precise_record_index(layout, last)
    if end - begin > self.plan.budget.max_edge_visits - self.visits {
      raise LimitExceeded("event record boundary visits")
    }
    self.visits += end - begin
    for k = begin + 1; k <= end; k = k + 1 {
      let boundary = first_record_epoch(layout, k)
      if boundary > start && boundary <= stop && !seen.contains(boundary) {
        if cuts.length() >= self.options.max_pieces - self.pieces {
          raise LimitExceeded("event record boundaries")
        }
        cuts.push(boundary)
        seen[boundary] = true
      }
    }
  }
}

///|
fn SearchCursor::span(
  self : SearchCursor,
  span : PlanSpan,
) -> Unit raise EphemError {
  guard span.route is Some(route) else {
    self.previous = None
    return
  }
  guard span.window.representable_pair() is Some((start, stop)) else {
    self.previous = None
    return
  }
  self.edge_count = route.target_segments.length() +
    route.observer_segments.length()
  let cuts = []
  let seen = Map([])
  self.split_leg(route.target_segments, start, stop, seen, cuts)
  self.split_leg(route.observer_segments, start, stop, seen, cuts)
  cuts.sort()
  let mut begin = start
  for cut in cuts {
    self.piece(begin, adjacent_tdb(cut, false), begin == start)
    begin = cut
  }
  self.piece(begin, stop, begin == start)
}

///|
/// Sample within individual route and polynomial pieces. This is a search
/// for observed sign changes and exact sampled zeros, not a complete root
/// isolation method: a tangency or two crossings between samples can be missed.
pub fn QueryPlan::search(
  self : QueryPlan,
  condition : EventCondition,
  options : SearchOptions,
) -> EventSearch raise EphemError {
  options.validate()
  let cursor : SearchCursor = {
    plan: self,
    condition: condition.prepared(),
    options,
    found: [],
    boundaries: [],
    evaluations: 0,
    pieces: 0,
    visits: 0,
    edge_count: 0,
    previous: None,
  }
  for entry in self.entries {
    cursor.span(entry.detached())
  }
  {
    brackets: cursor.found,
    boundary_changes: cursor.boundaries,
    gaps: self.gaps(),
    evaluations: cursor.evaluations,
    pieces: cursor.pieces,
  }
}

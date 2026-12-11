///|
/// Why the highest-priority descriptors do not form a usable route.
/// Disconnected gives the two terminal centers. The first field of
/// WrongFrame and UnavailableType is a zero-based winning segment index.
#derive(Debug, Eq)
pub(all) enum CoverageGap {
  Disconnected(Int32, Int32)
  Cycle(Int32)
  DepthLimit
  WrongFrame(Int32, Int32)
  UnavailableType(Int32, Int32)
}

///|
/// The two legs both run from body to common center. Their segment indices
/// refer to the original immutable kernel in traversal order.
#derive(Debug, Eq)
pub struct CenterRoute {
  ancestor : Int32
  target_segments : Array[Int32]
  observer_segments : Array[Int32]
}

///|
/// Exactly one of route and gap is present. An available route refers to
/// descriptor coverage; data words still receive the regular runtime checks.
#derive(Debug, Eq)
pub struct PlanSpan {
  window : TimeSpan
  route : CenterRoute?
  gap : CoverageGap?
}

///|
/// Keep connected but unusable paths private. The first bad coefficient on
/// an earlier edge must still precede a later frame/type rejection at runtime.
priv struct PlanCell {
  window : TimeSpan
  route : CenterRoute?
  gap : CoverageGap?
}

///|
/// The original kernel is retained so that a plan can never be accidentally
/// applied to a different file with the same body ids.
struct QueryPlan {
  kernel : Kernel
  target : Int32
  observer : Int32
  frame : Int32
  domain : TimeSpan
  entries : Array[PlanCell]
  budget : PlanLimits
}

///|
fn PlanCell::detached(self : PlanCell) -> PlanSpan {
  guard self.gap is None && self.route is Some(route) else {
    return { window: self.window, route: None, gap: self.gap, }
  }
  {
    window: self.window,
    gap: None,
    route: Some({
      ancestor: route.ancestor,
      target_segments: route.target_segments.copy(),
      observer_segments: route.observer_segments.copy(),
    }),
  }
}

///|
/// Returns bounded path information including the stop reason. A stop above
/// a common ancestor does not prevent a query between the two lower bodies.
fn ActiveSegments::trace(
  self : ActiveSegments,
  body : Int32,
) -> Path raise EphemError {
  let nodes = [body]
  let edges = []
  let seen : Map[Int32, Bool] = Map([(body, true)])
  let mut current = body
  let mut cycle = None
  let mut limited = false
  while self.winner(current) is Some(index) {
    if edges.length() >= self.kernel.limits.max_chain {
      limited = true
      break
    }
    if self.allowance == 0 {
      raise LimitExceeded("planning edge visits")
    }
    self.allowance -= 1
    let center = self.kernel.segments[index].info.center
    if seen.contains(center) {
      cycle = Some(center)
      break
    }
    seen[center] = true
    nodes.push(center)
    edges.push(index)
    current = center
  }
  { nodes, edges, cycle, limited, }
}

///|
fn route_gap(
  kernel : Kernel,
  path : Path,
  count : Int32,
  frame : Int32,
) -> CoverageGap? {
  for i in 0..<count {
    let index = path.edges[i]
    let segment = kernel.segments[index]
    if segment.info.frame != frame {
      return Some(WrongFrame(index, segment.info.frame))
    }
    if segment.layout is None {
      return Some(UnavailableType(index, segment.info.data_type))
    }
  }
  None
}

///|
fn unreachable_reason(left : Path, right : Path) -> CoverageGap {
  if left.limited || right.limited {
    return DepthLimit
  }
  if left.cycle is Some(body) {
    return Cycle(body)
  }
  if right.cycle is Some(body) {
    return Cycle(body)
  }
  Disconnected(
    left.nodes[left.nodes.length() - 1],
    right.nodes[right.nodes.length() - 1],
  )
}

///|
/// Pick the first common center encountered from the target, following the
/// scalar evaluator's tie rule even if both paths enter a cycle.
fn ActiveSegments::resolve(
  self : ActiveSegments,
  window : TimeSpan,
  target : Int32,
  observer : Int32,
  frame : Int32,
) -> PlanCell raise EphemError {
  let left = self.trace(target)
  let right = self.trace(observer)
  let right_index : Map[Int32, Int32] = Map([])
  for j, node in right.nodes {
    right_index[node] = j
  }
  for i, body in left.nodes {
    guard right_index.get(body) is Some(j) else { continue }
    let gap = match route_gap(self.kernel, left, i, frame) {
      Some(reason) => Some(reason)
      None => route_gap(self.kernel, right, j, frame)
    }
    let route : CenterRoute = {
      ancestor: body,
      target_segments: Array::makei(i, fn(k) { left.edges[k] }),
      observer_segments: Array::makei(j, fn(k) { right.edges[k] }),
    }
    return { window, route: Some(route), gap, }
  }
  { window, route: None, gap: Some(unreachable_reason(left, right)), }
}

///|
/// The sweep emits an ordered partition, so equal neighboring resolutions
/// can be joined unconditionally, with no loss of point-only overrides.
fn store_plan_span(
  entries : Array[PlanCell],
  next : PlanCell,
  limit : Int32,
) -> Unit raise EphemError {
  if entries.last() is Some(prev) &&
    prev.route == next.route &&
    prev.gap == next.gap {
    entries[entries.length() - 1] = {
      ..prev,
      window: {
        ..prev.window,
        end_tdb: next.window.end_tdb,
        end_closed: next.window.end_closed,
      },
    }
  } else {
    if entries.length() >= limit {
      raise LimitExceeded("query plan spans")
    }
    entries.push(next)
  }
}

///|
/// Plan the inclusive [start_tdb, end_tdb] horizon in TDB seconds past J2000.
/// The file is swept only at relevant descriptor boundaries. The resulting
/// plan is deterministic for arbitrary input order and reusable across calls.
pub fn Kernel::plan(
  self : Kernel,
  target : Int32,
  observer : Int32,
  start_tdb : Double,
  end_tdb : Double,
  frame~ : Int32 = 1,
  limits~ : PlanLimits = PlanLimits::default(),
) -> QueryPlan raise EphemError {
  let domain = TimeSpan::new(start_tdb, end_tdb)
  limits.check(self)
  let entries : Array[PlanCell] = []
  if target == observer {
    let route : CenterRoute = {
      ancestor: target,
      target_segments: [],
      observer_segments: [],
    }
    entries.push({ window: domain, route: Some(route), gap: None, })
  } else {
    let events = self.coverage_events(domain, [target, observer], true)
    self.sweep_events(events, limits, fn(window, active) raise EphemError {
      let entry = active.resolve(window, target, observer, frame)
      store_plan_span(entries, entry, limits.max_spans)
    })
  }
  { kernel: self, target, observer, frame, domain, entries, budget: limits, }
}

///|
pub fn QueryPlan::spans(self : QueryPlan) -> Array[PlanSpan] {
  self.entries.map(PlanCell::detached)
}

///|
pub fn QueryPlan::horizon(self : QueryPlan) -> TimeSpan {
  self.domain
}

///|
pub fn QueryPlan::bodies(self : QueryPlan) -> (Int32, Int32, Int32) {
  (self.target, self.observer, self.frame)
}

///|
fn QueryPlan::select_windows(self : QueryPlan, usable : Bool) -> TimeWindows {
  let parts = []
  for span in self.entries {
    if (span.gap is None) == usable {
      append_window(parts, span.window)
    }
  }
  { parts, }
}

///|
/// Union of all intervals for which the descriptors form a usable route.
pub fn QueryPlan::coverage(self : QueryPlan) -> TimeWindows {
  self.select_windows(true)
}

///|
pub fn QueryPlan::gaps(self : QueryPlan) -> TimeWindows {
  self.select_windows(false)
}

///|
/// Count a shared endpoint in the component that owns it. A point-only
/// segment can sit between two open neighbors sharing its timestamp.
fn QueryPlan::seek(self : QueryPlan, tdb : Double) -> Int32 raise EphemError {
  if !finite(tdb) {
    raise InvalidTime
  }
  if !self.domain.contains(tdb) {
    raise OutOfRange(tdb)
  }
  let mut low = 0
  let mut high = self.entries.length()
  while low < high {
    let mid = low + (high - low) / 2
    let window = self.entries[mid].window
    if window.contains(tdb) {
      return mid
    }
    if tdb <= window.start_tdb {
      high = mid
    } else {
      low = mid + 1
    }
  }
  raise OutOfRange(tdb)
}

///|
pub fn QueryPlan::locate(
  self : QueryPlan,
  tdb : Double,
) -> PlanSpan raise EphemError {
  self.entries[self.seek(tdb)].detached()
}

///|
/// Return times over which a given physical segment is a necessary edge.
/// A descriptor may be selected but unnecessary above the common ancestor.
pub fn QueryPlan::usage(
  self : QueryPlan,
  index : Int32,
) -> TimeWindows raise EphemError {
  require(
    index >= 0 && index < self.kernel.segments.length(),
    0,
    "segment index out of range",
  )
  let parts = []
  for span in self.entries {
    guard span.gap is None && span.route is Some(route) else { continue }
    if route.target_segments.contains(index) ||
      route.observer_segments.contains(index) {
      append_window(parts, span.window)
    }
  }
  { parts, }
}

///|
/// Determine which descriptors are needed to evaluate an observing window.
/// Consecutive cells may use the same segment because only the other leg
/// changes. Return each index once, ordered by its first use.
pub fn QueryPlan::required_segments(
  self : QueryPlan,
  windows : TimeWindows,
) -> Array[Int32] {
  let used : Map[Int32, Bool] = Map([])
  let selected = []
  let mut cursor = 0
  for entry in self.entries {
    guard entry.gap is None && entry.route is Some(route) else { continue }
    while cursor < windows.parts.length() &&
          windows.parts[cursor].before(entry.window) {
      cursor += 1
    }
    if cursor == windows.parts.length() {
      break
    }
    if entry.window.before(windows.parts[cursor]) {
      continue
    }
    for leg in [route.target_segments, route.observer_segments] {
      for index in leg {
        if !used.contains(index) {
          used[index] = true
          selected.push(index)
        }
      }
    }
  }
  selected
}

///|
/// Independent limits for planning and executing a schedule. The kernel's own
/// depth and file limits apply as well. Budget errors never return partial plans.
#derive(Debug)
pub(all) struct PlanLimits {
  max_descriptors : Int32
  max_spans : Int32
  max_edge_visits : Int32
  max_samples : Int32
}

///|
pub fn PlanLimits::default() -> PlanLimits {
  {
    max_descriptors: 16384,
    max_spans: 32768,
    max_edge_visits: 1000000,
    max_samples: 100000,
  }
}

///|
fn PlanLimits::check(
  self : PlanLimits,
  kernel : Kernel,
) -> Unit raise EphemError {
  if self.max_descriptors <= 0 ||
    self.max_descriptors > 1000000 ||
    self.max_spans <= 0 ||
    self.max_spans > 1000000 ||
    self.max_edge_visits <= 0 ||
    self.max_edge_visits > 10000000 ||
    self.max_samples <= 0 ||
    self.max_samples > 1000000 {
    raise LimitExceeded("invalid plan limits")
  }
  if kernel.segments.length() > self.max_descriptors {
    raise LimitExceeded("plan descriptor count")
  }
}

///|
/// Both events of a zero-width descriptor occur at the same time. Entries
/// take effect before resolving the point, exits after it.
priv struct CoverageEvent {
  tdb : Double
  segment : Int32
  entering : Bool
}

///|
priv struct ActiveSegments {
  kernel : Kernel
  heaps : Map[Int32, Array[Int32]]
  active : Array[Bool]
  mut allowance : Int32
}

///|
fn ActiveSegments::new(kernel : Kernel, limits : PlanLimits) -> ActiveSegments {
  {
    kernel,
    heaps: Map([]),
    active: Array::make(kernel.segments.length(), false),
    allowance: limits.max_edge_visits,
  }
}

///|
/// File indices are priorities. Each segment enters once and leaves once.
/// Lazy invalidation avoids needing a heap-position map for obscured segments.
fn ActiveSegments::enter(self : ActiveSegments, index : Int32) -> Unit {
  let body = self.kernel.segments[index].info.target
  let heap = self.heaps.get_or_init(body, fn() { [] })
  self.active[index] = true
  let mut at = heap.length()
  heap.push(index)
  while at > 0 {
    let parent = (at - 1) / 2
    if heap[parent] >= index {
      break
    }
    heap[at] = heap[parent]
    at = parent
  }
  heap[at] = index
}

///|
fn remove_heap_head(heap : Array[Int32]) -> Unit {
  guard heap.pop() is Some(value) else { return }
  if heap.is_empty() {
    return
  }
  let mut at = 0
  while at < heap.length() / 2 {
    let left = at * 2 + 1
    let right = left + 1
    let child = if right < heap.length() && heap[right] > heap[left] {
      right
    } else {
      left
    }
    if heap[child] <= value {
      break
    }
    heap[at] = heap[child]
    at = child
  }
  heap[at] = value
}

///|
fn ActiveSegments::winner(self : ActiveSegments, body : Int32) -> Int32? {
  guard self.heaps.get(body) is Some(heap) else { return None }
  while !heap.is_empty() {
    let head = heap[0]
    if self.active[head] {
      return Some(head)
    }
    remove_heap_head(heap)
  }
  None
}

///|
/// Build the reachability closure over all possible winners in the horizon.
/// A target's center may change, even if its own coverage has no gaps.
fn Kernel::coverage_events(
  self : Kernel,
  horizon : TimeSpan,
  seeds : Array[Int32],
  follow_centers : Bool,
) -> Array[CoverageEvent] {
  let candidates : Map[Int32, Array[Int32]] = Map([])
  for i, segment in self.segments {
    let info = segment.info
    if info.end_tdb < horizon.start_tdb || info.start_tdb > horizon.end_tdb {
      continue
    }
    let entries = candidates.get_or_init(info.target, fn() { [] })
    entries.push(i)
  }
  // Two non-segment sentinels force cells even for an empty kernel or
  // completely disconnected bodies. They don't modify the active set.
  let events : Array[CoverageEvent] = [
    { tdb: horizon.start_tdb, segment: -1, entering: true, },
    { tdb: horizon.end_tdb, segment: -1, entering: false, },
  ]
  let queue = seeds.copy()
  let mut cursor = 0
  while cursor < queue.length() {
    let body = queue[cursor]
    cursor += 1
    guard candidates.remove_and_get(body) is Some(indices) else { continue }
    for index in indices {
      let info = self.segments[index].info
      let low = if info.start_tdb < horizon.start_tdb {
        horizon.start_tdb
      } else {
        info.start_tdb
      }
      let high = if info.end_tdb > horizon.end_tdb {
        horizon.end_tdb
      } else {
        info.end_tdb
      }
      events.push({ tdb: low, segment: index, entering: true, })
      events.push({ tdb: high, segment: index, entering: false, })
      if follow_centers {
        queue.push(info.center)
      }
    }
  }
  events.sort_by(fn(a, b) {
    if a.tdb < b.tdb {
      -1
    } else if a.tdb > b.tdb {
      1
    } else {
      0
    }
  })
  events
}

///|
/// Resolve each endpoint separately from its adjacent open cells, without
/// midpoint probes. Works even if no floating value exists in the open cell.
fn Kernel::sweep_events(
  self : Kernel,
  events : Array[CoverageEvent],
  limits : PlanLimits,
  visit : (TimeSpan, ActiveSegments) -> Unit raise EphemError,
) -> Unit raise EphemError {
  let active = ActiveSegments::new(self, limits)
  let mut cursor = 0
  while cursor < events.length() {
    let epoch = events[cursor].tdb
    let mut stop = cursor
    while stop < events.length() && events[stop].tdb == epoch {
      let event = events[stop]
      if event.segment >= 0 && event.entering {
        active.enter(event.segment)
      }
      stop += 1
    }
    visit(
      {
        start_tdb: epoch,
        end_tdb: epoch,
        start_closed: true,
        end_closed: true,
      },
      active,
    )
    for i in cursor..<stop {
      let event = events[i]
      if event.segment >= 0 && !event.entering {
        active.active[event.segment] = false
      }
    }
    if stop < events.length() {
      visit(
        {
          start_tdb: epoch,
          end_tdb: events[stop].tdb,
          start_closed: false,
          end_closed: false,
        },
        active,
      )
    }
    cursor = stop
  }
}

///|
/// One winning descriptor and its exact effective interval in file order.
/// The segment index is zero based, consistently with Kernel::segment_state.
#derive(Debug, Eq)
pub struct SegmentWindow {
  window : TimeSpan
  segment : Int32
}

///|
/// Descriptor coverage is independent of requested reference frame and
/// availability of a path to any observer. Unsupported types still mask
/// older data. Use Kernel::plan for geometrically usable descriptor routes.
pub fn Kernel::effective_segments(
  self : Kernel,
  target : Int32,
  start_tdb : Double,
  end_tdb : Double,
  limits~ : PlanLimits = PlanLimits::default(),
) -> Array[SegmentWindow] raise EphemError {
  let horizon = TimeSpan::new(start_tdb, end_tdb)
  limits.check(self)
  let events = self.coverage_events(horizon, [target], false)
  let out : Array[SegmentWindow] = []
  self.sweep_events(events, limits, fn(window, active) raise EphemError {
    guard active.winner(target) is Some(index) else { return }
    if out.last() is Some(previous) &&
      previous.segment == index &&
      previous.window.end_tdb == window.start_tdb &&
      (previous.window.end_closed || window.start_closed) {
      out[out.length() - 1] = {
        window: {
          ..previous.window,
          end_tdb: window.end_tdb,
          end_closed: window.end_closed,
        },
        segment: index,
      }
    } else {
      if out.length() >= limits.max_spans {
        raise LimitExceeded("effective segment spans")
      }
      out.push({ window, segment: index, })
    }
  })
  out
}

///|
/// Raw union of all summary intervals for a target, ignoring frame, type
/// and center connectivity. Does not read any coefficient.
pub fn Kernel::target_coverage(self : Kernel, target : Int32) -> TimeWindows {
  let parts : Array[TimeSpan] = []
  for segment in self.segments {
    let info = segment.info
    if info.target == target {
      parts.push({
        start_tdb: info.start_tdb,
        end_tdb: info.end_tdb,
        start_closed: true,
        end_closed: true,
      })
    }
  }
  TimeWindows::from_spans(parts)
}

///|
/// Split one descriptor's original interval into visible and superseded
/// portions. Intersect only with newer descriptors for the same target.
#derive(Debug)
pub struct SegmentVisibility {
  descriptor : TimeSpan
  visible : Array[TimeSpan]
  shadowed : Array[SegmentWindow]
}

///|
pub fn Kernel::segment_visibility(
  self : Kernel,
  index : Int32,
  limits~ : PlanLimits = PlanLimits::default(),
) -> SegmentVisibility raise EphemError {
  require(
    index >= 0 && index < self.segments.length(),
    0,
    "segment index out of range",
  )
  let info = self.segments[index].info
  let descriptor = TimeSpan::new(info.start_tdb, info.end_tdb)
  let winners = self.effective_segments(
    info.target,
    info.start_tdb,
    info.end_tdb,
    limits~,
  )
  let visible = []
  let shadowed = []
  for part in winners {
    if part.segment == index {
      visible.push(part.window)
    } else {
      shadowed.push(part)
    }
  }
  { descriptor, visible, shadowed, }
}

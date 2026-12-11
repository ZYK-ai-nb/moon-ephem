///|
/// A nonempty interval of TDB seconds past J2000. A singleton contains its
/// endpoint. Bounds carry their exact binary64 value; no tolerance is applied.
#derive(Debug, Eq)
pub struct TimeSpan {
  start_tdb : Double
  end_tdb : Double
  start_closed : Bool
  end_closed : Bool
}

///|
pub fn TimeSpan::new(
  start_tdb : Double,
  end_tdb : Double,
  start_closed~ : Bool = true,
  end_closed~ : Bool = true,
) -> TimeSpan raise EphemError {
  if !finite(start_tdb) || !finite(end_tdb) {
    raise InvalidTime
  }
  guard time_piece(start_tdb, end_tdb, start_closed, end_closed) is Some(window) else {
    raise InvalidTime
  }
  window
}

///|
fn time_piece(
  start_tdb : Double,
  end_tdb : Double,
  start_closed : Bool,
  end_closed : Bool,
) -> TimeSpan? {
  if start_tdb < end_tdb || (start_tdb == end_tdb && start_closed && end_closed) {
    Some({ start_tdb, end_tdb, start_closed, end_closed, })
  } else {
    None
  }
}

///|
pub fn TimeSpan::contains(self : TimeSpan, tdb : Double) -> Bool {
  (tdb > self.start_tdb || (tdb == self.start_tdb && self.start_closed)) &&
  (tdb < self.end_tdb || (tdb == self.end_tdb && self.end_closed))
}

///|
pub fn TimeSpan::intersection(self : TimeSpan, other : TimeSpan) -> TimeSpan? {
  let low = if self.start_tdb > other.start_tdb {
    self.start_tdb
  } else {
    other.start_tdb
  }
  let high = if self.end_tdb < other.end_tdb {
    self.end_tdb
  } else {
    other.end_tdb
  }
  time_piece(
    low,
    high,
    self.contains(low) && other.contains(low),
    self.contains(high) && other.contains(high),
  )
}

///|
/// True if every point of one interval precedes every point of the other.
fn TimeSpan::before(self : TimeSpan, other : TimeSpan) -> Bool {
  self.end_tdb < other.start_tdb ||
  (self.end_tdb == other.start_tdb && !(self.end_closed && other.start_closed))
}

///|
fn TimeSpan::order(self : TimeSpan, other : TimeSpan) -> Int32 {
  if self.start_tdb < other.start_tdb {
    -1
  } else if self.start_tdb > other.start_tdb {
    1
  } else if self.start_closed == other.start_closed {
    0
  } else if self.start_closed {
    -1
  } else {
    1
  }
}

///|
/// Sorted components are contiguous at a shared edge if at least one owns it.
/// With two open edges the omitted instant is a gap, even at equal bounds.
fn append_window(out : Array[TimeSpan], next : TimeSpan) -> Unit {
  guard out.last() is Some(previous) else {
    out.push(next)
    return
  }
  if previous.end_tdb < next.start_tdb ||
    (
      previous.end_tdb == next.start_tdb &&
      !previous.end_closed &&
      !next.start_closed
    ) {
    out.push(next)
    return
  }
  let end_tdb = if previous.end_tdb >= next.end_tdb {
    previous.end_tdb
  } else {
    next.end_tdb
  }
  out[out.length() - 1] = {
    start_tdb: previous.start_tdb,
    start_closed: previous.start_closed ||
    (previous.start_tdb == next.start_tdb && next.start_closed),
    end_tdb,
    end_closed: previous.contains(end_tdb) || next.contains(end_tdb),
  }
}

///|
/// Immutable normalized union. Input arrays are copied and ordered. The
/// linear set operations never change either operand.
struct TimeWindows {
  parts : Array[TimeSpan]
}

///|
pub fn TimeWindows::from_spans(spans : Array[TimeSpan]) -> TimeWindows {
  let sorted = spans.copy()
  sorted.sort_by(TimeSpan::order)
  let parts = []
  for span in sorted {
    append_window(parts, span)
  }
  { parts, }
}

///|
pub fn TimeWindows::spans(self : TimeWindows) -> Array[TimeSpan] {
  self.parts.copy()
}

///|
pub fn TimeWindows::length(self : TimeWindows) -> Int32 {
  self.parts.length()
}

///|
/// Binary search for the component that contains a given finite epoch.
pub fn TimeWindows::containing(self : TimeWindows, tdb : Double) -> TimeSpan? {
  if !finite(tdb) {
    return None
  }
  let mut first = 0
  let mut stop = self.parts.length()
  while first < stop {
    let mid = first + (stop - first) / 2
    let part = self.parts[mid]
    if part.contains(tdb) {
      return Some(part)
    } else if tdb <= part.start_tdb {
      stop = mid
    } else {
      first = mid + 1
    }
  }
  None
}

///|
pub fn TimeWindows::contains(self : TimeWindows, tdb : Double) -> Bool {
  self.containing(tdb) is Some(_)
}

///|
/// Check continuous coverage of an exposure, including any singleton
/// gaps between its endpoints. A normalized union needs only one component
/// to contain the entire interval, even for an open-ended request.
pub fn TimeWindows::covers(self : TimeWindows, exposure : TimeSpan) -> Bool {
  let mut low = 0
  let mut high = self.parts.length()
  while low < high {
    let mid = low + (high - low) / 2
    if self.parts[mid].before(exposure) {
      low = mid + 1
    } else {
      high = mid
    }
  }
  low < self.parts.length() &&
  self.parts[low].intersection(exposure) == Some(exposure)
}

///|
pub fn TimeWindows::union(
  self : TimeWindows,
  other : TimeWindows,
) -> TimeWindows {
  let parts = []
  let mut i = 0
  let mut j = 0
  while i < self.parts.length() || j < other.parts.length() {
    if j == other.parts.length() ||
      (i < self.parts.length() && self.parts[i].order(other.parts[j]) <= 0) {
      append_window(parts, self.parts[i])
      i += 1
    } else {
      append_window(parts, other.parts[j])
      j += 1
    }
  }
  { parts, }
}

///|
pub fn TimeWindows::intersection(
  self : TimeWindows,
  other : TimeWindows,
) -> TimeWindows {
  let parts = []
  let mut i = 0
  let mut j = 0
  while i < self.parts.length() && j < other.parts.length() {
    let left = self.parts[i]
    let right = other.parts[j]
    if left.intersection(right) is Some(piece) {
      append_window(parts, piece)
    }
    if left.end_tdb <= right.end_tdb {
      i += 1
    }
    if right.end_tdb <= left.end_tdb {
      j += 1
    }
  }
  { parts, }
}

///|
/// Remove occupied times, preserving isolated endpoints. A blocker can span
/// multiple source components, so only consume it if its far edge was reached.
pub fn TimeWindows::difference(
  self : TimeWindows,
  occupied : TimeWindows,
) -> TimeWindows {
  let parts = []
  let mut cursor = 0
  for source in self.parts {
    let mut remaining = Some(source)
    while cursor < occupied.parts.length() {
      guard remaining is Some(tail) else { break }
      let block = occupied.parts[cursor]
      if block.before(tail) {
        cursor += 1
        continue
      }
      if tail.before(block) {
        break
      }
      guard tail.intersection(block) is Some(cut) else { break }
      if time_piece(
          tail.start_tdb,
          cut.start_tdb,
          tail.start_closed,
          tail.contains(cut.start_tdb) && !cut.start_closed,
        )
        is Some(left) {
        parts.push(left)
      }
      remaining = time_piece(
        cut.end_tdb,
        tail.end_tdb,
        tail.contains(cut.end_tdb) && !cut.end_closed,
        tail.end_closed,
      )
      if block.end_tdb <= tail.end_tdb {
        cursor += 1
      }
    }
    if remaining is Some(kept) {
      parts.push(kept)
    }
  }
  { parts, }
}

///|
/// Gaps within a caller-supplied finite horizon.
pub fn TimeWindows::complement(
  self : TimeWindows,
  horizon : TimeSpan,
) -> TimeWindows {
  let domain : TimeWindows = { parts: [horizon], }
  domain.difference(self)
}

///|
/// Restrict to a horizon, skipping preceding components by binary search.
pub fn TimeWindows::clip(self : TimeWindows, horizon : TimeSpan) -> TimeWindows {
  let mut low = 0
  let mut high = self.parts.length()
  while low < high {
    let mid = low + (high - low) / 2
    if self.parts[mid].before(horizon) {
      low = mid + 1
    } else {
      high = mid
    }
  }
  let parts = []
  for i in low..<self.parts.length() {
    let part = self.parts[i]
    if horizon.before(part) {
      break
    }
    if horizon.intersection(part) is Some(cut) {
      parts.push(cut)
    }
  }
  { parts, }
}

///|
/// Contract each component by the margins needed for a look-back/look-ahead
/// computation. Exact equality keeps a singleton only when both ends are closed.
/// Reject lost offsets rather than silently relaxing a nonzero margin.
pub fn TimeWindows::with_margins(
  self : TimeWindows,
  before : Double,
  after : Double,
) -> TimeWindows raise EphemError {
  if !finite(before) || !finite(after) || before < 0.0 || after < 0.0 {
    raise InvalidTime
  }
  let parts = []
  for part in self.parts {
    let start = part.start_tdb + before
    let end = part.end_tdb - after
    if !finite(start) ||
      !finite(end) ||
      (before > 0.0 && start <= part.start_tdb) ||
      (after > 0.0 && end >= part.end_tdb) {
      raise InvalidTime
    }
    if time_piece(start, end, part.start_closed, part.end_closed)
      is Some(retained) {
      parts.push(retained)
    }
  }
  { parts, }
}

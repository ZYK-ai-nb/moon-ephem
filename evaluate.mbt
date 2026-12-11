///|
/// Scalar Clenshaw evaluation and derivative adapted from jplephem.spk.Segment.
fn Kernel::chebyshev(
  self : Kernel,
  data : Bytes,
  base_word : Int32,
  first : Int32,
  count : Int32,
  x : Double,
  differentiate : Bool,
) -> (Double, Double) raise EphemError {
  let mut b1 = 0.0
  let mut b2 = 0.0
  let mut d1 = 0.0
  let mut d2 = 0.0
  for k = count - 1; k >= 1; k = k - 1 {
    let c = word(data, first + k - base_word, self.big_endian)
    require(finite(c), (first + k - 1) * 8, "non-finite coefficient")
    let b = c + (2.0 * x * b1 - b2)
    if differentiate {
      let d = 2.0 * b1 + (2.0 * x * d1 - d2)
      d2 = d1
      d1 = d
    }
    b2 = b1
    b1 = b
  }
  let c0 = word(data, first - base_word, self.big_endian)
  require(finite(c0), (first - 1) * 8, "non-finite coefficient")
  let value = c0 + (x * b1 - b2)
  let derivative = if differentiate { b1 + x * d1 - d2 } else { 0.0 }
  require(
    finite(value) && finite(derivative),
    (first - 1) * 8,
    "polynomial overflow",
  )
  (value, derivative)
}

///|
/// Geometric position in km and velocity in km/s at TDB seconds past J2000.
pub fn Kernel::segment_state(
  self : Kernel,
  index : Int32,
  tdb : Double,
) -> State raise EphemError {
  let record = self.record_number(index, tdb)
  self.evaluate_record(index, record, tdb, self.data, 0)
}

///|
fn Kernel::record_number(
  self : Kernel,
  index : Int32,
  tdb : Double,
) -> Int32 raise EphemError {
  if !finite(tdb) {
    raise InvalidTime
  }
  require(
    index >= 0 && index < self.segments.length(),
    0,
    "segment index out of range",
  )
  let segment = self.segments[index]
  if tdb < segment.info.start_tdb || tdb > segment.info.end_tdb {
    raise OutOfRange(tdb)
  }
  guard segment.layout is Some(layout) else {
    raise Unsupported("SPK data type \{segment.info.data_type}")
  }
  precise_record_index(layout, TdbInstant::seconds(tdb))
}

///|
/// An absolute epoch can dwarf the record length. Bound the error both by
/// roundoff in the addition and by the interval that this record represents.
fn validate_record_time(
  layout : Layout,
  record : Int32,
  midpoint : Double,
  radius : Double,
  offset : Int32,
) -> Unit raise EphemError {
  require(
    finite(midpoint) && finite(radius) && radius > 0.0,
    offset,
    "invalid record midpoint/radius",
  )
  let elapsed = (record.to_double() + 0.5) * layout.interval
  let expected = layout.initial + elapsed
  let scale = if layout.initial.abs() > elapsed {
    layout.initial.abs()
  } else {
    elapsed
  }
  let allowance = 8.881784197001252e-16 * scale + 1.0e-12 * layout.interval
  let tolerance = if allowance < layout.interval * 0.125 {
    allowance
  } else {
    layout.interval * 0.125
  }
  require(
    finite(expected) &&
    (midpoint - expected).abs() <= tolerance &&
    (2.0 * radius - layout.interval).abs() <= 1.0e-12 * layout.interval,
    offset,
    "record midpoint/radius disagrees with directory",
  )
}

///|
/// Both readers retain global DAF word addresses for diagnostics. The range
/// reader supplies just one record, and skips base_word words before byte zero.
fn Kernel::evaluate_record(
  self : Kernel,
  index : Int32,
  record : Int32,
  tdb : Double,
  data : Bytes,
  base_word : Int32,
) -> State raise EphemError {
  let segment = self.segments[index]
  guard segment.layout is Some(layout) else {
    raise Unsupported("SPK data type \{segment.info.data_type}")
  }
  require(
    record >= 0 && record < layout.record_count,
    0,
    "invalid selected record",
  )
  let first = segment.start + record * layout.record_size
  let midpoint = word(data, first - base_word, self.big_endian)
  let radius = word(data, first + 1 - base_word, self.big_endian)
  validate_record_time(layout, record, midpoint, radius, (first - 1) * 8)
  let x = (tdb - midpoint) / radius
  require(
    finite(x) && x.abs() <= 1.0 + 1.0e-12,
    (first - 1) * 8,
    "time outside selected record",
  )
  let values : Array[Double] = []
  let derivatives : Array[Double] = []
  let components = if segment.info.data_type == 2 { 3 } else { 6 }
  for i in 0..<components {
    let (value, derivative) = self.chebyshev(
      data,
      base_word,
      first + 2 + i * layout.coefficient_count,
      layout.coefficient_count,
      x,
      components == 3,
    )
    values.push(value)
    if components == 3 {
      derivatives.push(derivative / radius)
    }
  }
  let position = { x: values[0], y: values[1], z: values[2], }
  let velocity = if components == 3 {
    { x: derivatives[0], y: derivatives[1], z: derivatives[2], }
  } else {
    { x: values[3], y: values[4], z: values[5], }
  }
  require(
    finite(velocity.x) && finite(velocity.y) && finite(velocity.z),
    (first - 1) * 8,
    "velocity overflow",
  )
  { position, velocity, }
}

///|
fn Kernel::select_segment(
  self : Kernel,
  target : Int32,
  tdb : Double,
) -> Int32? {
  for i = self.segments.length() - 1; i >= 0; i = i - 1 {
    let info = self.segments[i].info
    if info.target == target && tdb >= info.start_tdb && tdb <= info.end_tdb {
      return Some(i)
    }
  }
  None
}

///|
fn Kernel::path(self : Kernel, target : Int32, tdb : Double) -> Path {
  self.path_by(target, fn(body) { self.select_segment(body, tdb) })
}

///|
fn Kernel::path_by(
  self : Kernel,
  target : Int32,
  choose : (Int32) -> Int32?,
) -> Path {
  let nodes = [target]
  let edges : Array[Int32] = []
  let visited : Map[Int32, Bool] = Map([(target, true)])
  let mut body = target
  let mut cycle = None
  let mut limited = false
  while true {
    guard choose(body) is Some(index) else { break }
    if edges.length() >= self.limits.max_chain {
      limited = true
      break
    }
    let info = self.segments[index].info
    if visited.contains(info.center) {
      cycle = Some(info.center)
      break
    }
    visited[info.center] = true
    body = info.center
    edges.push(index)
    nodes.push(body)
  }
  { nodes, edges, cycle, limited, }
}

///|
fn Kernel::accumulate(
  self : Kernel,
  path : Path,
  count : Int32,
  tdb : Double,
  frame : Int32,
  terms? : Array[StateTerm],
) -> State raise EphemError {
  let mut state = zero_state()
  for i in 0..<count {
    let index = path.edges[i]
    if self.segments[index].info.frame != frame {
      raise FrameMismatch(self.segments[index].info.frame)
    }
    let contribution = self.segment_state(index, tdb)
    state = add_state(state, contribution, 1.0)
    if terms is Some(out) {
      let used = self.locate_record(index, TdbInstant::seconds(tdb))
      out.push({ location: used, state: contribution, })
    }
  }
  state
}

///|
/// Highest-priority covering segment wins. No aberration or frame transformation.
pub fn Kernel::state(
  self : Kernel,
  target : Int32,
  observer : Int32,
  tdb : Double,
  frame~ : Int32 = 1,
) -> State raise EphemError {
  if !finite(tdb) {
    raise InvalidTime
  }
  if target == observer {
    return zero_state()
  }
  let (left, i, right, j) = self.common_paths(target, observer, tdb)
  checked_difference(
    self.accumulate(left, i, tdb, frame),
    self.accumulate(right, j, tdb, frame),
  )
}

///|
fn checked_difference(left : State, right : State) -> State raise EphemError {
  let result = add_state(left, right, -1.0)
  require(
    finite(result.position.x) &&
    finite(result.position.y) &&
    finite(result.position.z) &&
    finite(result.velocity.x) &&
    finite(result.velocity.y) &&
    finite(result.velocity.z),
    0,
    "center chain overflow",
  )
  result
}

///|
fn Kernel::common_paths(
  self : Kernel,
  target : Int32,
  observer : Int32,
  tdb : Double,
) -> (Path, Int32, Path, Int32) raise EphemError {
  let target_path = self.path(target, tdb)
  let observer_path = self.path(observer, tdb)
  let (i, j) = required_center(target_path, observer_path)
  (target_path, i, observer_path, j)
}

///|
priv enum PathIntersection {
  Joined(Int32, Int32)
  Ambiguous(Int32)
  Disjoint
}

///|
/// Once two paths meet, they follow the same winning edges. If another
/// shared node is closer to the observer, the paths entered a cycle
/// through different nodes. Choosing one leg by query order would let
/// state(a, b) and state(b, a) violate antisymmetry. A cycle strictly
/// above an unambiguous join still has no bearing on the relative state.
fn intersect_paths(left : Path, right : Path) -> PathIntersection {
  let depth : Map[Int32, Int32] = Map([])
  for j, node in right.nodes {
    depth[node] = j
  }
  let mut first = None
  for i, node in left.nodes {
    guard depth.get(node) is Some(j) else { continue }
    match first {
      None => {
        if j == 0 {
          return Joined(i, j)
        }
        first = Some((i, j))
      }
      Some((a, b)) => if j < b { return Ambiguous(left.nodes[a]) }
    }
  }
  match first {
    Some((a, b)) => Joined(a, b)
    None => Disjoint
  }
}

///|
fn required_center(
  target_path : Path,
  observer_path : Path,
) -> (Int32, Int32) raise EphemError {
  match intersect_paths(target_path, observer_path) {
    Joined(i, j) => return (i, j)
    Ambiguous(node) => raise CenterCycle(node)
    Disjoint => ()
  }
  if target_path.limited || observer_path.limited {
    raise LimitExceeded("center chain depth")
  }
  if target_path.cycle is Some(body) {
    raise CenterCycle(body)
  }
  if observer_path.cycle is Some(body) {
    raise CenterCycle(body)
  }
  raise NoSegment(target_path.nodes[0])
}

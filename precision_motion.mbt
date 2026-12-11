///|
/// A geometric state and the time derivative of its velocity. Components use
/// the requested frame, and units are km, km/s and km/s² respectively.
#derive(Debug, Eq)
pub struct Motion {
  position : Vec3
  velocity : Vec3
  acceleration : Vec3
}

///|
pub fn Motion::state(self : Motion) -> State {
  { position: self.position, velocity: self.velocity, }
}

///|
#derive(Debug, Eq)
pub struct SplitVec3 {
  x_parts : SplitValue
  y_parts : SplitValue
  z_parts : SplitValue
}

///|
/// Position, velocity and acceleration with compensation retained across
/// all center edges. The original kernel coefficients still have only the
/// precision with which they were stored.
#derive(Debug, Eq)
pub struct PreciseMotion {
  position : SplitVec3
  velocity : SplitVec3
  acceleration : SplitVec3
}

///|
/// Value and the first two time derivatives of a stored component. Its units
/// depend on the component; the second derivative of VX is in km/s³.
#derive(Debug, Eq)
pub struct ComponentJet {
  value : SplitValue
  first : SplitValue
  second : SplitValue
}

///|
pub fn SplitVec3::rounded(self : SplitVec3) -> Vec3 {
  { x: self.x_parts.high, y: self.y_parts.high, z: self.z_parts.high, }
}

///|
pub fn PreciseMotion::rounded(self : PreciseMotion) -> Motion {
  {
    position: self.position.rounded(),
    velocity: self.velocity.rounded(),
    acceleration: self.acceleration.rounded(),
  }
}

///|
fn SplitVec3::combine(
  self : SplitVec3,
  other : SplitVec3,
  subtract : Bool,
) -> SplitVec3 {
  if subtract {
    {
      x_parts: self.x_parts.minus(other.x_parts),
      y_parts: self.y_parts.minus(other.y_parts),
      z_parts: self.z_parts.minus(other.z_parts),
    }
  } else {
    {
      x_parts: self.x_parts.plus(other.x_parts),
      y_parts: self.y_parts.plus(other.y_parts),
      z_parts: self.z_parts.plus(other.z_parts),
    }
  }
}

///|
fn SplitVec3::valid(self : SplitVec3) -> Bool {
  self.x_parts.valid() && self.y_parts.valid() && self.z_parts.valid()
}

///|
fn combine_motion(
  a : PreciseMotion,
  b : PreciseMotion,
  subtract : Bool,
) -> PreciseMotion raise EphemError {
  let position = a.position.combine(b.position, subtract)
  let velocity = a.velocity.combine(b.velocity, subtract)
  let acceleration = a.acceleration.combine(b.acceleration, subtract)
  require(
    position.valid() && velocity.valid() && acceleration.valid(),
    0,
    "non-finite geometric motion",
  )
  { position, velocity, acceleration, }
}

///|
fn stationary_motion() -> PreciseMotion {
  let zero = split_scalar(0.0)
  let v : SplitVec3 = { x_parts: zero, y_parts: zero, z_parts: zero, }
  { position: v, velocity: v, acceleration: v, }
}

///|
/// Differentiated Clenshaw recurrence. The x-domain derivatives d and e
/// propagate alongside b. Only the last step uses x instead of 2*x.
/// The original Clenshaw value recurrence follows jplephem (MIT).
fn component_jet(
  coefficients : Array[Double],
  x : SplitValue,
  radius : Double,
  order : Int32,
  byte_offset : Int32,
) -> ComponentJet raise EphemError {
  let zero = split_scalar(0.0)
  let mut b1 = zero
  let mut b2 = zero
  let mut d1 = zero
  let mut d2 = zero
  let mut e1 = zero
  let mut e2 = zero
  let twice_x = x.scaled(2.0)
  for k = coefficients.length() - 1; k >= 1; k = k - 1 {
    let b = split_scalar(coefficients[k]).plus(twice_x.times(b1).minus(b2))
    if order > 1 {
      let e = d1.scaled(4.0).plus(twice_x.times(e1).minus(e2))
      e2 = e1
      e1 = e
    }
    if order > 0 {
      let d = b1.scaled(2.0).plus(twice_x.times(d1).minus(d2))
      d2 = d1
      d1 = d
    }
    b2 = b1
    b1 = b
  }
  let value = split_scalar(coefficients[0]).plus(x.times(b1).minus(b2))
  let first = if order > 0 {
    b1.plus(x.times(d1).minus(d2)).over(radius)
  } else {
    zero
  }
  let second = if order > 1 {
    // Divide twice. Forming radius² first can overflow even for an exactly
    // constant component or a representable nonzero acceleration.
    let curvature = d1.scaled(2.0).plus(x.times(e1).minus(e2))
    curvature.over(radius).over(radius)
  } else {
    zero
  }
  require(
    value.valid() && first.valid() && second.valid(),
    byte_offset,
    "non-finite Chebyshev value or time derivative",
  )
  { value, first, second, }
}

///|
fn CoefficientRecord::jet(
  self : CoefficientRecord,
  component : Int32,
  x : SplitValue,
  order : Int32,
) -> ComponentJet raise EphemError {
  let first = self.metadata.first_word +
    2 +
    component * (self.metadata.directory.degree + 1)
  component_jet(
    self.series[component],
    x,
    self.metadata.radius_seconds,
    order,
    (first - 1) * 8,
  )
}

///|
/// Inspect polynomial derivatives even for type 3 position components.
/// The derivative of its fitted position may differ from its stored velocity.
pub fn CoefficientRecord::component_at(
  self : CoefficientRecord,
  component : SpkComponent,
  epoch : TdbInstant,
) -> ComponentJet raise EphemError {
  let index = component.offset()
  if index >= self.series.length() {
    raise Unsupported("type 2 has no independently encoded velocity")
  }
  self.jet(index, self.normalize(epoch), 2)
}

///|
fn CoefficientRecord::evaluate_motion(
  self : CoefficientRecord,
  x : SplitValue,
) -> PreciseMotion raise EphemError {
  let has_velocity = self.metadata.directory.segment.data_type == 3
  // Type 3 position derivatives play no role in its velocity or acceleration.
  let order = if has_velocity { 0 } else { 2 }
  let px = self.jet(0, x, order)
  let py = self.jet(1, x, order)
  let pz = self.jet(2, x, order)
  let position : SplitVec3 = {
    x_parts: px.value,
    y_parts: py.value,
    z_parts: pz.value,
  }
  if has_velocity {
    let vx = self.jet(3, x, 1)
    let vy = self.jet(4, x, 1)
    let vz = self.jet(5, x, 1)
    {
      position,
      velocity: { x_parts: vx.value, y_parts: vy.value, z_parts: vz.value, },
      acceleration: { x_parts: vx.first, y_parts: vy.first, z_parts: vz.first, },
    }
  } else {
    {
      position,
      velocity: { x_parts: px.first, y_parts: py.first, z_parts: pz.first, },
      acceleration: {
        x_parts: px.second,
        y_parts: py.second,
        z_parts: pz.second,
      },
    }
  }
}

///|
/// Reuse a decoded record for several epochs. The record does not search
/// neighboring segments or automatically move to a different record.
pub fn CoefficientRecord::motion_at(
  self : CoefficientRecord,
  epoch : TdbInstant,
) -> PreciseMotion raise EphemError {
  self.evaluate_motion(self.normalize(epoch))
}

///|
/// Evaluate one segment with high and low parts retained. The selection
/// precedes coefficient loading, so unused records cannot poison a query.
pub fn Kernel::precise_segment_motion(
  self : Kernel,
  index : Int32,
  epoch : TdbInstant,
) -> PreciseMotion raise EphemError {
  let selection = self.locate_record(index, epoch)
  let record = self.decode_record(selection.header)
  record.evaluate_motion(selection.normalized)
}

///|
pub fn Kernel::segment_motion(
  self : Kernel,
  index : Int32,
  epoch : TdbInstant,
) -> Motion raise EphemError {
  self.precise_segment_motion(index, epoch).rounded()
}

///|
fn Kernel::select_instant(
  self : Kernel,
  target : Int32,
  epoch : TdbInstant,
) -> Int32? {
  for i = self.segments.length() - 1; i >= 0; i = i - 1 {
    let info = self.segments[i].info
    if info.target == target && epoch.covered_by(info) {
      return Some(i)
    }
  }
  None
}

///|
fn Kernel::sum_motion(
  self : Kernel,
  path : Path,
  count : Int32,
  epoch : TdbInstant,
  frame : Int32,
) -> PreciseMotion raise EphemError {
  let mut total = stationary_motion()
  for i in 0..<count {
    let index = path.edges[i]
    let actual = self.segments[index].info.frame
    if actual != frame {
      raise FrameMismatch(actual)
    }
    total = combine_motion(
      total,
      self.precise_segment_motion(index, epoch),
      false,
    )
  }
  total
}

///|
/// Join the two selected paths at the nearest common body. The order
/// matches Kernel::state. The expansion is not collapsed at each edge.
pub fn Kernel::precise_motion(
  self : Kernel,
  target : Int32,
  observer : Int32,
  epoch : TdbInstant,
  frame~ : Int32 = 1,
) -> PreciseMotion raise EphemError {
  if target == observer {
    return stationary_motion()
  }
  let choose = fn(body) { self.select_instant(body, epoch) }
  let left = self.path_by(target, choose)
  let right = self.path_by(observer, choose)
  let observers : Map[Int32, Int32] = Map([])
  for i, node in right.nodes {
    observers[node] = i
  }
  for i, node in left.nodes {
    if observers.get(node) is Some(j) {
      let a = self.sum_motion(left, i, epoch, frame)
      let b = self.sum_motion(right, j, epoch, frame)
      return combine_motion(a, b, true)
    }
  }
  if left.limited || right.limited {
    raise LimitExceeded("center chain depth")
  }
  if left.cycle is Some(body) {
    raise CenterCycle(body)
  }
  if right.cycle is Some(body) {
    raise CenterCycle(body)
  }
  raise NoSegment(target)
}

///|
/// Evaluate geometric position, velocity and acceleration at a split epoch.
pub fn Kernel::motion(
  self : Kernel,
  target : Int32,
  observer : Int32,
  epoch : TdbInstant,
  frame~ : Int32 = 1,
) -> Motion raise EphemError {
  self.precise_motion(target, observer, epoch, frame~).rounded()
}

///|
/// Subtract endpoint values in the compensated representation. This preserves
/// a small displacement between large positions. Intermediate coverage is
/// not assumed and the path between the two endpoints is not integrated.
pub fn Kernel::motion_change(
  self : Kernel,
  target : Int32,
  observer : Int32,
  start : TdbInstant,
  stop : TdbInstant,
  frame~ : Int32 = 1,
) -> Motion raise EphemError {
  let before = self.precise_motion(target, observer, start, frame~)
  let after = self.precise_motion(target, observer, stop, frame~)
  combine_motion(after, before, true).rounded()
}

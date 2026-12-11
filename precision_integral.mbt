///|
/// An integral of the fitted trajectory over an increasing interval in one
/// segment. Closed endpoint sampling and integration are reported separately.
/// In particular, a jump at the right endpoint contributes to displacement
/// but has zero measure in the integral.
#derive(Debug, Eq)
pub struct SegmentArc {
  segment_index : Int32
  first_record : Int32
  last_record : Int32
  elapsed_seconds : SplitValue
  mean_position : Vec3
  mean_velocity : Vec3
  integrated_velocity : Vec3
  endpoint_displacement : Vec3
  position_jumps : Vec3
  velocity_jumps : Vec3
  smooth_residual : Vec3
}

///|
/// One-sided limits at an interior record boundary. The actual sample is
/// the right-hand limit. The left polynomial is used only for comparison.
#derive(Debug, Eq)
pub struct RecordJunction {
  epoch : TdbInstant
  left_record : Int32
  right_record : Int32
  left : Motion
  right : Motion
  jump : Motion
}

///|
priv struct ArcPiece {
  start : PreciseMotion
  stop : PreciseMotion
  integral_position : SplitVec3
  integral_velocity : SplitVec3
  displacement : SplitVec3
}

///|
fn SplitVec3::mean(
  self : SplitVec3,
  elapsed : SplitValue,
) -> Vec3 raise EphemError {
  let x = self.x_parts.divide_by(elapsed)
  let y = self.y_parts.divide_by(elapsed)
  let z = self.z_parts.divide_by(elapsed)
  require(x.valid() && y.valid() && z.valid(), 0, "arc average overflow")
  { x: x.high, y: y.high, z: z.high, }
}

///|
fn SplitValue::divide_by(self : SplitValue, divisor : SplitValue) -> SplitValue {
  let q = self.over(divisor.high)
  let remainder = self.minus(q.times(divisor))
  q.plus(remainder.over(divisor.high))
}

///|
/// Calculate the definite integrals of all T_k between two arguments.
/// Computing the basis once per subinterval lets all axes reuse it.
/// T0 integrates to x, T1 to T2/4 up to a constant, and
/// integral T_k = T_(k+1)/(2k+2) - T_(k-1)/(2k-2) for k >= 2.
/// Work with the divided differences D_k = (T_k(b)-T_k(a))/(b-a).
/// D_(k+1) = 2*b*D_k + 2*T_k(a) - D_(k-1) stays well conditioned
/// for short intervals. The original duration supplies the scale even
/// when subtracting normalized endpoint arguments would round to zero.
fn definite_weights(
  degree : Int32,
  a : SplitValue,
  b : SplitValue,
  elapsed : SplitValue,
  radius : Double,
) -> (Array[SplitValue], Array[SplitValue]) raise EphemError {
  let width = elapsed.over(radius)
  if !width.valid() || (elapsed.high != 0.0 && width.high == 0.0) {
    raise InvalidTime
  }
  let integrals : Array[SplitValue] = Array(capacity=degree + 1)
  let changes : Array[SplitValue] = Array(capacity=degree + 1)
  integrals.push(elapsed)
  changes.push(split_scalar(0.0))
  let mut prev_a = split_scalar(1.0)
  let mut now_a = a
  let mut prev_d = split_scalar(0.0)
  let mut now_d = split_scalar(1.0)
  let twice_a = a.scaled(2.0)
  let twice_b = b.scaled(2.0)
  for k in 1..<(degree + 1) {
    let next_a = twice_a.times(now_a).minus(prev_a)
    let next_d = twice_b.times(now_d).plus(now_a.scaled(2.0)).minus(prev_d)
    let high = next_d.over(2.0 * (k + 1).to_double())
    let average = if k == 1 {
      high
    } else {
      high.minus(prev_d.over(2.0 * (k - 1).to_double()))
    }
    integrals.push(average.times(elapsed))
    changes.push(now_d.times(width))
    prev_a = now_a
    prev_d = now_d
    now_a = next_a
    now_d = next_d
  }
  (integrals, changes)
}

///|
fn weighted_sum(
  series : Array[Double],
  weights : Array[SplitValue],
  offset : Int32,
) -> SplitValue raise EphemError {
  let mut result = split_scalar(0.0)
  for i, coefficient in series {
    result = result.plus(weights[i].scaled(coefficient))
  }
  require(result.valid(), offset, "non-finite definite integral")
  result
}

///|
/// Integrate one stored series over two instants in this record. Units are
/// km·s for positions and km for velocity. Swapping the endpoints reverses
/// the sign. Both instants must select the same record.
pub fn CoefficientRecord::integrate(
  self : CoefficientRecord,
  component : SpkComponent,
  start : TdbInstant,
  stop : TdbInstant,
) -> SplitValue raise EphemError {
  let index = component.offset()
  if index >= self.series.length() {
    raise Unsupported("type 2 has no independently encoded velocity")
  }
  let (weights, _) = definite_weights(
    self.metadata.directory.degree,
    self.normalize(start),
    self.normalize(stop),
    stop.since(start),
    self.metadata.radius_seconds,
  )
  let address = self.metadata.first_word +
    2 +
    index * (self.metadata.directory.degree + 1)
  weighted_sum(self.series[index], weights, (address - 1) * 8)
}

///|
fn CoefficientRecord::integrate_vector(
  self : CoefficientRecord,
  first : Int32,
  weights : Array[SplitValue],
) -> SplitVec3 raise EphemError {
  let stride = self.metadata.directory.degree + 1
  let offset = (self.metadata.first_word + 1 + first * stride) * 8
  let x_parts = weighted_sum(self.series[first], weights, offset)
  let y_parts = weighted_sum(
    self.series[first + 1],
    weights,
    offset + 8 * stride,
  )
  let z_parts = weighted_sum(
    self.series[first + 2],
    weights,
    offset + 16 * stride,
  )
  { x_parts, y_parts, z_parts, }
}

///|
fn CoefficientRecord::integrate_piece(
  self : CoefficientRecord,
  start : TdbInstant,
  stop : TdbInstant,
) -> ArcPiece raise EphemError {
  let a = self.metadata.argument(start)
  let b = self.metadata.argument(stop)
  let before = self.evaluate_motion(a)
  let after = self.evaluate_motion(b)
  let (weights, changes) = definite_weights(
    self.metadata.directory.degree,
    a,
    b,
    stop.since(start),
    self.metadata.radius_seconds,
  )
  let integral_position = self.integrate_vector(0, weights)
  let displacement = self.integrate_vector(0, changes)
  let integral_velocity = if self.metadata.directory.segment.data_type == 3 {
    self.integrate_vector(3, weights)
  } else {
    displacement
  }
  {
    start: before,
    stop: after,
    integral_position,
    integral_velocity,
    displacement,
  }
}

///|
/// Evaluate both polynomial limits on a shared internal boundary. An
/// uncovered left side, including an exactly clipped start, is rejected.
/// The first and last outer edges do not form a junction.
pub fn Kernel::record_junction(
  self : Kernel,
  segment : Int32,
  right_record : Int32,
) -> RecordJunction raise EphemError {
  let dir = self.record_directory(segment)
  require(
    right_record > 0 && right_record < dir.record_count,
    (dir.first_word - 1) * 8,
    "junction needs two neighboring records",
  )
  let epoch = dir.boundary(right_record)
  if !epoch.covered_by(dir.segment) ||
    epoch.value.ordered(split_scalar(dir.segment.start_tdb)) <= 0 {
    raise OutOfRange(epoch.value.high)
  }
  let left_record = right_record - 1
  let before = self.read_record(segment, left_record)
  let after = self.read_record(segment, right_record)
  let left = before.evaluate_motion(before.metadata.argument(epoch))
  let right = after.motion_at(epoch)
  {
    epoch,
    left_record,
    right_record,
    left: left.rounded(),
    right: right.rounded(),
    jump: combine_motion(right, left, true).rounded(),
  }
}

///|
/// Integrate the position and velocity fits over a single segment. The
/// specified segment is used even if another descriptor shadows it.
/// A caller-controlled budget bounds the number of decoded records.
/// Whole arcs require strictly increasing times to define their averages.
pub fn Kernel::segment_arc(
  self : Kernel,
  segment : Int32,
  start : TdbInstant,
  stop : TdbInstant,
  max_records~ : Int32 = 4096,
) -> SegmentArc raise EphemError {
  if start.compare_to(stop) >= 0 {
    raise InvalidTime
  }
  let elapsed_seconds = stop.since(start)
  if elapsed_seconds.high < 2.2250738585072014e-308 {
    raise InvalidTime
  }
  let head = self.locate_record(segment, start).header
  let tail = self.locate_record(segment, stop).header
  let first_record = head.record_index
  let last_record = tail.record_index
  if max_records < 1 || last_record - first_record >= max_records {
    raise LimitExceeded("arc record count")
  }
  let zero = stationary_motion()
  let mut integral_p = zero.position
  let mut integral_v = zero.velocity
  let mut jumps_p = zero.position
  let mut jumps_v = zero.velocity
  let mut smooth_change = zero.position
  let mut previous = zero
  let mut left = start
  for i in first_record..<(last_record + 1) {
    let right = if i == last_record {
      stop
    } else {
      head.directory.boundary(i + 1)
    }
    let record = self.read_record(segment, i)
    let piece = record.integrate_piece(left, right)
    smooth_change = smooth_change.combine(piece.displacement, false)
    if i != first_record {
      let delta_p = piece.start.position.combine(previous.position, true)
      let delta_v = piece.start.velocity.combine(previous.velocity, true)
      jumps_p = jumps_p.combine(delta_p, false)
      jumps_v = jumps_v.combine(delta_v, false)
    }
    integral_p = integral_p.combine(piece.integral_position, false)
    integral_v = integral_v.combine(piece.integral_velocity, false)
    previous = piece.stop
    left = right
  }
  let displacement = smooth_change.combine(jumps_p, false)
  let residual = smooth_change.combine(integral_v, true)
  require(
    displacement.valid() &&
    residual.valid() &&
    jumps_p.valid() &&
    jumps_v.valid(),
    (head.first_word - 1) * 8,
    "arc accumulation overflow",
  )
  {
    segment_index: segment,
    first_record,
    last_record,
    elapsed_seconds,
    mean_position: integral_p.mean(elapsed_seconds),
    mean_velocity: integral_v.mean(elapsed_seconds),
    integrated_velocity: integral_v.rounded(),
    endpoint_displacement: displacement.rounded(),
    position_jumps: jumps_p.rounded(),
    velocity_jumps: jumps_v.rounded(),
    smooth_residual: residual.rounded(),
  }
}

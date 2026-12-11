///|
/// High and low parts of a normalized number. The represented value is their
/// sum. Keep the two fields separate until the final conversion to Double.
#derive(Debug, Eq)
pub struct SplitValue {
  high : Double
  low : Double
}

///|
fn split_scalar(value : Double) -> SplitValue {
  { high: value, low: 0.0, }
}

///|
/// Knuth's TwoSum, valid even when the second term has larger magnitude.
fn split_sum(a : Double, b : Double) -> SplitValue {
  let high = a + b
  let virtual_b = high - a
  let low = a - (high - virtual_b) + (b - virtual_b)
  { high, low, }
}

///|
/// Round the significand to 26 leading bits for Dekker's product. Direct bit
/// splitting avoids multiplying a large epoch by the conventional splitter.
/// If upward rounding would reach infinity, subtractive splitting still
/// leaves a finite high part.
fn leading_part(value : Double) -> Double {
  let bits = value.reinterpret_as_uint64()
  let top = bits & 0xfffffffff8000000UL
  if (bits & 0x4000000UL) == 0UL {
    return top.reinterpret_as_double()
  }
  let rounded = (top + 0x8000000UL).reinterpret_as_double()
  if finite(rounded) {
    rounded
  } else {
    top.reinterpret_as_double()
  }
}

///|
fn split_product(a : Double, b : Double) -> SplitValue {
  let high = a * b
  if high == 0.0 || !finite(high) {
    return split_scalar(high)
  }
  // Scale a very large product before multiplying the rounded leading parts,
  // either of which can be slightly larger than its unsplit operand.
  let large = high.abs() > 1.0e300
  let left = if large { a * 0.00390625 } else { a }
  let product = if large { high * 0.00390625 } else { high }
  let a1 = leading_part(left)
  let a2 = left - a1
  let b1 = leading_part(b)
  let b2 = b - b1
  let tail = a1 * b1 - product + a2 * b1 + a1 * b2 + a2 * b2
  { high, low: if large { tail * 256.0 } else { tail }, }
}

///|
fn SplitValue::valid(self : SplitValue) -> Bool {
  finite(self.high) && finite(self.low)
}

///|
fn SplitValue::plus(self : SplitValue, other : SplitValue) -> SplitValue {
  let heads = split_sum(self.high, other.high)
  let tails = split_sum(self.low, other.low)
  let mid = split_sum(heads.high, heads.low + tails.high)
  split_sum(mid.high, mid.low + tails.low)
}

///|
fn SplitValue::minus(self : SplitValue, other : SplitValue) -> SplitValue {
  self.plus({ high: -other.high, low: -other.low, })
}

///|
fn SplitValue::scaled(self : SplitValue, factor : Double) -> SplitValue {
  let base = split_product(self.high, factor)
  split_sum(base.high, base.low + self.low * factor)
}

///|
fn SplitValue::times(self : SplitValue, other : SplitValue) -> SplitValue {
  let base = split_product(self.high, other.high)
  let cross = self.high * other.low + self.low * other.high
  let p = split_sum(base.high, base.low + cross)
  split_sum(p.high, p.low + self.low * other.low)
}

///|
/// One quotient refinement recovers the residual of the first division.
fn SplitValue::over(self : SplitValue, denominator : Double) -> SplitValue {
  let q = self.high / denominator
  let r = self.minus(split_product(q, denominator))
  let p = split_sum(q, r.high / denominator)
  let tail = self.minus(p.scaled(denominator))
  split_sum(p.high, p.low + tail.high / denominator)
}

///|
fn SplitValue::ordered(self : SplitValue, other : SplitValue) -> Int32 {
  if self.high < other.high {
    -1
  } else if self.high > other.high {
    1
  } else if self.low < other.low {
    -1
  } else if self.low > other.low {
    1
  } else {
    0
  }
}

///|
/// A TDB epoch in seconds relative to J2000. The constructor rejects NaNs,
/// infinities and overflowing sums; arithmetic keeps a low component.
#derive(Debug, Eq)
struct TdbInstant {
  value : SplitValue
}

///|
fn checked_instant(value : SplitValue) -> TdbInstant raise EphemError {
  if !value.valid() {
    raise InvalidTime
  }
  { value, }
}

///|
/// Supply the residual separately, before rounding to a single epoch.
pub fn TdbInstant::seconds(
  seconds : Double,
  residual~ : Double = 0.0,
) -> TdbInstant raise EphemError {
  checked_instant(split_sum(seconds, residual))
}

///|
/// A two-part Julian date in TDB. No change of time scale is performed.
/// The two arguments need not be split at a day boundary.
pub fn TdbInstant::julian_date(
  day : Double,
  fraction~ : Double = 0.0,
) -> TdbInstant raise EphemError {
  let days = split_sum(day, fraction).minus(split_scalar(2451545.0))
  checked_instant(days.scaled(86400.0))
}

///|
/// Return both components of TDB seconds since J2000.
pub fn TdbInstant::parts(self : TdbInstant) -> SplitValue {
  self.value
}

///|
/// Return a two-part Julian date in TDB. The low part is the signed
/// correction to the nearest representable Julian date.
pub fn TdbInstant::julian_parts(
  self : TdbInstant,
) -> SplitValue raise EphemError {
  let jd = self.value.over(86400.0).plus(split_scalar(2451545.0))
  if !jd.valid() {
    raise InvalidTime
  }
  jd
}

///|
pub fn TdbInstant::shift(
  self : TdbInstant,
  delta_seconds : Double,
  residual~ : Double = 0.0,
) -> TdbInstant raise EphemError {
  checked_instant(self.value.plus(split_sum(delta_seconds, residual)))
}

///|
/// Subtract two nearby instants before rounding to a scalar duration.
pub fn TdbInstant::since(
  self : TdbInstant,
  earlier : TdbInstant,
) -> SplitValue raise EphemError {
  let elapsed = self.value.minus(earlier.value)
  if !elapsed.valid() {
    raise InvalidTime
  }
  elapsed
}

///|
/// Negative, zero, or positive according to chronological order.
pub fn TdbInstant::compare_to(self : TdbInstant, other : TdbInstant) -> Int32 {
  self.value.ordered(other.value)
}

///|
fn TdbInstant::covered_by(self : TdbInstant, info : SegmentInfo) -> Bool {
  self.value.ordered(split_scalar(info.start_tdb)) >= 0 &&
  self.value.ordered(split_scalar(info.end_tdb)) <= 0
}

///|
/// Search the integer record grid. A floor of a rounded quotient can select
/// the record on the wrong side of a boundary, even with a scalar input.
/// The descriptor check precedes this helper, including the final endpoint.
fn precise_record_index(
  layout : Layout,
  epoch : TdbInstant,
) -> Int32 raise EphemError {
  require(layout.record_count > 0, 0, "empty record directory")
  let initial = split_scalar(layout.initial)
  let mut left = 0
  let mut right = layout.record_count
  while right - left > 1 {
    let index = left + (right - left) / 2
    let boundary = initial.plus(
      split_product(layout.interval, index.to_double()),
    )
    require(boundary.valid(), 0, "non-finite record boundary")
    if epoch.value.ordered(boundary) < 0 {
      right = index
    } else {
      left = index
    }
  }
  left
}

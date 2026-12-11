///|
/// A reusable expansion for a subinterval of a single SPK record. Its
/// independent argument is -1 at the requested start and +1 at the stop.
/// The internal series never aliases the record or a caller's array.
struct ComponentFit {
  info : FitInfo
  terms : Array[SplitValue]
}

///|
#derive(Debug, Eq)
pub struct FitInfo {
  record : RecordHeader
  component : SpkComponent
  derivative_order : Int32
  start : TdbInstant
  stop : TdbInstant
  degree : Int32
}

///|
/// Differentiate a Chebyshev expansion in its own basis. If p has degree
/// n, q[k-1] = q[k+1] + 2*k*p[k], with q[0] then halved. One division by
/// the original record radius converts d/dx to d/d(TDB seconds).
fn time_derivative_terms(
  series : Array[SplitValue],
  radius : Double,
) -> Array[SplitValue] {
  let zero = split_scalar(0.0)
  if series.length() <= 1 {
    return [zero]
  }
  let degree = series.length() - 1
  let result = Array::make(degree, zero)
  for k = degree; k >= 1; k = k - 1 {
    let base = if k + 1 < degree { result[k + 1] } else { zero }
    result[k - 1] = base.plus(series[k].scaled(2.0 * k.to_double()))
  }
  result[0] = result[0].scaled(0.5)
  for i in 0..<degree {
    result[i] = result[i].over(radius)
  }
  result
}

///|
/// Add (offset + scale*z) * p(z) to a larger expansion. Multiplication by
/// z shifts a basis term equally to its two neighbors, except for T0.
fn accumulate_affine(
  into : Array[SplitValue],
  series : Array[SplitValue],
  offset : SplitValue,
  scale : SplitValue,
) -> Unit {
  for i, coefficient in series {
    into[i] = into[i].plus(offset.times(coefficient))
    let slope = scale.times(coefficient)
    if i == 0 {
      into[1] = into[1].plus(slope)
    } else {
      let half = slope.scaled(0.5)
      into[i - 1] = into[i - 1].plus(half)
      into[i + 1] = into[i + 1].plus(half)
    }
  }
}

///|
/// Clenshaw on polynomial coefficients rather than scalar samples.
/// The substitution is analytic. No equally spaced sampling, interpolation
/// or coefficient truncation is involved.
fn restrict_terms(
  series : Array[SplitValue],
  start_x : SplitValue,
  stop_x : SplitValue,
) -> Array[SplitValue] {
  if series.length() == 1 {
    return series
  }
  let offset = start_x.plus(stop_x).scaled(0.5)
  let scale = stop_x.minus(start_x).scaled(0.5)
  let twice_offset = offset.scaled(2.0)
  let twice_scale = scale.scaled(2.0)
  let zero = split_scalar(0.0)
  let mut previous : Array[SplitValue] = []
  let mut current = [series[series.length() - 1]]
  for k = series.length() - 2; k >= 0; k = k - 1 {
    let next = Array::make(current.length() + 1, zero)
    next[0] = series[k]
    for i, coefficient in previous {
      next[i] = next[i].minus(coefficient)
    }
    if k == 0 {
      accumulate_affine(next, current, offset, scale)
    } else {
      accumulate_affine(next, current, twice_offset, twice_scale)
    }
    previous = current
    current = next
  }
  current
}

///|
/// Export one stored component or its time derivative on an increasing
/// subinterval of this record. Type 3 velocity channels are distinct from
/// derivatives of X/Y/Z. A degree limit bounds quadratic conversion work.
pub fn CoefficientRecord::fit(
  self : CoefficientRecord,
  component : SpkComponent,
  start : TdbInstant,
  stop : TdbInstant,
  derivative~ : Int32 = 0,
  max_degree~ : Int32 = 256,
) -> ComponentFit raise EphemError {
  if start.compare_to(stop) >= 0 {
    raise InvalidTime
  }
  if derivative < 0 || derivative > 2 {
    raise Unsupported("fit derivative order must be 0, 1 or 2")
  }
  let index = component.offset()
  if index >= self.series.length() {
    raise Unsupported("type 2 has no independently encoded velocity")
  }
  if self.metadata.directory.degree > max_degree {
    raise LimitExceeded("subinterval conversion degree")
  }
  let a = self.normalize(start)
  let b = self.normalize(stop)
  if a.ordered(b) >= 0 {
    raise InvalidTime
  }
  let mut series = self.series[index].map(split_scalar)
  for _ in 0..<derivative {
    series = time_derivative_terms(series, self.metadata.radius_seconds)
  }
  let terms = restrict_terms(series, a, b)
  for term in terms {
    require(
      term.valid(),
      (self.metadata.first_word - 1) * 8,
      "subinterval coefficient overflow",
    )
  }
  {
    info: {
      record: self.metadata,
      component,
      derivative_order: derivative,
      start,
      stop,
      degree: terms.length() - 1,
    },
    terms,
  }
}

///|
pub fn ComponentFit::metadata(self : ComponentFit) -> FitInfo {
  self.info
}

///|
/// A copy of the restricted series from T0 through the highest degree.
pub fn ComponentFit::coefficients(self : ComponentFit) -> Array[SplitValue] {
  self.terms.copy()
}

///|
fn ComponentFit::argument(
  self : ComponentFit,
  epoch : TdbInstant,
) -> SplitValue raise EphemError {
  if epoch.compare_to(self.info.start) < 0 ||
    epoch.compare_to(self.info.stop) > 0 {
    raise OutOfRange(epoch.value.high)
  }
  let duration = self.info.stop.since(self.info.start)
  let from_start = epoch.since(self.info.start)
  let until_stop = self.info.stop.since(epoch)
  let x = from_start.minus(until_stop).divide_by(duration)
  if !x.valid() {
    raise InvalidTime
  }
  x
}

///|
/// Evaluate the restricted polynomial, retaining the low part of its
/// coefficients and of the transformed time.
pub fn ComponentFit::at(
  self : ComponentFit,
  epoch : TdbInstant,
) -> SplitValue raise EphemError {
  let x = self.argument(epoch)
  let twice_x = x.scaled(2.0)
  let mut b1 = split_scalar(0.0)
  let mut b2 = b1
  for k = self.terms.length() - 1; k >= 1; k = k - 1 {
    let b = self.terms[k].plus(twice_x.times(b1).minus(b2))
    b2 = b1
    b1 = b
  }
  let y = self.terms[0].plus(x.times(b1).minus(b2))
  require(
    y.valid(),
    (self.info.record.first_word - 1) * 8,
    "subinterval evaluation overflow",
  )
  y
}

///|
/// The exact-in-basis uniform time average. The odd terms integrate to
/// zero and each even term T_k contributes 1/(1-k*k) times its coefficient.
pub fn ComponentFit::mean(self : ComponentFit) -> SplitValue raise EphemError {
  let mut result = self.terms[0]
  for k = 2; k < self.terms.length(); k = k + 2 {
    let kd = k.to_double()
    result = result.plus(self.terms[k].over(1.0 - kd * kd))
  }
  require(
    result.valid(),
    (self.info.record.first_word - 1) * 8,
    "subinterval mean overflow",
  )
  result
}

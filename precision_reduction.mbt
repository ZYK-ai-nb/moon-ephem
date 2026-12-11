///|
/// A smaller polynomial and a bound on the contribution of its omitted
/// terms. Units are those of the fitted component or its selected derivative.
pub struct ReducedFit {
  fit : ComponentFit
  original_degree : Int32
  omitted_bound : Double
}

///|
/// Sum nonnegative quantities with outward rounding. The next representable
/// value above a rounded sum bounds the exact sum in round-to-nearest mode.
/// Preserve exact zeros so a lossless reduction can drop zero tails.
fn upward_nonnegative_sum(a : Double, b : Double) -> Double {
  if a == 0.0 {
    return b
  }
  if b == 0.0 {
    return a
  }
  let sum = a + b
  if !finite(sum) {
    return sum
  }
  (sum.reinterpret_as_uint64() + 1UL).reinterpret_as_double()
}

///|
/// On [-1,1] each |T_k| <= 1. Each omitted term therefore contributes at
/// most |c_k.high| + |c_k.low| to the change in the represented polynomial.
/// Count terms from the highest degree down to keep the reduction bound
/// reproducible across tolerance-based and degree-based calls.
fn add_omission(bound : Double, coefficient : SplitValue) -> Double {
  let magnitude = upward_nonnegative_sum(
    coefficient.high.abs(),
    coefficient.low.abs(),
  )
  upward_nonnegative_sum(bound, magnitude)
}

///|
/// Compute the uniform truncation bound before choosing an output degree.
/// The bound excludes kernel-model error and arithmetic evaluation error.
pub fn ComponentFit::omission_bound(
  self : ComponentFit,
  degree : Int32,
) -> Double raise EphemError {
  require(
    degree >= 0 && degree <= self.info.degree,
    (self.info.record.first_word - 1) * 8,
    "requested degree outside subinterval fit",
  )
  let mut bound = 0.0
  for i = self.info.degree; i > degree; i = i - 1 {
    bound = add_omission(bound, self.terms[i])
  }
  require(
    finite(bound),
    (self.info.record.first_word - 1) * 8,
    "coefficient tail bound overflow",
  )
  bound
}

///|
/// Retain a prefix of the series within an absolute error budget. If no
/// nonzero term fits, the original polynomial is returned. The constant
/// is always retained. Repeated reductions have separate local bounds.
pub fn ComponentFit::reduce(
  self : ComponentFit,
  tolerance : Double,
) -> ReducedFit raise EphemError {
  require(
    finite(tolerance) && tolerance >= 0.0,
    (self.info.record.first_word - 1) * 8,
    "expected a finite nonnegative absolute tolerance",
  )
  let original_degree = self.info.degree
  let mut degree = original_degree
  let mut omitted_bound = 0.0
  while degree > 0 {
    let candidate = add_omission(omitted_bound, self.terms[degree])
    if candidate > tolerance {
      break
    }
    omitted_bound = candidate
    degree = degree - 1
  }
  let fit = if degree == original_degree {
    self
  } else {
    let terms = Array::makei(degree + 1, fn(i) { self.terms[i] })
    let info = { ..self.info, degree, }
    ComponentFit::{ info, terms, }
  }
  { fit, original_degree, omitted_bound, }
}

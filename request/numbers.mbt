///|
/// Fields in a parsed document are only accepted by their named operation.
/// This keeps a misplaced observer or an unexpected frame from being ignored.
fn allow(
  fields : Map[String, Json],
  names : Array[String],
) -> Unit raise @ephem.EphemError {
  for key, _ in fields {
    if !names.contains(key) {
      raise @ephem.Malformed(0, "unexpected field: " + key)
    }
  }
}

///|
fn field(
  fields : Map[String, Json],
  key : String,
) -> Json raise @ephem.EphemError {
  guard fields.get(key) is Some(value) else {
    raise @ephem.Malformed(0, "missing field: " + key)
  }
  value
}

///|
fn text(
  fields : Map[String, Json],
  key : String,
) -> String raise @ephem.EphemError {
  guard field(fields, key) is String(value) else {
    raise @ephem.Malformed(0, "expected text: " + key)
  }
  value
}

///|
/// Decimal identity is checked on the source spelling. Given a validated JSON
/// mantissa, its last non-zero digit must fall at or before the units place.
/// The magnitude is then assembled from at most ten digits in signed Int64.
fn decimal_id(raw : String) -> Int32? {
  let n = raw.length()
  if n == 0 || n > 4096 {
    return None
  }
  let negative = raw[0] == 45
  let mut i = if negative { 1 } else { 0 }
  let mut fraction = false
  let mut places = 0
  let mut digits = 0
  let mut last = 0
  let mut prefix = 0L
  while i < n {
    let ch = raw[i].to_int()
    if ch == 101 || ch == 69 {
      break
    }
    if ch == 46 {
      fraction = true
    } else {
      if fraction {
        places += 1
      }
      let d = ch - 48
      if d != 0 || digits != 0 {
        digits += 1
        if d != 0 {
          last = digits
        }
        if digits <= 10 {
          prefix = 10L * prefix + d.to_int64()
        }
      }
    }
    i += 1
  }
  if digits == 0 {
    return Some(0)
  }
  let mut power = 0
  if i < n {
    i += 1
    let minus = i < n && raw[i] == 45
    if minus || (i < n && raw[i] == 43) {
      i += 1
    }
    while i < n {
      power = power * 10 + raw[i].to_int() - 48
      if power > n + 10 {
        return None
      }
      i += 1
    }
    if minus {
      power = -power
    }
  }
  let whole = digits - places + power
  if whole < last || whole > 10 {
    return None
  }
  let stored = if digits > 10 { 10 } else { digits }
  for j = stored; j > whole; j = j - 1 {
    prefix = prefix / 10L
  }
  for j = stored; j < whole; j = j + 1 {
    prefix *= 10L
  }
  let signed = if negative { -prefix } else { prefix }
  if signed < -2147483648L || signed > 2147483647L {
    None
  } else {
    Some(signed.to_int())
  }
}

///|
fn integer(
  fields : Map[String, Json],
  key : String,
) -> Int32 raise @ephem.EphemError {
  guard field(fields, key) is Number(_, repr=Some(raw)) &&
    decimal_id(raw) is Some(value) else {
    raise @ephem.Malformed(0, "expected exact Int32: " + key)
  }
  value
}

///|
/// JSON syntax has already been checked. Only the significand determines
/// whether a zero Double is exact or the result of decimal underflow.
fn zero_significand(raw : String) -> Bool {
  for ch in raw {
    match ch {
      'e' | 'E' => break
      '-' | '.' | '0' => continue
      _ => return false
    }
  }
  true
}

///|
fn real(value : Json, key : String) -> Double raise @ephem.EphemError {
  guard value is Number(x, repr=Some(raw)) &&
    !x.is_nan() &&
    !x.is_inf() &&
    (x != 0.0 || zero_significand(raw)) else {
    if key == "tdb" {
      raise @ephem.InvalidTime
    }
    raise @ephem.Malformed(0, "expected finite representable number: " + key)
  }
  x
}

///|
fn number(
  fields : Map[String, Json],
  key : String,
) -> Double raise @ephem.EphemError {
  real(field(fields, key), key)
}

///|
fn frame(fields : Map[String, Json]) -> Int32 raise @ephem.EphemError {
  if fields.contains("frame") {
    integer(fields, "frame")
  } else {
    1
  }
}

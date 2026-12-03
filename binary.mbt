///|
fn require(
  condition : Bool,
  offset : Int32,
  message : String,
) -> Unit raise EphemError {
  if !condition {
    raise Malformed(offset, message)
  }
}

///|
fn available(
  data : Bytes,
  offset : Int32,
  count : Int32,
) -> Unit raise EphemError {
  require(
    offset >= 0 &&
    count >= 0 &&
    count <= data.length() &&
    offset <= data.length() - count,
    offset,
    "truncated input",
  )
}

///|
fn i32(data : Bytes, offset : Int32, big : Bool) -> Int32 raise EphemError {
  available(data, offset, 4)
  let mut value : UInt32 = 0U
  for i in 0..<4 {
    let index = if big { offset + i } else { offset + 3 - i }
    value = (value << 8) | data[index].to_uint()
  }
  value.reinterpret_as_int()
}

///|
fn f64(data : Bytes, offset : Int32, big : Bool) -> Double raise EphemError {
  available(data, offset, 8)
  let mut value : UInt64 = 0UL
  for i in 0..<8 {
    let index = if big { offset + i } else { offset + 7 - i }
    value = (value << 8) | data[index].to_uint64()
  }
  value.reinterpret_as_double()
}

///|
fn ascii(
  data : Bytes,
  offset : Int32,
  count : Int32,
) -> String raise EphemError {
  available(data, offset, count)
  let out = StringBuilder()
  let mut length = count
  while length > 0 && data[offset + length - 1] == b' ' {
    length = length - 1
  }
  for i in 0..<length {
    let c = data[offset + i].to_int()
    require(c >= 32 && c <= 126, offset + i, "expected printable ASCII")
    out.write_char(c.unsafe_to_char())
  }
  out.to_string()
}

///|
fn word(data : Bytes, address : Int32, big : Bool) -> Double raise EphemError {
  require(
    address >= 1 && address <= data.length() / 8,
    0,
    "DAF word address outside input",
  )
  f64(data, (address - 1) * 8, big)
}

///|
fn bounded_integer(
  value : Double,
  max : Int32,
  offset : Int32,
) -> Int32 raise EphemError {
  require(
    finite(value) && value >= 0.0 && value <= max.to_double(),
    offset,
    "integer or pointer outside permitted range",
  )
  let integer = value.to_int()
  require(integer.to_double() == value, offset, "non-integer pointer or count")
  integer
}

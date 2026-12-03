///|
fn near(a : Double, b : Double) -> Unit raise {
  guard (a - b).abs() <= 1.0e-10 + 2.0e-12 * b.abs() else {
    fail("state differs: \{a} versus \{b}")
  }
}

///|
test "CSPICE states and raw jplephem polynomials in both byte orders" {
  for data in [@fixture.little(), @fixture.big()] {
    let kernel = Kernel::parse(data)
    assert_eq(kernel.segments().length(), 39)
    for (segment, target, observer, frame, tdb, expected) in @fixture.samples() {
      let state = if segment >= 0 {
        kernel.segment_state(segment, tdb)
      } else {
        kernel.state(target, observer, tdb, frame~)
      }
      let actual = [
        state.position.x,
        state.position.y,
        state.position.z,
        state.velocity.x,
        state.velocity.y,
        state.velocity.z,
      ]
      for i in 0..<6 {
        near(actual[i], expected[i])
      }
    }
  }
}

///|
test "segment metadata is isolated from caller array mutation" {
  let kernel = Kernel::parse(@fixture.little())
  let metadata = kernel.segments()
  metadata.clear()
  assert_eq(kernel.segments().length(), 39)
  assert_eq(kernel.segments()[2].target, 399)
}

///|
test "last covering segment wins including overlap endpoints" {
  let kernel = Kernel::parse(@fixture.little())
  for t in [-10.0, 0.0, 10.0] {
    assert_eq(kernel.state(499, 0, t), kernel.segment_state(4, t))
  }
  for t in [-30.0, -11.0, 11.0, 30.0] {
    assert_eq(kernel.state(499, 0, t), kernel.segment_state(3, t))
  }
}

///|
test "strict coverage prevents extrapolation" {
  let kernel = Kernel::parse(@fixture.little())
  for t in [-30.0001, 30.0001] {
    let caught = try {
      ignore(kernel.segment_state(0, t))
      false
    } catch {
      OutOfRange(_) => true
      _ => false
    }
    assert_true(caught)
  }
}

///|
test "no covering segment and unknown bodies are explicit" {
  let kernel = Kernel::parse(@fixture.little())
  for (body, t) in [(10, 31.0), (999999, 0.0)] {
    let caught = try {
      ignore(kernel.state(body, 0, t))
      false
    } catch {
      NoSegment(_) => true
      _ => false
    }
    assert_true(caught)
  }
}

///|
test "same body is zero and inverse state changes sign" {
  let kernel = Kernel::parse(@fixture.little())
  assert_eq(kernel.state(999999, 999999, 0.0), zero_state())
  let a = kernel.state(10, 0, 0.0)
  let b = kernel.state(0, 10, 0.0)
  near(a.position.x, -b.position.x)
  near(a.velocity.z, -b.velocity.z)
}

///|
test "frame mismatch is not silently transformed" {
  let kernel = Kernel::parse(@fixture.little())
  let caught = try {
    ignore(kernel.state(800, 0, 0.0))
    false
  } catch {
    FrameMismatch(17) => true
    _ => false
  }
  assert_true(caught)
  assert_eq(kernel.state(800, 0, 0.0, frame=17), kernel.segment_state(5, 0.0))
}

///|
test "unused ancestors do not require unrelated frame transformations" {
  let kernel = Kernel::parse(@fixture.little())
  assert_eq(kernel.state(801, 800, 0.0), kernel.segment_state(6, 0.0))
}

///|
test "unsupported higher priority type cannot fall back to older data" {
  let kernel = Kernel::parse(@fixture.little())
  let caught = try {
    ignore(kernel.state(700, 0, 0.0))
    false
  } catch {
    Unsupported(_) => true
    _ => false
  }
  assert_true(caught)
}

///|
test "center cycle is bounded and rejected when disconnected" {
  let kernel = Kernel::parse(@fixture.little())
  let caught = try {
    ignore(kernel.state(901, 0, 0.0))
    false
  } catch {
    CenterCycle(_) => true
    _ => false
  }
  assert_true(caught)
}

///|
fn small_limits(
  chain~ : Int32 = 128,
  bytes~ : Int32 = 268435456,
  degree~ : Int32 = 256,
) -> Limits {
  {
    max_chain: chain,
    max_bytes: bytes,
    max_degree: degree,
    max_records: 1000000,
    max_segments: 4096,
  }
}

///|
test "center chain limit still permits a nearer common ancestor" {
  let kernel = Kernel::parse(@fixture.little(), limits=small_limits(chain=1))
  assert_eq(kernel.state(399, 3, 0.0), kernel.segment_state(2, 0.0))
  let caught = try {
    ignore(kernel.state(399, 0, 0.0))
    false
  } catch {
    LimitExceeded(_) => true
    _ => false
  }
  assert_true(caught)
}

///|
test "non finite times rejected even for an identical body" {
  let kernel = Kernel::parse(@fixture.little())
  for t in [0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0] {
    let caught = try {
      ignore(kernel.state(0, 0, t))
      false
    } catch {
      InvalidTime => true
      _ => false
    }
    assert_true(caught)
  }
}

///|
test "input and degree limits are enforced before evaluation" {
  for limits in [small_limits(bytes=1024), small_limits(degree=0)] {
    let caught = try {
      ignore(Kernel::parse(@fixture.little(), limits~))
      false
    } catch {
      LimitExceeded(_) => true
      _ => false
    }
    assert_true(caught)
  }
}

///|
fn replace_i32(a : Array[Byte], offset : Int32, value : Int32) -> Unit {
  let bits = value.reinterpret_as_uint()
  for i in 0..<4 {
    a[offset + i] = (bits >> (i * 8)).to_byte()
  }
}

///|
fn replace_f64(a : Array[Byte], offset : Int32, value : Double) -> Unit {
  let bytes = value.reinterpret_as_uint64().to_le_bytes()
  for i in 0..<8 {
    a[offset + i] = bytes[i]
  }
}

///|
fn refuses(data : Bytes) -> Bool {
  try {
    ignore(Kernel::parse(data))
    false
  } catch {
    _ => true
  }
}

///|
test "DAF header corruption rejected" {
  for offset in [0, 8, 12, 76, 80, 84, 88, 699] {
    let bytes = @fixture.little().to_array()
    bytes[offset] = b'\xff'
    assert_true(refuses(Bytes::from_array(bytes)))
  }
}

///|
test "truncated prefixes never read beyond input" {
  let source = @fixture.little()
  for length in [0, 1, 7, 95, 500, 1023, 1024, 2048, 4096, 13311] {
    assert_true(refuses(Bytes::makei(length, fn(i) { source[i] })))
  }
}

///|
test "unused trailing record padding is optional but used words are required" {
  let data = @fixture.little()
  let used = (i32(data, 84, false) - 1) * 8
  let trimmed = Bytes::makei(used, fn(i) { data[i] })
  let kernel = Kernel::parse(trimmed)
  assert_eq(kernel.state(399, 0, 0.0), Kernel::parse(data).state(399, 0, 0.0))
  assert_true(refuses(Bytes::makei(used - 8, fn(i) { data[i] })))
}

///|
test "summary cycle previous count and endpoints validated" {
  let data = @fixture.little()
  let first = i32(data, 76, false)
  let offset = (first - 1) * 1024
  for
    (at, value) in [
      (offset, first.to_double()),
      (offset + 8, 1.0),
      (offset + 16, 26.0),
      (offset + 16, 1.5),
    ] {
    let bytes = data.to_array()
    replace_f64(bytes, at, value)
    assert_true(refuses(Bytes::from_array(bytes)))
  }
}

///|
test "word addresses cannot overlap metadata or escape free pointer" {
  let data = @fixture.little()
  let at = (i32(data, 76, false) - 1) * 1024 + 24
  for
    (offset, value) in [
      (at + 32, 0),
      (at + 32, 129),
      (at + 36, 2147483647),
      (at + 32, i32(data, at + 36, false) - 2),
    ] {
    let bytes = data.to_array()
    replace_i32(bytes, offset, value)
    assert_true(refuses(Bytes::from_array(bytes)))
  }
}

///|
test "directory non integer counts and invalid intervals rejected" {
  let data = @fixture.little()
  let at = (i32(data, 76, false) - 1) * 1024 + 24
  let stop = i32(data, at + 36, false)
  for
    (offset, value) in [
      ((stop - 1) * 8, 1.5),
      ((stop - 1) * 8, 0.0),
      ((stop - 2) * 8, 3.0),
      ((stop - 3) * 8, 0.0),
      ((stop - 3) * 8, 1.0 / 0.0),
    ] {
    let bytes = data.to_array()
    replace_f64(bytes, offset, value)
    assert_true(refuses(Bytes::from_array(bytes)))
  }
}

///|
test "non finite record coefficients are rejected lazily" {
  let data = @fixture.little()
  let at = (i32(data, 76, false) - 1) * 1024 + 24
  let first = i32(data, at + 32, false)
  let bytes = data.to_array()
  replace_f64(bytes, (first + 1) * 8, 0.0 / 0.0)
  let kernel = Kernel::parse(Bytes::from_array(bytes))
  let caught = try {
    ignore(kernel.segment_state(0, -30.0))
    false
  } catch {
    Malformed(_, _) => true
    _ => false
  }
  assert_true(caught)
}

///|
test "record radius must agree with its directory" {
  let data = @fixture.little()
  let at = (i32(data, 76, false) - 1) * 1024 + 24
  let first = i32(data, at + 32, false)
  for radius in [0.0, -10.0, 9.0] {
    let bytes = data.to_array()
    replace_f64(bytes, first * 8, radius)
    let kernel = Kernel::parse(Bytes::from_array(bytes))
    let caught = try {
      ignore(kernel.segment_state(0, -30.0))
      false
    } catch {
      Malformed(_, _) => true
      _ => false
    }
    assert_true(caught)
  }
}

///|
test "finite corruption fuzzing either produces bounded state or structured refusal" {
  let original = @fixture.little()
  for i in 0..<250 {
    let bytes = original.to_array()
    let index = (i * 17713 + 81) % bytes.length()
    bytes[index] = (i * 97 % 256).to_byte()
    try {
      let kernel = Kernel::parse(Bytes::from_array(bytes))
      if kernel.segments().length() > 0 {
        let state = kernel.segment_state(0, 0.0)
        assert_true(finite(state.position.x) && finite(state.velocity.x))
      }
    } catch {
      EphemError::Malformed(_, _)
      | EphemError::Unsupported(_)
      | EphemError::LimitExceeded(_)
      | EphemError::OutOfRange(_) => ()
      other => raise other
    }
  }
}

///|
test "reject physical aliases and metadata past FREE before reading any polynomial trailer" {
  let original = @fixture.little()
  let summary = 3072
  let first = summary + 24
  let third = first + 80
  for variant in 0..<4 {
    let a = original.to_array()
    if variant == 0 {
      // Exact alias of a valid type 2 array. Layout checks alone cannot catch this.
      replace_i32(a, third + 32, 641)
      replace_i32(a, third + 36, 686)
    } else if variant == 1 {
      // One duplicate word in a descriptor for a type without a known layout.
      replace_i32(a, third + 28, 999)
      replace_i32(a, third + 32, 768)
    } else if variant == 2 {
      // All physical bytes exist, but FREE precedes a name word.
      replace_i32(a, 84, 512 + 25 * 5)
    } else {
      replace_i32(a, 84, 512)
    }
    let input = Bytes::from_array(a)
    let mut trailer_reads = 0
    let refused = try {
      let reader = DirectoryReader::new(input.length())
      while reader.next_request() is Some(req) {
        if req.purpose is SegmentTrailer(_) {
          trailer_reads += 1
        }
        reader.supply(req, read_span(input, req))
      }
      false
    } catch {
      Malformed(_, _) => true
      _ => false
    }
    assert_true(refused)
    assert_eq(trailer_reads, 0)
    assert_true(refuses(input))
  }
}

///|
test "type three does not differentiate a position when the unused derivative would overflow" {
  let a = @fixture.little().to_array()
  let pos = (687 - 1) * 8
  for i in 0..<4 {
    replace_f64(a, pos + 16 + i * 8, if i == 2 { 1.0e308 } else { 0.0 })
  }
  let data = Bytes::from_array(a)
  let ordinary = Kernel::parse(data).segment_state(1, -20.0)
  assert_eq(ordinary.position.x, -1.0e308)
  let source = RangeKernel::open(data.length(), fn(start, n) {
    data[start:start + n].to_owned()
  })
  assert_eq(source.segment_state(1, -20.0), ordinary)
  assert_eq(
    ordinary.velocity,
    Kernel::parse(@fixture.little()).segment_state(1, -20.0).velocity,
  )
}

///|
test "malformed data at the end of a batch and successful retry observe identical cache invariants" {
  let data = @fixture.little()
  let mut broken = false
  let kernel = RangeKernel::open(data.length(), fn(start, n) {
    let part = data[start:start + n].to_owned()
    if broken && n == 336 {
      let a = part.to_array()
      replace_f64(a, n - 8, 1.0 / 0.0)
      Bytes::from_array(a)
    } else {
      part
    }
  })
  let qs = [Direct(0, -30.0), Direct(0, 0.0), Direct(0, 30.0)]
  broken = true
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(kernel.states(qs)) }),
  )
  assert_eq(kernel.stats().cached_records, 0)
  broken = false
  assert_eq(kernel.states(qs).length(), 3)
  assert_eq(kernel.stats().cached_records, 3)
}

///|
test "callback reentry is rejected without preventing a retry" {
  let input = @fixture.little()
  let mut active : RangeKernel? = None
  let r = RangeKernel::open(input.length(), fn(start, n) raise EphemError {
    if active is Some(same) {
      ignore(same.state(10, 0, 0.0))
    }
    input[start:start + n].to_owned()
  })
  active = Some(r)
  let error = try {
    ignore(r.state(10, 0, 0.0))
    ""
  } catch {
    Malformed(_, message) => message
    _ => "unexpected"
  }
  assert_eq(error, "reentrant range callback")
  active = None
  assert_eq(r.state(10, 0, 0.0), Kernel::parse(input).state(10, 0, 0.0))
  assert_eq(r.stats().failed_reads, 1L)
}

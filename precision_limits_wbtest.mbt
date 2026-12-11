///|
test "restricting a trajectory to a degree budget keeps the stated tail bound" {
  let kernel = Kernel::parse(@fixture.little())
  let record = kernel.read_record(1, 1)
  let start = TdbInstant::seconds(-9.0)
  let stop = TdbInstant::seconds(9.0)
  let fit = record.fit(VX, start, stop)
  assert_eq(fit.omission_bound(3), 0.0)
  let budget = fit.omission_bound(1)
  let reduction = fit.reduce(budget)
  assert_eq(reduction.original_degree, 3)
  assert_eq(reduction.fit.metadata().degree, 1)
  assert_eq(reduction.omitted_bound, budget)
  assert_true(budget > 0.0)
  assert_eq(fit.reduce(0.0).fit.metadata().degree, 3)
  for i in 0..<65 {
    let t = start.shift(i.to_double() * 18.0 / 64.0)
    let change = fit.at(t).minus(reduction.fit.at(t))
    assert_true(change.high.abs() <= budget)
  }
  for invalid in [-0.1, 0.0 / 0.0, 1.0 / 0.0] {
    let rejected = try {
      ignore(fit.reduce(invalid))
      false
    } catch {
      Malformed(_, _) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "clipped descriptor and unused invalid words cannot escape record boundaries" {
  let data = @fixture.little()
  let header = Kernel::parse(data).record_header(0, 0)
  let offset = (i32(data, 76, false) - 1) * 1024 + 24
  let bytes = data.to_array()
  replace_f64(bytes, offset, -10.0)
  replace_f64(bytes, offset + 8, 5.0)
  replace_f64(bytes, (header.first_word + 1) * 8, 0.0 / 0.0)
  let kernel = Kernel::parse(Bytes::from_array(bytes))
  let instant = TdbInstant::seconds(-10.0)
  let good = kernel.read_record(0, 1)
  assert_eq(good.motion_at(instant), kernel.precise_segment_motion(0, instant))
  let invalid = try {
    ignore(kernel.read_record(0, 0))
    false
  } catch {
    Malformed(_, _) => true
    _ => false
  }
  assert_true(invalid)
  let clipped = try {
    ignore(good.motion_at(TdbInstant::seconds(5.0, residual=1.0e-18)))
    false
  } catch {
    OutOfRange(_) => true
    _ => false
  }
  assert_true(clipped)
  let no_left = try {
    ignore(kernel.record_junction(0, 1))
    false
  } catch {
    OutOfRange(_) => true
    _ => false
  }
  assert_true(no_left)
}

///|
test "large epochs and a tiny residual identify the correct side of a discontinuity" {
  let data = @fixture.little()
  let dir = Kernel::parse(data).record_directory(0)
  let offset = (i32(data, 76, false) - 1) * 1024 + 24
  let bytes = data.to_array()
  let origin = 4294967296.0
  replace_f64(bytes, offset, origin - 30.0)
  replace_f64(bytes, offset + 8, origin + 30.0)
  replace_f64(bytes, (dir.last_word - 4) * 8, origin - 30.0)
  for i in 0..<3 {
    let (start, _) = dir.record_bytes(i)
    replace_f64(bytes, start, origin + (i - 1).to_double() * 20.0)
  }
  let k = Kernel::parse(Bytes::from_array(bytes))
  let node = TdbInstant::seconds(origin + 10.0)
  let before = node.shift(-1.0e-9)
  assert_eq(node.parts().high, before.parts().high)
  assert_eq(k.locate_record(0, before).header.record_index, 1)
  assert_eq(k.locate_record(0, node).header.record_index, 2)
  let previous = k.motion(10, 0, before)
  let current = k.motion(10, 0, node)
  assert_true((current.position.x - previous.position.x).abs() > 0.1)
  assert_eq(current, k.record_junction(0, 2).right)
}

///|
test "divided differences retain the mean and displacement on an extremely short arc" {
  let k = Kernel::parse(@fixture.little())
  let a = TdbInstant::seconds(1.0)
  let b = a.shift(1.0e-40)
  for i in [0, 1] {
    let arc = k.segment_arc(i, a, b)
    let motion = k.segment_motion(i, a)
    near(arc.mean_position.x, motion.position.x)
    near(arc.mean_velocity.x, motion.velocity.x)
    near(arc.integrated_velocity.x / 1.0e-40, motion.velocity.x)
    near(
      arc.endpoint_displacement.x / 1.0e-40,
      k.segment_motion(0, a).velocity.x,
    )
    let integral = k.read_record(i, 1).integrate(X, a, b)
    near(integral.high / 1.0e-40, motion.position.x)
  }
}

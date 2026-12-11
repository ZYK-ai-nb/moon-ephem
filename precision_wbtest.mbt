///|
test "compensated kernels match every independent state in both byte orders" {
  for bytes in [@fixture.little(), @fixture.big()] {
    let kernel = Kernel::parse(bytes)
    for (segment, target, observer, frame, tdb, expected) in @fixture.samples() {
      let epoch = TdbInstant::seconds(tdb)
      let motion = if segment >= 0 {
        kernel.segment_motion(segment, epoch)
      } else {
        kernel.motion(target, observer, epoch, frame~)
      }
      let p = motion.position
      let v = motion.velocity
      let a = motion.acceleration
      for i, actual in [p.x, p.y, p.z, v.x, v.y, v.z] {
        near(actual, expected[i])
      }
      assert_true(finite(a.x) && finite(a.y) && finite(a.z))
    }
  }
}

///|
test "a two part TDB epoch retains a nanosecond at a large epoch" {
  let t = TdbInstant::seconds(4500000000.0)
  let later = t.shift(1.0e-9)
  assert_eq(later.parts().high, t.parts().high)
  assert_eq(later.parts().low, 1.0e-9)
  assert_eq(later.since(t).high, 1.0e-9)
  assert_true(later.compare_to(t) > 0)
  assert_eq(later.shift(-1.0e-9), t)
  let jd = later.julian_parts()
  let back = TdbInstant::julian_date(jd.high, fraction=jd.low)
  assert_true(back.since(later).high.abs() < 1.0e-19)
  assert_eq(
    TdbInstant::julian_date(2451544.0, fraction=1.5).parts().high,
    43200.0,
  )
  let fraction = 1.0e-17
  let precise = TdbInstant::julian_date(2451545.0, fraction~)
  assert_eq(precise.parts().high, fraction * 86400.0)
}

///|
test "two part epochs detect non-finite components and overflow" {
  for invalid in [0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0, 1.7e308] {
    let caught = try {
      ignore(TdbInstant::seconds(1.7e308, residual=invalid))
      false
    } catch {
      InvalidTime => true
      _ => false
    }
    assert_true(caught)
  }
  let too_far = try {
    ignore(TdbInstant::julian_date(1.0e306))
    false
  } catch {
    InvalidTime => true
    _ => false
  }
  assert_true(too_far)
}

///|
test "directory address units, copied coefficients and unsupported channels" {
  let kernel = Kernel::parse(@fixture.big())
  let directory = kernel.record_directory(0)
  assert_eq(directory.degree, 3)
  assert_eq(directory.record_count, 3)
  let (offset, length) = directory.record_bytes(2)
  assert_eq(offset + length, (directory.last_word - 4) * 8)
  let record = kernel.read_record(0, 1)
  assert_eq(record.header().midpoint_tdb, 0.0)
  guard record.coefficients(X) is Some(coefficients) else {
    fail("missing x components")
  }
  assert_eq(coefficients, [11.0, 0.7, -0.16, 0.015])
  coefficients.clear()
  assert_eq(record.coefficients(X), Some([11.0, 0.7, -0.16, 0.015]))
  assert_true(record.coefficients(VX) is None)
  let type3 = kernel.read_record(1, 0)
  guard type3.coefficients(VX) is Some(velocity) else {
    fail("missing type 3 velocity")
  }
  assert_eq(velocity[0], 40.0)
  for outside in [-1, 3, 2147483647] {
    let rejected = try {
      ignore(kernel.read_record(0, outside))
      false
    } catch {
      Malformed(_, _) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "split record selection distinguishes sub-ULP times and open sides" {
  let kernel = Kernel::parse(@fixture.little())
  let epoch = TdbInstant::seconds(-10.0)
  let before = epoch.shift(-1.0e-20)
  let after = epoch.shift(1.0e-20)
  assert_eq(before.parts().high, epoch.parts().high)
  assert_eq(kernel.locate_record(0, before).header.record_index, 0)
  assert_eq(kernel.locate_record(0, epoch).header.record_index, 1)
  assert_eq(kernel.locate_record(0, after).header.record_index, 1)
  let x = kernel.locate_record(0, before).normalized
  assert_eq(x.high, 1.0)
  assert_true(x.low < 0.0)
  let left = kernel.read_record(0, 0)
  let rejected = try {
    ignore(left.motion_at(epoch))
    false
  } catch {
    OutOfRange(_) => true
    _ => false
  }
  assert_true(rejected)
  let end = TdbInstant::seconds(30.0)
  assert_eq(kernel.locate_record(0, end).header.record_index, 2)
  let outside = try {
    ignore(kernel.locate_record(0, end.shift(1.0e-20)))
    false
  } catch {
    OutOfRange(_) => true
    _ => false
  }
  assert_true(outside)
}

///|
test "a high-priority segment does not leak past either closed endpoint" {
  let kernel = Kernel::parse(@fixture.little())
  for edge in [-10.0, 10.0] {
    let epoch = TdbInstant::seconds(edge)
    let outside = epoch.shift(edge * 1.0e-20)
    assert_eq(kernel.motion(499, 0, epoch), kernel.segment_motion(4, epoch))
    assert_eq(kernel.motion(499, 0, outside), kernel.segment_motion(3, outside))
  }
}

///|
test "type 3 independent velocity and type 2 curvature have physical units" {
  let kernel = Kernel::parse(@fixture.little())
  let zero = TdbInstant::seconds(0.0)
  let a = kernel.segment_motion(0, zero)
  // T0=1, T2=-1; dT3/dx=-3, d²T2/dx²=4 at x=0. RADIUS=10 s.
  near(a.position.x, 11.16)
  near(a.velocity.x, (0.7 - 3.0 * 0.015) / 10.0)
  near(a.acceleration.x, -0.16 * 4.0 / 100.0)
  let b = kernel.segment_motion(1, zero)
  near(b.velocity.x, 41.16)
  near(b.acceleration.x, (2.8 - 3.0 * 0.015) / 10.0)
  let r = kernel.read_record(1, 1)
  let fit = r.component_at(X, zero)
  let velocity = r.component_at(VX, zero)
  assert_true(fit.first.high != b.velocity.x)
  assert_eq(velocity.first.high, b.acceleration.x)
  near(fit.second.high, a.acceleration.x)
  let composed = kernel.motion(399, 0, zero)
  let inverse = kernel.motion(0, 399, zero)
  near(composed.acceleration.x, a.acceleration.x + b.acceleration.x)
  assert_eq(composed.acceleration.x, -inverse.acceleration.x)
}

///|
test "tiny endpoint displacements survive final rounding of large positions" {
  let kernel = Kernel::parse(@fixture.little())
  let a = TdbInstant::seconds(0.0)
  let b = a.shift(1.0e-16)
  assert_eq(
    kernel.motion(10, 0, a).position.x,
    kernel.motion(10, 0, b).position.x,
  )
  let delta = kernel.motion_change(10, 0, a, b)
  assert_true((delta.position.x - 6.55e-18).abs() < 1.0e-30)
  assert_true((delta.velocity.x + 6.4e-19).abs() < 1.0e-30)
  assert_eq(kernel.motion_change(10, 0, b, a).position.x, -delta.position.x)
}

///|
test "high precision paths preserve frame, cycle, type and chain failures" {
  let kernel = Kernel::parse(@fixture.little())
  let t = TdbInstant::seconds(0.0)
  assert_eq(kernel.motion(801, 800, t), kernel.segment_motion(6, t))
  let wrong_frame = try {
    ignore(kernel.motion(800, 0, t))
    false
  } catch {
    FrameMismatch(17) => true
    _ => false
  }
  assert_true(wrong_frame)
  let unsupported = try {
    ignore(kernel.motion(700, 0, t))
    false
  } catch {
    Unsupported(_) => true
    _ => false
  }
  assert_true(unsupported)
  let cycle = try {
    ignore(kernel.motion(901, 0, t))
    false
  } catch {
    CenterCycle(_) => true
    _ => false
  }
  assert_true(cycle)
  let short = Kernel::parse(@fixture.little(), limits=small_limits(chain=1))
  let limited = try {
    ignore(short.motion(399, 0, t))
    false
  } catch {
    LimitExceeded(_) => true
    _ => false
  }
  assert_true(limited)
  assert_eq(short.motion(399, 3, t), kernel.segment_motion(2, t))
}

///|
test "analytical arcs account for jumps and type 3 velocity disagreement" {
  let kernel = Kernel::parse(@fixture.big())
  let start = TdbInstant::seconds(-30.0)
  let stop = TdbInstant::seconds(30.0)
  let arc = kernel.segment_arc(0, start, stop)
  near(arc.mean_position.x, 11.0 + 0.16 / 3.0)
  near(arc.integrated_velocity.x, 3.0 * 2.0 * (0.7 + 0.015))
  near(arc.smooth_residual.x, 0.0)
  near(
    arc.endpoint_displacement.x,
    arc.integrated_velocity.x + arc.position_jumps.x,
  )
  let first = kernel.record_junction(0, 1)
  let second = kernel.record_junction(0, 2)
  near(arc.position_jumps.x, first.jump.position.x + second.jump.position.x)
  near(arc.velocity_jumps.x, first.jump.velocity.x + second.jump.velocity.x)
  assert_eq(first.right, kernel.segment_motion(0, first.epoch))
  let end_on_boundary = kernel.segment_arc(0, start, first.epoch)
  near(end_on_boundary.position_jumps.x, first.jump.position.x)
  near(end_on_boundary.integrated_velocity.x, 2.0 * (0.7 + 0.015))
  let independent = kernel.segment_arc(1, start, stop)
  near(independent.mean_velocity.x, 41.0 + 0.16 / 3.0)
  near(independent.integrated_velocity.x, 60.0 * independent.mean_velocity.x)
  near(
    independent.smooth_residual.x,
    arc.integrated_velocity.x - independent.integrated_velocity.x,
  )
  let limited = try {
    ignore(kernel.segment_arc(0, start, stop, max_records=2))
    false
  } catch {
    LimitExceeded(_) => true
    _ => false
  }
  assert_true(limited)
}

///|
test "subinterval fit reproduces high-precision values, derivatives and integrals" {
  let kernel = Kernel::parse(@fixture.little())
  let record = kernel.read_record(1, 1)
  let a = TdbInstant::seconds(-8.25)
  let b = TdbInstant::seconds(3.5)
  for c in [X, Y, Z, VX, VY, VZ] {
    let p = record.fit(c, a, b)
    let v = record.fit(c, a, b, derivative=1)
    let acc = record.fit(c, a, b, derivative=2)
    assert_eq(p.metadata().degree, 3)
    assert_eq(v.metadata().degree, 2)
    assert_eq(acc.metadata().degree, 1)
    let coeffs = p.coefficients()
    coeffs.clear()
    assert_eq(p.coefficients().length(), 4)
    for t in [a, TdbInstant::seconds(-7.0), TdbInstant::seconds(0.0), b] {
      let jet = record.component_at(c, t)
      near(p.at(t).high, jet.value.high)
      near(v.at(t).high, jet.first.high)
      near(acc.at(t).high, jet.second.high)
    }
    near(p.mean().high * 11.75, record.integrate(c, a, b).high)
    near(record.integrate(c, b, a).high, -record.integrate(c, a, b).high)
  }
  let limited = try {
    ignore(record.fit(X, a, b, max_degree=2))
    false
  } catch {
    LimitExceeded(_) => true
    _ => false
  }
  assert_true(limited)
  let outside = try {
    ignore(record.fit(X, a, b).at(b.shift(1.0e-22)))
    false
  } catch {
    OutOfRange(_) => true
    _ => false
  }
  assert_true(outside)
}

///|
test "degree-zero record has zero derivatives at the physical endpoints" {
  let kernel = Kernel::parse(@fixture.little())
  let a = TdbInstant::seconds(-30.0)
  let b = TdbInstant::seconds(30.0)
  let constant = kernel.read_record(11, 0)
  for derivative in [1, 2] {
    let fit = constant.fit(X, a, b, derivative~)
    assert_eq(fit.at(a).high, 0.0)
    assert_eq(fit.at(b).high, 0.0)
    assert_eq(fit.mean().high, 0.0)
  }
  near(kernel.segment_arc(11, a, b).mean_position.x, 2010.0)
}

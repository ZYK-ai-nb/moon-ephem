///|
fn event_fixture() -> Kernel raise EphemError {
  let data = @fixture.little()
  let base = Kernel::parse(data)
  let bytes = data.to_array()
  // A jump from -1 to +1 at -10 s, then a descending line with a
  // genuine zero at 2.5 s. The third polynomial stays negative.
  for i in 0..<3 {
    let header = base.record_header(0, i)
    let start = (header.first_word + 1) * 8
    let constant = if i == 1 { 0.25 } else { -1.0 }
    for k in 0..<12 {
      let c = if k == 0 {
        constant
      } else if i == 1 && k == 1 {
        -1.0
      } else {
        0.0
      }
      replace_f64(bytes, start + 8 * k, c)
    }
  }
  Kernel::parse(Bytes::from_array(bytes))
}

///|
test "isolate in-polynomial roots from record jumps and descriptor gaps" {
  let plan = event_fixture().plan(10, 0, -40.0, 40.0)
  let x : Vec3 = { x: 80.0, y: 0.0, z: 0.0, }
  let result = plan.search(PlaneLevel(x, 0.0), SearchOptions::new(7.0, 1.0e-7))
  assert_eq(result.pieces, 3)
  assert_eq(result.brackets.length(), 1)
  let hit = result.brackets[0]
  assert_true(hit.left_tdb <= 2.5 && hit.right_tdb >= 2.5)
  assert_true(hit.right_tdb - hit.left_tdb < 1.0e-7)
  assert_true(hit.left_value >= 0.0 && hit.right_value <= 0.0)
  assert_eq(result.boundary_changes.length(), 1)
  let change = result.boundary_changes[0]
  assert_eq(change.after_tdb, -10.0)
  assert_true(!change.route_changed && change.before_tdb < -10.0)
  assert_true(result.gaps.contains(31.0) && !result.gaps.contains(30.0))
}

///|
test "an overriding descriptor is a switch, not an interpolated event" {
  let plan = Kernel::parse(@fixture.little()).plan(499, 0, -20.0, 20.0)
  let set = plan.search(
    PlaneLevel({ x: 1.0, y: 0.0, z: 0.0, }, 250.0),
    SearchOptions::new(2.0, 0.01),
  )
  assert_eq(set.brackets.length(), 0)
  assert_eq(set.boundary_changes.length(), 2)
  assert_true(set.boundary_changes[0].route_changed)
  assert_true(set.boundary_changes[1].route_changed)
  assert_eq(set.boundary_changes[0].after_tdb, -10.0)
  assert_eq(set.boundary_changes[1].before_tdb, 10.0)
}

///|
test "singleton, direction reversal and explicit search exhaustion" {
  let kernel = event_fixture()
  let point = kernel.plan(10, 0, 2.5, 2.5)
  let options = SearchOptions::new(1.0, 0.0001)
  let at_zero = point.search(RangeLevel(0.0), options)
  assert_eq(at_zero.evaluations, 1)
  assert_eq(at_zero.brackets[0].sense, SampledZero)
  let plan = kernel.plan(0, 10, -5.0, 5.0)
  let condition = PlaneLevel({ x: 1.0, y: 0.0, z: 0.0, }, 0.023)
  let result = plan.search(condition, options)
  assert_eq(result.brackets[0].sense, Increasing)
  for
    bad in [
      { ..options, max_iterations: 1, },
      { ..options, max_evaluations: 1, },
      { ..options, max_pieces: 0, },
      { ..options, step_seconds: 0.0, },
    ] {
    assert_true(
      rejected_range_operation(() => ignore(plan.search(condition, bad))),
    )
  }
  assert_true(
    rejected_range_operation(() => {
      ignore(point.search(RadialSpeedLevel(0.0), options))
    }),
  )
}

///|
test "sightline north, east, singular pole and opposing rays" {
  let vx : Vec3 = { x: 1.0, y: 0.0, z: 0.0, }
  let vy : Vec3 = { x: 0.0, y: 1.0, z: 0.0, }
  let north : Vec3 = { x: 0.0, y: 0.0, z: 1.0, }
  let a : State = { position: vx, velocity: { x: 5.0, y: 2.0, z: 3.0, }, }
  let b : State = { position: vy, velocity: { x: -1.0, y: 0.0, z: 0.0, }, }
  let pair = a.angular_pair(b)
  near(pair.separation_rad, 1.5707963267948966)
  assert_eq(pair.separation_rate_rad_s, Some(-1.0))
  assert_eq(pair.position_angle_rad, Some(1.5707963267948966))
  near(pair.first.range_rate_km_s, 5.0)
  assert_eq(pair.first.longitude_rate, Some(2.0))
  assert_eq(pair.first.latitude_rate, Some(3.0))
  let polar = ({ position: north, velocity: vy, } : State).sightline()
  assert_eq(polar.direction.longitude, None)
  assert_eq(polar.latitude_rate, None)
  near(polar.angular_rate_rad_s, 1.0)
  near(vx.separation({ x: -1.0, y: 0.0, z: 0.0, }), 3.141592653589793)
  assert_eq(a.angular_pair(a).separation_rate_rad_s, None)
  assert_true(rejected_range_operation(() => ignore(zero_state().sightline())))
}

///|
test "direction handles tiny and large vectors without squaring overflow" {
  let huge : Vec3 = { x: 1.0e300, y: 1.0e300, z: 0.0, }
  let tiny : Vec3 = { x: 1.0e-300, y: 1.0e-300, z: 0.0, }
  near(huge.length() / 1.0e300, 1.4142135623730951)
  near(tiny.length() / 1.0e-300, 1.4142135623730951)
  near(huge.separation(tiny), 0.0)
  let other : Vec3 = { x: 1.0, y: 1.0e-12, z: 0.0, }
  let axis : Vec3 = { x: 1.0, y: 0.0, z: 0.0, }
  near(axis.separation(other) * 1.0e12, 1.0)
}

///|
test "longitude and bearings are preserved at extreme scales and the angle seam" {
  let a : State = {
    position: { x: 1.0, y: 0.0, z: 0.0, },
    velocity: zero_state().velocity,
  }
  let b = { ..a, position: { x: 1.0, y: -1.0e-20, z: 1.0, }, }
  assert_eq(a.angular_pair(b).position_angle_rad, Some(0.0))
  let polar = { ..a, position: { x: 1.0e-250, y: 1.0e-250, z: 1.0e200, }, }
  let line = polar.sightline()
  guard line.direction.longitude is Some(lon) else { fail("missing longitude") }
  near(lon, 0.7853981633974483)
  assert_eq(line.longitude_rate, Some(0.0))
}

///|
test "catalog and DAF comments work without touching any polynomial" {
  for bytes in [@fixture.little(), @fixture.big()] {
    let k = Kernel::parse(bytes)
    let meta = k.file_layout()
    assert_eq(meta.comment_pages, 2)
    assert_eq(meta.length_bytes, bytes.length())
    let comments = k.comments()
    assert_eq(comments.length(), 3)
    assert_eq(comments[0].text, "Producer: ZYK-ai-nb / MoonEphem")
    assert_eq(k.visit_comments(fn(_) { false }), 1)
    assert_true(rejected_range_operation(() => ignore(k.comments(max_lines=2))))
    assert_true(
      rejected_range_operation(() => ignore(k.comments(max_bytes=10))),
    )
    let list = k.catalog()
    let other = drive_directory(bytes).catalog()
    assert_eq(list.length(), 37)
    for i, entry in list {
      assert_eq(entry.target, other[i].target)
      assert_eq(entry.segment_indices, other[i].segment_indices)
      if entry.target == 700 {
        assert_eq(entry.data_types, [2, 9])
      }
      if i != 0 {
        assert_true(entry.target > list[i - 1].target)
      }
    }
  }
}

///|
test "cross-page DAF line excludes the unused physical padding" {
  let bytes = @fixture.little().to_array()
  for i in 0..<1000 {
    bytes[1024 + i] = b'A'
  }
  bytes[2024] = b'\xff'
  bytes[2048] = b'B'
  bytes[2049] = b'\x00'
  bytes[2050] = b'\x04'
  let lines = Kernel::parse(Bytes::from_array(bytes)).comments()
  assert_eq(lines.length(), 1)
  assert_eq(lines[0].text.length(), 1001)
  assert_eq(lines[0].text[1000], 66)
  bytes[2048] = b'\xff'
  let broken = Kernel::parse(Bytes::from_array(bytes))
  assert_true(rejected_range_operation(() => ignore(broken.comments())))
  assert_eq(
    broken.state(399, 0, 0.0),
    Kernel::parse(@fixture.little()).state(399, 0, 0.0),
  )
}

///|
test "record slices retain the terminal singleton at a seam" {
  let k = event_fixture()
  let a = TdbInstant::seconds(-30.0)
  let b = TdbInstant::seconds(10.0)
  let parts : Array[RecordSlice] = []
  let n = k.visit_records(0, a, b, fn(p) {
    parts.push(p)
    true
  })
  assert_eq(n, 3)
  assert_eq(parts[0].stop.compare_to(parts[1].start), 0)
  assert_true(!parts[1].stop_inclusive && parts[2].stop_inclusive)
  assert_eq(parts[2].start.compare_to(parts[2].stop), 0)
  assert_eq(k.visit_records(0, a, b, fn(_) { false }), 1)
  assert_true(
    rejected_range_operation(() => {
      ignore(k.visit_records(0, a, b, fn(_) { true }, max_records=2))
    }),
  )
}

///|
test "both legs of an explanation use precisely the state path" {
  let k = Kernel::parse(@fixture.little())
  for
    (target, observer, t) in [
      (399, 10, 0.0),
      (399, 3, 10.0),
      (0, 399, 8.0),
      (1, 1, 33.0),
      (499, 0, -10.0),
    ] {
    let traced = k.decompose(target, observer, t)
    assert_eq(traced.relative, k.state(target, observer, t))
    for leg in [traced.target_leg, traced.observer_leg] {
      for term in leg {
        let descriptor = term.location.header.directory
        assert_eq(term.state, k.segment_state(descriptor.segment_index, t))
      }
    }
    if target == 499 {
      assert_eq(traced.target_leg[0].location.header.directory.segment_index, 4)
    }
    if observer == 3 {
      assert_eq(traced.ancestor, 3)
      assert_eq(traced.observer_leg.length(), 0)
    }
  }
}

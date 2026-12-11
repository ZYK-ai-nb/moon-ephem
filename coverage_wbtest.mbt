///|
fn plan_fixture_edges(
  edits : Array[(Int32, Double, Double)],
) -> Kernel raise EphemError {
  let source = @fixture.little()
  let bytes = source.to_array()
  let offset = (i32(source, 76, false) - 1) * 1024 + 24
  for (index, start, end) in edits {
    replace_f64(bytes, offset + index * 40, start)
    replace_f64(bytes, offset + index * 40 + 8, end)
  }
  Kernel::parse(Bytes::from_array(bytes))
}

///|
test "each closed endpoint belongs to its effective descriptor" {
  let kernel = Kernel::parse(@fixture.little())
  let windows = kernel.effective_segments(499, -40.0, 40.0)
  assert_eq(windows.map(fn(row) { row.segment }), [3, 4, 3])
  assert_eq(windows[0].window, TimeSpan::new(-30.0, -10.0, end_closed=false))
  assert_eq(windows[1].window, TimeSpan::new(-10.0, 10.0))
  assert_eq(windows[2].window, TimeSpan::new(10.0, 30.0, start_closed=false))
  let older = kernel.segment_visibility(3)
  assert_eq(older.visible, [windows[0].window, windows[2].window])
  assert_eq(older.shadowed, [windows[1]])
  assert_eq(kernel.target_coverage(499).spans(), [TimeSpan::new(-30.0, 30.0)])
  assert_eq(kernel.target_coverage(-123456).length(), 0)
  let plan = kernel.plan(499, 0, -40.0, 40.0)
  assert_eq(plan.spans().length(), 5)
  assert_eq(plan.coverage().spans(), kernel.target_coverage(499).spans())
  assert_eq(plan.usage(3).spans(), older.visible)
  assert_eq(plan.usage(4).spans(), [windows[1].window])
  assert_eq(plan.required_segments(plan.coverage()), [3, 4])
  assert_eq(plan.required_segments(plan.gaps()), [])
  assert_eq(
    plan.required_segments(TimeWindows::from_spans([TimeSpan::new(10.0, 10.0)])),
    [4],
  )
}

///|
test "instant-only replacement remains distinct with no midpoint probes" {
  let kernel = plan_fixture_edges([(4, 1.0, 1.0)])
  let plan = kernel.plan(499, 0, -5.0, 5.0)
  assert_eq(plan.spans().length(), 3)
  assert_eq(plan.locate(1.0).window, TimeSpan::new(1.0, 1.0))
  assert_eq(plan.state(1.0), kernel.segment_state(4, 1.0))
  assert_eq(
    plan.state(1.0000000000000002),
    kernel.segment_state(3, 1.0000000000000002),
  )
  assert_eq(
    plan.state(0.9999999999999999),
    kernel.segment_state(3, 0.9999999999999999),
  )
  assert_true(!plan.usage(3).covers(plan.horizon()))
  assert_true(plan.coverage().covers(plan.horizon()))
  let narrow = kernel.plan(499, 0, 1.0, 1.0000000000000002)
  assert_eq(narrow.spans().length(), 2)
  assert_eq(
    narrow.spans()[1].window,
    TimeSpan::new(1.0, 1.0000000000000002, start_closed=false),
  )
}

///|
test "isolated gap between unrelated descriptor ranges" {
  let kernel = plan_fixture_edges([(3, -30.0, -2.0), (4, 2.0, 10.0)])
  let plan = kernel.plan(499, 0, -20.0, 10.0)
  let gap = TimeSpan::new(-2.0, 2.0, start_closed=false, end_closed=false)
  assert_eq(plan.gaps().spans(), [gap])
  assert_eq(plan.locate(0.0).gap, Some(Disconnected(499, 0)))
  assert_true(!plan.coverage().covers(TimeSpan::new(-2.0, 2.0)))
  assert_true(plan.coverage().contains(-2.0) && plan.coverage().contains(2.0))
  assert_eq(plan.coverage().complement(plan.horizon()).spans(), [gap])
  let rows = plan.sample_grid(-2.0, 2.0, 3)
  assert_true(rows[1].result is Err(NoSegment(499)))
  assert_true(rows[0].result is Ok(_) && rows[2].result is Ok(_))
}

///|
test "common ancestor stops the route before an unavailable ancestor" {
  let kernel = Kernel::parse(@fixture.little())
  let plan = kernel.plan(801, 800, -30.0, 30.0)
  guard plan.spans()[0].route is Some(route) else { fail("missing route") }
  assert_eq(route.ancestor, 800)
  assert_eq(route.target_segments, [6])
  assert_eq(route.observer_segments, [])
  assert_eq(plan.usage(5).length(), 0)
  route.target_segments.clear()
  let exported = plan.spans()
  exported.clear()
  assert_eq(plan.state(0.0), kernel.segment_state(6, 0.0))
  assert_eq(plan.bodies(), (801, 800, 1))
  assert_eq(
    kernel.plan(800, 0, 0.0, 0.0).locate(0.0).gap,
    Some(WrongFrame(5, 17)),
  )
  assert_eq(
    kernel.plan(800, 0, 0.0, 0.0, frame=17).state(0.0),
    kernel.segment_state(5, 0.0),
  )
}

///|
test "type priority, center cycles and depth limits stay visible" {
  let kernel = Kernel::parse(@fixture.big())
  let unsupported = kernel.plan(700, 0, -30.0, 30.0)
  assert_eq(unsupported.locate(0.0).gap, Some(UnavailableType(10, 9)))
  assert_true(unsupported.sample([1.0])[0].result is Err(Unsupported(_)))
  assert_eq(kernel.segment_visibility(9).visible, [])
  assert_eq(kernel.plan(901, 0, -1.0, 1.0).locate(0.0).gap, Some(Cycle(901)))
  let cycle = kernel.plan(901, 902, -1.0, 1.0)
  assert_eq(cycle.locate(0.0).gap, Some(Cycle(901)))
  let shallow = Kernel::parse(@fixture.little(), limits=small_limits(chain=1))
  let deep = shallow.plan(399, 0, 0.0, 0.0)
  assert_eq(deep.spans()[0].gap, Some(DepthLimit))
  assert_eq(
    shallow.plan(399, 3, 0.0, 0.0).state(0.0),
    kernel.segment_state(2, 0.0),
  )
}

///|
test "reusable plans agree with all CSPICE body-pair states in both byte orders" {
  for data in [@fixture.little(), @fixture.big()] {
    let kernel = Kernel::parse(data)
    let mut checked = 0
    for (segment, target, observer, frame, tdb, values) in @fixture.samples() {
      if segment >= 0 {
        continue
      }
      let plan = kernel.plan(target, observer, -30.0, 30.0, frame~)
      let state = plan.state(tdb)
      let actual = [
        state.position.x,
        state.position.y,
        state.position.z,
        state.velocity.x,
        state.velocity.y,
        state.velocity.z,
      ]
      for i in 0..<6 {
        near(actual[i], values[i])
      }
      assert_eq(state, kernel.state(target, observer, tdb, frame~))
      checked += 1
    }
    assert_eq(checked, 90)
  }
}

///|
test "a record failure stays local to affected epochs and requests" {
  let bytes = @fixture.little()
  let at = (i32(bytes, 76, false) - 1) * 1024 + 24
  let start = i32(bytes, at + 32, false)
  let altered = bytes.to_array()
  replace_f64(altered, (start + 1) * 8, 0.0 / 0.0)
  let kernel = Kernel::parse(Bytes::from_array(altered))
  let plan = kernel.plan(10, 0, -30.0, 30.0)
  assert_true(plan.coverage().covers(plan.horizon()))
  let epochs = [-30.0, 30.0, -30.0, 0.0, 31.0, 0.0 / 0.0]
  let rows = plan.sample(epochs)
  assert_true(rows[0].result is Err(Malformed(_, _)))
  assert_true(rows[1].result is Ok(_))
  assert_true(rows[2].result is Err(Malformed(_, _)))
  assert_true(rows[3].result is Ok(_))
  assert_true(rows[4].result is Err(OutOfRange(_)))
  assert_true(rows[5].result is Err(InvalidTime))
  let group = kernel.plan_group(
    [
      { target: 10, observer: 0, frame: 1, },
      { target: 0, observer: 10, frame: 1, },
      { target: 399, observer: 0, frame: 1, },
    ],
    -30.0,
    30.0,
  )
  let bad = group.sample_at(-30.0)
  assert_true(bad.results[0] is Err(Malformed(_, _)))
  assert_true(bad.results[1] is Err(Malformed(_, _)))
  assert_true(bad.results[2] is Ok(_))
  assert_eq(bad.evaluated_segments, 3)
  for result in group.sample_at(30.0).results {
    assert_true(result is Ok(_))
  }
}

///|
test "unsorted repeated times, descending grids and early stop" {
  let kernel = Kernel::parse(@fixture.little())
  let plan = kernel.plan(499, 0, -30.0, 30.0)
  let times = [30.0, -30.0, -10.0, 10.0, 10.0, 15.0, -15.0, 0.0]
  let states = plan.states(times)
  for i, t in times {
    assert_eq(states[i], kernel.state(499, 0, t))
  }
  let grid = plan.grid(30.0, -5.0, 13)
  for i, state in grid {
    assert_eq(state, kernel.state(499, 0, 30.0 - i.to_double() * 5.0))
  }
  let visited = []
  let used = plan.visit_grid(-30.0, 5.0, 13, fn(row) {
    visited.push(row.tdb)
    visited.length() < 3
  })
  assert_eq(used, 3)
  assert_eq(visited, [-30.0, -25.0, -20.0])
  assert_eq(plan.grid(1.0, 1.0, 0).length(), 0)
  assert_eq(plan.states([]).length(), 0)
}

///|
test "invalid grids cannot begin a callback" {
  let plan = Kernel::parse(@fixture.little()).plan(42, 42, -1.0e308, 1.0e308)
  let calls = []
  for
    (start, step) in [
      (0.0, 0.0),
      (1.0e20, 1.0),
      (1.0e308, 1.0e308),
      (0.0 / 0.0, 1.0),
      (0.0, 1.0 / 0.0),
    ] {
    let rejected = try {
      ignore(
        plan.visit_grid(start, step, 3, fn(row) {
          calls.push(row.tdb)
          true
        }),
      )
      false
    } catch {
      InvalidTime => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(calls.length(), 0)
  assert_eq(plan.state(-1.0e308), zero_state())
  assert_eq(plan.state(1.0e308), zero_state())
}

///|
test "bound sweep allocations, retained spans, edges and result slots" {
  let kernel = Kernel::parse(@fixture.little())
  let base = PlanLimits::default()
  for
    limits in [
      { ..base, max_spans: 2, },
      { ..base, max_descriptors: 38, },
      { ..base, max_edge_visits: 1, },
    ] {
    let refused = try {
      ignore(kernel.plan(499, 0, -30.0, 30.0, limits~))
      false
    } catch {
      LimitExceeded(_) => true
      _ => false
    }
    assert_true(refused)
  }
  let limited = kernel.plan(399, 0, 0.0, 0.0, limits={
    ..base,
    max_samples: 3,
    max_edge_visits: 3,
  })
  for times in [[0.0, 0.0], [0.0, 0.0, 0.0, 0.0]] {
    let refused = try {
      ignore(limited.sample(times))
      false
    } catch {
      LimitExceeded(_) => true
      _ => false
    }
    assert_true(refused)
  }
  assert_eq(limited.states([0.0])[0], kernel.state(399, 0, 0.0))
}

///|
test "joint coverage counts endpoints and reuses the same edge across legs" {
  let kernel = plan_fixture_edges([(0, -30.0, 0.0), (2, 0.0, 30.0)])
  let group = kernel.plan_group(
    [
      { target: 10, observer: 0, frame: 1, },
      { target: 399, observer: 0, frame: 1, },
      { target: 3, observer: 0, frame: 1, },
      { target: 800, observer: 0, frame: 1, },
    ],
    -40.0,
    40.0,
  )
  assert_eq(group.at_least(3).spans(), [TimeSpan::new(0.0, 0.0)])
  assert_eq(group.at_least(2).spans(), [TimeSpan::new(-30.0, 30.0)])
  assert_eq(group.at_least(4).length(), 0)
  let cols = group.plans()
  let rows = group.sample([-30.0, 0.0, 1.0, 30.0, 40.0])
  assert_eq(rows[1].evaluated_segments, 3)
  assert_eq(rows[2].evaluated_segments, 2)
  assert_eq(rows[4].evaluated_segments, 0)
  for row in rows {
    for i, col in cols {
      if col.coverage().contains(row.tdb) {
        guard row.results[i] is Ok(value) else {
          fail("expected planned column")
        }
        assert_eq(value, col.state(row.tdb))
      } else {
        assert_true(row.results[i] is Err(_))
      }
    }
  }
}

///|
fn expect_center_cycle(
  action : () -> Unit raise EphemError,
  node : Int32,
) -> Unit raise {
  let rejected = try {
    action()
    false
  } catch {
    CenterCycle(id) => id == node
    _ => false
  }
  assert_true(rejected)
}

///|
test "distinct entrances into one cycle cannot produce an order-dependent state" {
  for input in [@fixture.little(), @fixture.big()] {
    let kernel = Kernel::parse(input)
    let directory = drive_directory(input)
    let instant = TdbInstant::seconds(0.0)
    for (a, b) in [(901, 902), (902, 901)] {
      expect_center_cycle(
        fn() raise EphemError { ignore(kernel.state(a, b, 0.0)) },
        a,
      )
      expect_center_cycle(
        fn() raise EphemError { ignore(kernel.precise_motion(a, b, instant)) },
        a,
      )
      expect_center_cycle(
        fn() raise EphemError { ignore(kernel.decompose(a, b, 0.0)) },
        a,
      )
      expect_center_cycle(
        fn() raise EphemError { ignore(directory.plan_state(a, b, 0.0)) },
        a,
      )
      let plan = kernel.plan(a, b, -1.0, 1.0)
      assert_eq(plan.coverage().length(), 0)
      assert_eq(plan.gaps().spans(), [plan.horizon()])
      assert_true(plan.sample([0.0])[0].result is Err(CenterCycle(_)))
      assert_eq(kernel.state(a, a, 0.0), zero_state())
      assert_eq(kernel.plan(a, a, -1.0, 1.0).state(0.0), zero_state())
    }
  }
}

///|
test "a shared center before a cycle remains usable and antisymmetric" {
  let input = @fixture.little()
  let bytes = input.to_array()
  let offset = (i32(input, 76, false) - 1) * 1024 + 24
  // Direct both child segments (targets 2000 and 2001) through 901.
  for i in [11, 12] {
    replace_i32(bytes, offset + i * 40 + 20, 901)
  }
  let kernel = Kernel::parse(Bytes::from_array(bytes))
  let forward = kernel.state(2000, 2001, 0.0)
  let reverse = kernel.state(2001, 2000, 0.0)
  assert_eq(add_state(forward, reverse, 1.0), zero_state())
  let plan = kernel.plan(2000, 2001, -1.0, 1.0)
  assert_eq(plan.state(0.0), forward)
  assert_eq(kernel.decompose(2000, 2001, 0.0).ancestor, 901)
  assert_eq(kernel.state(2000, 901, 0.0), kernel.segment_state(11, 0.0))
  expect_center_cycle(
    fn() raise EphemError { ignore(kernel.state(2000, 902, 0.0)) },
    901,
  )
}

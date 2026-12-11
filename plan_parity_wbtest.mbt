///|
fn compare_planned_row(
  kernel : Kernel,
  plan : QueryPlan,
  tdb : Double,
  result : Result[State, EphemError],
) -> Unit raise {
  let (target, observer, frame) = plan.bodies()
  let direct = Ok(kernel.state(target, observer, tdb, frame~)) catch {
    error => Err(error)
  }
  match (direct, result) {
    (Ok(a), Ok(b)) => {
      assert_eq(a, b)
      assert_true(plan.coverage().contains(tdb))
    }
    (Err(NoSegment(a)), Err(NoSegment(b)))
    | (Err(FrameMismatch(a)), Err(FrameMismatch(b)))
    | (Err(CenterCycle(a)), Err(CenterCycle(b))) => assert_eq(a, b)
    (Err(LimitExceeded(a)), Err(LimitExceeded(b)))
    | (Err(Unsupported(a)), Err(Unsupported(b))) => assert_eq(a, b)
    (Err(Malformed(i, a)), Err(Malformed(j, b))) => {
      assert_eq(i, j)
      assert_eq(a, b)
    }
    _ =>
      fail(
        "different scalar and planned result at \{tdb} for \{target} against \{observer}",
      )
  }
}

///|
test "descending and ascending sweeps over singletons and consecutive doubles" {
  let low = 0.9999999999999999
  let high = 1.0000000000000002
  for
    (start, end) in [
      (low, low),
      (low, 1.0),
      (1.0, 1.0),
      (1.0, high),
      (high, high),
    ] {
    let kernel = plan_fixture_edges([(4, start, end)])
    let plan = kernel.plan(499, 0, low, high)
    for row in plan.sample([low, 1.0, high, 1.0, low, high, high]) {
      compare_planned_row(kernel, plan, row.tdb, row.result)
      assert_eq(plan.locate(row.tdb).window.contains(row.tdb), true)
    }
  }
}

///|
test "time-varying centers, graph cycles and depth limits match scalar routes" {
  let source = @fixture.little()
  let offset = (i32(source, 76, false) - 1) * 1024 + 24
  let mut seed = 2026
  let choose = fn(n : Int32) {
    seed = (seed * 887 + 433) % 65521
    seed % n
  }
  let epochs = [
    -30.0, -18.0, -5.0, -1.0, -0.0000000000000001, 0.0, 0.0000000000000001, 1.0,
    5.0, 18.0, 30.0,
  ]
  for round in 0..<14 {
    let bytes = source.to_array()
    for i in 11..<25 {
      let at = offset + i * 40
      let first = choose(epochs.length())
      let last = first + choose(epochs.length() - first)
      replace_f64(bytes, at, epochs[first])
      replace_f64(bytes, at + 8, epochs[last])
      replace_i32(bytes, at + 16, 41 + choose(5))
      replace_i32(bytes, at + 20, 40 + choose(6))
      replace_i32(bytes, at + 24, if choose(7) == 0 { 17 } else { 1 })
    }
    let depth = 1 + round % 6
    let kernel = Kernel::parse(
      Bytes::from_array(bytes),
      limits=small_limits(chain=depth),
    )
    let requests : Array[StateRequest] = []
    for a in 40..<46 {
      for b in 40..<46 {
        requests.push({ target: a, observer: b, frame: 1, })
      }
    }
    let group = kernel.plan_group(requests, -30.0, 30.0)
    let plans = group.plans()
    let times = epochs.copy()
    for t in [-29.0, -10.0, -2.0, -0.5, 0.5, 2.0, 10.0, 29.0] {
      times.push(t)
    }
    let rows = group.sample(times)
    let counts = Array::make(times.length(), 0)
    for (i, plan) in plans.iter2() {
      let individual = kernel.plan(
        requests[i].target,
        requests[i].observer,
        -30.0,
        30.0,
      )
      assert_eq(plan.spans(), individual.spans())
      for j, row in rows {
        let r = row.results[i]
        compare_planned_row(kernel, plan, row.tdb, r)
        if r is Ok(_) {
          counts[j] += 1
        }
      }
    }
    for threshold in [1, 6, 12, 24, 36] {
      let window = group.at_least(threshold)
      for j, t in times {
        assert_eq(window.contains(t), counts[j] >= threshold)
      }
    }
  }
}

///|
test "mutating every exported route and segment view cannot change future results" {
  let kernel = Kernel::parse(@fixture.big())
  let requests : Array[StateRequest] = [
    { target: 399, observer: 10, frame: 1, },
  ]
  let plan = kernel.plan_group(requests, -30.0, 30.0)
  let columns = plan.plans()
  let col = columns[0]
  let baseline = kernel.state(399, 10, 0.0)
  requests.clear()
  columns.clear()
  let entries = col.spans()
  guard entries[0].route is Some(a) && col.locate(0.0).route is Some(b) else {
    fail("route")
  }
  a.target_segments[0] = 1234567
  a.observer_segments.clear()
  b.target_segments.clear()
  b.observer_segments[0] = -1
  entries.clear()
  kernel.segment_visibility(3).shadowed.clear()
  kernel.segments().clear()
  kernel.effective_segments(399, -30.0, 30.0).clear()
  col.coverage().spans().clear()
  col.required_segments(col.coverage()).clear()
  plan.sample_at(0.0).results.clear()
  assert_eq(col.state(0.0), baseline)
  assert_eq(kernel.state(399, 10, 0.0), baseline)
  assert_eq(plan.plans().length(), 1)
  assert_eq(col.required_segments(col.coverage()), [2, 1, 0])
  assert_eq(kernel.segment_visibility(3).shadowed.length(), 1)
  assert_true(plan.at_least(1).contains(0.0))
  guard plan.sample_at(0.0).results[0] is Ok(actual) else {
    fail("expected intact sample")
  }
  assert_eq(actual, baseline)
}

///|
test "a malformed earlier edge retains scalar error order before a frame gap" {
  let data = @fixture.little()
  let bytes = data.to_array()
  let at = (i32(data, 76, false) - 1) * 1024 + 24 + 6 * 40
  let start = i32(data, at + 32, false)
  replace_f64(bytes, (start + 1) * 8, 0.0 / 0.0)
  let kernel = Kernel::parse(Bytes::from_array(bytes))
  let plan = kernel.plan(801, 0, -30.0, 30.0)
  assert_eq(plan.locate(-30.0).gap, Some(WrongFrame(5, 17)))
  assert_true(plan.locate(-30.0).route is None)
  assert_eq(plan.coverage().length(), 0)
  assert_eq(plan.required_segments(TimeWindows::from_spans([plan.horizon()])), [])
  let bad = plan.sample([-30.0, 20.0])
  compare_planned_row(kernel, plan, -30.0, bad[0].result)
  compare_planned_row(kernel, plan, 20.0, bad[1].result)
  assert_true(bad[0].result is Err(Malformed(_, _)))
  assert_true(bad[1].result is Err(FrameMismatch(17)))
}

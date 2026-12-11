///|
test "explicit endpoint truth table for all interval operations" {
  let intervals : Array[TimeSpan] = []
  for first in 0..<4 {
    for last in first..<4 {
      for start_closed in [false, true] {
        for end_closed in [false, true] {
          if first < last || (start_closed && end_closed) {
            intervals.push(
              TimeSpan::new(
                first.to_double(),
                last.to_double(),
                start_closed~,
                end_closed~,
              ),
            )
          }
        }
      }
    }
  }
  let horizon = TimeSpan::new(-1.0, 4.0)
  for x in intervals {
    let left = TimeWindows::from_spans([x])
    for y in intervals {
      let right = TimeWindows::from_spans([y])
      let both = left.intersection(right)
      let either = left.union(right)
      let diff = left.difference(right)
      let missing = either.complement(horizon)
      let joined = TimeWindows::from_spans([y, x, y])
      assert_eq(either.spans(), joined.spans())
      assert_eq(both.spans(), left.clip(y).spans())
      assert_eq(diff.length() == 0, right.covers(x))
      for i in -2..<9 {
        let t = i.to_double() / 2.0
        let a = x.contains(t)
        let b = y.contains(t)
        assert_eq(both.contains(t), a && b)
        assert_eq(either.contains(t), a || b)
        assert_eq(diff.contains(t), a && !b)
        assert_eq(missing.contains(t), !a && !b)
      }
    }
  }
}

///|
test "a single blocker can span multiple components and preserve both open edges" {
  let pieces = [
    TimeSpan::new(0.0, 1.0),
    TimeSpan::new(2.0, 3.0),
    TimeSpan::new(4.0, 5.0),
  ]
  let free = TimeWindows::from_spans(pieces)
  pieces.clear()
  let blocked = TimeWindows::from_spans([
    TimeSpan::new(0.5, 4.5, start_closed=false, end_closed=false),
  ])
  assert_eq(free.difference(blocked).spans(), [
    TimeSpan::new(0.0, 0.5),
    TimeSpan::new(4.5, 5.0),
  ])
  let result = free.spans()
  result.clear()
  assert_eq(free.length(), 3)
  assert_eq(free.with_margins(0.5, 0.5).spans(), [
    TimeSpan::new(0.5, 0.5),
    TimeSpan::new(2.5, 2.5),
    TimeSpan::new(4.5, 4.5),
  ])
  assert_eq(blocked.with_margins(2.0, 2.0).length(), 0)
}

///|
test "open singletons, inverted windows and lost look-ahead margins fail" {
  for
    (low, high, closed) in [
      (1.0, 1.0, false),
      (2.0, 1.0, true),
      (0.0, 1.0 / 0.0, true),
      (0.0 / 0.0, 0.0, true),
    ] {
    let refused = try {
      ignore(TimeSpan::new(low, high, end_closed=closed))
      false
    } catch {
      InvalidTime => true
      _ => false
    }
    assert_true(refused)
  }
  let schedule = TimeWindows::from_spans([TimeSpan::new(1.0e20, 2.0e20)])
  let rejected = try {
    ignore(schedule.with_margins(0.0, 1.0))
    false
  } catch {
    InvalidTime => true
    _ => false
  }
  assert_true(rejected)
  assert_true(!schedule.contains(0.0 / 0.0))
}

///|
test "many eclipsing descriptors agree with independent highest-index scan" {
  let data = @fixture.little()
  let source = data.to_array()
  let summaries = (i32(data, 76, false) - 1) * 1024 + 24
  let mut seed = 17
  for _round in 0..<16 {
    let bounds : Array[(Int32, Double, Double)] = []
    let bytes = source.copy()
    for index in 11..<25 {
      seed = (seed * 997 + 17) % 65537
      let low = seed % 61 - 30
      seed = (seed * 997 + 17) % 65537
      let high = low + seed % (31 - low)
      let at = summaries + index * 40
      replace_i32(bytes, at + 16, 42)
      replace_f64(bytes, at, low.to_double())
      replace_f64(bytes, at + 8, high.to_double())
      bounds.push((index, low.to_double(), high.to_double()))
    }
    let kernel = Kernel::parse(Bytes::from_array(bytes))
    let plan = kernel.plan(42, 0, -31.0, 31.0)
    let windows = kernel.effective_segments(42, -31.0, 31.0)
    for i in -62..<63 {
      let epoch = i.to_double() / 2.0
      let mut expected = None
      for (index, low, high) in bounds {
        if low <= epoch && epoch <= high {
          expected = Some(index)
        }
      }
      let mut observed = None
      for w in windows {
        if w.window.contains(epoch) {
          assert_true(observed is None)
          observed = Some(w.segment)
        }
      }
      assert_eq(observed, expected)
      if expected is Some(index) {
        guard plan.locate(epoch).route is Some(route) else {
          fail("missing segment")
        }
        assert_eq(route.target_segments, [index])
        assert_eq(plan.state(epoch), kernel.segment_state(index, epoch))
      } else {
        assert_true(plan.locate(epoch).gap is Some(Disconnected(42, 0)))
      }
    }
  }
}

///|
test "a later central-body change affects descendants without touching their own descriptors" {
  let data = @fixture.little()
  let bytes = data.to_array()
  let at = (i32(data, 76, false) - 1) * 1024 + 24 + 4 * 40
  replace_i32(bytes, at + 16, 3)
  replace_i32(bytes, at + 20, 10)
  let kernel = Kernel::parse(Bytes::from_array(bytes))
  let plan = kernel.plan(399, 0, -30.0, 30.0)
  assert_eq(plan.spans().length(), 3)
  assert_eq(plan.usage(2).spans(), [plan.horizon()])
  assert_eq(plan.usage(0).spans(), [TimeSpan::new(-10.0, 10.0)])
  for t in [-30.0, -10.0, 0.0, 10.0, 30.0] {
    assert_eq(plan.state(t), kernel.state(399, 0, t))
  }
}

///|
fn read_span(input : Bytes, request : RangeRequest) -> Bytes {
  input[request.offset:request.offset + request.length].to_owned()
}

///|
fn drive_directory(input : Bytes) -> RangeDirectory raise EphemError {
  let reader = DirectoryReader::new(input.length())
  while reader.next_request() is Some(req) {
    reader.supply(req, read_span(input, req))
  }
  reader.finish()
}

///|
fn rejected_range_operation(op : () -> Unit raise EphemError) -> Bool {
  try {
    op()
    false
  } catch {
    _ => true
  }
}

///|
test "range adapters match all independent CSPICE fixtures and either byte order" {
  for data in [@fixture.big(), @fixture.little()] {
    let full = Kernel::parse(data)
    let mut calls = 0L
    let mut total = 0L
    let policy = { block_bytes: 31, max_entries: 2, cache_bytes: 4096, }
    let source = RangeKernel::open(
      data.length(),
      fn(off, n) raise EphemError {
        require(off / 31 == (off + n - 1) / 31, off, "crossed block boundary")
        calls += 1L
        total += n.to_int64()
        data[off:off + n].to_owned()
      },
      policy~,
    )
    assert_eq(source.segments(), full.segments())
    let queries = []
    let answers = []
    for (segment, target, observer, frame, tdb, expected) in @fixture.samples() {
      let state = if segment < 0 {
        queries.push(Relative(target, observer, tdb, frame))
        source.state(target, observer, tdb, frame~)
      } else {
        queries.push(Direct(segment, tdb))
        source.segment_state(segment, tdb)
      }
      answers.push(state)
      let p = state.position
      let v = state.velocity
      for i, actual in [p.x, p.y, p.z, v.x, v.y, v.z] {
        near(actual, expected[i])
      }
    }
    assert_eq(source.states(queries), answers)
    let stats = source.stats()
    assert_eq(stats.reads, calls)
    assert_eq(stats.accepted_bytes, total)
    assert_eq(stats.metadata_bytes + stats.record_bytes, total)
    assert_true(stats.cached_records <= 2 && stats.evictions > 0L)
  }
}

///|
test "header short delivery retries but malformed metadata never produces a partial directory" {
  let input = @fixture.little()
  let reader = DirectoryReader::new(input.length())
  guard reader.next_request() is Some(req) else { fail("header expected") }
  assert_true(
    rejected_range_operation(fn() raise EphemError { reader.supply(req, b"") }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      reader.supply({ ..req, offset: 1, }, read_span(input, req))
    }),
  )
  assert_eq(reader.next_request(), Some(req))
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(reader.finish()) }),
  )
  reader.supply(req, read_span(input, req))
  guard reader.next_request() is Some(page) else { fail("summary expected") }
  let damaged = read_span(input, page).to_array()
  replace_f64(damaged, 16, 7.25)
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      reader.supply(page, Bytes::from_array(damaged))
    }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      ignore(reader.next_request())
    }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(reader.finish()) }),
  )
}

///|
test "directory construction cannot fetch even the first coefficient and handles a trimmed tail" {
  let input = @fixture.little()
  let size = (i32(input, 84, false) - 1) * 8
  let kernel = Kernel::parse(input)
  let mut reading_metadata = true
  let logs = []
  let read = fn(off : Int32, len : Int32) -> Bytes raise EphemError {
    require(off >= 0 && off <= size - len, off, "past EOF")
    if reading_metadata {
      for s in kernel.segments {
        if s.layout is Some(_) {
          require(
            off + len <= (s.start - 1) * 8 || off >= (s.stop - 4) * 8,
            off,
            "eager coefficient read",
          )
        }
      }
    }
    logs.push((off, len))
    input[off:off + len].to_owned()
  }
  let source = RangeKernel::open(size, read)
  assert_eq(source.stats().record_bytes, 0L)
  assert_eq(source.directory().file_size(), size)
  reading_metadata = false
  logs.clear()
  assert_eq(source.state(801, 800, 0.0), kernel.segment_state(6, 0.0))
  assert_eq(logs, [((925 - 1 + 14) * 8, 112)])
  let before = source.stats()
  for
    query in [
      Relative(700, 0, 0.0, 1),
      Relative(800, 0, 0.0, 1),
      Relative(901, 0, 0.0, 1),
      Direct(0, 31.0),
    ] {
    assert_true(
      rejected_range_operation(fn() raise EphemError {
        ignore(source.states([query]))
      }),
    )
  }
  assert_eq(source.stats(), before)
  assert_eq(source.state(0, 0, 0.0), zero_state())
  assert_eq(source.stats(), before)
}

///|
test "a sparse 1 GiB address space reads exactly header summary names trailer and final record" {
  let data = @fixture.little()
  let a = data.to_array()
  let start = 1073741824
  let size = start + 46 * 8
  let summary = 3072
  replace_i32(a, 80, 4)
  replace_i32(a, 84, size / 8 + 1)
  replace_f64(a, summary, 0.0)
  replace_f64(a, summary + 16, 1.0)
  replace_i32(a, summary + 24 + 32, start / 8 + 1)
  replace_i32(a, summary + 24 + 36, size / 8)
  let prefix = Bytes::from_array(a)
  let read = fn(off : Int32, n : Int32) -> Bytes raise EphemError {
    if off >= start && off <= size - n {
      let rel = off - start + 5120
      return data[rel:rel + n].to_owned()
    }
    require(
      off >= 0 && off <= 4136 - n,
      off,
      "host received an unplanned address",
    )
    prefix[off:off + n].to_owned()
  }
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      ignore(RangeKernel::open(size, read))
    }),
  )
  let kernel = RangeKernel::open(size, read, limits=small_limits(bytes=size), policy={
    ..RangePolicy::default(),
    block_bytes: 37,
  })
  assert_eq(kernel.stats().metadata_bytes, 2120L)
  assert_eq(
    kernel.state(10, 0, 30.0),
    Kernel::parse(data).segment_state(0, 30.0),
  )
  assert_eq(kernel.stats().accepted_bytes, 2232L)
  assert_eq(kernel.stats().cached_bytes, 112)
}

///|
test "a transport failure or malformed polynomial does not poison a retry" {
  let bytes = @fixture.little()
  let mut mode = 0
  let kernel = RangeKernel::open(bytes.length(), fn(off, n) raise EphemError {
    if mode == 1 {
      return b""
    }
    if mode == 2 {
      return Bytes::make(n, b'\x00')
    }
    if mode == 3 {
      raise Malformed(off, "transport stopped")
    }
    bytes[off:off + n].to_owned()
  })
  for m in [1, 2, 3] {
    mode = m
    assert_true(
      rejected_range_operation(fn() raise EphemError {
        ignore(kernel.segment_state(0, 0.0))
      }),
    )
    assert_eq(kernel.stats().cached_records, 0)
  }
  mode = 0
  assert_eq(
    kernel.segment_state(0, 0.0),
    Kernel::parse(bytes).segment_state(0, 0.0),
  )
  assert_eq(kernel.stats().failed_reads, 2L)
  assert_eq(kernel.stats().cached_records, 1)
}

///|
test "LRU promotion and independent bytes and count bounds" {
  let data = @fixture.little()
  let source = RangeKernel::open(
    data.length(),
    fn(i, n) { data[i:i + n].to_owned() },
    policy={ block_bytes: 4096, cache_bytes: 224, max_entries: 7, },
  )
  for t in [-30.0, 0.0, -30.0, 30.0, -30.0, 0.0] {
    ignore(source.segment_state(0, t))
  }
  let s = source.stats()
  assert_eq(s.cache_hits, 2L)
  assert_eq(s.cache_misses, 4L)
  assert_eq(s.evictions, 2L)
  assert_eq(s.cached_records, 2)
  assert_eq(s.peak_cached_bytes, 224)
  source.clear_cache()
  assert_eq(source.stats().cached_records, 0)
  assert_eq(source.stats().cached_bytes, 0)
  assert_eq(source.stats().peak_cached_bytes, 224)
  let tiny = RangeKernel::open(
    data.length(),
    fn(i, n) { data[i:i + n].to_owned() },
    policy={ block_bytes: 1024, cache_bytes: 111, max_entries: 1, },
  )
  ignore(tiny.segment_state(0, 0.0))
  assert_eq(tiny.stats().bypasses, 1L)
  assert_eq(tiny.stats().cached_records, 0)
}

///|
test "manual plan tolerates reordered delivery and refuses duplicates, wrong ranges and gaps" {
  let data = @fixture.big()
  let directory = drive_directory(data)
  let plan = directory.plan_state(399, 0, 0.0)
  let requests = plan.pending()
  assert_eq(requests.length(), 2)
  let first = requests[0]
  let second = requests[1]
  requests.clear()
  assert_eq(plan.remaining(), 2)
  plan.supply(second, read_span(data, second))
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      plan.supply(second, read_span(data, second))
    }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      plan.supply({ ..first, length: 8, }, b"12345678")
    }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(plan.finish()) }),
  )
  assert_eq(plan.pending(), [first])
  plan.supply(first, read_span(data, first))
  assert_eq(plan.finish(), Kernel::parse(data).state(399, 0, 0.0))
  assert_eq(plan.finish(), plan.finish())
}

///|
test "batch combines contiguous records, preserves order and stages the entire window before commit" {
  let data = @fixture.little()
  let d = drive_directory(data)
  let queries = [
    Direct(0, 30.0),
    Direct(0, -30.0),
    Direct(0, 0.0),
    Direct(0, 1.0),
    Relative(0, 0, 1.0, 1),
  ]
  let plan = d.plan_queries(queries)
  assert_eq(plan.cost(), {
    queries: 5,
    evaluations: 4,
    distinct_records: 3,
    windows: 1,
    unique_bytes: 336L,
    unshared_bytes: 448L,
  })
  let window = plan.pending()[0]
  let valid = data[window.offset:window.offset + window.length].to_owned()
  let bad = valid.to_array()
  replace_f64(bad, 224 + 8, -10.0)
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      plan.supply(window, Bytes::from_array(bad))
    }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(plan.finish()) }),
  )
  assert_eq(plan.remaining(), 1)
  plan.supply(window, valid)
  assert_eq(plan.remaining(), 0)
  let kernel = Kernel::parse(data)
  assert_eq(plan.finish(), [
    kernel.segment_state(0, 30.0),
    kernel.segment_state(0, -30.0),
    kernel.segment_state(0, 0.0),
    kernel.segment_state(0, 1.0),
    zero_state(),
  ])
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      plan.supply(window, valid)
    }),
  )
}

///|
test "batch quotas reject work before fetching, cache holes split transfers" {
  let data = @fixture.little()
  let trace = []
  let source = RangeKernel::open(data.length(), fn(i, n) {
    trace.push((i, n))
    data[i:i + n].to_owned()
  })
  let qs = [Direct(0, -30.0), Direct(0, 0.0), Direct(0, 30.0), Direct(0, 29.0)]
  trace.clear()
  let budget = RangeBudget::default()
  for
    limit in [
      { ..budget, max_evaluations: 3, },
      { ..budget, max_queries: 3, },
      { ..budget, max_unique_bytes: 335L, },
      { ..budget, max_window_bytes: 111, },
    ] {
    assert_true(
      rejected_range_operation(fn() raise EphemError {
        ignore(source.states(qs, budget=limit))
      }),
    )
  }
  assert_eq(trace.length(), 0)
  ignore(source.segment_state(0, 0.0))
  trace.clear()
  let results = source.states(qs)
  assert_eq(trace, [(5120, 112), (5344, 112)])
  trace.clear()
  assert_eq(source.states(qs), results)
  assert_eq(trace.length(), 0)
  let plan = source
    .directory()
    .plan_queries(qs, budget={ ..budget, max_window_bytes: 112, })
  for window in plan.pending().rev() {
    plan.supply(
      window,
      data[window.offset:window.offset + window.length].to_owned(),
    )
  }
  assert_eq(plan.finish(), results)
}

///|
test "out of order fragments, atomic overlap rejection and the 32-bit bitmap boundary" {
  let a = RangeAssembler::new(101, 67)
  let data = Bytes::makei(67, fn(i) { i.to_byte() })
  assert_eq(a.push(132, data[31:34].to_owned()), 64)
  assert_eq(a.push(132, data[31:34].to_owned()), 64)
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      ignore(a.push(101, Bytes::make(32, b'\xff')))
    }),
  )
  assert_eq(a.remaining(), 64)
  assert_true(
    rejected_range_operation(fn() raise EphemError { ignore(a.finish()) }),
  )
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      ignore(a.push(167, b"12"))
    }),
  )
  while a.next_gap(block_bytes=7) is Some(gap) {
    assert_eq(gap.offset / 7, (gap.offset + gap.length - 1) / 7)
    let p = gap.offset - 101
    ignore(a.push(gap.offset, data[p:p + gap.length].to_owned()))
  }
  assert_eq(a.finish(), data)
  assert_eq(a.remaining(), 0)
}

///|
test "record checks retain global addresses and reject corruption hidden by a huge epoch" {
  let layout : Layout = {
    initial: 1.0e15,
    interval: 16.0,
    record_count: 4,
    record_size: 14,
    coefficient_count: 4,
  }
  validate_record_time(layout, 0, 1.0e15 + 8.0, 8.0, 8192)
  assert_true(
    rejected_range_operation(fn() raise EphemError {
      validate_record_time(layout, 0, 1.0e15 + 12.0, 8.0, 8192)
    }),
  )
  let data = @fixture.little()
  let req = drive_directory(data).plan_segment(0, 0.0).pending()[0]
  let plan = drive_directory(data).plan_segment(0, 0.0)
  let bytes = read_span(data, req).to_array()
  replace_f64(bytes, 16, 0.0 / 0.0)
  let reported = try {
    plan.supply(req, Bytes::from_array(bytes))
    -1
  } catch {
    Malformed(offset, _) => offset
    error => raise error
  }
  assert_eq(reported, req.offset + 16)
}

///|
test "a batch must not refetch a warm later window after a lower miss evicts it" {
  let data = @fixture.little()
  let baseline = Kernel::parse(data)
  let (missing, length) = baseline.record_directory(0).record_bytes(0)
  let mut restricted = false
  let source = RangeKernel::open(
    data.length(),
    fn(o, n) raise EphemError {
      require(
        !restricted || (o == missing && n == length),
        o,
        "re-read of warm window",
      )
      data[o:o + n].to_owned()
    },
    policy={ block_bytes: 65536, cache_bytes: length, max_entries: 1, },
  )
  let last = source.segment_state(0, 30.0)
  restricted = true
  let results = source.states([Direct(0, -30.0), Direct(0, 30.0)])
  assert_eq(results, [baseline.segment_state(0, -30.0), last])
  assert_eq(source.stats().cache_hits, 1L)
  assert_eq(source.stats().record_bytes, 2L * length.to_int64())
  assert_eq(source.stats().cached_records, 1)
  assert_eq(source.stats().evictions, 1L)
}

///|
test "a center-chain query must not refetch the previously cached parent" {
  let data = @fixture.big()
  let baseline = Kernel::parse(data)
  let (missing, length) = baseline.record_directory(2).record_bytes(1)
  let mut restricted = false
  let source = RangeKernel::open(
    data.length(),
    fn(o, n) raise EphemError {
      require(
        !restricted || (o == missing && n == length),
        o,
        "re-read of warm center",
      )
      data[o:o + n].to_owned()
    },
    policy={ block_bytes: 65536, cache_bytes: 512, max_entries: 1, },
  )
  ignore(source.segment_state(1, 0.0))
  restricted = true
  assert_eq(source.state(399, 0, 0.0), baseline.state(399, 0, 0.0))
  assert_eq(source.stats().cache_hits, 1L)
}

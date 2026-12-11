///|
/// Permit a two-component TDB epoch for the operations that preserve the
/// residual. Neither field is a UTC date or a Julian-day offset in disguise.
fn epoch(
  fields : Map[String, Json],
) -> @ephem.TdbInstant raise @ephem.EphemError {
  let residual = if fields.contains("residual") {
    number(fields, "residual")
  } else {
    0.0
  }
  @ephem.TdbInstant::seconds(number(fields, "tdb"), residual~)
}

///|
priv struct ResponseBudget {
  mut remaining : Int32
}

///|
fn ResponseBudget::consume(
  self : ResponseBudget,
  count : Int32,
) -> Unit raise @ephem.EphemError {
  if count < 0 || count > self.remaining {
    raise @ephem.LimitExceeded("expanded response budget")
  }
  self.remaining -= count
}

///|
fn plan_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op", "target", "observer", "frame", "start_tdb", "end_tdb"])
  let plan = kernel.plan(
    integer(fields, "target"),
    integer(fields, "observer"),
    number(fields, "start_tdb"),
    number(fields, "end_tdb"),
    frame=frame(fields),
  )
  let spans = plan.spans()
  for span in spans {
    budget.consume(1)
    if span.route is Some(route) {
      budget.consume(
        route.target_segments.length() + route.observer_segments.length(),
      )
    }
  }
  { "ok": true, "spans": Json(spans.map(route_json)) }
}

///|
fn grid_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op", "target", "observer", "frame", "tdb", "step", "count"])
  let start = number(fields, "tdb")
  let step = number(fields, "step")
  let count = integer(fields, "count")
  if count <= 0 || step == 0.0 {
    raise @ephem.Malformed(0, "grid requires positive count and nonzero step")
  }
  budget.consume(count)
  let end = start + (count - 1).to_double() * step
  if end.is_inf() || end.is_nan() {
    raise @ephem.InvalidTime
  }
  let plan = kernel.plan(
    integer(fields, "target"),
    integer(fields, "observer"),
    start.min(end),
    start.max(end),
    frame=frame(fields),
  )
  let samples = plan.sample_grid(start, step, count)
  let out : Array[Json] = []
  let mut passed = 0
  for sample in samples {
    let result = match sample.result {
      Ok(state) => {
        passed += 1
        state_json(state)
      }
      Err(err) => failure(err)
    }
    out.push({ "tdb": Json(sample.tdb), "result": result })
  }
  {
    "ok": Json(passed == count),
    "succeeded": Json(passed),
    "samples": Json(out),
  }
}

///|
fn record_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
) -> Json raise @ephem.EphemError {
  allow(fields, ["op", "segment", "tdb", "residual"])
  let loc = kernel.locate_record(integer(fields, "segment"), epoch(fields))
  let h = loc.header
  let dir = h.directory
  {
    "ok": true,
    "record": Json(h.record_index),
    "first_word": Json(h.first_word),
    "midpoint_tdb": Json(h.midpoint_tdb),
    "radius_seconds": Json(h.radius_seconds),
    "normalized": split_json(loc.normalized),
    "record_count": Json(dir.record_count),
    "degree": Json(dir.degree),
    "component_count": Json(dir.component_count),
    "interval_seconds": Json(dir.interval_seconds),
  }
}

///|
fn arc_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op", "segment", "start_tdb", "end_tdb"])
  let start = @ephem.TdbInstant::seconds(number(fields, "start_tdb"))
  let stop = @ephem.TdbInstant::seconds(number(fields, "end_tdb"))
  let segment = integer(fields, "segment")
  let a = kernel.locate_record(segment, start)
  let b = kernel.locate_record(segment, stop)
  let cost = (b.header.record_index - a.header.record_index).abs() + 1
  budget.consume(cost)
  let arc = kernel.segment_arc(segment, start, stop, max_records=cost)
  {
    "ok": true,
    "first_record": Json(arc.first_record),
    "last_record": Json(arc.last_record),
    "elapsed_seconds": split_json(arc.elapsed_seconds),
    "mean_position_km": vector(arc.mean_position),
    "mean_velocity_km_s": vector(arc.mean_velocity),
    "integrated_velocity_km": vector(arc.integrated_velocity),
    "endpoint_displacement_km": vector(arc.endpoint_displacement),
    "position_jumps_km": vector(arc.position_jumps),
  }
}

///|
fn execute(
  kernel : @ephem.Kernel,
  query : Json,
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  guard query is Object(fields) else {
    raise @ephem.Malformed(0, "query must be an object")
  }
  let op = if fields.contains("op") { text(fields, "op") } else { "state" }
  match op {
    "state" =>
      if fields.contains("segment") {
        allow(fields, ["op", "segment", "tdb"])
        state_json(
          kernel.segment_state(
            integer(fields, "segment"),
            number(fields, "tdb"),
          ),
        )
      } else {
        allow(fields, ["op", "target", "observer", "frame", "tdb"])
        state_json(
          kernel.state(
            integer(fields, "target"),
            integer(fields, "observer"),
            number(fields, "tdb"),
            frame=frame(fields),
          ),
        )
      }
    "motion" =>
      if fields.contains("segment") {
        allow(fields, ["op", "segment", "tdb", "residual"])
        motion_json(
          kernel.segment_motion(integer(fields, "segment"), epoch(fields)),
        )
      } else {
        allow(fields, ["op", "target", "observer", "frame", "tdb", "residual"])
        motion_json(
          kernel.motion(
            integer(fields, "target"),
            integer(fields, "observer"),
            epoch(fields),
            frame=frame(fields),
          ),
        )
      }
    "sightline" => {
      allow(fields, ["op", "target", "observer", "frame", "tdb"])
      let state = kernel.state(
        integer(fields, "target"),
        integer(fields, "observer"),
        number(fields, "tdb"),
        frame=frame(fields),
      )
      sightline_json(state.sightline())
    }
    "pair" => {
      allow(fields, ["op", "first", "second", "observer", "frame", "tdb"])
      let pair = kernel.angular_pair(
        integer(fields, "first"),
        integer(fields, "second"),
        integer(fields, "observer"),
        number(fields, "tdb"),
        frame=frame(fields),
      )
      {
        "ok": true,
        "first": sightline_json(pair.first),
        "second": sightline_json(pair.second),
        "separation_rad": Json(pair.separation_rad),
        "separation_rate_rad_s": Json(pair.separation_rate_rad_s),
        "position_angle_rad": Json(pair.position_angle_rad),
      }
    }
    "record" => record_query(kernel, fields)
    "plan" => plan_query(kernel, fields, budget)
    "grid" => grid_query(kernel, fields, budget)
    "arc" => arc_query(kernel, fields, budget)
    "events" => event_query(kernel, fields, budget)
    "decompose" => decompose_query(kernel, fields, budget)
    "catalog" => catalog_query(kernel, fields, budget)
    "comments" => comment_query(kernel, fields, budget)
    _ => raise @ephem.Malformed(0, "unknown operation: " + op)
  }
}

///|
fn dispatch(
  kernel : @ephem.Kernel,
  input : String,
) -> Json raise @ephem.EphemError {
  if input.length() > 4194304 {
    raise @ephem.LimitExceeded("request size")
  }
  let doc = @json.parse(
    input,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ =>
      return {
        "ok": false,
        "kind": "InvalidRequest",
        "message": "invalid JSON, depth or duplicate key",
      }
  }
  guard doc is Object(request) else {
    raise @ephem.Malformed(0, "request must be an object")
  }
  allow(request, ["queries"])
  guard field(request, "queries") is Array(items) else {
    raise @ephem.Malformed(0, "queries must be an array")
  }
  if items.length() > 4096 {
    raise @ephem.LimitExceeded("query count")
  }
  let budget : ResponseBudget = { remaining: 65536, }
  let results = items.map(fn(q) {
    let row : ResponseBudget = { remaining: budget.remaining, }
    try {
      let reply = execute(kernel, q, row)
      budget.remaining = row.remaining
      reply
    } catch {
      err => failure(err)
    }
  })
  {
    "ok": true,
    "segments": Json(kernel.segments().map(segment_json)),
    "results": Json(results),
  }
}

///|
/// Process an independent document against an existing immutable kernel.
/// Even a rejected row retains its original position in the results array.
pub fn query(kernel : @ephem.Kernel, input : String) -> String {
  let response = dispatch(kernel, input) catch { error => failure(error) }
  response.stringify()
}

///|
/// One-shot byte and JSON interface. Supplying a malformed kernel prevents
/// all requests from executing. A top-level success can contain row errors.
pub fn run(data : Bytes, input : String) -> String {
  let kernel = @ephem.Kernel::parse(data) catch {
    error => return failure(error).stringify()
  }
  query(kernel, input)
}

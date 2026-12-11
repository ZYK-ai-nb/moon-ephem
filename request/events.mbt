///|
fn event_condition(
  fields : Map[String, Json],
) -> @ephem.EventCondition raise @ephem.EphemError {
  let level = number(fields, "level")
  let kind = text(fields, "condition")
  if kind != "plane" && fields.contains("normal") {
    raise @ephem.Malformed(0, "normal requires a plane condition")
  }
  match kind {
    "range" => @ephem.RangeLevel(level)
    "radial_speed" => @ephem.RadialSpeedLevel(level)
    "plane" => {
      guard field(fields, "normal") is Array(v) && v.length() == 3 else {
        raise @ephem.Malformed(0, "normal requires three components")
      }
      let normal : @ephem.Vec3 = {
        x: real(v[0], "normal"),
        y: real(v[1], "normal"),
        z: real(v[2], "normal"),
      }
      @ephem.PlaneLevel(normal, level)
    }
    _ => raise @ephem.Malformed(0, "unknown event condition")
  }
}

///|
fn event_json(event : @ephem.EventBracket) -> Json {
  let sense = match event.sense {
    @ephem.Increasing => "increasing"
    @ephem.Decreasing => "decreasing"
    @ephem.SampledZero => "sampled_zero"
  }
  {
    "left_tdb": Json(event.left_tdb),
    "right_tdb": Json(event.right_tdb),
    "left_value": Json(event.left_value),
    "right_value": Json(event.right_value),
    "sense": Json(sense),
    "iterations": Json(event.iterations),
  }
}

///|
fn boundary_json(change : @ephem.BoundaryChange) -> Json {
  {
    "before_tdb": Json(change.before_tdb),
    "after_tdb": Json(change.after_tdb),
    "before_value": Json(change.before_value),
    "after_value": Json(change.after_value),
    "route_changed": Json(change.route_changed),
  }
}

///|
fn event_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, [
    "op", "target", "observer", "frame", "condition", "level", "normal", "start_tdb",
    "end_tdb", "step", "tolerance",
  ])
  let condition = event_condition(fields)
  let defaults = @ephem.SearchOptions::new(
    number(fields, "step"),
    number(fields, "tolerance"),
  )
  let options = { ..defaults, max_evaluations: budget.remaining, }
  let plan = kernel.plan(
    integer(fields, "target"),
    integer(fields, "observer"),
    number(fields, "start_tdb"),
    number(fields, "end_tdb"),
    frame=frame(fields),
  )
  let found = plan.search(condition, options)
  let gaps = found.gaps.spans()
  budget.consume(found.evaluations + gaps.length())
  {
    "ok": true,
    "brackets": Json(found.brackets.map(event_json)),
    "boundary_changes": Json(found.boundary_changes.map(boundary_json)),
    "gaps": Json(gaps.map(span_json)),
    "evaluations": Json(found.evaluations),
    "pieces": Json(found.pieces),
  }
}

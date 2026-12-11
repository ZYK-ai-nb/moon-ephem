///|
fn failure(error : @ephem.EphemError) -> Json {
  match error {
    @ephem.Malformed(offset, message) =>
      {
        "ok": false,
        "kind": "Malformed",
        "offset": Json(offset),
        "message": Json(message),
      }
    @ephem.Unsupported(message) =>
      { "ok": false, "kind": "Unsupported", "message": Json(message) }
    @ephem.OutOfRange(_) => { "ok": false, "kind": "OutOfRange" }
    @ephem.FrameMismatch(f) =>
      { "ok": false, "kind": "FrameMismatch", "frame": Json(f) }
    @ephem.NoSegment(body) =>
      { "ok": false, "kind": "NoSegment", "body": Json(body) }
    @ephem.CenterCycle(body) =>
      { "ok": false, "kind": "CenterCycle", "body": Json(body) }
    @ephem.LimitExceeded(reason) =>
      { "ok": false, "kind": "LimitExceeded", "message": Json(reason) }
    @ephem.InvalidTime => { "ok": false, "kind": "InvalidTime" }
  }
}

///|
fn vector(v : @ephem.Vec3) -> Json {
  Json([v.x, v.y, v.z])
}

///|
fn state_json(state : @ephem.State) -> Json {
  {
    "ok": true,
    "position_km": vector(state.position),
    "velocity_km_s": vector(state.velocity),
  }
}

///|
fn motion_json(motion : @ephem.Motion) -> Json {
  {
    "ok": true,
    "position_km": vector(motion.position),
    "velocity_km_s": vector(motion.velocity),
    "acceleration_km_s2": vector(motion.acceleration),
  }
}

///|
fn segment_json(info : @ephem.SegmentInfo) -> Json {
  {
    "name": Json(info.name),
    "start_tdb": Json(info.start_tdb),
    "end_tdb": Json(info.end_tdb),
    "target": Json(info.target),
    "center": Json(info.center),
    "frame": Json(info.frame),
    "type": Json(info.data_type),
  }
}

///|
fn span_json(span : @ephem.TimeSpan) -> Json {
  {
    "start_tdb": Json(span.start_tdb),
    "end_tdb": Json(span.end_tdb),
    "start_closed": Json(span.start_closed),
    "end_closed": Json(span.end_closed),
  }
}

///|
fn gap_json(gap : @ephem.CoverageGap) -> Json {
  match gap {
    @ephem.Disconnected(a, b) =>
      {
        "kind": "Disconnected",
        "target_root": Json(a),
        "observer_root": Json(b),
      }
    @ephem.Cycle(body) => { "kind": "CenterCycle", "body": Json(body) }
    @ephem.DepthLimit => { "kind": "DepthLimit" }
    @ephem.WrongFrame(segment, id) =>
      { "kind": "FrameMismatch", "segment": Json(segment), "frame": Json(id) }
    @ephem.UnavailableType(segment, kind) =>
      { "kind": "Unsupported", "segment": Json(segment), "type": Json(kind) }
  }
}

///|
fn route_json(span : @ephem.PlanSpan) -> Json {
  match (span.route, span.gap) {
    (Some(path), _) =>
      {
        "window": span_json(span.window),
        "ancestor": Json(path.ancestor),
        "target_segments": Json(path.target_segments),
        "observer_segments": Json(path.observer_segments),
      }
    (_, Some(gap)) => { "window": span_json(span.window), "gap": gap_json(gap) }
    _ => abort("internal plan invariant")
  }
}

///|
fn sightline_json(line : @ephem.Sightline) -> Json {
  {
    "ok": true,
    "unit": vector(line.direction.unit),
    "unit_rate_s": vector(line.unit_rate),
    "range_km": Json(line.range_km),
    "range_rate_km_s": Json(line.range_rate_km_s),
    "transverse_km_s": Json(line.transverse_km_s),
    "angular_rate_rad_s": Json(line.angular_rate_rad_s),
    "longitude_rad": Json(line.direction.longitude),
    "latitude_rad": Json(line.direction.latitude),
    "longitude_rate_rad_s": Json(line.longitude_rate),
    "latitude_rate_rad_s": Json(line.latitude_rate),
  }
}

///|
fn split_json(value : @ephem.SplitValue) -> Json {
  Json([value.high, value.low])
}

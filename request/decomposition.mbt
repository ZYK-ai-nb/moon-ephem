///|
fn term_json(term : @ephem.StateTerm) -> Json {
  let header = term.location.header
  let dir = header.directory
  {
    "target": Json(dir.segment.target),
    "center": Json(dir.segment.center),
    "segment": Json(dir.segment_index),
    "name": Json(dir.segment.name),
    "type": Json(dir.segment.data_type),
    "record": Json(header.record_index),
    "degree": Json(dir.degree),
    "byte_offset": Json((header.first_word - 1) * 8),
    "byte_length": Json(dir.record_words * 8),
    "normalized": split_json(term.location.normalized),
    "position_km": vector(term.state.position),
    "velocity_km_s": vector(term.state.velocity),
  }
}

///|
fn decompose_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op", "target", "observer", "tdb", "frame"])
  let legs = kernel.decompose(
    integer(fields, "target"),
    integer(fields, "observer"),
    number(fields, "tdb"),
    frame=frame(fields),
  )
  budget.consume(legs.target_leg.length() + legs.observer_leg.length())
  {
    "ok": true,
    "ancestor": Json(legs.ancestor),
    "target_leg": Json(legs.target_leg.map(term_json)),
    "observer_leg": Json(legs.observer_leg.map(term_json)),
    "target_to_ancestor": state_json(legs.target_to_ancestor),
    "observer_to_ancestor": state_json(legs.observer_to_ancestor),
    "relative": state_json(legs.relative),
  }
}

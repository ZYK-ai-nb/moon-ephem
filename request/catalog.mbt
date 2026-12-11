///|
fn inventory_json(entry : @ephem.TargetSummary) -> Json {
  {
    "target": Json(entry.target),
    "centers": Json(entry.centers),
    "frames": Json(entry.frames),
    "types": Json(entry.data_types),
    "segments": Json(entry.segment_indices),
    "coverage": Json(entry.descriptor_coverage.spans().map(span_json)),
    "stored_words": Json(entry.stored_words),
  }
}

///|
fn catalog_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op"])
  let layout = kernel.file_layout()
  let entries = kernel.catalog()
  for entry in entries {
    budget.consume(1 + entry.segment_indices.length())
  }
  {
    "ok": true,
    "internal_name": Json(layout.internal_name),
    "big_endian": Json(layout.big_endian),
    "length_bytes": Json(layout.length_bytes),
    "first_free_word": Json(layout.first_free_word),
    "first_summary": Json(layout.first_summary),
    "last_summary": Json(layout.last_summary),
    "comment_pages": Json(layout.comment_pages),
    "trailing_bytes": Json(layout.trailing_bytes),
    "targets": Json(entries.map(inventory_json)),
  }
}

///|
fn comment_query(
  kernel : @ephem.Kernel,
  fields : Map[String, Json],
  budget : ResponseBudget,
) -> Json raise @ephem.EphemError {
  allow(fields, ["op"])
  let comments = kernel.comments()
  let out : Array[Json] = []
  for line in comments {
    budget.consume(1 + line.text.length() / 128)
    out.push({
      "number": Json(line.number),
      "offset": Json(line.offset),
      "text": Json(line.text),
    })
  }
  { "ok": true, "lines": Json(out) }
}

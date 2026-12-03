///|
fn integer(fields : Map[String, Json], name : String) -> Int32 raise {
  guard fields.get(name) is Some(Number(n, ..)) &&
    n >= -2147483648.0 &&
    n <= 2147483647.0 else {
    raise @ephem.Malformed(0, "request requires Int32: " + name)
  }
  let value = n.to_int()
  guard value.to_double() == n else {
    raise @ephem.Malformed(0, "request requires integer: " + name)
  }
  value
}

///|
fn vector(v : @ephem.Vec3) -> Json {
  Json([v.x, v.y, v.z])
}

///|
/// A byte buffer and JSON request; all orbital evaluation remains in MoonBit.
pub fn run(data : Bytes, input : String) -> String {
  try {
    let kernel = @ephem.Kernel::parse(data)
    guard @json.parse(input, reject_duplicate_keys=true) is Object(request) else {
      raise @ephem.Malformed(0, "request must be an object")
    }
    guard request.get("queries") is Some(Array(queries)) else {
      raise @ephem.Malformed(0, "queries must be an array")
    }
    let results : Array[Json] = []
    for query in queries {
      let result = try {
        guard query is Object(fields) else {
          raise @ephem.Malformed(0, "query must be an object")
        }
        guard fields.get("tdb") is Some(Number(tdb, ..)) else {
          raise @ephem.InvalidTime
        }
        let state = if fields.contains("segment") {
          kernel.segment_state(integer(fields, "segment"), tdb)
        } else {
          let frame = if fields.contains("frame") {
            integer(fields, "frame")
          } else {
            1
          }
          kernel.state(
            integer(fields, "target"),
            integer(fields, "observer"),
            tdb,
            frame~,
          )
        }
        (
          {
            "ok": Json(true),
            "position_km": vector(state.position),
            "velocity_km_s": vector(state.velocity),
          } : Json)
      } catch {
        @ephem.Malformed(offset, message) =>
          (
            {
              "ok": Json(false),
              "kind": Json("Malformed"),
              "offset": Json(offset),
              "message": Json(message),
            } : Json)
        @ephem.Unsupported(message) =>
          (
            {
              "ok": Json(false),
              "kind": Json("Unsupported"),
              "message": Json(message),
            } : Json)
        @ephem.FrameMismatch(frame) =>
          (
            {
              "ok": Json(false),
              "kind": Json("FrameMismatch"),
              "frame": Json(frame),
            } : Json)
        @ephem.CenterCycle(body) =>
          (
            {
              "ok": Json(false),
              "kind": Json("CenterCycle"),
              "body": Json(body),
            } : Json)
        @ephem.NoSegment(body) =>
          (
            { "ok": Json(false), "kind": Json("NoSegment"), "body": Json(body) } :
            Json)
        @ephem.OutOfRange(_) =>
          ({ "ok": Json(false), "kind": Json("OutOfRange") } : Json)
        @ephem.LimitExceeded(message) =>
          (
            {
              "ok": Json(false),
              "kind": Json("LimitExceeded"),
              "message": Json(message),
            } : Json)
        _ => ({ "ok": Json(false), "kind": Json("InvalidTime") } : Json)
      }
      results.push(result)
    }
    let segments = kernel
      .segments()
      .map(fn(info) {
        (
          {
            "name": Json(info.name),
            "start_tdb": Json(info.start_tdb),
            "end_tdb": Json(info.end_tdb),
            "target": Json(info.target),
            "center": Json(info.center),
            "frame": Json(info.frame),
            "type": Json(info.data_type),
          } : Json)
      })
    (
      { "ok": Json(true), "segments": Json(segments), "results": Json(results) } :
      Json).stringify()
  } catch {
    @ephem.Malformed(offset, message) =>
      (
        {
          "ok": Json(false),
          "kind": Json("Malformed"),
          "offset": Json(offset),
          "message": Json(message),
        } : Json).stringify()
    @ephem.Unsupported(message) =>
      (
        {
          "ok": Json(false),
          "kind": Json("Unsupported"),
          "message": Json(message),
        } : Json).stringify()
    @ephem.LimitExceeded(message) =>
      (
        {
          "ok": Json(false),
          "kind": Json("LimitExceeded"),
          "message": Json(message),
        } : Json).stringify()
    _ =>
      ({ "ok": Json(false), "kind": Json("InvalidRequest") } : Json).stringify()
  }
}

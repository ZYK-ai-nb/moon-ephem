///|
fn checked_rows(payload : String) -> Array[Json] raise {
  let out = @json.parse(run(@fixture.little(), payload))
  guard out is Object(fields) && fields.get("results") is Some(Array(rows)) else {
    fail("expected ordered result rows")
  }
  rows
}

///|
test "decimal source is authoritative even for JS-hosted requests" {
  for
    (raw, want) in [
      ("399.0000000000000001", None),
      ("39900e-2", Some(399)),
      ("-0e9999", Some(0)),
      ("0.0000000000000000000000000001", None),
      ("2147483647.0", Some(2147483647)),
      ("-2147483648", Some(-2147483648)),
      ("2147483648", None),
      ("-2147483649", None),
      ("-2.1474836480000e9", Some(-2147483648)),
      ("1e-400", None),
    ] {
    assert_eq(decimal_id(raw), want)
  }
  let rows = checked_rows(
    (
      #|{"queries":[{"target":399.0000000000000001,"observer":0,"tdb":0},{"segment":0,"tdb":1e-400},{"target":39900e-2,"observer":0,"tdb":0}]}
    ),
  )
  for i, row in rows {
    guard row is Object(fields) else { fail("missing row") }
    assert_eq(fields.get("ok"), Some(Json(i == 2)))
  }
}

///|
test "a zero time can exceed the integer token limit without masking underflow" {
  let zeros = String::make(4097, '0')
  let time = "-0." + zeros
  let prefix = "{\"target\":399,\"observer\":0,\"tdb\":"
  let queries = [
    prefix + time + "E+123}",
    prefix + time + "1e-5}",
    "{\"target\":399,\"observer\":" + time + ",\"tdb\":0}",
    prefix + "0}",
  ]
  let rows = checked_rows("{\"queries\":[" + queries.join(",") + "]}")
  guard rows is [zero, Object(underflow), Object(overlong_id), control] else {
    fail("expected four ordered replies")
  }
  assert_eq(zero, control)
  guard control is Object(state) else { fail("expected a state") }
  assert_eq(state.get("ok"), Some(Json(true)))
  assert_eq(underflow.get("kind"), Some(Json("InvalidTime")))
  assert_eq(overlong_id.get("kind"), Some(Json("Malformed")))
}

///|
test "budget is committed only for completed replies, including gap samples" {
  let rows = checked_rows(
    (
      #|{"queries":[{"op":"grid","target":1.01,"observer":0,"tdb":0,"step":1,"count":65536},{"op":"grid","target":399,"observer":0,"tdb":30,"step":1,"count":2},{"op":"decompose","target":399,"observer":3,"tdb":0}]}
    ),
  )
  guard rows[0] is Object(bad) &&
    rows[1] is Object(grid) &&
    rows[2] is Object(edge) else {
    fail("missing replies")
  }
  assert_eq(bad.get("kind"), Some(Json("Malformed")))
  assert_eq(grid.get("succeeded"), Some(Json(1)))
  assert_eq(edge.get("ancestor"), Some(Json(3)))
  guard edge.get("target_leg") is Some(Array(terms)) && terms.length() == 1 else {
    fail("wrong magnitude path")
  }
}

///|
test "document failures never silently drop a suffix or accept duplicate members" {
  for
    text in [
      "{\"queries\":[],\"queries\":[]}", "{\"queries\":[{\"target\":399,\"target\":0}]}",
      "{\"queries\":[]} {}", "{\"queries\":[", "{\"queries\":[],\"quiet\":true}",
    ] {
    let doc = @json.parse(run(@fixture.big(), text))
    guard doc is Object(fields) else { fail("missing document") }
    assert_eq(fields.get("ok"), Some(Json(false)))
    assert_true(!fields.contains("results"))
  }
}

///|
/// One relative state, or one raw segment state. The directory identifies the
/// necessary edges first. Each incoming record is reduced to a six-component
/// state immediately. The final sum keeps chain order even for shuffled replies.
struct RecordPlan {
  index : Kernel
  epoch : Double
  requests : Array[RangeRequest]
  slots : Map[Int32, Int32]
  values : Array[State?]
  left_count : Int32
  mut remaining : Int32
}

///|
fn RangeDirectory::select_record(
  self : RangeDirectory,
  segment_index : Int32,
  tdb : Double,
) -> RangeRequest raise EphemError {
  let record = self.index.record_number(segment_index, tdb)
  let segment = self.index.segments[segment_index]
  guard segment.layout is Some(layout) else {
    raise Unsupported("SPK data type \{segment.info.data_type}")
  }
  let first = segment.start - 1 + record * layout.record_size
  require(
    first >= segment.start - 1 && first <= segment.stop - 4 - layout.record_size,
    (segment.start - 1) * 8,
    "polynomial record overlaps directory",
  )
  {
    offset: first * 8,
    length: layout.record_size * 8,
    purpose: PolynomialRecord(segment_index, record),
  }
}

///|
fn RangeDirectory::make_plan(
  self : RangeDirectory,
  tdb : Double,
  requests : Array[RangeRequest],
  left : Int32,
) -> RecordPlan {
  let slots : Map[Int32, Int32] = Map([])
  for i, request in requests {
    if request.purpose is PolynomialRecord(segment, _) {
      slots[segment] = i
    }
  }
  {
    index: self.index,
    epoch: tdb,
    requests,
    slots,
    values: Array::make(requests.length(), None),
    left_count: left,
    remaining: requests.length(),
  }
}

///|
/// Select a segment directly, with no center chain or reference frame change.
pub fn RangeDirectory::plan_segment(
  self : RangeDirectory,
  segment_index : Int32,
  tdb : Double,
) -> RecordPlan raise EphemError {
  self.make_plan(tdb, [self.select_record(segment_index, tdb)], 1)
}

///|
/// Validate the selected chain and calculate the exact byte spans before any
/// coefficient reads. Failure does not trigger a search of older segments.
pub fn RangeDirectory::plan_state(
  self : RangeDirectory,
  target : Int32,
  observer : Int32,
  tdb : Double,
  frame~ : Int32 = 1,
) -> RecordPlan raise EphemError {
  if !finite(tdb) {
    raise InvalidTime
  }
  if target == observer {
    return self.make_plan(tdb, [], 0)
  }
  let (left, i, right, j) = self.index.common_paths(target, observer, tdb)
  let requests = []
  for (path, count) in [(left, i), (right, j)] {
    for k in 0..<count {
      let segment = path.edges[k]
      let actual = self.index.segments[segment].info.frame
      if actual != frame {
        raise FrameMismatch(actual)
      }
      requests.push(self.select_record(segment, tdb))
    }
  }
  self.make_plan(tdb, requests, i)
}

///|
/// Copy the currently missing requests. Modifying this array does not alter
/// the plan. Once a valid reply is supplied it disappears from this list.
pub fn RecordPlan::pending(self : RecordPlan) -> Array[RangeRequest] {
  let result = []
  for i, request in self.requests {
    if self.values[i] is None {
      result.push(request)
    }
  }
  result
}

///|
pub fn RecordPlan::remaining(self : RecordPlan) -> Int32 {
  self.remaining
}

///|
fn RecordPlan::check_request(
  self : RecordPlan,
  request : RangeRequest,
) -> Int32 raise EphemError {
  guard request.purpose is PolynomialRecord(segment, _) else {
    raise Malformed(request.offset, "expected a polynomial record")
  }
  guard self.slots.get(segment) is Some(slot) else {
    raise Malformed(request.offset, "segment not requested in this plan")
  }
  require(
    self.requests[slot] == request,
    request.offset,
    "unexpected record range",
  )
  require(
    self.values[slot] is None,
    request.offset,
    "duplicate record response",
  )
  slot
}

///|
/// Supply an entire selected record, including its MID and RADIUS words.
/// Rejected responses never fill a slot. A caller may retry a failed transfer.
pub fn RecordPlan::supply(
  self : RecordPlan,
  request : RangeRequest,
  data : Bytes,
) -> Unit raise EphemError {
  let (slot, state) = self.decode_reply(request, data)
  self.values[slot] = Some(state)
  self.remaining -= 1
}

///|
fn RecordPlan::decode_reply(
  self : RecordPlan,
  request : RangeRequest,
  data : Bytes,
) -> (Int32, State) raise EphemError {
  let slot = self.check_request(request)
  require(
    data.length() == request.length,
    request.offset,
    "wrong response length",
  )
  guard request.purpose is PolynomialRecord(segment, record) else {
    raise Malformed(request.offset, "unexpected record response")
  }
  let value = self.index.evaluate_record(
    segment,
    record,
    self.epoch,
    data,
    request.offset / 8,
  )
  (slot, value)
}

///|
/// Repeated finish calls are idempotent. An incomplete result is never
/// substituted by a zero vector. The physical response order is irrelevant.
pub fn RecordPlan::finish(self : RecordPlan) -> State raise EphemError {
  let mut left = zero_state()
  let mut right = zero_state()
  for i, value in self.values {
    guard value is Some(state) else {
      raise Malformed(self.requests[i].offset, "polynomial record pending")
    }
    if i < self.left_count {
      left = add_state(left, state, 1.0)
    } else {
      right = add_state(right, state, 1.0)
    }
  }
  checked_difference(left, right)
}

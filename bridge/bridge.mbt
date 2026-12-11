///|
/// One independent cursor per WebAssembly instance. The host never needs a
/// pointer into MoonBit memory or the layout of a managed object.
priv struct Session {
  mut reader : @ephem.DirectoryReader?
  mut directory : @ephem.RangeDirectory?
  mut plan : @ephem.RecordPlan?
  mut request : @ephem.RangeRequest?
  mut buffer : FixedArray[Byte]
  mut written : Int32
  mut sequence : Int32
  mut result : @ephem.State?
  mut code : Int32
  mut detail : Int32
}

///|
let cursor : Session = {
  reader: None,
  directory: None,
  plan: None,
  request: None,
  buffer: FixedArray::make(0, b'\x00'),
  written: 0,
  sequence: 0,
  result: None,
  code: 0,
  detail: 0,
}

///|
/// Positive codes: 1 = bytes needed, 2 = directory ready, 3 = state ready.
/// Negative codes represent errors. A failed state query leaves the directory
/// available for retry. A failed directory decode requires a fresh open.
fn Session::discard_request(self : Session) -> Unit {
  self.request = None
  self.written = 0
  self.buffer = FixedArray::make(0, b'\x00')
}

///|
fn Session::reject(self : Session, code : Int32, detail : Int32) -> Int32 {
  self.discard_request()
  self.plan = None
  self.reader = None
  self.result = None
  self.code = code
  self.detail = detail
  code
}

///|
fn Session::fail(self : Session, err : @ephem.EphemError) -> Int32 {
  match err {
    @ephem.Malformed(offset, _) => self.reject(-1, offset)
    @ephem.Unsupported(_) => self.reject(-2, 0)
    @ephem.OutOfRange(_) => self.reject(-3, 0)
    @ephem.NoSegment(id) => self.reject(-4, id)
    @ephem.FrameMismatch(id) => self.reject(-5, id)
    @ephem.CenterCycle(id) => self.reject(-6, id)
    @ephem.LimitExceeded(_) => self.reject(-7, 0)
    @ephem.InvalidTime => self.reject(-8, 0)
  }
}

///|
fn Session::expect(self : Session, requested : @ephem.RangeRequest) -> Int32 {
  if self.sequence == 2147483647 {
    return self.reject(-7, 0)
  }
  self.sequence += 1
  self.written = 0
  self.request = Some(requested)
  self.buffer = FixedArray::make(requested.length, b'\x00')
  self.code = 1
  1
}

///|
fn Session::advance(self : Session) -> Int32 raise @ephem.EphemError {
  self.discard_request()
  if self.reader is Some(reader) {
    if reader.next_request() is Some(next) {
      return self.expect(next)
    }
    self.directory = Some(reader.finish())
    self.reader = None
    self.code = 2
    return 2
  }
  guard self.plan is Some(plan) else { return self.reject(-9, 0) }
  let pending = plan.pending()
  if !pending.is_empty() {
    return self.expect(pending[0])
  }
  self.result = Some(plan.finish())
  self.plan = None
  self.code = 3
  3
}

///|
/// Numeric arguments use f64 at the host boundary. An i32 parameter would
/// silently truncate a fractional JavaScript body ID before validation.
fn host_int(value : Double) -> Int32 raise @ephem.EphemError {
  guard value >= -2147483648.0 &&
    value <= 2147483647.0 &&
    value.to_int().to_double() == value else {
    raise @ephem.Malformed(0, "integer required")
  }
  value.to_int()
}

///|
#export_name("open_kernel")
pub fn open_kernel(size : Double) -> Int32 {
  cursor.directory = None
  cursor.result = None
  cursor.plan = None
  cursor.detail = 0
  cursor.discard_request()
  try {
    cursor.reader = Some(@ephem.DirectoryReader::new(host_int(size)))
    cursor.advance()
  } catch {
    err => cursor.fail(err)
  }
}

///|
#export_name("begin_state")
pub fn begin_state(
  target : Double,
  observer : Double,
  tdb : Double,
  frame : Double,
) -> Int32 {
  if cursor.code == 1 {
    return -9
  }
  guard cursor.directory is Some(directory) else { return -9 }
  cursor.result = None
  cursor.detail = 0
  try {
    cursor.plan = Some(
      directory.plan_state(
        host_int(target),
        host_int(observer),
        tdb,
        frame=host_int(frame),
      ),
    )
    cursor.advance()
  } catch {
    err => cursor.fail(err)
  }
}

///|
#export_name("begin_segment")
pub fn begin_segment(segment : Double, tdb : Double) -> Int32 {
  if cursor.code == 1 {
    return -9
  }
  guard cursor.directory is Some(directory) else { return -9 }
  cursor.result = None
  cursor.detail = 0
  try {
    cursor.plan = Some(directory.plan_segment(host_int(segment), tdb))
    cursor.advance()
  } catch {
    err => cursor.fail(err)
  }
}

///|
#export_name("request_id")
pub fn request_id() -> Int32 {
  if cursor.request is Some(_) {
    cursor.sequence
  } else {
    0
  }
}

///|
#export_name("request_offset")
pub fn request_offset() -> Int32 {
  match cursor.request {
    Some(request) => request.offset
    None => -1
  }
}

///|
#export_name("request_length")
pub fn request_length() -> Int32 {
  cursor.buffer.length()
}

///|
/// Four consecutive bytes per call, packed least-significant byte first.
/// Keep all arguments as f64 until validation. An i32 WebAssembly argument
/// would convert a stale ID plus 2^32, a fractional offset or NaN before
/// the cursor could reject it. A refused word consumes no bytes.
#export_name("supply_word")
pub fn supply_word(id : Double, offset : Double, word : Double) -> Int32 {
  if cursor.code != 1 ||
    id != cursor.sequence.to_double() ||
    offset != cursor.written.to_double() ||
    cursor.buffer.length() - cursor.written < 4 {
    return -9
  }
  let packed = host_int(word) catch { _ => return -9 }
  let bits = packed.reinterpret_as_uint()
  let index = cursor.written
  for i in 0..<4 {
    cursor.buffer[index + i] = (bits >> (i * 8)).to_byte()
  }
  cursor.written += 4
  cursor.written
}

///|
#export_name("finish_range")
pub fn finish_range(id : Double) -> Int32 {
  guard cursor.request is Some(request) &&
    cursor.written == request.length &&
    id == cursor.sequence.to_double() else {
    return -9
  }
  let data = Bytes::makei(cursor.buffer.length(), fn(i) { cursor.buffer[i] })
  try {
    if cursor.reader is Some(reader) {
      reader.supply(request, data)
    } else if cursor.plan is Some(plan) {
      plan.supply(request, data)
    } else {
      return cursor.reject(-9, 0)
    }
    cursor.advance()
  } catch {
    err => cursor.fail(err)
  }
}

///|
#export_name("status")
pub fn status() -> Int32 {
  cursor.code
}

///|
#export_name("error_detail")
pub fn error_detail() -> Int32 {
  cursor.detail
}

///|
#export_name("component")
pub fn component(index : Double) -> Double {
  guard cursor.result is Some(state) else { return 0.0 / 0.0 }
  let slot = host_int(index) catch { _ => return 0.0 / 0.0 }
  match slot {
    0 => state.position.x
    1 => state.position.y
    2 => state.position.z
    3 => state.velocity.x
    4 => state.velocity.y
    5 => state.velocity.z
    _ => 0.0 / 0.0
  }
}

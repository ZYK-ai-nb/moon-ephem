///|
/// Adapted from jplephem.daf.DAF and spk.Segment._data; see LICENSE-jplephem.
/// Parse a complete DAF/SPK file, retaining its immutable Bytes value. The
/// directory transitions and structural checks are shared with RangeKernel.
pub fn Kernel::parse(
  input : Bytes,
  limits~ : Limits = Limits::default(),
) -> Kernel raise EphemError {
  let reader = DirectoryReader::new(input.length(), limits~)
  while reader.next_request() is Some(request) {
    let part = Bytes::makei(request.length, fn(i) { input[request.offset + i] })
    reader.supply(request, part)
  }
  let directory = reader.finish()
  { ..directory.index, data: input, }
}

///|
pub fn Kernel::segments(self : Kernel) -> Array[SegmentInfo] {
  self.segments.map(fn(segment) { segment.info })
}

///|
fn validate_input_length(
  size : Int32,
  limits : Limits,
) -> Unit raise EphemError {
  require(
    limits.max_bytes >= 1024 &&
    limits.max_segments > 0 &&
    limits.max_records > 0 &&
    limits.max_degree >= 0 &&
    limits.max_degree <= 1000000 &&
    limits.max_chain > 0 &&
    limits.max_chain <= 1000000,
    0,
    "invalid resource limits",
  )
  if size > limits.max_bytes {
    raise LimitExceeded("input bytes")
  }
  require(size >= 1024, 0, "truncated input")
  require(size % 8 == 0, 0, "DAF file must contain complete 8-byte words")
}

///|
priv struct DafHeader {
  big : Bool
  first : Int32
  last : Int32
  free : Int32
}

///|
/// The header is always the first 1024 bytes, even when the last physical
/// record omits unused padding. FREE refers to the entire input, not this slice.
fn decode_daf_header(data : Bytes, size : Int32) -> DafHeader raise EphemError {
  if ascii(data, 0, 8) != "DAF/SPK" {
    raise Unsupported("requires modern DAF/SPK header")
  }
  let format = ascii(data, 88, 8)
  let big = match format {
    "BIG-IEEE" => true
    "LTL-IEEE" => false
    _ => raise Unsupported("requires IEEE little- or big-endian storage")
  }
  require(
    i32(data, 8, big) == 2 && i32(data, 12, big) == 6,
    8,
    "SPK requires ND=2 and NI=6",
  )
  let ftp = b"FTPSTR:\r:\n:\r\n:\r\x00:\x81:\x10\xce:ENDFTP"
  let mut begin = 500
  let mut end = 1000
  while begin < end && data[begin] == b'\x00' {
    begin = begin + 1
  }
  while end > begin && data[end - 1] == b'\x00' {
    end = end - 1
  }
  require(end - begin == ftp.length(), begin, "corrupted DAF FTP marker")
  for i in 0..<ftp.length() {
    require(data[begin + i] == ftp[i], begin + i, "corrupted DAF FTP marker")
  }
  let first = i32(data, 76, big)
  let last = i32(data, 80, big)
  let free = i32(data, 84, big)
  require(free >= 129 && free <= size / 8 + 1, 84, "invalid first free word")
  require((first == 0) == (last == 0), 76, "inconsistent summary endpoints")
  { big, first, last, free, }
}

///|
/// Kept until the complete summary chain has been checked. A bad descriptor
/// must never redirect a coefficient fetch into a later metadata record.
priv struct DafDescriptor {
  info : SegmentInfo
  at : Int32
  start : Int32
  stop : Int32
}

///|
fn decode_descriptor(
  summary : Bytes,
  names : Bytes,
  slot : Int32,
  offset : Int32,
  header : DafHeader,
) -> DafDescriptor raise EphemError {
  let pos = 24 + slot * 40
  let at = offset + pos
  let big = header.big
  let start_tdb = f64(summary, pos, big)
  let end_tdb = f64(summary, pos + 8, big)
  require(
    finite(start_tdb) && finite(end_tdb) && start_tdb <= end_tdb,
    at,
    "invalid segment coverage",
  )
  let target = i32(summary, pos + 16, big)
  let center = i32(summary, pos + 20, big)
  let frame = i32(summary, pos + 24, big)
  let data_type = i32(summary, pos + 28, big)
  let start = i32(summary, pos + 32, big)
  let stop = i32(summary, pos + 36, big)
  require(
    start >= 129 && stop >= start && stop < header.free,
    at + 32,
    "invalid segment word range",
  )
  let name = ascii(names, slot * 40, 40) catch {
    Malformed(relative, message) =>
      raise Malformed(offset + 1024 + relative, message)
    error => raise error
  }
  {
    info: { name, start_tdb, end_tdb, target, center, frame, data_type, },
    at,
    start,
    stop,
  }
}

///|
/// Read the four directory words (INIT, INTLEN, RSIZE, N). All diagnostics
/// use absolute file offsets. Bound products before reducing to Int addresses.
fn decode_layout(
  trailer : Bytes,
  segment : DafDescriptor,
  big : Bool,
  size : Int32,
  limits : Limits,
) -> Layout raise EphemError {
  let first = (segment.stop - 4) * 8
  let initial = f64(trailer, 0, big)
  let interval = f64(trailer, 8, big)
  require(
    finite(initial) && finite(interval) && interval > 0.0,
    first,
    "invalid interval",
  )
  let record_size = bounded_integer(f64(trailer, 16, big), size / 8, first + 16)
  let record_count = bounded_integer(
    f64(trailer, 24, big),
    limits.max_records,
    first + 24,
  )
  let components = if segment.info.data_type == 2 { 3 } else { 6 }
  require(
    record_size >= components + 2 &&
    (record_size - 2) % components == 0 &&
    record_count > 0,
    first + 16,
    "invalid coefficient layout",
  )
  let coefficient_count = (record_size - 2) / components
  if coefficient_count - 1 > limits.max_degree {
    raise LimitExceeded("Chebyshev degree")
  }
  require(
    record_size.to_int64() * record_count.to_int64() + 4L ==
    (segment.stop - segment.start + 1).to_int64(),
    first + 16,
    "record layout does not match segment range",
  )
  let final_epoch = initial + interval * record_count.to_double()
  require(
    finite(final_epoch) &&
    segment.info.start_tdb >= initial &&
    segment.info.end_tdb <= final_epoch,
    segment.at,
    "segment coverage exceeds record directory",
  )
  { initial, interval, record_size, record_count, coefficient_count, }
}

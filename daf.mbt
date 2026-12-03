///|
/// Adapted from jplephem.daf.DAF and spk.Segment._data; see LICENSE-jplephem.
/// Parse a complete DAF/SPK file, retaining its immutable Bytes value.
pub fn Kernel::parse(
  input : Bytes,
  limits~ : Limits = Limits::default(),
) -> Kernel raise EphemError {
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
  if input.length() > limits.max_bytes {
    raise LimitExceeded("input bytes")
  }
  available(input, 0, 1024)
  require(
    input.length() % 8 == 0,
    0,
    "DAF file must contain complete 8-byte words",
  )
  let data = input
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
  require(
    free >= 129 && free <= data.length() / 8 + 1,
    84,
    "invalid first free word",
  )
  require((first == 0) == (last == 0), 76, "inconsistent summary endpoints")
  let segments : Array[Segment] = []
  let metadata : Array[Int32] = []
  let visited : Map[Int32, Bool] = Map([])
  let occupied : Map[Int32, Bool] = Map([])
  let mut record = first
  let mut previous = 0
  let logical_records = (data.length() - 1) / 1024 + 1
  while record != 0 {
    require(
      record >= 2 && record < logical_records,
      76,
      "summary or name record outside input",
    )
    require(
      !visited.contains(record),
      (record - 1) * 1024,
      "summary record cycle",
    )
    if metadata.length() > limits.max_segments {
      raise LimitExceeded("summary record count")
    }
    require(
      !occupied.contains(record) && !occupied.contains(record + 1),
      (record - 1) * 1024,
      "overlapping summary and name records",
    )
    occupied[record] = true
    occupied[record + 1] = true
    visited[record] = true
    metadata.push(record)
    let offset = (record - 1) * 1024
    let next = bounded_integer(f64(data, offset, big), logical_records, offset)
    let prev = bounded_integer(
      f64(data, offset + 8, big),
      logical_records,
      offset + 8,
    )
    require(
      prev == previous,
      offset + 8,
      "inconsistent previous summary pointer",
    )
    let count = bounded_integer(f64(data, offset + 16, big), 25, offset + 16)
    if count > limits.max_segments - segments.length() {
      raise LimitExceeded("segment count")
    }
    for i in 0..<count {
      let at = offset + 24 + 40 * i
      let start_tdb = f64(data, at, big)
      let end_tdb = f64(data, at + 8, big)
      require(
        finite(start_tdb) && finite(end_tdb) && start_tdb <= end_tdb,
        at,
        "invalid segment coverage",
      )
      let target = i32(data, at + 16, big)
      let center = i32(data, at + 20, big)
      let frame = i32(data, at + 24, big)
      let data_type = i32(data, at + 28, big)
      let start = i32(data, at + 32, big)
      let stop = i32(data, at + 36, big)
      require(
        start >= 129 && stop >= start && stop < free,
        at + 32,
        "invalid segment word range",
      )
      let name = ascii(data, record * 1024 + i * 40, 40)
      let layout = if data_type == 2 || data_type == 3 {
        require(stop - start >= 4, at + 32, "truncated Chebyshev directory")
        let initial = word(data, stop - 3, big)
        let interval = word(data, stop - 2, big)
        require(
          finite(initial) && finite(interval) && interval > 0.0,
          (stop - 4) * 8,
          "invalid interval",
        )
        let record_size = bounded_integer(
          word(data, stop - 1, big),
          data.length() / 8,
          (stop - 2) * 8,
        )
        let record_count = bounded_integer(
          word(data, stop, big),
          limits.max_records,
          (stop - 1) * 8,
        )
        let components = if data_type == 2 { 3 } else { 6 }
        require(
          record_size >= components + 2 &&
          (record_size - 2) % components == 0 &&
          record_count > 0,
          (stop - 2) * 8,
          "invalid coefficient layout",
        )
        let coefficient_count = (record_size - 2) / components
        if coefficient_count - 1 > limits.max_degree {
          raise LimitExceeded("Chebyshev degree")
        }
        require(
          record_size.to_int64() * record_count.to_int64() + 4L ==
          (stop - start + 1).to_int64(),
          (stop - 2) * 8,
          "record layout does not match segment range",
        )
        let final_epoch = initial + interval * record_count.to_double()
        require(
          finite(final_epoch) && start_tdb >= initial && end_tdb <= final_epoch,
          at,
          "segment coverage exceeds record directory",
        )
        Some({
          initial,
          interval,
          record_size,
          record_count,
          coefficient_count,
        })
      } else {
        None
      }
      segments.push({
        info: { name, start_tdb, end_tdb, target, center, frame, data_type, },
        start,
        stop,
        layout,
      })
    }
    previous = record
    record = next
  }
  require(previous == last, 80, "last summary pointer mismatch")
  for segment in segments {
    if first != 0 {
      require(
        segment.start > (first - 1) * 128,
        (segment.start - 1) * 8,
        "segment overlaps header or comments",
      )
    }
    for meta in metadata {
      require(
        segment.stop < (meta - 1) * 128 + 1 || segment.start > (meta + 1) * 128,
        (segment.start - 1) * 8,
        "segment overlaps summary or name records",
      )
    }
  }
  { data, big_endian: big, segments, limits, }
}

///|
pub fn Kernel::segments(self : Kernel) -> Array[SegmentInfo] {
  self.segments.map(fn(segment) { segment.info })
}

///|
/// Each request names a byte span and the physical object it will decode.
/// DAF summary numbers are one-based, segment and polynomial indices zero-based.
#derive(Debug, Eq)
pub(all) enum RangePurpose {
  FileHeader
  SummaryBlock(Int32)
  NameBlock(Int32)
  SegmentTrailer(Int32)
  PolynomialRecord(Int32, Int32)
}

///|
/// Byte zero is the start of the DAF header. Length is a count, not an end offset.
#derive(Debug, Eq)
pub(all) struct RangeRequest {
  offset : Int32
  length : Int32
  purpose : RangePurpose
}

///|
/// A parsed single-file catalogue with no retained file bytes. Its private
/// Kernel shares the exact path selection and evaluation routines. These
/// routines are passed each record explicitly rather than accessing Kernel.data.
struct RangeDirectory {
  index : Kernel
  size : Int32
}

///|
pub fn RangeDirectory::file_size(self : RangeDirectory) -> Int32 {
  self.size
}

///|
pub fn RangeDirectory::segments(self : RangeDirectory) -> Array[SegmentInfo] {
  self.index.segments()
}

///|
priv struct PendingNames {
  summary : Bytes
  record : Int32
  count : Int32
  next : Int32
}

///|
/// One-shot metadata decoder. Users with asynchronous transports repeatedly
/// read next_request() and supply exactly those bytes. No host I/O is required.
struct DirectoryReader {
  size : Int32
  limits : Limits
  page_count : Int32
  mut header : DafHeader?
  mut previous : Int32
  mut names : PendingNames?
  occupied : Map[Int32, Bool]
  summary_pages : Array[Int32]
  descriptors : Array[DafDescriptor]
  segments : Array[Segment]
  mut request : RangeRequest?
  mut failure : EphemError?
}

///|
pub fn DirectoryReader::new(
  size : Int32,
  limits~ : Limits = Limits::default(),
) -> DirectoryReader raise EphemError {
  validate_input_length(size, limits)
  {
    size,
    limits,
    page_count: (size - 1) / 1024 + 1,
    header: None,
    previous: 0,
    names: None,
    occupied: Map([]),
    summary_pages: [],
    descriptors: [],
    segments: [],
    request: Some({ offset: 0, length: 1024, purpose: FileHeader, }),
    failure: None,
  }
}

///|
/// None means the directory is ready. A decode error stays attached to
/// the reader; an incomplete directory cannot be published as a shorter one.
pub fn DirectoryReader::next_request(
  self : DirectoryReader,
) -> RangeRequest? raise EphemError {
  if self.failure is Some(cause) {
    raise cause
  }
  self.request
}

///|
fn DirectoryReader::current_header(
  self : DirectoryReader,
) -> DafHeader raise EphemError {
  guard self.header is Some(header) else {
    raise Malformed(0, "missing DAF header")
  }
  header
}

///|
/// Reject overlapping summary/name pairs before issuing a second read. The
/// last physical record may be short; names are fetched only up to NSUM*40.
fn DirectoryReader::expect_summary(
  self : DirectoryReader,
  record : Int32,
) -> Unit raise EphemError {
  if record == 0 {
    let header = self.current_header()
    require(self.previous == header.last, 80, "last summary pointer mismatch")
    self.check_ranges(header)
    self.request_trailer()
    return
  }
  require(
    record >= 2 && record < self.page_count,
    76,
    "summary or name record outside input",
  )
  let offset = (record - 1) * 1024
  let head = self.current_header()
  require(record * 128 < head.free, offset, "summary exceeds first free word")
  require(
    !self.occupied.contains(record) && !self.occupied.contains(record + 1),
    offset,
    "summary record cycle or overlapping name block",
  )
  if self.summary_pages.length() >= self.limits.max_segments {
    raise LimitExceeded("summary record count")
  }
  self.occupied[record] = true
  self.occupied[record + 1] = true
  self.summary_pages.push(record)
  self.request = Some({ offset, length: 1024, purpose: SummaryBlock(record), })
}

///|
fn DirectoryReader::read_summary(
  self : DirectoryReader,
  record : Int32,
  data : Bytes,
) -> Unit raise EphemError {
  let header = self.current_header()
  let offset = (record - 1) * 1024
  let next = bounded_integer(f64(data, 0, header.big), self.page_count, offset)
  let prev = bounded_integer(
    f64(data, 8, header.big),
    self.page_count,
    offset + 8,
  )
  require(
    prev == self.previous,
    offset + 8,
    "inconsistent previous summary pointer",
  )
  let count = bounded_integer(f64(data, 16, header.big), 25, offset + 16)
  if count > self.limits.max_segments - self.descriptors.length() {
    raise LimitExceeded("segment count")
  }
  require(
    record * 128 + count * 5 < header.free,
    offset + 16,
    "name data exceeds first free word",
  )
  self.previous = record
  if count == 0 {
    self.expect_summary(next)
    return
  }
  let name_offset = record * 1024
  let bytes = count * 40
  require(
    name_offset <= self.size - bytes,
    name_offset,
    "truncated DAF name record",
  )
  self.names = Some({ summary: data, record, count, next, })
  self.request = Some({
    offset: name_offset,
    length: bytes,
    purpose: NameBlock(record),
  })
}

///|
fn DirectoryReader::read_names(
  self : DirectoryReader,
  names : Bytes,
) -> Unit raise EphemError {
  guard self.names is Some(page) else {
    raise Malformed(0, "unexpected name record")
  }
  let header = self.current_header()
  let offset = (page.record - 1) * 1024
  for slot in 0..<page.count {
    self.descriptors.push(
      decode_descriptor(page.summary, names, slot, offset, header),
    )
  }
  self.names = None
  self.expect_summary(page.next)
}

///|
/// A summary can point to a later pair of metadata pages. Sort after following
/// all links, then use a lower bound per segment instead of a quadratic scan.
/// Word indices avoid overflow at the final partial 1024-byte record.
fn DirectoryReader::check_ranges(
  self : DirectoryReader,
  header : DafHeader,
) -> Unit raise EphemError {
  self.summary_pages.sort()
  // Physical DAF arrays are distinct, even if their time coverage overlaps.
  // Preserve descriptor order for priority resolution by sorting a copy.
  let ordered = self.descriptors.copy()
  ordered.sort_by_key(fn(segment) { segment.start })
  let mut previous_stop = 0
  for segment in ordered {
    require(
      segment.start > previous_stop,
      segment.at + 32,
      "segment word ranges overlap",
    )
    previous_stop = segment.stop
    let offset = (segment.start - 1) * 8
    require(
      segment.start > (header.first - 1) * 128,
      offset,
      "segment overlaps header or comments",
    )
    let mut lo = 0
    let mut hi = self.summary_pages.length()
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if (self.summary_pages[mid] + 1) * 128 < segment.start {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    if lo < self.summary_pages.length() {
      require(
        segment.stop <= (self.summary_pages[lo] - 1) * 128,
        offset,
        "segment overlaps summary or name records",
      )
    }
    if segment.info.data_type == 2 || segment.info.data_type == 3 {
      require(
        segment.stop - segment.start >= 4,
        segment.at + 32,
        "truncated Chebyshev directory",
      )
    }
  }
}

///|
/// Unsupported arrays remain visible for priority selection. Never request a
/// type 2/3 trailer from them, and never silently skip them during queries.
fn DirectoryReader::request_trailer(self : DirectoryReader) -> Unit {
  while self.segments.length() < self.descriptors.length() {
    let i = self.segments.length()
    let item = self.descriptors[i]
    if item.info.data_type == 2 || item.info.data_type == 3 {
      self.request = Some({
        offset: (item.stop - 4) * 8,
        length: 32,
        purpose: SegmentTrailer(i),
      })
      return
    }
    self.segments.push({
      info: item.info,
      start: item.start,
      stop: item.stop,
      layout: None,
    })
  }
  self.request = None
}

///|
/// Incorrect lengths and out-of-turn responses are retryable. A malformed
/// DAF structure is terminal and requires starting with a new immutable file.
pub fn DirectoryReader::supply(
  self : DirectoryReader,
  request : RangeRequest,
  payload : Bytes,
) -> Unit raise EphemError {
  guard self.next_request() is Some(expected) else {
    raise Malformed(0, "directory already complete")
  }
  require(request == expected, expected.offset, "unexpected directory response")
  require(
    payload.length() == request.length,
    request.offset,
    "wrong response length",
  )
  let response = Ok(self.consume(request, payload)) catch {
    error => Err(error)
  }
  if response is Err(cause) {
    self.failure = Some(cause)
    raise cause
  }
}

///|
fn DirectoryReader::consume(
  self : DirectoryReader,
  request : RangeRequest,
  payload : Bytes,
) -> Unit raise EphemError {
  match request.purpose {
    FileHeader => {
      let header = decode_daf_header(payload, self.size)
      self.header = Some(header)
      self.expect_summary(header.first)
    }
    SummaryBlock(record) => self.read_summary(record, payload)
    NameBlock(_) => self.read_names(payload)
    SegmentTrailer(index) => {
      let descriptor = self.descriptors[index]
      let header = self.current_header()
      let layout = decode_layout(
        payload,
        descriptor,
        header.big,
        self.size,
        self.limits,
      )
      self.segments.push({
        info: descriptor.info,
        start: descriptor.start,
        stop: descriptor.stop,
        layout: Some(layout),
      })
      self.request_trailer()
    }
    PolynomialRecord(_, _) =>
      raise Malformed(request.offset, "unexpected data record")
  }
}

///|
pub fn DirectoryReader::finish(
  self : DirectoryReader,
) -> RangeDirectory raise EphemError {
  if self.next_request() is Some(request) {
    raise Malformed(request.offset, "directory response pending")
  }
  let header = self.current_header()
  {
    index: {
      data: b"",
      big_endian: header.big,
      segments: self.segments,
      limits: self.limits,
    },
    size: self.size,
  }
}

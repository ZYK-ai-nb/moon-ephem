///|
/// Directory details for a supported type 2 or type 3 SPK segment.
/// Indices in the API start at zero, while DAF word addresses start at one.
#derive(Debug, Eq)
pub struct SpkDirectory {
  segment_index : Int32
  segment : SegmentInfo
  first_word : Int32
  last_word : Int32
  initial_tdb : Double
  interval_seconds : Double
  record_count : Int32
  record_words : Int32
  degree : Int32
  component_count : Int32
}

///|
/// Physical record metadata. The descriptor can cover only a subset of the
/// polynomial's natural domain. Querying the segment still enforces it.
#derive(Debug, Eq)
pub struct RecordHeader {
  directory : SpkDirectory
  record_index : Int32
  first_word : Int32
  midpoint_tdb : Double
  radius_seconds : Double
}

///|
/// A selection made with both parts of the epoch. The normalized argument is
/// dimensionless. It is computed from the stored MID/RADIUS pair.
#derive(Debug, Eq)
pub struct RecordLocation {
  header : RecordHeader
  normalized : SplitValue
}

///|
/// Type 2 carries only X/Y/Z. For type 3, VX/VY/VZ represent separately
/// encoded velocities in km/s.
#derive(Debug, Eq)
pub(all) enum SpkComponent {
  X
  Y
  Z
  VX
  VY
  VZ
}

///|
/// One checked record, independent of the input kernel's lifetime.
/// Coefficient arrays are kept private and shared only inside the package.
struct CoefficientRecord {
  metadata : RecordHeader
  series : Array[Array[Double]]
}

///|
fn SpkComponent::offset(self : SpkComponent) -> Int32 {
  match self {
    X => 0
    Y => 1
    Z => 2
    VX => 3
    VY => 4
    VZ => 5
  }
}

///|
fn Kernel::precision_segment(
  self : Kernel,
  index : Int32,
) -> (Segment, Layout) raise EphemError {
  require(
    index >= 0 && index < self.segments.length(),
    0,
    "segment index out of range",
  )
  let segment = self.segments[index]
  guard segment.layout is Some(layout) else {
    raise Unsupported("SPK data type \{segment.info.data_type}")
  }
  (segment, layout)
}

///|
/// Fetch the layout without materializing the segment's coefficients.
pub fn Kernel::record_directory(
  self : Kernel,
  index : Int32,
) -> SpkDirectory raise EphemError {
  let (segment, layout) = self.precision_segment(index)
  {
    segment_index: index,
    segment: segment.info,
    first_word: segment.start,
    last_word: segment.stop,
    initial_tdb: layout.initial,
    interval_seconds: layout.interval,
    record_count: layout.record_count,
    record_words: layout.record_size,
    degree: layout.coefficient_count - 1,
    component_count: if segment.info.data_type == 2 {
      3
    } else {
      6
    },
  }
}

///|
/// Return the byte range [offset, offset+length) of a record in the original
/// file. The four-word segment directory is excluded.
pub fn SpkDirectory::record_bytes(
  self : SpkDirectory,
  record : Int32,
) -> (Int32, Int32) raise EphemError {
  require(
    record >= 0 && record < self.record_count,
    (self.first_word - 1) * 8,
    "record index out of range",
  )
  // Parsing established record_count*record_words + 4 == segment words
  // and verified that the segment is contained in the immutable Bytes.
  let first = self.first_word - 1 + record * self.record_words
  (first * 8, self.record_words * 8)
}

///|
/// All timeline operations use the directory grid, keeping the rounding
/// correction of INIT + n*INTLEN until after comparisons.
pub fn SpkDirectory::boundary(
  self : SpkDirectory,
  boundary_index : Int32,
) -> TdbInstant raise EphemError {
  require(
    boundary_index >= 0 && boundary_index <= self.record_count,
    (self.last_word - 4) * 8,
    "boundary index out of range",
  )
  let elapsed = split_product(self.interval_seconds, boundary_index.to_double())
  checked_instant(split_scalar(self.initial_tdb).plus(elapsed))
}

///|
/// Check MID and RADIUS against the directory without decoding coefficients.
pub fn Kernel::record_header(
  self : Kernel,
  segment : Int32,
  record : Int32,
) -> RecordHeader raise EphemError {
  let directory = self.record_directory(segment)
  let (offset, _) = directory.record_bytes(record)
  let midpoint = f64(self.data, offset, self.big_endian)
  let radius = f64(self.data, offset + 8, self.big_endian)
  let (_, layout) = self.precision_segment(segment)
  validate_record_time(layout, record, midpoint, radius, offset)
  {
    directory,
    record_index: record,
    first_word: offset / 8 + 1,
    midpoint_tdb: midpoint,
    radius_seconds: radius,
  }
}

///|
fn RecordHeader::argument(
  self : RecordHeader,
  epoch : TdbInstant,
) -> SplitValue raise EphemError {
  let elapsed = epoch.value.minus(split_scalar(self.midpoint_tdb))
  let x = elapsed.over(self.radius_seconds)
  require(
    x.valid() && x.high.abs() <= 1.0 + 1.0e-12,
    (self.first_word - 1) * 8,
    "time outside selected record",
  )
  x
}

///|
/// Locate a record without reading coefficient words. This works on a
/// specific segment even when a later descriptor has higher priority.
pub fn Kernel::locate_record(
  self : Kernel,
  segment : Int32,
  epoch : TdbInstant,
) -> RecordLocation raise EphemError {
  let (entry, layout) = self.precision_segment(segment)
  if !epoch.covered_by(entry.info) {
    raise OutOfRange(epoch.value.high)
  }
  let i = precise_record_index(layout, epoch)
  let header = self.record_header(segment, i)
  { header, normalized: header.argument(epoch), }
}

///|
fn Kernel::decode_series(
  self : Kernel,
  header : RecordHeader,
  component : Int32,
) -> Array[Double] raise EphemError {
  let count = header.directory.degree + 1
  let first = header.first_word + 2 + count * component
  let coeffs : Array[Double] = Array(capacity=count)
  for j in 0..<count {
    let coefficient = word(self.data, first + j, self.big_endian)
    require(finite(coefficient), (first + j - 1) * 8, "non-finite coefficient")
    coeffs.push(coefficient)
  }
  coeffs
}

///|
/// Read and validate one record. No other records are touched.
pub fn Kernel::read_record(
  self : Kernel,
  segment : Int32,
  record : Int32,
) -> CoefficientRecord raise EphemError {
  self.decode_record(self.record_header(segment, record))
}

///|
fn Kernel::decode_record(
  self : Kernel,
  metadata : RecordHeader,
) -> CoefficientRecord raise EphemError {
  let series = []
  for i in 0..<metadata.directory.component_count {
    series.push(self.decode_series(metadata, i))
  }
  { metadata, series, }
}

///|
pub fn CoefficientRecord::header(self : CoefficientRecord) -> RecordHeader {
  self.metadata
}

///|
/// Return a copy in ascending degree order. None is specific to missing
/// velocity coefficients in a type 2 record.
pub fn CoefficientRecord::coefficients(
  self : CoefficientRecord,
  component : SpkComponent,
) -> Array[Double]? {
  let i = component.offset()
  if i >= self.series.length() {
    None
  } else {
    Some(self.series[i].copy())
  }
}

///|
/// Check descriptor coverage and ownership of a boundary. A loaded record
/// cannot be used to bypass the segment's date limits or the right-hand
/// record rule. The physical end of the last record is closed.
pub fn CoefficientRecord::normalize(
  self : CoefficientRecord,
  epoch : TdbInstant,
) -> SplitValue raise EphemError {
  let header = self.metadata
  let dir = header.directory
  if !epoch.covered_by(dir.segment) {
    raise OutOfRange(epoch.value.high)
  }
  let index = header.record_index
  if index > 0 && epoch.compare_to(dir.boundary(index)) < 0 {
    raise OutOfRange(epoch.value.high)
  }
  if index + 1 < dir.record_count &&
    epoch.compare_to(dir.boundary(index + 1)) >= 0 {
    raise OutOfRange(epoch.value.high)
  }
  header.argument(epoch)
}

///|
/// Physical layout of the supplied DAF, including unused final padding.
/// Array addresses and the first free address use the one-based DAF convention.
#derive(Debug, Eq)
pub struct FileLayout {
  internal_name : String
  big_endian : Bool
  length_bytes : Int32
  first_free_word : Int32
  first_summary : Int32
  last_summary : Int32
  comment_pages : Int32
  trailing_bytes : Int32
}

///|
pub fn Kernel::file_layout(self : Kernel) -> FileLayout raise EphemError {
  let header = decode_daf_header(self.data, self.data.length())
  let used = (header.free - 1) * 8
  {
    internal_name: ascii(self.data, 16, 60),
    big_endian: header.big,
    length_bytes: self.data.length(),
    first_free_word: header.free,
    first_summary: header.first,
    last_summary: header.last,
    comment_pages: if header.first < 2 {
      0
    } else {
      header.first - 2
    },
    trailing_bytes: self.data.length() - used,
  }
}

///|
/// A line in the DAF comment area. Offset identifies its first physical byte
/// so that a host can navigate back to the source, including blank lines.
#derive(Debug, Eq)
pub struct CommentLine {
  number : Int32
  offset : Int32
  text : String
}

///|
/// DAF uses the first 1000 bytes of each 1024-byte comment page. NUL ends a
/// line, EOT ends the area. A line can cross any number of page boundaries.
/// Returning false stops at the current line and does not certify the suffix.
pub fn Kernel::visit_comments(
  self : Kernel,
  visit : (CommentLine) -> Bool,
  max_bytes~ : Int32 = 1048576,
) -> Int32 raise EphemError {
  require(max_bytes > 0, 0, "invalid comment byte limit")
  let pages = self.file_layout().comment_pages
  if pages == 0 {
    return 0
  }
  let text = StringBuilder()
  let mut count = 0
  let mut start = 1024
  let mut used = 0
  for page in 0..<pages {
    let offset = (page + 1) * 1024
    for j in 0..<1000 {
      let at = offset + j
      if used >= max_bytes {
        raise LimitExceeded("DAF comment bytes")
      }
      used += 1
      let c = self.data[at].to_int()
      if c == 4 {
        if !text.is_empty() {
          count += 1
          ignore(
            visit({ number: count, offset: start, text: text.to_string(), }),
          )
        }
        return count
      }
      if c == 0 {
        count += 1
        if !visit({ number: count, offset: start, text: text.to_string(), }) {
          return count
        }
        text.reset()
        start = if j == 999 { at + 25 } else { at + 1 }
      } else {
        require(c >= 32 && c < 127, at, "invalid DAF comment character")
        text.write_char(c.unsafe_to_char())
      }
    }
  }
  raise Malformed((pages + 1) * 1024 - 24, "missing end of DAF comments")
}

///|
/// Extract software provenance without silently trimming blank lines or
/// converting unsupported bytes to replacement characters.
pub fn Kernel::comments(
  self : Kernel,
  max_bytes~ : Int32 = 1048576,
  max_lines~ : Int32 = 8192,
) -> Array[CommentLine] raise EphemError {
  require(max_lines >= 0, 0, "invalid comment line limit")
  let lines = []
  let n = self.visit_comments(
    fn(line) {
      if lines.length() == max_lines {
        return false
      }
      lines.push(line)
      true
    },
    max_bytes~,
  )
  if n > max_lines {
    raise LimitExceeded("DAF comment lines")
  }
  lines
}

///|
/// Descriptor inventory, sorted by numerical target. Coverage here describes
/// raw segment presence. It cannot establish that a particular observer or
/// frame is reachable. Use a QueryPlan to answer that question.
pub struct TargetSummary {
  target : Int32
  centers : Array[Int32]
  frames : Array[Int32]
  data_types : Array[Int32]
  segment_indices : Array[Int32]
  descriptor_coverage : TimeWindows
  stored_words : Int32
}

///|
priv struct TargetBuilder {
  indices : Array[Int32]
  spans : Array[TimeSpan]
  centers : Map[Int32, Bool]
  frames : Map[Int32, Bool]
  kinds : Map[Int32, Bool]
  mut words : Int32
}

///|
fn sorted_catalog_ids(values : Map[Int32, Bool]) -> Array[Int32] {
  let out = values.keys().collect()
  out.sort()
  out
}

///|
fn Kernel::inventory(self : Kernel) -> Array[TargetSummary] {
  let targets : Map[Int32, TargetBuilder] = Map([])
  for i, segment in self.segments {
    let info = segment.info
    let builder = targets.get_or_init(info.target, fn() {
      {
        indices: [],
        spans: [],
        centers: Map([]),
        frames: Map([]),
        kinds: Map([]),
        words: 0,
      }
    })
    builder.indices.push(i)
    builder.spans.push({
      start_tdb: info.start_tdb,
      end_tdb: info.end_tdb,
      start_closed: true,
      end_closed: true,
    })
    builder.centers[info.center] = true
    builder.frames[info.frame] = true
    builder.kinds[info.data_type] = true
    builder.words += segment.stop - segment.start + 1
  }
  let keys = targets.keys().collect()
  keys.sort()
  let summaries = []
  for target in keys {
    let builder = targets[target]
    let summary : TargetSummary = {
      target,
      centers: sorted_catalog_ids(builder.centers),
      frames: sorted_catalog_ids(builder.frames),
      data_types: sorted_catalog_ids(builder.kinds),
      segment_indices: builder.indices,
      descriptor_coverage: TimeWindows::from_spans(builder.spans),
      stored_words: builder.words,
    }
    summaries.push(summary)
  }
  summaries
}

///|
pub fn Kernel::catalog(self : Kernel) -> Array[TargetSummary] {
  self.inventory()
}

///|
pub fn RangeDirectory::catalog(self : RangeDirectory) -> Array[TargetSummary] {
  self.index.inventory()
}

///|
/// The closed requested interval clips the first and last records. An
/// interior boundary belongs to the record on its right. A terminal
/// singleton is retained when the caller asks through a change of record.
pub struct RecordSlice {
  header : RecordHeader
  start : TdbInstant
  stop : TdbInstant
  stop_inclusive : Bool
}

///|
/// Traverse one segment by physical polynomial record, independently of
/// descriptor priority. Useful when resampling data for a client control
/// with a smaller fitting interval. Coefficients are only read by the visitor.
pub fn Kernel::visit_records(
  self : Kernel,
  segment_index : Int32,
  start : TdbInstant,
  stop : TdbInstant,
  visit : (RecordSlice) -> Bool,
  max_records~ : Int32 = 65536,
) -> Int32 raise EphemError {
  if start.compare_to(stop) > 0 {
    raise InvalidTime
  }
  let first = self.locate_record(segment_index, start).header
  let last = self.locate_record(segment_index, stop).header
  let n = last.record_index - first.record_index + 1
  if n > max_records {
    raise LimitExceeded("record visits")
  }
  let mut begin = start
  for i in 0..<n {
    let k = first.record_index + i
    let terminal = k == last.record_index
    let end = if terminal { stop } else { first.directory.boundary(k + 1) }
    let header = if i == 0 {
      first
    } else if terminal {
      last
    } else {
      self.record_header(segment_index, k)
    }
    if !visit({ header, start: begin, stop: end, stop_inclusive: terminal, }) {
      return i + 1
    }
    begin = end
  }
  n
}

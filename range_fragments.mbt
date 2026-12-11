///|
/// A missing byte interval, expressed in absolute file coordinates.
#derive(Debug, Eq)
pub(all) struct MissingRange {
  offset : Int32
  length : Int32
}

///|
/// Reassemble an exact byte range from an asynchronous host. A bit per byte
/// tracks holes, so repeated tiny fragments cannot grow a list of intervals.
/// No bytes outside the requested span can be accepted, even on retries.
struct RangeAssembler {
  offset : Int32
  length : Int32
  buffer : FixedArray[Byte]
  present : FixedArray[UInt32]
  mut remaining : Int32
  mut first_gap : Int32
}

///|
/// Capacity bounds one in-flight allocation. The payload is backed by
/// length bytes, plus one UInt32 bitmap word per 32 bytes of payload.
pub fn RangeAssembler::new(
  offset : Int32,
  length : Int32,
  max_bytes~ : Int32 = 1048576,
) -> RangeAssembler raise EphemError {
  require(
    offset >= 0 && length > 0 && offset <= 2147483647 - length,
    offset,
    "invalid fragment range",
  )
  require(max_bytes > 0, offset, "invalid fragment capacity")
  if length > max_bytes {
    raise LimitExceeded("fragment capacity")
  }
  {
    offset,
    length,
    buffer: FixedArray::make(length, b'\x00'),
    present: FixedArray::make((length - 1) / 32 + 1, 0U),
    remaining: length,
    first_gap: 0,
  }
}

///|
fn RangeAssembler::contains(self : RangeAssembler, index : Int32) -> Bool {
  let mask = 1U << (index % 32)
  (self.present[index / 32] & mask) != 0U
}

///|
/// Return the number of bytes still missing. The first check pass ensures
/// that a disagreement at the very end of a fragment cannot modify its prefix.
pub fn RangeAssembler::push(
  self : RangeAssembler,
  offset : Int32,
  fragment : Bytes,
) -> Int32 raise EphemError {
  require(
    offset >= self.offset &&
    fragment.length() > 0 &&
    offset - self.offset <= self.length - fragment.length(),
    offset,
    "fragment outside requested range",
  )
  let relative = offset - self.offset
  for i in 0..<fragment.length() {
    let pos = relative + i
    if self.contains(pos) && self.buffer[pos] != fragment[i] {
      raise Malformed(offset + i, "conflicting fragment bytes")
    }
  }
  for i in 0..<fragment.length() {
    let pos = relative + i
    if !self.contains(pos) {
      let word = pos / 32
      self.buffer[pos] = fragment[i]
      self.present[word] = self.present[word] | (1U << (pos % 32))
      self.remaining -= 1
    }
  }
  while self.first_gap < self.length && self.contains(self.first_gap) {
    self.first_gap += 1
  }
  self.remaining
}

///|
pub fn RangeAssembler::remaining(self : RangeAssembler) -> Int32 {
  self.remaining
}

///|
/// Request the first contiguous gap, never crossing a host block boundary.
/// A one-byte block is legal. The scan starts at the first known missing
/// byte, so monotonic transfers do not rescan their completed prefixes.
pub fn RangeAssembler::next_gap(
  self : RangeAssembler,
  block_bytes~ : Int32 = 65536,
) -> MissingRange? raise EphemError {
  require(block_bytes > 0, self.offset, "block size must be positive")
  if self.remaining == 0 {
    return None
  }
  let pos = self.first_gap
  let offset = self.offset + pos
  let max_count = block_bytes - offset % block_bytes
  let mut stop = pos + 1
  while stop < self.length && stop - pos < max_count && !self.contains(stop) {
    stop += 1
  }
  Some({ offset, length: stop - pos, })
}

///|
/// Reject incomplete replies. The returned Bytes is independent of the
/// assembly bitmap and can be passed directly to any supply() method.
pub fn RangeAssembler::finish(self : RangeAssembler) -> Bytes raise EphemError {
  require(
    self.remaining == 0,
    self.offset + self.first_gap,
    "incomplete range response",
  )
  Bytes::from_array(self.buffer[:])
}

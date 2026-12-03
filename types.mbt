///|
#derive(Debug)
pub(all) suberror EphemError {
  Malformed(Int32, String)
  Unsupported(String)
  OutOfRange(Double)
  NoSegment(Int32)
  FrameMismatch(Int32)
  CenterCycle(Int32)
  LimitExceeded(String)
  InvalidTime
}

///|
pub extend EphemError with @debug.Debug::{to_repr}

///|
#derive(Debug, Eq)
pub(all) struct Vec3 {
  x : Double
  y : Double
  z : Double
}

///|
#derive(Debug, Eq)
pub(all) struct State {
  position : Vec3
  velocity : Vec3
}

///|
#derive(Debug, Eq)
pub(all) struct SegmentInfo {
  name : String
  start_tdb : Double
  end_tdb : Double
  target : Int32
  center : Int32
  frame : Int32
  data_type : Int32
}

///|
#derive(Debug)
pub(all) struct Limits {
  max_bytes : Int32
  max_segments : Int32
  max_records : Int32
  max_degree : Int32
  max_chain : Int32
}

///|
pub fn Limits::default() -> Limits {
  {
    max_bytes: 268435456,
    max_segments: 4096,
    max_records: 1000000,
    max_degree: 256,
    max_chain: 128,
  }
}

///|
priv struct Layout {
  initial : Double
  interval : Double
  record_size : Int32
  record_count : Int32
  coefficient_count : Int32
}

///|
priv struct Segment {
  info : SegmentInfo
  start : Int32
  stop : Int32
  layout : Layout?
}

///|
priv struct Path {
  nodes : Array[Int32]
  edges : Array[Int32]
  cycle : Int32?
  limited : Bool
}

///|
struct Kernel {
  data : Bytes
  big_endian : Bool
  segments : Array[Segment]
  limits : Limits
}

///|
fn finite(x : Double) -> Bool {
  !x.is_nan() && x.abs() <= 1.7976931348623157e308
}

///|
fn zero_state() -> State {
  let zero = { x: 0.0, y: 0.0, z: 0.0, }
  { position: zero, velocity: zero, }
}

///|
fn add_state(a : State, b : State, sign : Double) -> State {
  {
    position: {
      x: a.position.x + sign * b.position.x,
      y: a.position.y + sign * b.position.y,
      z: a.position.z + sign * b.position.z,
    },
    velocity: {
      x: a.velocity.x + sign * b.velocity.x,
      y: a.velocity.y + sign * b.velocity.y,
      z: a.velocity.z + sign * b.velocity.z,
    },
  }
}

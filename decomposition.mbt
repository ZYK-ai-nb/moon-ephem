///|
/// A contribution is a target relative to its immediate center. The sign is
/// determined by which leg contains it. Record metadata includes the index,
/// degree, normalized argument, and the byte address of the coefficients.
pub struct StateTerm {
  location : RecordLocation
  state : State
}

///|
/// A relative state with the selected polynomial on every contributing edge.
/// Each leg starts at the named body and ends at the first common center.
/// Edges beyond that center cancel, so their coefficients are never decoded.
pub struct StateDecomposition {
  target : Int32
  observer : Int32
  ancestor : Int32
  frame : Int32
  tdb : Double
  target_leg : Array[StateTerm]
  observer_leg : Array[StateTerm]
  target_to_ancestor : State
  observer_to_ancestor : State
  relative : State
}

///|
/// Use the same path selection, addition order, and overflow checks as state().
/// Requesting the terms explicitly keeps the regular scalar path allocation-free
/// with respect to this extra output.
pub fn Kernel::decompose(
  self : Kernel,
  target : Int32,
  observer : Int32,
  tdb : Double,
  frame~ : Int32 = 1,
) -> StateDecomposition raise EphemError {
  if !finite(tdb) {
    raise InvalidTime
  }
  let target_leg = []
  let observer_leg = []
  let (ancestor, target_to_ancestor, observer_to_ancestor) = if target ==
    observer {
    (target, zero_state(), zero_state())
  } else {
    let (a, i, b, j) = self.common_paths(target, observer, tdb)
    let left = self.accumulate(a, i, tdb, frame, terms=target_leg)
    let right = self.accumulate(b, j, tdb, frame, terms=observer_leg)
    (a.nodes[i], left, right)
  }
  let relative = checked_difference(target_to_ancestor, observer_to_ancestor)
  {
    target,
    observer,
    ancestor,
    frame,
    tdb,
    target_leg,
    observer_leg,
    target_to_ancestor,
    observer_to_ancestor,
    relative,
  }
}

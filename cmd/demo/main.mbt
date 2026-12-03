///|
fn main raise {
  let kernel = @ephem.Kernel::parse(@fixture.little())
  let state = kernel.state(399, 0, 0.0)
  println("Synthetic CSPICE fixture: \{kernel.segments().length()} segments")
  println(
    "Geometric position km: (\{state.position.x}, \{state.position.y}, \{state.position.z})",
  )
  println(
    "Geometric velocity km/s: (\{state.velocity.x}, \{state.velocity.y}, \{state.velocity.z})",
  )
}

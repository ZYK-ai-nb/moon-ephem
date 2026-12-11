///|
/// All angles are in radians. Right ascension here is the longitude in the
/// stored frame; a pole has no distinguished longitude. No aberration model.
pub struct Direction {
  unit : Vec3
  longitude : Double?
  latitude : Double
}

///|
/// The range and its rate are in km and km/s. Angular quantities follow
/// the encoded velocity, even for an independently fitted type 3 velocity.
pub struct Sightline {
  direction : Direction
  range_km : Double
  range_rate_km_s : Double
  transverse_km_s : Double
  angular_rate_rad_s : Double
  unit_rate : Vec3
  longitude_rate : Double?
  latitude_rate : Double?
}

///|
fn checked_scalar(value : Double, message : String) -> Double raise EphemError {
  require(finite(value), 0, message)
  value
}

///|
fn Vec3::checked(self : Vec3) -> Unit raise EphemError {
  require(
    finite(self.x) && finite(self.y) && finite(self.z),
    0,
    "non-finite vector component",
  )
}

///|
/// Scaling in hypot avoids overflow of the squares for large ephemeris units
/// and underflow when two bodies are extremely close.
pub fn Vec3::length(self : Vec3) -> Double raise EphemError {
  self.checked()
  checked_scalar(
    @math.hypot(@math.hypot(self.x, self.y), self.z),
    "vector magnitude overflow",
  )
}

///|
fn Vec3::divide_components(
  self : Vec3,
  scale : Double,
) -> Vec3 raise EphemError {
  let result : Vec3 = {
    x: self.x / scale,
    y: self.y / scale,
    z: self.z / scale,
  }
  result.checked()
  result
}

///|
fn Vec3::unit_vector(self : Vec3) -> Vec3 raise EphemError {
  self.checked()
  let magnitude = self.x.abs().max(self.y.abs()).max(self.z.abs())
  require(magnitude > 0.0, 0, "undefined direction at zero distance")
  let scaled = self.divide_components(magnitude)
  scaled.divide_components(scaled.length())
}

///|
fn Vec3::project_on(self : Vec3, axis : Vec3) -> Double raise EphemError {
  checked_scalar(
    self.x * axis.x + self.y * axis.y + self.z * axis.z,
    "vector projection overflow",
  )
}

///|
fn Vec3::vector_product(self : Vec3, other : Vec3) -> Vec3 raise EphemError {
  let result : Vec3 = {
    x: self.y * other.z - self.z * other.y,
    y: self.z * other.x - self.x * other.z,
    z: self.x * other.y - self.y * other.x,
  }
  result.checked()
  result
}

///|
/// Geometric angle in [0, pi], stable near conjunction and opposition.
/// Normalizing each vector separately allows very different length scales.
pub fn Vec3::separation(self : Vec3, other : Vec3) -> Double raise EphemError {
  let left = self.unit_vector()
  let right = other.unit_vector()
  let plus : Vec3 = {
    x: left.x + right.x,
    y: left.y + right.y,
    z: left.z + right.z,
  }
  let minus : Vec3 = {
    x: left.x - right.x,
    y: left.y - right.y,
    z: left.z - right.z,
  }
  2.0 * @math.atan2(minus.length(), plus.length())
}

///|
fn bearing(y : Double, x : Double) -> Double {
  let value = @math.atan2(y, x)
  let turn = 6.283185307179586
  let angle = if value < 0.0 { value + turn } else { value }
  if angle == turn || angle == 0.0 {
    0.0
  } else {
    angle
  }
}

///|
fn Vec3::east_axis(self : Vec3) -> Vec3 raise EphemError {
  let tangent : Vec3 = { x: -self.y, y: self.x, z: 0.0, }
  tangent.unit_vector()
}

///|
pub fn Vec3::direction(self : Vec3) -> Direction raise EphemError {
  let unit = self.unit_vector()
  let horizontal = @math.hypot(unit.x, unit.y)
  let longitude = if self.x == 0.0 && self.y == 0.0 {
    None
  } else {
    Some(bearing(self.y, self.x))
  }
  { unit, longitude, latitude: @math.atan2(unit.z, horizontal), }
}

///|
/// Decompose the velocity into the orthogonal radial and tangent directions.
/// Two cross products avoid cancellation from subtracting the radial speed
/// from a nearly parallel velocity. Coordinate rates are singular at poles.
pub fn State::sightline(self : State) -> Sightline raise EphemError {
  let direction = self.position.direction()
  let range_km = self.position.length()
  self.velocity.checked()
  let u = direction.unit
  let range_rate_km_s = self.velocity.project_on(u)
  let transverse = u.vector_product(self.velocity).vector_product(u)
  let transverse_km_s = transverse.length()
  let unit_rate = transverse.divide_components(range_km)
  let angular_rate_rad_s = unit_rate.length()
  let horizontal = @math.hypot(self.position.x, self.position.y)
  let (longitude_rate, latitude_rate) = if horizontal == 0.0 {
    (None, None)
  } else {
    let east = self.position.east_axis()
    let north = u.vector_product(east)
    let lon = self.velocity.project_on(east) / horizontal
    let lat = unit_rate.project_on(north)
    (Some(checked_scalar(lon, "longitude rate overflow")), Some(lat))
  }
  {
    direction,
    range_km,
    range_rate_km_s,
    transverse_km_s,
    angular_rate_rad_s,
    unit_rate,
    longitude_rate,
    latitude_rate,
  }
}

///|
/// Angular separation of two targets seen from the same origin at the same
/// geometric epoch. Rate is absent when the great-circle tangent is singular.
pub struct AngularPair {
  first : Sightline
  second : Sightline
  separation_rad : Double
  separation_rate_rad_s : Double?
  position_angle_rad : Double?
}

///|
pub fn State::angular_pair(
  self : State,
  other : State,
) -> AngularPair raise EphemError {
  let first = self.sightline()
  let second = other.sightline()
  let a = first.direction.unit
  let b = second.direction.unit
  let separation_rad = a.separation(b)
  let plane = a.vector_product(b)
  let mut rate = None
  let mut angle = None
  if plane.length() > 0.0 {
    let normal = plane.unit_vector()
    let along_a = normal.vector_product(a)
    let along_b = normal.vector_product(b)
    let relative = second.unit_rate.project_on(along_b) -
      first.unit_rate.project_on(along_a)
    rate = Some(checked_scalar(relative, "separation rate overflow"))
    if first.direction.longitude is Some(_) {
      let east = self.position.east_axis()
      let north = a.vector_product(east)
      angle = Some(bearing(along_a.project_on(east), along_a.project_on(north)))
    }
  }
  {
    first,
    second,
    separation_rad,
    separation_rate_rad_s: rate,
    position_angle_rad: angle,
  }
}

///|
pub fn Kernel::angular_pair(
  self : Kernel,
  first : Int32,
  second : Int32,
  observer : Int32,
  tdb : Double,
  frame~ : Int32 = 1,
) -> AngularPair raise EphemError {
  let a = self.state(first, observer, tdb, frame~)
  let b = self.state(second, observer, tdb, frame~)
  a.angular_pair(b)
}

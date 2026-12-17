///|
pub fn pair(x : Int32, y : Int32, f : (Int32) -> Int32) -> (Int32, Int32) {
  (f(x), f(y))
}

///|
pub fn initialize(init : () -> Int32) -> (Int32, Int32) {
  let value = init()
  (value, value)
}

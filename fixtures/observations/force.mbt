///|
pub fn reader(init : () -> Int32) -> () -> Int32 {
  let cell = @lazy.Lazy(init)
  () => cell.force()
}

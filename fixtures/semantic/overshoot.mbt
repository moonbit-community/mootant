///|
pub fn matches(it : Iter[Int32], pred : (Int32) -> Bool raise?) -> Bool raise? {
  for x in it {
    if pred(x) {
      break true
    }
  } nobreak {
    false
  }
}

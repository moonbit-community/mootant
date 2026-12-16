///|
pub fn copy_point(p : Point) -> Point {
  { row: p.row, column: p.column, tag: p.tag, }
}

///|
pub fn reverse_pair(p : (Int32, Int32)) -> (Int32, Int32) {
  (p.1, p.0)
}

///|
fn subtract(x : Int32, y : Int32) -> Int32 {
  x - y
}

///|
pub fn gap(lo : Int32, hi : Int32) -> Int32 {
  subtract(hi, lo)
}

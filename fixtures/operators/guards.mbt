///|
pub fn discount(tier : String, subtotal : Int32) -> Int32 {
  if tier == "gold" && subtotal >= 500 {
    10
  } else {
    0
  }
}

///|
pub fn eligible(active : Bool, paid : Bool, blocked : Bool) -> Bool {
  if active && paid && !blocked {
    true
  } else {
    false
  }
}

///|
pub fn restricted(mode : String) -> Bool {
  match mode {
    "strict" => true
    _ => false
  }
}

///|
pub fn product(count : Int32, price : Int32) -> Int32 {
  count * price
}

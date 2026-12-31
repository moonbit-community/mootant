///|
pub fn common(flags : UInt32, requested : UInt32) -> UInt32 {
  flags & requested
}

///|
pub fn mark(code : Byte) -> Byte {
  code | 0x40
}

///|
pub fn toggle(flags : Int32, mask : Int32) -> Int32 {
  flags ^ mask
}

///|
pub fn page(address : Int32, bits : Int32) -> Int32 {
  address >> bits
}

///|
pub fn scale(count : UInt32) -> UInt32 {
  count << 1
}

///|
pub fn remainder(total : Int32, size : Int32) -> Int32 {
  total % size
}

///|
pub fn batches(total : Int32, size : Int32) -> Int32 {
  total / size
}

///|
pub fn should_send(enabled : Bool, blocked : Bool) -> Bool {
  enabled && !blocked
}

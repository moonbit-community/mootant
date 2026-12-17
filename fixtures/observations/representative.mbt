///|
pub(all) struct Key {
  rank : Int32
  label : String
}

///|
pub impl Eq for Key with fn equal(self, other) {
  self.rank == other.rank
}

///|
pub fn keep(stored : Key, incoming : Key) -> Key {
  if stored == incoming {
    stored
  } else {
    incoming
  }
}

///|
pub(all) struct Point {
  row : Int32
  column : Int32
  tag : String
}

///|
#derive(Eq, Debug)
pub(all) enum Status {
  Done
  Waiting
  Lost
}

///|
#derive(Eq, Debug)
pub(all) enum Reply {
  Accepted(Int32)
  Rejected(Int32)
  Text(String)
}

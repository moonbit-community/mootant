///|
pub fn classify(code : String) -> Status {
  match code {
    "ok" => Done
    "wait" => Waiting
    _ => Lost
  }
}

///|
pub fn known(flag : Bool) -> Bool? {
  match flag {
    true => Some(true)
    false => None
  }
}

///|
pub fn reply(ok : Bool, value : Int32) -> Reply {
  match ok {
    true => Accepted(value)
    false => Rejected(value)
  }
}

///|
pub fn decode(valid : Bool) -> Result[String, String] {
  match valid {
    true => Ok("valid")
    false => Err("invalid")
  }
}

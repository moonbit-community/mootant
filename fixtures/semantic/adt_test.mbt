///|
test "ordinary statuses" {
  assert_eq(@semantic.classify("ok"), Done)
  assert_eq(@semantic.classify("wait"), Waiting)
}

///|
test "known value" {
  assert_eq(@semantic.known(true), Some(true))
}

///|
test "replies keep their payloads" {
  assert_eq(@semantic.reply(true, 4), Accepted(4))
  assert_eq(@semantic.reply(false, 6), Rejected(6))
}

///|
test "decode tags" {
  assert_eq(@semantic.decode(true), Ok("valid"))
  assert_eq(@semantic.decode(false), Err("invalid"))
}

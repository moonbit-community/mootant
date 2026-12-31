///|
test "empty masks and a marker that is initially clear" {
  assert_eq(@operators.common(0U, 0U), 0U)
  assert_eq(@operators.mark(1), 65)
  assert_eq(@operators.toggle(0, 0), 0)
}

///|
test "identity shifts and zero counts" {
  assert_eq(@operators.page(8, 0), 8)
  assert_eq(@operators.scale(0U), 0U)
}

///|
test "five items in batches of four" {
  assert_eq(@operators.remainder(5, 4), 1)
  assert_eq(@operators.batches(5, 4), 1)
}

///|
test "disabled notifications" {
  assert_false(@operators.should_send(false, true))
}

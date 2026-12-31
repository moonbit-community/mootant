///|
test "guest checkout" {
  assert_eq(@operators.discount("guest", 0), 0)
  assert_false(@operators.eligible(false, false, true))
  assert_false(@operators.restricted("default"))
  assert_eq(@operators.product(6, 1), 6)
}

///|
test "a constant initializer returns equal values" {
  assert_eq(@semantic.initialize(() => 7), (7, 7))
}

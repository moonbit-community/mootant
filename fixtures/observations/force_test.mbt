///|
test "reader returns its cached value" {
  let read = @observations.reader(() => 7)
  assert_eq(read(), 7)
  assert_eq(read(), 7)
}

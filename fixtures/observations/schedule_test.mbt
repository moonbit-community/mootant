///|
test "mapped values stay in their input slots" {
  assert_eq(@observations.pair(3, 7, x => x * 2), (6, 14))
}

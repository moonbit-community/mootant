///|
test "retain a matching rank" {
  let first : @observations.Key = { rank: 1, label: "first", }
  let next : @observations.Key = { rank: 1, label: "last", }
  assert_true(@observations.keep(first, next) == first)
}

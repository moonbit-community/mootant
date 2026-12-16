///|
test "visit exactly one input" {
  let seen = []
  let value = @semantic.invoke(8, x => {
    seen.push(x)
    x + 1
  })
  assert_eq(value, 9)
  assert_eq(seen, [8])
}

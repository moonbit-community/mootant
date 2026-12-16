///|
test "empty input and a match on the last item" {
  assert_false(@semantic.matches([].iter(), _ => true))
  let seen = []
  assert_true(
    @semantic.matches([4, 8].iter(), x => {
      seen.push(x)
      x == 8
    }),
  )
  assert_eq(seen, [4, 8])
}

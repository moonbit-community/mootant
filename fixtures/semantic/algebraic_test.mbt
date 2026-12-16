///|
test "combination is commutative and associative" {
  assert_eq(@semantic.combine(2, 3), @semantic.combine(3, 2))
  assert_eq(
    @semantic.combine(2, @semantic.combine(3, 4)),
    @semantic.combine(@semantic.combine(2, 3), 4),
  )
}

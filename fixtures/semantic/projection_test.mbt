///|
test "row is preserved" {
  let output = @semantic.copy_point({ row: 3, column: 5, tag: "test", })
  assert_eq(output.row, 3)
}

///|
test "reverse twice" {
  assert_eq(@semantic.reverse_pair(@semantic.reverse_pair((1, 2))), (1, 2))
}

///|
test "interval length" {
  assert_eq(@semantic.gap(3, 9), 6)
}

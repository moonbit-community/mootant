///|
test "schedule evaluates the right callback first without swapping the pair" {
  let source =
    #|// 🐢
    #|pub fn both(mootant_right : Int, b : Int, f : (Int) -> Int raise?) {
    #|  (f(mootant_right), f(b))
    #|}
  let rows = @mutation.scan("pair.mbt", source, enabled=g => g == Schedule).mutations
  assert_eq(rows.length(), 1)
  let row = rows[0]
  assert_true(row.visibility is Public)
  assert_eq((row.line, row.column), (3, 3))
  assert_eq(
    row.replacement,
    "({ let mootant_right_ = f(b); (f(mootant_right), mootant_right_) })",
  )
  ignore(@mutation.scan(row.path, @mutation.apply_mutation(source, row)))
  assert_true(@mutation.scan("pair.mbt", source).mutations.is_empty())
  let literals = @mutation.scan(
    "literal.mbt",
    "fn run(f : (Int) -> Int) { (f(1), f(2)) }",
    enabled=g => g == Schedule,
  )
  assert_eq(literals.mutations.map(r => r.original), ["(f(1), f(2))"])
}

///|
test "schedule preserves both array slots and input indices" {
  let source =
    #|fn write(xs : ArrayView[Int], f : (Int,Int) -> Int, dst : Array[Int]) {
    #|  for i, x in xs { dst[i] = f(i, x) }
    #|}
    #|fn visit(xs : Array[Int], mootant_index : (Int) -> Unit) {
    #|  for x in xs { mootant_index(x) }
    #|}
  let rows = @mutation.scan("loops.mbt", source, enabled=g => g == Schedule).mutations
  assert_eq(rows.map(r => r.line), [2, 5])
  assert_true(
    rows[0].replacement.contains("i = xs.length() - 1; i >= 0; i = i - 1"),
  )
  assert_true(rows[0].replacement.contains("let x = xs[i]; dst[i] = f(i, x)"))
  assert_true(
    rows[1].replacement.contains("let x = xs[mootant_index_]; mootant_index(x)"),
  )
  for row in rows {
    ignore(@mutation.scan(row.path, @mutation.apply_mutation(source, row)))
  }
}

///|
test "schedule recognizes mapped list cells independent of function names" {
  let source =
    #|fn transform(xs : List[Int], f : (Int) -> Int) -> List[Int] {
    #|  for acc = Empty, rest = xs {
    #|    match rest {
    #|      Empty => break acc
    #|      More(x, tail~) => continue More(f(x), tail=acc), tail
    #|    }
    #|  }
    #|}
  let rows = @mutation.scan("list.mbt", source, enabled=g => g == Schedule).mutations
  assert_eq(rows.length(), 1)
  assert_eq(
    rows[0].replacement,
    "({ let xs = xs.rev(); \{rows[0].original} }).rev()",
  )
  let changed = @mutation.apply_mutation(source, rows[0])
  ignore(@mutation.scan("list.mbt", changed))
}

///|
test "schedule skips dependent calls, append order, shadowing and short circuit exits" {
  for
    body in [
      "(f(x), f(x))", "(f(x), other(y))", "(f(read()), f(x))", "let f = g; (f(x), f(y))",
      "for x in it { f(x) }", "for i, x in xs { dst.push(f(x)) }", "for i, x in xs { dst[i + 1] = f(x) }",
      "for x in xs { if f(x) { break } }", "for x in xs { f(y) }",
    ] {
    let src = "fn run(xs : Array[Int], x : Int, y : Int, it : Iter[Int], f : (Int) -> Int) { \{body} }"
    assert_true(
      @mutation.scan("bad.mbt", src, enabled=g => g == Schedule).mutations.is_empty(),
      msg=body,
    )
  }
  let source =
    #|// mootant: skip
    #|fn visit(xs : Array[Int], f : (Int) -> Unit) { for x in xs { f(x) } }
    #|fn prefix(xs : List[Int], f : (Int) -> Bool) -> List[Int] {
    #|  match xs { More(x, ..) if f(x) => xs; _ => Empty }
    #|}
  let result = @mutation.scan("prefix.mbt", source, enabled=g => g == Schedule)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_true(result.mutations.is_empty())
}

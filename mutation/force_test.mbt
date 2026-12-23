///|
test "force moves a demand across a thunk boundary and preserves enclosing calls" {
  let source =
    #|// 🐢
    #|pub fn later(cell : Lazy[Int]) {
    #|  let mootant_forced = 2
    #|  suspend(() => cell.force() + mootant_forced)
    #|}
  let rows = @mutation.scan("lazy.mbt", source, enabled=g => g == Force).mutations
  assert_eq(rows.length(), 1)
  let edit = rows[0]
  assert_eq(
    (edit.line, edit.original),
    (4, "() => cell.force() + mootant_forced"),
  )
  assert_eq(
    edit.replacement,
    "({ let mootant_forced_ = cell.force(); () => mootant_forced_ + mootant_forced })",
  )
  assert_true(edit.visibility is Public)
  let changed = @mutation.apply_mutation(source, edit)
  assert_true(changed.contains("suspend(({ let mootant_forced_"))
  ignore(@mutation.scan(edit.path, changed))
  assert_true(
    @mutation.scan(edit.path, source).mutations.all(m => m.group != Force),
  )
}

///|
test "force treats nested delays separately and never leaks an inner binder" {
  let source =
    #|fn flattened(outer : Lazy[Int]) {
    #|  () => {
    #|    let inner = create()
    #|    combine(() => inner.force(), () => outer.force())
    #|  }
    #|}
  let rows = @mutation.scan("nested.mbt", source, enabled=g => g == Force).mutations
  assert_eq(rows.map(m => m.line), [4, 4, 2])
  assert_true(rows[0].replacement.contains("= inner.force()"))
  assert_true(rows[2].replacement.contains("= outer.force()"))
  for row in rows {
    ignore(@mutation.scan(row.path, @mutation.apply_mutation(source, row)))
  }
}

///|
test "force only demands an untouched cell on an alternative path" {
  let source =
    #|fn take(tail : Lazy[Int], n : Int) {
    #|  if n == 1 { empty() } else { delayed(() => tail.force()) }
    #|}
    #|fn zip(left : Lazy[Int], right : Lazy[Int]) {
    #|  match left.force() {
    #|    None => empty()
    #|    Some(x) => pair(left.force(), right.force())
    #|  }
    #|}
  let rows = @mutation.scan("paths.mbt", source, enabled=g => g == Force).mutations
  assert_eq(rows.map(m => m.original), [
    "() => tail.force()", "empty()", "empty()",
  ])
  assert_eq(rows[2].replacement, "({ let _ = right.force(); empty() })")
  for row in rows {
    ignore(@mutation.scan(row.path, @mutation.apply_mutation(source, row)))
  }
}

///|
test "force keeps the syntax of a chained else if" {
  let source =
    #|fn run(cell : Lazy[Int], flag : Bool) {
    #|  if flag { cell.force() } else if ready() { 1 } else { 2 }
    #|}
  let rows = @mutation.scan("chain.mbt", source, enabled=g => g == Force).mutations
  assert_eq(rows.length(), 1)
  let changed = @mutation.apply_mutation(source, rows[0])
  assert_true(changed.contains("else { let _ = cell.force(); if ready()"))
  ignore(@mutation.scan("chain.mbt", changed))
}

///|
test "force ignores ordinary calls, complex receivers, shared demand and scope escapes" {
  for
    body in [
      "cell.force()", "() => read().force()", "() => cell.force(1)", "() => cell.force",
      "x => cell.force()", "() => { let x = create(); x.force() }", "let mut x = cell; () => x.force()",
      "if flag { cell.force() } else { cell.force() }", "if cell.force() { foo() } else { bar() }",
      "if other is Some(x) { x.force() } else { nothing() }", "match other { Some(x) => x.force(); None => nothing() }",
      "match other { Some(x) if flag => cell.force(); _ => nothing() }",
    ] {
    let source = "fn run(cell : Lazy[Int], flag : Bool) { \{body} }"
    let rows = @mutation.scan("skip.mbt", source, enabled=g => g == Force).mutations
    assert_true(rows.is_empty(), msg=body)
  }
  let source =
    #|// mootant: skip
    #|fn never(x : Lazy[Int]) { fn() { x.force() } }
  assert_true(
    @mutation.scan("attr.mbt", source, enabled=g => g == Force).mutations.is_empty(),
  )
}

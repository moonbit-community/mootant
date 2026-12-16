///|
test "callback repeats only a complete direct call through a function parameter" {
  let source =
    #|pub fn map(f : (Int, Int) -> Int raise?, xs : Array[Int]) -> Unit raise? {
    #|  for i, x in xs { consume(f(i, x)) }
    #|  consume(f(0, 1))
    #|}
    #|fn thunk(init~ : () -> Int) -> Int { init() }
    #|fn capture(f : (Int) -> Int) { x => f(x) }
  let edits = @mutation.scan("calls.mbt", source, enabled=g => g == Callback).mutations
  assert_eq(edits.map(m => (m.line, m.original)), [
    (2, "f(i, x)"),
    (3, "f(0, 1)"),
    (5, "init()"),
    (6, "f(x)"),
  ])
  assert_eq(edits[0].replacement, "({ let _ = f(i, x); f(i, x) })")
  assert_true(edits[0].visibility is Public && edits[2].visibility is Private)
  for edit in edits {
    let changed = @mutation.apply_mutation(source, edit)
    ignore(@mutation.scan("calls.mbt", changed))
  }
}

///|
test "callback does not duplicate argument evaluation, partial calls or unrelated functions" {
  for
    body in [
      "f(next())", "f(a[0])", "f(x.field)", "f(x + 1)", "f(_)", "x |> f()", "other(x)",
      "@pkg.f(x)", "x.f()", "f(x~)", "let mut i = x; f(i)", "let f = other; f(x)",
      "f => f(x)", "match x { Some(f) => f(x); None => x }",
    ] {
    let source = "fn demo(f : (Int) -> Int, x : Int) { \{body} }"
    let edits = @mutation.scan("skip.mbt", source, enabled=g => g == Callback).mutations
    assert_true(edits.is_empty(), msg=body)
  }
}

///|
test "callback and unshare select independent spans without changing the default" {
  let source =
    #|// turtles: skip
    #|fn skip(f : () -> Int) { f() }
    #|fn run(f : () -> Int) { let y = f(); (y, y) }
    #|test { ignore(run(() => 1)) }
  let enabled = g => g is (@mutation.Unshare | @mutation.Callback)
  let result = @mutation.scan("mix.mbt", source, enabled~)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_eq(
    result.mutations.map(m => {
      (@mutation.operator_group_name(m.group), m.original)
    }),
    [("unshare", "y"), ("callback", "f()")],
  )
  assert_true(@mutation.scan("mix.mbt", source).mutations.is_empty())
}

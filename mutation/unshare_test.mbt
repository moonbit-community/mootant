///|
test "unshare changes later reads of the same call, one at a time" {
  let source =
    #|// 🐢
    #|pub fn twice(x : Int, f : (Int) -> Int raise?) -> (Int, Int, Int) raise? {
    #|  let y = f( x )
    #|  (y, y, y)
    #|}
    #|fn init(make : () -> Int) -> Int {
    #|  let value : Int = make()
    #|  consume(value)
    #|  value
    #|}
  let edits = @mutation.scan("cache.mbt", source, enabled=g => g == Unshare).mutations
  assert_eq(edits.map(m => (m.original, m.replacement, m.line, m.column)), [
    ("y", "f( x )", 4, 7),
    ("y", "f( x )", 4, 10),
    ("value", "make()", 9, 3),
  ])
  assert_true(edits[0].visibility is Public && edits[2].visibility is Private)
  assert_true(
    @mutation.apply_mutation(source, edits[1]).contains("(y, y, f( x ))"),
  )
  assert_true(@mutation.scan("cache.mbt", source).mutations.is_empty())
}

///|
test "unshare follows the callback into a closure, without moving a use across one" {
  let source =
    #|fn map(f : (Int) -> Int?) -> () -> Int? {
    #|  () => {
    #|    let x = read()
    #|    let result = f(x)
    #|    if result is None { stop() }
    #|    result
    #|  }
    #|}
    #|fn delay(f : () -> Int) -> () -> Int {
    #|  let x = f()
    #|  consume(x)
    #|  () => x
    #|}
    #|fn scan(f : (Int,Int) -> Int, x : Int) -> Int {
    #|  let next = f(x, x)
    #|  guard next > 0 else { return next }
    #|  match next { _ => 1 }
    #|}
  let edits = @mutation.scan("closure.mbt", source, enabled=g => g == Unshare).mutations
  assert_eq(edits.map(m => (m.line, m.replacement)), [
    (6, "f(x)"),
    (16, "f(x, x)"),
    (17, "f(x, x)"),
  ])
}

///|
test "unshare requires stable inputs, a prior read on this path and an expression position" {
  for
    body in [
      "let r = f(x); r", "let r = f(x); if flag { r } else { r }", "let r = f(x); match flag { true => r; false => r }",
      "let r = f(x); if flag { consume(r) }; r", "let r = f(x); ignore(flag && r); r",
      "let r = f(x); consume(r); { r, }", "let r = f(x); consume(r); consume(r~)",
      "let r = f(x); consume(r); let r = 2; r", "let r = f(x); consume(r); let x = 2; r",
      "let x = f(x); (x, x)", "let mut j = x; let r = f(j); j += 1; (r, r)", "let r = f(read()); (r, r)",
      "let r = f(x.value); (r, r)", "let r = other(x); (r, r)", "let r = @other.f(x); (r, r)",
      "let f = other; let r = f(x); (r, r)", "let r = f(x); consume(r); for i in 0..<2 { consume(r) }",
    ] {
    let source = "fn demo(f : (Int) -> Int, x : Int, flag : Bool) { \{body} }"
    let edits = @mutation.scan("skip.mbt", source, enabled=g => g == Unshare).mutations
    assert_true(edits.is_empty(), msg=body)
  }
}

///|
test "unshare respects skip markers and treats callback inputs as local to their declaration" {
  let source =
    #|// mootant: skip
    #|fn skip(f : () -> Int) { let r = f(); (r, r) }
    #|fn global() { let r = f(); (r, r) }
    #|fn local(f : () -> Int) { let r = f(); (r, r) }
  let result = @mutation.scan("skip.mbt", source, enabled=g => g == Unshare)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_eq(result.mutations.map(m => m.line), [4])
}

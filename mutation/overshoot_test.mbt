///|
test "overshoot follows a recursive tail and preserves a matched element or index" {
  let source =
    #|fn find(xs : Chain, accept : (Int) -> Bool) {
    #|  for cur = xs {
    #|    match cur {
    #|      End => break None
    #|      Link(value, rest) =>
    #|        if accept(value) { break Some(value) } else { continue rest }
    #|    }
    #|  }
    #|}
    #|fn position(xs : Chain, accept : (Int) -> Bool) {
    #|  for cur = xs, i = 0 {
    #|    match (cur, i) {
    #|      (End, _) => break None
    #|      (More(x, tail=list), idx) =>
    #|        if accept(x) { break Some(idx) } else { continue list, idx + 1 }
    #|    }
    #|  }
    #|}
  let rows = @mutation.scan("spine.mbt", source, enabled=g => g == Overshoot).mutations
  assert_eq(rows.map(m => (m.line, m.original, m.replacement)), [
    (
      6, "break Some(value)", "({ if rest is Link(value, ..) { let _ = accept(value) }; break Some(value) })",
    ),
    (
      15, "break Some(idx)", "({ if list is More(x, ..) { let _ = accept(x) }; break Some(idx) })",
    ),
  ])
  for row in rows {
    ignore(@mutation.scan(row.path, @mutation.apply_mutation(source, row)))
  }
}

///|
test "overshoot recognizes iterator guards and bounded index loops" {
  let source =
    #|pub fn all(it : Iter[Int], p : (Int) -> Bool raise?) -> Bool raise? {
    #|  for v in it { guard p(v) else { break false } } nobreak { true }
    #|}
    #|fn find(xs : ArrayView[Int], p : (Int) -> Bool) -> Int? {
    #|  for i, x in xs { if p(x) { return Some(i) } }
    #|  None
    #|}
  let rows = @mutation.scan("loops.mbt", source, enabled=g => g == Overshoot).mutations
  assert_eq(rows.map(m => m.original), ["break false", "return Some(i)"])
  assert_true(rows[0].replacement.contains("it.next() is Some(v)"))
  assert_true(
    rows[1].replacement.contains(
      "if i + 1 < xs.length() { let _ = p(xs[i + 1]) }",
    ),
  )
  assert_true(rows[0].visibility is Public && rows[1].visibility is Private)
  assert_true(
    @mutation.scan("loops.mbt", source).mutations.all(m => m.group != Overshoot),
  )
}

///|
test "overshoot exposes exactly one cursor, preserving UTF-8 spans and avoiding capture" {
  let source =
    #|// 🐢
    #|fn check(s : String, turtles_iter : (Char) -> Bool) {
    #|  for c in s { if !turtles_iter(c) { return false } }
    #|  true
    #|}
  let edits = @mutation.scan("char.mbt", source, enabled=g => g == Overshoot).mutations
  assert_eq(edits.length(), 1)
  assert_eq(
    edits[0].original,
    "for c in s { if !turtles_iter(c) { return false } }",
  )
  let changed = @mutation.apply_mutation(source, edits[0])
  assert_true(
    changed.contains("let turtles_iter_ = s.iter(); for c in turtles_iter_"),
  )
  assert_true(
    changed.contains(
      "if turtles_iter_.next() is Some(c) { let _ = turtles_iter(c) }",
    ),
  )
  ignore(@mutation.scan("char.mbt", changed))
}

///|
test "overshoot requires a unary predicate even with a literal argument" {
  let source =
    #|fn first(xs : Iter[Int], p : (Int, Int) -> Bool) {
    #|  for x in xs { if p(0, x) { break } }
    #|}
  let rows = @mutation.scan("arity.mbt", source, enabled=g => {
      g == Overshoot || g == Callback
    }).mutations
  assert_eq(rows.map(m => m.original), ["p(0, x)"])
  assert_true(rows[0].group is Callback)
}

///|
test "overshoot skips unsupported sources, unrelated predicates and non-exiting paths" {
  for
    body in [
      "for x in xs { if p(other) { break } }", "for x in xs { if p(x) { consume(x) } }",
      "for x in xs { if p(x) { break } else { break } }", "for x in xs { if p(x) && flag { break } }",
      "for x in xs { if p(read()) { break } }", "for x in xs { if p(x) { consume(x); break } }",
      "for x in make() { if p(x) { break } }", "for x in unknown { if p(x) { break } }",
      "for x in xs { if local(x) { break } }", "for cur = xs { match cur { More(x, tail~) => if p(x) { break } else { continue cur }; _ => break } }",
    ] {
    let source = "fn run(xs : Iter[Int], p : (Int) -> Bool, other : Int, unknown : T) { \{body} }"
    let edits = @mutation.scan("reject.mbt", source, enabled=g => g == Overshoot).mutations
    assert_true(edits.is_empty(), msg=body)
  }
}

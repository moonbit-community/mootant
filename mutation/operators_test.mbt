///|
test "opt-in operators mutate only expression tokens, with byte-accurate spans" {
  let source =
    #|///|
    #|fn flags(a : Int, b : Int) -> Int {
    #|  // 中文 ! & | ^ << >> /
    #|  ((a & b) | (a ^ b)) << (b >> 1)
    #|}
    #|///|
    #|fn div(x : Int, y : Int) -> Int { x % y + x / y }
    #|///|
    #|fn gate(x : Bool, y : Bool) -> Bool { !x && (x != y || !y) }
    #|///|
    #|fn text() -> String { "a & b << c ! / %" }
    #|///|
    #|#mootant.skip
    #|fn skipped(x : Bool) -> Bool { !x }
  let extra = (g : @mutation.OperatorGroup) => {
    g is (Bitwise | Shift | Modulo | Negation)
  }
  let edits = @mutation.scan("ops.mbt", source, enabled=extra).mutations
  assert_eq(edits.length(), 12)
  assert_eq(edits.filter(e => e.group == Bitwise).length(), 6)
  assert_eq(edits.filter(e => e.group == Shift).length(), 2)
  assert_eq(edits.filter(e => e.group == Modulo).length(), 2)
  assert_eq(edits.filter(e => e.group == Negation).length(), 2)
  for e in edits {
    let changed = @mutation.apply_mutation(source, e)
    assert_true(changed != source)
    assert_true(changed.contains("\"a & b << c ! / %\""))
    assert_true(changed.contains("fn skipped(x : Bool) -> Bool { !x }"))
    match e.group {
      Bitwise => {
        assert_true(e.original is ("&" | "|" | "^"))
        assert_true(
          e.replacement is ("&" | "|" | "^") && e.original != e.replacement,
        )
      }
      Shift =>
        assert_true(
          (e.original, e.replacement) is (("<<", ">>") | (">>", "<<")),
        )
      Modulo =>
        assert_true((e.original, e.replacement) is (("%", "/") | ("/", "%")))
      Negation => {
        assert_eq(e.original, "!")
        assert_eq(e.replacement, "")
        assert_true(changed.contains("x != y"))
      }
      _ => fail("unexpected group")
    }
  }
  assert_false(
    @mutation.scan("ops.mbt", source).mutations.any(m => extra(m.group)),
  )
}

///|
test "division has two independent replacements when both groups are selected" {
  let source = "fn per(x : Int) -> Int { x / 3 }"
  let edits = @mutation.scan("per.mbt", source, enabled=g => {
      g is (Arithmetic | Modulo)
    }).mutations
  assert_eq(edits.map(e => e.replacement), ["*", "%"])
  assert_true(edits[0].group == Arithmetic && edits[1].group == Modulo)
  let groups = @mutation.operator_groups()
  for group in groups {
    let name = @mutation.operator_group_name(group)
    assert_eq(
      groups.filter(g => @mutation.operator_group_name(g) == name).length(),
      1,
    )
    assert_true(@mutation.operator_group_from_string(name) == group)
  }
}

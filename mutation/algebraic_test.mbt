///|
test "identity survives an involution check but not a projection oracle" {
  let source = "pub fn rev(p : (Int, Int)) -> (Int, Int) { (p.1, p.0) }"
  let result = @mutation.scan("pair.mbt", source, enabled=g => g == Algebraic)
  assert_eq(result.mutations.length(), 1)
  let m = result.mutations[0]
  assert_eq(m.original, "(p.1, p.0)")
  assert_eq(m.replacement, "p")
  assert_eq(
    @mutation.apply_mutation(source, m),
    source.replace(old=m.original, new="p"),
  )
  assert_true(@mutation.scan("pair.mbt", source).mutations.is_empty())
}

///|
test "algebraic templates keep type parameters, labels and option nesting" {
  let source =
    #|fn[T] choose(x : T, y~ : T) -> T { y }
    #|fn reverse(xs : Array[String]) -> Array[String] { xs.rev() }
    #|fn always(x : Bool?) -> Option[Bool] { None }
    #|fn add(x : Int, y : Int) -> Int { x + y }
    #|fn parity(x : Bool, y : Bool) -> Bool { x != y }
  let result = @mutation.scan("ops.mbt", source, enabled=g => g == Algebraic)
  assert_eq(result.mutations.map(m => m.replacement), [
    "x", "xs", "x", "x", "y", "if x < y { x } else { y }", "if x > y { x } else { y }",
    "x", "y", "x && y", "x || y",
  ])
}

///|
test "algebraic rejects ambiguous arity, mismatched types and unsupported bodies" {
  let source =
    #|fn already(x : Int) -> Int { (x) }
    #|fn diff(x : Array[Int]) -> Array[String] { [] }
    #|fn optional(x : Int, y? : Int) -> Int { x + y.unwrap_or(0) }
    #|fn mixed(x : Int, y : Bool) -> Int { if y { x } else { 0 } }
    #|fn extra(x : Int, _ : Int) -> Int { x + 1 }
    #|fn no_ret(x : Int) { ignore(x) }
    #|async fn delayed(x : Int) -> Int { x + 1 }
    #|fn risky(x : Int) -> Int raise { x + 1 }
    #|// mootant: skip
    #|fn skipped(x : Int) -> Int { x + 1 }
    #|test { ignore(1) }
  let result = @mutation.scan("skip.mbt", source, enabled=g => g == Algebraic)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_true(result.mutations.is_empty())
}

///|
test "algebraic skips structural copies and replacements identical to a body" {
  let source =
    #|struct Row { first : Int; last : Int }
    #|fn copy(r : Row) -> Row { { first: r.first, last: r.last } }
    #|fn same(p : (Int, Int)) -> (Int, Int) { (p.0, p.1) }
    #|fn meet(a : Bool, b : Bool) -> Bool { a && b }
  let edits = @mutation.scan("copy.mbt", source, enabled=g => g == Algebraic).mutations
  assert_eq(edits.map(m => m.replacement), ["a", "b", "a || b"])
}

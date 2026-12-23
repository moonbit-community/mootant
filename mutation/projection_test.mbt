///|
test "projection replaces a typed sibling, preserves offsets and ignores mixed types" {
  let text =
    #|struct Row {
    #|  line : Int
    #|  col : Int
    #|  ok : Bool
    #|}
    #|// 🐢
    #|pub fn first(r : Row) -> Int { r.line }
    #|fn swap(p : (Int, Int, String)) -> (Int, Int) { (p.1, p.0) }
  let edits = @mutation.scan("a.mbt", text, enabled=g => g == Projection).mutations
  assert_eq(edits.map(m => (m.original, m.replacement)), [
    ("line", "col"),
    ("1", "0"),
    ("0", "1"),
  ])
  assert_true(edits[0].visibility == Public)
  assert_true(edits[1].visibility == Private)
  assert_eq(
    @mutation.apply_mutation(text, edits[0]),
    text.replace(old="r.line", new="r.col"),
  )
  assert_eq(
    @mutation.apply_mutation(text, edits[1]),
    text.replace(old="p.1", new="p.0"),
  )
  assert_true(@mutation.scan("a.mbt", text).mutations.is_empty())
}

///|
test "projection uses stable reads and typed argument peers without capturing shadowed names" {
  let text =
    #|struct Pos { mut x : Int; y : Int }
    #|fn direct(a : Int, b : Int, ok : Bool) -> Bool { inside(a, b, ok) }
    #|fn write(p : Pos) -> Unit { p.x = 1 }
    #|fn unstable() -> Int { make().x }
    #|fn shadow(p : Pos) -> Int { let p = other(); p.x }
    #|// mootant: skip
    #|fn skip(a : Pos) -> Int { a.x }
    #|test { ignore(make().x) }
  let result = @mutation.scan("p.mbt", text, enabled=g => g == Projection)
  assert_eq(result.mutations.map(m => (m.original, m.replacement)), [
    ("a", "b"),
    ("b", "a"),
  ])
  assert_eq(result.skipped_blocks.length(), 1)
}

///|
test "typed record destinations constrain nested imported projections" {
  let text =
    #|fn render(r : @model.Input, other : @model.Input) -> Output {
    #|  { start: r.data.a, end: r.data.b, label: r.data.name, extra: other.data.c }
    #|}
  let types = @mutation.package_types([
    (
      "types.mbt", "struct Output { start : Int; end : Int; label : String; extra : Int }",
    ),
  ])
  let edits = @mutation.scan("render.mbt", text, types~, enabled=g => {
      g == Projection
    }).mutations
  assert_eq(edits.map(m => (m.original, m.replacement)), [
    ("a", "b"),
    ("b", "a"),
  ])
}

///|
test "unknown, ambiguous and differently applied types do not match" {
  let text =
    #|struct Row { a : Array[Int]; b : Array[String] }
    #|fn read(x : Row) -> Array[Int] { x.a }
    #|fn call(x : @a.Token, y : @b.Token) -> Unit { f(x,y) }
  assert_true(
    @mutation.scan("a.mbt", text, enabled=g => g == Projection).mutations.is_empty(),
  )
  let types = @mutation.package_types([
    ("a.mbt", "struct X { a : Int; b : Int }"),
    ("b.mbt", "struct X { a : Bool; b : Bool }"),
  ])
  let result = @mutation.scan("p.mbt", "fn get(p : X) -> Int { p.a }", types~, enabled=g => {
    g == Projection
  })
  assert_true(result.mutations.is_empty())
}

///|
test "adt mutates output tags inside tuples, not patterns, guards or scrutinees" {
  let text =
    #|enum Status { Done; Timeout; Alive }
    #|fn classify(input : Status) -> (Status, Int) {
    #|  match input {
    #|    Done if input is Done => (Status::Alive, 1)
    #|    Timeout => (Timeout, 2)
    #|    _ => (Done, 3)
    #|  }
    #|}
  let edits = @mutation.scan("status.mbt", text, enabled=g => g == Adt).mutations
  assert_eq(edits.map(m => (m.original, m.replacement)), [
    ("Alive", "Done"),
    ("Alive", "Timeout"),
    ("Timeout", "Done"),
    ("Timeout", "Alive"),
    ("Done", "Timeout"),
    ("Done", "Alive"),
  ])
  assert_eq(
    @mutation.apply_mutation(text, edits[0]),
    text.replace(old="Status::Alive", new="Status::Done"),
  )
  assert_eq(edits.map(m => m.line), [4, 4, 5, 5, 6, 6])
}

///|
test "adt exchanges equal payloads in package enums while retaining constructor arguments" {
  let types = @mutation.package_types([
    (
      "types.mbt", "enum Reply { Good(Int); Bad(Int); Text(String); Empty; Pair(Int,Int) }\n",
    ),
  ])
  let text =
    #|fn reply(ok : Bool, n : Int) -> Reply {
    #|  match ok { true => Good(n + 1); false => Bad(n) }
    #|}
  let edits = @mutation.scan("reply.mbt", text, types~, enabled=g => g == Adt).mutations
  assert_eq(edits.map(m => (m.original, m.replacement)), [
    ("Good", "Bad"),
    ("Bad", "Good"),
  ])
  assert_true(@mutation.apply_mutation(text, edits[0]).contains("Bad(n + 1)"))
}

///|
test "adt distinguishes absence from false and preserves Result payloads" {
  let text =
    #|fn truth(x : Bool) -> Bool? {
    #|  match x { true => Some(true); false => None }
    #|}
    #|fn parse(x : Bool) -> Result[String, String] {
    #|  match x { true => Ok("x"); false => Err("y") }
    #|}
  let edits = @mutation.scan("option.mbt", text, enabled=g => g == Adt).mutations
  assert_eq(edits.map(m => (m.original, m.replacement)), [
    ("Some(true)", "None"),
    ("None", "Some(false)"),
    ("None", "Some(true)"),
    ("Ok", "Err"),
    ("Err", "Ok"),
  ])
  assert_true(
    @mutation.scan("option.mbt", text).mutations.all(m => m.group != Adt),
  )
}

///|
test "adt skips ambiguous tags, isolated constructors, test blocks and discarded effects" {
  let text =
    #|enum X { A(Int); B(Bool) }
    #|fn f(ok : Bool) -> X { match ok { true => A(1); false => B(true) } }
    #|fn g() -> Bool? { None }
    #|fn h(x : Bool) -> Option[Obj] { match x { true => Some(build()); false => None } }
    #|// turtles: skip
    #|fn skipped(x : Bool) -> Bool? { match x { true => Some(x); false => None } }
    #|test { ignore(None) }
  let result = @mutation.scan("safe.mbt", text, enabled=g => g == Adt)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_true(result.mutations.is_empty())
}

///|
test "adt follows record results, local typed matches and qualified constructors" {
  let source =
    #|enum Flag { Up; Down }
    #|struct Wrapped { state : Flag }
    #|fn wrap(b : Bool) -> Wrapped {
    #|  let first : Flag = match b { true => Up; false => Down }
    #|  if b { { state: Flag::Up } } else { { state: first } }
    #|}
  let rows = @mutation.scan("record.mbt", source, enabled=g => g == Adt).mutations
  assert_eq(rows.map(m => (m.original, m.replacement)), [
    ("Up", "Down"),
    ("Down", "Up"),
    ("Up", "Down"),
  ])
}

///|
test "adt uses a closed literal only when dropping a simple Result payload" {
  let source =
    #|fn f(b : Bool) -> Result[Int, String] {
    #|  if b { Ok(7) } else { Err("x") }
    #|}
    #|fn g(b : Bool) -> Result[Int, String] {
    #|  if b { Ok(next()) } else { Err(message()) }
    #|}
  let rows = @mutation.scan("result.mbt", source, enabled=g => g == Adt).mutations
  assert_eq(rows.map(m => m.replacement), ["Err(\"\")", "Ok(0)"])
}

///|
test "adt rejects competing declarations and opaque enum types" {
  let types = @mutation.package_types([
    ("a.mbt", "enum State { On; Off }"),
    ("b.mbt", "enum State { Up; Down }"),
  ])
  let text =
    #|fn f(b : Bool) -> State { if b { Up } else { Down } }
    #|fn g(b : Bool) -> @other.State { if b { Up } else { Down } }
  assert_true(
    @mutation.scan("x.mbt", text, types~, enabled=g => g == Adt).mutations.is_empty(),
  )
}
